import AMDBCore
import AMDBKit
import SwiftUI

/// "360 GB of 1 TB used" bar for put.io. Asks put.io again whenever it appears, after every library update
/// (pull to refresh, Update Now, automatic) and after file changes, so it never shows an old number.
struct StorageMeter: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        // A frame that always exists, so .task runs even before there's anything to show.
        VStack(alignment: .leading) {
            if let disk = app.storage.disk {
                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.1))
                            Capsule().fill(disk.fractionUsed > 0.9 ? Theme.poor : .white.opacity(0.85))
                                .frame(width: proxy.size.width * min(1, disk.fractionUsed))
                        }
                    }
                    .frame(height: 6)
                    Text(line(disk)).font(.caption).foregroundStyle(.white.opacity(0.6))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: 420, minHeight: 4, alignment: .leading)
        .task { await app.storage.refresh() }
        .onChange(of: app.library.lastUpdated) { _, _ in Task { await app.storage.refresh() } }
    }

    private func line(_ disk: PutioAccount.Disk) -> String {
        var text = "put.io: \(Format.bytes(disk.used)) of \(Format.bytes(disk.size)) used · \(Format.bytes(disk.avail)) free"
        if app.storage.trashSize > 0 { text += " · \(Format.bytes(app.storage.trashSize)) in Trash" }
        return text
    }
}

/// Download / remove-download control for a playable entry. One download per title: when another copy of the title
/// is on the device or on its way, the button shows that copy.
struct DownloadButton: View {
    let entry: LibraryEntry
    var iconOnly = true
    /// Bare icon (episode rows) instead of a glass pill.
    var plain = false
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(OfflineDownloader.self) private var downloader
    @State private var showUnsupported = false

    var body: some View {
        let record = app.downloads.shown(for: entry)
        let state = record?.state
        let otherCopy = record.map { $0.fileID != entry.id } ?? false
        Button {
            Task {
                switch state {
                case .done? where otherCopy:
                    withAnimation { router.toast = "Already on this device" }
                case .paused?:
                    if let record { await downloader.resume(fileID: record.fileID) }
                case .done?, .downloading?, .queued?, .preparing?, .converting?:
                    if let record { await downloader.cancel(fileID: record.fileID) }
                default:
                    guard OfflineDownloader.isSupported else {
                        showUnsupported = true
                        return
                    }
                    // Another copy of the title is here or on its way (waiting for a connection, say): say so.
                    if case let .already(holder) = await downloader.start(entry) {
                        withAnimation { router.toast = OfflineDownloader.alreadyMessage(holder) }
                    }
                }
            }
        } label: {
            if let record, let conversion = app.conversions.states[record.fileID], conversion != .failed, Self.waitsOnConversion(state) {
                // put.io is converting it for Apple devices; the download starts when that's done.
                let percent = if case let .converting(value) = conversion { value } else { 0 }
                ProgressRing(progress: Double(percent) / 100, lineWidth: 3)
                    .overlay { Image(systemName: "gearshape.fill").font(.system(size: plain ? 9 : 7)) }
                    .frame(width: plain ? 26 : 20, height: plain ? 26 : 20)
            } else {
                stateIcon(state)
            }
        }
        .buttonStyle(DownloadButtonStyle(plain: plain))
        .accessibilityLabel(label(record, otherCopy: otherCopy))
        .alert("Downloads need a real device", isPresented: $showUnsupported) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Apple's offline video downloads don't run in the Simulator. On your iPad or iPhone this saves the video for offline viewing.")
        }
    }

    @ViewBuilder private func stateIcon(_ state: DownloadState?) -> some View {
        switch state {
        case let .downloading(progress)?:
            ProgressRing(progress: progress, lineWidth: 3).frame(width: plain ? 26 : 20, height: plain ? 26 : 20)
        case .queued?, .preparing?, .converting?:
            ProgressView().controlSize(.small)
        case let .paused(progress)?:
            ProgressRing(progress: progress, lineWidth: 3)
                .overlay { Image(systemName: "pause.fill").font(.system(size: plain ? 9 : 7)) }
                .opacity(0.7)
                .frame(width: plain ? 26 : 20, height: plain ? 26 : 20)
        case .waitingForConnection?:
            Image(systemName: "wifi.slash").font(plain ? .system(size: 22, weight: .light) : .body)
        case .done?:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good)
                .font(plain ? .system(size: 28) : .body)
        default:
            if plain {
                Image(systemName: "arrow.down.to.line.circle").font(.system(size: 28, weight: .light))
            } else if iconOnly {
                Image(systemName: "arrow.down.to.line")
            } else {
                Label("Download", systemImage: "arrow.down.to.line")
            }
        }
    }

    /// On its way and not paused: a paused download says Paused, whatever put.io is doing.
    private static func waitsOnConversion(_ state: DownloadState?) -> Bool {
        guard let state, state.isActive else { return false }
        if case .paused = state { return false }
        return true
    }

    private struct DownloadButtonStyle: ButtonStyle {
        let plain: Bool
        func makeBody(configuration: Configuration) -> some View {
            if plain {
                AnyView(LiftStyle().makeBody(configuration: configuration))
            } else {
                AnyView(GlassPillStyle().makeBody(configuration: configuration))
            }
        }
    }

    private func label(_ record: DownloadRecord?, otherCopy: Bool) -> String {
        if let record, let conversion = app.conversions.states[record.fileID], conversion != .failed, Self.waitsOnConversion(record.state) {
            if case let .converting(percent) = conversion {
                return "put.io is converting this video for Apple devices, \(percent)%. Tap to cancel"
            }
            return "Waiting for put.io to convert this video for Apple devices. Tap to cancel"
        }
        return switch record?.state {
        case .done? where otherCopy: "Already on this device"
        case .done?: "Downloaded. Tap to remove"
        case .downloading?, .queued?, .preparing?, .converting?: "Downloading. Tap to cancel"
        case .paused?: "Paused. Tap to resume"
        case .waitingForConnection?: "Waiting for a connection. Tap to try again"
        case .removed?: "Removed from this device. Download Again"
        case let .failed(problem)?: problem.message
        case nil: "Download to this device"
        }
    }
}

/// First auto-clean: show what will be deleted before anything is.
struct AutoCleanReview: View {
    let entries: [LibraryEntry]
    let onConfirm: () -> Void
    let onSkip: () -> Void

    var body: some View {
        NavigationStack {
            List(entries) { entry in
                HStack(spacing: 12) {
                    RemoteImage(path: entry.match?.posterPath, size: "w185", seed: entry.displayTitle)
                        .frame(width: 36, height: 54).clipShape(RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading) {
                        Text(entry.displayTitle).font(.subheadline.weight(.semibold))
                        Text(Format.bytes(entry.file.size)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.white.opacity(0.05))
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Text("These movies were finished in Putio & Chill a while ago. They'll be deleted from put.io; future cleanups happen automatically.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(role: .destructive, action: onConfirm) {
                        Text("Delete \(entries.count) movie\(entries.count == 1 ? "" : "s")").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.poor)
                    Button("Not now", action: onSkip)
                }
                .padding()
                .background(Theme.sheet)
            }
            .navigationTitle("Auto-clean")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationBackground(Theme.sheet)
    }
}
