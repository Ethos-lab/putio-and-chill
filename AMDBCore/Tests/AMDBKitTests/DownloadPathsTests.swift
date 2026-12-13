import Testing
@testable import AMDBKit

@Suite struct DownloadPathsTests {
    let home = "/var/mobile/Containers/Data/Application/AAAA"

    @Test func storesFromLibraryEvenWhenTheSystemAddsPrivate() {
        let location = "/private/var/mobile/Containers/Data/Application/AAAA/Library/com.apple.UserManagedAssets.X1/Dune_123.movpkg"
        #expect(DownloadPaths.stored(location: location, home: home) == "Library/com.apple.UserManagedAssets.X1/Dune_123.movpkg")
    }

    @Test func storesPlainHomeRelativePaths() {
        #expect(DownloadPaths.stored(location: home + "/Library/a/b.movpkg", home: home) == "Library/a/b.movpkg")
    }

    @Test func resolvesRelativePathsUnderTheCurrentHome() {
        #expect(DownloadPaths.resolve(stored: "Library/a/b.movpkg", home: home) == home + "/Library/a/b.movpkg")
    }

    /// Records saved by older builds hold an absolute path, often from a container that has since moved.
    @Test func resolvesOldAbsolutePathsIntoTheCurrentContainer() {
        let old = "/private/var/mobile/Containers/Data/Application/OLD/Library/com.apple.UserManagedAssets.X1/Dune_123.movpkg"
        #expect(DownloadPaths.resolve(stored: old, home: home) == home + "/Library/com.apple.UserManagedAssets.X1/Dune_123.movpkg")
    }

    @Test func leavesUnknownAbsolutePathsAlone() {
        #expect(DownloadPaths.resolve(stored: "/tmp/x.movpkg", home: home) == "/tmp/x.movpkg")
    }

    // MARK: The Mac app (sandboxed): its home is a container inside the user's Library

    let macHome = "/Users/amir/Library/Containers/app.amdb.ios/Data"

    @Test func macPathsRoundTrip() {
        let original = macHome + "/Library/Originals/10.mkv"
        let stored = DownloadPaths.stored(location: original, home: macHome)
        #expect(stored == "Library/Originals/10.mkv")
        #expect(DownloadPaths.resolve(stored: stored, home: macHome) == original)
        let package = macHome + "/Library/com.apple.UserManagedAssets.X1/Dune_1.movpkg"
        #expect(DownloadPaths.resolve(stored: DownloadPaths.stored(location: package, home: macHome), home: macHome) == package)
    }

    /// Mac builds before 61 saved the path from the user's home folder.
    @Test func macPathsSavedByOlderBuildsResolve() {
        #expect(DownloadPaths.resolve(stored: "Library/Containers/app.amdb.ios/Data/Library/Originals/10.mkv", home: macHome)
            == macHome + "/Library/Originals/10.mkv")
        #expect(DownloadPaths.resolve(stored: "/Users/amir/Library/Containers/app.amdb.ios/Data/Library/Originals/10.mkv", home: macHome)
            == macHome + "/Library/Originals/10.mkv")
    }

    @Test func iOSPathsRoundTrip() {
        let package = home + "/Library/com.apple.UserManagedAssets.X1/Dune_1.movpkg"
        #expect(DownloadPaths.resolve(stored: DownloadPaths.stored(location: package, home: home), home: home) == package)
        let original = home + "/Library/Originals/7.avi"
        #expect(DownloadPaths.resolve(stored: DownloadPaths.stored(location: original, home: home), home: home) == original)
    }

    /// A location from a container the app no longer has (another install) still saves relative to its home.
    @Test func storesFromAnotherContainer() {
        let old = "/private/var/mobile/Containers/Data/Application/OLD/Library/Originals/7.avi"
        #expect(DownloadPaths.stored(location: old, home: home) == "Library/Originals/7.avi")
    }
}
