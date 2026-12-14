import AMDBCore
import Foundation

// OpenSubtitles once per put.io account: the key and account live in put.io's settings.json (`AccountSettings`), which
// every device reads at launch and after a profile refresh; the Keychain keeps a copy for when put.io can't be read.
//
// - Changes made here are written to the file one after another (`accountSettingsWrites`); one put.io didn't get is
//   marked (`openSubtitlesUnsentKey`) and sent before the next read takes the file's values.
// - The first read of an account's file on a device (`openSubtitlesReadKey`) fills in what this device has and the file
//   lacks; after that a part missing from the file means it was removed (a sign-out, Remove OpenSubtitles API key).
// - The Keychain's values belong to the put.io account they were last read with (`openSubtitlesOwnerKey`): reading
//   another account's file forgets them first, so one person's OpenSubtitles login never goes into another's put.io.
extension AppModel {
    /// The parts of the OpenSubtitles settings a change here touched (and put.io may not have yet).
    enum OpenSubtitlesPart: String, CaseIterable, Sendable { case key, account }

    /// Per device: the parts changed here that put.io's settings.json didn't get yet (its write failed). Part names only.
    static let openSubtitlesUnsentKey = "amdb.openSubtitles.unsent"
    /// Per device: the put.io account (`openSubtitlesAccountID`) whose OpenSubtitles values the Keychain holds.
    static let openSubtitlesOwnerKey = "amdb.openSubtitles.owner"
    /// Per device and put.io account (`.<account id>`): its settings.json was read here once (put.io answered).
    static let openSubtitlesReadKey = "amdb.openSubtitles.read"

    /// A put.io account as these keys name it: its id (never the username or email; a hash of the username only when
    /// put.io gives no id).
    static func openSubtitlesAccountID(_ info: PutioAccount) -> String {
        info.userId.map { "id.\($0)" } ?? "name.\(tokenHash(info.username.lowercased()))"
    }

    var unsentOpenSubtitles: Set<OpenSubtitlesPart> {
        get { Set((userDefaults.stringArray(forKey: Self.openSubtitlesUnsentKey) ?? []).compactMap(OpenSubtitlesPart.init)) }
        set { userDefaults.set(newValue.isEmpty ? nil : newValue.map(\.rawValue).sorted(), forKey: Self.openSubtitlesUnsentKey) }
    }

    // MARK: Sign-in

    /// Signs in to OpenSubtitles and saves the account in put.io's settings.json, so every device uses it (the
    /// Keychain keeps a copy; without put.io, only there).
    public func signInToOpenSubtitles(username: String, password: String) async throws -> OpenSubtitlesLogin {
        guard let subtitleService else { throw OpenSubtitlesError.badCredentials }
        let login = try await subtitleService.login(username: username, password: password)
        tokens.write(username, for: .opensubtitlesUsername)
        tokens.write(password, for: .opensubtitlesPassword)
        openSubtitlesUser = username
        openSubtitlesLogin = login
        openSubtitlesFileRejected = false
        rejectedOpenSubtitlesAccount = nil
        noteSubtitleTokens()
        openSubtitlesChanged(.account)
        return login
    }

    /// Signs out here and removes the account from put.io's settings.json (the key and anything else in it stay).
    public func signOutOfOpenSubtitles() {
        tokens.write(nil, for: .opensubtitlesUsername)
        tokens.write(nil, for: .opensubtitlesPassword)
        openSubtitlesUser = nil
        openSubtitlesLogin = nil
        openSubtitlesFileRejected = false
        noteSubtitleTokens()
        openSubtitlesChanged(.account)
    }

    /// Signed-in session for downloads; signs in again with the saved account when needed. Nil when signed out. A
    /// sign-in that finishes after the account changed isn't kept.
    func openSubtitlesSession() async -> OpenSubtitlesLogin? {
        if let openSubtitlesLogin { return openSubtitlesLogin }
        guard let subtitleService, let username = tokens.read(.opensubtitlesUsername),
              let password = tokens.read(.opensubtitlesPassword),
              let login = try? await subtitleService.login(username: username, password: password) else { return nil }
        guard tokens.read(.opensubtitlesUsername) == username else { return nil }
        openSubtitlesLogin = login
        return login
    }

    // MARK: Writing settings.json

