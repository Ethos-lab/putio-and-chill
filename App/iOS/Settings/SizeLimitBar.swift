import AMDBKit
import SwiftUI

/// Max size as a bar: any whole GB up to 80 and No limit at the end, locking on to 5, 10, 20, 40 and 80. The − and +
/// go one GB at a time where the bar is too fine for a finger.
struct SizeLimitBar: View {
    @Binding var limit: Double?
    /// Where the finger is while dragging (the handle settles on the size when it's let go).
    @State private var dragged: Double?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Stepper {
                HStack {
                    Text("Max size")
                    Spacer()
                    Text(SizeLimit.text(limit)).foregroundStyle(.secondary).monospacedDigit()
                        .contentTransition(.numericText())
                }
            } onIncrement: {
                limit = SizeLimit.more(than: limit)
            } onDecrement: {
                limit = SizeLimit.less(than: limit)
            }
            .accessibilityValue(SizeLimit.text(limit))
            .accessibilityIdentifier("settings.maxSize")
            Slider(value: Binding(get: { dragged ?? SizeLimit.position(of: limit) }, set: { place in
                dragged = place
                let next = SizeLimit.limit(at: place)
                if next != limit { limit = next }
            }), in: 0...1) { editing in
                if !editing { withAnimation(.snappy(duration: 0.15)) { dragged = nil } }
            }
            .accessibilityLabel("Max size")
            .accessibilityValue(SizeLimit.text(limit))
            .accessibilityIdentifier("settings.maxSizeBar")
            marks
        }
        .padding(.vertical, 4)
        .opacity(isEnabled ? 1 : 0.4)
        // A click as it locks on.
        .sensoryFeedback(.selection, trigger: limit) { _, new in
            dragged != nil && (new == nil || SizeLimit.marks.contains(new ?? 0))
        }
    }

    /// The marks under the bar; tapping one goes there. The handle's middle travels half its width in from both ends.
    private var marks: some View {
        GeometryReader { space in
            let inset: CGFloat = 14
            ForEach(SizeLimit.marks + [.infinity], id: \.self) { mark in
                let value: Double? = mark == .infinity ? nil : mark
                Button { withAnimation(.snappy(duration: 0.2)) { limit = value } } label: {
                    VStack(spacing: 2) {
                        Capsule().frame(width: 2, height: 5)
                        Text(value.map { "\(Int($0))" } ?? "\u{221E}").font(.caption2.monospacedDigit())
                    }
                    .foregroundStyle(value == limit ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .frame(width: 36, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                .position(x: inset + (space.size.width - inset * 2) * SizeLimit.position(of: value), y: 12)
            }
        }
        .frame(height: 24)
    }
}
