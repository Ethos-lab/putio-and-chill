import AMDBKit
import SwiftUI

/// "Who's watching?": the profiles over the welcome flow's poster wall. Tapping one switches to it; Manage Profiles
/// turns each into an edit button. `finish`: a profile was picked (the switch is done). `close`: left without picking;
/// nil when there's no way out (the app needs a pick first).
struct ProfilePicker: View {
    let finish: () -> Void
    var close: (() -> Void)?
    /// A profile was picked and the switch starts (`finish` follows when it's done).
    var switching: (() -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var managing = false
    @State private var editing: ProfileEditing?
    /// The profile being switched to: its tile shows progress and nothing else takes a tap meanwhile.
    @State private var switchingTo: String?
    /// Opened behind the PIN (`KidsPinGate`), or the PIN was entered here.
    @Environment(\.kidsPinUnlocked) private var pinUnlocked
    @State private var unlockedHere = false
    /// What waits for the PIN (asked here when Who's watching? shows over a Kids profile without the gate: at launch).
    @State private var askingPin: PinAction?
    @State private var afterPin: PinAction?

    private var compact: Bool { sizeClass == .compact }
    private var avatarSize: CGFloat { compact ? 110 : 140 }

    var body: some View {
        ZStack {
            PosterWall()
            GeometryReader { proxy in
                ScrollView {
                    content(width: proxy.size.width).frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let close { closeButton(close) }
        }
        // A new profile that took this device's history is the one watching: picked as it's saved. Guest has nothing
        // to edit: its sheet only says what it is.
        .sheet(item: $editing) { editing in
            if editing.profile?.isGuest == true {
                GuestProfileSheet()
            } else {
                ProfileEditor(profile: editing.profile, tookHistory: { pick($0) })
            }
        }
        .sheet(item: $askingPin, onDismiss: {
            // Once the PIN sheet has gone: what it was asked for may present the editor.
            guard unlockedHere, let action = afterPin else { return }
            afterPin = nil
            perform(action)
        }) { action in
            PinSheet(purpose: .check) {
                unlockedHere = true
                afterPin = action
            }
        }
        .animation(.snappy, value: managing)
        .animation(.snappy, value: app.profiles.listed.map(\.id))
        .task {
            // `-demoScreen profile-add`: Add Profile (with `-demoUnclaimedHistory`, its history switch).
            if DemoMode.screen == "profile-add" { editing = .new }
            // Profiles added, renamed or deleted on other devices since put.io was last read.
            await app.refreshProfiles(force: true)
        }
    }

    private func content(width: CGFloat) -> some View {
        VStack(spacing: compact ? 32 : 44) {
            Text(managing ? "Manage Profiles" : "Who's watching?")
                .font(.system(size: compact ? 34 : 44, weight: .bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)
            // Every profile (up to 100), then Guest, then Add Profile while there's room; the page scrolls. Add and
            // Manage Profiles wait for the profile list (`canManageProfiles`).
            LazyVGrid(columns: columns(width: width), spacing: compact ? 26 : 36) {
                ForEach(app.profiles.listed) { tile($0) }
                if offersAdd { addTile }
            }
            .frame(maxWidth: 760)
            if managing, !app.profiles.canAdd {
                Text(Profiles.fullMessage)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("profiles-full")
            }
            if managing || app.canManageProfiles {
                Button(managing ? "Done" : "Manage Profiles") { guarded(.manage) }
                    .buttonStyle(.glassPill)
                    .disabled(switchingTo != nil)
                    .accessibilityIdentifier("profiles-manage")
            }
        }
        .padding(.horizontal, compact ? 20 : 40)
        .padding(.vertical, 40)
    }

    /// iPhone: two to a row. iPad and Mac: one centred row of up to four (fixed widths, so two don't drift apart), as
    /// many as the window's width holds (iPad mini, Split View, a narrow Mac window).
    private func columns(width: CGFloat) -> [GridItem] {
        if compact { return Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: 2) }
        let tile = avatarSize + 30, spacing: CGFloat = 28
        let fits = Int((min(width, 760 + 80) - 80 + spacing) / (tile + spacing))
        let count = app.profiles.listed.count + (offersAdd ? 1 : 0)
        return Array(repeating: GridItem(.fixed(tile), spacing: spacing, alignment: .top), count: max(1, min(count, 4, max(2, fits))))
    }

    private func tile(_ profile: Profile) -> some View {
        // The one in use, when the picker was opened to change it (not when the app asks who's watching).
        let current = profile.id == app.profiles.activeID && !app.needsPicker
        return Button { tap(profile) } label: {
            VStack(spacing: 12) {
                AvatarView(profile: profile, photo: app.profiles.photos[profile.id], size: avatarSize)
                    .overlay {
                        if managing {
                            Circle().fill(.black.opacity(0.35)).transition(.opacity)
                        } else if switchingTo == profile.id {
                            ZStack {
                                Circle().fill(.black.opacity(0.5))
                                ProgressView().controlSize(.large).tint(.white)
                            }
                            .transition(.opacity)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if managing { editBadge(profile) }
                    }
                    .padding(5)
                    .overlay { if current, !managing { Circle().strokeBorder(.white, lineWidth: 3) } }
                    .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
                Text(profile.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.lift)
        .disabled(switchingTo != nil)
        .opacity(switchingTo != nil && switchingTo != profile.id ? 0.45 : 1)
        .accessibilityLabel(managing ? (profile.isGuest ? "About Guest" : "Edit \(profile.name)") : profile.name)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("profile-\(profile.name)")
    }

    /// Manage Profiles: a pencil on each avatar; Guest, which can't be changed, an "i" (its page says what it is).
    private func editBadge(_ profile: Profile) -> some View {
        Image(systemName: profile.isGuest ? "info" : "pencil")
            .font(.system(size: avatarSize * 0.15, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: avatarSize * 0.3, height: avatarSize * 0.3)
            .background(.white, in: Circle())
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
            .transition(.scale.combined(with: .opacity))
    }

    /// Add Profile: while there's room, once the profile list is here.
    private var offersAdd: Bool { app.profiles.canAdd && app.canManageProfiles }

    private var addTile: some View {
        Button { guarded(.add) } label: {
            VStack(spacing: 12) {
                Circle()
                    .fill(.white.opacity(0.06))
                    .overlay(Circle().strokeBorder(.white.opacity(0.55), style: StrokeStyle(lineWidth: 2.5, dash: [8, 7])))
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: avatarSize * 0.3, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(width: avatarSize, height: avatarSize)
                    .padding(5)
                Text("Add Profile")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.lift)
        .disabled(switchingTo != nil)
        .accessibilityLabel("Add Profile")
        .accessibilityIdentifier("profile-add")
    }

    private func closeButton(_ close: @escaping () -> Void) -> some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .glassCapsule()
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(switchingTo != nil)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("profiles-close")
        .padding(.trailing, compact ? 16 : 28)
        .padding(.top, 8)
    }

    private func tap(_ profile: Profile) {
        guard switchingTo == nil else { return }
        if managing {
            editing = .edit(profile)
            return
        }
        // Staying in the Kids profile in use needs no PIN; anything else does.
        if profile.id == app.activeKids?.id { pick(profile.id) } else { guarded(.pick(profile.id)) }
    }

    /// Inside a Kids profile (and not opened behind the PIN): leaving it, Manage Profiles and Add Profile ask for the
    /// PIN first.
    private var needsPin: Bool { app.isKidsActive && !pinUnlocked && !unlockedHere }

    private func guarded(_ action: PinAction) {
        guard switchingTo == nil else { return }
        if needsPin { askingPin = action } else { perform(action) }
    }

    private func perform(_ action: PinAction) {
        switch action {
        case let .pick(id): pick(id)
        case .manage: managing.toggle()
        case .add: editing = .new
        }
    }

    private func pick(_ id: String) {
        guard switchingTo == nil else { return }
        switchingTo = id
        Task {
            // Already the one in use (and picked): nothing to switch.
            let switches = id != app.profiles.activeID || app.needsPicker
            if switches {
                switching?()
                // A video still in Picture in Picture would save its position into the next profile.
                await PlayerCoordinator.endBeforeProfileSwitch()
                // put.io slow at launch: goes ahead from this device's copies after a moment.
                await app.pickProfile(id)
            }
            switchingTo = nil
            finish()
            // Each profile follows its own shows: their alerts replace the last profile's.
            if switches { await EpisodeAlertScheduler.reschedule(app) }
        }
    }
}

/// Who's watching?'s actions that wait for the PIN inside a Kids profile.
private enum PinAction: Identifiable {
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

private enum ProfileEditing: Identifiable {
    case new
    case edit(Profile)

    var id: String {
        if case let .edit(profile) = self { profile.id } else { "new" }
    }

    var profile: Profile? {
        if case let .edit(profile) = self { profile } else { nil }
    }
}

/// The active profile's avatar at the top (iPhone: beside Settings; iPad and Mac: in the tab bar), opening
/// Who's watching?.
struct ProfileButton: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    /// The profile the button shows (it shows only with one): the active one, while profiles are on.
    static func profile(in app: AppModel) -> Profile? {
        app.profiles.isEnabled ? app.profiles.active : nil
    }

    var body: some View {
        if let profile = Self.profile(in: app) {
            Button { router.showProfiles = true } label: {
                AvatarView(profile: profile, photo: app.profiles.photos[profile.id], size: 36)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch profile")
            .accessibilityValue(profile.name)
            .accessibilityIdentifier("profile-switch")
        }
    }
}
