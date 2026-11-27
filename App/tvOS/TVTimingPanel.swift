import AMDBKit
import SwiftUI

/// Subtitle timing on Apple TV, over the video (both players): the offset ("In sync", "−10.0 s"), updating as you
/// step, then −5 s … +5 s and Reset in one row. Focus starts on −5 s, so two clicks move subtitles 10 s earlier. It
/// stays open until Menu; playback and the shifted subtitles go on under it, and Play/Pause still works.
struct TVTimingPanel: View {
    let finder: SubtitleFinder
    /// Play/Pause on the remote still plays and pauses the video under the panel.
    let onPlayPause: () -> Void
    let onClose: () -> Void
    @FocusState private var focused: String?

    private var offset: Double { finder.choice?.offset ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .firstTextBaseline, spacing: 28) {
                Label("Timing", systemImage: "timer").font(.system(size: 30, weight: .semibold))
                Text(SubtitleTiming.label(offset))
                    .font(.system(size: 38, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.2), value: offset)
                    .accessibilityIdentifier("timing-offset")
                Spacer(minLength: 0)
                if let choice = finder.choice, !choice.isOff {
                    Text(source(choice)).font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText).lineLimit(1)
                }
            }
            HStack(spacing: 16) {
                ForEach(SubtitleTiming.steps, id: \.self) { step in
                    Button(SubtitleTiming.stepTitle(step)) { Task { await finder.shiftTiming(by: step) } }
                        .buttonStyle(TVPanelTabStyle(selected: false))
                        .font(.system(size: 26, weight: .semibold).monospacedDigit())
                        .focused($focused, equals: Self.id(step))
                        .accessibilityIdentifier("timing-step-\(String(format: "%g", step))")
                        .accessibilityLabel(SubtitleTiming.spokenStep(step))
                }
                Button { Task { await finder.resetTiming() } } label: {
                    Label("Reset", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(TVPanelTabStyle(selected: false))
                .font(.system(size: 26, weight: .semibold))
                .focused($focused, equals: "reset")
                .accessibilityIdentifier("timing-reset")
            }
            Text("Earlier if subtitles come after the voices, later if they come before. Menu to close.")
                .font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText)
        }
        .padding(40)
        .frame(maxWidth: 1300, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
        .padding(.top, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .defaultFocus($focused, Self.id(SubtitleTiming.steps[0]))
        .onPlayPauseCommand { onPlayPause() }
        .onExitCommand { onClose() }
        // Subtitles went off while open (a load failure): nothing left to time.
        .onChange(of: finder.isShowing) { _, showing in if !showing { onClose() } }
    }

    private static func id(_ step: Double) -> String { "step\(step)" }

    /// "French · put.io".
    private func source(_ choice: SubtitleChoice) -> String {
        let code = SubtitleMenu.language(choice.language)
        let name = code.map(TVSettingsView.languageName) ?? choice.language
        let short = name.components(separatedBy: " (").first ?? name
        return "\(short) · \(choice.putioKey == nil ? SubtitleMenu.openSubtitles : finder.sourceName)"
    }
}
