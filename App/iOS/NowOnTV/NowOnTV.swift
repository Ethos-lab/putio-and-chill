import AMDBCore
import AMDBKit
import SwiftUI

/// The paired Apple TV, in the app: looked for while the app is on screen.
@MainActor
final class NowOnTV {
    static let shared = NowOnTV()
    let client = TVLinkClient(tokens: KeychainTokenStore(), name: UIDevice.current.name)

    func look() {
        #if DEBUG
        if let port = DemoMode.linkPort { return client.see([.simulator(id: DemoMode.linkTVID, port: port)]) }
        #endif
        client.look()
    }

    func update(active: Bool) {
        // Never looked for before a TV is paired: that's when iOS asks for Local Network access.
        if active, !client.tvs.isEmpty { look() } else if !active { client.stop() }
    }
}

extension View {
    /// The "Now on TV" bar over the app while a paired Apple TV plays something, and its page.
    func nowOnTV(clearsTabBar: Bool) -> some View { modifier(NowOnTVLayer(clearsTabBar: clearsTabBar)) }
}

private struct NowOnTVLayer: ViewModifier {
    let clearsTabBar: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var open = false
    private let client = NowOnTV.shared.client

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let now = client.nowPlaying {
                    Button { open = true } label: { NowOnTVBar(now: now, tv: client.connectedTV?.name ?? "Apple TV") }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("now-on-tv")
                        .frame(maxWidth: 460)
                        .padding(.horizontal, 16)
                        .padding(.bottom, clearsTabBar ? 80 : 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: client.nowPlaying?.playID)
            .sheet(isPresented: $open) { NowOnTVPage() }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase != .inactive { NowOnTV.shared.update(active: phase == .active) }
            }
            .onChange(of: client.nowPlaying == nil) { _, gone in if gone { open = false } }
    }
}

private struct NowOnTVBar: View {
    let now: TVNowPlaying
    let tv: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "appletv.fill").font(.body.weight(.semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(now.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(now.isPlaying ? "Now on \(tv)" : "Paused on \(tv)").font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { NowOnTV.shared.client.send(.playPause) } label: {
                Image(systemName: now.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(now.isPlaying ? "Pause the TV" : "Play the TV")
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 5)
        .glassRounded(20)
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }
}

/// What the TV plays: its script, scrolling as it's spoken (tap a line to go there), the cast, and the controls.
struct NowOnTVPage: View {
    private enum Part: String, CaseIterable { case script = "Script", cast = "Cast" }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    private let client = NowOnTV.shared.client
    @State private var part = Part.script
    @State private var cast: [CastMember]?
    @State private var castFailed = false
    @State private var scrubbing: Double?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Show", selection: $part) {
                    ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20).padding(.vertical, 10)
                switch part {
                case .script: TVScriptView()
                case .cast: castList
                }
                controls
            }
            .background(Theme.sheet)
            .navigationTitle(client.nowPlaying?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task(id: client.nowPlaying?.playID) {
            cast = nil
            castFailed = false
            guard let now = client.nowPlaying, let kind = now.kind, let id = now.tmdbID else { cast = []; return }
            let detail = try? await app.catalog?.detail(kind, id: id)
            guard !Task.isCancelled else { return }
            castFailed = detail == nil
            cast = detail?.cast ?? []
        }
    }

    @ViewBuilder private var castList: some View {
        if let cast, cast.isEmpty {
            ContentUnavailableView(castFailed ? "Couldn't load the cast" : "No cast for this one", systemImage: "person.2")
        } else {
            List(Array((cast ?? []).enumerated()), id: \.offset) { _, person in
                HStack(spacing: 14) {
                    RemoteImage(path: person.profilePath, size: "w185", seed: person.name, alignment: .top, neutral: true)
                        .frame(width: 52, height: 52).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(person.name).font(.body.weight(.medium))
                        if let role = person.character, !role.isEmpty { Text(role).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay { if cast == nil { ProgressView() } }
        }
    }

    private var controls: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let now = client.nowPlaying
            let position = scrubbing ?? client.position()
            VStack(spacing: 10) {
                if let label = now?.episodeLabel { Text(label).font(.footnote).foregroundStyle(.secondary) }
                Slider(value: Binding { position } set: { scrubbing = $0 }, in: 0...max(now?.duration ?? 1, 1)) { editing in
                    if editing { scrubbing = client.position() } else if let target = scrubbing {
                        client.send(.seek(seconds: target))
                        scrubbing = nil
                    }
                }
                .tint(.white)
                .accessibilityLabel("Position")
                HStack {
                    Text(Format.clock(Int(position)))
                    Spacer()
                    Text("-" + Format.clock(max(0, Int((now?.duration ?? 0) - position))))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                HStack(spacing: 44) {
                    control("gobackward.10", "Back 10 seconds") { client.send(.skip(seconds: -10)) }
                    control(now?.isPlaying == true ? "pause.fill" : "play.fill", now?.isPlaying == true ? "Pause" : "Play", size: 34) {
                        client.send(.playPause)
                    }
                    control("goforward.10", "Forward 10 seconds") { client.send(.skip(seconds: 10)) }
                }
            }
            .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 16)
        }
        .background(.white.opacity(0.05))
    }

    private func control(_ symbol: String, _ label: String, size: CGFloat = 24, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 60, height: 54).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The script: follows the TV until it's scrolled by hand, then "Back to now".
private struct TVScriptView: View {
    private let client = NowOnTV.shared.client
    @State private var following = true
    @State private var current: Int?
    @State private var tookLong = false

    var body: some View {
        Group {
            if let script = client.script, !script.lines.isEmpty {
                lines(script)
            } else if client.script != nil || tookLong {
                ContentUnavailableView("No script for this one", systemImage: "text.quote",
                                       description: Text("There are no text subtitles for it."))
            } else {
                ProgressView("Looking for the script…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: client.nowPlaying?.playID) {
            tookLong = false
            following = true
            guard client.script == nil else { return }
            client.send(.wantScript)
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { tookLong = true }
        }
    }

    private func lines(_ script: TVScript) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(script.lines) { line in
                        Button {
                            client.send(.seek(seconds: line.start))
                            current = line.id
                            following = true
                        } label: {
                            Text(line.text)
                                .font(.title3.weight(line.id == current ? .bold : .medium))
                                .foregroundStyle(.white.opacity(line.id == current ? 1 : 0.42))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 24).padding(.vertical, 9)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                        .accessibilityHint("Goes there on the TV")
                    }
                }
                .padding(.vertical, 40)
            }
            .onScrolledByHand { following = false }
            .overlay(alignment: .bottom) {
                if !following {
                    Button {
                        following = true
                        if let current { withAnimation { proxy.scrollTo(current, anchor: .center) } }
                    } label: { Label("Back to now", systemImage: "arrow.down.to.line") }
                        .buttonStyle(.glassPill)
                        .padding(.bottom, 12)
                }
            }
            .task(id: script) {
                // Straight to where the TV is, then along with it.
                current = script.line(at: client.position())?.id
                if let current { proxy.scrollTo(current, anchor: .center) }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    let line = script.line(at: client.position())?.id
                    guard line != current else { continue }
                    current = line
                    if following, let line { withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(line, anchor: .center) } }
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder func onScrolledByHand(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            onScrollPhaseChange { _, phase in if phase == .interacting { action() } }
        } else {
            simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in action() })
        }
    }
}

