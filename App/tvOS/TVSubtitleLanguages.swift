import AMDBKit
import SwiftUI

/// "Subtitle Languages" on Apple TV: the languages in order. Select one to move it up or down or remove it; Add
/// Language for more. Empty is Off.
struct TVSubtitleLanguagesView: View {
    @Binding var languages: [String]
    @State private var editing: String?

    var body: some View {
        List {
            Section {
                if languages.isEmpty { Text("Off").foregroundStyle(TVMetrics.secondaryText) }
                ForEach(Array(languages.enumerated()), id: \.element) { index, code in
                    Button { editing = code } label: {
                        LabeledContent(TVSettingsView.languageName(code), value: "\(index + 1)")
                    }
                    .accessibilityIdentifier("subtitle-language-\(code)")
                }
                NavigationLink("Add Language") {
                    TVAddSubtitleLanguage(languages: $languages)
                }
                .accessibilityIdentifier("subtitle-languages-add")
            } footer: {
                Text("Subtitles turn on in the first of these that a video has.")
            }
        }
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
        .navigationTitle("Subtitle Languages")
        .modifier(TVBackGoesUp())
        .confirmationDialog(editing.map(TVSettingsView.languageName) ?? "", isPresented: Binding(
            get: { editing != nil }, set: { if !$0 { editing = nil } }), titleVisibility: .visible) {
            if let code = editing, let index = languages.firstIndex(of: code) {
                if index > 0 { Button("Move Up") { languages = SubtitleLanguages.moving(languages, from: index, by: -1) } }
                if index < languages.count - 1 { Button("Move Down") { languages = SubtitleLanguages.moving(languages, from: index, by: 1) } }
                Button("Remove", role: .destructive) { languages.remove(at: index) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// The languages not in the list yet; choosing one adds it at the end and goes back.
private struct TVAddSubtitleLanguage: View {
    @Binding var languages: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(TVSettingsView.languages.filter { !languages.contains($0.code) }, id: \.code) { language in
            Button(language.name) {
                languages = SubtitleLanguages.clean(languages + [language.code])
                dismiss()
            }
        }
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
        .navigationTitle("Add Language")
        .modifier(TVBackGoesUp())
    }
}
