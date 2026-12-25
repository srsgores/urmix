import CoreMIDI
import Foundation
import Observation

/// Maps knobs, faders and buttons on any connected MIDI controller onto mixer controls.
@MainActor @Observable
final class MidiControl {
    /// The control waiting for the next controller movement.
    var learning: Control?
    /// Map mode: clicking a control arms it instead of operating it.
    var isMapping = false { didSet { if !isMapping { learning = nil } } }
    private(set) var bindings: [String: Control] = [:]

    @ObservationIgnored private let mixer: Mixer
    @ObservationIgnored private var client: MIDIClientRef = 0
    @ObservationIgnored private var port: MIDIPortRef = 0
    @ObservationIgnored private var sourceNames: [Int: String] = [:]

    init(mixer: Mixer) {
        self.mixer = mixer
        if let data = UserDefaults.standard.data(forKey: "bindings"),
           let saved = try? JSONDecoder().decode([String: Control].self, from: data) {
            bindings = saved
        }
        MIDIClientCreateWithBlock("URMix control" as CFString, &client) { [weak self] _ in
            DispatchQueue.main.async { self?.connectSources() }
        }
        MIDIInputPortCreateWithBlock(client, "control" as CFString, &port) { [weak self] list, tag in
            self?.receive(list, tag: Int(bitPattern: tag))
        }
        connectSources()
    }

    func isBound(_ control: Control) -> Bool {
        bindings.values.contains(control)
    }

    func forget(_ control: Control) {
        bindings = bindings.filter { $0.value != control }
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(bindings), forKey: "bindings")
    }

    private func connectSources() {
        for index in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(index)
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
            sourceNames[index + 1] = (name?.takeRetainedValue() as String?) ?? "?"
            MIDIPortConnectSource(port, source, UnsafeMutableRawPointer(bitPattern: index + 1))
        }
    }

    /// Runs on CoreMIDI's thread: picks out the events and hands them to the main actor.
    nonisolated private func receive(_ list: UnsafePointer<MIDIPacketList>, tag: Int) {
        var events: [(status: UInt8, number: UInt8, value: UInt8)] = []
        forEachPacket(list) { bytes in
            var position = 0
            while position < bytes.count {
                let status = bytes[position]
                switch status & 0xF0 {
                case 0x80, 0x90, 0xA0, 0xB0, 0xE0:
                    if position + 2 < bytes.count { events.append((status, bytes[position + 1], bytes[position + 2])) }
                    position += 3
                case 0xC0, 0xD0: position += 2
                case 0xF0: position = bytes.count
                default: position += 1
                }
            }
        }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async {
            let source = self.sourceNames[tag] ?? "?"
            for event in events { self.handle(source: source, event.status, event.number, event.value) }
        }
    }

    private func handle(source: String, _ status: UInt8, _ number: UInt8, _ value: UInt8) {
        let kind = status & 0xF0
        guard kind == 0xB0 || (kind == 0x90 && value > 0) else { return }
        let key = "\(source)|\(kind)|\(status & 0x0F)|\(number)"
        if let target = learning {
            bindings[key] = target
            learning = nil
            save()
            return
        }
        guard let control = bindings[key] else { return }
        let range = mixer.range(control)
        let span = range.upperBound - range.lowerBound
        if kind == 0x90 {
            // Buttons toggle switches and are ignored on faders.
            if span == 1 { mixer.put(control, mixer.get(control) == 0 ? 1 : 0) }
        } else if span == 1 {
            mixer.put(control, value >= 64 ? 1 : 0)
        } else {
            mixer.put(control, range.lowerBound + Int((Double(value) / 127 * Double(span)).rounded()))
        }
    }
}
