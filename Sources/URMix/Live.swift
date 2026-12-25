import CoreGraphics
import Foundation
import Observation

/// Where a strip's meter gets its level (device meter slots) and its spectrogram (captured audio channels).
struct MeterSource: Equatable {
    var slots: [Int] = []
    var audio: [Int] = []

    static let none = MeterSource()

    static func input(_ input: Int) -> MeterSource {
        MeterSource(slots: [input], audio: [input])
    }

    // urmix: assumes computer outputs 1/2, 3/4, ... feed mixes 1, 2, ... in order.
    @MainActor static func computer(bus: Int) -> MeterSource {
        MeterSource(audio: [Live.playbackOffset + 2 * bus, Live.playbackOffset + 2 * bus + 1])
    }

    /// Device meter block: four slots per mix starting at 48.
    @MainActor static func bus(_ bus: Int) -> MeterSource {
        MeterSource(slots: Array((48 + 4 * bus)..<(52 + 4 * bus)), audio: computer(bus: bus).audio)
    }

    @MainActor static func busSide(_ bus: Int, side: Int) -> MeterSource {
        MeterSource(slots: [48 + 4 * bus + side, 50 + 4 * bus + side], audio: [Live.playbackOffset + 2 * bus + side])
    }
}

/// Fast-changing display data, kept apart from the mixer so meters redraw without touching faders.
@MainActor @Observable
final class Live {
    nonisolated static let bands = 40
    nonisolated static let columns = 72
    /// Captured channels: interface inputs first, then computer playback.
    static var playbackOffset = 18
    nonisolated static let floor: Float = -96

    /// Posted on the main thread whenever levels or spectra move.
    static let changed = Notification.Name("urmix.live.changed")

    @ObservationIgnored private var levels: [Float] = []
    /// Frames have arrived that nothing has drawn yet.
    @ObservationIgnored private var hasUndrawnLevels = false
    @ObservationIgnored private var lastLevels = Date.distantPast
    @ObservationIgnored private var peaks: [Float] = []
    @ObservationIgnored private var history: [[UInt8]] = []

    /// Nothing is known at all, as opposed to silence.
    var isEmpty: Bool { levels.isEmpty && peaks.isEmpty }

    func setLevels(_ levels: [Float]) {
        // Frames between two redraws are merged, so a short peak or clip is never skipped. 100 and up means no reading.
        if hasUndrawnLevels, self.levels.count == levels.count {
            self.levels = zip(self.levels, levels).map { $0 < 100 && $1 < 100 ? max($0, $1) : $1 }
        } else {
            self.levels = levels
        }
        hasUndrawnLevels = true
        // Redrawing costs far more than receiving: twelve pictures a second reads as live.
        let now = Date()
        guard now.timeIntervalSince(lastLevels) > 0.08 else { return }
        lastLevels = now
        hasUndrawnLevels = false
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    /// Forgets everything shown, for when the device goes away.
    func clear() {
        levels = []
        peaks = []
        history = []
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func push(columns: [[UInt8]], peaks: [Float]) {
        if history.count != columns.count {
            history = Array(repeating: Array(repeating: 0, count: Self.bands * Self.columns), count: columns.count)
        }
        for channel in columns.indices {
            history[channel].removeFirst(Self.bands)
            history[channel].append(contentsOf: columns[channel])
        }
        self.peaks = peaks
        // Meter frames normally drive redraws; without them the spectrogram must not stall.
        if Date().timeIntervalSince(lastLevels) > 0.5 { NotificationCenter.default.post(name: Self.changed, object: self) }
    }

    /// Level in decibels, preferring the device's own (post-fader) meters.
    func level(_ source: MeterSource) -> Float {
        let metered = source.slots.compactMap { $0 < levels.count && levels[$0] < 100 ? levels[$0] : nil }
        if let loudest = metered.max() { return loudest }
        return source.audio.compactMap { $0 < peaks.count ? peaks[$0] : nil }.max() ?? Self.floor
    }

    func hasAudio(_ source: MeterSource) -> Bool {
        source.audio.contains { $0 < history.count }
    }

    /// Scrolling spectrogram: time runs left to right, frequency bottom to top.
    func image(_ source: MeterSource) -> CGImage? {
        let channels = source.audio.filter { $0 < history.count }
        guard !channels.isEmpty else { return nil }
        var loudest = history[channels[0]]
        for channel in channels.dropFirst() {
            let other = history[channel]
            for index in loudest.indices where other[index] > loudest[index] { loudest[index] = other[index] }
        }
        var pixels = [UInt8](repeating: 0, count: Self.bands * Self.columns * 4)
        for column in 0..<Self.columns {
            for band in 0..<Self.bands {
                let intensity = loudest[column * Self.bands + band]
                let pixel = ((Self.bands - 1 - band) * Self.columns + column) * 4
                let color = Self.palette[Int(intensity)]
                pixels[pixel] = color.0
                pixels[pixel + 1] = color.1
                pixels[pixel + 2] = color.2
                pixels[pixel + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: Self.columns, height: Self.bands, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Self.columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Black → umber → amber → gold → cream, to sit with the rest of the dark interface.
    private static let palette: [(UInt8, UInt8, UInt8)] = {
        let stops: [(Float, Float, Float)] = [(0, 0, 0), (0.17, 0.1, 0.04), (0.56, 0.36, 0.1), (0.93, 0.72, 0.33), (1, 0.96, 0.82)]
        return (0..<256).map { index in
            let position = Float(index) / 255 * Float(stops.count - 1)
            let lower = min(Int(position), stops.count - 2)
            let blend = position - Float(lower)
            func mix(_ from: Float, _ to: Float) -> UInt8 { UInt8((from + (to - from) * blend) * 255) }
            return (mix(stops[lower].0, stops[lower + 1].0), mix(stops[lower].1, stops[lower + 1].1), mix(stops[lower].2, stops[lower + 1].2))
        }
    }()
}
