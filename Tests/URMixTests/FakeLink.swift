import Foundation
@testable import URMix

/// Stands in for the UR816C: remembers what was sent and answers only when told to, so no test moves a real fader.
@MainActor
final class FakeLink: DeviceLink {
    var onConnectionChange: ((Bool) -> Void)?
    var onMessages: (([[UInt8]]) -> Void)?
    private(set) var isConnected = false
    /// Every value written to the device, in order. Reads are left out.
    var sent: [(param: Param, value: Int)] = []
    /// How many messages of any kind went out, reads included.
    var messageCount = 0

    func start() {}
    func flush() {}

    func send(_ messages: [[UInt8]]) {
        messageCount += messages.count
        sent += messages.compactMap(Wire.parse)
    }

    func connect() {
        isConnected = true
        onConnectionChange?(true)
    }

    func disconnect() {
        isConnected = false
        onConnectionChange?(false)
    }

    func report(_ values: [Param: Int]) {
        onMessages?(values.map { Wire.set($0.key, $0.value) })
    }

    /// The last value written to a parameter, if any.
    func last(_ param: Param) -> Int? {
        sent.last { $0.param == param }?.value
    }
}

/// A mixer on a fake device, with settings of its own.
@MainActor
struct Rig {
    let link: FakeLink
    let mixer: Mixer
    let defaults: UserDefaults

    /// Every switch on, every level at -0.75 dB, everything centred, all outputs playing the first mix.
    static let standard: [Param: Int] = {
        let switches = [ID.channelOn, ID.dawOn, ID.streamOn, ID.busOn].flatMap { $0..<$0 + Mixer.buses }
        let levels = [ID.channelLevel, ID.dawLevel, ID.streamLevel, ID.busLevel].flatMap { $0..<$0 + Mixer.buses }
            + Array(ID.mainLevel..<ID.lineLevel + Mixer.lines)
        return Dictionary(uniqueKeysWithValues: Set(Mixer.allParams).map {
            ($0, switches.contains($0.id) ? 1 : levels.contains($0.id) ? 100 : 0)
        })
    }()

    /// What the mixer would put back at the next start.
    var remembered: [Param: Int] {
        get {
            let data = defaults.data(forKey: "lastLevels") ?? Data()
            return Mixer.levels(from: (try? JSONDecoder().decode([[Int]].self, from: data)) ?? [])
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(Mixer.triples(newValue)), forKey: "lastLevels") }
    }
}

/// Runs a test on a connected mixer whose device has answered everything, then removes its settings.
@MainActor
func withRig(connected: Bool = true, settled: Bool = true, prepare: (UserDefaults) -> Void = { _ in },
             _ body: (Rig) async throws -> Void) async rethrows {
    // Named by path, the settings live in the temporary folder: a plain name leaves an empty file in Preferences for good.
    let suite = FileManager.default.temporaryDirectory.appending(path: "urmix.tests.\(UUID().uuidString)").path
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }
    prepare(defaults)
    let link = FakeLink()
    let rig = Rig(link: link, mixer: Mixer(live: Live(), link: link, defaults: defaults), defaults: defaults)
    if connected {
        link.connect()
        link.report(Rig.standard)
        if settled { rig.mixer.finishSettling() }
    }
    link.sent = []
    link.messageCount = 0
    try await body(rig)
}

/// Long enough for the next move to count as an undo step of its own.
func nextStep() async throws { try await Task.sleep(for: .milliseconds(60)) }

/// Long enough for the mixer to believe the device again about a control it just moved.
func holdPasses() async throws { try await Task.sleep(for: .milliseconds(450)) }
