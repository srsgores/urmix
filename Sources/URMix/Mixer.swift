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

/// Level, pan and mute lifted from one lane. Mute is kept as what it means, since inputs store "on" and outputs "muted".
struct LaneSettings: Equatable {
    var level: Int
    var pan: Int?
    var isMuted: Bool?
}

/// The state of the device and every way to move it.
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
    var copied: LaneSettings?
    @ObservationIgnored private var beforeSolo: [Param: Int] = [:]

    @ObservationIgnored private let link: DeviceLink
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let live: Live
    @ObservationIgnored private var lastMeterFrame = Date.distantPast
    @ObservationIgnored private var lastMeterRequest = Date.distantPast
    /// What each surround trim was last asked for, and the level and balance that wrote for its pair. The request only
    /// stands while the device still holds what it wrote: once the mix is moved elsewhere the trims are read afresh.
    private var trimTargets: [Int: Int] = [:]
    private var trimWritten: [Int: [Int]] = [:]
    /// False from connecting until the remembered levels are back on the device; nothing is remembered meanwhile,
    /// so whatever the device or dspMixFx brought up at startup can never replace what was last set here.
    @ObservationIgnored private var isSettled = false
    @ObservationIgnored private var settleRound = 0
    @ObservationIgnored private var pendingSave: DispatchWorkItem?
    nonisolated private static let vendorApp = "com.yamaha.dspMixFx_UR-C"
    /// What was set here while the remembered levels were still waiting to go back: it takes their place.
    @ObservationIgnored private var movedWhileSettling: [Param: Int] = [:]
    @ObservationIgnored private var pollTimer: Timer?
    /// dspMixFx can move any send without a word, so while it runs the whole mixer is swept, a slice per poll.
    @ObservationIgnored private var isVendorRunning = false
    @ObservationIgnored private var sweepPosition = 0
    private var history = ChangeHistory()
    /// Told when the device appears or goes away.
    @ObservationIgnored var whenConnectionChanges: ((Bool) -> Void)?
    /// Params the user just moved: late answers to earlier polls must not drag them back.
    @ObservationIgnored private var heldUntil: [Param: Date] = [:]
    /// Whether anything on screen draws meters; without that the device is not asked for them.
    @ObservationIgnored var showsMeters = false
    /// Whether a window showing levels is on screen. With none, the app polls slowly.
    @ObservationIgnored var isVisible = false {
        didSet {
            guard isVisible != oldValue else { return }
            schedulePolling()
            if isVisible { refresh() }
        }
    }

    init(live: Live, link: DeviceLink? = nil, defaults: UserDefaults = .standard) {
        let link = link ?? MidiLink()
        self.live = live
        self.link = link
        self.defaults = defaults
        names = defaults.dictionary(forKey: "names") as? [String: String] ?? [:]
        widths = defaults.dictionary(forKey: "widths") as? [String: Double] ?? [:]
        // Like the hardware output knob, the master moves every line out until told otherwise.
        linkedLines = Set(defaults.array(forKey: "linkedLines") as? [Int] ?? [0, 1, 2, 3])
        for (line, offset) in defaults.dictionary(forKey: "lineOffsets") as? [String: Double] ?? [:] { lineOffsets[Int(line) ?? -1] = offset }
        let savedBuses = defaults.array(forKey: "surroundBuses") as? [Int] ?? []
        surroundBuses = savedBuses.count == 3 && savedBuses.allSatisfy((0..<Self.buses).contains) ? savedBuses : [0, 1, 2]
        link.onMessages = { [weak self] in self?.consume($0) }
        link.onConnectionChange = { [weak self] in self?.connectionChanged($0) }
        link.start()
        schedulePolling()
        isVendorRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Self.vendorApp }
        // dspMixFx pushes its own saved settings to the device whenever it starts; put ours back after it has.
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.vendorApp else { return }
                let hasLaunched = name == NSWorkspace.didLaunchApplicationNotification
                MainActor.assumeIsolated {
                    self?.isVendorRunning = hasLaunched
                    if hasLaunched { self?.settle() }
                }
            }
        }
    }

    // MARK: Remembered levels

    /// Puts back the levels last set here, once the device has reported in and dspMixFx, if it has only just
    /// started, has finished writing its own.
    private func settle() {
        // Whatever was waiting to be remembered dates from before the device or dspMixFx started over: keep it.
        // Solo ends with it, since the switches it was holding are about to be written by someone else.
        rememberLevels(now: true)
        releaseSolo()
        pendingSave?.cancel()
        isSettled = false
        movedWhileSettling = [:]
        settleRound += 1
        let round = settleRound
        let vendorLaunch = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == Self.vendorApp }?.launchDate
        let quiet = max(3, 15 - Date().timeIntervalSince(vendorLaunch ?? .distantPast))
        DispatchQueue.main.asyncAfter(deadline: .now() + quiet) { [weak self] in
            guard let self, round == self.settleRound, self.connected else { return }
            self.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, round == self.settleRound, self.connected else { return }
                self.finishSettling()
            }
        }
    }

    func finishSettling() {
        if let levels = trustedLevels { apply(levels) }
        isSettled = true
        // With nothing remembered yet, what the device has now becomes the starting point.
        rememberLevels()
    }

    /// Remembers the levels a moment after the last change, and at once when quitting.
    func rememberLevels(now: Bool = false) {
        guard isSettled, connected else {
            if now, !movedWhileSettling.isEmpty, let levels = trustedLevels { storeLastLevels(levels) }
            return
        }
        pendingSave?.cancel()
        let save = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.storeLastLevels(self.levels())
        }
        pendingSave = save
        if now { save.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: save) }
    }

    /// The levels as last set here. Until the device has settled it may hold its power-up state or what dspMixFx pushed,
    /// so then these are the remembered levels with whatever was moved here since. Nil when nothing is known yet.
    var trustedLevels: [Param: Int]? {
        if isSettled { return isComplete ? levels() : nil }
        guard let data = defaults.data(forKey: "lastLevels"), let triples = try? JSONDecoder().decode([[Int]].self, from: data) else { return nil }
        return Self.levels(from: triples).merging(movedWhileSettling.filter { Self.savedIDs.contains($0.key.id) }) { $1 }
    }

    private func storeLastLevels(_ levels: [Param: Int]) {
        defaults.set(try? JSONEncoder().encode(Self.triples(levels)), forKey: "lastLevels")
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
                guard let self, self.connected else { return }
                self.request(Self.outputParams)
                if self.isVisible, self.isVendorRunning { self.sweep() }
                if self.showsMeters { self.keepMetersRunning() }
            }
        }
        timer.tolerance = isVisible ? 0.02 : 1
        pollTimer = timer
    }

    // MARK: Device link

    private func connectionChanged(_ isConnected: Bool) {
        // The last word on the levels while they can still be trusted. What the device holds from here on is unknown,
        // so solo and undo start over; the switches a solo was holding come back with the remembered levels.
        rememberLevels(now: true)
        pendingSave?.cancel()
        isSettled = false
        movedWhileSettling = [:]
        values.merge(beforeSolo) { $1 }
        soloed = []
        beforeSolo = [:]
        history = ChangeHistory()
        connected = isConnected
        if isConnected {
            refresh()
            settle()
        } else {
            // Frozen meters would read as sound.
            live.clear()
            settleRound += 1
        }
        whenConnectionChanges?(isConnected)
    }

    /// Whatever arrived on the control port: parameter answers and meter frames.
    private func consume(_ messages: [[UInt8]]) {
        // By parameter, so that of two answers in one batch the later one counts.
        var updates: [Param: Int] = [:]
        for message in messages {
            if Wire.isMeters(message) {
                guard showsMeters else { continue }
                lastMeterFrame = Date()
                live.setLevels(Wire.meters(message))
            } else if let update = Wire.parse(message) {
                updates[update.param] = update.value
            }
        }
        let now = Date()
        updates = updates.filter { values[$0.key] != $0.value && (heldUntil[$0.key] ?? now) <= now }
        // Poll answers arrive several times a second; only a real change may restart the save countdown.
        guard !updates.isEmpty else { return }
        // Changes made elsewhere glide into place instead of jumping.
        withAnimation(.easeOut(duration: 0.18)) {
            for (param, value) in updates { values[param] = value }
        }
        rememberLevels()
    }

    /// The device streams meters only to a client that keeps announcing itself: each keep-alive
    /// buys a few seconds of frames. The start request is needed once, or again after a stall.
    private func keepMetersRunning() {
        let now = Date()
        guard now.timeIntervalSince(lastMeterRequest) > 1 else { return }
        lastMeterRequest = now
        link.send(now.timeIntervalSince(lastMeterFrame) > 1 ? [Wire.startMeters, Wire.keepAlive] : [Wire.keepAlive])
    }

    private func request(_ params: [Param]) {
        link.send(params.map(Wire.get))
    }

    private func sweep() {
        let slice = Self.allParams.dropFirst(sweepPosition).prefix(24)
        sweepPosition = slice.endIndex < Self.allParams.count ? slice.endIndex : 0
        request(Array(slice))
    }

    func refresh() {
        request(Self.allParams)
    }

    // MARK: Names and widths

    func name(_ key: String, default fallback: String) -> String {
        names[key] ?? fallback
    }

    func rename(_ key: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        names[key] = trimmed.isEmpty ? nil : trimmed
        defaults.set(names, forKey: "names")
    }

    func setWidth(_ key: String, _ width: Double?) {
        widths[key] = width
        defaults.set(widths, forKey: "widths")
    }

    // MARK: Solo

    /// Solo is done here, not in the device: the other sources of the mix are switched off
    /// and get their old state back when the last solo is released.
    func toggleSolo(_ source: Param, bus: Int) {
        guard connected else { return }
        let group = Self.sources(bus: bus)
        if soloed.isDisjoint(with: group) { for param in group { beforeSolo[param] = values[param] } }
        soloed.formSymmetricDifference([source])
        let active = soloed.intersection(group)
        for param in group {
            write(param, active.isEmpty ? beforeSolo[param] ?? 1 : active.contains(param) ? 1 : 0)
            if active.isEmpty { beforeSolo[param] = nil }
        }
    }

    /// Every source back as it was. Also called on quit, so no mix is left with its sources switched off.
    func releaseSolo() {
        for (param, wasOn) in beforeSolo { write(param, wasOn) }
        soloed = []
        beforeSolo = [:]
    }

    /// Waits for the last messages to leave, for use just before quitting.
    func flush() {
        link.flush()
    }

    /// The value a control holds once any solo is released: what copying and saving must see.
    func lasting(_ param: Param) -> Int {
        beforeSolo[param] ?? value(param)
    }

    // MARK: Saved levels

    /// What a saved set of levels covers: every send, pan and switch, the output routing and the output levels.
    /// Effects, solo, and the unit's own mute and dim switches are left alone.
    private static let savedIDs: Set<Int> = Set(Array(16...29) + Array(38...52) + Array(57...79) + Array(90...94) + Array(96...99)
        + Array(101...104) + Array(276...287))

    /// The saved set as it stands, with solo looked through: a soloed mix is not saved as one full of mutes.
    func levels() -> [Param: Int] {
        values.filter { Self.savedIDs.contains($0.key.id) }.merging(beforeSolo) { $1 }
    }

    /// Whether the device has reported enough for a saved copy to mean anything.
    var isComplete: Bool {
        connected && levels().count > 100
    }

    /// Brings back a saved set. During startup, or with the device away, it takes the place of the levels waiting to go back.
    func restore(_ levels: [Param: Int], isUndoable: Bool = false) {
        let levels = levels.filter { Self.savedIDs.contains($0.key.id) }
        if !isSettled { storeLastLevels(levels) }
        guard connected else { return }
        // A step of its own, however soon after a fader move.
        history.endStep()
        apply(levels, isUndoable: isUndoable)
        history.endStep()
        movedWhileSettling = [:]
    }

    /// Writes many values at once. Switches a solo is holding change underneath it and show when it is released.
    func apply(_ levels: [Param: Int], isUndoable: Bool = false) {
        let changes = levels.filter { lasting($0.key) != $0.value }
        let now = Date()
        // Long lists take a while to send; answers to earlier polls must not undo them meanwhile.
        let hold = 0.4 + Double(changes.count) * 0.004
        // Quieter first, louder last: half way through a long list the speakers must never be louder than at either end.
        let ordered = changes.map { (param: $0.key, level: $0.value, loudness: Self.loudness($0.key, from: lasting($0.key), to: $0.value)) }
            .sorted { $0.loudness < $1.loudness }
        for (param, level, _) in ordered {
            if isUndoable, values[param] != nil { history.record(param, from: lasting(param), to: level, at: now) }
            if beforeSolo[param] != nil { beforeSolo[param] = level } else { write(param, level, hold: hold) }
            if !isSettled { movedWhileSettling[param] = level }
        }
        rememberLevels()
    }

    /// -1 for a change that makes things quieter, 1 for louder, 0 for pans and routing, which can be either.
    static func loudness(_ param: Param, from old: Int, to new: Int) -> Int {
        if (ID.phonesSource..<ID.digitalSource + 4).contains(param.id) || Wire.range(param.id).lowerBound < 0 { return 0 }
        let isMuteOrDim = (ID.lineMute..<ID.lineMute + lines).contains(param.id) || (ID.lineDim..<ID.lineDim + lines).contains(param.id)
        return (new - old).signum() * (isMuteOrDim ? -1 : 1)
    }

    // MARK: Undo

    var canUndo: Bool { !history.undos.isEmpty }
    var canRedo: Bool { !history.redos.isEmpty }

    func undo() {
        guard connected, let levels = history.undo() else { return }
        apply(levels)
    }

    func redo() {
        guard connected, let levels = history.redo() else { return }
        apply(levels)
    }

    // MARK: Values

    func value(_ param: Param) -> Int {
        values[param] ?? 0
    }

    /// A move made by hand, whether on screen, by key or by controller. Can be undone.
    func set(_ param: Param, _ value: Int) {
        guard connected else { return }
        let old = values[param].map { _ in lasting(param) }
        let range = Wire.range(param.id)
        let new = min(max(value, range.lowerBound), range.upperBound)
        // Counts even when the device happens to stand there already: the remembered levels must not overrule it.
        if !isSettled { movedWhileSettling[param] = new }
        // A switch a solo is holding may stand there already and still have to stay there afterwards.
        guard write(param, new) || lasting(param) != new else { return }
        if let old, old != new { history.record(param, from: old, to: new) }
        // Moved by hand during a solo, a switch keeps its new state afterwards.
        if beforeSolo[param] != nil { beforeSolo[param] = new }
    }

    /// Sends a value. Returns false when the control already stood there.
    @discardableResult
    private func write(_ param: Param, _ value: Int, hold: TimeInterval = 0.4) -> Bool {
        let range = Wire.range(param.id)
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard connected, values[param] != clamped else { return false }
        values[param] = clamped
        heldUntil[param] = Date().addingTimeInterval(hold)
        rememberLevels()
        // The device announces a value to other clients only when answering a get.
        link.send([Wire.set(param, clamped), Wire.get(param)])
        return true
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
        bringBackOutputs()
        let offsets = Dictionary(uniqueKeysWithValues: linkedLines.map { ($0, offset(line: $0)) })
        let main = Param(id: ID.mainLevel)
        set(main, value)
        for (line, offset) in offsets {
            set(Param(id: ID.lineLevel + line), Wire.follow(main: self.value(main), offset: offset))
        }
    }

    /// A step or an offset only means something from the levels last set here. Before the device has settled, the outputs are put
    /// back at once, so that a volume key pressed because it came up loud starts from where things were.
    private func bringBackOutputs() {
        guard !isSettled, connected, let levels = trustedLevels else { return }
        let outputs = levels.filter { (ID.mainLevel..<ID.lineLevel + Self.lines).contains($0.key.id)
            || (ID.lineMute..<ID.lineMute + Self.lines).contains($0.key.id) }
        for (param, level) in outputs { write(param, level) }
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
        defaults.set(Dictionary(uniqueKeysWithValues: lineOffsets.map { (String($0), $1) }), forKey: "lineOffsets")
        return fresh
    }

    /// Volume-key step: half a decibel, or with `isFine` the smallest step the device has
    /// (a quarter of a decibel near the top). Never less than one fader notch.
    func nudgeMaster(up: Bool, isFine: Bool = false) {
        guard connected else { return }
        bringBackOutputs()
        let current = get(.master)
        // Silence is the bottom: one more step down must not wrap to the quietest audible level.
        guard up || current > 0 else { return }
        let target = isFine ? current : Wire.level(decibels: max(Wire.decibels(current), -74) + (up ? 0.5 : -0.5))
        put(.master, target == current ? current + (up ? 1 : -1) : target)
    }

    func toggleMasterMute() {
        bringBackOutputs()
        let muted = value(Param(id: ID.outputMute)) == 0 ? 1 : 0
        set(Param(id: ID.outputMute), muted)
        for line in linkedLines { set(Param(id: ID.lineMute + line), muted) }
    }

    func toggleLink(_ line: Int) {
        linkedLines.formSymmetricDifference([line])
        defaults.set(Array(linkedLines), forKey: "linkedLines")
    }

    // MARK: Surround trims

    // urmix: balance law is assumed (linear fade of the far side, positive = right).
    // Calibrate against the meters before trusting the readout to the decibel.
    private func trim(_ channel: Int) -> Int {
        let bus = surroundBuses[channel / 2]
        let level = value(Param(id: ID.busLevel + bus))
        let balance = value(Param(id: ID.busBalance + bus))
        if let target = trimTargets[channel], trimWritten[channel / 2] == [level, balance] { return target }
        let attenuated = channel % 2 == 0 ? balance > 0 : balance < 0
        guard attenuated else { return level }
        return Wire.level(decibels: Wire.decibels(level) + 20 * log10(1 - Double(abs(balance)) / 16))
    }

    private func setTrim(_ channel: Int, _ value: Int) {
        guard connected else { return }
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
        trimWritten[channel / 2] = [self.value(Param(id: ID.busLevel + bus)), self.value(Param(id: ID.busBalance + bus))]
    }

    func setSurroundBus(pair: Int, bus: Int) {
        surroundBuses[pair] = bus
        trimWritten[pair] = nil
        defaults.set(surroundBuses, forKey: "surroundBuses")
    }
}
