import AMDBCore
import AMDBKit
import SwiftUI

struct SettingsView: View {
    static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("fa", "Persian (فارسی)"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
        ("it", "Italian"), ("pt", "Portuguese"), ("ru", "Russian"), ("ar", "Arabic"), ("tr", "Turkish"),
        ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("hi", "Hindi"),
    ]

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var username: String?
    /// What the pages edit: every change goes to the app as it's made (`onChange`), so going back from a page, closing
    /// Settings any way, or a relaunch never loses one. Read from the app once, when Settings opens, and again when the
    /// app's settings change elsewhere (a profile applied, a change made on another device).
    @State private var draft = AppSettings.defaults
    @State private var loaded = false
    @State private var subtitleEditMode: EditMode = .inactive
    @State private var tmdbDraft = ""
    @State private var mdblistDraft = ""
    /// Why the key just entered wasn't saved, shown under its field (saving used to fail without a word).
    @State private var tmdbProblem: String?
    @State private var mdblistProblem: String?
    @State private var subtitlesKeyDraft = ""
    @State private var subtitlesUser = ""
    @State private var subtitlesPassword = ""
    @State private var subtitlesStatus: String?
    @State private var signingIn = false
    @State private var libraryStatus: String?
    @State private var organizing = false
    @State private var alertsDenied = false