    /// A change made here goes to put.io's settings.json.
    func openSubtitlesChanged(_ part: OpenSubtitlesPart) {
        openSubtitlesChanges += 1
        sendOpenSubtitles([part])
    }

    /// Writes this device's OpenSubtitles parts (as the Keychain has them now), with any still unsent, into put.io's
    /// settings.json, after the writes before it. A part stays marked unsent until a write carrying it succeeds and no
    /// later one carries it. Without put.io (media servers only) there's no file: the Keychain alone keeps them.
    func sendOpenSubtitles(_ changed: Set<OpenSubtitlesPart>) {
        guard let putio, !changed.isEmpty else { return }
        unsentOpenSubtitles.formUnion(changed)
        let parts = unsentOpenSubtitles
        openSubtitlesSends += 1
        let send = openSubtitlesSends
        for part in parts { openSubtitlesLastSend[part] = send }
        let account = profilesAccountGeneration
        let (key, username, password) = (tokens.read(.opensubtitles), tokens.read(.opensubtitlesUsername),
                                         tokens.read(.opensubtitlesPassword))
        let previous = accountSettingsWrites
        accountSettingsWrites = Task { [weak self] in
            await previous?.value
            let sent = (try? await ProfileStore(putio: putio).updateAccountSettings { settings in
                if parts.contains(.key) { settings.openSubtitles.apiKey = key }
                if parts.contains(.account) {
                    settings.openSubtitles.username = username
                    settings.openSubtitles.password = password
                }
            }) != nil
            guard sent, let self, account == self.profilesAccountGeneration else { return }
            // Only what this write carried, and only parts no later write carries (that one marks them).
            self.unsentOpenSubtitles.subtract(parts.filter { self.openSubtitlesLastSend[$0] == send })
        }
    }

    // MARK: Reading settings.json

    /// Reads put.io's settings.json (the profiles starting or refreshing; nothing waits for it) and puts its
    /// OpenSubtitles key and account in place. One read at a time per put.io account.
    func readAccountSettings() {
        guard let putio else { return }
        let account = profilesAccountGeneration
        if accountSettingsRead != nil, accountSettingsReadAccount == account { return }
        accountSettingsReadAccount = account
        accountSettingsRead = Task { [weak self] in
            await self?.loadAccountSettings(putio: putio, account: account)
            if let self, self.accountSettingsReadAccount == account { self.accountSettingsRead = nil }
        }
    }

    /// When put.io answers, the file wins over the Keychain copy (but for what a device's first read fills in); when
    /// it doesn't, the Keychain copy stands.
    private func loadAccountSettings(putio: any PutioService, account: Int) async {
        await accountSettingsWrites?.value
        // Which put.io account this is: what this device did with its file is kept under its id.
        guard let info = try? await putio.accountInfo(), account == profilesAccountGeneration else { return }
        let owner = Self.openSubtitlesAccountID(info)
        // Another put.io account's OpenSubtitles values are forgotten before this one's file is read or written.
        if let held = userDefaults.string(forKey: Self.openSubtitlesOwnerKey), held != owner { forgetOpenSubtitles() }
        userDefaults.set(owner, forKey: Self.openSubtitlesOwnerKey)
        // What changed here goes first, so the file read after has it.
        if !unsentOpenSubtitles.isEmpty {
            sendOpenSubtitles(unsentOpenSubtitles)
            await accountSettingsWrites?.value
            guard unsentOpenSubtitles.isEmpty, account == profilesAccountGeneration else { return }
        }
        let changes = openSubtitlesChanges
        let read: AccountSettings?
        do { read = try await ProfileStore(putio: putio).accountSettings() } catch { return }
        guard account == profilesAccountGeneration, changes == openSubtitlesChanges else { return }
        var file = read?.openSubtitles ?? AccountSettings.OpenSubtitles()
        let readKey = "\(Self.openSubtitlesReadKey).\(owner)"
        if !userDefaults.bool(forKey: readKey) {
            // This device's first read of the account's file: a part the file lacks can't be told from one never set,
            // so what this device has fills it in (it was set before there was a file, or on a build with a key built
            // in). From now on a missing part means removed. Once only: a file deleted later isn't written again.
            userDefaults.set(true, forKey: readKey)
            var fill: Set<OpenSubtitlesPart> = []
            if file.apiKey == nil, let key = tokens.read(.opensubtitles) {
                fill.insert(.key)
                file.apiKey = key
            }
            if file.username == nil || file.password == nil,
               let username = tokens.read(.opensubtitlesUsername), let password = tokens.read(.opensubtitlesPassword) {
                fill.insert(.account)
                file.username = username
                file.password = password
            }
            sendOpenSubtitles(fill)
        }
        await adoptOpenSubtitles(file, changes: changes)
    }

