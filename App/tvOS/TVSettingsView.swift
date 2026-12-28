import AMDBCore
import AMDBKit
import SwiftUI

/// Everything the iPhone app's Settings has, laid out for the remote. Changes apply as you make them.
struct TVSettingsView: View {
    static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("fa", "Persian (فارسی)"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
        ("it", "Italian"), ("pt", "Portuguese"), ("ru", "Russian"), ("ar", "Arabic"), ("tr", "Turkish"),
        ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("hi", "Hindi"),
    ]

    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var draft = AppSettings.defaults
    @State private var loaded = false
    @State private var username: String?
    @State private var mdblistKey = ""
    @State private var subtitlesKey = ""
    @State private var subtitlesUser = ""
    @State private var subtitlesPassword = ""
    @State private var subtitlesStatus: String?
    @State private var signingIn = false
    @State private var libraryStatus: String?

    @State private var confirmSignOut = false
    @State private var changingPin = false
    /// Focus starts on the first page (Playback), never on Sign Out.
    @FocusState private var focusedRow: String?

    var body: some View {
        HStack(alignment: .top, spacing: 70) {
            accountPanel
                .frame(width: 520)
                .focusSection()
            List {
                // The parent PIN: changed only from an ordinary profile (Settings in a Kids profile is behind it anyway).
                if app.hasKidsPin, !app.isKidsActive {
                    Section("Profiles") {
                        Button("Change PIN") { changingPin = true }
                            .accessibilityIdentifier("settings-change-pin")
                    }
                }
                // The account's, not a profile's: not for Guest, a visitor (Kids sees Settings only behind the PIN).
                if !app.isGuest {
                    Section {
                        link("Media Servers", "externaldrive.connected.to.line.below.fill", .purple, value: mediaSourcesSummary) { TVMediaServersView() }
                    }
                }
                Section {
                    link("Playback", "play.rectangle.fill", .blue, value: draft.autoPlayNextEpisode ? "Auto-play on" : "Auto-play off") { playbackPage }
                    link("Subtitles", "captions.bubble.fill", .orange, value: subtitlesSummary) { subtitlesPage }
                }
                // This home's: not for Guest, a visitor.
                if !app.isGuest {
                    Section {
                        link("House Lights", "lightbulb.fill", .orange, value: HouseLights.shared.settings.enabled ? "On" : "Off") { HouseLightsPage() }
                        link("Phones", "iphone", .blue, value: TVLinkHost.shared.server.phones.isEmpty ? nil : "\(TVLinkHost.shared.server.phones.count) connected") { TVPhonesPage() }
                    }
                }
                // Search sources live in put.io; Smart Get only when there's something to get with.
                if app.putio != nil {
                    Section {
                        if app.canGet {
                            link("Smart Get", "bolt.fill", .yellow, value: draft.oneTapGet ? smartGetSummary : "Off") { smartGetPage }
                        }
                        // Written to put.io: not for Guest.
                        if !app.isGuest {
                            link("Sources", "antenna.radiowaves.left.and.right", .purple, value: sourcesSummary) { sourcesPage }
                        }
                    }
                }
                Section {
                    link("Library", "square.stack.fill", .teal, value: draft.libraryAutoUpdate ? "Updates automatically" : "Manual") { libraryPage }
                    // Where the account's downloads go (and Organize Library, which moves files in put.io): not for Guest.
                    if !app.isGuest {
                        link("put.io Folders", "folder.fill", .cyan, value: draft.moviesFolder == nil && draft.tvFolder == nil ? "Default" : "Custom") { foldersPage }
                    }
                }
                Section {
                    // This device's service keys (TMDB, MDBList), used by everyone: not for Guest.
                    if !app.isGuest {
                        link("Connected Services", "link", .green, value: servicesSummary) { servicesPage }
                    }
                    link("About", "info.circle.fill", .gray, value: nil) { TVOpenSourceView(versionLine: versionLine) }
                } footer: {
                    Text(versionLine)
                }
            }
            .frame(maxWidth: 1000)
            .focusSection()
        }
        .padding(.horizontal, 80)
        .padding(.top, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .defaultFocus($focusedRow, "Playback", priority: .userInitiated)
        .tvPageBackground()
        .task {
            if !loaded { draft = app.settings; loaded = true }
        }
        // Again after signing in to put.io from here (a Jellyfin server alone doesn't change it).
        .task(id: app.putio != nil) {
            username = try? await app.putio?.accountInfo().username
            await app.storage.refresh()
        }
        .onChange(of: draft) { _, newValue in if loaded, newValue != app.settings { app.updateSettings(newValue) } }
        .fullScreenCover(isPresented: $changingPin) { TVPinSheet(purpose: .change) {} }
        .alert("Sign out of put.io?", isPresented: $confirmSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) { app.setToken(nil, for: .putio) }
        } message: {
            Text("Sign in again with a code from put.io/link to keep using Arcana on this Apple TV.")
        }
    }

