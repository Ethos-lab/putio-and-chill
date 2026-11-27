import AMDBCore
import SwiftUI

/// The title's age rating as an outlined badge ("PG-13"), first in a title page's meta line. Nothing when there's none.
struct AgeBadge: View {
    let rating: AgeRating
    var fontSize: CGFloat = 12

    var body: some View {
        Text(rating.certification)
            .font(.system(size: fontSize, weight: .semibold))
            .padding(.horizontal, fontSize * 0.45)
            .padding(.vertical, fontSize * 0.12)
            .overlay(RoundedRectangle(cornerRadius: fontSize * 0.3, style: .continuous).strokeBorder(.white.opacity(0.7), lineWidth: 1))
            // Read as the certification itself ("PG-13"); the identifier lets tests find it.
            .accessibilityIdentifier("age-rating")
    }
}
