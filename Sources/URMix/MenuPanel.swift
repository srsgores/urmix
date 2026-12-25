import ServiceManagement
import SwiftUI

struct MenuPanel: View {
    @Environment(Mixer.self) private var mixer
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            volumeRow
            SceneRow()
        }
        .padding(12)
        .preferredColorScheme(.dark)
    }

    private var volumeRow: some View {
        let mute = Param(id: ID.outputMute)
        return HStack(spacing: 10) {
            Lamp(symbol: "speaker.slash", hint: "Mute", isLit: mixer.value(mute) == 1, tint: Theme.red) { mixer.toggleMasterMute() }
                .disabled(!mixer.connected)
            Slider(value: Binding(get: { Double(mixer.get(.master)) }, set: { mixer.put(.master, Int($0.rounded())) }), in: 0...127)
                .frame(width: 180).tint(Theme.gold).disabled(!mixer.connected)
            Text(readout(mixer.get(.master))).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
            Button("", systemImage: "slider.vertical.3") {
                openWindow(id: "mixer")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.borderless).help("Open Mixer")
            Lamp(symbol: "sunrise", hint: opensAtLogin ? "Opens At Login" : "Open At Login", isLit: opensAtLogin) {
                try? opensAtLogin ? SMAppService.mainApp.unregister() : SMAppService.mainApp.register()
                opensAtLogin = SMAppService.mainApp.status == .enabled
            }
            Button("", systemImage: "power") { NSApp.terminate(nil) }.buttonStyle(.borderless).help("Quit")
        }
    }
}

/// The whole mixer at once: Dim, a snapshot, and the speaker layout. On its own, and Dim apart again, because
/// the menu and the picker must not be rebuilt with every fader step.
private struct SceneRow: View {
    @Environment(Mixer.self) private var mixer
    @Environment(Profiles.self) private var profiles
    @Environment(Snapshots.self) private var snapshots

    var body: some View {
        HStack(spacing: 10) {
            DimLamp()
            Menu {
                SnapshotItems(snapshots: snapshots)
                if !snapshots.all.isEmpty { Divider() }
                SnapshotSaveItems(snapshots: snapshots)
            } label: {
                Label(SnapshotsMenu.shortened(snapshots.all.first { $0.id == snapshots.current }?.name ?? "Snapshots"), systemImage: "camera")
                    .lineLimit(1)
            }
            .help("Recall Or Save The Whole Mixer")
            Picker("Speaker Layout", selection: Binding(get: { profiles.active }, set: { profiles.apply($0) })) {
                ForEach(SpeakerLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Speaker Layout")
        }
        .disabled(!mixer.connected)
    }
}

private struct DimLamp: View {
    @Environment(Mixer.self) private var mixer

    var body: some View {
        let dim = Param(id: ID.outputDim)
        Lamp(symbol: "sun.min", hint: "Dim", isLit: mixer.value(dim) == 1, tint: Theme.blue) { mixer.toggle(dim) }
    }
}
