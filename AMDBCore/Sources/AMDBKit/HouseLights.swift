import Foundation

/// House Lights: which lights dim while something plays, and how far. Per device (a home belongs to the device, not to
/// a profile).
public struct HouseLightsSettings: Codable, Sendable, Equatable {
    public static let levels = [0, 5, 10, 20, 30]

    public var enabled = false
    public var lightIDs: Set<String> = []
    /// Brightness while playing, 0 (off) to 100.
    public var level = 5
    /// Every light in the home goes off, not only the chosen ones (those still come up on a pause).
    public var allOff = false
    /// Whose lights `allOff` means, with more than one home.
    public var homeID: String?

    public init(enabled: Bool = false, lightIDs: Set<String> = [], level: Int = 5, allOff: Bool = false, homeID: String? = nil) {
        self.enabled = enabled; self.lightIDs = lightIDs; self.level = level; self.allOff = allOff; self.homeID = homeID
    }

    static let storageKey = "amdb.house-lights"

    public static func load(from defaults: UserDefaults) -> HouseLightsSettings {
        defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? HouseLightsSettings()
    }

    public func save(to defaults: UserDefaults) { defaults.set(try? JSONEncoder().encode(self), forKey: Self.storageKey) }
}

public struct LightState: Sendable, Equatable {
    public var isOn: Bool
    /// 0 to 100; nil for a light that can only be on or off.
    public var brightness: Int?

    public init(isOn: Bool, brightness: Int?) { self.isOn = isOn; self.brightness = brightness }
}

/// The home's lights (HomeKit in the app, a fake in tests and the demo).
@MainActor
public protocol LightControl: AnyObject, Sendable {
    /// Every light of that home; of the only home when there's one. Empty with several homes and none of them `home`.
    func allLights(inHome home: String?) async -> Set<String>
    /// nil: the light can't be reached.
    func state(of id: String) async -> LightState?
    /// False when it couldn't be set.
    func set(_ state: LightState, for id: String) async -> Bool
}

/// Dims the chosen lights (or turns off every light in the home) while a video plays, brings them up a little on a pause, back slowly with the credits, and
/// to where they were when the player closes. A light that was off stays off, nothing gets brighter than it was, and a
/// light someone changes by hand is left alone for the rest of the play.
@MainActor
public final class HouseLightsDirector {
    public enum Phase: Sendable, Equatable { case playing, paused, credits }

    static let pausedLevel = 30
    static let pauseDelay = Duration.seconds(1)
    /// Between one player closing and the lights going back: Next Episode opens another player meanwhile.
    static let closeDelay = Duration.seconds(3)
    static let creditsSteps = 6
    static let creditsStep = Duration.seconds(10)
    /// A light still fading reads as something other than what it was set to: not a change by hand.
    static let settling: TimeInterval = 4

    public var settings: HouseLightsSettings {
        didSet {
            guard settings != oldValue, !originals.isEmpty else { return }
            if !settings.enabled || settings.lightIDs != oldValue.lightIDs || settings.allOff != oldValue.allOff
                || settings.homeID != oldValue.homeID { phase = nil; run { await $0.restore() } }
        }
    }

    private let control: any LightControl
    private let sleep: @MainActor (Duration) async -> Void
    private let now: @MainActor () -> Date
    private var player: ObjectIdentifier?
    private var phase: Phase?
    /// The app isn't on screen.
    private var isAway = false
    /// Where each light was before the first dim (only lights that were on).
    private var originals: [String: LightState] = [:]
    private var lastSet: [String: (state: LightState, at: Date)] = [:]
    private var handsOff: Set<String> = []
    private var work: Task<Void, Never>?

    public init(settings: HouseLightsSettings, control: any LightControl,
                sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                now: @escaping @MainActor () -> Date = Date.init) {
        self.settings = settings; self.control = control; self.sleep = sleep; self.now = now
    }

    // MARK: From the player

    /// A player opened: only its reports count from now on.
    public func opened(_ player: AnyObject) {
        self.player = ObjectIdentifier(player)
        phase = nil
        // The player before just closed: its lights stay as they are for this one.
        if !originals.isEmpty { work?.cancel() }
    }

    /// Where the play is (every tick: only a change does anything).
    public func report(_ new: Phase, by player: AnyObject) {
        guard settings.enabled, self.player == ObjectIdentifier(player), new != phase else { return }
        phase = new
        switch new {
        case .playing: run { await $0.dim() }
        case .paused: run { [isAway] in if isAway { await $0.restore() } else { await $0.raiseForPause() } }
        case .credits: run { await $0.raiseForCredits() }
        }
    }

