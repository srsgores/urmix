import CoreMIDI
import Foundation
import Observation
import AppKit
import SwiftUI

/// Anything a fader, key or MIDI controller can drive.
enum Control: Hashable, Codable {
    case param(Param)
    /// Main out, moving linked line outs by the same amount.
    case master
    /// One surround channel (0...5), realised as bus level + balance.
    case trim(Int)
}

/// All state lives on the main actor; CoreMIDI's threads only hand over bytes.
@MainActor @Observable
final class Mixer {
    nonisolated static let inputs = 16
    nonisolated static let buses = 4
    nonisolated static let lines = 4

    private(set) var values: [Param: Int] = [:]
    private(set) var connected = false
    private(set) var linkedLines: Set<Int>
    /// Each linked line's remembered offset from Main, in decibels.
    @ObservationIgnored private var lineOffsets: [Int: Double] = [:]
    /// Which mix bus feeds front, centre/sub and rear pairs.
    private(set) var surroundBuses: [Int]
    /// Strip names the user has changed, by strip key.
    private(set) var names: [String: String]
    /// Lane widths the user has dragged, by strip key.
    private(set) var widths: [String: Double]
    /// Sources currently soloed, by their on/off parameter.
    private(set) var soloed: Set<Param> = []
    /// Level, pan and on/off lifted from one lane, ready to drop on another.
    var copied: (level: Int, pan: Int?, isOn: Int?)?
    @ObservationIgnored private var beforeSolo: [Param: Int] = [:]

    @ObservationIgnored private var client: MIDIClientRef = 0
    @ObservationIgnored private var inPort: MIDIPortRef = 0
    @ObservationIgnored private var outPort: MIDIPortRef = 0
    @ObservationIgnored private var source: MIDIEndpointRef = 0
    @ObservationIgnored private var destination: MIDIEndpointRef = 0
    @ObservationIgnored private var incoming: [UInt8] = []
    @ObservationIgnored private let live: Live
    @ObservationIgnored private var lastMeterFrame = Date.distantPast
    @ObservationIgnored private var lastMeterRequest = Date.distantPast
    private var trimTargets: [Int: Int] = [:]
    @ObservationIgnored private let sendQueue = DispatchQueue(label: "urmix.send")
    /// False from connecting until the remembered levels are back on the device; nothing is remembered meanwhile,
    /// so whatever the device or dspMixFx brought up at startup can never replace what was last set here.
    @ObservationIgnored private var isSettled = false
    @ObservationIgnored private var settleRound = 0
    @ObservationIgnored private var pendingSave: DispatchWorkItem?
    private static let vendorApp = "com.yamaha.dspMixFx_UR-C"
    @ObservationIgnored private var pollTimer: Timer?
    /// Params the user just moved: late answers to earlier polls must not drag them back.
    @ObservationIgnored private var heldUntil: [Param: Date] = [:]
    /// Whether the mixer window is on screen. Hidden, the app drops meters and polls slowly.
    @ObservationIgnored var isVisible = false {
        didSet {
            guard isVisible != oldValue else { return }
            schedulePolling()
            if isVisible { refresh() }
        }
    }

    init(live: Live) {
        self.live = live
        let defaults = UserDefaults.standard
        names = defaults.dictionary(forKey: "names") as? [String: String] ?? [:]
        widths = defaults.dictionary(forKey: "widths") as? [String: Double] ?? [:]
        // Like the hardware output knob, the master moves every line out until told otherwise.
        linkedLines = Set(defaults.array(forKey: "linkedLines") as? [Int] ?? [0, 1, 2, 3])
        for (line, offset) in defaults.dictionary(forKey: "lineOffsets") as? [String: Double] ?? [:] { lineOffsets[Int(line) ?? -1] = offset }
        surroundBuses = defaults.array(forKey: "surroundBuses") as? [Int] ?? [0, 1, 2]
        MIDIClientCreateWithBlock("URMix" as CFString, &client) { [weak self] _ in
            DispatchQueue.main.async { self?.connect() }
        }
        MIDIOutputPortCreate(client, "out" as CFString, &outPort)
        MIDIInputPortCreateWithBlock(client, "in" as CFString, &inPort) { [weak self] list, _ in
            var bytes: [UInt8] = []
            forEachPacket(list) { bytes.append(contentsOf: $0) }
            DispatchQueue.main.async { self?.consume(bytes) }
        }
        connect()
        schedulePolling()
        // dspMixFx pushes its own saved settings to the device whenever it starts; put ours back after it has.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil,
                                                          queue: .main) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.vendorApp else { return }
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    // MARK: Remembered levels

