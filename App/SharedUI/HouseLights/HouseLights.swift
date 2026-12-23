import AMDBKit
@preconcurrency import HomeKit
import Observation
import UIKit

/// The home's lights in the app: what Settings lists, and the director the players report to. HomeKit isn't touched
/// (so nothing asks for permission) until the settings page opens or the feature is on and a video plays.
@Observable @MainActor
final class HouseLights {
    static let shared = HouseLights()

    struct Light: Identifiable, Hashable {
        let id: String
        let name: String
        let room: String
    }

    enum Access { case unknown, denied, allowed }

    private(set) var access = Access.unknown
    /// Rooms with their lights, by name; the home's name leads when there's more than one home.
    private(set) var rooms: [(name: String, lights: [Light])] = []

    var settings: HouseLightsSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: .standard)
            director.settings = settings
        }
    }

    @ObservationIgnored let director: HouseLightsDirector
    @ObservationIgnored private let home: any HomeLights
    @ObservationIgnored private var backgroundObserver: NSObjectProtocol?

    private init() {
        let home: any HomeLights = DemoMode.hasLights ? DemoHomeLights() : HomeKitLights()
        let settings = HouseLightsSettings.load(from: .standard)
        self.home = home
        self.settings = settings
        director = HouseLightsDirector(settings: settings, control: home)
        home.onChange = { [weak self] in self?.reload() }
        // Left while paused, the app is suspended soon after: the lights go back first.
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appLeft() }
        }
    }

    /// The settings page opened: asks for the home (the first time, iOS and tvOS ask the person).
    func open() {
        home.start()
        reload()
    }

    func opened(_ player: AnyObject) {
        if settings.enabled { home.start() }
        director.opened(player)
    }

    private func appLeft() {
        guard settings.enabled else { return }
        // Time to reach the lights before the app is suspended.
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "House Lights") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        director.appLeft()
        Task {
            try? await Task.sleep(for: .seconds(8))
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }

    private func reload() {
        access = home.access
        rooms = Dictionary(grouping: home.lights, by: \.room)
            .map { ($0.key, $0.value.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }
}

@MainActor
protocol HomeLights: LightControl {
    var access: HouseLights.Access { get }
    var lights: [HouseLights.Light] { get }
    var onChange: () -> Void { get set }
    func start()
}

/// Apple Home's lights.
@MainActor
final class HomeKitLights: NSObject, HomeLights, @MainActor HMHomeManagerDelegate {
    var onChange: () -> Void = {}
    private var manager: HMHomeManager?
    private var services: [String: HMService] = [:]
    private(set) var lights: [HouseLights.Light] = []
    private var loaded = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var access: HouseLights.Access {
        guard let status = manager?.authorizationStatus, status.contains(.determined) else { return .unknown }
        return status.contains(.authorized) ? .allowed : .denied
    }

    func start() {
        guard manager == nil else { return }
        let manager = HMHomeManager()
        manager.delegate = self
        self.manager = manager
    }

    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        services = [:]
        var found: [HouseLights.Light] = []
        for home in manager.homes {
            for accessory in home.accessories {
                for service in accessory.services where service.serviceType == HMServiceTypeLightbulb {
                    let id = service.uniqueIdentifier.uuidString
                    services[id] = service
                    let room = accessory.room?.name ?? home.roomForEntireHome().name
                    found.append(HouseLights.Light(id: id, name: service.name,
                                                   room: manager.homes.count > 1 ? "\(home.name) · \(room)" : room))
                }
            }
        }
        lights = found
        loaded = true
        for continuation in waiting { continuation.resume() }
        waiting = []
        onChange()
    }

    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) { onChange() }

    /// The home loads a moment after the manager starts (the first play after a launch): up to 10 s.
    private func ready() async {
        start()
        guard !loaded else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self else { return }
            for continuation in self.waiting { continuation.resume() }
            self.waiting = []
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func characteristic(_ type: String, of id: String) -> HMCharacteristic? {
        services[id]?.characteristics.first { $0.characteristicType == type }
    }

    func state(of id: String) async -> LightState? {
        await ready()
        guard let power = characteristic(HMCharacteristicTypePowerState, of: id), (try? await power.readValue()) != nil,
              let isOn = (power.value as? NSNumber)?.boolValue else { return nil }
        guard let brightness = characteristic(HMCharacteristicTypeBrightness, of: id) else { return LightState(isOn: isOn, brightness: nil) }
        try? await brightness.readValue()
        return LightState(isOn: isOn, brightness: (brightness.value as? NSNumber)?.intValue)
    }

    func set(_ state: LightState, for id: String) async -> Bool {
        guard let power = characteristic(HMCharacteristicTypePowerState, of: id) else { return false }
        do {
            guard state.isOn else {
                try await power.writeValue(false)
                return true
            }
            if let level = state.brightness, let brightness = characteristic(HMCharacteristicTypeBrightness, of: id) {
                try await brightness.writeValue(level)
            }
            // Already on: not written again (some bulbs jump to full brightness when switched on).
            if (power.value as? NSNumber)?.boolValue != true { try await power.writeValue(true) }
            return true
        } catch {
            return false
        }
    }
}

/// `-demoLights`: a pretend home (the simulator has none).
@MainActor
final class DemoHomeLights: HomeLights {
    var onChange: () -> Void = {}
    let access = HouseLights.Access.allowed
    let lights = [HouseLights.Light(id: "sofa", name: "Sofa Lamp", room: "Living Room"),
                  HouseLights.Light(id: "ceiling", name: "Ceiling", room: "Living Room"),
                  HouseLights.Light(id: "hall", name: "Hallway", room: "Hall")]
    private var states: [String: LightState] = ["sofa": LightState(isOn: true, brightness: 70),
                                                "ceiling": LightState(isOn: true, brightness: 100),
                                                "hall": LightState(isOn: false, brightness: 40)]
    func start() {}
    func state(of id: String) async -> LightState? { states[id] }
    func set(_ state: LightState, for id: String) async -> Bool {
        states[id] = state
        NSLog("HouseLights demo: %@ %@ %d", id, state.isOn ? "on" : "off", state.brightness ?? -1)
        return true
    }
}