    // MARK: Hub

    /// The put.io account (who, how much space, sign out), or, with only other sources (Jellyfin, Plex, WebDAV), who's
    /// connected and a way to add put.io.
    @ViewBuilder private var accountPanel: some View {
        if app.putio != nil {
            signedInPanel
        } else {
            sourcesPanel
        }
    }

    /// Signed in with Jellyfin only: who's connected, and put.io as an option.
    private var sourcesPanel: some View {
        VStack(alignment: .leading, spacing: 26) {
            Image(systemName: "externaldrive.connected.to.line.below.fill")
                .font(.system(size: 60, weight: .semibold))
                .frame(width: 150, height: 150)
                .background(.white.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text("Your library").font(.system(size: 44, weight: .bold)).lineLimit(1)
                Text(app.registry.servers.map(\.name).joined(separator: ", ")).font(.system(size: 24))
                    .foregroundStyle(TVMetrics.secondaryText).lineLimit(3)
            }
            NavigationLink {
                TVMediaServersView()
                    .modifier(TVBackGoesUp())
                    .frame(maxWidth: 1300)
                    .frame(maxWidth: .infinity)
                    .tvPageBackground()
                    .navigationTitle("Media Servers")
            } label: { Label("Media Servers", systemImage: "externaldrive.connected.to.line.below.fill") }
                .tvPill()
                .accessibilityIdentifier("sources-panel-link")
            Button { router.showSignIn = true } label: { Label("Sign In to put.io", systemImage: "person.crop.circle.badge.checkmark") }
                .tvPill()
                .accessibilityIdentifier("sign-in")
        }
        .padding(40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(.white.opacity(0.06)))
    }