    /// The put.io account changed to another: the OpenSubtitles key and account kept here were the other account's.
    /// Forgotten (the bundled key, when the app has one, is used again).
    private func forgetOpenSubtitles() {
        for key in [TokenKey.opensubtitles, .opensubtitlesUsername, .opensubtitlesPassword] { tokens.write(nil, for: key) }
        rebuildSubtitles()
        openSubtitlesFileRejected = false
        rejectedOpenSubtitlesAccount = nil
        noteSubtitleTokens()
    }

    /// The file's OpenSubtitles key and account become this device's (the Keychain keeps a copy). A new account is
    /// signed in to at once, so search and offline subtitles use it without a relaunch; one OpenSubtitles refuses is
    /// said in Settings (`openSubtitlesFileRejected`), and the file stays.
    private func adoptOpenSubtitles(_ file: AccountSettings.OpenSubtitles, changes: Int) async {
        if tokens.read(.opensubtitles) != file.apiKey {
            // None in the file: the bundled key, when the app has one.
            tokens.write(file.apiKey, for: .opensubtitles)
            rebuildSubtitles()
        }
        guard let username = file.username, let password = file.password else {
            tokens.write(nil, for: .opensubtitlesUsername)
            tokens.write(nil, for: .opensubtitlesPassword)
            openSubtitlesUser = nil
            openSubtitlesLogin = nil
            openSubtitlesFileRejected = false
            noteSubtitleTokens()
            return
        }
        let same = tokens.read(.opensubtitlesUsername) == username && tokens.read(.opensubtitlesPassword) == password
        var hasher = Hasher()
        hasher.combine(username)
        hasher.combine(password)
        let fingerprint = hasher.finalize()
        // Already this device's (signed in when next needed), or refused already this session.
        guard !same, fingerprint != rejectedOpenSubtitlesAccount else { return noteSubtitleTokens() }
        tokens.write(username, for: .opensubtitlesUsername)
        tokens.write(password, for: .opensubtitlesPassword)
        openSubtitlesUser = username
        openSubtitlesLogin = nil
        openSubtitlesFileRejected = false
        noteSubtitleTokens()
        guard let subtitleService else { return }
        do {
            let login = try await subtitleService.login(username: username, password: password)
            guard changes == openSubtitlesChanges, openSubtitlesUser == username else { return }
            openSubtitlesLogin = login
        } catch OpenSubtitlesError.badCredentials {
            guard changes == openSubtitlesChanges, openSubtitlesUser == username else { return }
            rejectedOpenSubtitlesAccount = fingerprint
            tokens.write(nil, for: .opensubtitlesUsername)
            tokens.write(nil, for: .opensubtitlesPassword)
            openSubtitlesUser = nil
            openSubtitlesLogin = nil
            openSubtitlesFileRejected = true
            noteSubtitleTokens()
        } catch {
            // OpenSubtitles couldn't be reached: the account stays, signed in to when next needed.
        }
    }

    /// The OpenSubtitles keys were written here: the iCloud Keychain check (`reloadSyncedTokens`) doesn't take them
    /// for keys that arrived from another device.
    func noteSubtitleTokens() {
        for key in [TokenKey.opensubtitles, .opensubtitlesUsername, .opensubtitlesPassword] { lastTokens[key] = tokens.read(key) }
    }

    /// The OpenSubtitles client for the key in use (the Keychain's, else the bundled one).
    func rebuildSubtitles() {
        subtitleService = (tokens.read(.opensubtitles) ?? bundledOpenSubtitlesKey).map(factory.makeSubtitles)
        hasSubtitleSearch = subtitleService != nil
        openSubtitlesUser = tokens.read(.opensubtitlesUsername)
        openSubtitlesLogin = nil
    }
}
