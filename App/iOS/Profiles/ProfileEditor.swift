import AMDBKit
import ImageIO
import PhotosUI
import SwiftUI

/// Adds a profile (`profile` nil) or edits one: its name, its picture (a photo, or one of the icons) and whether it's a
/// Kids profile (the child's birth month and year). Save writes it to put.io at once; the first Kids profile makes the
/// parent PIN first. A new profile can start with this device's watch history while no profile has it yet.
struct ProfileEditor: View {
    let profile: Profile?
    /// A new profile took this device's history (`AppModel.claimHistory`): whoever added it is the one watching.
    var tookHistory: ((String) -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var icon: ProfileIcon
    /// The photo chosen here (nil: removed), once `photoChanged`; until then the profile's own shows.
    @State private var newPhoto: Data?
    @State private var photoChanged = false
    /// When the photo here was chosen: tells the avatar's image cache one chosen photo from the next.
    @State private var newPhotoAt = Date()
    @State private var item: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var photoProblem: String?
    /// A new profile's empty name isn't called a problem before anything was typed.
    @State private var nameEdited = false
    @State private var saving = false
    @State private var confirmDelete = false
    /// "Start with this device's watch history" (off: it goes into the main profile at the first pick).
    @State private var takesHistory = false
    /// Added, but the history couldn't be moved to it: Save tries that again (the profile isn't added twice).
    @State private var addedID: String?
    @State private var historyProblem: String?
    @FocusState private var nameFocused: Bool
    /// "Kids profile" and the child's birth month and year. One whose Kids entry this build can't read shows as a Kids
    /// profile and is kept as it is unless something here is changed (`kidsChanged`).
    @State private var isKids: Bool
    @State private var birthMonth: Int
    @State private var birthYear: Int
    /// Save waits for the parent PIN to be made (the first Kids profile).
    @State private var askingForPin = false
    @State private var askingNewPinToDelete = false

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

    /// The birth month and year the pickers start on: the profile's, else this month eight years ago (within the years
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

    private var nameProblem: String? { app.profiles.nameProblem(name, excluding: profile?.id ?? addedID) }

    private var shownPhoto: Data? {
        if photoChanged { return newPhoto }
        guard let profile, profile.picture.photoAt != nil else { return nil }
        return app.profiles.photos[profile.id]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 30) {
                    pictureHeader
                    nameField
                    // Only an ordinary profile makes or changes a Kids profile; never the main profile.
                    if profile?.isMain != true, !app.isKidsActive { kidsSection }
                    if profile == nil, app.hasUnclaimedHistory { historySwitch }
                    iconGrid
                    if let profile, !profile.isMain { deleteButton }
                    if let problem = app.profiles.problem {
                        Text(problem).font(.footnote).foregroundStyle(Theme.poor).multilineTextAlignment(.center)
                    }
                }
                .disabled(saving)
                .frame(maxWidth: 520)
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .ambientBackground()
            .navigationTitle(profile == nil ? "Add Profile" : "Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .fontWeight(.semibold)
                            .disabled(nameProblem != nil || loadingPhoto)
                            .accessibilityIdentifier("profile-save")
                    }
                }
            }
            .interactiveDismissDisabled(saving)
            .sheet(isPresented: $askingForPin) { PinSheet(purpose: .create) { Task { await save() } } }
            // Deleting a Kids profile resets the PIN; with other Kids profiles left, a new one is set first.
            .sheet(isPresented: $askingNewPinToDelete) {
                PinSheet(purpose: .create) { Task { await delete(resetsKidsPin: false) } }
            }
            .confirmationDialog("Delete \(profile?.name ?? name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Profile", role: .destructive) {
                    if let profile, app.deletingNeedsNewKidsPin(profile.id) { askingNewPinToDelete = true } else { Task { await delete() } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteMessage)
            }
        }
        .onAppear {
            guard profile == nil else { return }
            // A new profile starts on an icon nobody has yet, ready for its name.
            let taken = Set(app.profiles.all.map(\.picture.icon))
            icon = ProfileIcon.allCases.first { !taken.contains($0.rawValue) } ?? .popcorn
            nameFocused = true
        }
        .onChange(of: item) { _, item in
            guard let item else { return }
            Task { await load(item) }
        }
    }

    // MARK: Parts

    private var pictureHeader: some View {
        VStack(spacing: 16) {
            AvatarView(profile: preview, photo: shownPhoto, size: 120)
                .overlay {
                    if loadingPhoto {
                        ZStack {
                            Circle().fill(.black.opacity(0.5))
                            ProgressView().tint(.white)
                        }
                    }
                }
                .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                .accessibilityElement()
                .accessibilityLabel(shownPhoto == nil ? "Picture: \(Self.iconName(icon))" : "Picture: photo")
            // Side by side when they fit; one under the other with the largest text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { photoButtons }
                VStack(spacing: 10) { photoButtons }
            }
            if let photoProblem {
                Text(photoProblem).font(.footnote).foregroundStyle(Theme.poor).multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder private var photoButtons: some View {
        PhotosPicker(selection: $item, matching: .images) {
            Label("Choose Photo", systemImage: "photo.on.rectangle").lineLimit(1).fixedSize()
        }
        .buttonStyle(.glassPill)
        .disabled(loadingPhoto)
        .accessibilityIdentifier("profile-choose-photo")
        if shownPhoto != nil {
            Button {
                newPhoto = nil
                photoChanged = true
            } label: {
                Label("Remove Photo", systemImage: "trash").lineLimit(1).fixedSize()
            }
            .buttonStyle(.glassPill)
            .disabled(loadingPhoto)
            .accessibilityIdentifier("profile-remove-photo")
        }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name").font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                .accessibilityHidden(true)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($nameFocused)
                .accessibilityIdentifier("profile-name")
            if nameEdited || profile != nil, let nameProblem {
                Text(nameProblem).font(.footnote).foregroundStyle(Theme.poor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: name) { _, _ in nameEdited = true }
    }

    private var kidsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Kids profile", isOn: $isKids)
                .font(.subheadline.weight(.semibold))
                .tint(Theme.good)
                .accessibilityIdentifier("profile-kids")
            if isKids {
                // Outside a List a Picker shows only its value, so each one sits in a labelled row.
                birthRow("Birth month") {
                    Picker("Birth month", selection: $birthMonth) {
                        ForEach(1...12, id: \.self) { Text(Calendar.current.monthSymbols[$0 - 1]).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("profile-birth-month")
                }
                birthRow("Birth year") {
                    Picker("Birth year", selection: $birthYear) {
                        ForEach(KidsInfo.birthYears(now: Date()), id: \.self) { Text(String($0)).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("profile-birth-year")
                }
                Text("Shows only movies and series rated for their age. Everything else is hidden.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .glassRounded(16)
        .animation(.snappy, value: isKids)
        // The keyboard goes, so the birth month and year show.
        .onChange(of: isKids) { _, kids in if kids { nameFocused = false } }
    }

    private func birthRow(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundStyle(.white)
            Spacer(minLength: 12)
            picker()
        }
    }

    private var historySwitch: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Start with this device's watch history", isOn: $takesHistory)
                .font(.subheadline.weight(.semibold))
                .tint(Theme.good)
                .accessibilityIdentifier("profile-take-history")
            Text("Continue Watching, watched marks and My List from this \(Self.deviceName) go to this profile instead of \(mainName).")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            if let historyProblem {
                Text(historyProblem).font(.footnote).foregroundStyle(Theme.poor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .glassRounded(16)
    }

    private var mainName: String { app.profiles.all.first(where: \.isMain)?.name ?? "the main profile" }

    static var deviceName: String {
        #if targetEnvironment(macCatalyst)
        return "Mac"
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac { return "Mac" }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    private var iconGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Or pick an icon").font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 16) {
                ForEach(ProfileIcon.allCases, id: \.self) { choice in iconButton(choice) }
            }
        }
    }

    private func iconButton(_ choice: ProfileIcon) -> some View {
        // A photo is the picture while there is one: no icon is ringed then.
        let selected = choice == icon && shownPhoto == nil
        return Button {
            icon = choice
            // An icon replaces the photo.
            if shownPhoto != nil {
                newPhoto = nil
                photoChanged = true
            }
        } label: {
            AvatarView(profile: Self.sample(choice), photo: nil, size: 64)
                .padding(5)
                .overlay { if selected { Circle().strokeBorder(.white, lineWidth: 3) } }
                .frame(maxWidth: .infinity)
                .contentShape(Circle())
        }
        .buttonStyle(.lift)
        .accessibilityLabel(Self.iconName(choice))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("profile-icon-\(choice.rawValue)")
    }

    private var deleteButton: some View {
        Button(role: .destructive) { confirmDelete = true } label: {
            Text("Delete Profile")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.poor)
                .frame(maxWidth: .infinity, minHeight: 44)
                .glassCapsule()
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(saving)
        .padding(.top, 6)
        .accessibilityIdentifier("profile-delete")
    }

    /// The picture as it will be (name, icon, photo or not), for the large avatar.
    private var preview: Profile {
        var preview = Self.sample(icon)
        // Its own id: the avatar's image cache shares the photo already decoded for the picker.
        preview.id = profile?.id ?? "new"
        preview.picture.photoAt = shownPhoto == nil ? nil : photoChanged ? newPhotoAt : profile?.picture.photoAt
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

    private func load(_ item: PhotosPickerItem) async {
        loadingPhoto = true
        photoProblem = nil
        defer {
            loadingPhoto = false
            // Choosing the same photo again still counts.
            self.item = nil
        }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let jpeg = await Task.detached(priority: .userInitiated, operation: { ProfilePhoto.jpeg(from: data) }).value else {
            photoProblem = "Couldn't open that photo. Try another one."
            return
        }
        newPhoto = jpeg
        newPhotoAt = Date()
        photoChanged = true
    }

    private func save() async {
        guard nameProblem == nil else { return }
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
        if photoChanged, addedID == nil { await profiles.setPhoto(newPhoto, for: id, now: now) }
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
        guard let profile else { return }
        saving = true
        defer { saving = false }
        let wasActive = app.profiles.activeID == profile.id
        // Its video's last save goes into it (about to be gone), not into the profile switched to next.
        if wasActive { await PlayerCoordinator.endBeforeProfileSwitch() }
        // The profile the app holds (in use, or held at launch before the pick) gives way to the main one, never
        // left as the app's state; at launch Who's watching? goes on asking. False: put.io couldn't be reached (the
        // problem shows here).
        guard await app.deleteProfile(profile.id, resetsKidsPin: resetsKidsPin) else { return }
        if wasActive { await EpisodeAlertScheduler.reschedule(app) }
        dismiss()
    }
}

/// A chosen photo as profiles keep it: a 512-pixel square from its middle, as JPEG.
enum ProfilePhoto {
    static let side: CGFloat = 512

    static func jpeg(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        // Read at a reduced size (a 48-megapixel photo would take hundreds of MB), upright, then cropped.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cgImage)
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = side / min(image.size.width, image.size.height)
        let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
    }
}

/// Manage Profiles' Guest: built in, so nothing can be changed (name, picture, PIN, Kids rules, IMDb link, deleting);
/// it only says what Guest is.
struct GuestProfileSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                AvatarView(profile: app.profiles.guest, size: 120)
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                Text(Profile.guestName)
                    .font(.title2.weight(.bold))
                Text(Profiles.guestNote)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("guest-note")
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ambientBackground()
            .navigationTitle(Profile.guestName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("guest-done")
                }
            }
        }
    }
}
