import AMDBKit
import SwiftUI

/// Settings → House Lights: on or off, how far they dim, and which lights.
struct HouseLightsPage: View {
    @State private var house = HouseLights.shared

    private static func name(_ level: Int) -> String { level == 0 ? "Off" : "\(level)%" }

    var body: some View {
        Form {
            Section {
                Toggle("Dim the lights while watching", isOn: $house.settings.enabled)
                    .accessibilityIdentifier("house-lights-enabled")
                if house.settings.enabled {
                    Toggle("Turn all lights off", isOn: $house.settings.allOff).accessibilityIdentifier("house-lights-all-off")
                    if house.settings.allOff {
                        if house.homes.count > 1 { homePicker }
                    } else {
                        levelPicker
                    }
                }
            } footer: {
                Text(footer)
            }
            if house.settings.enabled { lights }
        }
        .onAppear { if house.settings.enabled { house.open() } }
        .onChange(of: house.settings.enabled) { _, on in if on { house.open() } }
    }

    private var footer: String {
        let start = house.settings.enabled && house.settings.allOff
            ? "Every light in your home goes off when a video starts. The ones you choose below come up a little when you "
                + "pause, and all of them rise slowly with the credits. "
            : "Your Apple Home lights dim when a video starts, come up a little when you pause, and rise slowly with the credits. "
        return start + "When you close the player they go back to how they were. Lights that are off stay off. "
            + "This is for this device only."
    }

    @ViewBuilder private var levelPicker: some View {
        #if os(tvOS)
        TVChoice(title: "While playing", selection: $house.settings.level,
                 options: HouseLightsSettings.levels.map { (Self.name($0), $0) })
        #else
        Picker("While playing", selection: $house.settings.level) {
            ForEach(HouseLightsSettings.levels, id: \.self) { Text(Self.name($0)).tag($0) }
        }
        #endif
    }

    /// More than one home (a cabin, a parent's): nothing goes off until one is chosen.
    private var homePicker: some View {
        let chosen = Binding<String?> {
            house.homes.contains { $0.id == house.settings.homeID } ? house.settings.homeID : nil
        } set: { house.settings.homeID = $0 }
        var options = house.homes.map { (label: $0.name, value: Optional($0.id)) }
        if chosen.wrappedValue == nil { options.insert((label: "Choose a home", value: nil), at: 0) }
        #if os(tvOS)
        return TVChoice(title: "Home", selection: chosen, options: options)
        #else
        return Picker("Home", selection: chosen) { ForEach(options, id: \.value) { Text($0.label).tag($0.value) } }
        #endif
    }

    @ViewBuilder private var lights: some View {
        if house.access == .denied {
            Section {
                Text("Putio & Chill can't see your home. Turn on Home for it in the Settings app, under Privacy & Security, HomeKit.")
                    .foregroundStyle(.secondary)
            }
        } else if house.rooms.isEmpty {
            Section { Text("No lights found in Apple Home.").foregroundStyle(.secondary) }
        } else {
            ForEach(house.rooms, id: \.name) { room in
                Section(room.name) {
                    if room.lights.count > 1 {
                        Toggle("All lights here", isOn: all(room.lights))
                    }
                    ForEach(room.lights) { light in Toggle(light.name, isOn: chosen(light)) }
                }
            }
        }
    }

    private func chosen(_ light: HouseLights.Light) -> Binding<Bool> {
        Binding { house.settings.lightIDs.contains(light.id) } set: { on in
            if on { house.settings.lightIDs.insert(light.id) } else { house.settings.lightIDs.remove(light.id) }
        }
    }

    private func all(_ lights: [HouseLights.Light]) -> Binding<Bool> {
        let ids = Set(lights.map(\.id))
        return Binding { ids.isSubset(of: house.settings.lightIDs) } set: { on in
            if on { house.settings.lightIDs.formUnion(ids) } else { house.settings.lightIDs.subtract(ids) }
        }
    }
}
