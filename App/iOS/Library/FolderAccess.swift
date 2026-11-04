import AMDBKit
import Foundation
import UIKit

/// Bookmarks and security-scoped access for folders picked in the Files app (`SourceRegistry.addFolder`), and the
/// app's own Documents folder ("On This iPhone"; not on the Mac). iOS and iPadOS keep the picked folder's access in a plain bookmark;
/// the Mac app (sandboxed) needs a security-scoped one, read-only.
struct FolderAccess: FolderAccessing {
    let documentsName: String

    @MainActor init() {
        #if targetEnvironment(macCatalyst)
        documentsName = "On This Mac"
        #else
        documentsName = UIDevice.current.userInterfaceIdiom == .pad ? "On This iPad" : "On This iPhone"
        #endif
    }

    /// None on the Mac: the app's Documents folder is inside its sandbox container there, where nobody would put a
    /// video (folders are added with Add Folder instead).
    var documents: URL? {
        #if targetEnvironment(macCatalyst)
        nil
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        #endif
    }

    /// Made while the picker's access is held (the URL it hands over is security-scoped).
    func bookmark(for url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if targetEnvironment(macCatalyst)
        return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                    includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    /// Where the bookmark points now. When the system says it's stale, a new one is made from the resolved URL (with
    /// its access held); if that fails the old one still works this time and is tried again next time.
    func resolve(_ bookmark: Data) throws -> FolderLocation { try resolve(bookmark, mounting: true) }

    /// `mounting` false (a library refresh): on the Mac a server volume that isn't mounted stays unmounted (mounting
    /// can wait on the server or ask for a sign-in), so the folder shows "Reconnect the server in Finder" instead. It
    /// can block either way while the system looks for the volume: `FolderSource` calls it on `FolderIO`'s queue.
    func resolve(_ bookmark: Data, mounting: Bool) throws -> FolderLocation {
        var stale = false
        #if targetEnvironment(macCatalyst)
        var options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        if !mounting { options.insert(.withoutMounting) }
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        let url = try URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        return FolderLocation(url: url, refreshed: stale ? try? self.bookmark(for: url) : nil)
    }

    func startAccess(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }

    func stopAccess(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}
