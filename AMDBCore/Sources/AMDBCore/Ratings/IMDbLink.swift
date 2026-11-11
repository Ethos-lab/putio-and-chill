import Foundation

/// Links to IMDb's public pages. "Rate on IMDb" is a plain link to the title's page (the IMDb app opens it when it's
/// installed): the app never signs in to IMDb or writes to it.
public enum IMDbLink {
    /// `https://www.imdb.com/title/<tt>/` for a title id (`tt` and digits only); nil for anything else.
    public static func titleURL(_ tt: String) -> URL? {
        guard tt.hasPrefix("tt"), tt.utf8.count > 2, tt.utf8.dropFirst(2).allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return URL(string: "https://www.imdb.com/title/\(tt)/")
    }
}
