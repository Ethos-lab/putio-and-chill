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
        for i in 1...9 {
            await profiles.add(Self.profile("P\(i)"))
        }
        #expect(profiles.all.count == 10, "no limit on profiles")
        #expect(profiles.problem == nil)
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

    /// Deleted on another device after put.io had it: a change made here since doesn't bring it back (neither a
    /// refresh nor a save sends it); one never sent is still sent.
    @Test func aLocalEditDoesNotBringBackAProfileDeletedElsewhere() async throws {
        let (here, putio) = make()
        var sara = Self.profile("Sara", icon: .star)
        await here.add(sara)
        here.setActive(sara.id)
        try await ProfileStore(putio: putio).delete(profileID: sara.id)
        sara.name = "Sara K"
        sara.identityAt = Self.now.addingTimeInterval(60)
        sara.updatedAt = Self.now.addingTimeInterval(60)
        here.keep(sara)
        #expect(await here.refresh(now: Self.now))
        #expect(here.all.isEmpty)
        #expect(here.activeID == nil)
        #expect(try await ProfileStore(putio: putio).list().isEmpty)

        var kid = Self.profile("Kid", icon: .paw)
        await here.add(kid)
        try await ProfileStore(putio: putio).delete(profileID: kid.id)
        kid.name = "Kid K"
        #expect(await here.save(kid, now: Self.now.addingTimeInterval(70)) == false)
        #expect(here.all.isEmpty)
        #expect(try await ProfileStore(putio: putio).list().isEmpty)

        putio.failsListing = true
        let offline = Self.profile("Sam", icon: .moon)
        await here.add(offline)
        putio.failsListing = false
        #expect(await here.refresh(now: Self.now))
        #expect(try await ProfileStore(putio: putio).list().map(\.name) == ["Sam"])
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

    /// Two devices that each made a main profile at once (both found none): the earlier one stays main, the other
    /// becomes a normal profile with its data, on every device and in put.io.
    @Test func twoMainProfilesMadeAtOnceBecomeOne() async throws {
        let putio = FakePutio()
        let a = Self.device(putio)
        let b = Self.device(putio)
        let first = Self.profile("Me", icon: .popcorn, isMain: true)
        var second = Profile(name: "Me too", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal,
                             now: Self.now.addingTimeInterval(1))
        second.watch.positions[5] = WatchProgress(seconds: 700, at: Self.now, source: .device)
        await a.add(first)
        await b.add(second)
        #expect(await a.refresh(now: Self.now.addingTimeInterval(5)))
        #expect(await b.refresh(now: Self.now.addingTimeInterval(5)))
        #expect(await a.refresh(now: Self.now.addingTimeInterval(6)))
        for device in [a, b] {
            #expect(device.all.filter(\.isMain).map(\.id) == [first.id])
            #expect(device.all.count == 2)
        }
        let listed = try await ProfileStore(putio: putio).list()
        #expect(listed.filter(\.isMain).map(\.id) == [first.id])
        #expect(listed.first { $0.id == second.id }?.watch.positions[5]?.seconds == 700)
    }

    /// The PIN is the main profile's alone: when a second main is demoted, its newer PIN moves to the one that stays.
    @Test func demotingAMainCarriesItsNewerPinToTheMain() async throws {
        let putio = FakePutio()
        let a = Self.device(putio)
        var first = Self.profile("Me", icon: .popcorn, isMain: true)
        first.kidsPin = KidsPin.make("1111", now: Self.now)
        var second = Profile(name: "Me too", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal,
                             now: Self.now.addingTimeInterval(1))
        second.kidsPin = KidsPin.make("2222", now: Self.now.addingTimeInterval(30))
        await a.add(first)
        await a.add(second)
        #expect(await a.refresh(now: Self.now.addingTimeInterval(5)))
        let main = try #require(a.all.first { $0.isMain })
        #expect(main.id == first.id)
        #expect(main.kidsPinMatches("2222"))
        let demoted = try #require(a.all.first { $0.id == second.id })
        #expect(demoted.kidsPin == nil)
        let listed = try await ProfileStore(putio: putio).list()
        #expect(listed.first { $0.id == first.id }?.kidsPinMatches("2222") == true)
        #expect(listed.first { $0.id == second.id }?.kidsPin == nil)
    }

    /// A profile file put.io has that can't be read (a newer format, damaged) is kept, not dropped as missing.
    @Test func aProfileWhoseFileCannotBeReadIsKept() async throws {
        let (here, putio) = make()
        let sara = Self.profile("Sara")
        await here.add(sara)
        let folder = try #require(putio.everything(in: 0).first { $0.name == ProfileStore.folderName })
        for file in putio.everything(in: folder.id) { try await putio.deleteFiles(ids: [file.id]) }
        _ = try await putio.uploadFile(Data("damaged".utf8), name: "\(sara.id).json", parentID: folder.id)
        let uploads = putio.uploads.count
        for _ in 0..<3 { #expect(await here.refresh(now: Self.now)) }
        #expect(here.all.map(\.name) == ["Sara"])
        #expect(putio.uploads.count == uploads)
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

/// Profiles in the app: switching, saving, the main profile.
@MainActor
struct AppProfilesTests {
    static let now = ProfilesTests.now
    static let heat = CatalogItem(tmdbID: 7, mediaType: .movie, title: "Heat")
    static let severance = show(95396, "Severance")
    static let mainLink = "https://www.imdb.com/user/ur12345678/watchlist"
    static let saraLink = "https://www.imdb.com/user/ur87654321/watchlist"

    /// An app on one device signed in to the (fake) put.io, with its profiles kept in memory.
    /// `accounts`: put.io per token (another account signing in); else `putio` for every token.
    func makeApp(_ putio: FakePutio = FakePutio(), tokens: [TokenKey: String] = [.putio: "p", .tmdb: "t"],
                 keychain: (any WatchLogStore)? = nil, defaults: UserDefaults = testDefaults(),
                 store: LocalStore = LocalStore(fileURL: nil), cache: LibraryCache = LibraryCache(fileURL: nil),
                 directory: URL? = nil, accounts: [String: FakePutio] = [:]) -> AppModel {
        let factory = ServiceFactory(makePutio: { accounts[$0] ?? putio }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     imdbLists: IMDbWatchlistTests.FakeList(), imdbHistory: WatchHistoryTests.FakeHistory())
        return AppModel(tokens: InMemoryTokenStore(tokens), defaults: defaults, store: store, factory: factory,
                        libraryCache: cache, watchLogStore: keychain, profilesDirectory: directory)
    }

    func sara(_ app: AppModel) -> Profile {
        var sara = Profile(name: "Sara", icon: .star, isMain: false, settings: app.settings.personal, now: Self.now)
        sara.settings.audioLanguage = "fr"
        return sara
    }

    @Test func switchingSwapsMyListPositionsAndSettings() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        await app.myList.toggle(Self.heat)
        app.library.noteProgress(fileID: 5, seconds: 700)
        let sara = sara(app)
        await app.profiles.add(sara)

        await app.switchProfile(to: sara.id)
        #expect(app.myList.items.isEmpty)
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        #expect(app.settings.audioLanguage == "fr")
        #expect(!app.library.followsSharedWatchState)

        await app.switchProfile(to: main.id)
        #expect(app.myList.items.map(\.tmdbID) == [7])
        #expect(app.library.resumeSeconds(fileID: 5) == 700)
        #expect(app.settings.audioLanguage == main.settings.audioLanguage)
        #expect(app.library.followsSharedWatchState)
        #expect(app.profiles.rememberedID == main.id)
    }

    /// Otherwise the 30-second check would upload the profile every time.
    @Test func capturesWithNothingNewAreTheSameAndAreNotSavedAgain() async throws {
        let putio = FakePutio()
        let app = makeApp(putio, keychain: InMemoryWatchLogStore())
        await app.startProfiles(now: Self.now)
        let applied = try #require(app.profiles.active)
        let first = await app.captureProfile(into: applied, now: Self.now.addingTimeInterval(60.000_1))
        let second = await app.captureProfile(into: applied, now: Self.now.addingTimeInterval(90.000_7))
        #expect(first.sameContent(as: applied))
        #expect(second.sameContent(as: first))

        // Dates finer than a millisecond, as the app has them (the file keeps milliseconds).
        let played = Date(timeIntervalSince1970: 1_800_000_100.123456)
        await app.myList.toggle(Self.heat)
        await app.episodeAlerts.setFollowing(Self.severance, true)
        await app.store.update { $0.recentSearches = ["heat"] }
        app.library.noteProgress(fileID: 5, seconds: 700, now: played)
        app.watchLog.record(WatchLogEntry(fileID: 5, seconds: 700, at: played))
        #expect(!(await app.captureProfile(into: applied, now: Self.now.addingTimeInterval(95))).sameContent(as: applied))

        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(100.000_3))
        let saved = try #require(app.profiles.active)
        #expect(saved.watch.positions[5]?.seconds == 700)
        #expect(saved.watch.log.map(\.fileID) == [5])
        #expect(MyListLog.titles(saved.myList).map(\.tmdbID) == [7])
        #expect(MyListLog.titles(saved.followed).map(\.tmdbID) == [95396])
        #expect(saved.recentSearches == ["heat"])
        let third = await app.captureProfile(into: saved, now: Self.now.addingTimeInterval(130.000_9))
        let fourth = await app.captureProfile(into: saved, now: Self.now.addingTimeInterval(160.000_2))
        #expect(third.sameContent(as: saved))
        #expect(fourth.sameContent(as: third))
        let uploads = putio.uploads.count
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(190))
        #expect(putio.uploads.count == uploads)
    }

    /// The 30-second check captures nothing while nothing changed (a capture of thousands of positions isn't free);
    /// any change to what a profile holds makes the next check capture.
    @Test func aCheckWithNothingNewCapturesNothing() async throws {
        let putio = FakePutio()
        let app = makeApp(putio, keychain: InMemoryWatchLogStore())
        await app.startProfiles(now: Self.now)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(30), throttled: true)
        let captures = app.profileCaptures
        for tick in 2...5 { await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(Double(tick) * 30), throttled: true) }
        #expect(app.profileCaptures == captures)

        var expected = captures
        let changes: [(String, () async -> Void)] = [
            ("My List", { await app.myList.toggle(Self.heat) }),
            ("a position", { app.library.noteProgress(fileID: 5, seconds: 700, now: Self.now) }),
            ("a play", { app.watchLog.record(WatchLogEntry(fileID: 5, seconds: 700, at: Self.now)) }),
            ("a followed show", { await app.episodeAlerts.setFollowing(Self.severance, true) }),
            ("a search", { await app.store.update { $0.recentSearches = ["heat"] } }),
            ("a setting", {
                var settings = app.settings
                settings.audioLanguage = "de"
                app.updateSettings(settings)
            }),
        ]
        for (index, (what, change)) in changes.enumerated() {
            await change()
            let at = Self.now.addingTimeInterval(Double(1000 + index * 100))
            await app.saveActiveProfileIfChanged(now: at)
            expected += 1
            #expect(app.profileCaptures == expected, "\(what)")
            await app.saveActiveProfileIfChanged(now: at.addingTimeInterval(30))
            #expect(app.profileCaptures == expected, "\(what), then nothing")
        }
        #expect(app.profiles.active?.settings.audioLanguage == "de")
    }

    /// While something plays (the player saves its position every few seconds), the 30-second check saves the profile
    /// at most once a minute; a save on its own (leaving, the player closing) isn't held back.
    @Test func whilePlayingTheProfileIsSavedAtMostOnceAMinute() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        let t = Self.now
        var uploads = putio.uploads.count
        func tick(_ seconds: Int, at offset: TimeInterval) async {
            app.library.noteProgress(fileID: 5, seconds: seconds, now: t.addingTimeInterval(offset - 5))
            await app.saveActiveProfileIfChanged(now: t.addingTimeInterval(offset), throttled: true)
        }
        await tick(100, at: 30)
        #expect(putio.uploads.count == uploads + 1)
        uploads = putio.uploads.count
        await tick(130, at: 60)
        #expect(putio.uploads.count == uploads, "30 s after the last save")
        await tick(160, at: 90)
        #expect(putio.uploads.count == uploads + 1, "a minute after it")
        uploads = putio.uploads.count
        app.library.noteProgress(fileID: 5, seconds: 170, now: t.addingTimeInterval(100))
        await app.saveActiveProfileIfChanged(now: t.addingTimeInterval(110))
        #expect(putio.uploads.count == uploads + 1, "the player closed")
        uploads = putio.uploads.count
        // Stopped playing: the next change is saved at the next check.
        app.library.noteProgress(fileID: 6, seconds: 50, now: t.addingTimeInterval(115))
        await app.saveActiveProfileIfChanged(now: t.addingTimeInterval(300), throttled: true)
        #expect(putio.uploads.count == uploads + 1)
    }

    /// Leaving the app saves the profile in work the system is asked to finish (`BackgroundSave` in the app), so the
    /// app being suspended doesn't cut the save short.
    @Test func leavingTheAppSavesTheProfileInWorkKeptAlive() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        app.library.noteProgress(fileID: 5, seconds: 700)
        let uploads = putio.uploads.count
        var names: [String] = []
        var work: Task<Void, Never>?
        app.appWillLeave { name, save in
            names.append(name)
            work = Task { await save() }
        }
        await work?.value
        #expect(names == ["Save profile"])
        #expect(putio.uploads.count == uploads + 1)
    }

    @Test func theMainProfileIsMadeFromTodaysDataOnFirstStart() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.myList.toggle(Self.heat)
        app.library.noteProgress(fileID: 5, seconds: 700)
        await app.episodeAlerts.setFollowing(Self.severance, true)
        var settings = app.settings
        settings.audioLanguage = "de"
        app.updateSettings(settings)

        await app.startProfiles(now: Self.now)
        #expect(app.profiles.all.count == 1)
        let main = try #require(app.profiles.active)
        #expect(main.isMain)
        #expect(main.name == "me")
        #expect(main.picture.icon == ProfileIcon.popcorn.rawValue)
        #expect(main.watch.positions[5]?.seconds == 700)
        #expect(MyListLog.titles(main.myList).map(\.tmdbID) == [7])
        #expect(MyListLog.titles(main.followed).map(\.tmdbID) == [95396])
        #expect(main.settings.audioLanguage == "de")
        // Asked once on this device, also with one profile; the device's data was main's anyway.
        #expect(app.needsPicker)
        #expect(!app.hasUnclaimedHistory)
        // Nothing changed on the device…
        #expect(app.myList.items.map(\.tmdbID) == [7])
        #expect(app.library.resumeSeconds(fileID: 5) == 700)
        #expect(app.episodeAlerts.followed.map(\.tmdbID) == [95396])
        #expect(app.settings.audioLanguage == "de")
        // …and every device sees it in put.io.
        let there = ProfilesTests.device(putio)
        #expect(await there.refresh(now: Self.now))
        #expect(there.all.map(\.name) == ["me"])
        #expect(there.all.first?.watch.positions[5]?.seconds == 700)
    }

    /// One person: put.io confirming the positions it has (or having its own) changes nothing in the main profile,
    /// so the 30-second check doesn't upload it again after every look at put.io. put.io's positions stay out of
    /// main's file (put.io has them); the ones played here go in.
    @Test func putioConfirmingPositionsDoesNotUploadTheMainProfileAgain() async throws {
        let putio = LibraryIndexTests.tree()
        let catalog = LibraryIndexTests.catalog
        let factory = ServiceFactory(makePutio: { _ in putio }, makeCatalog: { _ in catalog }, makeProvider: { _ in nil })
        let app = AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t"]), defaults: testDefaults(),
                           store: LocalStore(fileURL: nil), factory: factory, profilesDirectory: nil)
        await app.library.refresh()
        await app.startProfiles(now: Self.now)
        // The check applying main started.
        await app.refreshContinueWatching(now: Self.now)
        putio.setPosition(2520, fileID: 11)
        app.library.noteProgress(fileID: 14, seconds: 700, now: Self.now.addingTimeInterval(30))
        await app.refreshContinueWatching(now: Self.now.addingTimeInterval(60))
        #expect(app.library.resumeSeconds(fileID: 11) == 2520)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(61))
        let saved = try #require(app.profiles.active)
        #expect(saved.watch.positions[14]?.seconds == 700)
        #expect(saved.watch.positions[11] == nil)
        #expect(saved.watch.positions[12] == nil)

        let uploads = putio.uploads.count
        for round in 2...4 {
            let at = Self.now.addingTimeInterval(Double(round) * 60)
            await app.refreshContinueWatching(now: at)
            await app.saveActiveProfileIfChanged(now: at.addingTimeInterval(1))
        }
        #expect(putio.uploads.count == uploads)
    }

    /// Another device renamed this device's profile, added one, and changed this profile's My List, settings and
    /// positions: coming back to the app (or opening Who's watching?) reads put.io again and shows all of it, and the
    /// next save carries the merged copy. Coming back reads put.io at most once a minute; the picker always does.
    @Test func changesMadeElsewhereShowAfterComingBack() async throws {
        let putio = FakePutio()
        let here = makeApp(putio)
        await here.startProfiles(now: Self.now)
        let sara = sara(here)
        await here.profiles.add(sara)
        await here.switchProfile(to: sara.id)
        await here.store.update { $0.recentSearches = ["dune"] }
        await here.refreshProfiles(force: true, now: Self.now.addingTimeInterval(1))

        let there = makeApp(putio)
        await there.startProfiles(now: Self.now.addingTimeInterval(5))
        await there.switchProfile(to: sara.id)
        await there.myList.toggle(Self.heat)
        var settings = there.settings
        settings.subtitleLanguage = "es"
        there.updateSettings(settings)
        there.library.noteProgress(fileID: 9, seconds: 400, now: Self.now.addingTimeInterval(20))
        await there.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(30))
        var renamed = try #require(there.profiles.all.first { $0.id == sara.id })
        renamed.name = "Sara K"
        renamed.identityAt = Self.now.addingTimeInterval(31)
        await there.profiles.save(renamed, now: Self.now.addingTimeInterval(31))
        await there.profiles.add(Profile(name: "Kid", icon: .paw, isMain: false, settings: there.settings.personal,
                                         now: Self.now.addingTimeInterval(32)))

        await here.refreshProfiles(now: Self.now.addingTimeInterval(100))
        #expect(here.profiles.all.map(\.name).contains("Kid"))
        #expect(here.profiles.active?.name == "Sara K")
        #expect(here.myList.items.map(\.tmdbID) == [7])
        #expect(here.settings.subtitleLanguage == "es")
        #expect(here.settings.audioLanguage == "fr")
        #expect(here.library.resumeSeconds(fileID: 9) == 400)
        #expect(await here.store.snapshot.recentSearches == ["dune"])

        let lists = putio.listCalls
        await here.refreshProfiles(now: Self.now.addingTimeInterval(130))
        #expect(putio.listCalls == lists)
        await here.refreshProfiles(force: true, now: Self.now.addingTimeInterval(131))
        #expect(putio.listCalls > lists)

        await here.store.update { $0.recentSearches = ["heat", "dune"] }
        await here.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(200))
        let inPutio = try #require(try await ProfileStore(putio: putio).list().first { $0.id == sara.id })
        #expect(inPutio.name == "Sara K")
        #expect(MyListLog.titles(inPutio.myList).map(\.tmdbID) == [7])
        #expect(inPutio.settings.subtitleLanguage == "es")
        #expect(inPutio.watch.positions[9]?.seconds == 400)
        #expect(inPutio.recentSearches == ["heat", "dune"])
    }

    /// The main profile played offline, then another profile took over before put.io got the position: switching back
    /// online, it still waits to be sent and is sent; put.io's older value neither replaces it nor marks it watched.
    @Test func mainsUnsentPositionsSurviveASwitch() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        await app.refreshContinueWatching()
        let main = try #require(app.profiles.active)
        putio.failingSaves = 100
        app.library.noteProgress(fileID: 5, seconds: 700)
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        await app.mainUnsentSend?.value
        #expect(!putio.startFromSets.contains { $0.fileID == 5 })
        #expect(app.library.resumeSeconds(fileID: 5) == 0)

        putio.failingSaves = 0
        await app.switchProfile(to: main.id)
        await app.refreshContinueWatching()
        #expect(putio.startFromSets.contains { $0.fileID == 5 && $0.seconds == 700 })
        await app.library.checkPositions([5])
        #expect(app.library.resumeSeconds(fileID: 5) == 700)
        #expect(!app.library.isWatched(fileID: 5))
        #expect(app.library.pendingPositions.isEmpty)
    }

    /// The same across a launch as the other profile, and sent from there without switching back.
    @Test func mainsUnsentPositionsAreSentWhileAnotherProfileIsInUse() async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = makeApp(putio, defaults: defaults, directory: directory)
        await before.startProfiles(now: Self.now)
        await before.refreshContinueWatching()
        let main = try #require(before.profiles.active)
        putio.failingSaves = 100
        before.library.noteProgress(fileID: 5, seconds: 700)
        let sara = sara(before)
        await before.profiles.add(sara)
        await before.switchProfile(to: sara.id)
        await before.mainUnsentSend?.value

        putio.failingSaves = 0
        let app = makeApp(putio, defaults: defaults, directory: directory)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.profiles.active?.id == sara.id)
        await app.refreshContinueWatching()
        #expect(putio.startFromSets.contains { $0.fileID == 5 && $0.seconds == 700 })
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        await app.switchProfile(to: main.id)
        await app.refreshContinueWatching()
        #expect(app.library.resumeSeconds(fileID: 5) == 700)
        #expect(!app.library.isWatched(fileID: 5))
    }

    /// put.io has a profile file this build can't read: it may be the main profile, so none is made.
    @Test func anUnreadableProfileFileStopsANewMainBeingMade() async throws {
        let putio = FakePutio()
        let folder = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0).id
        _ = try await putio.uploadFile(Data(#"{"version":2}"#.utf8), name: "\(UUID().uuidString.lowercased()).json", parentID: folder)
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        #expect(app.profiles.all.isEmpty)
        #expect(putio.uploads.count == 1)
        #expect(!app.needsPicker)
    }

    @Test func anotherProfileHasItsOwnWatchLogAndMyListItems() async throws {
        let putio = FakePutio()
        putio.accountUserID = 42
        let keychain = InMemoryWatchLogStore()
        let app = makeApp(putio, keychain: keychain)
        await app.startProfiles(now: Self.now)
        await app.syncWatchLog()
        #expect(app.watchLog.account == "watchlog.42")
        let sara = sara(app)
        await app.profiles.add(sara)

        await app.switchProfile(to: sara.id)
        // Before anything plays.
        #expect(app.watchLog.account == "watchlog.42.\(sara.id)")
        app.watchLog.record(WatchLogEntry(fileID: 9, seconds: 300, at: Self.now))
        await app.myList.toggle(Self.heat)
        #expect(WatchLog.decode(keychain.read(account: "watchlog.42")).isEmpty)
        #expect(WatchLog.decode(keychain.read(account: "watchlog.42.\(sara.id)")).map(\.fileID) == [9])
        #expect(MyListLog.decode(keychain.read(account: "mylist")).isEmpty)
        #expect(MyListLog.titles(MyListLog.decode(keychain.read(account: "mylist.\(sara.id)"))).map(\.tmdbID) == [7])

        let main = try #require(app.profiles.all.first { $0.isMain })
        await app.switchProfile(to: main.id)
        #expect(app.watchLog.account == "watchlog.42")
        #expect(app.myList.items.isEmpty)
    }

    @Test func anotherProfilesIMDbLinkLeavesTheTokenAlone() async throws {
        let app = makeApp(tokens: [.putio: "p", .tmdb: "t", .imdb: Self.mainLink])
        await app.startProfiles(now: Self.now)
        #expect(app.imdbLink == Self.mainLink)
        let main = try #require(app.profiles.active)
        let sara = sara(app)
        await app.profiles.add(sara)

        await app.switchProfile(to: sara.id)
        #expect(app.imdbLink == nil)
        #expect(!app.imdbWatchlist.isConnected)
        #expect(await app.connectIMDb(Self.saraLink) == nil)
        #expect(app.token(.imdb) == Self.mainLink)
        #expect(app.imdbLink == Self.saraLink)
        #expect(app.profiles.active?.imdbLink == Self.saraLink)
        #expect(app.imdbWatchlist.isConnected)

        app.disconnectIMDb()
        #expect(app.imdbLink == nil)
        #expect(app.token(.imdb) == Self.mainLink)

        #expect(await app.connectIMDb(Self.saraLink) == nil)
        await app.switchProfile(to: main.id)
        #expect(app.imdbLink == Self.mainLink)
        await app.switchProfile(to: sara.id)
        #expect(app.imdbLink == Self.saraLink)
    }

    /// Without put.io there are no profiles: the app is one person again, the main profile.
    @Test func signingOutAsAnotherProfileGoesBackToTheMainOne() async throws {
        let app = makeApp(tokens: [.putio: "p", .tmdb: "t", .imdb: Self.mainLink])
        await app.startProfiles(now: Self.now)
        await app.myList.toggle(Self.heat)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(1))
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        #expect(app.myList.items.isEmpty)

        app.signOutOfPutio()
        #expect(!app.profiles.isEnabled)
        #expect(app.library.followsSharedWatchState)
        #expect(app.settings.audioLanguage != "fr")
        #expect(app.imdbLink == Self.mainLink)
        for _ in 0..<20 where app.myList.items.isEmpty { await Task.yield() }
        #expect(app.myList.items.map(\.tmdbID) == [7])
        #expect(!app.needsPicker)
    }

    // MARK: Who's watching? with one profile; this device's history

    /// Waits a little for what the app does without waiting (an upload after a switch).
    func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<300 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// The main profile as put.io has it (read as another device would).
    func mainInPutio(_ putio: FakePutio) async -> Profile? {
        let there = ProfilesTests.device(putio)
        guard await there.refresh(now: Self.now) else { return nil }
        return there.all.first { $0.isMain }
    }

    func profileInPutio(_ id: String, _ putio: FakePutio) async -> Profile? {
        let there = ProfilesTests.device(putio)
        guard await there.refresh(now: Self.now) else { return nil }
        return there.all.first { $0.id == id }
    }

    /// A second device of an account that already has profiles, with its own My List and a position put.io wasn't
    /// sent yet (from before profiles), once its profiles have started.
    func joiningDevice(_ putio: FakePutio, defaults: UserDefaults = testDefaults()) async -> AppModel {
        let app = makeApp(putio, defaults: defaults)
        await app.myList.toggle(Self.heat)
        app.library.noteProgress(fileID: 5, seconds: 700)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        return app
    }

    /// iPhone, iPad and Mac ask the first time on each device, also with one profile, then remember the pick.
    @Test func oneProfileAsksTheFirstTimeOnADevice() async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let app = makeApp(putio, defaults: defaults)
        await app.startProfiles(now: Self.now)
        #expect(app.profiles.all.count == 1)
        #expect(app.needsPicker)
        #expect(!app.hasUnclaimedHistory)

        // Not picked yet: asked again.
        let again = makeApp(putio, defaults: defaults)
        await again.startProfiles(now: Self.now.addingTimeInterval(5))
        #expect(again.needsPicker)
        let main = try #require(again.profiles.all.first)
        await again.pickProfile(main.id)
        #expect(!again.needsPicker)

        let relaunched = makeApp(putio, defaults: defaults)
        #expect(!relaunched.needsPicker)
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(!relaunched.needsPicker)
        #expect(relaunched.profiles.active?.id == main.id)
    }

    /// Apple TV asks at every launch, also with one profile.
    @Test func appleTVAsksEveryLaunchWithOneProfile() async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let app = makeApp(putio, defaults: defaults)
        app.asksWhoIsWatchingEveryLaunch = true
        await app.startProfiles(now: Self.now)
        #expect(app.needsPicker)
        let main = try #require(app.profiles.all.first)
        await app.pickProfile(main.id)
        #expect(!app.needsPicker)

        let relaunched = makeApp(putio, defaults: defaults)
        relaunched.asksWhoIsWatchingEveryLaunch = true
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(relaunched.needsPicker)
    }

    /// A device joining an account that has profiles: what it had is nobody's until the first pick, and goes into the
    /// main profile when main is picked, its unsent positions still sent to put.io.
    @Test func aJoiningDevicesHistoryGoesIntoMainWhenMainIsPicked() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let mainBefore = try #require(await mainInPutio(putio))

        let second = await joiningDevice(putio)
        #expect(second.hasUnclaimedHistory)
        #expect(second.needsPicker)
        // Nothing goes anywhere before the pick.
        await second.refreshContinueWatching()
        await second.saveActiveProfileIfChanged()
        #expect(!putio.startFromSets.contains { $0.fileID == 5 })
        #expect(await mainInPutio(putio) == mainBefore)

        await second.pickProfile(mainBefore.id)
        #expect(!second.hasUnclaimedHistory)
        #expect(!second.needsPicker)
        #expect(second.myList.items.map(\.tmdbID) == [7])
        #expect(second.library.resumeSeconds(fileID: 5) == 700)
        await second.refreshContinueWatching()
        #expect(putio.startFromSets.contains { $0.fileID == 5 && $0.seconds == 700 })
        #expect(await eventually {
            guard let main = await mainInPutio(putio) else { return false }
            return MyListLog.titles(main.myList).map(\.tmdbID) == [7] && main.watch.positions[5]?.seconds == 700
        })
    }

    /// Picking another profile without taking the history: it goes into the main profile, as before profiles.
    @Test func pickingAnotherProfileLeavesThisDevicesHistoryInMain() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let sara = sara(first)
        await first.profiles.add(sara)

        let second = await joiningDevice(putio)
        #expect(second.hasUnclaimedHistory)
        await second.pickProfile(sara.id)
        #expect(!second.hasUnclaimedHistory)
        #expect(second.profiles.active?.id == sara.id)
        #expect(second.myList.items.isEmpty)
        #expect(second.library.resumeSeconds(fileID: 5) == 0)
        #expect(await eventually { putio.startFromSets.contains { $0.fileID == 5 && $0.seconds == 700 } })
        #expect(await eventually {
            guard let main = await mainInPutio(putio) else { return false }
            return MyListLog.titles(main.myList).map(\.tmdbID) == [7] && main.watch.positions[5]?.seconds == 700
        })
        let saved = try #require(await profileInPutio(sara.id, putio))
        #expect(saved.myList.isEmpty && saved.watch.positions.isEmpty)
    }

    /// "Start with this device's watch history": the new profile takes it, main stays exactly as put.io has it, and
    /// nothing of it is sent to put.io.
    @Test func aNewProfileCanTakeThisDevicesHistory() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let mainBefore = try #require(await mainInPutio(putio))

        let second = await joiningDevice(putio)
        let sara = sara(second)
        await second.profiles.add(sara)
        await second.claimHistory(for: sara.id)
        #expect(!second.hasUnclaimedHistory)
        await second.pickProfile(sara.id)
        #expect(second.profiles.active?.id == sara.id)
        #expect(second.myList.items.map(\.tmdbID) == [7])
        #expect(second.library.resumeSeconds(fileID: 5) == 700)
        #expect(second.library.pendingPositions.isEmpty)
        await second.refreshContinueWatching()
        let saved = try #require(await profileInPutio(sara.id, putio))
        #expect(MyListLog.titles(saved.myList).map(\.tmdbID) == [7])
        #expect(saved.watch.positions[5]?.seconds == 700)
        #expect(await mainInPutio(putio) == mainBefore)
        #expect(!putio.startFromSets.contains { $0.fileID == 5 })

        // The main profile later: put.io's, without this device's history.
        await second.switchProfile(to: mainBefore.id)
        #expect(second.myList.items.isEmpty)
        #expect(second.library.resumeSeconds(fileID: 5) == 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!putio.startFromSets.contains { $0.fileID == 5 })
    }

    /// Quitting before anyone picked: the history is still nobody's at the next launch, and still this device's.
    @Test func thisDevicesHistoryWaitsAcrossALaunch() async throws {
        let putio = LibraryIndexTests.tree()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let mainBefore = try #require(await mainInPutio(putio))

        let defaults = testDefaults()
        let store = LocalStore(fileURL: nil)
        let cache = LibraryCache(fileURL: nil)
        let before = makeApp(putio, defaults: defaults, store: store, cache: cache)
        await before.library.refresh()
        await before.myList.toggle(Self.heat)
        before.library.noteProgress(fileID: 11, seconds: 300)
        await before.library.persist()
        await before.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(before.hasUnclaimedHistory)

        let app = makeApp(putio, defaults: defaults, store: store, cache: cache)
        // Held back from put.io before its profiles start, too.
        #expect(app.hasUnclaimedHistory)
        #expect(!app.library.followsSharedWatchState)
        await app.startProfiles(now: Self.now.addingTimeInterval(20))
        #expect(app.hasUnclaimedHistory)
        #expect(app.needsPicker)
        #expect(await mainInPutio(putio) == mainBefore)
        await app.myList.load()
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.claimHistory(for: sara.id)
        let saved = try #require(await profileInPutio(sara.id, putio))
        #expect(MyListLog.titles(saved.myList).map(\.tmdbID) == [7])
        #expect(saved.watch.positions[11]?.seconds == 300)
        #expect(await mainInPutio(putio) == mainBefore)
    }

    /// With iCloud Keychain on: the pre-profile My List and plays are in the main profile's shared items. Given to a
    /// new profile, they stay its own: the main profile, applied here later (and at the next launch), shows none of
    /// them and never writes them into its file, and the shared items are left as they are.
    @Test func historyGivenToANewProfileStaysTheirs() async throws {
        let putio = FakePutio()
        putio.accountUserID = 42
        let first = makeApp(putio, keychain: InMemoryWatchLogStore())
        await first.startProfiles(now: Self.now)
        let mainBefore = try #require(await mainInPutio(putio))

        let keychain = InMemoryWatchLogStore()
        let defaults = testDefaults()
        let store = LocalStore(fileURL: nil)
        let second = makeApp(putio, keychain: keychain, defaults: defaults, store: store)
        await second.syncWatchLog()
        let played = Self.now.addingTimeInterval(-3600)
        second.watchLog.record(WatchLogEntry(fileID: 9, seconds: 300, at: played))
        await second.myList.toggle(Self.heat)
        second.library.noteProgress(fileID: 9, seconds: 300, now: played)
        await second.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(second.hasUnclaimedHistory)
        let sara = sara(second)
        await second.profiles.add(sara)
        #expect(await second.claimHistory(for: sara.id))
        await second.pickProfile(sara.id)
        #expect(second.myList.items.map(\.tmdbID) == [7])
        #expect(second.library.resumeSeconds(fileID: 9) == 300)

        await second.switchProfile(to: mainBefore.id)
        #expect(second.myList.items.isEmpty)
        #expect(second.watchLog.entries.isEmpty)
        #expect(second.library.resumeSeconds(fileID: 9) == 0)
        await second.myList.sync()
        await second.syncWatchLog()
        #expect(second.myList.items.isEmpty)
        #expect(second.library.resumeSeconds(fileID: 9) == 0)
        await second.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(60))
        let main = try #require(await mainInPutio(putio))
        #expect(main.myList.isEmpty)
        #expect(main.watch.log.isEmpty)
        #expect(main.watch.positions[9] == nil)
        let saved = try #require(await profileInPutio(sara.id, putio))
        #expect(MyListLog.titles(saved.myList).map(\.tmdbID) == [7])
        #expect(saved.watch.log.map(\.fileID) == [9])
        // The shared items aren't edited (another device may be the main profile's).
        #expect(MyListLog.titles(MyListLog.decode(keychain.read(account: MyListLog.account))).map(\.tmdbID) == [7])
        #expect(WatchLog.decode(keychain.read(account: "watchlog.42")).map(\.fileID) == [9])

        // The next launch opens as main without an apply: still hidden.
        let relaunched = makeApp(putio, keychain: keychain, defaults: defaults, store: store)
        await relaunched.myList.load()
        await relaunched.syncWatchLog()
        #expect(relaunched.myList.items.isEmpty)
        #expect(relaunched.watchLog.entries.isEmpty)
        // Saved to main later, on any device: it shows.
        await relaunched.myList.toggle(Self.heat)
        #expect(relaunched.myList.items.map(\.tmdbID) == [7])
    }

    /// A start still reading put.io when the history is given away doesn't hold it again (and the pick then doesn't
    /// put it into main as well).
    @Test func aStartUnderWayDoesNotHoldTheHistoryAgain() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let sara = sara(first)
        await first.profiles.add(sara)
        let mainBefore = try #require(await mainInPutio(putio))

        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = testDefaults()
        let store = LocalStore(fileURL: nil)
        let before = makeApp(putio, defaults: defaults, store: store, directory: directory)
        await before.myList.toggle(Self.heat)
        await before.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(before.hasUnclaimedHistory)

        putio.listDelay = .milliseconds(500)
        let app = makeApp(putio, defaults: defaults, store: store, directory: directory)
        await app.myList.load()
        #expect(app.hasUnclaimedHistory)
        let start = Task { await app.startProfiles(now: Self.now.addingTimeInterval(20)) }
        await Task.yield()
        #expect(await app.claimHistory(for: sara.id))
        await start.value
        #expect(!app.hasUnclaimedHistory)
        putio.listDelay = .zero
        await app.pickProfile(sara.id)
        #expect(app.myList.items.map(\.tmdbID) == [7])
        try await Task.sleep(for: .milliseconds(200))
        #expect(await mainInPutio(putio) == mainBefore)
    }

    @Test func claimingWithNothingUnclaimedSaysSo() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.all.first)
        #expect(!(await app.claimHistory(for: main.id)))
    }

    /// A joining device's first launch: Home's check doesn't send its pre-profile positions while the start decides
    /// whose they are.
    @Test func noPositionIsSentWhileTheStartDecides() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let second = makeApp(putio)
        await second.myList.toggle(Self.heat)
        second.library.noteProgress(fileID: 5, seconds: 700)
        putio.listDelay = .milliseconds(300)
        let start = Task { await second.startProfiles(now: Self.now.addingTimeInterval(10)) }
        await Task.yield()
        await second.refreshContinueWatching()
        await start.value
        await second.refreshContinueWatching()
        #expect(second.hasUnclaimedHistory)
        #expect(!putio.startFromSets.contains { $0.fileID == 5 })
    }

    /// Two devices that already picked here, the second launching (Apple TV) with its copies of the profiles.
    func launchWithCopies(_ putio: FakePutio, configure: (FakePutio) -> Void) async throws
        -> (app: AppModel, sara: Profile, directory: URL) {
        let directory = ProfilesTests.temporaryDirectory()
        let defaults = testDefaults()
        let before = makeApp(putio, defaults: defaults, directory: directory)
        before.asksWhoIsWatchingEveryLaunch = true
        await before.startProfiles(now: Self.now)
        let main = try #require(before.profiles.all.first)
        await before.pickProfile(main.id)
        let sara = sara(before)
        await before.profiles.add(sara)

        configure(putio)
        let app = makeApp(putio, defaults: defaults, directory: directory)
        app.asksWhoIsWatchingEveryLaunch = true
        return (app, sara, directory)
    }

    /// Apple TV: a pick made while put.io is slow goes ahead from this TV's copies after a short wait, and the start,
    /// when it finishes, keeps it (it doesn't ask again or apply another profile).
    @Test func aPickWhilePutioIsSlowIsKept() async throws {
        let putio = FakePutio()
        let (app, sara, directory) = try await launchWithCopies(putio) { $0.listDelay = .seconds(2) }
        defer { try? FileManager.default.removeItem(at: directory) }
        // From this TV's copies, before put.io answers.
        #expect(app.needsPicker)
        let start = Task { await app.startProfiles(now: Self.now.addingTimeInterval(10)) }
        await Task.yield()
        let took = await ContinuousClock().measure { await app.pickProfile(sara.id, wait: .milliseconds(100)) }
        #expect(took < .seconds(1))
        #expect(app.profiles.active?.id == sara.id)
        #expect(app.settings.audioLanguage == "fr")
        #expect(!app.needsPicker)
        await start.value
        #expect(app.profiles.active?.id == sara.id)
        #expect(app.settings.audioLanguage == "fr")
        #expect(!app.needsPicker)
    }

    @Test func aPickWorksOfflineFromThisDevicesCopies() async throws {
        let putio = FakePutio()
        let (app, sara, directory) = try await launchWithCopies(putio) { $0.failsListing = true }
        defer { try? FileManager.default.removeItem(at: directory) }
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.needsPicker)
        await app.pickProfile(sara.id)
        #expect(app.profiles.active?.id == sara.id)
        #expect(app.settings.audioLanguage == "fr")
        #expect(!app.needsPicker)
    }

    /// At launch the profile the app still holds is deleted from Who's watching?: the app gives up its state for the
    /// main profile's, and goes on asking. Later (picked), deleting the one in use switches to main.
    @Test func deletingTheProfileTheAppHoldsFallsBackToMain() async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let before = makeApp(putio, defaults: defaults)
        before.asksWhoIsWatchingEveryLaunch = true
        await before.startProfiles(now: Self.now)
        let sara = sara(before)
        await before.profiles.add(sara)
        await before.pickProfile(sara.id)
        await before.myList.toggle(Self.heat)
        await before.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(1))

        let app = makeApp(putio, defaults: defaults)
        app.asksWhoIsWatchingEveryLaunch = true
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.settings.audioLanguage == "fr")
        #expect(await app.deleteProfile(sara.id))
        #expect(app.profiles.all.count == 1)
        #expect(app.needsPicker)
        #expect(app.settings.audioLanguage != "fr")
        #expect(app.library.followsSharedWatchState)
        #expect(app.myList.items.isEmpty)

        var other = Profile(name: "Sam", icon: .moon, isMain: false, settings: app.settings.personal, now: Self.now)
        other.settings.audioLanguage = "es"
        await app.profiles.add(other)
        await app.pickProfile(other.id)
        #expect(await app.deleteProfile(other.id))
        #expect(app.profiles.active?.isMain == true)
        #expect(!app.needsPicker)
    }

    /// Another device deleted the profile this one is on: its next save doesn't bring it back, and the app falls back
    /// to the main profile.
    @Test func aProfileDeletedOnAnotherDeviceIsNotBroughtBack() async throws {
        let putio = FakePutio()
        let here = makeApp(putio)
        await here.startProfiles(now: Self.now)
        let main = try #require(here.profiles.active)
        var kid = Profile(name: "Kid", icon: .paw, isMain: false, settings: here.settings.personal, now: Self.now)
        kid.settings.audioLanguage = "fr"
        await here.profiles.add(kid)
        await here.switchProfile(to: kid.id)
        #expect(here.settings.audioLanguage == "fr")

        let there = makeApp(putio)
        await there.startProfiles(now: Self.now.addingTimeInterval(5))
        #expect(await there.deleteProfile(kid.id))

        await here.myList.toggle(Self.heat)
        await here.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(10))
        #expect(try await ProfileStore(putio: putio).list().map(\.id) == [main.id])
        #expect(!here.profiles.all.contains { $0.id == kid.id })
        #expect(here.profiles.active?.id == main.id)
        #expect(here.library.followsSharedWatchState)
        #expect(here.settings.audioLanguage != "fr")
        #expect(here.myList.items.isEmpty)
    }

    /// The TV plays as Kid while another device deletes Kid: nothing changes mid-video (Kid's plays never become
    /// main's, nor reach put.io or main's log); once playback stops, the app falls back to main.
    @Test func aProfileDeletedElsewhereIsLeftOnlyOncePlaybackStops() async throws {
        let putio = FakePutio()
        putio.accountUserID = 42
        let keychain = InMemoryWatchLogStore()
        let here = makeApp(putio, keychain: keychain)
        await here.startProfiles(now: Self.now)
        await here.syncWatchLog()
        await here.refreshContinueWatching()
        let main = try #require(here.profiles.active)
        let kid = Profile(name: "Kid", icon: .paw, isMain: false, settings: here.settings.personal, now: Self.now)
        await here.profiles.add(kid)
        await here.switchProfile(to: kid.id)
        let there = makeApp(putio)
        await there.startProfiles(now: Self.now.addingTimeInterval(5))
        #expect(await there.deleteProfile(kid.id))

        let player = NSObject()
        here.playerOpened(ObjectIdentifier(player))
        let t = Date()
        here.library.noteProgress(fileID: 5, seconds: 700, now: t)
        await here.saveActiveProfileIfChanged(now: t.addingTimeInterval(1), throttled: true)
        #expect(!here.profiles.all.contains { $0.id == kid.id })
        #expect(here.appliedProfileID == kid.id)
        here.library.noteProgress(fileID: 5, seconds: 760, now: t.addingTimeInterval(30))
        here.watchLog.record(WatchLogEntry(fileID: 5, seconds: 760, at: t.addingTimeInterval(30)))
        await here.saveActiveProfileIfChanged(now: t.addingTimeInterval(31), throttled: true)
        await here.refreshProfiles(force: true, now: t.addingTimeInterval(32))
        #expect(here.appliedProfileID == kid.id)
        #expect(!here.library.followsSharedWatchState)

        // The player closes (its last save, then the profile's).
        here.library.noteProgress(fileID: 5, seconds: 770, now: t.addingTimeInterval(40))
        here.playerClosed(ObjectIdentifier(player))
        await here.saveActiveProfileIfChanged(now: t.addingTimeInterval(41))
        #expect(here.profiles.active?.id == main.id)
        #expect(here.appliedProfileID == main.id)
        #expect(here.library.followsSharedWatchState)
        await here.refreshContinueWatching()
        #expect(!putio.startFromSets.contains { $0.fileID == 5 })
        #expect(WatchLog.decode(keychain.read(account: "watchlog.42")).isEmpty)
    }

    /// A send of main's kept positions that started under another profile is stopped once main is the app's again:
    /// it can't land after (and over) a newer position main saved meanwhile.
    @Test func aStaleSendOfMainsPositionsStopsWhenMainIsBack() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        await app.refreshContinueWatching()
        let main = try #require(app.profiles.active)
        putio.failingSaves = 100
        app.library.noteProgress(fileID: 5, seconds: 700)
        await app.refreshContinueWatching()
        putio.failingSaves = 0
        putio.saveDelays = [.milliseconds(500)]
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        await app.switchProfile(to: main.id)
        app.library.noteProgress(fileID: 5, seconds: 900)
        await app.refreshContinueWatching()
        await app.refreshContinueWatching()
        await app.mainUnsentSend?.value
        #expect(try await putio.startFrom(fileID: 5) == 900)
    }

    // MARK: Leaks at sign-out, launch and account change

    @Test func signingOutAsAnotherProfileLeavesNoPutioStateForTheNextAccount() async throws {
        let first = FakePutio()
        first.accountUserID = 1
        let second = FakePutio()
        second.accountUserID = 2
        let app = makeApp(first, accounts: ["q": second])
        await app.startProfiles(now: Self.now)
        await app.refreshContinueWatching()
        // put.io doesn't take main's position before the switch: kept for put.io, never shown to the next account.
        first.failingSaves = 100
        app.library.noteProgress(fileID: 5, seconds: 700)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(1))
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        await app.mainUnsentSend?.value
        app.library.noteProgress(fileID: 6, seconds: 300)

        app.signOutOfPutio()
        #expect(app.library.exportWatchState().positions.keys.filter(SourceID.isPutio).isEmpty)
        for _ in 0..<20 { await Task.yield() }
        #expect(app.library.exportWatchState().positions.keys.filter(SourceID.isPutio).isEmpty)

        app.setToken("q", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        let main = try #require(app.profiles.active)
        #expect(main.isMain)
        #expect(app.profiles.all.count == 1)
        #expect(main.watch.positions.isEmpty)
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        #expect(app.library.resumeSeconds(fileID: 6) == 0)
    }

    /// Signing in again to the same account (a new token): the profile picked comes back, with what changed in its
    /// last seconds before signing out.
    @Test func signingInAgainKeepsThePickAndTheLastChanges() async throws {
        let putio = FakePutio()
        putio.accountUserID = 1
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = makeApp(putio, directory: directory)
        await app.startProfiles(now: Self.now)
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        await app.myList.toggle(Self.heat)

        app.signOutOfPutio()
        app.setToken("p2", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.profiles.active?.id == sara.id)
        #expect(!app.needsPicker)
        #expect(app.myList.items.map(\.tmdbID) == [7])
        let there = ProfilesTests.device(putio)
        #expect(await there.refresh(now: Self.now))
        let saved = try #require(there.all.first { $0.id == sara.id })
        #expect(MyListLog.titles(saved.myList).map(\.tmdbID) == [7])
    }

    @Test func aPositionPutioWasNotSentIsSentAtTheFirstStart() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        app.library.noteProgress(fileID: 5, seconds: 700)
        #expect(app.library.pendingPositions.map(\.fileID) == [5])
        await app.startProfiles(now: Self.now)
        #expect(putio.startFromSets.contains { $0.fileID == 5 && $0.seconds == 700 })
        #expect(app.library.resumeSeconds(fileID: 5) == 700)
    }

    @Test func aPositionPutioCannotTakeYetStaysPendingAtTheFirstStart() async throws {
        let putio = FakePutio()
        putio.failingSaves = 100
        let app = makeApp(putio)
        app.library.noteProgress(fileID: 5, seconds: 700)
        await app.startProfiles(now: Self.now)
        #expect(app.library.pendingPositions.map(\.fileID) == [5])
    }

    /// The app opens as the profile it held, before put.io is read: its positions, list and log, not the main one's.
    @Test func launchingAsAnotherProfile() async throws {
        let putio = LibraryIndexTests.tree()
        putio.accountUserID = 42
        let defaults = testDefaults()
        let keychain = InMemoryWatchLogStore()
        let store = LocalStore(fileURL: nil)
        let cache = LibraryCache(fileURL: nil)
        let before = makeApp(putio, keychain: keychain, defaults: defaults, store: store, cache: cache)
        await before.library.refresh()
        await before.startProfiles(now: Self.now)
        let sara = sara(before)
        await before.profiles.add(sara)
        await before.switchProfile(to: sara.id)
        before.library.noteProgress(fileID: 11, seconds: 300)
        await before.myList.toggle(Self.heat)
        await before.library.persist()

        let app = makeApp(putio, keychain: keychain, defaults: defaults, store: store, cache: cache)
        #expect(!app.library.followsSharedWatchState)
        #expect(app.settings.audioLanguage == "fr")
        await app.library.loadCached()
        #expect(app.library.resumeSeconds(fileID: 11) == 300)
        #expect(app.library.resumeSeconds(fileID: 10) == 0)
        await app.myList.load()
        #expect(app.myList.items.map(\.tmdbID) == [7])
        #expect(MyListLog.decode(keychain.read(account: MyListLog.account)).isEmpty)
        await app.syncWatchLog()
        #expect(app.watchLog.account == "watchlog.42.\(sara.id)")
    }

    /// No copy of the main profile to fall back to: everything a profile holds goes back to the defaults.
    @Test func fallingBackWithoutAMainCopyResetsEverythingTheProfileHeld() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        await app.episodeAlerts.setFollowing(Self.severance, true)
        await app.store.update {
            $0.recentSearches = ["heat"]
            $0.subtitleChoices[5] = SubtitleChoice.off
        }
        app.library.noteProgress(fileID: 5, seconds: 300)

        app.resetToMainOrDefaults(nil, withoutPutio: true)
        #expect(app.library.followsSharedWatchState)
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        #expect(app.settings.personal == AppSettings.defaults.personal)
        #expect(app.imdbLink == nil)
        for _ in 0..<20 where app.episodeAlerts.followed.count > 0 { await Task.yield() }
        let state = await app.store.snapshot
        #expect(state.followedShows.isEmpty)
        #expect(state.recentSearches.isEmpty)
        #expect(state.subtitleChoices.isEmpty)
        #expect(app.episodeAlerts.followed.isEmpty)
        #expect(app.myList.account == MyListLog.account)
    }

    /// Left as another profile with this device's things (settings, lists, saved library) but no put.io token (not
    /// restored from a backup): the app starts as one person with the defaults, and the main profile made or joined
    /// after signing in gets none of that profile's.
    @Test func aStaleProfileIsNeverTakenForMainAtLaunch() async throws {
        let putio = LibraryIndexTests.tree()
        putio.accountUserID = 42
        let defaults = testDefaults()
        let store = LocalStore(fileURL: nil)
        let cache = LibraryCache(fileURL: nil)
        let before = makeApp(putio, defaults: defaults, store: store, cache: cache)
        await before.library.refresh()
        await before.startProfiles(now: Self.now)
        let sara = sara(before)
        await before.profiles.add(sara)
        await before.switchProfile(to: sara.id)
        await before.episodeAlerts.setFollowing(Self.severance, true)
        await before.store.update { $0.subtitleChoices[11] = SubtitleChoice.off }
        before.library.noteProgress(fileID: 11, seconds: 300)
        await before.library.persist()

        let app = makeApp(putio, tokens: [.tmdb: "t"], defaults: defaults, store: store, cache: cache)
        await app.profileReset?.value
        #expect(app.settings.personal == AppSettings.defaults.personal)
        #expect(app.library.followsSharedWatchState)
        var state = await store.snapshot
        #expect(state.followedShows.isEmpty)
        #expect(state.subtitleChoices.isEmpty)

        app.setToken("p", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        let main = try #require(app.profiles.all.first { $0.isMain })
        #expect(!MyListLog.titles(main.followed).contains { $0.tmdbID == 95396 })
        #expect(main.subtitleChoices[11] == nil)
        #expect(main.settings.audioLanguage != "fr")
        // (put.io's own value for the file is the main profile's; Sara's 300 isn't.)
        #expect(main.watch.positions[11]?.seconds != 300)
        #expect(app.library.resumeSeconds(fileID: 11) != 300)
        state = await store.snapshot
        #expect(state.subtitleChoices[11] == nil)
    }

    /// The app quit while a profile was being applied: the next launch starts clean, then applies the profile picked.
    @Test func anApplyCutShortIsRedoneCleanAtLaunch() async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let store = LocalStore(fileURL: nil)
        let before = makeApp(putio, defaults: defaults, store: store)
        await before.startProfiles(now: Self.now)
        let sara = sara(before)
        await before.profiles.add(sara)
        await before.switchProfile(to: sara.id)
        await before.episodeAlerts.setFollowing(Self.severance, true)
        defaults.set(true, forKey: AppModel.applyPendingKey)

        let app = makeApp(putio, defaults: defaults, store: store)
        await app.profileReset?.value
        #expect(defaults.object(forKey: AppModel.applyPendingKey) == nil)
        #expect(app.settings.personal == AppSettings.defaults.personal)
        #expect(await store.snapshot.followedShows.isEmpty)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.profiles.active?.id == sara.id)
        #expect(app.settings.audioLanguage == "fr")
        let main = try #require(app.profiles.all.first { $0.isMain })
        #expect(!MyListLog.titles(main.followed).contains { $0.tmdbID == 95396 })
    }
}