/// Settings → Apple TV: the ones connected, and connecting another.
struct AppleTVPage: View {
    private let client = NowOnTV.shared.client

    var body: some View {
        Form {
            if !client.tvs.isEmpty {
                Section("Connected") {
                    ForEach(client.tvs) { tv in
                        HStack {
                            Label(tv.name, systemImage: "appletv.fill")
                            Spacer()
                            if client.connectedTV?.id == tv.id { Text("Here now").foregroundStyle(.secondary) }
                            Button("Remove", role: .destructive) { client.remove(tv) }.buttonStyle(.borderless).foregroundStyle(Theme.poor)
                        }
                    }
                }
            }
            Section {
                pairing
                let others = client.found.filter { found in !client.tvs.contains { $0.id == found.id } }
                ForEach(others) { tv in
                    Button { client.pair(with: tv) } label: { Label(tv.name, systemImage: "appletv").foregroundStyle(.white) }
                }
                if others.isEmpty, client.pairing == .none {
                    if client.isBlocked {
                        Text("Putio & Chill can't look on your network. Turn on Local Network for it in the Settings app, under Privacy & Security.")
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 12) { ProgressView(); Text("Looking for your Apple TV…").foregroundStyle(.secondary) }
                    }
                }
            } header: {
                Text("Connect")
            } footer: {
                Text("On the Apple TV, open Putio & Chill, then Settings, Phones, Connect a Phone. Both need to be on the same Wi-Fi. "
                     + "While the TV plays, this device shows the script as it's spoken, the cast and the controls.")
            }
        }
        .onAppear { NowOnTV.shared.look() }
        .onDisappear {
            client.cancelPairing()
            NowOnTV.shared.update(active: true)
        }
    }

    @ViewBuilder private var pairing: some View {
        switch client.pairing {
        case .none: EmptyView()
        case let .connecting(name): HStack(spacing: 12) { ProgressView(); Text("Connecting to \(name)…") }
        case let .code(code, tv):
            VStack(alignment: .leading, spacing: 8) {
                Text(code.map(String.init).joined(separator: " ")).font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                    .accessibilityLabel(code).accessibilityIdentifier("pair-code")
                Text("If \(tv) shows the same number, choose Allow on it.").foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        case let .failed(message): Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.poor)
        case let .done(name): Label("\(name) is connected", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
        }
    }
}
