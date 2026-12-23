import AMDBKit
import SwiftUI

/// A video playing on this TV, as paired phones see it.
@MainActor
protocol TVLinkPlayer: AnyObject {
    var linkState: TVNowPlaying { get }
    var linkFinder: SubtitleFinder { get }
    func obey(_ message: PhoneMessage)
}

/// Tells paired phones what plays here and passes their commands to the player. Nothing listens on the network until a
/// phone is paired (or the Connect a Phone page is open).
@MainActor
final class TVLinkHost {
    static let shared = TVLinkHost()

    let server: TVLinkServer = {
        let tokens = KeychainTokenStore()
        if DemoMode.linkPort != nil { tokens.write(DemoMode.linkTVID, account: "tvlink.id") }
        return TVLinkServer(tokens: tokens, name: UIDevice.current.name)
    }()
    private weak var player: (any TVLinkPlayer)?
    private var ticker: Task<Void, Never>?
    private var sent: (state: TVNowPlaying?, at: Date)?
    private var sentScript: (playID: String, choice: SubtitleChoice?)?
    private var findingScript: Task<Void, Never>?
    private var isActive = false

    private init() {
        server.onCommand = { [weak self] in self?.received($0) }
        // Everything again for a phone that just connected.
        server.onConnected = { [weak self] in
            self?.sent = nil
            self?.sentScript = nil
            self?.tick()
        }
    }

    /// The app is on screen or not, or a phone was added or removed.
    func update(active: Bool? = nil) {
        if let active { isActive = active }
        if isActive, server.isPairing || !server.phones.isEmpty {
            server.start(advertise: DemoMode.linkPort == nil, port: DemoMode.linkPort)
            if ticker == nil {
                ticker = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.tick()
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
            }
        } else {
            ticker?.cancel()
            ticker = nil
            server.stop()
        }
    }

    func playing(_ player: any TVLinkPlayer) {
        self.player = player
        findingScript?.cancel()
        sentScript = nil
        tick()
    }

    func stopped(_ player: any TVLinkPlayer) {
        guard self.player === player else { return }
        self.player = nil
        findingScript?.cancel()
        tick()
    }

    /// What changed, and every 5 s in any case (the phone takes silence for a TV that's gone).
    private func tick() {
        guard !server.connected.isEmpty else { return }
        let state = player?.linkState
        let elapsed = sent.map { Date().timeIntervalSince($0.at) } ?? .infinity
        let changed = switch (state, sent?.state) {
        case let (new?, old?): new.changed(from: old, after: elapsed)
        case (nil, nil): false
        default: true
        }
        if changed || elapsed >= 5 {
            server.send(.state(state))
            sent = (state, Date())
        }
        // The subtitle showing, and again when another is picked or its timing moves.
        if let state, let finder = player?.linkFinder, let track = finder.track,
           sentScript?.playID != state.playID || sentScript?.choice != finder.choice {
            sentScript = (state.playID, finder.choice)
            server.send(.script(TVScript(playID: state.playID, track: track, offset: finder.choice?.offset ?? 0)))
        }
    }

    private func received(_ message: PhoneMessage) {
        guard let player else { return }
        guard message == .wantScript else {
            player.obey(message)
            tick()
            return
        }
        // No subtitle on: one is found for the phone, without turning it on here.
        guard player.linkFinder.track == nil else { return }
        let playID = player.linkState.playID, finder = player.linkFinder
        findingScript?.cancel()
        findingScript = Task { [weak self] in
            let track = await finder.scriptTrack()
            guard !Task.isCancelled, let self, self.player === player, finder.track == nil else { return }
            self.server.send(.script(TVScript(playID: playID, track: track, offset: 0)))
        }
    }
}

extension View {
    /// Paired phones find this TV while the app is on screen.
    func followsPhones() -> some View { modifier(FollowsPhones()) }
}

private struct FollowsPhones: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.onChange(of: scenePhase, initial: true) { _, phase in
            if phase != .inactive { TVLinkHost.shared.update(active: phase == .active) }
        }
    }
}

/// Settings → Phones.
struct TVPhonesPage: View {
    private let host = TVLinkHost.shared
    @State private var connecting = false

    var body: some View {
        Form {
            Section {
                Button("Connect a Phone") { connecting = true }
                    .accessibilityIdentifier("connect-phone")
            } footer: {
                Text("A connected iPhone, iPad or Mac shows what's playing here: the script as it's spoken, the cast, and the controls. "
                     + "It works on your own Wi-Fi only.")
            }
            if !host.server.phones.isEmpty {
                Section("Select one to remove it") {
                    ForEach(host.server.phones) { phone in
                        Button {
                            host.server.remove(phone)
                            host.update()
                        } label: {
                            LabeledContent(phone.name, value: host.server.connected.contains(phone.id) ? "Here now" : "")
                        }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $connecting) { TVConnectPhone() }
    }
}

/// Connect a Phone: how, then the code both screens show, and Allow.
private struct TVConnectPhone: View {
    @Environment(\.dismiss) private var dismiss
    private let host = TVLinkHost.shared
    @State private var had: Set<String> = []

    var body: some View {
        VStack(spacing: 44) {
            Image(systemName: "iphone.radiowaves.left.and.right").font(.system(size: 90, weight: .medium))
            if let request = host.server.request {
                Text("Connect “\(request.name)”?").font(.system(size: 52, weight: .bold))
                Text(request.code.map(String.init).joined(separator: " "))
                    .font(.system(size: 120, weight: .bold, design: .rounded)).monospacedDigit()
                    .accessibilityLabel(request.code)
                    .accessibilityIdentifier("pair-code")
                Text("Allow it only if your phone shows the same number.")
                    .font(.system(size: 30)).foregroundStyle(TVMetrics.secondaryText)
                HStack(spacing: 40) {
                    Button("Allow") { host.server.allow() }.tvPill()
                    Button("Don't Allow") { host.server.deny() }.tvPill()
                }
            } else if let new = host.server.phones.first(where: { !had.contains($0.id) }) {
                Text("\(new.name) is connected").font(.system(size: 52, weight: .bold))
                Text("Play something, and it shows up on your phone.")
                    .font(.system(size: 30)).foregroundStyle(TVMetrics.secondaryText)
                Button("Done") { dismiss() }.tvPill()
            } else {
                Text("Connect a Phone").font(.system(size: 52, weight: .bold))
                Text("In Putio & Chill on your phone, open Settings, then Apple TV, and choose “\(UIDevice.current.name)”.\nBoth need to be on the same Wi-Fi.")
                    .font(.system(size: 32)).foregroundStyle(TVMetrics.secondaryText).multilineTextAlignment(.center)
                Button("Cancel") { dismiss() }.tvPill()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvPageBackground()
        .onExitCommand { dismiss() }
        .onAppear {
            had = Set(host.server.phones.map(\.id))
            host.server.isPairing = true
            host.update()
        }
        .onDisappear {
            host.server.isPairing = false
            host.update()
        }
    }
}
