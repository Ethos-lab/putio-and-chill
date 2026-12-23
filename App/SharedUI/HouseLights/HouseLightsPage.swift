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
                    #if os(tvOS)
                    TVChoice(title: "While playing", selection: $house.settings.level,
                             options: HouseLightsSettings.levels.map { (Self.name($0), $0) })
                    #else
                    Picker("While playing", selection: $house.settings.level) {
                        ForEach(HouseLightsSettings.levels, id: \.self) { Text(Self.name($0)).tag($0) }
                    }
                    #endif
                }
            } footer: {
                Text("Your Apple Home lights dim when a video starts, come up a little when you pause, and rise slowly with "
                     + "the credits. When you close the player they go back to how they were. Lights that are off stay off. "
                     + "This is for this device only.")
            }
            if house.settings.enabled { lights }
        }
        .onAppear { if house.settings.enabled { house.open() } }
        .onChange(of: house.settings.enabled) { _, on in if on { house.open() } }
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
