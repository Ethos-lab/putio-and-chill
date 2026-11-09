import AMDBKit
import SwiftUI

/// Adds a profile (`profile` nil) or edits one on Apple TV: its name and one of the icons. A photo chosen on another
/// device shows (there's no photo picking on TV); picking an icon replaces it, as on iPhone. Save writes it to put.io
/// at once. `appAsks`: opened from Who's watching? at launch, before anyone was picked.
struct TVProfileEditor: View {
    let profile: Profile?
    var appAsks = false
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
    @FocusState private var focus: Field?

    private enum Field: Hashable { case name, icon(ProfileIcon), save }

    private static let iconSize: CGFloat = 120

    init(profile: Profile?, appAsks: Bool = false) {
        self.profile = profile
        self.appAsks = appAsks
        _name = State(initialValue: profile?.name ?? "")
        _icon = State(initialValue: profile.map { ProfileIcon.named($0.picture.icon) } ?? .popcorn)
    }

    private var nameProblem: String? { app.profiles.nameProblem(name, excluding: profile?.id) }

    private var shownPhoto: Data? {
        guard !photoRemoved, let profile, profile.picture.photoAt != nil else { return nil }
        return app.profiles.photos[profile.id]
    }

    var body: some View {
        VStack(spacing: 56) {
            Text(profile == nil ? "Add Profile" : "Edit Profile")
                .font(.system(size: 56, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 100) {
                nameColumn
                iconGrid
            }
            buttons
            if let problem = app.profiles.problem {
                Text(problem).font(.system(size: 26)).foregroundStyle(Theme.poor).multilineTextAlignment(.center)
            }
        }
        .disabled(saving)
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
        .confirmationDialog("Delete \(profile?.name ?? name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Their watch history and lists will be gone from every device.")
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
        VStack(spacing: 36) {
            AvatarView(profile: preview, photo: shownPhoto, size: 260)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                .accessibilityElement()
                .accessibilityLabel(shownPhoto == nil ? "Picture: \(Self.iconName(icon))" : "Picture: photo")
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: $name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .name)
                    .accessibilityIdentifier("profile-name")
                // Room kept for the line, so the layout doesn't jump as it comes and goes.
                Text((nameEdited || profile != nil ? nameProblem : nil) ?? " ")
                    .font(.system(size: 24))
                    .foregroundStyle(Theme.poor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 520)
        }
        .onChange(of: name) { _, _ in nameEdited = true }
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

    private var buttons: some View {
        HStack(spacing: 30) {
            Button { Task { await save() } } label: {
                if saving { Label("Saving…", systemImage: "hourglass") } else { Text("Save") }
            }
            .tvPill()
            .disabled(nameProblem != nil)
            .focused($focus, equals: .save)
            .accessibilityIdentifier("profile-save")
            Button("Cancel") { dismiss() }
                .tvPill()
                .accessibilityIdentifier("profile-cancel")
            if let profile, !profile.isMain {
                Button(role: .destructive) { confirmDelete = true } label: {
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
            if updated.name != trimmed || updated.picture.icon != icon.rawValue {
                updated.name = trimmed
                updated.picture.icon = icon.rawValue
                updated.identityAt = now
                profiles.keep(updated)
                await profiles.save(updated, now: now)
            }
        } else {
            let new = Profile(name: trimmed, icon: icon, isMain: false, settings: app.settings.personal, now: now)
            id = new.id
            await profiles.add(new)
            // Refused (six already, added on another device meanwhile): the problem shows here.
            guard profiles.all.contains(where: { $0.id == id }) else { return }
        }
        if photoRemoved { await profiles.setPhoto(nil, for: id, now: now) }
        dismiss()
    }

    private func delete() async {
        guard let profile else { return }
        saving = true
        defer { saving = false }
        // The profile in use, deleted from the picker opened to change it: the app goes on as the main profile rather
        // than as nobody. At launch nobody is in use yet, so Who's watching? just goes on asking.
        let switchesToMain = !appAsks && app.profiles.activeID == profile.id
        // The last video's closing save goes into it (about to be gone), not into the main profile.
        if switchesToMain { await TVPlaybackCoordinator.endBeforeProfileSwitch() }
        await app.profiles.delete(profile.id)
        // Still there: put.io couldn't be reached (the problem shows here).
        guard !app.profiles.all.contains(where: { $0.id == profile.id }) else { return }
        if switchesToMain, let main = app.profiles.all.first(where: \.isMain) { await app.switchProfile(to: main.id) }
        dismiss()
    }
}
