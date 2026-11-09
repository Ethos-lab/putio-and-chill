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
        // One listing without it could be a file caught mid-replace; the second one confirms it's gone.
        await here.refresh(now: Self.now)
        #expect(here.all.map(\.name) == ["Sara"])
        await here.refresh(now: Self.now)
        #expect(here.all.isEmpty)
        #expect(here.activeID == nil)
    }

    @Test func aProfileMissingFromOneListingStays() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let here = Self.device(putio, directory: directory)
        let sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        // Another device replacing her file: this listing doesn't have it.
        let files = putio.everything(in: 0).filter { $0.name == "\(sara.id).json" }
        try await putio.deleteFiles(ids: files.map(\.id))
        #expect(await here.refresh(now: Self.now))
        #expect(here.all.map(\.name) == ["Sara"])
        // The new copy arrives: she stays, and isn't counted as missing any more.
        try await ProfileStore(putio: putio).save(sara)
        #expect(await here.refresh(now: Self.now))
        #expect(await here.refresh(now: Self.now))
        #expect(here.all.map(\.name) == ["Sara"])
        // Gone from two listings in a row (across a restart): deleted elsewhere.
        try await ProfileStore(putio: putio).delete(profileID: sara.id)
        #expect(await here.refresh(now: Self.now))
        let restarted = Self.device(putio, directory: directory)
        #expect(restarted.all.map(\.name) == ["Sara"])
        #expect(await restarted.refresh(now: Self.now))
        #expect(restarted.all.isEmpty)
    }

    @Test func aLocalEditIsNotDroppedWhenPutioLacksTheProfile() async throws {
        let (here, putio) = make()
        var sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        try await ProfileStore(putio: putio).delete(profileID: sara.id)
        // Changed here after the copy put.io had: sent again rather than thrown away.
        sara.name = "Sara K"
        sara.identityAt = Self.now.addingTimeInterval(60)
        sara.updatedAt = Self.now.addingTimeInterval(60)
        here.keep(sara)
        #expect(await here.refresh(now: Self.now))
        #expect(await here.refresh(now: Self.now))
        #expect(here.all.map(\.name) == ["Sara K"])
        #expect(try await ProfileStore(putio: putio).list().map(\.name) == ["Sara K"])
    }

    @Test func aSaveDuringARefreshIsNotDropped() async throws {
        let (here, putio) = make()
        await here.add(Self.profile("Me", icon: .popcorn, isMain: true))
        // The refresh's listing is taken now and answered later; Kid is saved in between.
        putio.listingPause = .milliseconds(400)
        let refreshing = Task { await here.refresh(now: Self.now) }
        try await Task.sleep(for: .milliseconds(100))
        putio.listingPause = .zero
        let kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        #expect(try await ProfileStore(putio: putio).list().map(\.name).sorted() == ["Kid", "Me"])
        #expect(await refreshing.value)
        #expect(here.all.map(\.name) == ["Me", "Kid"])
        // Nor by the next ones.
        #expect(await here.refresh(now: Self.now))
        #expect(await here.refresh(now: Self.now))
        #expect(here.all.map(\.name) == ["Me", "Kid"])
    }

    @Test func aDeleteIsNotUndoneByAnUploadOnItsWay() async throws {
        let (here, putio) = make()
        var sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        putio.uploadDelay = .milliseconds(300)
        sara.name = "Sara K"
        sara.identityAt = Self.now.addingTimeInterval(60)
        let saving = Task { await here.save(sara, now: Self.now.addingTimeInterval(60)) }
        try await Task.sleep(for: .milliseconds(100))
        await here.delete(sara.id, now: Self.now)
        #expect(here.all.isEmpty)
        await saving.value
        putio.uploadDelay = .zero
        #expect(here.all.isEmpty)
        #expect(try await ProfileStore(putio: putio).list().isEmpty)
        // A device that hadn't heard puts her back: deleted again, not brought back here.
        try await ProfileStore(putio: putio).save(sara)
        #expect(await here.refresh(now: Self.now))
        #expect(here.all.isEmpty)
        #expect(try await ProfileStore(putio: putio).list().isEmpty)
        // Saving a deleted profile does nothing.
        await here.save(sara, now: Self.now.addingTimeInterval(120))
        #expect(here.all.isEmpty)
        #expect(try await ProfileStore(putio: putio).list().isEmpty)
    }

    /// A device whose delete of `id` reached put.io but was never finished here (the app went away meanwhile).
    static func interruptedDelete(of id: String, putio: FakePutio, directory: URL) async throws {
        let here = device(putio, directory: directory)
        putio.listDelay = .milliseconds(100)
        let deleting = Task { await here.delete(id, now: now) }
        try await Task.sleep(for: .milliseconds(50))
        // Signed into another account while put.io was deleting it: the rest of the delete is dropped.
        here.configure(store: ProfileStore(putio: putio), account: "someone else")
        await deleting.value
        putio.listDelay = .zero
    }

    @Test func aDeleteTheAppDidNotFinishIsCompleted() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let sara = Self.profile("Sara", icon: .star)
        await Self.device(putio, directory: directory).add(sara)
        try await Self.interruptedDelete(of: sara.id, putio: putio, directory: directory)
        #expect(try await ProfileStore(putio: putio).list().isEmpty)
        // Still here after a restart, and deleting it again isn't refused.
        let restarted = Self.device(putio, directory: directory)
        #expect(restarted.all.map(\.name) == ["Sara"])
        await restarted.delete(sara.id, now: Self.now)
        #expect(restarted.all.isEmpty)

        // Or the next refresh forgets it (put.io no longer has it).
        let kid = Self.profile("Kid", icon: .paw)
        await restarted.add(kid)
        try await Self.interruptedDelete(of: kid.id, putio: putio, directory: directory)
        let again = Self.device(putio, directory: directory)
        #expect(again.all.map(\.name) == ["Kid"])
        #expect(await again.refresh(now: Self.now))
        #expect(again.all.isEmpty)
        #expect(Self.device(putio, directory: directory).all.isEmpty)
    }

    @Test func theMainProfileIsNeverDroppedForBeingMissing() async throws {
        let (here, putio) = make()
        let me = Self.profile("Me", icon: .popcorn, isMain: true)
        await here.add(me)
        for _ in 0..<2 {
            try await ProfileStore(putio: putio).delete(profileID: me.id)
            #expect(await here.refresh(now: Self.now))
            #expect(here.all.map(\.name) == ["Me"])
            #expect(try await ProfileStore(putio: putio).list().map(\.name) == ["Me"])
        }
        // A folder that lists nothing (renamed) doesn't lose it either.
        putio.add(PutioFile(id: 1, name: "elsewhere", fileType: "FOLDER", parentId: 0), to: 0)
        let folder = try #require(putio.everything(in: 0).first { $0.name == ProfileStore.folderName })
        try await putio.moveFiles(ids: [folder.id], to: 1)
        #expect(await here.refresh(now: Self.now))
        #expect(await here.refresh(now: Self.now))
        #expect(here.all.map(\.name) == ["Me"])
    }

    @Test func anOwedPhotoDoesNotReplaceANewerOneFromAnotherDevice() async throws {
        let (here, putio) = make()
        let kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        let there = Self.device(putio)
        #expect(await there.refresh(now: Self.now))
        let mine = Data([0xFF, 0xD8, 1]), theirs = Data([0xFF, 0xD8, 2])
        putio.failsListing = true
        await here.setPhoto(mine, for: kid.id, now: Self.now.addingTimeInterval(10.0004))
        putio.failsListing = false
        // A save here doesn't send the owed photo blind (nor the profile pointing to it).
        let uploads = putio.uploads.count
        await here.save(here.all[0], now: Self.now.addingTimeInterval(15.0007))
        #expect(putio.uploads.count == uploads)
        await there.setPhoto(theirs, for: kid.id, now: Self.now.addingTimeInterval(20.0006))
        #expect(await here.refresh(now: Self.now.addingTimeInterval(30)))
        #expect(here.photos[kid.id] == theirs)
        #expect(here.all[0].picture.photoAt == ProfileFile.rounded(Self.now.addingTimeInterval(20.0006)))
        #expect(try await ProfileStore(putio: putio).photo(profileID: kid.id) == theirs)
        #expect(await there.refresh(now: Self.now.addingTimeInterval(40)))
        #expect(there.photos[kid.id] == theirs)
        // Nothing is owed any more: the next refresh leaves put.io's photo alone.
        #expect(await here.refresh(now: Self.now.addingTimeInterval(50)))
        #expect(try await ProfileStore(putio: putio).photo(profileID: kid.id) == theirs)
    }

    @Test func anOwedRemovalDoesNotDeleteANewerPhotoFromAnotherDevice() async throws {
        let (here, putio) = make()
        let kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        await here.setPhoto(Data([0xFF, 0xD8, 1]), for: kid.id, now: Self.now.addingTimeInterval(5.0009))
        let there = Self.device(putio)
        #expect(await there.refresh(now: Self.now))
        putio.failsListing = true
        await here.setPhoto(nil, for: kid.id, now: Self.now.addingTimeInterval(10.0004))
        putio.failsListing = false
        let theirs = Data([0xFF, 0xD8, 2])
        await there.setPhoto(theirs, for: kid.id, now: Self.now.addingTimeInterval(20.0006))
        #expect(await here.refresh(now: Self.now.addingTimeInterval(30)))
        #expect(here.photos[kid.id] == theirs)
        #expect(try await ProfileStore(putio: putio).photo(profileID: kid.id) == theirs)
        #expect(try await ProfileStore(putio: putio).list().first?.picture.photoAt == ProfileFile.rounded(Self.now.addingTimeInterval(20.0006)))
    }

    @Test func owedPhotosAreSentWhateverTheirDate() async throws {
        let (here, putio) = make()
        let kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        let there = Self.device(putio)
        var random = SeededRandom(seed: 7)
        var at = Self.now
        for i in 0..<25 {
            // Real clocks: sub-millisecond dates.
            at = at.addingTimeInterval(Double.random(in: 1..<1000, using: &random))
            let jpeg = Data([0xFF, 0xD8, UInt8(i)])
            putio.failsListing = true
            await here.setPhoto(jpeg, for: kid.id, now: at)
            putio.failsListing = false
            #expect(await here.refresh(now: at.addingTimeInterval(1)))
            #expect(here.photos[kid.id] == jpeg)
            #expect(try await ProfileStore(putio: putio).photo(profileID: kid.id) == jpeg)
            #expect(await there.refresh(now: at.addingTimeInterval(2)))
            #expect(there.photos[kid.id] == jpeg)
        }
    }

    @Test func aDeletedProfilePutioStillListsIsForgottenAndDeletedAgain() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let sara = Self.profile("Sara", icon: .star)
        await Self.device(putio, directory: directory).add(sara)
        try await Self.interruptedDelete(of: sara.id, putio: putio, directory: directory)
        // Another device that hadn't heard puts her back before this one finishes.
        try await ProfileStore(putio: putio).save(sara)
        let restarted = Self.device(putio, directory: directory)
        #expect(restarted.all.map(\.name) == ["Sara"])
        #expect(await restarted.refresh(now: Self.now))
        #expect(restarted.all.isEmpty)
        #expect(try await ProfileStore(putio: putio).list().isEmpty)
        #expect(Self.device(putio, directory: directory).all.isEmpty)
    }

    @Test func aDeletionIsForgottenAfterThirtyDays() async throws {
        let (here, putio) = make()
        let sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        await here.delete(sara.id, now: Self.now)
        try await ProfileStore(putio: putio).save(sara)
        #expect(await here.refresh(now: Self.now.addingTimeInterval(29 * 86_400)))
        #expect(here.all.isEmpty)
        try await ProfileStore(putio: putio).save(sara)
        #expect(await here.refresh(now: Self.now.addingTimeInterval(31 * 86_400)))
        #expect(here.all.map(\.name) == ["Sara"])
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

    @Test func aFieldNewerHereIsSentEvenWhenPutiosCopyIsNewer() async throws {
        let (here, putio) = make()
        var sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        let there = Self.device(putio)
        #expect(await there.refresh(now: Self.now))
        // Renamed here while put.io was down...
        putio.failsListing = true
        sara.name = "Sara K"
        sara.identityAt = Self.now.addingTimeInterval(60)
        await here.save(sara, now: Self.now.addingTimeInterval(60))
        putio.failsListing = false
        // ...and her settings changed later on another device.
        var elsewhere = try #require(there.all.first)
        elsewhere.settings.autoPlayNextEpisode.toggle()
        elsewhere.settingsAt = Self.now.addingTimeInterval(120)
        await there.save(elsewhere, now: Self.now.addingTimeInterval(120))
        #expect(await here.refresh(now: Self.now.addingTimeInterval(180)))
        let stored = try #require(try await ProfileStore(putio: putio).list().first)
        #expect(stored.name == "Sara K")
        #expect(stored.settings.autoPlayNextEpisode == elsewhere.settings.autoPlayNextEpisode)
        // Sent once, not on every refresh.
        let uploads = putio.uploads.count
        #expect(await here.refresh(now: Self.now.addingTimeInterval(240)))
        #expect(await here.refresh(now: Self.now.addingTimeInterval(300)))
        #expect(putio.uploads.count == uploads)
    }

    @Test func oneRefreshAtATime() async {
        let (here, putio) = make()
        await here.add(Self.profile("Me", icon: .popcorn, isMain: true))
        putio.listDelay = .milliseconds(50)
        let calls = putio.listCalls
        async let first = here.refresh(now: Self.now)
        async let second = here.refresh(now: Self.now)
        #expect(await [first, second] == [true, true])
        // One refresh: the root, then the folder.
        #expect(putio.listCalls - calls == 2)
    }

    @Test func aPhotoThatFailedToUploadIsSentByTheNextRefresh() async throws {
        let (here, putio) = make()
        let kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        let jpeg = Data([0xFF, 0xD8, 9, 9])
        putio.failsListing = true
        await here.setPhoto(jpeg, for: kid.id, now: Self.now.addingTimeInterval(10))
        #expect(here.problem == "Couldn't reach put.io to save profiles.")
        #expect(here.photos[kid.id] == jpeg)
        putio.failsListing = false
        #expect(await here.refresh(now: Self.now.addingTimeInterval(20)))
        #expect(try await ProfileStore(putio: putio).photo(profileID: kid.id) == jpeg)
        #expect(try await ProfileStore(putio: putio).list().first?.picture.photoAt == Self.now.addingTimeInterval(10))
        let there = Self.device(putio)
        #expect(await there.refresh(now: Self.now))
        #expect(there.photos[kid.id] == jpeg)
    }

    @Test func removingAPhotoDeletesItFromPutio() async throws {
        let (here, putio) = make()
        let kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        await here.setPhoto(Data([0xFF, 0xD8, 1]), for: kid.id, now: Self.now.addingTimeInterval(10))
        #expect(putio.everything(in: 0).contains { $0.name.hasSuffix(".jpg") })
        // put.io down: the removal is owed and sent by the next refresh.
        putio.failsListing = true
        await here.setPhoto(nil, for: kid.id, now: Self.now.addingTimeInterval(20))
        #expect(putio.everything(in: 0).contains { $0.name.hasSuffix(".jpg") })
        putio.failsListing = false
        #expect(await here.refresh(now: Self.now.addingTimeInterval(30)))
        #expect(!putio.everything(in: 0).contains { $0.name.hasSuffix(".jpg") })
        #expect(try await ProfileStore(putio: putio).list().first?.picture.photoAt == nil)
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
