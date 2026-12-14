import AMDBKit
import SwiftUI

/// "Who's watching?" on Apple TV: large avatars over the welcome flow's poster wall, six to a row, the rows scrolling
/// down when there are more than fit (up to 100 profiles, then Guest, then Add Profile); the last-used profile focused.
/// Manage Profiles turns each into an edit button. `finish`: a profile was picked (the switch is done). `asks`: at
/// launch, over the app, which needs a pick first; otherwise it's the sidebar's Switch Profile page (behind the parent
/// PIN in a Kids profile: `TVKidsPinGate`).
struct TVProfilePicker: View {
    var asks = false
    let finish: () -> Void
    /// A profile was picked and the switch starts (`finish` follows when it's done).
    var switching: (() -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var scope
    @State private var managing = false
    @State private var editing: TVProfileEditing?
    @FocusState private var focused: String?
    /// The launch picker over a Kids profile (the one in use went away): what waits for the parent PIN, and what it was
    /// entered for. Entered once, the rest of this picker doesn't ask again.
    @State private var askingPin: TVPinAction?
    @State private var afterPin: TVPinAction?
    @State private var unlockedHere = false
    /// The avatar (or Add Profile) focused last: its row stays in view while Manage Profiles builds the grid afresh.
    @State private var lastTile: String?
    /// tvOS workaround, with the first-focus redirect in `onChange(of: focused)`: at launch, after "Getting your
    /// profiles…", the focus engine picks a first item before the scroll view's avatars are focusable, so
    /// `defaultFocus`/`prefersDefaultFocus`/`resetFocus` alone left focus on Manage Profiles (2 of 2 runs). So
    /// Manage Profiles stays disabled at launch until an avatar has had focus (the engine then has to land in the
    /// grid), and that first focus is moved to the last-used profile. Remove both if a later tvOS honours the
    /// preferred focus as the grid appears.
    @State private var gridTookFocus = false

    static let avatarSize: CGFloat = 220
    /// Avatars to a row: six fit the screen's width with room to lift.
    static let perRow = 6
    /// The grid's fading top and bottom edges (and its padding inside them).
    static let edgeFade: CGFloat = 40
    private static let addID = "profile-add"
    private static let manageID = "profiles-manage"

    /// The profile being switched to: its avatar shows progress and nothing else takes a press meanwhile (also in a
    /// picker built again during the switch: the router keeps it).
    private var switchingTo: String? { router.switchingProfileTo }

    /// The profile last used on this TV (else the main one): focus starts there.
    private var initialFocus: String? {
        let profiles = app.profiles
        return profiles.activeID ?? profiles.rememberedID ?? profiles.all.first(where: \.isMain)?.id ?? profiles.listed.first?.id
    }

    /// Every profile, then Guest, then Add Profile while there's room (once the profile list is here,
    /// `canManageProfiles`).
    private var tiles: [TVPickerTile] {
        app.profiles.listed.map(TVPickerTile.profile) + (app.profiles.canAdd && app.canManageProfiles ? [.add] : [])
    }

    private var rows: [TVPickerRow] {
        let tiles = tiles
        return stride(from: 0, to: tiles.count, by: Self.perRow).map { TVPickerRow(tiles: Array(tiles[$0..<min($0 + Self.perRow, tiles.count)])) }
    }

    var body: some View {
        ZStack {
            // A little darker than the welcome's: the avatars sit in the middle, over the brightest posters.
            PosterWall().overlay(Color.black.opacity(0.2).ignoresSafeArea())
            VStack(spacing: 24) {
                Text(managing ? "Manage Profiles" : "Who's watching?")
                    .font(.system(size: 76, weight: .bold))
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
                if managing, !app.profiles.canAdd {
                    Text(Profiles.fullMessage)
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .accessibilityIdentifier("profiles-full")
                }
                // Centred while it fits; more rows than that scroll down (the focus engine scrolls them).
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        grid
                            .padding(.horizontal, TVMetrics.edge)
                            // Room for a focused avatar's lift and glow at either end.
                            .padding(.vertical, Self.edgeFade)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                    // Not cut hard where it scrolls: rows fade out at the top and bottom edges, so a row half
                    // scrolled past reads as more to come.
                    .scrollClipDisabled()
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.edgeFade)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.edgeFade)
                        }
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                    // Built afresh in and out of Manage Profiles: the rows of the avatar last focused stay in view.
                    .onAppear {
                        if let row = row(of: lastTile) { proxy.scrollTo(row, anchor: .center) }
                    }
                }
                // Built afresh in and out of Manage Profiles: changed in place, a focused avatar stopped taking presses.
                .id(managing)
                .focusSection()
                // As wide as the screen, so Down from any avatar (the outermost too) lands on it.
                HStack {
                    // Once the profile list is here (`canManageProfiles`).
                    if managing || app.canManageProfiles {
                        Button(managing ? "Done" : "Manage Profiles") {
                            if managing { setManaging(false) } else { guarded(.manage) }
                        }
                        .tvPill()
                        // Not while a pick is under way (focus is on the avatar picked, so nothing drops it), nor at
                        // launch before the avatars have had focus (see `gridTookFocus`).
                        .disabled(switchingTo != nil || (asks && !gridTookFocus))
                        .focused($focused, equals: Self.manageID)
                        .accessibilityIdentifier(Self.manageID)
                    }
                }
                .frame(maxWidth: .infinity)
                .focusSection()
            }
            .padding(.top, 30)
            .padding(.bottom, 30)
            // Focus starts on the last-used profile, also when the picker shows after "Getting your profiles…" (nothing
            // focusable behind it): the scope's preferred avatar, asked for again once the grid has its size.
            .defaultFocus($focused, initialFocus)
            .focusScope(scope)
        }
        .onChange(of: focused) { _, now in
            guard let now, now != Self.manageID else { return }
            lastTile = now
            guard !gridTookFocus else { return }
            gridTookFocus = true
            // The grid's first focus at launch goes to the last-used profile, wherever the engine put it.
            if asks, let initialFocus, now != initialFocus { focused = initialFocus }
        }
        .onAppear {
            // The page takes focus only when it's entered from the sidebar, not just by appearing.
            guard asks else { return }
            placeFocus()
        }
        // At launch Menu leaves Manage Profiles, and otherwise does nothing: there's nothing behind it yet. The page
        // leaves Menu to the system (the sidebar), as every page does; Done leaves Manage Profiles there.
        .onExitCommand(perform: asks ? { setManaging(false) } : nil)
        // Back on the page later: Who's watching?, not still managing.
        .onDisappear { if !asks { managing = false } }
        // A new profile that took this TV's history is the one watching: picked as it's saved. Guest has nothing to
        // edit: its page only says what it is.
        .fullScreenCover(item: $editing) { editing in
            if editing.profile?.isGuest == true {
                TVGuestProfileView()
            } else {
                TVProfileEditor(profile: editing.profile, tookHistory: { pick($0) })
            }
        }
        .fullScreenCover(item: $askingPin, onDismiss: {
            // Once the PIN's cover has gone: what it was asked for may present the editor.
            guard unlockedHere, let action = afterPin else { return }
            afterPin = nil
            perform(action)
        }) { action in
            TVPinSheet(purpose: .check) {
                unlockedHere = true
                afterPin = action
            }
        }
        .animation(.snappy, value: managing)
        .animation(.snappy, value: app.profiles.listed.map(\.id))
        .task {
            // `-demoScreen profile-edit`: the editor of the first profile other than main.
            if DemoMode.screen == "profile-edit", let profile = app.profiles.all.first(where: { !$0.isMain }) { editing = .edit(profile) }
            // `-demoScreen profile-add`: Add Profile (with `-demoUnclaimedHistory`, its history switch).
            if DemoMode.screen == "profile-add", asks { editing = .new }
            // Profiles added, renamed or deleted on other devices since put.io was last read.
            await app.refreshProfiles(force: true)
        }
    }

    /// Rows of six, left-aligned under each other (a single row centred).
    private var grid: some View {
        VStack(alignment: .leading, spacing: 40) {
            // Rows keyed by their first tile (not their place), so tiles that stay put aren't rebuilt when profiles
            // come and go (a rebuilt focused tile can drop focus).
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 56) {
                    ForEach(row.tiles) { tile in
                        switch tile {
                        case let .profile(profile): self.tile(profile)
                        case .add: addTile
                        }
                    }
                }
                .id(row.id)
            }
        }
    }

    /// The grid row holding a tile (by its focus id).
    private func row(of tileID: String?) -> String? {
        guard let tileID else { return nil }
        let id = tileID == Self.addID ? "add" : tileID
        return rows.first { $0.tiles.contains { $0.id == id } }?.id
    }

    /// Focus on the last-used profile (else main), as the launch picker shows.
    private func placeFocus() {
        focused = initialFocus
        resetFocus(in: scope)
    }

    /// In or out of Manage Profiles, focus staying where it was (the avatars are built afresh).
    private func setManaging(_ on: Bool) {
        guard on != managing else { return }
        let was = focused
        managing = on
        Task { focused = was }
    }

    private func tile(_ profile: Profile) -> some View {
        // The one in use, on the Switch Profile page (not when the app asks who's watching).
        let current = !asks && !app.needsPicker && profile.id == app.profiles.activeID
        let size = Self.avatarSize
        return Button { tap(profile) } label: {
            TVProfileTile(name: profile.name) {
                AvatarView(profile: profile, photo: app.profiles.photos[profile.id], size: size)
                    .overlay {
                        if managing {
                            Circle().fill(.black.opacity(0.35)).transition(.opacity)
                        } else if switchingTo == profile.id {
                            ZStack {
                                Circle().fill(.black.opacity(0.5))
                                ProgressView().tint(.white)
                            }
                            .transition(.opacity)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if managing { editBadge(profile) } else if current { inUseBadge }
                    }
            }
        }
        .buttonStyle(TVProfileTileStyle())
        .focused($focused, equals: profile.id)
        .prefersDefaultFocus(profile.id == initialFocus, in: scope)
        // Not disabled while switching: focus stays put (a disabled button would drop it); presses are ignored.
        .opacity(switchingTo != nil && switchingTo != profile.id ? 0.45 : 1)
        .accessibilityLabel(managing ? (profile.isGuest ? "About Guest" : "Edit \(profile.name)") : profile.name)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("profile-\(profile.name)")
    }

    /// Manage Profiles: a pencil on each avatar; Guest, which can't be changed, an "i" (its page says what it is).
    private func editBadge(_ profile: Profile) -> some View {
        Image(systemName: profile.isGuest ? "info" : "pencil")
            .font(.system(size: 30, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 66, height: 66)
            .background(.white, in: Circle())
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .transition(.scale.combined(with: .opacity))
    }

    /// The profile in use (Switch Profile page): a check, unlike focus's ring, so the two never look alike.
    private var inUseBadge: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 28, weight: .heavy))
            .foregroundStyle(.black)
            .frame(width: 60, height: 60)
            .background(.white, in: Circle())
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .accessibilityHidden(true)
    }

    private var addTile: some View {
        Button { guarded(.add) } label: {
            TVProfileTile(name: "Add Profile") {
                Circle()
                    .fill(.white.opacity(0.06))
                    .overlay(Circle().strokeBorder(.white.opacity(0.55), style: StrokeStyle(lineWidth: 4, dash: [14, 12])))
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 72, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(width: Self.avatarSize, height: Self.avatarSize)
            }
        }
        .buttonStyle(TVProfileTileStyle())
        .focused($focused, equals: Self.addID)
        .opacity(switchingTo != nil ? 0.45 : 1)
        .accessibilityLabel("Add Profile")
        .accessibilityIdentifier(Self.addID)
    }

    private func tap(_ profile: Profile) {
        // A pick under way: nothing else takes a press, Manage Profiles' edit buttons neither.
        guard switchingTo == nil else { return }
        if managing {
            editing = .edit(profile)
            return
        }
        // Staying in the Kids profile in use needs no PIN; anything else does.
        if profile.id == app.activeKids?.id { pick(profile.id) } else { guarded(.pick(profile.id)) }
    }

    /// The launch picker over a Kids profile (the Switch Profile page is behind `TVKidsPinGate`): leaving it, Manage
    /// Profiles and Add Profile ask for the parent PIN first.
    private var needsPin: Bool { asks && app.isKidsActive && !unlockedHere }

    private func guarded(_ action: TVPinAction) {
        guard switchingTo == nil else { return }
        if needsPin { askingPin = action } else { perform(action) }
    }

    private func perform(_ action: TVPinAction) {
        switch action {
        case let .pick(id): pick(id)
        case .manage: setManaging(true)
        case .add: editing = .new
        }
    }

    private func pick(_ id: String) {
        guard switchingTo == nil else { return }
        router.switchingProfileTo = id
        Task {
            // At launch it's always a pick (even of the profile the app still holds); later, only another profile.
            let switches = asks || app.needsPicker || id != app.profiles.activeID
            if switches {
                switching?()
                // The last video's closing save goes into its own profile, not the next one.
                await TVPlaybackCoordinator.endBeforeProfileSwitch()
                // At launch the picker shows this TV's copies before put.io's are read: the pick waits for them a
                // moment, then goes ahead from the copies (put.io slow or down), and the start keeps it.
                await app.pickProfile(id)
            }
            router.switchingProfileTo = nil
            finish()
        }
    }
}

