import AMDBKit
import SwiftUI

/// "Subtitle Languages": the preferred languages in order. Drag to reorder, swipe to remove, Add Language for more.
/// Empty is Off.
struct SubtitleLanguagesEditor: View {
    @Binding var languages: [String]

    var body: some View {
        Section {
            if languages.isEmpty {
                Text("Off").foregroundStyle(.secondary)
            }
            ForEach(languages, id: \.self) { code in
                Text(Self.name(code))
            }
            .onMove { languages.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { languages.remove(atOffsets: $0) }
            Menu {
                ForEach(SettingsView.languages.filter { !languages.contains($0.code) }, id: \.code) { language in
                    Button(language.name) { languages = SubtitleLanguages.clean(languages + [language.code]) }
                }
            } label: {
                Label("Add Language", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("subtitle-languages-add")
        } header: {
            Text("Subtitle Languages")
        } footer: {
            Text("Subtitles turn on in the first of these that a video has. Drag to change the order.")
        }
    }

    static func name(_ code: String) -> String {
        SettingsView.languages.first { $0.code == code }?.name ?? SubtitleMenu.displayName(code)
    }
}