    public func closed(_ player: AnyObject) {
        guard self.player == ObjectIdentifier(player) else { return }
        self.player = nil
        phase = nil
        run { me in
            await me.sleep(Self.closeDelay)
            guard !Task.isCancelled else { return }
            await me.restore()
        }
    }

    public var isPlaying: Bool { phase == .playing }

    /// The app was left with nothing playing: it may be suspended any moment, so the lights go back now. Playing again
    /// dims them again. Still playing (AirPlay, Picture in Picture, or its pause not told yet): they go back when it pauses.
    public func appLeft() {
        isAway = true
        guard phase != .playing else { return }
        phase = nil
        run { await $0.restore() }
    }

    public func appReturned() { isAway = false }

    /// Where the play is: the credits only from a start that was found; with an estimate, only close to the end.
    public static func phase(position: Double, duration: Double, isPlaying: Bool, credits: CreditsStart?) -> Phase {
        if duration > 0 {
            let start = credits?.watchedFrom ?? duration - (duration >= 70 * 60 ? 120 : 30)
            if start > 0, position >= start { return .credits }
        }
        return isPlaying ? .playing : .paused
    }

    // MARK: Lights

    /// One change at a time: a new one stops the one before, and starts once that has let go.
    private func run(_ body: @escaping @MainActor (HouseLightsDirector) async -> Void) {
        let previous = work
        previous?.cancel()
        work = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await body(self)
        }
    }

    private func dim() async {
        if originals.isEmpty {
            let ids = settings.allOff ? await control.allLights(inHome: settings.homeID) : settings.lightIDs
            // All at once: a whole home one by one would take a while.
            let found = await withTaskGroup(of: (String, LightState?).self) { group in
                for id in ids { group.addTask { (id, await self.control.state(of: id)) } }
                var found: [String: LightState] = [:]
                for await (id, state) in group { if let state, state.isOn { found[id] = state } }
                return found
            }
            guard !Task.isCancelled else { return }
            originals = found
        }
        await apply { _, original in self.dimmed(original) }
    }

    private func raiseForPause() async {
        await sleep(Self.pauseDelay)
        guard !Task.isCancelled else { return }
        await apply { id, original in
            // Only on or off: not back on for a pause. Nor is the rest of the home, with all lights off.
            guard let brightness = original.brightness, self.settings.lightIDs.contains(id) else { return nil }
            return LightState(isOn: true, brightness: min(brightness, max(self.settings.level, Self.pausedLevel)))
        }
    }

    private func raiseForCredits() async {
        for step in 1...Self.creditsSteps {
            let part = Double(step) / Double(Self.creditsSteps)
            await apply { _, original in
                guard let brightness = original.brightness else { return part == 1 ? original : nil }
                let from = Double(self.dimmed(original).brightness ?? 0)
                return LightState(isOn: true, brightness: max(1, Int((from + (Double(brightness) - from) * part).rounded())))
            }
            guard step < Self.creditsSteps, !Task.isCancelled else { return }
            await sleep(Self.creditsStep)
            if Task.isCancelled { return }
        }
    }

    private func restore() async {
        await apply { $1 }
        guard !Task.isCancelled else { return }
        originals = [:]
        lastSet = [:]
        handsOff = []
    }

    private func dimmed(_ original: LightState) -> LightState {
        guard let brightness = original.brightness else { return LightState(isOn: false, brightness: nil) }
        let level = settings.allOff ? 0 : min(brightness, settings.level)
        return LightState(isOn: level > 0, brightness: level)
    }

    /// Sets each light to `target` of where it was (nil: leave it), unless someone changed it by hand. All at once.
    private func apply(_ target: (String, LightState) -> LightState?) async {
        await withTaskGroup(of: Void.self) { group in
            for (id, original) in originals {
                guard !handsOff.contains(id), let wanted = target(id, original), lastSet[id]?.state != wanted else { continue }
                group.addTask { await self.set(wanted, for: id) }
            }
        }
    }

    private func set(_ wanted: LightState, for id: String) async {
        if Task.isCancelled { return }
        if let last = lastSet[id], now().timeIntervalSince(last.at) >= Self.settling {
            guard let current = await control.state(of: id) else { return }
            if !Self.matches(current, last.state) { handsOff.insert(id); return }
            if Task.isCancelled { return }
        }
        if await control.set(wanted, for: id) { lastSet[id] = (wanted, now()) }
    }

    static func matches(_ a: LightState, _ b: LightState) -> Bool {
        guard a.isOn == b.isOn else { return false }
        guard a.isOn, let x = a.brightness, let y = b.brightness else { return true }
        return abs(x - y) <= 5
    }

    /// Waits for the change under way.
    public func settled() async {
        while let current = work {
            await current.value
            if work == current { return }
        }
    }
}
