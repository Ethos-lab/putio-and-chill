import AMDBKit
import SwiftUI

/// Adds a profile (`profile` nil) or edits one on Apple TV: its name, one of the icons, and whether it's a Kids profile
/// (the child's birth month and year). A photo chosen on another device shows (there's no photo picking on TV); picking
/// an icon replaces it, as on iPhone. Save writes it to put.io at once; the first Kids profile makes the parent PIN
/// first. A new profile can start with this TV's watch history while no profile has it yet.
struct TVProfileEditor: View {
    let profile: Profile?
    /// A new profile took this TV's history (`AppModel.claimHistory`): whoever added it is the one watching.
    var tookHistory: ((String) -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var icon: ProfileIcon
    /// An icon was picked over the profile's photo: the photo goes on Save.
    @State private var photoRemoved = false
    /// A new profile's empty name isn't called a problem before anything was typed.
    @State private var nameEdited = false
    @State private var saving = false
    @State private var confirmDelete = false
    /// "Start with this device's watch history" (off: it goes into the main profile at the first pick).
    @State private var takesHistory = false
    /// Added, but the history couldn't be moved to it: Save tries that again (the profile isn't added twice).
    @State private var addedID: String?
    @State private var historyProblem: String?
    @FocusState private var focus: Field?
    /// "Kids profile" and the child's birth month and year. One whose Kids entry this build can't read shows as a Kids
    /// profile and is kept as it is unless something here is changed (`kidsChanged`).
    @State private var isKids: Bool
    @State private var birthMonth: Int
    @State private var birthYear: Int
    /// Save waits for the parent PIN to be made (the first Kids profile).
    @State private var askingForPin = false
    @State private var askingNewPinToDelete = false

    private enum Field: Hashable { case name, icon(ProfileIcon), save }

    private static let iconSize: CGFloat = 120

    init(profile: Profile?, tookHistory: ((String) -> Void)? = nil) {
        self.profile = profile
        self.tookHistory = tookHistory
        _name = State(initialValue: profile?.name ?? "")
        _icon = State(initialValue: profile.map { ProfileIcon.named($0.picture.icon) } ?? .popcorn)
        let birth = Self.birth(of: profile)
        _isKids = State(initialValue: profile?.isKids ?? false)
        _birthMonth = State(initialValue: birth.month)
        _birthYear = State(initialValue: birth.year)
    }

    /// The birth month and year the choices start on: the profile's, else this month eight years ago (within the years
    /// offered).
    private static func birth(of profile: Profile?) -> (month: Int, year: Int) {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let years = KidsInfo.birthYears(now: now)
        if let kids = profile?.kids, years.contains(kids.birthYear) { return (kids.birthMonth, kids.birthYear) }
        return (calendar.component(.month, from: now), calendar.component(.year, from: now) - 8)
    }

    /// The Kids entry as the editor would save it (nil: an ordinary profile). The main profile is never a Kids one.
    private var kidsChoice: KidsInfo? {
        isKids && profile?.isMain != true ? KidsInfo(birthYear: birthYear, birthMonth: birthMonth) : nil
    }

    /// Anything in the Kids section differs from the profile's.
    private var kidsChanged: Bool {
        guard let profile else { return kidsChoice != nil }
        if isKids != profile.isKids { return true }
        let start = Self.birth(of: profile)
        return isKids && (birthMonth != start.month || birthYear != start.year)
    }

    /// Only an ordinary profile makes or changes a Kids profile; never the main profile.
    private var showsKids: Bool { profile?.isMain != true && !app.isKidsActive }

    private var nameProblem: String? { app.profiles.nameProblem(name, excluding: profile?.id ?? addedID) }

    private var shownPhoto: Data? {
        guard !photoRemoved, let profile, profile.picture.photoAt != nil else { return nil }
        return app.profiles.photos[profile.id]
    }

    private var offersHistory: Bool { profile == nil && app.hasUnclaimedHistory }

    var body: some View {
        // The birth month and year are lists pushed over the editor (`TVChoice`).
        NavigationStack { page }
    }

    private var page: some View {
        VStack(spacing: offersHistory || (showsKids && isKids) ? 36 : 56) {
            Text(profile == nil ? "Add Profile" : "Edit Profile")
                .font(.system(size: 56, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 100) {
                nameColumn
                iconGrid
            }
            if offersHistory { historySwitch }
            buttons
            if let problem = app.profiles.problem {
                Text(problem).font(.system(size: 26)).foregroundStyle(Theme.poor).multilineTextAlignment(.center)
            }
        }
        // While saving, presses do nothing (each action checks `saving`) rather than everything being disabled:
        // a disabled Save would drop focus.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color.black
                // The profile's own colours, faintly, behind it.
                RadialGradient(colors: [AvatarView.colors(icon)[0].opacity(0.28), .clear], center: .topLeading,
                               startRadius: 0, endRadius: 1300)
                    .animation(.easeInOut(duration: 0.4), value: icon)
            }
            .ignoresSafeArea()
        }
        .defaultFocus($focus, .name)
        // Menu is Cancel, except while saving (put.io may still be answering).
        .onExitCommand { if !saving { dismiss() } }
        .interactiveDismissDisabled(saving)
        .fullScreenCover(isPresented: $askingForPin) { TVPinSheet(purpose: .create) { Task { await save() } } }
        // Deleting a Kids profile resets the PIN; with other Kids profiles left, a new one is set first.
        .fullScreenCover(isPresented: $askingNewPinToDelete) {
            TVPinSheet(purpose: .create) { Task { await delete(resetsKidsPin: false) } }
        }
        .confirmationDialog("Delete \(profile?.name ?? name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) {
                if let profile, app.deletingNeedsNewKidsPin(profile.id) { askingNewPinToDelete = true } else { Task { await delete() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .onAppear {
            guard profile == nil else { return }
            // A new profile starts on an icon nobody has yet, ready for its name.
            let taken = Set(app.profiles.all.map(\.picture.icon))
            icon = ProfileIcon.allCases.first { !taken.contains($0.rawValue) } ?? .popcorn
        }
    }

    // MARK: Parts

    private var nameColumn: some View {
        VStack(spacing: showsKids && isKids ? 24 : 36) {
            // Smaller while the birth month and year show, so everything fits on the screen.
            AvatarView(profile: preview, photo: shownPhoto, size: showsKids && isKids ? 170 : 260)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                .accessibilityElement()
                .accessibilityLabel(shownPhoto == nil ? "Picture: \(Self.iconName(icon))" : "Picture: photo")
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: $name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .name)
                    // (Focus is on Save while saving: nothing to drop.)
                    .disabled(saving)
                    .accessibilityIdentifier("profile-name")
                // Room kept for the line, so the layout doesn't jump as it comes and goes.
                Text((nameEdited || profile != nil ? nameProblem : nil) ?? " ")
                    .font(.system(size: 24))
                    .foregroundStyle(Theme.poor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 520)
            if showsKids { kidsRows.frame(width: 520) }
        }
        .onChange(of: name) { _, _ in nameEdited = true }
        .animation(.snappy, value: isKids)
    }

    private var kidsRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Kids profile", isOn: Binding(get: { isKids }, set: { if !saving { isKids = $0 } }))
                .accessibilityIdentifier("profile-kids")
            if isKids {
                TVChoice(title: "Birth month", selection: $birthMonth,
                         options: (1...12).map { (Calendar.current.monthSymbols[$0 - 1], $0) })
                    .accessibilityIdentifier("profile-birth-month")
                TVChoice(title: "Birth year", selection: $birthYear,
                         options: KidsInfo.birthYears(now: Date()).map { (String($0), $0) })
                    .accessibilityIdentifier("profile-birth-year")
                Text("Shows only movies and series rated for their age. Everything else is hidden.")
                    .font(.system(size: 22))
                    .foregroundStyle(TVMetrics.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .focusSection()
    }

    private var iconGrid: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Picture")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(TVMetrics.secondaryText)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.iconSize + 16), spacing: 36), count: 6), alignment: .leading,
                      spacing: 40) {
                ForEach(ProfileIcon.allCases, id: \.self) { iconButton($0) }
            }
        }
        .focusSection()
    }