/// Auto-clean with profiles: a finish by any profile counts, but a movie someone here is part-way through stays.
@MainActor
struct ProfilesAutoCleanTests {
    static let now = ProfilesTests.now
    static let day: TimeInterval = 86_400

    @Test func aMovieAnyProfileHereIsPartWayThroughIsNotCleaned() async throws {
        let app = AppProfilesTests().makeApp()
        await app.startProfiles(now: Self.now)
        var kid = Profile(name: "Kid", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        kid.watch.positions[2] = WatchProgress(seconds: 1800, at: Self.now, source: .device)
        kid.watch.positions[3] = WatchProgress(seconds: 0, at: Self.now, source: .device, finishedAt: Self.now)
        kid.watch.positions[4] = WatchProgress(seconds: 10, at: Self.now, source: .device)
        await app.profiles.add(kid)
        // Kid finished 1 here; main (the app's profile now) is part-way through it.
        app.library.noteProgress(fileID: 1, seconds: 2400, now: Self.now)
        #expect(app.autoCleanInProgress() == [1, 2])

        func movie(_ id: Int64) -> LibraryEntry {
            LibraryEntry(file: PutioFile(id: id, name: "f\(id).mkv", fileType: "VIDEO"),
                         match: LibraryMatch(tmdbID: Int(id), mediaType: .movie, season: nil, episode: nil, confidence: 1),
                         folderName: nil)
        }
        let finished = (1...4).map { FinishedFile(fileID: Int64($0), at: Self.now.addingTimeInterval(-40 * Self.day)) }
        let due = AutoCleaner.candidates(entries: (1...4).map { movie(Int64($0)) }, finished: finished, olderThanDays: 30,
                                         now: Self.now, inProgress: app.autoCleanInProgress())
        #expect(due.map(\.id) == [3, 4])
    }

    /// Main is part-way through a movie only as put.io knows it (its start-from): still spared while another profile
    /// is the app's (main's file doesn't keep put.io's positions).
    @Test func mainsPutioProgressCountsWhileAnotherProfileIsInUse() async throws {
        let putio = LibraryIndexTests.tree()
        let catalog = LibraryIndexTests.catalog
        let factory = ServiceFactory(makePutio: { _ in putio }, makeCatalog: { _ in catalog }, makeProvider: { _ in nil })
        let app = AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t"]), defaults: testDefaults(),
                           store: LocalStore(fileURL: nil), factory: factory, profilesDirectory: nil)
        await app.library.refresh()
        await app.startProfiles(now: Self.now)
        let sara = Profile(name: "Sara", icon: .star, isMain: false, settings: app.settings.personal, now: Self.now)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        #expect(app.autoCleanInProgress().isSuperset(of: [10, 12]))
    }
}
