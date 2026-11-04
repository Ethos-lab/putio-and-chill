import AMDBCore
import AMDBKit
import SwiftUI

/// Smart Get found the episode missing or weak and its season's pack better: the question it asks.
struct SeasonQuestion: Identifiable {
    let id = UUID()
    let offer: SeasonOffer
    /// The episode's search, for Choose Version.
    let query: MediaQuery
    /// The episode's target: the pack is sent for it, so the episode plays once the season is in.
    let target: TransferTarget
}

extension View {
    /// "Episode 1 isn't available. Download all of Season 1 instead?" with Download Season, Download Episode Anyway
    /// (when there is one), Choose Version and Cancel. `chooseVersion` opens Versions for the episode with a note
    /// (why, or nil).
    func seasonQuestion(_ question: Binding<SeasonQuestion?>,
                        chooseVersion: @escaping (SeasonQuestion, String?) -> Void) -> some View {
        modifier(SeasonQuestionDialog(question: question, chooseVersion: chooseVersion))
    }
}

private struct SeasonQuestionDialog: ViewModifier {
    @Binding var question: SeasonQuestion?
    let chooseVersion: (SeasonQuestion, String?) -> Void
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.confirmationDialog(question?.offer.title ?? "", isPresented: Binding(
            get: { question != nil }, set: { if !$0 { question = nil } }
        ), titleVisibility: .visible, presenting: question) { asked in
            Button("Download Season \(asked.offer.season)") { send(asked.offer.pack, asked) }
            if let episode = asked.offer.episode {
                Button("Download Episode Anyway") { send(episode, asked) }
            }
            Button("Choose Version") { chooseVersion(asked, nil) }
            Button("Cancel", role: .cancel) {}
        } message: { asked in
            Text(asked.offer.detail)
        }
    }

    private func send(_ release: Release, _ asked: SeasonQuestion) {
        Task {
            switch await app.send(release, target: asked.target) {
            case .failed where app.transfers.room.presentRefusal(for: asked.target): break
            case let .failed(error): chooseVersion(asked, error.getMessage)
            case let .already(already): chooseVersion(asked, already.userMessage)
            default: break
            }
        }
    }
}
