import UIKit

actor ImagePipeline {
    static let shared = ImagePipeline()

    private let cache = NSCache<NSURL, UIImage>()
    private var palettes: [URL: AmbientPalette] = [:]

    /// A dropped connection or a busy server gets one more try a second later (the card would otherwise stay blank
    /// until it scrolls away and back); a picture that isn't there (404) doesn't.
    func image(for url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        for attempt in 1...2 {
            if attempt > 1 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return nil }
            }
            guard let (data, response) = try? await URLSession.shared.data(from: url) else { continue }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            if status >= 500 { continue }
            guard status < 400, let image = UIImage(data: data) else { return nil }
            let prepared = await image.byPreparingForDisplay() ?? image
            cache.setObject(prepared, forKey: url as NSURL)
            return prepared
        }
        return nil
    }

    func palette(for url: URL) async -> AmbientPalette? {
        if let hit = palettes[url] { return hit }
        guard let cgImage = await image(for: url)?.cgImage else { return nil }
        let palette = AmbientPalette.extract(from: cgImage)
        palettes[url] = palette
        return palette
    }
}
