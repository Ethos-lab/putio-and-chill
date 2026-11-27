import AMDBCore
import SwiftUI

/// The title's age rating as an outlined badge ("PG-13"), first in a title page's meta line. Nothing when there's none.
/// It follows Dynamic Type: the text is `style` (semibold), and the padding and corners scale with it.
struct AgeBadge: View {
    let rating: AgeRating
    let style: Font.TextStyle
    /// About the text's point size at the default text size, scaled like `style`.
    @ScaledMetric private var unit: CGFloat

    init(rating: AgeRating, style: Font.TextStyle = .caption) {
        self.rating = rating
        self.style = style
        _unit = ScaledMetric(wrappedValue: 12, relativeTo: style)
    }

    var body: some View {
        Text(rating.certification)
            .font(.system(style).weight(.semibold))
            .padding(.horizontal, unit * 0.45)
            .padding(.vertical, unit * 0.12)
            .overlay(RoundedRectangle(cornerRadius: unit * 0.3, style: .continuous).strokeBorder(.white.opacity(0.7), lineWidth: 1))
            // Read as the certification itself ("PG-13"); the identifier lets tests find it.
            .accessibilityIdentifier("age-rating")
    }
}
