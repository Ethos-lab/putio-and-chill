import AMDBKit
import SwiftUI
import UIKit

/// Go to Time on Apple TV, over the video (both players): a field for the time ("1:05:30", or "45" for 45 minutes),
/// with where playback is and how long the video is. A valid time goes there and closes; Menu closes without going
/// anywhere. Playback goes on under it, and Play/Pause still works.
struct TVGoToTimePanel: View {
    /// Where playback is now (read once a second while the panel is open).
    let position: @MainActor () -> Double
    let duration: Double
    /// A valid time, in seconds (the player clamps it to the video).
    let onGo: (Double) -> Void
    let onPlayPause: () -> Void
    let onClose: () -> Void
    @State private var text = ""
    @State private var invalid = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .firstTextBaseline, spacing: 28) {
                Label("Go to Time", systemImage: "clock").font(.system(size: 30, weight: .semibold))
                Spacer(minLength: 0)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(positionLine(position()))
                        .font(.system(size: 26, weight: .medium).monospacedDigit())
                        .foregroundStyle(TVMetrics.secondaryText)
                        .accessibilityIdentifier("go-to-time-now")
                }
            }
            HStack(spacing: 20) {
                TVTimeField(text: $text, onDone: go)
                    .frame(width: 460, height: 90)
                    .focused($fieldFocused)
                    .accessibilityIdentifier("go-to-time-field")
                Button { go(text) } label: {
                    Label("Go", systemImage: "arrow.right")
                }
                .buttonStyle(TVPanelTabStyle(selected: false))
                .font(.system(size: 26, weight: .semibold))
                .accessibilityIdentifier("go-to-time-go")
            }
            Text("Type 1:05:30, or 45 for 45 minutes. Menu to close.")
                .font(.system(size: 22))
                .foregroundStyle(invalid ? Color.yellow : TVMetrics.secondaryText)
        }
        .padding(40)
        .frame(maxWidth: 1300, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
        .padding(.top, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .defaultFocus($fieldFocused, true)
        .onPlayPauseCommand { onPlayPause() }
        .onExitCommand { onClose() }
        .onChange(of: text) { _, _ in invalid = false }
    }

    /// "0:41 of 2:00:00".
    private func positionLine(_ seconds: Double) -> String {
        let now = Format.clock(Int(max(0, seconds)))
        return duration > 0 ? "\(now) of \(Format.clock(Int(duration)))" : now
    }

    /// A time goes there and closes; anything else turns the hint yellow and keeps the panel open.
    private func go(_ entry: String) {
        guard let seconds = TimeEntry.seconds(from: entry) else {
            invalid = true
            fieldFocused = true
            return
        }
        onGo(seconds)
    }
}

/// The time field: UIKit's, whose keyboard Done is heard (SwiftUI's `onSubmit` isn't called by it on tvOS). Done goes
/// to the time typed; Menu just closes the keyboard.
private struct TVTimeField: UIViewRepresentable {
    @Binding var text: String
    let onDone: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "1:05:30"
        // Digits and the colon (a number pad alone has no colon for 1:05:30).
        field.keyboardType = .numbersAndPunctuation
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = .done
        field.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: TVTimeField
        init(_ parent: TVTimeField) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            let entry = field.text ?? ""
            parent.text = entry
            parent.onDone(entry)
            return true
        }
    }
}
