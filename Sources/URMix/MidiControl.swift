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

    /// A knob or fader moves a level only once it has reached it, so speakers never jump to where the knob happens to stand.
    var picksUp: Bool { didSet { defaults.set(picksUp, forKey: "picksUp") } }

    /// What a controller did, stripped of how MIDI spells it.
    enum Movement: Equatable {
        case press
        /// Where a knob or fader stands, 0...1.
        case position(Double)
    }

    /// Where a knob last stood, in its control's own steps, and the value it left the control at, if it moved it.
    struct Grip: Equatable {
        var position: Int
        var left: Int?
    }

    @ObservationIgnored private let mixer: Mixer
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var client: MIDIClientRef = 0
    @ObservationIgnored private var port: MIDIPortRef = 0
    /// Connected controllers by CoreMIDI's unique id, which stays with a controller as others come and go.
    @ObservationIgnored private var sources: [Int32: (endpoint: MIDIEndpointRef, name: String)] = [:]
    @ObservationIgnored private var grips: [String: Grip] = [:]

    /// With `listens` off no controller is connected, which is how the tests run it.
    init(mixer: Mixer, defaults: UserDefaults = .standard, listens: Bool = true) {
        self.mixer = mixer
        self.defaults = defaults
        picksUp = defaults.bool(forKey: "picksUp")
        if let data = defaults.data(forKey: "bindings"),
           let saved = try? JSONDecoder().decode([String: Control].self, from: data) {
            bindings = saved
        }
        guard listens else { return }
        MIDIClientCreateWithBlock("URMix control" as CFString, &client) { [weak self] _ in
            DispatchQueue.main.async { self?.connectSources() }
        }
        MIDIInputPortCreateWithBlock(client, "control" as CFString, &port) { [weak self] list, tag in
            self?.receive(list, id: Int32(truncatingIfNeeded: Int(bitPattern: tag)))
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
        defaults.set(try? JSONEncoder().encode(bindings), forKey: "bindings")
    }

    /// Runs whenever the MIDI setup changes: connects what is new, lets go of what has gone.
    private func connectSources() {
        var present: [Int32: (endpoint: MIDIEndpointRef, name: String)] = [:]
        for index in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(index)
            var id: Int32 = 0
            guard source != 0, MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &id) == noErr else { continue }
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
            present[id] = (source, (name?.takeRetainedValue() as String?) ?? "?")
        }
        for (id, old) in sources where present[id]?.endpoint != old.endpoint {
            MIDIPortDisconnectSource(port, old.endpoint)
            letGo(source: old.name)
        }
        // An id of zero travels as a nil pointer and reads back as zero.
        for (id, new) in present where sources[id]?.endpoint != new.endpoint {
            MIDIPortConnectSource(port, new.endpoint, UnsafeMutableRawPointer(bitPattern: Int(id)))
        }
        sources = present
    }

    /// A controller's knobs may be turned while it is unplugged, so none of them keeps its hold until it is back.
    func letGo(source: String) {
        grips = grips.filter { !$0.key.hasPrefix("\(source)|") }
    }

    /// Runs on CoreMIDI's thread: picks out the events and hands them to the main actor.
    nonisolated private func receive(_ list: UnsafePointer<MIDIPacketList>, id: Int32) {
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
                // Clock and active sensing are single bytes that may share a packet with real movements.
                case 0xF0: position = status >= 0xF8 ? position + 1 : bytes.count
                default: position += 1
                }
            }
        }
        guard !events.isEmpty else { return }
        DispatchQueue.main.async { [events] in
            guard let source = self.sources[id]?.name else { return }
            for event in events { self.handle(source: source, event.status, event.number, event.value) }
        }
    }

    /// Reads one channel message. Letting go of a button is no movement, however the controller spells it.
    nonisolated static func movement(_ status: UInt8, _ number: UInt8, _ value: UInt8) -> Movement? {
        switch status & 0xF0 {
        case 0x90: value > 0 ? .press : nil
        case 0xB0: .position(Double(value) / 127)
        // Pitch bend has no number: both bytes are the position, low seven bits first.
        case 0xE0: .position(Double(Int(value) << 7 | Int(number)) / 16383)
        default: nil
        }
    }

    /// Whether a knob may move its control: it stands on the control's value, has just swept past it,
    /// or was the last to move it.
    nonisolated static func takesHold(_ grip: Grip?, incoming: Int, current: Int) -> Bool {
        if incoming == current { return true }
        guard let grip else { return false }
        return grip.left == current || (min(grip.position, incoming)...max(grip.position, incoming)).contains(current)
    }

    func handle(source: String, _ status: UInt8, _ number: UInt8, _ value: UInt8) {
        guard let movement = Self.movement(status, number, value) else { return }
        let kind = status & 0xF0
        let key = "\(source)|\(kind)|\(status & 0x0F)|\(kind == 0xE0 ? 0 : number)"
        if let target = learning {
            // Motorised faders announce a finger as a note before they move; a level waits for the movement itself.
            if movement == .press, !isSwitch(target) { return }
            bindings[key] = target
            grips[key] = nil
            learning = nil
            save()
            return
        }
        guard let control = bindings[key] else { return }
        switch movement {
        case .press:
            // Buttons toggle switches and are ignored on faders.
            if isSwitch(control) { mixer.put(control, mixer.get(control) == 0 ? 1 : 0) }
        case .position(let position) where isSwitch(control):
            mixer.put(control, position >= 0.5 ? 1 : 0)
        case .position(let position):
            let range = mixer.range(control)
            move(control, to: range.lowerBound + Int((position * Double(range.upperBound - range.lowerBound)).rounded()), by: key)
        }
    }

    private func isSwitch(_ control: Control) -> Bool {
        let range = mixer.range(control)
        return range.upperBound - range.lowerBound == 1
    }

    private func move(_ control: Control, to level: Int, by key: String) {
        // With no device there is no value to take hold of.
        guard mixer.connected else { return grips[key] = nil }
        if picksUp, !Self.takesHold(grips[key], incoming: level, current: mixer.get(control)) {
            grips[key] = Grip(position: level)
            return
        }
        mixer.put(control, level)
        // Read back, since a control may settle a step away from what it was asked for.
        grips[key] = Grip(position: level, left: mixer.get(control))
    }
}
