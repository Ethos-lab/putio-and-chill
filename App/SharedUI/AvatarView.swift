import AMDBKit
import SwiftUI

/// A profile's picture: its photo, or its icon on its own gradient.
struct AvatarView: View {
    let profile: Profile
    var photo: Data?
    var size: CGFloat

    var body: some View {
        ZStack {
            if profile.isGuest {
                // The built-in Guest: a plain figure on grey, unlike any profile's icon.
                LinearGradient(colors: [Color(white: 0.55), Color(white: 0.3)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: size * 0.04, y: size * 0.02)
            } else if let photo, let photoAt = profile.picture.photoAt,
               let image = Self.image(photo, key: "\(profile.id)|\(photoAt.timeIntervalSinceReferenceDate)|\(photo.count)") {
                image.resizable().scaledToFill()
            } else {
                let icon = ProfileIcon.named(profile.picture.icon)
                LinearGradient(colors: Self.colors(icon), startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: icon.symbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: size * 0.04, y: size * 0.02)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    static func colors(_ icon: ProfileIcon) -> [Color] {
        switch icon {
        case .popcorn: [Color(red: 1, green: 0.42, blue: 0.3), Color(red: 0.93, green: 0.2, blue: 0.36)]
        case .film: [Color(red: 0.42, green: 0.36, blue: 0.95), Color(red: 0.25, green: 0.2, blue: 0.7)]
        case .clapper: [Color(red: 0.2, green: 0.2, blue: 0.24), Color(red: 0.45, green: 0.45, blue: 0.52)]
        case .masks: [Color(red: 0.85, green: 0.3, blue: 0.9), Color(red: 0.45, green: 0.2, blue: 0.85)]
        case .tv: [Color(red: 0.15, green: 0.7, blue: 0.95), Color(red: 0.1, green: 0.4, blue: 0.85)]
        case .game: [Color(red: 0.25, green: 0.85, blue: 0.5), Color(red: 0.05, green: 0.55, blue: 0.45)]
        case .crown: [Color(red: 1, green: 0.8, blue: 0.25), Color(red: 0.95, green: 0.5, blue: 0.1)]
        case .star: [Color(red: 1, green: 0.55, blue: 0.75), Color(red: 0.95, green: 0.3, blue: 0.5)]
        case .flame: [Color(red: 1, green: 0.55, blue: 0.15), Color(red: 0.9, green: 0.15, blue: 0.1)]
        case .moon: [Color(red: 0.25, green: 0.3, blue: 0.6), Color(red: 0.1, green: 0.1, blue: 0.3)]
        case .paw: [Color(red: 0.7, green: 0.5, blue: 0.3), Color(red: 0.45, green: 0.3, blue: 0.15)]
        case .headphones: [Color(red: 0.3, green: 0.9, blue: 0.85), Color(red: 0.1, green: 0.5, blue: 0.7)]
        }
    }

    #if canImport(UIKit)
    /// Decoded photos, so a photo isn't decoded again on every redraw. Keyed by profile, photo date and size: another
    /// photo for the profile has another date (and almost surely another size).
    private static let decoded = NSCache<NSString, UIImage>()
    #endif

    static func image(_ data: Data, key: String) -> Image? {
        #if canImport(UIKit)
        if let cached = decoded.object(forKey: key as NSString) { return Image(uiImage: cached) }
        guard let image = UIImage(data: data) else { return nil }
        decoded.setObject(image, forKey: key as NSString)
        return Image(uiImage: image)
        #else
        nil
        #endif
    }
}
