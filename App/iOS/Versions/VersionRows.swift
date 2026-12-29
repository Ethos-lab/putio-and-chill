import AMDBCore
import AMDBKit
import SwiftUI

/// A titled block of versions on one rounded panel.
struct VersionSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content }
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

struct VersionDivider: View {
    var body: some View { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5).padding(.leading, 16) }
}

/// What the version is on the left, its size and seeders on the right.
private struct VersionSummary<Mark: View>: View {
    let text: VersionText
    let size: Int64?
    let seeders: Int?
    var headlineFont: Font = .subheadline.weight(.semibold)
    @ViewBuilder let mark: Mark
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(text.headline).font(headlineFont).foregroundStyle(.white).lineLimit(2)
                if let detail = text.detail {
                    Text(detail).font(.footnote).foregroundStyle(.white.opacity(0.62)).lineLimit(stacked ? 3 : 1)
                }
                if !text.issues.isEmpty { IssueBadges(issues: text.issues).padding(.top, 3) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: stacked ? .leading : .trailing, spacing: 3) {
                Text(Format.bytes(size)).font(.subheadline.monospacedDigit())
                SeederCount(seeders: seeders)
            }
            .fixedSize()
            mark.frame(maxWidth: stacked ? .infinity : nil, alignment: .trailing)
        }
    }
}

/// "CAM", "Low Quality", "Low Quality Sound": a cinema recording in red, the rest in yellow.
private struct IssueBadges: View {
    let issues: [QualityIssue]

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(issues, id: \.self) { issue in
                let color = issue == .camera ? Theme.poor : Theme.okay
                Text(issue.badge).font(.caption2.weight(.bold)).foregroundStyle(color)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }
}

private struct SeederCount: View {
    let seeders: Int?

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.seeders(seeders)).frame(width: 7, height: 7)
            Text(seeders.map { $0.formatted(.number.notation(.compactName)) } ?? "?")
                .font(.footnote.monospacedDigit()).foregroundStyle(.white.opacity(0.62))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(seeders.map { "\($0) seeders" } ?? "Seeders unknown")
    }
}

/// The file's own name, and where it was found.
private struct VersionDetails: View {
    let release: Release

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(release.issues, id: \.self) { issue in
                Text(issue.explanation).font(.footnote.weight(.medium)).foregroundStyle(issue == .camera ? Theme.poor : Theme.okay)
            }
            Text(release.name).font(.footnote).foregroundStyle(.white.opacity(0.85)).textSelection(.enabled)
            Text("Found on " + release.sources.map(\.name).sorted().formatted(.list(type: .and)))
                .font(.footnote).foregroundStyle(.white.opacity(0.62))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One version. A tap opens it: the file's name, where it was found, and the button that gets it.
struct VersionRow: View {
    let release: Release
    let text: VersionText
    let inPutio: Bool
    let isOpen: Bool
    let sending: Bool
    let disabled: Bool
    let toggle: () -> Void
    let get: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let running = app.transfers.following(release)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                VersionSummary(text: text, size: release.sizeBytes, seeders: release.seeders) {
                    if running != nil {
                        DownloadMark(status: .downloading(nil), size: 17)
                    } else if inPutio {
                        DownloadMark(status: .ready, size: 17)
                    } else {
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.35))
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Closes the details" : "Shows the details and Get")
            .accessibilityIdentifier("versions.row")
            if isOpen {
                VStack(alignment: .leading, spacing: 14) {
                    VersionDetails(release: release)
                    if let running {
                        DownloadMark(status: .downloading(running.statusText), size: 14)
                    } else {
                        GetVersionButton(title: inPutio ? "Get Again" : "Get This Version", sending: sending, action: get).disabled(disabled)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 16)
                .transition(.opacity)
            }
        }
        .background(isOpen ? .white.opacity(0.05) : .clear)
    }
}

/// The one Get & Watch would take, ready to get in one tap.
struct RecommendedVersion: View {
    let release: Release
    let query: MediaQuery
    let sending: Bool
    let disabled: Bool
    let get: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Recommended", systemImage: "sparkles").font(.footnote.weight(.bold)).foregroundStyle(Brand.amber)
                    .accessibilityAddTraits(.isHeader)
                VersionSummary(text: VersionText(release, query: query, showsResolution: true), size: release.sizeBytes,
                               seeders: release.seeders, headlineFont: .title3.weight(.bold)) { EmptyView() }
            }
            if let running = app.transfers.following(release) {
                DownloadMark(status: .downloading(running.statusText), size: 15)
            } else {
                GetVersionButton(title: "Get This Version", sending: sending, action: get).disabled(disabled)
                    .accessibilityIdentifier("versions.getRecommended")
            }
        }
        .padding(16)
        .background(Brand.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Brand.amber.opacity(0.35)))
    }
}

/// Where the recommendation goes, while sources are still answering.
struct SearchingCard: View {
    let model: VersionsModel

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text(model.recommends ? "Finding the best version…" : "Searching…").font(.subheadline.weight(.semibold))
                Text(progress).font(.footnote).foregroundStyle(.white.opacity(0.62))
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var progress: String {
        if model.snapshot.isCheckingFiles { return "Checking files" }
        let waiting = model.snapshot.pendingProviders.count
        return waiting == 0 ? "Almost done" : "Waiting for \(waiting) \(waiting == 1 ? "source" : "sources")"
    }
}

/// A copy that's in put.io: a tap plays it.
struct OwnedVersionRow: View {
    let entry: LibraryEntry

    var body: some View {
        let text = VersionText(name: entry.file.name, showsResolution: true)
        HStack(spacing: 12) {
            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Theme.good)
            VStack(alignment: .leading, spacing: 3) {
                Text(text.headline).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let detail = text.detail { Text(detail).font(.footnote).foregroundStyle(.white.opacity(0.62)).lineLimit(1) }
                if !text.issues.isEmpty { IssueBadges(issues: text.issues).padding(.top, 3) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Text(Format.bytes(entry.file.size)).font(.subheadline.monospacedDigit())
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays it")
    }
}

private struct GetVersionButton: View {
    let title: String
    let sending: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Label(title, systemImage: "arrow.down.circle.fill").opacity(sending ? 0 : 1)
                if sending { ProgressView().tint(Brand.ink) }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.primaryPill)
    }
}

struct EmptyVersions: View {
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(button, action: action).buttonStyle(.glassPill).padding(.top, 6)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 24)
    }
}
