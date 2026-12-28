import AMDBCore
import AMDBKit
import SwiftUI

/// "Not enough space on put.io" on the TV: what could be deleted to make room, the suggestion ticked; select a row to
/// tick or untick it. Nothing is deleted until Delete & Get, and that is the only question (what went leaves put.io's
/// Trash too when it still counts there). "Don't ask again" makes room by itself from then on.
struct TVMakeRoomView: View {
    let offer: RoomOffer
    /// Called when it closes, with what to tell the user once the download was sent.
    var onFinish: (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var session: RoomSession?
    @State private var dontAskAgain = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                TVPageHeader(title: offer.headline, subtitle: offer.message).padding(.bottom, 10)
                if let session { content(session) } else { ProgressView() }
            }
            .padding(TVMetrics.edge)
            .frame(maxWidth: 1500, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .tvPageBackground()
        .task { if session == nil { session = app.transfers.room.session(for: offer) } }
        .onExitCommand { if !isWorking { close(nil) } }
    }

    private var isWorking: Bool {
        if case .working = session?.phase { return true }
        return false
    }

    private func close(_ message: String?) {
        if session?.deleted.isEmpty == false { Task { await app.library.refresh(afterChanges: true) } }
        onFinish(message)
        dismiss()
    }

    @ViewBuilder private func content(_ session: RoomSession) -> some View {
        switch session.phase {
        case .choosing: choosing(session)
        case let .working(text):
            HStack(spacing: 20) { ProgressView(); Text(text).font(.system(size: 26)) }.padding(.top, 30)
        case let .done(message): ProgressView().task { close(message) }
        case let .failed(message):
            Text(message).font(.system(size: 26, weight: .semibold))
            Button("OK") { close(nil) }.tvPill().padding(.top, 20)
        }
    }

    @ViewBuilder private func choosing(_ session: RoomSession) -> some View {
        if let explanation = offer.explanation {
            Text(explanation).font(.system(size: 26, weight: .semibold))
            Button("OK") { close(nil) }.tvPill().padding(.top, 20)
        } else {
            Text("Delete these to make room? The ones unseen longest go first. " + MakeRoomText.trashNote)
                .font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
            HStack(spacing: 30) {
                Button(role: .destructive) {
                    if dontAskAgain { app.makeRoomWithoutAsking() }
                    Task { await session.confirm() }
                } label: {
                    Text(deleteLabel)
                }
                .tvPill()
                .disabled(!session.canDelete)
                Button("Cancel") { close(nil) }.tvPill()
                Text("Frees \(RoomFormat.bytes(session.freed)) · needs \(RoomFormat.bytes(offer.needed))")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(session.isEnough ? .green : .red)
            }
            .padding(.vertical, 10)
            Button { dontAskAgain.toggle() } label: {
                Label("Don't ask again, delete like this automatically", systemImage: dontAskAgain ? "checkmark.square.fill" : "square")
                    .font(.system(size: 24, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .tvRow()
            .accessibilityAddTraits(dontAskAgain ? .isSelected : [])
            .accessibilityIdentifier("makeRoom.dontAskAgain")
            .padding(.bottom, 10)
            ForEach(session.candidates) { candidate in
                Button { session.toggle(candidate.id) } label: {
                    row(candidate, selected: session.selection.contains(candidate.id))
                }
                .tvRow()
            }
        }
    }

    private var deleteLabel: String {
        if case .retry = offer.action { return "Delete & Retry" }
        return "Delete & Get"
    }

    private func row(_ candidate: RoomCandidate, selected: Bool) -> some View {
        HStack(spacing: 24) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 32))
            RemoteImage(path: candidate.posterPath, size: "w185", seed: candidate.title)
                .frame(width: 60, height: 90).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                Text([candidate.title, candidate.detail].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 26, weight: .semibold)).lineLimit(1)
                Text(status(candidate)).font(.system(size: 20)).opacity(0.7)
            }
            Spacer()
            Text(RoomFormat.bytes(candidate.size)).font(.system(size: 24, weight: .semibold))
        }
    }

    private func status(_ candidate: RoomCandidate) -> String {
        candidate.seenText()
    }
}

extension View {
    /// Shows the make-room page the app asked for (Get & Watch, a retry), and its result in the corner.
    func tvMakeRoomCover(_ app: AppModel, router: TVRouter) -> some View {
        // Never over a Kids profile: it lists the account's files, and Kids gets nothing.
        fullScreenCover(item: Binding(get: { app.isKidsActive ? nil : app.transfers.room.offer }, set: { app.transfers.room.offer = $0 })) { offer in
            TVMakeRoomView(offer: offer) { message in
                if let message { router.notice = message }
            }
            .environment(app)
            .environment(router)
        }
    }
}

/// Tries failed downloads again: one, or (`transfer` nil) every one that can be. Those that failed for lack of space
/// ask about making room first, once for all of them.
struct TVRetryDownloadButton: View {
    let transfer: TrackedTransfer?
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var working = false

    var body: some View {
        Button {
            Task {
                working = true
                defer { working = false }
                await router.retryDownloads(transfer.map { [$0.id] }, app: app)
            }
        } label: { Label(transfer == nil ? "Retry All" : "Retry", systemImage: "arrow.clockwise") }
        .disabled(working)
        .accessibilityIdentifier(transfer == nil ? "downloads.retryAll" : "download.retry")
    }
}

extension TVRouter {
    /// Retries failed downloads (nil: all of them) and says how it went; the make-room question speaks for itself.
    func retryDownloads(_ ids: [Int64]?, app: AppModel) async {
        // Downloads are the account's: never from a Kids profile.
        guard !app.isKidsActive else { return }
        if case let .message(message) = await app.transfers.retryFailed(ids) { withAnimation { notice = message } }
    }
}