/// An avatar with its name, lifting, ringed and glowing while focused: it stands out over the bright poster wall.
private struct TVProfileTile<Avatar: View>: View {
    let name: String
    @ViewBuilder let avatar: Avatar
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(spacing: 22) {
            avatar
                .overlay { if focused { Circle().strokeBorder(.white, lineWidth: 4) } }
                .shadow(color: focused ? .white.opacity(0.9) : .black.opacity(0.5), radius: focused ? 40 : 30, y: focused ? 0 : 12)
                .shadow(color: focused ? .white.opacity(0.5) : .clear, radius: 12)
            Text(name)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(focused ? .white : .white.opacity(0.7))
                .shadow(color: .black.opacity(0.6), radius: 6)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: TVProfilePicker.avatarSize + 20)
        }
        .scaleEffect(focused ? 1.12 : 1)
        .animation(.easeOut(duration: 0.18), value: focused)
    }
}

/// No platter or system highlight: the tile draws its own focus (lift and glow).
private struct TVProfileTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// One place in Who's watching?'s grid.
private enum TVPickerTile: Identifiable {
    case profile(Profile)
    case add

    var id: String {
        if case let .profile(profile) = self { profile.id } else { "add" }
    }
}

/// One row of Who's watching?'s grid, known by its first tile.
private struct TVPickerRow: Identifiable {
    let tiles: [TVPickerTile]
    var id: String { tiles.first?.id ?? "" }
}

/// Who's watching?'s actions that wait for the parent PIN over a Kids profile.
private enum TVPinAction: Identifiable {
    case pick(String)
    case manage
    case add

    var id: String {
        switch self {
        case let .pick(id): "pick-\(id)"
        case .manage: "manage"
        case .add: "add"
        }
    }
}

private enum TVProfileEditing: Identifiable {
    case new
    case edit(Profile)

    var id: String {
        if case let .edit(profile) = self { profile.id } else { "new" }
    }

    var profile: Profile? {
        if case let .edit(profile) = self { profile } else { nil }
    }
}
