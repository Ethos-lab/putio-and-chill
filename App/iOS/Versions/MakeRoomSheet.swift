import AMDBCore
import AMDBKit
import SwiftUI

/// "Not enough space on put.io": what could be deleted to make room, with the suggestion ticked. Nothing is deleted
/// until Delete & Get, and that is the only question: when put.io still counts the deleted items in its Trash, exactly
/// those are removed there too. "Don't ask again" makes room by itself from then on (Settings → Smart Get).
struct MakeRoomSheet: View {
    let offer: RoomOffer
    /// Called when it closes, with what to tell the user once the download was sent ("Freed 9.8 GB · Getting Dune").
    var onFinish: (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var session: RoomSession?
    @State private var dontAskAgain = false

    var body: some View {
        NavigationStack {
            Group {
                if let session { content(session) } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.sheet)
            .navigationTitle("Make Room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close(nil) }.disabled(isWorking).accessibilityIdentifier("makeRoom.cancel")
                }
            }
        }
        .presentationBackground(Theme.sheet)
        .interactiveDismissDisabled(isWorking)
        .task { if session == nil { session = app.transfers.room.session(for: offer) } }
    }

    private var isWorking: Bool {
        if case .working = session?.phase { return true }
        return false
    }

    private func close(_ message: String?) {
        // Something went: the library reads put.io again (what went is already off the screen).
        if session?.deleted.isEmpty == false { Task { await app.library.refresh(afterChanges: true) } }
        onFinish(message)
        dismiss()
    }

    @ViewBuilder private func content(_ session: RoomSession) -> some View {
        switch session.phase {
        case .choosing: choosing(session)
        case let .working(text):
            VStack(spacing: 12) {
                ProgressView()
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.top, 80)
        case let .done(message): ProgressView().padding(.top, 80).task { close(message) }
        case let .failed(message):
            VStack(alignment: .leading, spacing: 16) {
                Text(message).font(.body).accessibilityIdentifier("makeRoom.message")
                Button("OK") { close(nil) }.buttonStyle(.primaryPill)
            }
            .padding(20)
        }
    }

    private func choosing(_ session: RoomSession) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(offer.headline).font(.title3.weight(.bold))
                        Text(offer.message).font(.subheadline).foregroundStyle(.white.opacity(0.8))
                            .accessibilityIdentifier("makeRoom.message")
                        if let explanation = offer.explanation {
                            Text(explanation).font(.subheadline).foregroundStyle(Theme.poor).padding(.top, 4)
                        } else {
                            Text("Delete these to make room? The ones unseen longest go first.")
                                .font(.subheadline).foregroundStyle(.white.opacity(0.8)).padding(.top, 4)
                        }
                    }
                    ForEach(session.candidates) { candidate in
                        Button { session.toggle(candidate.id) } label: {
                            RoomCandidateRow(candidate: candidate, selected: session.selection.contains(candidate.id))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("makeRoom.row.\(candidate.id)")
                        .accessibilityAddTraits(session.selection.contains(candidate.id) ? .isSelected : [])
                    }
                }
                .padding(20)
            }
            if offer.canMakeRoom { footer(session) } else {
                Button("OK") { close(nil) }.buttonStyle(.primaryPill).padding(20)
            }
        }
    }

    private func footer(_ session: RoomSession) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("Frees \(RoomFormat.bytes(session.freed))").font(.subheadline.weight(.semibold))
                    .foregroundStyle(session.isEnough ? Theme.good : Theme.poor)
                    .accessibilityIdentifier("makeRoom.freed")
                Spacer()
                Text("Needs \(RoomFormat.bytes(offer.needed))").font(.subheadline).foregroundStyle(.secondary)
            }
            Toggle("Don't ask again, delete like this automatically", isOn: $dontAskAgain)
                .font(.subheadline)
                .tint(Theme.good)
                .accessibilityIdentifier("makeRoom.dontAskAgain")
            Button(role: .destructive) {
                if dontAskAgain { app.makeRoomWithoutAsking() }
                Task { await session.confirm() }
            } label: {
                Text(deleteLabel).foregroundStyle(Theme.poor).frame(maxWidth: .infinity)
            }
            .buttonStyle(.primaryPill)
            .tint(Theme.poor)
            .disabled(!session.canDelete)
            .accessibilityIdentifier("makeRoom.delete")
            Text(MakeRoomText.trashNote).font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(.ultraThinMaterial)
    }

    private var deleteLabel: String {
        if case .retry = offer.action { return "Delete & Retry" }
        return "Delete & Get"
    }
}

/// One title that could go: poster, what it is, its size, whether it was watched, and when put.io got it.
private struct RoomCandidateRow: View {
    let candidate: RoomCandidate
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(selected ? Theme.poor : .white.opacity(0.4))
            RemoteImage(path: candidate.posterPath, size: "w185", seed: candidate.title)
                .frame(width: 40, height: 60).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let detail = candidate.detail { Text(detail).font(.caption).foregroundStyle(.white.opacity(0.75)) }
                Text(RoomCandidateRow.status(candidate)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(RoomFormat.bytes(candidate.size)).font(.caption.monospacedDigit().weight(.semibold))
        }
        .padding(10)
        .background(.white.opacity(selected ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    static func status(_ candidate: RoomCandidate) -> String {
        candidate.seenText()
    }
}

/// Tries failed downloads again: one, or (`transfer` nil) every one that can be. Those that failed for lack of space
/// ask about making room first, once for all of them.
struct RetryDownloadButton<Content: View>: View {
    let transfer: TrackedTransfer?
    @ViewBuilder let label: () -> Content
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @State private var working = false

    var body: some View {
        Button {
            Task {
                working = true
                defer { working = false }
                await router.retryDownloads(transfer.map { [$0.id] }, app: app)
            }
        } label: { label() }
        .disabled(working)
        .accessibilityIdentifier(transfer == nil ? "downloads.retryAll" : "download.retry.\(transfer?.pending.title ?? "")")
    }
}

extension RetryDownloadButton where Content == Label<Text, Image> {
    init(transfer: TrackedTransfer) {
        self.init(transfer: transfer) { Label("Retry", systemImage: "arrow.clockwise") }
    }
    static var all: Self { Self(transfer: nil) { Label("Retry All", systemImage: "arrow.clockwise") } }
}

extension Router {
    /// Retries failed downloads (nil: all of them) and says how it went; the make-room question speaks for itself.
    func retryDownloads(_ ids: [Int64]?, app: AppModel) async {
        // Downloads are the account's: never from a Kids profile.
        guard !app.isKidsActive else { return }
        if case let .message(message) = await app.transfers.retryFailed(ids) { withAnimation { toast = message } }
        // The banner said it failed; it's on its way again (or the question is up).
        if let failed = banner, case .failed = failed, ids?.contains(failed.transfer.id) ?? true { withAnimation { banner = nil } }
    }
}

extension View {
    /// Shows the make-room confirmation the app asked for (Get & Watch, a retry), and its result as a toast.
    func makeRoomSheet(_ app: AppModel, router: Router) -> some View {
        // Never over a Kids profile: it lists the account's files, and Kids gets nothing.
        sheet(item: Binding(get: { app.isKidsActive ? nil : app.transfers.room.offer }, set: { app.transfers.room.offer = $0 })) { offer in
            MakeRoomSheet(offer: offer) { message in
                if let message { router.toast = message }
            }
            .environment(app)
        }
    }
}
