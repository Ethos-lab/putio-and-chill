import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor
struct ProfilesTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func profile(_ name: String, icon: ProfileIcon = .film, isMain: Bool = false) -> Profile {
        Profile(name: name, icon: icon, isMain: isMain, settings: AppSettings.defaults.personal, now: now)
    }

    static func defaults() -> UserDefaults { UserDefaults(suiteName: UUID().uuidString)! }

    static func device(_ putio: FakePutio, directory: URL? = nil, defaults: UserDefaults = defaults(),
                       account: String = "me") -> Profiles {
        let profiles = Profiles(defaults: defaults, directory: directory)
        profiles.configure(store: ProfileStore(putio: putio), account: account)
        return profiles
    }

    static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "ProfilesTests-\(UUID().uuidString)")
    }

    func make() -> (Profiles, FakePutio) {
        let putio = FakePutio()
        return (Self.device(putio), putio)
    }

    @Test func addSaveAndReadOnAnotherDevice() async throws {
        let (here, putio) = make()
        await here.add(Self.profile("Me", icon: .popcorn, isMain: true))
        await here.add(Self.profile("Sara", icon: .star))
        let there = Self.device(putio)
        #expect(await there.refresh(now: Self.now))
        #expect(there.all.map(\.name) == ["Me", "Sara"])
        #expect(there.problem == nil)
    }

    @Test func rules() async {
        let (profiles, _) = make()
        await profiles.add(Self.profile("Me", icon: .popcorn, isMain: true))
        #expect(profiles.nameProblem("", excluding: nil) == "Give the profile a name.")
        #expect(profiles.nameProblem("  ", excluding: nil) == "Give the profile a name.")
        #expect(profiles.nameProblem("me", excluding: nil) == "There's already a profile called Me.")
        #expect(profiles.nameProblem("me", excluding: profiles.all[0].id) == nil)
        #expect(profiles.nameProblem(String(repeating: "a", count: 21), excluding: nil) == "Names can be up to 20 characters.")
        for i in 1..<Profiles.maxCount {
            await profiles.add(Self.profile("P\(i)"))
        }
        #expect(!profiles.canAdd)
        await profiles.add(Self.profile("One too many"))
        #expect(profiles.all.count == Profiles.maxCount)
        #expect(profiles.problem == "You can have up to 6 profiles.")
        let main = profiles.all[0].id
        await profiles.delete(main)
        #expect(profiles.all.contains { $0.id == main })
    }

    @Test func deletedOnAnotherDeviceGoesAway() async {
        let (here, putio) = make()
        let sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        here.setActive(sara.id)
        try? await ProfileStore(putio: putio).delete(profileID: sara.id)
        await here.refresh(now: Self.now)
        #expect(here.all.isEmpty)
        #expect(here.activeID == nil)
    }

    @Test func localCopiesSurviveARestart() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let first = Self.device(putio, directory: directory)
        await first.add(Self.profile("Me", icon: .popcorn, isMain: true))
        await first.add(Self.profile("Sara", icon: .star))
        // put.io is down after the restart: the local copies are still there.
        putio.failsListing = true
        let second = Self.device(putio, directory: directory)
        #expect(second.all.map(\.name) == ["Me", "Sara"])
        #expect(await second.refresh(now: Self.now) == false)
        #expect(second.all.map(\.name) == ["Me", "Sara"])
        // Another account doesn't see them; coming back does.
        second.configure(store: ProfileStore(putio: putio), account: "someone else")
        #expect(second.all.isEmpty)
        second.configure(store: ProfileStore(putio: putio), account: "me")
        #expect(second.all.count == 2)
        second.configure(store: nil, account: nil)
        #expect(!second.isEnabled && second.all.isEmpty)
    }

    @Test func aProfileAddedOfflineIsSavedOnTheNextRefresh() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        putio.failsListing = true
        let first = Self.device(putio, directory: directory)
        await first.add(Self.profile("Kid", icon: .paw))
        #expect(first.problem == "Couldn't reach put.io to save profiles.")
        #expect(first.all.map(\.name) == ["Kid"])
        putio.failsListing = false
        let second = Self.device(putio, directory: directory)
        #expect(await second.refresh(now: Self.now))
        #expect(second.all.map(\.name) == ["Kid"])
        #expect(second.problem == nil)
        #expect(try await ProfileStore(putio: putio).list().map(\.name) == ["Kid"])
    }

    @Test func aChangeThatDidNotReachPutioIsSentOnTheNextRefresh() async throws {
        let (here, putio) = make()
        var sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        putio.failsListing = true
        sara.name = "Sara K"
        sara.identityAt = Self.now.addingTimeInterval(60)
        await here.save(sara, now: Self.now.addingTimeInterval(60))
        #expect(here.all.map(\.name) == ["Sara K"])
        putio.failsListing = false
        #expect(await here.refresh(now: Self.now.addingTimeInterval(120)))
        #expect(try await ProfileStore(putio: putio).list().map(\.name) == ["Sara K"])
    }

    @Test func photosAreKeptAndReachOtherDevices() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let here = Self.device(putio, directory: directory)
        let kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        let jpeg = Data([0xFF, 0xD8, 1, 2, 3])
        await here.setPhoto(jpeg, for: kid.id, now: Self.now.addingTimeInterval(10))
        #expect(here.photos[kid.id] == jpeg)
        #expect(here.all[0].picture.photoAt == Self.now.addingTimeInterval(10))

        let restarted = Self.device(putio, directory: directory)
        #expect(restarted.photos[kid.id] == jpeg)

        let there = Self.device(putio)
        #expect(await there.refresh(now: Self.now))
        #expect(there.photos[kid.id] == jpeg)

        await here.setPhoto(nil, for: kid.id, now: Self.now.addingTimeInterval(20))
        #expect(here.photos[kid.id] == nil)
        #expect(await there.refresh(now: Self.now))
        #expect(there.photos[kid.id] == nil)
        #expect(there.all[0].picture.photoAt == nil)
    }

    @Test func problemIsShownUntilPutioAnswersAgain() async {
        let (profiles, putio) = make()
        putio.failsListing = true
        #expect(await profiles.refresh(now: Self.now) == false)
        #expect(profiles.problem == "Couldn't read profiles from put.io.")
        putio.failsListing = false
        #expect(await profiles.refresh(now: Self.now))
        #expect(profiles.problem == nil)
    }

    @Test func theActiveProfileIsRememberedPerAccount() async {
        let putio = FakePutio()
        let defaults = Self.defaults()
        let here = Self.device(putio, defaults: defaults)
        let sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        #expect(here.rememberedID == nil)
        here.setActive(sara.id)
        #expect(here.active?.name == "Sara")
        #expect(here.rememberedID == sara.id)
        let restarted = Self.device(putio, defaults: defaults)
        await restarted.refresh(now: Self.now)
        #expect(restarted.rememberedID == sara.id)
        // Another put.io account doesn't inherit it.
        let other = Self.device(putio, defaults: defaults, account: "other")
        await other.refresh(now: Self.now)
        #expect(other.all.count == 1 && other.rememberedID == nil)
        await here.delete(sara.id)
        #expect(here.all.isEmpty && here.activeID == nil && here.rememberedID == nil)
    }
}
