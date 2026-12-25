import Accelerate
import CoreAudio
import Foundation
import Observation

/// Where a strip's meter gets its level (device meter slots) and its spectrogram (captured audio channels).
struct MeterSource {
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
    @ObservationIgnored private var lastLevels = Date.distantPast
    @ObservationIgnored private var peaks: [Float] = []
    @ObservationIgnored private var history: [[UInt8]] = []

    func setLevels(_ levels: [Float]) {
        self.levels = levels
        // Redrawing costs far more than receiving: twelve pictures a second reads as live.
        let now = Date()
        guard now.timeIntervalSince(lastLevels) > 0.08 else { return }
        lastLevels = now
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

/// Captures the interface's inputs and everything the computer plays to it, and turns both into spectra.
final class Capture {
    private static let size = 1024
    private static let hop = 4096

    private let live: Live
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "urmix.capture")
    private let control = DispatchQueue(label: "urmix.capture.control")
    private let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Capture.size, isHalfWindow: false)
    private var bandRanges: [Range<Int>] = []
    private var rings: [[Float]] = []
    private var writeIndex = 0
    private var sinceAnalysis = 0

    init(live: Live) {
        self.live = live
    }

    deinit {
        stop()
    }

    private static func property<Value>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: inout Value) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }

    private static func interface() -> (uid: String, inputs: Int, rate: Double)? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices)
        for device in devices {
            var name: Unmanaged<CFString>?
            var uid: Unmanaged<CFString>?
            guard property(device, kAudioObjectPropertyName, &name), property(device, kAudioDevicePropertyDeviceUID, &uid),
                  let deviceName = name?.takeRetainedValue() as String?, deviceName.contains("UR816C DAW"),
                  let deviceUID = uid?.takeRetainedValue() as String? else { continue }
            var rate: Double = 48000
            _ = property(device, kAudioDevicePropertyNominalSampleRate, &rate)
            address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size)
            let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
            defer { list.deallocate() }
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, list)
            let buffers = UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
            return (deviceUID, buffers.reduce(0) { $0 + Int($1.mNumberChannels) }, rate)
        }
        return nil
    }

    /// Runs only while someone is looking: no analysis, and no microphone indicator, in the background.
    /// Off the main thread because the first start waits on the system permission prompt.
    func setRunning(_ running: Bool) {
        control.async { [self] in
            if running, ioProc == nil { setUp() }
            guard let ioProc else { return }
            if running { AudioDeviceStart(aggregate, ioProc) } else { AudioDeviceStop(aggregate, ioProc) }
        }
    }

    private func setUp() {
        guard let interface = Self.interface() else { return }
        let inputs = interface.inputs
        DispatchQueue.main.async { Live.playbackOffset = inputs }

        // Passive tap on everything any app plays to the interface.
        let description = CATapDescription(excludingProcesses: [], deviceUID: interface.uid, stream: 0)
        description.name = "URMix"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        let hasTap = AudioHardwareCreateProcessTap(description, &tap) == noErr

        var settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "URMix Capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: interface.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: interface.uid]],
        ]
        if hasTap {
            settings[kAudioAggregateDeviceTapAutoStartKey] = true
            settings[kAudioAggregateDeviceTapListKey] = [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
        }
        guard AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate) == noErr else { return }
        // Big buffers: a picture needs no low latency, and every wake-up costs.
        var bufferFrames = UInt32(Self.size)
        var bufferAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                                       mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(aggregate, &bufferAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &bufferFrames)

        let binWidth = interface.rate / Double(Self.size)
        let edges = (0...Live.bands).map { 40 * pow(20000 / 40, Double($0) / Double(Live.bands)) / binWidth }
        bandRanges = (0..<Live.bands).map { band in
            let lower = min(Int(edges[band]), Self.size / 2 - 1)
            return lower..<min(max(lower + 1, Int(edges[band + 1])), Self.size / 2)
        }

        AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, queue) { [weak self] _, input, _, output, _ in
            // We never play anything: hand back silence.
            for buffer in UnsafeMutableAudioBufferListPointer(output) { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
            self?.consume(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        }
    }

    func stop() {
        if let ioProc {
            AudioDeviceStop(aggregate, ioProc)
            AudioDeviceDestroyIOProcID(aggregate, ioProc)
        }
        ioProc = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    private func consume(_ buffers: UnsafeMutableAudioBufferListPointer) {
        let channelCount = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard channelCount > 0, let first = buffers.first, first.mNumberChannels > 0 else { return }
        if rings.count != channelCount { rings = Array(repeating: Array(repeating: 0, count: Self.size), count: channelCount) }
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / Int(first.mNumberChannels)
        var channel = 0
        // Only the last window before each analysis is ever read; skip copying the rest.
        let isNeeded = sinceAnalysis + frames > Self.hop - Self.size
        for buffer in buffers where isNeeded {
            let stride = Int(buffer.mNumberChannels)
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { channel += stride; continue }
            let available = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / max(stride, 1))
            for offset in 0..<stride {
                let start = writeIndex
                rings[channel].withUnsafeMutableBufferPointer { ring in
                    for frame in 0..<available {
                        ring[(start + frame) & (Self.size - 1)] = samples[frame * stride + offset]
                    }
                }
                channel += 1
            }
        }
        writeIndex = (writeIndex + frames) % Self.size
        sinceAnalysis += frames
        guard sinceAnalysis >= Self.hop else { return }
        sinceAnalysis = 0
        analyse()
    }

    private func analyse() {
        let half = Self.size / 2
        var columns: [[UInt8]] = []
        var peaks: [Float] = []
        var real = [Float](repeating: 0, count: half), imaginary = [Float](repeating: 0, count: half)
        var magnitudes = [Float](repeating: 0, count: half)
        for ring in rings {
            // Unroll the ring so the newest sample is last.
            let ordered = Array(ring[writeIndex...] + ring[..<writeIndex])
            peaks.append(max(20 * log10(vDSP.maximumMagnitude(ordered) + 1e-9), Live.floor))
            let windowed = vDSP.multiply(ordered, window)
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    windowed.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half)) }
                    vDSP_fft_zrip(setup, &split, 1, 10, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(half))
                }
            }
            columns.append(bandRanges.map { range in
                // Sine amplitude from a Hann-windowed, vDSP-scaled bin: 2 * sqrt(power) / size.
                let amplitude = 2 * sqrt(magnitudes[range].max() ?? 0) / Float(Self.size)
                let decibels = 20 * log10(amplitude + 1e-9)
                return UInt8(min(max((decibels - Live.floor) / -Live.floor, 0), 1) * 255)
            })
        }
        DispatchQueue.main.async { self.live.push(columns: columns, peaks: peaks) }
    }
}
