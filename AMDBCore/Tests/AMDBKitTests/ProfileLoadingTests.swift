import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// A device with put.io and no profile remembered shows "Getting your profiles…" instead of Home, then
/// "Who's watching?"; a read that fails says so (Try Again) rather than leaving the app on its own data.
@MainActor
struct ProfileLoadingTests {
    static let now = ProfilesTests.now

    func makeApp(_ putio: FakePutio = FakePutio(), tokens: [TokenKey: String] = [.putio: "p", .tmdb: "t"],
                 defaults: UserDefaults = testDefaults(), directory: URL? = nil) -> AppModel {
        AppProfilesTests().makeApp(putio, tokens: tokens, defaults: defaults, directory: directory)
    }

    func eventually(_ condition: () async -> Bool) async -> Bool {
        await AppProfilesTests().eventually(condition)
    }

    // MARK: Progress

    @Test func progressGoesUpStepByStepAndNeverBack() {
        var steps = ProfileLoadingSteps()
        var seen = [steps.progress]
        steps.library = true; seen.append(steps.progress)
        steps.account = true; seen.append(steps.progress)
        steps.listed(files: 4); seen.append(steps.progress)
        for read in 1...4 { steps.read(read, of: 4); seen.append(steps.progress) }
        #expect(seen.first == 0)
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $0 < $1 })
        #expect(seen.last! < 1, "full once the profiles are in place")
        steps.done = true
        #expect(steps.progress == 1)
    }

    @Test func noProfileFilesFillsTheirShareAtOnce() {
        var steps = ProfileLoadingSteps()
        steps.library = true
        steps.account = true
        let before = steps.progress
        steps.listed(files: 0)
        #expect(steps.progress > before)
        var all = ProfileLoadingSteps()
        all.library = true; all.account = true
        all.listed(files: 2); all.read(2, of: 2)
        #expect(steps.progress == all.progress)
    }

    // MARK: The screen

    @Test func aNewDeviceShowsTheLoadingScreenThenReady() async throws {
        let putio = FakePutio()
        // Profiles in put.io already (another device made them).
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let main = try #require(first.profiles.all.first)
        await first.profiles.add(Profile(name: "Sara", icon: .star, isMain: false, settings: first.settings.personal, now: Self.now))

        putio.dataDelay = .milliseconds(150)
        let app = makeApp(putio)
        #expect(app.showsProfilesLoading, "before the start, not Home")
        #expect(app.profileLoading == .idle)
        let start = Task { await app.startProfiles(now: Self.now) }
        #expect(await eventually {
            if case let .loading(progress) = app.profileLoading { return progress > 0 && progress < 1 }
            return false
        })
        #expect(app.showsProfilesLoading)
        await start.value
        #expect(app.profileLoading == .ready)
        #expect(!app.showsProfilesLoading)
        #expect(app.needsPicker, "then Who's watching?")
        await app.pickProfile(main.id)
        #expect(!app.needsPicker)
        #expect(!app.showsProfilesLoading)
    }

    /// The tester's bug: put.io's profiles couldn't be read, and the app went on silently as itself.
    @Test func aFailedReadSaysSoAndTryAgainLoads() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)

        let app = makeApp(putio)
        putio.failsListing = true
        await app.startProfiles(now: Self.now)
        #expect(app.profileLoading == .failed)
        #expect(app.showsProfilesLoading, "the failure is shown instead of Home")
        #expect(!app.needsPicker)

        putio.failsListing = false
        await app.retryProfiles()
        #expect(app.profileLoading == .ready)
        #expect(!app.showsProfilesLoading)
        #expect(app.needsPicker)
    }

    /// put.io has profile files this build can't read: not taken for none (no main profile made blind), and said.
    @Test func unreadableProfilesFail() async throws {
        let putio = FakePutio()
        let folder = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0).id
        _ = try await putio.uploadFile(Data("nope".utf8), name: "\(UUID().uuidString.lowercased()).json", parentID: folder)
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        #expect(app.profileLoading == .failed)
        #expect(app.showsProfilesLoading)
        #expect(app.profiles.all.isEmpty)
    }

    /// The copies on this device stand in when put.io can't be read: Who's watching? from them, not a failure.
    @Test func withLocalCopiesAFailedReadStillAsks() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let defaults = testDefaults()
        let app = makeApp(putio, defaults: defaults, directory: directory)
        app.asksWhoIsWatchingEveryLaunch = true
        await app.startProfiles(now: Self.now)
        await app.profiles.add(Profile(name: "Sara", icon: .star, isMain: false, settings: app.settings.personal, now: Self.now))

        putio.failsListing = true
        let relaunched = makeApp(putio, defaults: defaults, directory: directory)
        relaunched.asksWhoIsWatchingEveryLaunch = true
        #expect(relaunched.showsProfilesLoading)
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(relaunched.profileLoading == .ready)
        #expect(!relaunched.showsProfilesLoading)
        #expect(relaunched.needsPicker)
    }

    /// iPhone, iPad and Mac with a profile picked before go straight in; Apple TV, which asks every launch, loads.
    @Test func aRememberedProfileGoesStraightInExceptOnAppleTV() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let defaults = testDefaults()
        let app = makeApp(putio, defaults: defaults, directory: directory)
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.all.first)
        await app.pickProfile(main.id)

        let relaunched = makeApp(putio, defaults: defaults, directory: directory)
        #expect(!relaunched.showsProfilesLoading)
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(!relaunched.showsProfilesLoading)

        let tv = makeApp(putio, defaults: defaults, directory: directory)
        tv.asksWhoIsWatchingEveryLaunch = true
        #expect(tv.showsProfilesLoading)
        await tv.startProfiles(now: Self.now.addingTimeInterval(20))
        #expect(!tv.showsProfilesLoading)
        #expect(tv.needsPicker)
    }

    /// Apple TV opens straight into a Kids profile used last (leaving it needs the PIN): no loading screen.
    @Test func appleTVWithAKidsProfileUsedLastGoesStraightIn() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let defaults = testDefaults()
        let app = makeApp(putio, defaults: defaults, directory: directory)
        app.asksWhoIsWatchingEveryLaunch = true
        await app.startProfiles(now: Self.now)
        var kids = Profile(name: "Kids", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        kids.kids = KidsInfo(birthYear: 2016, birthMonth: 1)
        await app.profiles.add(kids)
        await app.pickProfile(kids.id)

        let relaunched = makeApp(putio, defaults: defaults, directory: directory)
        relaunched.asksWhoIsWatchingEveryLaunch = true
        #expect(!relaunched.showsProfilesLoading)
    }

    @Test func signedOutShowsNoLoadingScreen() async {
        let app = makeApp(tokens: [.tmdb: "t"])
        #expect(!app.showsProfilesLoading)
        await app.startProfiles(now: Self.now)
        #expect(app.profileLoading == .idle)
        #expect(!app.showsProfilesLoading)
    }
}
