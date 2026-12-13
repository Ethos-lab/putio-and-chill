import AMDBCore
import AMDBKit
import SwiftUI

/// Library's "On this device" row: one poster card per downloaded movie and per show (never one per episode). Only
/// finished downloads are here; the queue (waiting, paused, failed) is on the Downloads page behind "Manage".
struct OnThisDeviceRow: View {
    /// What's shown (a Kids profile's filter applied).
    let records: [DownloadRecord]
    /// Every record, so removing a show also clears its unfinished episodes.
    let allRecords: [DownloadRecord]
    let width: CGFloat

    private var groups: [DownloadGroup] { DownloadGroup.groups(records.filter { if case .done = $0.state { true } else { false } }) }

    var body: some View {
        Shelf {
            HStack(alignment: .top, spacing: 12) {
                ForEach(groups) { group in
                    OnThisDeviceCard(group: group, width: width,
                                     removable: allRecords.filter { DownloadGroup.id(of: $0) == group.id })
                }
            }
        }
        .accessibilityIdentifier("on-this-device-row")
    }
}

private struct OnThisDeviceCard: View {
    let group: DownloadGroup
    let width: CGFloat
    /// Every record of this movie or show, whatever its state.
    let removable: [DownloadRecord]
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(OfflineDownloader.self) private var downloader
    @State private var size: Int64?
    @State private var confirmRemove = false

    private var detail: String {
        let count = group.isShow ? "\(group.records.count) episode\(group.records.count == 1 ? "" : "s")" : "Movie"
        guard let size, size > 0 else { return count }
        return "\(count) · \(Format.bytes(size))"
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                RemoteImage(path: group.posterPath, size: "w342", seed: group.title)
                    .frame(width: width, height: width * 1.5)
                    .overlay(alignment: .bottomLeading) {
                        if group.posterPath == nil { Text(group.title).font(.caption.weight(.bold)).lineLimit(3).padding(8).shadow(radius: 4) }
                    }
                    .overlay {
                        if !group.isShow {
                            Image(systemName: "play.fill").font(.caption).padding(8).background(.black.opacity(0.55), in: Circle())
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    Text(detail).font(.caption2).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(.lift)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.isShow ? "\(group.title), \(detail)" : "Play \(group.title) from this device, \(detail)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("on-this-device-\(group.id)")
        .contextMenu {
            if let item = catalogItem {
                Button { router.showTitle(item) } label: { Label(group.isShow ? "Go to Show" : "Go to Movie", systemImage: "info.circle") }
            }
            Button(role: .destructive) {
                if group.isShow { confirmRemove = true } else { remove() }
            } label: { Label(group.isShow ? "Remove All Downloads" : "Remove Download", systemImage: "trash") }
        }
        .confirmationDialog("Remove \(group.title) from this device?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your put.io files stay where they are.")
        }
        .task(id: group.records.map(\.fileID)) {
            size = group.records.compactMap { downloader.size(fileID: $0.fileID) }.reduce(0, +)
        }
    }

    private var catalogItem: CatalogItem? {
        guard let tmdbID = group.tmdbID else { return nil }
        return CatalogItem(tmdbID: tmdbID, mediaType: group.isShow ? .tv : .movie, title: group.title, posterPath: group.posterPath)
    }

    /// A movie plays from the device; a show opens the Downloads page at that show.
    private func open() {
        if group.isShow {
            router.openDownloads(focus: group.id)
        } else if let record = group.records.first {
            let entry = downloader.entry(for: record)
            router.play(entry, resumeFrom: app.library.resumeSeconds(for: entry), source: .device)
        }
    }

    private func remove() {
        Task { for record in removable { await downloader.cancel(fileID: record.fileID) } }
    }
}
