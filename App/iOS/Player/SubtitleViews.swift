import AMDBCore
import AMDBKit
import SwiftUI

/// Subtitles drawn on the picture (put.io or OpenSubtitles, picked in the subtitles menu; or a track inside the file
/// on the built-in player). Sits near the bottom of the video and moves up while the controls are showing.
struct SubtitleOverlayView: View {
    let finder: SubtitleFinder
    let engine: PlayerEngine
    let videoRect: CGRect
    var style: SubtitleStyle = .standard
    /// Distance to keep clear of the screen bottom (the control bar), 0 when controls are hidden.
    let liftedBy: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let compact = videoRect.height < 400
            if case let .images(images)? = engine.embeddedSubtitle {
                // Picture subtitles (Blu-ray, DVD) go where the disc placed them on the video.
                ForEach(images.indices, id: \.self) { index in
                    let frame = images[index].frame
                    Image(decorative: images[index].image, scale: 1)
                        .resizable()
                        .frame(width: videoRect.width * frame.width, height: videoRect.height * frame.height)
                        .position(x: videoRect.minX + videoRect.width * frame.midX, y: videoRect.minY + videoRect.height * frame.midY)
                }
            } else {
                VStack {
                    Spacer()
                    if let text = currentText {
                        StyledSubtitleText(text: text, style: style, compact: compact)
                            .padding(.horizontal, 24)
                            .padding(.bottom, max(proxy.size.height - videoRect.maxY + videoRect.height * 0.06, liftedBy))
                            .animation(.easeInOut(duration: 0.2), value: liftedBy)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .allowsHitTesting(false)
    }

    private var currentText: String? {
        if case let .text(text)? = engine.embeddedSubtitle { return text }
        // On AirPlay the TV draws this subtitle from the stream: not twice.
        if engine.airPlaySubtitleRoute.drawnByReceiver { return nil }
        return engine.embeddedSubtitleID == nil ? finder.text(at: engine.position) : nil
    }
}

/// The one subtitles menu: off, put.io's tracks, or an OpenSubtitles search; plus timing for what's showing.
struct SubtitleSheet: View {
    let finder: SubtitleFinder
    var engine: PlayerEngine?
    /// The preferred subtitle languages, first ones listed first.
    var preferred: [String] = []
    var style: Binding<SubtitleStyle>?
    let onPicked: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let choice = finder.choice, !choice.isOff, finder.isShowing {
                    Section {
                        HStack {
                            Text(SubtitleTiming.label(choice.offset)).font(.headline.monospacedDigit())
                                .accessibilityIdentifier("timing-offset")
                            Spacer()
                            Button("Reset") { Task { await finder.resetTiming() } }
                                .disabled(choice.offset == 0)
                                .accessibilityIdentifier("timing-reset")
                        }
                        HStack(spacing: 6) {
                            ForEach(SubtitleTiming.steps, id: \.self) { step in
                                Button(SubtitleTiming.stepTitle(step)) { Task { await finder.shiftTiming(by: step) } }
                                    .buttonStyle(.bordered)
                                    .font(.caption.monospacedDigit())
                                    .frame(maxWidth: .infinity)
                                    .accessibilityIdentifier("timing-step-\(String(format: "%g", step))")
                                    .accessibilityLabel(step < 0 ? "Show subtitles \(String(format: "%g", -step)) seconds earlier"
                                                                 : "Show subtitles \(String(format: "%g", step)) seconds later")
                            }
                        }
                        Text("\(languageName(choice.language)) · \(choice.putioKey == nil ? SubtitleMenu.openSubtitles : finder.sourceName)")
                            .font(.caption).foregroundStyle(.secondary)
                    } header: {
                        Text("Timing").accessibilityIdentifier("subtitles-section-timing")
                    }
                }
                // AirPlay: the TV draws subtitles in its own caption style; what timing does there.
                if let engine, let note = engine.airPlaySubtitleNote ?? engine.airPlayNotice {
                    Section {
                        Label(note, systemImage: "airplayvideo")
                            .font(.footnote).foregroundStyle(.secondary)
                    } header: {
                        Text("AirPlay").accessibilityIdentifier("subtitles-section-airplay")
                    }
                }
                if let engine, engine.audioTracks.count > 1 {
                    Section {
                        ForEach(engine.audioTracks) { track in
                            Button { engine.selectAudio(id: track.id) } label: {
                                HStack {
                                    Text(track.name).foregroundStyle(.primary)
                                    Spacer()
                                    if engine.currentAudioID == track.id {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.good).fontWeight(.semibold)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("Audio").accessibilityIdentifier("subtitles-section-audio")
                    }
                }
                Section {
                    if let style {
                        NavigationLink { SubtitleStyleEditor(style: style) } label: {
                            LabeledContent("Style", value: Self.summary(style.wrappedValue))
                        }
                        .accessibilityIdentifier("subtitle-style")
                    }
                    Button { Task { engine?.selectEmbeddedSubtitle(id: nil); await finder.turnOff(); onPicked() } } label: {
                        HStack {
                            Text("Off").foregroundStyle(.primary)
                            Spacer()
                            if !finder.isShowing, engine?.embeddedSubtitleID == nil {
                                Image(systemName: "checkmark").foregroundStyle(Theme.good).fontWeight(.semibold)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("subtitle-off")
                }

                if let note = emptyNote {
                    Section { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }

                ForEach(groups) { group in
                    Section {
                        ForEach(group.options) { option in
                            Button { Task { await pick(option) } } label: { optionRow(option) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("subtitle-option-\(option.id)")
                                .disabled(finder.loadingPutioKey != nil || finder.downloadingID != nil)
                        }
                    } header: {
                        Text(group.name).accessibilityIdentifier("subtitle-row-\(group.id)")
                    }
                }

                if finder.canSearch {
                    Section {
                        Picker("Language", selection: Binding(get: { finder.language }, set: { newValue in
                            finder.language = newValue
                            Task { await finder.search() }
                        })) {
                            ForEach(SettingsView.languages, id: \.code) { language in
                                Text(language.name).tag(SubtitleFinder.openSubtitlesCode(language.code))
                            }
                        }
                        Button(SubtitleMenu.searchOpenSubtitles) { Task { await finder.search() } }
                            .accessibilityIdentifier("subtitles-search")
                        if finder.isSearching {
                            HStack { ProgressView(); Text("Searching OpenSubtitles…").foregroundStyle(.secondary) }
                        }
                    } header: {
                        Text(SubtitleMenu.openSubtitles)
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let message = finder.message { Text(message).foregroundStyle(Theme.poor) }
                            if let remaining = finder.remainingDownloads {
                                Text("\(remaining) OpenSubtitles downloads left today. Subtitles you've picked before don't count again.")
                            }
                        }
                    }
                } else {
                    Section {
                        Text("Add an OpenSubtitles API key in Settings to search for more subtitles.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } header: { Text("OpenSubtitles") }
                }
            }
            .navigationTitle((engine?.audioTracks.count ?? 0) > 1 ? "Audio & Subtitles" : "Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { if finder.canSearch, !finder.searched { await finder.searchPreferred() } }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }

    private var options: [SubtitleOption] {
        finder.putioTracks.map { SubtitleMenu.option(track: $0, sourceName: finder.sourceName) }
            + (engine?.embeddedSubtitles ?? []).map {
                SubtitleOption(source: .embedded(id: $0.id), language: $0.language, title: $0.name, origin: SubtitleMenu.inTheFile)
            }
            + finder.results.map { SubtitleMenu.option(result: $0) }
    }

    /// Above the language groups: nothing to list at all, or every preferred language searched and came back empty.
    private var emptyNote: String? {
        if finder.canSearch, finder.isSearching { return nil }
        if finder.canSearch, finder.searched, finder.results.isEmpty, finder.message == nil {
            return preferred.count > 1 ? "No subtitles found in your languages."
                : "No \(languageName(finder.language)) subtitles found for this video."
        }
        if options.isEmpty {
            return finder.canSearch ? "\(finder.sourceName) has no subtitles for this video. Search OpenSubtitles below."
                : "\(finder.sourceName) has no subtitles for this video."
        }
        return nil
    }

    private var groups: [SubtitleGroup] { SubtitleMenu.groups(options, preferred: preferred) }

    private func isOn(_ option: SubtitleOption) -> Bool {
        switch option.source {
        case let .track(key): finder.isShowing && finder.choice?.putioKey == key
        case let .openSubtitles(fileID): finder.isShowing && finder.choice?.putioKey == nil && finder.choice?.subtitleFileID == fileID
        case let .embedded(id): engine?.embeddedSubtitleID == id
        case .stream: false
        }
    }

    private func optionRow(_ option: SubtitleOption) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(option.title).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                Text(option.sourceLine).font(.caption2).foregroundStyle(option.matchesFile ? Theme.good : .secondary)
                if case let .embedded(id) = option.source, engine?.embeddedSubtitles.first(where: { $0.id == id })?.isImage == true {
                    Text("Picture subtitles: shown as in the file").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if case let .track(key) = option.source, finder.loadingPutioKey == key {
                ProgressView()
            } else if case let .openSubtitles(fileID) = option.source, finder.downloadingID == fileID {
                ProgressView()
            } else if isOn(option) {
                Image(systemName: "checkmark").foregroundStyle(Theme.good).fontWeight(.semibold)
            }
        }
        .contentShape(Rectangle())
    }

    private func pick(_ option: SubtitleOption) async {
        switch option.source {
        case let .track(key):
            if let track = finder.putioTracks.first(where: { $0.key == key }) { await pick(track) }
        case let .openSubtitles(fileID):
            if let result = finder.results.first(where: { $0.fileID == fileID }) { await pick(result) }
        case let .embedded(id):
            await finder.turnOff()
            engine?.selectEmbeddedSubtitle(id: id)
            onPicked()
            dismiss()
        case .stream:
            break
        }
    }

    static func summary(_ style: SubtitleStyle) -> String {
        let size = ["small": "Small", "medium": "Medium", "large": "Large", "extraLarge": "Extra large"][style.size.rawValue] ?? ""
        let background = ["none": "no box", "translucent": "see-through box", "solid": "solid box"][style.background.rawValue] ?? ""
        return "\(size), \(background)"
    }

    private func pick(_ track: PutioSubtitle) async {
        engine?.selectEmbeddedSubtitle(id: nil)
        await finder.choose(track)
        if finder.choice?.putioKey == track.key, finder.message == nil {
            onPicked()
            dismiss()
        }
    }

    private func pick(_ result: SubtitleResult) async {
        engine?.selectEmbeddedSubtitle(id: nil)
        await finder.choose(result)
        if finder.choice?.subtitleFileID == result.fileID, finder.message == nil {
            onPicked()
            dismiss()
        }
    }

    private func languageName(_ code: String) -> String {
        let base = code.split(separator: "-").first.map(String.init) ?? code
        return SettingsView.languages.first { $0.code == base }?.name
            ?? Locale.current.localizedString(forLanguageCode: base) ?? code
    }
}