    /// Puts back the levels last set here, once the device has reported in and dspMixFx, if it has only just
    /// started, has finished writing its own.
    private func settle() {
        isSettled = false
        settleRound += 1
        let round = settleRound
        let vendorLaunch = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == Self.vendorApp }?.launchDate
        let quiet = max(3, 15 - Date().timeIntervalSince(vendorLaunch ?? .distantPast))
        DispatchQueue.main.asyncAfter(deadline: .now() + quiet) { [weak self] in
            guard let self, round == self.settleRound, self.connected else { return }
            self.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, round == self.settleRound, self.connected else { return }
                if let data = UserDefaults.standard.data(forKey: "lastLevels"),
                   let triples = try? JSONDecoder().decode([[Int]].self, from: data) {
                    self.restore(Self.levels(from: triples))
                }
                self.isSettled = true
                // With nothing remembered yet, what the device has now becomes the starting point.
                self.rememberLevels()
            }
        }
    }

    /// Remembers the levels a moment after the last change, and at once when quitting.
    func rememberLevels(now: Bool = false) {
        guard isSettled, connected else { return }
        pendingSave?.cancel()
        let save = DispatchWorkItem { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(Self.triples(self.levels())), forKey: "lastLevels")
        }
        pendingSave = save
        if now { save.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: save) }
    }

    static func triples(_ levels: [Param: Int]) -> [[Int]] {
        levels.map { [$0.key.id, $0.key.index, $0.value] }
    }

    static func levels(from triples: [[Int]]) -> [Param: Int] {
        Dictionary(triples.filter { $0.count == 3 }.map { (Param(id: $0[0], index: $0[1]), $0[2]) }) { $1 }
    }

    /// The device never announces changes made in dspMixFx, so the outputs are polled:
    /// fast enough to look live while the window shows, lazily otherwise.
    private func schedulePolling() {
        pollTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: isVisible ? 0.2 : 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.request(Self.outputParams)
                if self.isVisible { self.keepMetersRunning() }
            }
        }
        timer.tolerance = isVisible ? 0.02 : 1
        pollTimer = timer
    }

    // MARK: Device link

    /// The Yamaha driver hides the control port: its endpoints exist only under unique ids built
    /// from the USB location: location | (model + 1) << 8 | (port + 1) << 4 | 1 (source) or 2 (destination).
    private static func locate() -> (source: MIDIEndpointRef, destination: MIDIEndpointRef)? {
        for deviceIndex in 0..<MIDIGetNumberOfDevices() {
            let device = MIDIGetDevice(deviceIndex)
            var owner: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(device, kMIDIPropertyDriverOwner, &owner)
            guard (owner?.takeRetainedValue() as String?)?.contains("yamaha") == true else { continue }
            var location: Int32 = 0
            MIDIObjectGetIntegerProperty(device, "USBLocationID" as CFString, &location)
            for model in 1...64 {
                let base = location | Int32(model << 8) | 0x10
                var source: MIDIObjectRef = 0, destination: MIDIObjectRef = 0
                var kind = MIDIObjectType.other
                guard MIDIObjectFindByUniqueID(base | 1, &source, &kind) == noErr, kind == .source,
                      MIDIObjectFindByUniqueID(base | 2, &destination, &kind) == noErr, kind == .destination
                else { continue }
                return (source, destination)
            }
        }
        return nil
    }

    private func connect() {
        let found = Self.locate()
        guard found?.source != source || found?.destination != destination else { return }
        if source != 0 { MIDIPortDisconnectSource(inPort, source) }
        source = found?.source ?? 0
        destination = found?.destination ?? 0
        connected = found != nil
        guard connected else { return }
        MIDIPortConnectSource(inPort, source, nil)
        refresh()
        settle()
    }

    /// Parses whatever arrived on the control port: parameter answers and meter frames.
    private func consume(_ bytes: [UInt8]) {
        incoming.append(contentsOf: bytes)
        var updates: [(Param, Int)] = []
        var meters: [Float]?
        while let end = incoming.firstIndex(of: 0xF7) {
            let message = Array(incoming[...end])
            incoming.removeFirst(end + 1)
            if message.count > 8, message[5] == 2 {
                if isVisible { meters = Wire.meters(message) }
            } else if let update = Wire.parse(message) {
                updates.append(update)
            }
        }
        if let meters {
            lastMeterFrame = Date()
            live.setLevels(meters)
        }
        guard !updates.isEmpty else { return }
        let now = Date()
        var hasChanged = false
        // Changes made elsewhere glide into place instead of jumping.
        withAnimation(.easeOut(duration: 0.18)) {
            for (param, value) in updates where values[param] != value && (heldUntil[param] ?? now) <= now {
                values[param] = value
                hasChanged = true
            }
        }
        // Poll answers arrive several times a second; only a real change may restart the save countdown.
        if hasChanged { rememberLevels() }
    }

    private func send(_ messages: [[UInt8]]) {
        let port = outPort, endpoint = destination
        guard endpoint != 0 else { return }
        sendQueue.async {
            for message in messages {
                var list = MIDIPacketList()
                let packet = MIDIPacketListInit(&list)
                MIDIPacketListAdd(&list, 1024, packet, 0, message.count, message)
                MIDISend(port, endpoint, &list)
                if messages.count > 1 { usleep(1500) }
            }
        }
    }

    /// The device streams meters only to a client that keeps announcing itself: each keep-alive
    /// buys a few seconds of frames. The start request is needed once, or again after a stall.
    private func keepMetersRunning() {
        let now = Date()
        guard now.timeIntervalSince(lastMeterRequest) > 1 else { return }
        lastMeterRequest = now
        send(now.timeIntervalSince(lastMeterFrame) > 1 ? [Wire.startMeters, Wire.keepAlive] : [Wire.keepAlive])
    }

    private func request(_ params: [Param]) {
        send(params.map(Wire.get))
    }

    func refresh() {
        trimTargets = [:]
        var params = Self.outputParams + Self.outputs.map(\.param)
        params += [ID.highPassFrequency, ID.streaming, ID.dawReverbOn, ID.dawReverbLevel, ID.sampleRateCode].map { Param(id: $0) }
        for line in 0..<Self.lines {
            params += [ID.followsKnob, ID.followsMute, ID.followsDim].map { Param(id: $0, index: line) }
        }
        for stream in 0..<2 {
            params += (ID.duckerOn...ID.duckerSource + 2).map { Param(id: $0, index: stream) }
        }
        for bus in 0..<Self.buses {
            for base in [ID.busOn, ID.busLevel, ID.busBalance, ID.dawOn, ID.dawLevel, ID.dawBalance] {
                params.append(Param(id: base + bus))
            }
            for stream in 0..<2 {
                for base in [ID.streamOn, ID.streamLevel, ID.streamBalance] {
                    params.append(Param(id: base + bus, index: stream))
                }
            }
            for input in 0..<Self.inputs {
                for base in [ID.channelOn, ID.channelLevel, ID.channelPan] {
                    params.append(Param(id: base + bus, index: input))
                }
            }
        }
        for input in 0..<Self.inputs {
            let perInput = [ID.channelPhase, ID.channelHighPass, ID.channelReverbOn, ID.channelReverbLevel, ID.stripDrive, ID.stripMorph]
                + Array(ID.insertPoint...ID.insertType + 1)
            params += perInput.map { Param(id: $0, index: input) }
        }
        request(params)
    }

    /// Polled continuously: the levels and switches dspMixFx or the unit's buttons can change.
    private static let outputParams = ([ID.outputDim, ID.outputMute] + Array(ID.mainLevel...ID.lineDim + 3))
        .filter { ![ID.followsKnob, ID.followsMute].contains($0) }.map { Param(id: $0) }
    /// Every physical output with the parameter that picks its source.
    static let outputs: [(name: String, param: Param)] = [
        ("Main", Param(id: 71)), ("Line 1", Param(id: 72)), ("Line 2", Param(id: 73)), ("Line 3", Param(id: 74)),
        ("Line 4", Param(id: 75)), ("Phones 1", Param(id: 69)), ("Phones 2", Param(id: 70)),
        ("Digital 1", Param(id: 76)), ("Digital 2", Param(id: 77)), ("Digital 3", Param(id: 78)), ("Digital 4", Param(id: 79)),
    ]

    /// The mix bus feeding an output patch point, if it is fed by a mix at all.
    func patchedBus(_ patch: Int) -> Int? {
        // The loopback to the computer is not routable: when on, it always carries the last set of sends.
        if patch == ID.streaming { return value(Param(id: patch)) == 1 ? Self.buses - 1 : nil }
        let bus = value(Param(id: patch))
        return values[Param(id: patch)] != nil && bus < Self.buses ? bus : nil
    }

    func name(_ key: String, default fallback: String) -> String {
        names[key] ?? fallback
    }

    func rename(_ key: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        names[key] = trimmed.isEmpty ? nil : trimmed
        UserDefaults.standard.set(names, forKey: "names")
    }

    func setWidth(_ key: String, _ width: Double?) {
        widths[key] = width
        UserDefaults.standard.set(widths, forKey: "widths")
    }

    // MARK: Solo and copying

    /// Every source feeding a mix, by its on/off parameter.
    static func sources(bus: Int) -> [Param] {
        (0..<inputs).map { Param(id: ID.channelOn + bus, index: $0) } + [Param(id: ID.dawOn + bus)]
            + (0..<2).map { Param(id: ID.streamOn + bus, index: $0) }
    }

    /// Solo is done here, not in the device: the other sources of the mix are switched off
    /// and get their old state back when the last solo is released.
    func toggleSolo(_ source: Param, bus: Int) {
        let group = Self.sources(bus: bus)
        if soloed.isDisjoint(with: group) { for param in group { beforeSolo[param] = value(param) } }
        soloed.formSymmetricDifference([source])
        let active = soloed.intersection(group)
        for param in group {
            set(param, active.isEmpty ? beforeSolo[param] ?? 1 : active.contains(param) ? 1 : 0)
            if active.isEmpty { beforeSolo[param] = nil }
        }
    }

    /// Called on quit so no mix is left with its sources switched off.
    func releaseSolo() {
        for (param, wasOn) in beforeSolo { set(param, wasOn) }
        soloed = []
        beforeSolo = [:]
        sendQueue.sync {}
    }

    func copyMix(from: Int, to: Int) {
        func copy(_ base: Int, indices: Range<Int>) {
            for index in indices { set(Param(id: base + to, index: index), value(Param(id: base + from, index: index))) }
        }
        for base in [ID.channelOn, ID.channelLevel, ID.channelPan] { copy(base, indices: 0..<Self.inputs) }
        for base in [ID.dawOn, ID.dawLevel, ID.dawBalance] { copy(base, indices: 0..<1) }
        for base in [ID.streamOn, ID.streamLevel, ID.streamBalance] { copy(base, indices: 0..<2) }
    }

    // MARK: Saved levels

    /// What a saved set of levels covers: every send, pan and switch, the output routing and the output levels.
    /// Effects, solo, and the unit's own mute and dim switches are left alone.
    private static let savedIDs: Set<Int> = Set(Array(16...29) + Array(38...52) + Array(57...79) + Array(90...94) + Array(96...99)
        + Array(101...104) + Array(276...287))

    func levels() -> [Param: Int] {
        values.filter { Self.savedIDs.contains($0.key.id) }
    }

    func restore(_ levels: [Param: Int]) {
        for (param, level) in levels where Self.savedIDs.contains(param.id) && value(param) != level { set(param, level) }
    }

    // MARK: Insert effects

    func insert(input: Int, slot: Int) -> Insert {
        Insert(rawValue: value(Param(id: ID.insertType + slot, index: input))) ?? .none
    }

    /// The effect actually switched in on an input, if any.
    func insert(input: Int) -> Insert? {
        (0..<2).first { value(Param(id: ID.insertOn + $0, index: input)) == 1 && insert(input: input, slot: $0) != .none }
            .map { insert(input: input, slot: $0) }
    }

    /// Follows the vendor library's rules: an input cannot hold two effects of one kind, the unit has
    /// two guitar amps and one Pitch Fix, and each effect kind has a fixed range of instance numbers.
    /// Returns false, changing nothing, when the device could not honour the request.
    @discardableResult
    func setInsert(_ insert: Insert, input: Int, slot: Int) -> Bool {
        let old = self.insert(input: input, slot: slot)
        guard insert != old else { return true }
        if insert != .none, insert.kind == self.insert(input: input, slot: 1 - slot).kind { return false }
        let owned = value(Param(id: ID.insertPatch + slot, index: input))
        let taken = Set((0..<Self.inputs).flatMap { other in (0..<2).map { value(Param(id: ID.insertPatch + $0, index: other)) } })
            .subtracting([owned])
        let rate = value(Param(id: ID.sampleRateCode))
        let patch: Int
        switch insert.kind {
        case .none: patch = 0
        case .strip: patch = input + 1
        case .amp:
            guard rate < 4, let free = [17, 18].first(where: { !taken.contains($0) }) else { return false }
            patch = free
            set(Param(id: ID.ampType, index: free - 17), insert.rawValue - Insert.clean.rawValue)
        case .pitch:
            guard rate < 2, !taken.contains(19) else { return false }
            patch = 19
        }
        set(Param(id: ID.insertType + slot, index: input), insert.rawValue)
        setInsertOn(insert != .none, input: input, slot: slot)
        set(Param(id: ID.insertPatch + slot, index: input), patch)
        return true
    }

    func setInsertOn(_ isOn: Bool, input: Int, slot: Int) {
        guard !isOn || insert(input: input, slot: slot) != .none else { return }
        set(Param(id: ID.insertOn + slot, index: input), isOn ? 1 : 0)
        if value(Param(id: ID.insertPatch + slot, index: input)) == 19 { set(Param(id: ID.pitchFixOn), isOn ? 1 : 0) }
    }

    /// The outputs a mix bus is patched to, e.g. "Main · Line 1".
    func destinations(bus: Int) -> String {
        var names = Self.outputs.filter { values[$0.param] == bus }.map(\.name)
        if patchedBus(ID.streaming) == bus { names.append("Computer") }
        return names.isEmpty ? "Spare" : names.joined(separator: " · ")
    }

    /// Compact column heading: the first output a mix feeds, and how many more.
    func shortTitle(_ bus: Int) -> String {
        let fed = Self.outputs.filter { values[$0.param] == bus }.map(\.name)
        guard let first = fed.first else { return "Spare" }
        return fed.count == 1 ? first : "\(first) +\(fed.count - 1)"
    }

    /// The device's sample rate, read from its own setting.
    var sampleRate: String {
        let rates = ["44.1", "48", "88.2", "96", "176.4", "192"]
        let code = value(Param(id: ID.sampleRateCode))
        return (rates.indices.contains(code) ? rates[code] : "?") + " kHz"
    }

    /// A mix no output is listening to.
    var spareBus: Int? {
        (0..<Self.buses).first { bus in !Self.outputs.contains { values[$0.param] == bus } }
    }

    /// Whether another output plays the same mix as this one.
    func sharesSends(_ patch: Param) -> Bool {
        Self.outputs.contains { $0.param != patch && values[$0.param] == value(patch) }
    }

    /// Gives an output sends of its own: a spare mix, starting as a copy of the one it was sharing.
    func separate(_ patch: Param) {
        guard let spare = spareBus else { return }
        let current = value(patch)
        if current < Self.buses {
            copyMix(from: current, to: spare)
            for base in [ID.busOn, ID.busLevel, ID.busBalance] { set(Param(id: base + spare), value(Param(id: base + current))) }
        }
        set(patch, spare)
    }

    // MARK: Values

    func value(_ param: Param) -> Int {
        values[param] ?? 0
    }

    func set(_ param: Param, _ value: Int) {
        let range = Wire.range(param.id)
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard values[param] != clamped else { return }
        values[param] = clamped
        heldUntil[param] = Date().addingTimeInterval(0.4)
        rememberLevels()
        // The device announces a value to other clients only when answering a get.
        send([Wire.set(param, clamped), Wire.get(param)])
    }

    func toggle(_ param: Param) {
        set(param, value(param) == 0 ? 1 : 0)
    }

    func range(_ control: Control) -> ClosedRange<Int> {
        if case .param(let param) = control { return Wire.range(param.id) }
        return 0...127
    }

    func get(_ control: Control) -> Int {
        switch control {
        case .param(let param): return value(param)
        case .master: return value(Param(id: ID.mainLevel))
        case .trim(let channel): return trim(channel)
        }
    }

    func put(_ control: Control, _ value: Int) {
        switch control {
        case .param(let param): set(param, value)
        case .master: setMaster(value)
        case .trim(let channel): setTrim(channel, value)
        }
    }

    // MARK: Master

    /// Main works like a group master on a desk: linked lines keep their own offset from it, in decibels,
    /// so speakers trimmed louder or quieter stay that way wherever the master goes.
    private func setMaster(_ value: Int) {
        let offsets = Dictionary(uniqueKeysWithValues: linkedLines.map { ($0, offset(line: $0)) })
        let main = Param(id: ID.mainLevel)
        set(main, value)
        for (line, offset) in offsets {
            set(Param(id: ID.lineLevel + line), Wire.follow(main: self.value(main), offset: offset))
        }
    }

    /// How far a line sits above or below Main. The remembered figure is kept while the line is still
    /// where it would put it, which is what lets an offset survive the line hitting an end stop;
    /// once the line has been moved on its own, the offset is taken afresh from the two faders.
    private func offset(line: Int) -> Double {
        let main = value(Param(id: ID.mainLevel)), level = value(Param(id: ID.lineLevel + line))
        if let remembered = lineOffsets[line], Wire.follow(main: main, offset: remembered) == level { return remembered }
        // With either fader fully down there is no ratio to read, so fall back to what was last known.
        let fresh = main > 0 && level > 0 ? Wire.decibels(level) - Wire.decibels(main) : lineOffsets[line] ?? 0
        lineOffsets[line] = fresh
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: lineOffsets.map { (String($0), $1) }), forKey: "lineOffsets")
        return fresh
    }

    /// Volume-key step: half a decibel, or with `isFine` the smallest step the device has
    /// (a quarter of a decibel near the top). Never less than one fader notch.
    func nudgeMaster(up: Bool, isFine: Bool = false) {
        let current = get(.master)
        let target = isFine ? current : Wire.level(decibels: max(Wire.decibels(current), -74) + (up ? 0.5 : -0.5))
        put(.master, target == current ? current + (up ? 1 : -1) : target)
    }

    func toggleMasterMute() {
        let muted = value(Param(id: ID.outputMute)) == 0 ? 1 : 0
        set(Param(id: ID.outputMute), muted)
        for line in linkedLines { set(Param(id: ID.lineMute + line), muted) }
    }

    func toggleLink(_ line: Int) {
        linkedLines.formSymmetricDifference([line])
        UserDefaults.standard.set(Array(linkedLines), forKey: "linkedLines")
    }

    // MARK: Surround trims

    // urmix: balance law is assumed (linear fade of the far side, positive = right).
    // Calibrate against the meters before trusting the readout to the decibel.
    private func trim(_ channel: Int) -> Int {
        if let target = trimTargets[channel] { return target }
        let bus = surroundBuses[channel / 2]
        let level = value(Param(id: ID.busLevel + bus))
        let balance = value(Param(id: ID.busBalance + bus))
        let attenuated = channel % 2 == 0 ? balance > 0 : balance < 0
        guard attenuated else { return level }
        return Wire.level(decibels: Wire.decibels(level) + 20 * log10(1 - Double(abs(balance)) / 16))
    }

    private func setTrim(_ channel: Int, _ value: Int) {
        let partner = channel ^ 1
        trimTargets[partner] = trim(partner)
        trimTargets[channel] = min(max(value, 0), 127)
        let left = trimTargets[channel & ~1] ?? 0, right = trimTargets[channel | 1] ?? 0
        let level = max(left, right)
        let difference = Wire.decibels(min(left, right)) - Wire.decibels(level)
        let steps = level == 0 ? 0 : Int((16 * (1 - pow(10, difference / 20))).rounded())
        let bus = surroundBuses[channel / 2]
        set(Param(id: ID.busLevel + bus), level)
        set(Param(id: ID.busBalance + bus), left >= right ? -steps : steps)
    }

    func setSurroundBus(pair: Int, bus: Int) {
        surroundBuses[pair] = bus
        trimTargets = [:]
        UserDefaults.standard.set(surroundBuses, forKey: "surroundBuses")
    }
}