    private var openSubtitlesSection: some View {
        Section {
            LabeledContent("Search", value: app.hasSubtitleSearch ? (app.usesBundledOpenSubtitles ? "Built in" : "Connected") : "Not connected")
            if !app.usesBundledOpenSubtitles {
                if app.token(.opensubtitles) != nil {
                    Button("Remove OpenSubtitles API key", role: .destructive) { app.setToken(nil, for: .opensubtitles) }
                } else {
                    HStack {
                        SecureField("OpenSubtitles API key", text: $subtitlesKeyDraft)
                        Button("Save") {
                            app.setToken(subtitlesKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: .opensubtitles)
                            subtitlesKeyDraft = ""
                        }
                        .disabled(subtitlesKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            if let user = app.openSubtitlesUser {
                LabeledContent("Account", value: app.openSubtitlesAccount?.isVIP == true ? "\(user) · VIP" : user)
                Button("Sign out of OpenSubtitles", role: .destructive) { app.signOutOfOpenSubtitles(); subtitlesStatus = nil }
            } else if app.hasSubtitleSearch {
                TextField("OpenSubtitles username", text: $subtitlesUser)
                    .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $subtitlesPassword).textContentType(.password)
                Button {
                    Task { await signInToOpenSubtitles() }
                } label: {
                    if signingIn { ProgressView() } else { Text("Sign in") }
                }
                .disabled(subtitlesUser.isEmpty || subtitlesPassword.isEmpty || signingIn)
            }
            // The account in put.io's settings.json that OpenSubtitles refused says so too.
            if let status = subtitlesStatus ?? (app.openSubtitlesFileRejected ? "Wrong username or password." : nil) {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("OpenSubtitles")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("In the player, the subtitles button searches OpenSubtitles when put.io's subtitles are missing or out of sync. "
                     + "Without an account you get a few downloads a day; a free account gives 20, OpenSubtitles VIP about 1,000. "
                     + (app.usesBundledOpenSubtitles ? "" : "Get an API key at opensubtitles.com → API consumers."))
                // In settings.json in put.io's profiles folder (without put.io, on this device only).
                if app.putio != nil { Text("Saved in your put.io, so all your devices use it.") }
            }
        }
    }

    private func signInToOpenSubtitles() async {
        signingIn = true
        defer { signingIn = false }
        do {
            let login = try await app.signInToOpenSubtitles(username: subtitlesUser.trimmingCharacters(in: .whitespaces),
                                                            password: subtitlesPassword)
            subtitlesPassword = ""
            let level = login.isVIP ? "VIP" : "Free account"
            subtitlesStatus = login.allowedDownloads.map { "Signed in (\(level)). \($0) downloads a day." } ?? "Signed in (\(level))."
        } catch OpenSubtitlesError.badCredentials {
            subtitlesStatus = "Wrong username or password."
        } catch {
            subtitlesStatus = "Couldn't reach OpenSubtitles. Try again."
        }
    }

    @State private var confirmSignOut = false
    @State private var showProfiles = false
    @State private var changingPin = false
    @State private var imdbLink = ""
    @State private var imdbProblem: String?
    @State private var connectingIMDb = false

    var body: some View {
        NavigationStack {
            List {
                if app.profiles.isEnabled {
                    Section {
                        Button {
                            showProfiles = true
                        } label: {
                            HStack(spacing: 8) {
                                rowLabel("Profiles", "person.2.fill", .pink, value: app.profiles.active?.name)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings-profiles")
                        // The parent PIN that guards Kids profiles (from an ordinary profile only).
                        if app.hasKidsPin, !app.isKidsActive {
                            Button("Change PIN") { changingPin = true }
                                .foregroundStyle(.white)
                                .accessibilityIdentifier("settings-change-pin")
                        }
                    }
                }
                // The account's, not a profile's: not for Guest, a visitor (Kids sees Settings only behind the PIN).
                if !app.isGuest {
                    Section {
                        link("Media Servers", "externaldrive.connected.to.line.below.fill", .indigo, value: mediaSourcesSummary) { MediaServersView() }
                    }
                }
                Section { accountCard }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                Section {
                    link("Playback", "play.rectangle.fill", .blue, value: draft.autoPlayNextEpisode ? "Auto-play on" : nil) { playbackPage }
                    link("Subtitles", "captions.bubble.fill", .orange, value: subtitlesSummary) { subtitlesPage }
                    link("Notifications", "bell.badge.fill", .red,
                         value: draft.episodeAlerts ? "\(app.episodeAlerts.followed.count) shows" : "Off") { notificationsPage }
                    // The profile's own (each profile connects its watchlist), so here rather than among the shared
                    // services: a profile without one finds where to connect it.
                    // (Guest has no IMDb link.)
                    if !app.isGuest {
                        link("IMDb", "bookmark.fill", .yellow, value: imdbSummary) { Form { imdbSection } }
                            .accessibilityIdentifier("settings-imdb")
                    }
                }
                // This device's home: not for Guest, a visitor.
                if !app.isGuest {
                    Section {
                        link("House Lights", "lightbulb.fill", .orange, value: HouseLights.shared.settings.enabled ? "On" : "Off") { HouseLightsPage() }
                            .accessibilityIdentifier("settings-house-lights")
                        link("Apple TV", "appletv.fill", .gray, value: NowOnTV.shared.client.tvs.isEmpty ? nil : NowOnTV.shared.client.tvs.map(\.name).joined(separator: ", ")) { AppleTVPage() }
                            .accessibilityIdentifier("settings-apple-tv")
                    }
                }
                // Search sources live in put.io; Smart Get only when there's something to get with.
                if app.putio != nil {
                    Section {
                        if app.canGet {
                            link("Smart Get", "bolt.fill", .yellow, value: draft.oneTapGet ? smartGetSummary : "Off") { smartGetPage }
                        }
                        // Written to put.io: not for Guest.
                        if !app.isGuest {
                            link("Sources", "antenna.radiowaves.left.and.right", .purple, value: sourcesSummary) { sourcesPage }
                        }
                    }
                }
                Section {
                    link("Library", "square.stack.fill", .teal, value: draft.libraryAutoUpdate ? "Updates automatically" : "Manual") { libraryPage }
                    // Where the account's downloads go (and Organize library, which moves files in put.io): not for Guest.
                    if !app.isGuest {
                        link("put.io Folders", "folder.fill", .cyan, value: draft.moviesFolder == nil && draft.tvFolder == nil ? "Default" : "Custom") { foldersPage }
                    }
                    link("Storage & Downloads", "externaldrive.fill", .gray, value: nil) { storagePage }
                }
                Section {
                    // This device's service keys (TMDB, MDBList), used by everyone: not for Guest.
                    if !app.isGuest {
                        link("Connected Services", "link", .green, value: servicesSummary) { servicesPage }
                    }
                    link("About", "info.circle.fill", .gray, value: nil) { OpenSourceView(versionLine: versionLine) }
                } footer: {
                    Text(versionLine).frame(maxWidth: .infinity).padding(.top, 18)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .tint(Theme.good)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // Again after signing in to put.io from here (a Jellyfin server alone doesn't change it).
            .task(id: app.putio != nil) {
                username = try? await app.putio?.accountInfo().username
                await app.storage.refresh()
            }
            .alert("Sign out of put.io?", isPresented: $confirmSignOut) {
                Button("Cancel", role: .cancel) {}
                Button("Sign Out", role: .destructive) {
                    app.signOutOfPutio()
                    username = nil
                    router.popToRoot(.library)
                    dismiss()
                }
            } message: {
                Text("You can keep browsing without an account. Your downloads stay on this device for when you sign in again.")
            }
            .sheet(isPresented: $organizing) { OrganizeSheet(layout: FolderLayout(settings: draft)) }
            .fullScreenCover(isPresented: $showProfiles) {
                // Settings only shows behind the PIN in a Kids profile (`KidsPinGate`): it isn't asked again here.
                ProfilePicker(finish: { showProfiles = false }, close: { showProfiles = false })
                    .environment(\.kidsPinUnlocked, true)
            }
            .sheet(isPresented: $changingPin) { PinSheet(purpose: .change) {} }
        }
        // On the stack, not the list: the list disappears and appears again with every page pushed and popped, and
        // reading the app's settings then threw away what the page just changed.
        .task {
            if !loaded { draft = app.settings; loaded = true }
        }
        .onChange(of: draft) { _, newValue in if loaded, newValue != app.settings { app.updateSettings(newValue) } }
        // Another profile's settings now (or the profile's, changed on another device): what's shown here is theirs.
        .onChange(of: app.settings) { _, newValue in if loaded, newValue != draft { draft = newValue } }
    }

    // MARK: Hub

    /// put.io account: who, how much space, sign out; signed out, where to sign in.
    @ViewBuilder private var accountCard: some View {
        if app.putio != nil { signedInCard } else { signedOutCard }
    }

    /// Browsing works without an account; this is where to sign in later.
    private var signedOutCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "person.crop.circle")
                    .font(.title2.weight(.semibold))
                    .frame(width: 56, height: 56)
                    .background(.white.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not signed in").font(.title3.weight(.semibold))
                    Text("Sign in with put.io to play the movies and shows in your account.").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            PutioSignInButton().buttonStyle(.primaryPill)
        }
        .padding(18)
        .glassRounded(22)
    }

    private var signedInCard: some View {
        let name = username ?? "put.io"
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Text(String(name.prefix(1)).uppercased())
                    .font(.title2.weight(.bold))
                    .frame(width: 56, height: 56)
                    .background(LinearGradient(colors: [Color(red: 0.42, green: 0.36, blue: 0.95), Color(red: 1, green: 0.45, blue: 0.3)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.title3.weight(.semibold))
                    Text("put.io account").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                // Signing the device out of put.io is the account's: not for Guest.
                if app.putio != nil, !app.isGuest {
                    Button(role: .destructive) { confirmSignOut = true } label: {
                        Text("Sign Out").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.poor)
                            .padding(.horizontal, 16).frame(height: 40)
                            .glassCapsule()
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let disk = app.storage.disk {
                VStack(alignment: .leading, spacing: 6) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.1))
                            Capsule().fill(disk.fractionUsed > 0.9 ? Theme.poor : Theme.good)
                                .frame(width: proxy.size.width * min(1, disk.fractionUsed))
                        }
                    }
                    .frame(height: 6)
                    Text("\(Format.bytes(disk.used)) of \(Format.bytes(disk.size)) used · \(Format.bytes(disk.avail)) free")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .glassRounded(22)
    }

    private func link<Destination: View>(_ title: String, _ symbol: String, _ color: Color, value: String?,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
                .scrollContentBackground(.hidden)
                .background(Theme.sheet)
                .tint(Theme.good)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            rowLabel(title, symbol, color, value: value)
        }
    }

    private func rowLabel(_ title: String, _ symbol: String, _ color: Color, value: String?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(title)
            Spacer(minLength: 8)
            if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.vertical, 2)
    }

    private var subtitlesSummary: String {
        guard let first = draft.subtitleLanguages.first else { return "Off" }
        let name = SubtitleLanguagesEditor.name(first).components(separatedBy: " (").first ?? first
        return draft.subtitleLanguages.count > 1 ? "\(name) +\(draft.subtitleLanguages.count - 1)" : name
    }

    private var smartGetSummary: String {
        let quality = switch draft.smartGet.resolution { case 4320?: "8K"; case 2160?: "4K"; case 720?: "720p"; default: "1080p" }
        return draft.smartGet.maxSizeGB.map { "\(quality) · ≤ \(Int($0)) GB" } ?? quality
    }

    private var mediaSourcesSummary: String {
        let count = (app.putio != nil ? 1 : 0) + app.registry.servers.count + app.registry.plexServers.filter { !$0.isHidden }.count
            + app.registry.webdavServers.count + app.registry.folders.count + (app.registry.documentsListed ? 1 : 0)
        return count == 0 ? "None" : "\(count) connected"
    }

    private var servicesSummary: String {
        let count = [app.catalog != nil, app.hasRatings, app.hasSubtitleSearch].filter { $0 }.count
        return "\(count) connected"
    }

    private var imdbSummary: String {
        guard app.imdbWatchlist.isConnected else { return "Not connected" }
        let count = app.imdbWatchlist.items.count
        return app.imdbWatchlist.items.isEmpty && app.imdbWatchlist.isLoading ? "Connected" : "\(count) title\(count == 1 ? "" : "s")"
    }

    private var versionLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "Putio & Chill \(version) (\(build))"
    }

    // MARK: Pages

    private var playbackPage: some View {
        Form {
            Section {
                Toggle("Auto-play when ready", isOn: $draft.autoPlayCountdown)
                Toggle("Auto-play next episode", isOn: $draft.autoPlayNextEpisode)
            } footer: {
                Text("When ready: a video you asked for starts as soon as put.io has it. Next episode: Netflix-style countdown at the end credits.")
            }
            Section {
                Toggle("Skip intros automatically", isOn: $draft.skipIntros)
            } footer: {
                Text("Skips the opening titles of TV episodes when their times are known. Otherwise a Skip Intro button shows while they play.")
            }
            Section {
                Toggle("Ask for a rating after watching", isOn: $draft.askForRating)
            } footer: {
                Text("When you finish a movie or an episode, the app asks how it was, once. Your ratings stay in your profile.")
            }
            Section {
                Picker("Audio language", selection: $draft.audioLanguage) {
                    Text("Original").tag(String?.none)
                    ForEach(Self.languages, id: \.code) { Text($0.name).tag(String?.some($0.code)) }
                }
            }
            if BuiltInPlayer.isAvailable {
                Section {
                    Picker("Player for unsupported videos", selection: $draft.unsupportedVideoPlayer) {
                        Text("Built-in (recommended)").tag(UnsupportedVideoPlayer.builtIn)
                        Text("Convert (put.io or the server)").tag(UnsupportedVideoPlayer.convert)
                    }
                } footer: {
                    Text("Some videos (older formats like XviD or MPEG-2, or DTS and TrueHD sound) don't play in Apple's player. "
                         + "Built-in plays the original file right away; it converts it only if that fails too. Convert "
                         + "has put.io make an MP4 first (which can take a while), or a Jellyfin server convert it while streaming. AirPlay sends only the sound "
                         + "of videos in the built-in player.")
                }
            }
        }
    }

    private var subtitlesPage: some View {
        Form {
            SubtitleLanguagesEditor(languages: $draft.subtitleLanguages)
            Section {
                NavigationLink { SubtitleStyleEditor(style: $draft.subtitleStyle) } label: {
                    LabeledContent("Style", value: SubtitleSheet.summary(draft.subtitleStyle))
                }
            } footer: {
                Text("In the player, the subtitles button lists put.io's subtitles and searches OpenSubtitles.")
            }
            // The account's, not a profile's: not for Kids or Guest.
            if !app.isKidsActive, !app.isGuest { openSubtitlesSection }
        }
        .environment(\.editMode, $subtitleEditMode)
        .toolbar { if !draft.subtitleLanguages.isEmpty { EditButton() } }
        .onChange(of: draft.subtitleLanguages.isEmpty) { _, empty in if empty { subtitleEditMode = .inactive } }
    }

    private var notificationsPage: some View {
        Form {
            Section {
                Toggle("New episode alerts", isOn: $draft.episodeAlerts)
                Picker("Alert me at", selection: $draft.episodeAlertHour) {
                    Text("8:00 AM").tag(8)
                    Text("9:00 AM").tag(9)
                    Text("12:00 PM").tag(12)
                    Text("6:00 PM").tag(18)
                    Text("9:00 PM").tag(21)
                }
                .disabled(!draft.episodeAlerts)
            } footer: {
                Text("On the day a new episode comes out. Turn alerts on for a show with the bell in Coming Up → TV, or on the show's page.")
            }
            Section("Shows") {
                if app.episodeAlerts.followed.isEmpty {
                    Text("No shows yet. Tap the bell next to a show in Coming Up.").foregroundStyle(.secondary)
                }
                ForEach(app.episodeAlerts.followed) { saved in
                    Toggle(saved.title, isOn: Binding(get: { app.episodeAlerts.isFollowing(saved.tmdbID) }, set: { on in
                        Task {
                            await app.episodeAlerts.setFollowing(saved.catalogItem, on)
                            await EpisodeAlertScheduler.reschedule(app)
                        }
                    }))
                }
            }
        }
        // Notification permission is asked here, when alerts are turned on, not at first launch.
        .onChange(of: draft.episodeAlerts) { _, on in
            guard on else { return }
            Task {
                if !(await EpisodeAlertScheduler.requestPermission()) {
                    draft.episodeAlerts = false
                    alertsDenied = true
                }
            }
        }
        .alert("Notifications are off", isPresented: $alertsDenied) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Turn on notifications for Putio & Chill in the Settings app to get new-episode alerts.")
        }
        .onDisappear {
            // The time / on-off are the app's already (`onChange(of: draft)`); the alerts follow them.
            Task { await EpisodeAlertScheduler.reschedule(app) }
        }
    }

    private var smartGetPage: some View {
        Form {
            Section {
                Toggle("One-tap Get", isOn: $draft.oneTapGet)
                Picker("Quality", selection: $draft.smartGet.resolution) {
                    Text("8K").tag(Int?.some(4320))
                    Text("4K").tag(Int?.some(2160))
                    Text("1080p").tag(Int?.some(1080))
                    Text("720p").tag(Int?.some(720))
                }
                .disabled(!draft.oneTapGet)
                Picker("Max size", selection: $draft.smartGet.maxSizeGB) {
                    Text("5 GB").tag(Double?.some(5))
                    Text("10 GB").tag(Double?.some(10))
                    Text("20 GB").tag(Double?.some(20))
                    Text("40 GB").tag(Double?.some(40))
                    Text("No limit").tag(Double?.none)
                }
                .disabled(!draft.oneTapGet)
            } footer: {
                Text("Get & Watch sends the release with the most seeders that matches. Versions is always one tap away.")
            }
            Section {
                Picker("Versions list shows", selection: $draft.defaultResolution) {
                    Text("All").tag(Int?.none)
                    Text("8K").tag(Int?.some(4320))
                    Text("4K").tag(Int?.some(2160))
                    Text("1080p").tag(Int?.some(1080))
                    Text("720p").tag(Int?.some(720))
                }
            }
            Section {
                Toggle("Make room on put.io when a download doesn't fit", isOn: $draft.makeRoom)
                    .accessibilityIdentifier("settings.makeRoom")
            } footer: {
                Text("Offers to delete what you haven't watched for the longest, a whole download at a time, and always asks first. "
                     + "Nothing you're watching or saved to My List is ever offered. Off: just says there isn't enough space.")
            }
            Section {
                Toggle("Keep one version", isOn: $draft.keepOneVersion)
                    .accessibilityIdentifier("settings.keepOneVersion")
            } footer: {
                Text("Getting another version of a movie or episode stops the one still downloading, and replaces the one you "
                     + "have once the new one is ready. The old one goes to put.io's Trash.")
            }
        }
    }

    /// "4 on", or "None" without a sources file.
    private var sourcesSummary: String {
        guard let sources = app.searchSources.file?.sources, !sources.isEmpty else { return "None" }
        return "\(sources.filter { draft.isSourceEnabled($0.id) }.count) on"
    }

    private var sourcesPage: some View {
        Form {
            Section {
                Text(app.searchSources.statusText())
                    .font(.callout)
                    .foregroundStyle(app.searchSources.statusIsProblem ? Theme.poor : .primary)
                Button {
                    Task { await app.reloadSearchSources(force: true) }
                } label: {
                    if app.searchSources.isLoading {
                        HStack(spacing: 8) { ProgressView(); Text("Reading put.io…") }
                    } else {
                        Label("Reload from put.io", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(app.searchSources.isLoading)
                .accessibilityIdentifier("settings.sources.reload")
            } footer: {
                Text("Search sources come from a file named \(SourcesFile.fileName) in the top folder of your put.io. "
                     + "The app doesn't include any. After you change the file on put.io, reload it here.")
            }
            if let sources = app.searchSources.file?.sources, !sources.isEmpty {
                Section("Sources") {
                    ForEach(sources) { recipe in
                        Toggle(isOn: Binding(get: { draft.isSourceEnabled(recipe.id) },
                                             set: { draft.setSource(recipe.id, name: recipe.name, enabled: $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(recipe.name)
                                Text(recipe.summary).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let problems = app.searchSources.file?.problems, !problems.isEmpty {
                Section("Not used") {
                    ForEach(problems.indices, id: \.self) { index in
                        Text(problems[index].message).font(.footnote).foregroundStyle(Theme.poor)
                    }
                }
            }
        }
    }

    private var libraryPage: some View {
        Form {
            Section {
                Toggle("Update automatically", isOn: $draft.libraryAutoUpdate)
                if draft.libraryAutoUpdate {
                    Picker("Check for new videos every", selection: $draft.libraryUpdateMinutes) {
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                        Text("Hour").tag(60)
                        Text("6 hours").tag(360)
                        Text("Day").tag(1440)
                    }
                }
            } footer: {
                Text("Your library is saved on this device so the app opens instantly. With automatic updates on, it checks your libraries at this interval while the app is open and now and then in the background, and tells you when something new arrives.")
            }
            Section {
                Button {
                    Task {
                        libraryStatus = "Updating…"
                        let before = app.library.entries.count
                        await app.refreshLibraryIfDue(force: true)
                        let difference = app.library.entries.count - before
                        libraryStatus = app.library.lastError != nil ? "Couldn't update your library."
                            : difference > 0 ? "Updated · \(difference) new" : "Up to date"
                    }
                } label: {
                    HStack {
                        Text("Update now")
                        Spacer()
                        if app.library.isRefreshing { ProgressView() }
                    }
                }
                .disabled(app.library.isRefreshing || app.putio == nil)
                LabeledContent("Last updated", value: libraryStatus ?? app.library.lastUpdated
                    .map { LibraryFreshness.relative($0, now: .now).capitalizedFirst } ?? "Never")
            }
        }
    }

    private var foldersPage: some View {
        Form {
            Section {
                NavigationLink {
                    PutioFolderPicker(title: "Movies Folder", defaultPath: FolderLayout.defaultMoviesPath.joined(separator: "/"),
                                      selection: $draft.moviesFolder)
                } label: {
                    LabeledContent("Movies", value: draft.moviesFolder?.path ?? FolderLayout.defaultMoviesPath.joined(separator: "/"))
                }
                NavigationLink {
                    PutioFolderPicker(title: "TV Folder", defaultPath: FolderLayout.defaultTVPath.joined(separator: "/"), selection: $draft.tvFolder)
                } label: {
                    LabeledContent("TV shows", value: draft.tvFolder?.path ?? FolderLayout.defaultTVPath.joined(separator: "/"))
                }
                Toggle("Season folders", isOn: $draft.seasonFolders)
            } footer: {
                Text("New downloads go to \(FolderLayout(settings: draft).displayPath(kind: .movie, title: "", season: nil)) and \(FolderLayout(settings: draft).displayPath(kind: .tv, title: "Show", season: draft.seasonFolders ? 1 : nil)). Your library shows Movies, TV Series and the folders picked here, plus videos at the top of your put.io; Files shows everything.")
            }
            Section {
                Button("Organize library…") { organizing = true }
                    .disabled(app.putio == nil || app.library.entries.isEmpty)
            } footer: {
                Text("Moves files you added elsewhere into these folders; you'll see the list first.")
            }
        }
    }

    private var storagePage: some View {
        Form {
            // put.io only: nothing is ever deleted from another source.
            if app.putio != nil {
                Section {
                    Picker("Delete finished movies", selection: $draft.autoCleanDays) {
                        Text("Never").tag(Int?.none)
                        Text("After 7 days").tag(Int?.some(7))
                        Text("After 30 days").tag(Int?.some(30))
                        Text("After 90 days").tag(Int?.some(90))
                    }
                } header: {
                    Text("put.io")
                } footer: {
                    Text("Only movies you watched to the end in Putio & Chill are deleted from put.io, never shows or unwatched files. You'll see the list before the first cleanup.")
                }
            }
            Section {
                Toggle("Play downloads when available", isOn: $draft.preferDownloads)
                Toggle("Data saver downloads", isOn: $draft.downloadDataSaver)
            } header: {
                Text("This device")
            } footer: {
                Text("Data saver keeps offline downloads small (about 1 GB per hour).")
            }
        }
    }

    /// IMDb watchlist: paste a profile or watchlist link; the list must be public (read-only).
    private var imdbSection: some View {
        Section {
            if app.imdbWatchlist.isConnected {
                LabeledContent("IMDb Watchlist", value: app.imdbWatchlist.isLoading ? "Loading…"
                    : "\(app.imdbWatchlist.items.count) title\(app.imdbWatchlist.items.count == 1 ? "" : "s")")
                if let problem = app.imdbWatchlist.problem { Text(problem).font(.footnote).foregroundStyle(Theme.okay) }
                // What IMDb says you've watched, and when it was last read (every 15 minutes while the app is open).
                let history = app.watchHistory
                LabeledContent("Watched", value: history.isLoading && history.imdb.isEmpty ? "Loading…" : history.stats.watchedText)
                    .accessibilityIdentifier("imdb-watched")
                if history.stats.movies + history.stats.shows > 0 {
                    LabeledContent("Rated", value: history.stats.ratedText)
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    LabeledContent("Last synced", value: IMDbWatchStats.lastSyncedText(
                        history.lastLoaded, failed: history.lastSyncFailed,
                        loading: history.isLoading || app.imdbWatchlist.isLoading, now: context.date))
                }
                .accessibilityIdentifier("imdb-last-synced")
                Button("Sync Now") { Task { await app.syncIMDb(force: true) } }
                    .disabled(history.isLoading || app.imdbWatchlist.isLoading)
                if let problem = history.problem { Text(problem).font(.footnote).foregroundStyle(Theme.okay) }
                Button("Disconnect IMDb", role: .destructive) { app.disconnectIMDb() }
            } else {
                TextField("IMDb profile or watchlist link", text: $imdbLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button {
                    connectingIMDb = true
                    Task {
                        imdbProblem = await app.connectIMDb(imdbLink)
                        connectingIMDb = false
                        if imdbProblem == nil { imdbLink = "" }
                    }
                } label: {
                    HStack {
                        Text("Connect IMDb")
                        Spacer()
                        if connectingIMDb { ProgressView() }
                    }
                }
                .disabled(imdbLink.trimmingCharacters(in: .whitespaces).isEmpty || connectingIMDb)
                if let imdbProblem { Text(imdbProblem).font(.footnote).foregroundStyle(Theme.poor) }
            }
        } header: {
            Text("IMDb")
        } footer: {
            Text((app.profiles.isEnabled ? "Each profile connects its own IMDb. " : "")
                 + "Your IMDb watchlist shows on Home (here and on Apple TV). Paste the link to your IMDb watchlist or profile (IMDb app: Watchlist → Share → Copy link). It must be public: on imdb.com open your Watchlist → Edit → Privacy → Public. Your public ratings and check-ins tell Surprise me what you've watched, and Blast from the past picks from them. The app only reads.")
        }
    }

    private var servicesPage: some View {
        Form {
            Section {
                LabeledContent("TMDB", value: app.usesBundledTMDB ? "Built in" : (app.catalog == nil ? "Not connected" : "Connected"))
                if !app.usesBundledTMDB {
                    HStack {
                        SecureField("Replace TMDB token", text: $tmdbDraft)
                        Button("Save") {
                            Task {
                                let token = tmdbDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                tmdbProblem = await Self.keyProblem(service: "TMDB") { try await app.validateTMDB(token) }
                                if tmdbProblem == nil { app.setToken(token, for: .tmdb); tmdbDraft = "" }
                            }
                        }
                        .disabled(tmdbDraft.isEmpty)
                    }
                    if let tmdbProblem { Text(tmdbProblem).font(.footnote).foregroundStyle(Theme.poor) }
                }
            } header: {
                Text("Catalog")
            } footer: {
                Text("Titles, artwork, cast and recommendations.")
            }
            Section {
                LabeledContent("MDBList", value: app.usesBundledMDBList ? "Built in" : app.hasRatings ? "Connected" : "Not connected")
                if app.usesBundledMDBList {
                    EmptyView()
                } else if app.hasRatings {
                    Button("Remove MDBList key", role: .destructive) { app.setToken(nil, for: .mdblist) }
                } else {
                    HStack {
                        SecureField("MDBList API key", text: $mdblistDraft)
                        Button("Save") {
                            Task {
                                let key = mdblistDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                mdblistProblem = await Self.keyProblem(service: "MDBList") { try await app.validateMDBList(key) }
                                if mdblistProblem == nil { app.setToken(key, for: .mdblist); mdblistDraft = "" }
                            }
                        }
                        .disabled(mdblistDraft.isEmpty)
                    }
                    if let mdblistProblem { Text(mdblistProblem).font(.footnote).foregroundStyle(Theme.poor) }
                }
            } header: {
                Text("Ratings")
            } footer: {
                Text("Extra ratings come from MDBList with your own free MDBList key: IMDb, Rotten Tomatoes, Metacritic and Letterboxd scores on title pages.")
            }
        }
    }
}

private extension SettingsView {
    /// Runs a key check; nil when the key works, else what to tell the user: the key is wrong, or the service
    /// couldn't be reached (so a good key isn't blamed for a bad connection).
    static func keyProblem(service: String, _ check: () async throws -> Void) async -> String? {
        do {
            try await check()
            return nil
        } catch let error as URLError where error.code != .userAuthenticationRequired {
            return "Couldn't reach \(service). Check your connection and try again."
        } catch {
            return "This key didn't work. Check it and try again."
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