    private var signedInPanel: some View {
        let name = username ?? "put.io"
        return VStack(alignment: .leading, spacing: 26) {
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: 64, weight: .bold))
                .frame(width: 150, height: 150)
                .background(Brand.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.system(size: 44, weight: .bold)).lineLimit(1)
                Text("put.io account").font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
            }
            if let disk = app.storage.disk {
                VStack(alignment: .leading, spacing: 10) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.12))
                            Capsule().fill(disk.fractionUsed > 0.9 ? Theme.poor : Theme.good)
                                .frame(width: proxy.size.width * min(1, disk.fractionUsed))
                        }
                    }
                    .frame(height: 10)
                    Text("\(Format.bytes(disk.used)) of \(Format.bytes(disk.size)) used").font(.system(size: 24, weight: .semibold))
                    Text("\(Format.bytes(disk.avail)) free" + (app.storage.trashSize > 0 ? " · \(Format.bytes(app.storage.trashSize)) in Trash" : ""))
                        .font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText)
                }
            }
            // Signing the TV out of put.io is the account's: not for Guest.
            if !app.isGuest {
                Button { confirmSignOut = true } label: { Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") }
                    .tvPill()
            }
        }
        .padding(40)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(.white.opacity(0.06)))
    }

    private func link<Destination: View>(_ title: String, _ symbol: String, _ color: Color, value: String?,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
                .modifier(TVBackGoesUp())
                .frame(maxWidth: 1300)
                .frame(maxWidth: .infinity)
                .tvPageBackground()
                .navigationTitle(title)
        } label: {
            HStack(spacing: 24) {
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(title)
                Spacer(minLength: 12)
                if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .focused($focusedRow, equals: title)
    }

    /// "French", or "French +1" with more languages after it (as on iPhone).
    private var subtitlesSummary: String {
        guard let first = draft.subtitleLanguages.first else { return "Off" }
        let name = Self.languageName(first).components(separatedBy: " (").first ?? first
        return draft.subtitleLanguages.count > 1 ? "\(name) +\(draft.subtitleLanguages.count - 1)" : name
    }

    /// The language's name in the list above, else the device's name for it.
    static func languageName(_ code: String) -> String {
        languages.first { $0.code == code }?.name ?? SubtitleMenu.displayName(code)
    }

    private var smartGetSummary: String {
        let quality = switch draft.smartGet.resolution { case 4320?: "8K"; case 2160?: "4K"; case 720?: "720p"; default: "1080p" }
        return draft.smartGet.maxSizeGB.map { "\(quality) · ≤ \(SizeLimit.text($0))" } ?? quality
    }

    private var mediaSourcesSummary: String {
        let count = (app.putio != nil ? 1 : 0) + app.registry.servers.count + app.registry.plexServers.filter { !$0.isHidden }.count
            + app.registry.webdavServers.count
        return count == 0 ? "None connected" : count == 1 ? "1 connected" : "\(count) connected"
    }

    private var servicesSummary: String {
        let count = [app.catalog != nil, app.hasRatings, app.hasSubtitleSearch, app.imdbWatchlist.isConnected].filter { $0 }.count
        return "\(count) connected"
    }

    private var versionLine: String {
        let info = Bundle.main.infoDictionary
        return "Arcana \(info?["CFBundleShortVersionString"] as? String ?? "1.0") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }

    // MARK: Pages

    private var playbackPage: some View {
        Form {
            Section {
                Toggle("Auto-play when ready", isOn: $draft.autoPlayCountdown)
                Toggle("Auto-play next episode", isOn: $draft.autoPlayNextEpisode)
                TVChoice(title: "Audio language", selection: $draft.audioLanguage,
                         options: [("Original", String?.none)] + Self.languages.map { ($0.name, String?.some($0.code)) })
            } footer: {
                Text("When ready: a video you asked for starts as soon as put.io has it. Next episode: a countdown at the end credits.")
            }
            Section {
                Toggle("Skip intros automatically", isOn: $draft.skipIntros)
            } footer: {
                Text("Skips the opening titles of TV episodes when their times are known. Otherwise a Skip Intro button shows while they play.")
            }
            Section {
                Toggle("Ask for a rating after watching", isOn: $draft.askForRating)
            } footer: {
                Text("When you finish a movie or an episode, the app asks how it was, once. Your ratings stay in your profile.")
            }
            Section {
                TVChoice(title: "Player for unsupported videos", selection: $draft.unsupportedVideoPlayer,
                         options: [("Built-in (recommended)", UnsupportedVideoPlayer.builtIn), ("Convert (put.io or the server)", .convert)])
            } footer: {
                Text("Some videos (older formats like XviD or MPEG-2, or DTS and TrueHD sound) don't play in Apple's player. "
                     + "Built-in plays the original file right away; it converts it only if that fails too. Convert "
                     + "has put.io make an MP4 first (which can take a while), or a Jellyfin server convert it while streaming.")
            }
        }
    }

    private var subtitlesPage: some View {
        Form {
            Section {
                NavigationLink { TVSubtitleLanguagesView(languages: $draft.subtitleLanguages) } label: {
                    LabeledContent("Subtitle Languages", value: subtitlesSummary)
                }
                .accessibilityIdentifier("settings-subtitle-languages")
                NavigationLink("Style") { SubtitleStyleEditor(style: $draft.subtitleStyle).modifier(TVBackGoesUp()) }
            } footer: {
                Text("While watching, swipe down on the remote for Subtitles (by language) and Timing.")
            }
            // The account's, not a profile's: not for Kids or Guest.
            if !app.isKidsActive, !app.isGuest { openSubtitles }
        }
    }

    private var smartGetPage: some View {
        Form {
            Section {
                Toggle("One-click Get", isOn: $draft.oneTapGet)
                TVChoice(title: "Quality", selection: $draft.smartGet.resolution,
                         options: [("8K", Int?.some(4320)), ("4K", 2160), ("1080p", 1080), ("720p", 720)])
                    .disabled(!draft.oneTapGet)
                NavigationLink { TVSizeLimitPage(limit: $draft.smartGet.maxSizeGB) } label: {
                    LabeledContent("Max size", value: SizeLimit.text(draft.smartGet.maxSizeGB))
                }
                .disabled(!draft.oneTapGet)
                .accessibilityIdentifier("settings.maxSize")
                TVChoice(title: "Versions list shows", selection: $draft.defaultResolution, options: LowestResolution.choices)
            } footer: {
                Text("Get & Watch sends the release with the most seeders that matches. Versions is always one click away.")
            }
            Section {
                TVChoice(title: "When put.io is full", selection: $draft.makeRoomMode,
                         options: MakeRoomMode.allCases.map { (MakeRoomText.name($0), $0) })
            } footer: {
                Text(MakeRoomText.explanation(draft.makeRoomMode))
            }
            Section {
                Toggle("Keep one version", isOn: $draft.keepOneVersion)
            } footer: {
                Text("Getting another version of a movie or episode stops the one still downloading, and replaces the one you have once the new one is ready. The old one goes to put.io's Trash.")
            }
        }
    }

    /// "4 on", or "None" without a sources file.
    private var sourcesSummary: String {
        guard let sources = app.searchSources.file?.sources, !sources.isEmpty else { return "None" }
        return "\(sources.filter { draft.isSourceEnabled($0.id) }.count) on"
    }

    private var sourcesPage: some View {
        Form {
            Section {
                Text(app.searchSources.statusText())
                    .foregroundStyle(app.searchSources.statusIsProblem ? Theme.poor : .primary)
                Button(app.searchSources.isLoading ? "Reading put.io…" : "Reload from put.io") {
                    Task { await app.reloadSearchSources(force: true) }
                }
                .disabled(app.searchSources.isLoading)
            } footer: {
                Text("Search sources come from \(SourcesFile.fileName) in the top folder of your put.io.")
            }
            if let sources = app.searchSources.file?.sources, !sources.isEmpty {
                Section {
                    ForEach(sources) { recipe in
                        Toggle(recipe.name, isOn: Binding(get: { draft.isSourceEnabled(recipe.id) },
                                                          set: { draft.setSource(recipe.id, name: recipe.name, enabled: $0) }))
                    }
                }
            }
            if let problems = app.searchSources.file?.problems, !problems.isEmpty {
                Section("Not used") {
                    ForEach(problems.indices, id: \.self) { index in
                        Text(problems[index].message).foregroundStyle(Theme.poor)
                    }
                }
            }
        }
    }

    private var libraryPage: some View {
        Form {
            Section {
                Toggle("Update automatically", isOn: $draft.libraryAutoUpdate)
                if draft.libraryAutoUpdate {
                    TVChoice(title: "Check for new videos every", selection: $draft.libraryUpdateMinutes,
                             options: [("15 minutes", 15), ("30 minutes", 30), ("Hour", 60), ("6 hours", 360), ("Day", 1440)])
                }
                Button {
                    Task {
                        libraryStatus = "Updating…"
                        let before = app.library.entries.count
                        await app.refreshLibraryIfDue(force: true)
                        let difference = app.library.entries.count - before
                        libraryStatus = app.library.lastError != nil ? "Couldn't update your library"
                            : difference > 0 ? "Updated · \(difference) new" : "Up to date"
                    }
                } label: {
                    LabeledContent("Update Now", value: libraryStatus ?? app.library.lastUpdated.map {
                        RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: .now)
                    } ?? "Never")
                }
                .disabled(app.library.isRefreshing)
            }
            // put.io only: nothing is ever deleted from another source.
            if app.putio != nil {
                Section {
                    TVChoice(title: "Delete finished movies", selection: $draft.autoCleanDays,
                             options: [("Never", Int?.none), ("After 7 days", 7), ("After 30 days", 30), ("After 90 days", 90)])
                } footer: {
                    Text("Only movies you watched to the end in Arcana are offered for deletion, never shows or unwatched files; Library → Clean Up asks first.")
                }
            }
        }
    }

    private var foldersPage: some View {
        Form {
            Section {
                NavigationLink {
                    TVFolderPicker(title: "Movies Folder", defaultPath: FolderLayout.defaultMoviesPath.joined(separator: "/"),
                                      selection: $draft.moviesFolder)
                } label: {
                    LabeledContent("Movies", value: draft.moviesFolder?.path ?? FolderLayout.defaultMoviesPath.joined(separator: "/"))
                }
                .disabled(app.putio == nil)
                NavigationLink {
                    TVFolderPicker(title: "TV Folder", defaultPath: FolderLayout.defaultTVPath.joined(separator: "/"), selection: $draft.tvFolder)
                } label: {
                    LabeledContent("TV shows", value: draft.tvFolder?.path ?? FolderLayout.defaultTVPath.joined(separator: "/"))
                }
                .disabled(app.putio == nil)
                Toggle("Season folders", isOn: $draft.seasonFolders)
                NavigationLink("Organize Library…") { TVOrganizeView().modifier(TVBackGoesUp()) }
                    .disabled(app.library.entries.isEmpty)
            } footer: {
                Text("New downloads go to \(FolderLayout(settings: draft).displayPath(kind: .movie, title: "", season: nil)) and \(FolderLayout(settings: draft).displayPath(kind: .tv, title: "Show", season: draft.seasonFolders ? 1 : nil)). Your library shows Movies, TV Series and the folders picked here, plus videos at the top of your put.io; Files shows everything.")
            }
        }
    }

    private var servicesPage: some View {
        Form {
            Section {
                LabeledContent("IMDb Watchlist", value: app.imdbWatchlist.isConnected
                    ? "\(app.imdbWatchlist.items.count) title\(app.imdbWatchlist.items.count == 1 ? "" : "s")" : "Not connected")
                if app.imdbWatchlist.isConnected {
                    // What IMDb says you've watched, and when it was last read (every 15 minutes while open).
                    let history = app.watchHistory
                    LabeledContent("Watched", value: history.isLoading && history.imdb.isEmpty ? "Loading…" : history.stats.watchedText)
                    if history.stats.movies + history.stats.shows > 0 {
                        LabeledContent("Rated", value: history.stats.ratedText)
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        LabeledContent("Last synced", value: IMDbWatchStats.lastSyncedText(
                            history.lastLoaded, failed: history.lastSyncFailed,
                            loading: history.isLoading || app.imdbWatchlist.isLoading, now: context.date))
                    }
                    if let problem = history.problem {
                        Text(problem).font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                    }
                    Button("Sync Now") { Task { await app.syncIMDb(force: true) } }
                        .disabled(history.isLoading || app.imdbWatchlist.isLoading)
                    Button("Disconnect IMDb", role: .destructive) { app.disconnectIMDb() }
                } else {
                    TVIMDbConnect()
                }
            } header: {
                Text("IMDb")
            }
            // Guest has no IMDb link.
            .hiddenForGuest()
            Section {
                LabeledContent("MDBList", value: app.usesBundledMDBList ? "Built in" : app.hasRatings ? "Connected" : "Not connected")
                if app.usesBundledMDBList {
                    EmptyView()
                } else if app.hasRatings {
                    Button("Remove MDBList Key", role: .destructive) { app.setToken(nil, for: .mdblist) }
                } else {
                    TextField("MDBList API key", text: $mdblistKey)
                        .onSubmit {
                            let key = mdblistKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task { if (try? await app.validateMDBList(key)) != nil { app.setToken(key, for: .mdblist); mdblistKey = "" } }
                        }
                }
            } header: {
                Text("Ratings")
            } footer: {
                Text(app.usesBundledMDBList
                     ? "IMDb, Rotten Tomatoes, Metacritic and Letterboxd scores on title pages."
                     : "Keys you added on your iPhone appear here by themselves when both devices use the same Apple Account with iCloud Keychain on.")
            }
            Section("Catalog") {
                LabeledContent("TMDB", value: app.catalog == nil ? "Not connected" : (app.usesBundledTMDB ? "Built in" : "Connected"))
            }
        }
    }

    private var openSubtitles: some View {
        Section {
            LabeledContent("Search", value: app.hasSubtitleSearch ? (app.usesBundledOpenSubtitles ? "Built in" : "Connected") : "Not connected")
            if !app.usesBundledOpenSubtitles {
                if app.token(.opensubtitles) != nil {
                    Button("Remove OpenSubtitles API Key", role: .destructive) { app.setToken(nil, for: .opensubtitles) }
                } else {
                    TextField("OpenSubtitles API key", text: $subtitlesKey)
                        .onSubmit { app.setToken(subtitlesKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .opensubtitles); subtitlesKey = "" }
                }
            }
            if let user = app.openSubtitlesUser {
                LabeledContent("Account", value: app.openSubtitlesAccount?.isVIP == true ? "\(user) · VIP" : user)
                Button("Sign Out of OpenSubtitles", role: .destructive) { app.signOutOfOpenSubtitles(); subtitlesStatus = nil }
            } else if app.hasSubtitleSearch {
                TextField("OpenSubtitles username", text: $subtitlesUser)
                    .textContentType(.username).autocorrectionDisabled()
                SecureField("Password", text: $subtitlesPassword).textContentType(.password)
                Button(signingIn ? "Signing In…" : "Sign In") { Task { await signIn() } }
                    .disabled(subtitlesUser.isEmpty || subtitlesPassword.isEmpty || signingIn)
            }
            // The account in put.io's settings.json that OpenSubtitles refused says so too.
            if let status = subtitlesStatus ?? (app.openSubtitlesFileRejected ? "Wrong username or password." : nil) {
                Text(status).foregroundStyle(.secondary)
            }
        } header: {
            Text("OpenSubtitles")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Used when put.io's subtitles are missing or out of sync. Without an account you get a few downloads a day; a free account gives 20, VIP about 1,000.")
                // In settings.json in put.io's profiles folder (without put.io, on this device only).
                if app.putio != nil { Text("Saved in your put.io, so all your devices use it.") }
            }
        }
    }

    private func signIn() async {
        signingIn = true
        defer { signingIn = false }
        do {
            let login = try await app.signInToOpenSubtitles(username: subtitlesUser.trimmingCharacters(in: .whitespaces),
                                                            password: subtitlesPassword)
            subtitlesPassword = ""
            let level = login.isVIP ? "VIP" : "Free account"
            subtitlesStatus = login.allowedDownloads.map { "Signed in (\(level)). \($0) downloads a day." } ?? "Signed in (\(level))."
        } catch OpenSubtitlesError.badCredentials {
            subtitlesStatus = "Wrong username or password."
        } catch {
            subtitlesStatus = "Couldn't reach OpenSubtitles. Try again."
        }
    }
}

