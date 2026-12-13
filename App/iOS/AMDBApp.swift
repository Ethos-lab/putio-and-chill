import UserNotifications
import AMDBKit
import AppIntents
import AVFoundation
import SwiftUI

@main
struct AMDBApp: App {
    @State private var model: AppModel
    @State private var router: Router
    @State private var ambient = AmbientController()
    @State private var charts = ChartCenter()
    @State private var downloader: OfflineDownloader
    /// Background download sessions wake the app through it (`BackgroundSessionEvents`).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        UNUserNotificationCenter.current().delegate = NotificationLinks.shared
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        // The chill account and Latest lists of older versions: deleted once.
        if !DemoMode.isEnabled { RetiredData.removeOnce() }
        let model = DemoMode.isEnabled
            ? DemoMode.makeModel()
            : AppModel(tokens: KeychainTokenStore(), store: LocalStore(fileURL: LocalStore.defaultURL()),
                       bundledTMDBToken: Bundle.main.object(forInfoDictionaryKey: "TMDBReadToken") as? String,
                       ratingsCache: RatingsCache(fileURL: RatingsCache.defaultURL()),
                       introCache: IntroCache(fileURL: IntroCache.defaultURL()),
                       bundledTraktClientID: Bundle.main.object(forInfoDictionaryKey: "TraktClientID") as? String,
                       bundledOpenSubtitlesKey: Bundle.main.object(forInfoDictionaryKey: "OpenSubtitlesAPIKey") as? String,
                       bundledMDBListKey: Bundle.main.object(forInfoDictionaryKey: "MDBListAPIKey") as? String,
                       subtitleCache: SubtitleFileCache(directory: SubtitleFileCache.defaultDirectory()),
                       libraryCache: LibraryCache(fileURL: LibraryCache.defaultURL()), latestFeedURL: LatestFeed.defaultURL(),
                       watchHistoryURL: WatchHistory.defaultURL(),
                       certificationsURL: CertificationStore.defaultURL(),
                       watchLogStore: KeychainWatchLogStore(), deviceName: UIDevice.current.name)
        _model = State(initialValue: model)
        let downloader = OfflineDownloader(app: model)
        _downloader = State(initialValue: downloader)
        BackgroundSessionEvents.downloader = downloader
        let router = Router()
        _router = State(initialValue: router)
        // Siri / Shortcuts intents run in this process and use the same models.
        AppDependencyManager.shared.add(dependency: model)
        AppDependencyManager.shared.add(dependency: router)
        BackgroundRefresh.register(model: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(router)
                .environment(ambient)
                .environment(charts)
                .environment(downloader)
                .preferredColorScheme(.dark)
                .tint(.white)
                #if DEBUG
                .overlay { if WidgetGallery.isEnabled { WidgetGallery() } }
                .task { await DemoSnapshot.takeIfAsked() }
                #endif
                #if targetEnvironment(macCatalyst)
                .onAppear { MacWindow.configure() }
                #endif
                // Search sources: read from put.io at launch and after signing in (and on coming back, below).
                .task(id: model.putio != nil) { if model.putio != nil { await model.reloadSearchSources() } }
                .onChange(of: scenePhase) { _, phase in
                    // Downloads deleted outside the app while it was away (iPhone Storage, the system freeing space).
                    if phase == .active { Task { await downloader.checkFiles() } }
                    switch phase {
                    case .active where model.isReady:
                        Task {
                            await model.reloadSearchSources()
                            await model.transfers.restore()
                            // Cached library is already on screen; fetch only when the update interval has passed
                            // (videos copied into the Documents folder meanwhile are looked for first).
                            await model.refreshLibraryIfDue()
                        }
                    case .active:
                        // No source yet: a video copied into the Documents folder (Finder, the Files app) makes On This
                        // iPhone the first one, without a relaunch.
                        Task { await model.registry.checkDocuments() }
                    case .background:
                        model.appWillLeave { BackgroundSave.run($0, $1) }
                        BackgroundRefresh.schedule(every: model.settings.libraryUpdateMinutes)
                    default:
                        break
                    }
                }
        }
        .commands { MacCommands(router: router) }
    }
}
