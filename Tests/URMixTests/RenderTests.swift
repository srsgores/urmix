import AppKit
import SwiftUI
import Testing
@testable import URMix

/// Draws the windows into PNG files without starting the app or touching the device, showing an invented session.
/// The README's screenshots are made this way: URMIX_RENDER=docs/screenshots swift test --filter RenderTests
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["URMIX_RENDER"] != nil), .serialized)
struct RenderTests {
    private static let names = ["Vocal", "Guitar", "Bass", "Kick", "Snare", "Hats", "Tom", "Room L", "Room R", "Keys L", "Keys R", "Synth L",
                                "Synth R", "Talkback", "Spare 1", "Spare 2"]

    /// Everything near unity, outputs on three mixes, a few effects switched in.
    private static let session: [Param: Int] = {
        var state: [Param: Int] = [:]
        for param in Mixer.allParams { state[param] = Wire.range(param.id).upperBound == 127 ? 78 + (param.id * 7 + param.index * 13) % 32 : 0 }
        for bus in 0..<Mixer.buses {
            state[Param(id: ID.busOn + bus)] = 1
            for source in Mixer.sources(bus: bus) { state[source] = (source.index + bus) % 7 == 6 ? 0 : 1 }
            for (input, pan) in [1: -5, 2: 0, 5: 4, 6: -7, 7: -16, 8: 16, 9: -11, 10: 11, 11: -9, 12: 9] {
                state[Param(id: ID.channelPan + bus, index: input)] = pan
            }
        }
        for (output, mix) in zip(Mixer.outputs, [0, 0, 1, 1, 2, 2, 0, 0, 0, 1, 1]) { state[output.param] = mix }
        for (line, level) in [96, 92, 88, 88, 96].enumerated() { state[Param(id: ID.mainLevel + line)] = level }
        state[Param(id: ID.sampleRateCode)] = 1
        state[Param(id: ID.streaming)] = 1
        for input in [0, 1] {
            state[Param(id: ID.insertType, index: input)] = Insert.channelStrip.rawValue
            state[Param(id: ID.insertOn, index: input)] = 1
            state[Param(id: ID.insertPatch, index: input)] = input + 1
        }
        state[Param(id: ID.channelHighPass, index: 0)] = 1
        return state
    }()

    /// Drifting harmonics over a soft slope, different for every channel.
    private static func play(into live: Live) {
        let channels = Live.playbackOffset + 2 * Mixer.buses
        for column in 0..<Live.columns {
            let time = Double(column)
            let spectra = (0..<channels).map { channel -> [UInt8] in
                let seed = Double(channel * 37 % 11), beat = pow(abs(sin(time / (5 + seed) + seed)), 3)
                return (0..<Live.bands).map { band in
                    let height = Double(band) / Double(Live.bands)
                    let harmonic = pow(abs(sin(height * (9 + seed) + sin(time / 14 + seed))), 6)
                    let value = (0.25 + 0.75 * harmonic) * (0.45 + 0.55 * beat) * (1 - height * 0.75)
                    return UInt8(min(max(value * 235, 0), 255))
                }
            }
            live.push(columns: spectra, peaks: (0..<channels).map { Float(-9 - $0 * 5 % 17) })
        }
        live.setLevels((0..<64).map { Float(-7 - ($0 * 11) % 23) })
    }

    private func draw(_ name: String, size: NSSize, prefer: [String: Any] = [:], @ViewBuilder _ content: (Mixer) -> some View) throws {
        let suite = FileManager.default.temporaryDirectory.appending(path: "urmix.render.\(UUID().uuidString)").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: suite + ".plist")
        }
        for (key, value) in prefer { defaults.set(value, forKey: key) }
        defaults.set(Dictionary(uniqueKeysWithValues: Self.names.enumerated().map { ("input\($0)", $1) }), forKey: "names")
        let live = Live(), link = FakeLink()
        let mixer = Mixer(live: live, link: link, defaults: defaults)
        link.connect()
        link.report(Self.session)
        mixer.finishSettling()
        let snapshots = Snapshots(mixer: mixer, defaults: defaults)
        snapshots.save(name: "Tracking")
        Self.play(into: live)
        let view = content(mixer).environment(mixer).environment(live).environment(snapshots)
            .environment(MidiControl(mixer: mixer, defaults: defaults, listens: false))
            .environment(Profiles(mixer: mixer, defaults: defaults)).defaultAppStorage(defaults)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        // Twice the points, whatever display this runs on.
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let folder = try #require(ProcessInfo.processInfo.environment["URMIX_RENDER"])
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(filePath: folder).appending(path: name + ".png"))
        window.contentView = nil
    }

    /// The mixer window put together from its parts: the window itself would take over the volume keys.
    private var window: some View {
        VStack(alignment: .leading, spacing: 12) {
            MixerToolbar(keysAllowed: .constant(true))
            MixerPage().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.top, 16).background(Theme.backdrop)
    }

    @Test func mixer() throws {
        try draw("mixer", size: NSSize(width: 1500, height: 900)) { _ in window }
    }

    @Test func solo() throws {
        try draw("solo", size: NSSize(width: 1500, height: 900)) { mixer in
            window.onAppear {
                mixer.toggleSolo(Param(id: ID.channelOn), bus: 0)
                mixer.toggle(Param(id: ID.outputDim))
            }
        }
    }

    @Test func flat() throws {
        try draw("flat", size: NSSize(width: 1200, height: 900), prefer: ["horizontal": true]) { _ in window }
    }

    @Test func matrix() throws {
        try draw("matrix", size: NSSize(width: 460, height: 850)) { _ in MatrixView() }
    }

    @Test func menu() throws {
        try draw("menu", size: NSSize(width: 400, height: 88)) { _ in
            MenuPanel().frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.backdrop)
        }
    }
}