/// Browse put.io folders with the remote and pick one. nil means the default Arcana folder.
struct TVFolderPicker: View {
    let title: String
    let defaultPath: String
    @Binding var selection: PutioFolderRef?
    var folderID: Int64 = 0
    var path: [String] = []
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [PutioFile]?
    @State private var failed = false

    var body: some View {
        List {
            if path.isEmpty {
                Button { selection = nil; dismiss() } label: {
                    HStack {
                        LabeledContent("Default", value: defaultPath)
                        if selection == nil { Image(systemName: "checkmark") }
                    }
                }
            } else {
                Button {
                    selection = PutioFolderRef(id: folderID, path: path.joined(separator: "/"))
                    dismiss()
                } label: {
                    Label("Use \u{201C}\(path.joined(separator: "/"))\u{201D}", systemImage: "checkmark.circle")
                }
            }
            Section(path.isEmpty ? "Your put.io" : path.joined(separator: "/")) {
                if let folders {
                    if folders.isEmpty { Text("No folders here").foregroundStyle(.secondary) }
                    ForEach(folders) { folder in
                        NavigationLink {
                            TVFolderPicker(title: folder.name, defaultPath: defaultPath, selection: $selection,
                                           folderID: folder.id, path: path + [folder.name])
                        } label: {
                            HStack {
                                Label(folder.name, systemImage: "folder")
                                Spacer()
                                if selection?.id == folder.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } else if failed {
                    Text("Couldn't load folders from put.io.")
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(path.last ?? title)
        .modifier(TVBackGoesUp())
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity)
        .task {
            guard folders == nil, let putio = app.putio else { return }
            do {
                folders = try await putio.listFiles(parentID: folderID).files.filter(\.isFolder)
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch {
                failed = true
            }
        }
    }
}

/// A setting with a few choices: the row shows the current one, selecting it opens the list. (Apple's Picker opens an
/// empty page inside the sidebar layout, with no way back.)
struct TVChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(label: String, value: Value)]

    var body: some View {
        NavigationLink {
            TVChoiceList(title: title, selection: $selection, options: options)
        } label: {
            LabeledContent(title, value: options.first { $0.value == selection }?.label ?? "")
        }
    }
}

/// Max size as a bar. The remote has no way to drag it (and left would open the sidebar), so − and + move it a GB at a
/// time, faster while held, and the marks jump.
private struct TVSizeLimitPage: View {
    @Binding var limit: Double?

    var body: some View {
        VStack(spacing: 50) {
            Text(SizeLimit.text(limit)).font(.system(size: 76, weight: .light)).monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityIdentifier("size-limit-value")
            HStack(spacing: 40) {
                step("minus", "Smaller") { limit = SizeLimit.less(than: limit) }
                bar
                step("plus", "Bigger") { limit = SizeLimit.more(than: limit) }
            }
            .focusSection()
            HStack(spacing: 18) {
                ForEach(SizeLimit.marks, id: \.self) { mark in
                    Button(SizeLimit.text(mark)) { limit = mark }.tvChip(selected: limit == mark)
                }
                Button(SizeLimit.text(nil)) { limit = nil }.tvChip(selected: limit == nil)
            }
            // As wide as the bar above, so Down from + finds it.
            .frame(maxWidth: .infinity)
            .focusSection()
        }
        .animation(.snappy(duration: 0.2), value: limit)
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity)
        .navigationTitle("Max size")
        .modifier(TVBackGoesUp())
    }

    private func step(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .tvCircle()
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel(name)
    }

    private var bar: some View {
        GeometryReader { space in
            let width = space.size.width * SizeLimit.position(of: limit)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18)).frame(height: 12)
                Capsule().fill(.white).frame(width: max(width, 12), height: 12)
                ForEach(SizeLimit.marks, id: \.self) { mark in
                    Circle().fill(.black.opacity(0.35)).frame(width: 6, height: 6)
                        .position(x: space.size.width * SizeLimit.position(of: mark), y: space.size.height / 2)
                }
                Circle().fill(.white).frame(width: 34, height: 34).shadow(radius: 6)
                    .position(x: width, y: space.size.height / 2)
            }
        }
        .frame(height: 40)
        .accessibilityHidden(true)
    }
}

private struct TVChoiceList<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(label: String, value: Value)]
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Int?

    var body: some View {
        List {
            ForEach(options.indices, id: \.self) { index in
                Button {
                    selection = options[index].value
                    dismiss()
                } label: {
                    HStack {
                        Text(options[index].label)
                        Spacer()
                        if options[index].value == selection { Image(systemName: "checkmark") }
                    }
                }
                .focused($focused, equals: index)
            }
        }
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
        .navigationTitle(title)
        .defaultFocus($focused, options.firstIndex { $0.value == selection } ?? 0)
        .modifier(TVBackGoesUp())
    }
}

/// Back on a settings page goes up one level (inside the sidebar layout it would otherwise leave the app).
struct TVBackGoesUp: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.onExitCommand { dismiss() }
    }
}