    private func iconButton(_ choice: ProfileIcon) -> some View {
        // A photo is the picture while there is one: no icon is ringed then.
        let selected = choice == icon && shownPhoto == nil
        return Button {
            guard !saving else { return }
            icon = choice
            if profile?.picture.photoAt != nil { photoRemoved = true }
        } label: {
            AvatarView(profile: Self.sample(choice), photo: nil, size: Self.iconSize)
                .padding(8)
                .overlay { if selected { Circle().strokeBorder(.white, lineWidth: 5) } }
        }
        .buttonStyle(.card)
        .focused($focus, equals: .icon(choice))
        .accessibilityLabel(Self.iconName(choice))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("profile-icon-\(choice.rawValue)")
    }

    /// A toggle button: On gives this TV's history to the new profile instead of the main one.
    private var historySwitch: some View {
        VStack(spacing: 14) {
            Button {
                guard !saving else { return }
                takesHistory.toggle()
            } label: {
                HStack(spacing: 18) {
                    Text("Start with this device's watch history")
                    Text(takesHistory ? "On" : "Off").fontWeight(.bold)
                }
            }
            .tvPill()
            .accessibilityValue(takesHistory ? "On" : "Off")
            .accessibilityIdentifier("profile-take-history")
            Text("Continue Watching, watched marks and My List from this Apple TV go to this profile instead of \(mainName).")
                .font(.system(size: 24))
                .foregroundStyle(TVMetrics.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1100)
            if let historyProblem {
                Text(historyProblem).font(.system(size: 24)).foregroundStyle(Theme.poor)
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    private var mainName: String { app.profiles.all.first(where: \.isMain)?.name ?? "the main profile" }

    private var buttons: some View {
        HStack(spacing: 30) {
            Button { Task { await save() } } label: {
                if saving { Label("Saving…", systemImage: "hourglass") } else { Text("Save") }
            }
            .tvPill()
            .disabled(nameProblem != nil)
            .focused($focus, equals: .save)
            .accessibilityIdentifier("profile-save")
            Button("Cancel") { if !saving { dismiss() } }
                .tvPill()
                .accessibilityIdentifier("profile-cancel")
            if let profile, !profile.isMain {
                Button(role: .destructive) { if !saving { confirmDelete = true } } label: {
                    Label("Delete Profile", systemImage: "trash")
                }
                .tvPill()
                .accessibilityIdentifier("profile-delete")
            }
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    /// The picture as it will be (icon, or the photo while it stays), for the large avatar.
    private var preview: Profile {
        var preview = Self.sample(icon)
        // Its own id: the avatar's image cache shares the photo already decoded for the picker.
        preview.id = profile?.id ?? "new"
        preview.picture.photoAt = shownPhoto == nil ? nil : profile?.picture.photoAt
        return preview
    }

    private static func sample(_ icon: ProfileIcon) -> Profile {
        Profile(id: icon.rawValue, name: "", icon: icon, isMain: false, settings: AppSettings.defaults.personal, now: .distantPast)
    }

    static func iconName(_ icon: ProfileIcon) -> String {
        switch icon {
        case .popcorn: "Popcorn"
        case .film: "Film"
        case .clapper: "Clapperboard"
        case .masks: "Theater masks"
        case .tv: "TV"
        case .game: "Game controller"
        case .crown: "Crown"
        case .star: "Star"
        case .flame: "Flame"
        case .moon: "Moon and stars"
        case .paw: "Paw print"
        case .headphones: "Headphones"
        }
    }

    // MARK: Actions

    private func save() async {
        guard nameProblem == nil, !saving else { return }
        let kids = kidsChoice
        // The first Kids profile makes the PIN first (asked twice); Save goes on once it's set.
        if kids != nil, kidsChanged, !app.hasKidsPin {
            askingForPin = true
            return
        }
        saving = true
        defer { saving = false }
        let profiles = app.profiles
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let id: String
        if let profile {
            id = profile.id
            // The latest local copy: the app may have saved this profile's watch state into it since the editor opened.
            guard var updated = profiles.all.first(where: { $0.id == id }) else { return dismiss() }
            if updated.name != trimmed || updated.picture.icon != icon.rawValue || kidsChanged {
                updated.name = trimmed
                updated.picture.icon = icon.rawValue
                // Left as it was (a Kids entry this build can't read included) unless the Kids section was changed.
                if kidsChanged {
                    updated.kids = kids
                    updated.unreadKids = nil
                }
                updated.identityAt = now
                profiles.keep(updated)
                await profiles.save(updated, now: now)
            }
        } else if let addedID {
            id = addedID
        } else {
            var new = Profile(name: trimmed, icon: icon, isMain: false, settings: app.settings.personal, now: now)
            new.kids = kids
            id = new.id
            // Refused at 100 profiles: "100 profiles is the most." shows here (`profiles.problem`).
            await profiles.add(new)
            // Not kept (deleted on another device meanwhile, or full): the problem shows here.
            guard profiles.all.contains(where: { $0.id == id }) else { return }
        }
        if photoRemoved { await profiles.setPhoto(nil, for: id, now: now) }
        let takes = profile == nil && takesHistory
        // Picked only once it really has the history; otherwise the editor stays, and Save tries again.
        if takes, !(await app.claimHistory(for: id)) {
            addedID = id
            historyProblem = "Couldn't move this device's history. Try again."
            return
        }
        dismiss()
        if takes { tookHistory?(id) }
    }

    /// What deleting says, Kids profiles also about the PIN.
    private var deleteMessage: String {
        let gone = "Their watch history and lists will be gone from every device."
        guard let profile, profile.isKids else { return gone }
        return app.deletingNeedsNewKidsPin(profile.id)
            ? gone + " The PIN is reset: set a new one for the other Kids profiles."
            : gone + " The PIN is reset: the next Kids profile asks for a new one."
    }

    /// `resetsKidsPin` false: a new PIN was just set for the Kids profiles left.
    private func delete(resetsKidsPin: Bool = true) async {
        guard let profile, !saving else { return }
        saving = true
        defer { saving = false }
        // The last video's closing save goes into it (about to be gone), not into the main profile.
        if app.profiles.activeID == profile.id { await TVPlaybackCoordinator.endBeforeProfileSwitch() }
        // The profile the app holds gives way to the main one, never left as the app's state: switched to when it
        // was in use; at launch (held from last time) only applied, and Who's watching? goes on asking. False:
        // put.io couldn't be reached (the problem shows here).
        guard await app.deleteProfile(profile.id, resetsKidsPin: resetsKidsPin) else { return }
        dismiss()
    }
}

/// Guest in Manage Profiles on Apple TV: nothing to edit (it can't be renamed, changed or deleted), only what it is.
struct TVGuestProfileView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 44) {
            AvatarView(profile: app.profiles.guest, photo: nil, size: 220)
            Text(Profile.guestName)
                .font(.system(size: 56, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(Profiles.guestNote)
                .font(.system(size: 32))
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1100)
                .accessibilityIdentifier("guest-note")
            Button("Done") { dismiss() }
                .tvPill()
                .accessibilityIdentifier("guest-done")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .onExitCommand { dismiss() }
    }
}
