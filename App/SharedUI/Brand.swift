import SwiftUI

/// Arcana's look: the hand of cards and the wordmark. The icons and the wordmark's outline come from brand/make.py.
enum Brand {
    static let name = "Arcana"
    static let ink = Color(red: 0.012, green: 0.161, blue: 0.149)
    static let amber = Color(red: 0.910, green: 0.631, blue: 0.278)
    static let cream = Color(red: 1, green: 0.965, blue: 0.894)
    static let card = Color(red: 0.961, green: 0.918, blue: 0.847)
    static let teal = Color(red: 0.090, green: 0.518, blue: 0.435)
    static let brown = Color(red: 0.596, green: 0.302, blue: 0.106)

    /// Behind an account's initial.
    static let gradient = LinearGradient(colors: [amber, brown], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Three cards, the middle one with the play button. The gap around the middle card is see-through, so it sits on any
/// background. `deals`: the cards fan out from one pile when it appears (not with Reduce Motion).
struct ArcanaMark: View {
    let height: CGFloat
    var deals = false
    @State private var fanned = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The artwork's units: the mark is 332.8 × 231.4, a card 117.2 × 188.5 with its middle 12 above the mark's.
        let unit = height / 231.4
        let open = fanned || !deals || reduceMotion
        ZStack {
            side(Brand.teal, open ? -1 : 0, unit)
            side(Brand.amber, open ? 1 : 0, unit)
            RoundedRectangle(cornerRadius: 26.2 * unit)
                .frame(width: 141 * unit, height: 212.3 * unit)
                .blendMode(.destinationOut)
            RoundedRectangle(cornerRadius: 14.3 * unit).fill(Brand.card)
                .frame(width: 117.2 * unit, height: 188.5 * unit)
            PlayTriangle()
                .fill(Brand.amber)
                .stroke(Brand.amber, style: StrokeStyle(lineWidth: 11.8 * unit, lineJoin: .round))
                .frame(width: 68 * unit, height: 74.8 * unit)
                .offset(x: 5.4 * unit)
        }
        .offset(y: -9.4 * unit)
        .frame(width: 332.8 * unit, height: height)
        .compositingGroup()
        .onAppear { withAnimation(.spring(response: 0.7, dampingFraction: 0.72).delay(0.25)) { fanned = true } }
        .accessibilityHidden(true)
    }

    private func side(_ color: Color, _ turn: CGFloat, _ unit: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 14.3 * unit).fill(color)
            .frame(width: 117.2 * unit, height: 188.5 * unit)
            .rotationEffect(.degrees(27 * turn))
            .offset(x: 76.3 * turn * unit, y: 18.3 * abs(turn) * unit)
    }
}

private struct PlayTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: rect.origin)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// The name in its own lettering, `height` from the top of the A to the baseline. In the text color around it.
struct ArcanaWordmark: View {
    let height: CGFloat

    var body: some View {
        Image("Wordmark").resizable().scaledToFit()
            .frame(height: height)
            .accessibilityLabel(Brand.name)
            .accessibilityAddTraits(.isHeader)
    }
}
