import AMDBKit
import SwiftUI

/// Where something is with put.io: in it (green check), downloading (orange clock, "42% · 5.1 MB/s"), or failed (red).
struct DownloadMark: View {
    enum Status: Equatable {
        case ready
        case downloading(String?)
        case failed
    }

    let status: Status
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: size * 0.3) {
            switch status {
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Theme.good)
            case let .downloading(text):
                Image(systemName: "clock.fill").foregroundStyle(.orange)
                if let text { Text(text).monospacedDigit().foregroundStyle(.orange) }
            case .failed:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.white, .red)
            }
        }
        .font(.system(size: size, weight: .semibold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch status {
        case .ready: "In put.io"
        case let .downloading(text): "Downloading" + (text.map { ", \($0)" } ?? "")
        case .failed: "Didn't download"
        }
    }
}

extension DownloadMark.Status {
    /// The same mark without its text (where the progress already shows beside it).
    var iconOnly: Self {
        if case .downloading = self { return .downloading(nil) }
        return self
    }

    init(_ mark: SeasonMark) {
        switch mark {
        case .inPutio: self = .ready
        case let .downloading(text): self = .downloading(text)
        }
    }

    /// For a download being followed: its progress, or failed. nil once it's finished (the library has it then).
    init?(_ transfer: TrackedTransfer) {
        switch transfer.phase {
        case .failed: self = .failed
        case .completed where transfer.playableFile != nil: return nil
        default: self = .downloading(transfer.statusText)
        }
    }
}
