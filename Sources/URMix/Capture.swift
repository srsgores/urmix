import Accelerate
import CoreAudio
import Foundation

/// Captures the interface's inputs and everything the computer plays to it, and turns both into spectra.
final class Capture {
    private static let size = 1024
    private static let hop = 4096

    private let live: Live
    private let queue = DispatchQueue(label: "urmix.capture")
    private let control = DispatchQueue(label: "urmix.capture.control")

    // Touched only on `control`.
    private var isWanted = false
    private var retry: DispatchWorkItem?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var rate = 48000.0
    private var hasRateListener = false
    /// A plain C function, not a block: Swift wraps a closure anew for every call, so CoreAudio could never find it to remove it.
    private static let rateListener: AudioObjectPropertyListenerProc = { _, _, _, context in
        guard let context else { return noErr }
        let capture = Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue()
        capture.control.async { capture.rateChanged() }
        return noErr
    }
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?

    private let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Capture.size, isHalfWindow: false)

    // Touched only on `queue`, where audio arrives.
    private var bandRanges: [Range<Int>] = []
    private var rings: [[Float]] = []
    private var writeIndex = 0
    private var sinceAnalysis = 0

    init(live: Live) {
        self.live = live
    }

    deinit {
        destroy()
        vDSP_destroy_fftsetup(setup)
    }

    private static func inputChannels(_ device: AudioDeviceID) -> Int {
        var address = AudioDevice.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { list.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, list) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Runs only while someone is looking: no analysis, and no microphone indicator, in the background.
    /// Off the main thread because the first start waits on the system permission prompt.
    func setRunning(_ running: Bool) {
        control.async { [self] in
            isWanted = running
            if running {
                start()
            } else {
                retry?.cancel()
                guard let ioProc else { return }
                AudioDeviceStop(aggregate, ioProc)
                forget()
            }
        }
    }

    /// The capture belongs to one plugged-in device: drop it when that goes, build a new one when it returns.
    func deviceChanged(isConnected: Bool) {
        control.async { [self] in
            if !isConnected { stop() } else if ioProc == nil { start() }
        }
    }

    /// Sets up if need be and runs. The audio device can appear a moment after the MIDI port, so failures are tried again.
    private func start(attempts: Int = 10) {
        retry?.cancel()
        guard isWanted else { return }
        if ioProc != nil || setUp(), let ioProc, AudioDeviceStart(aggregate, ioProc) == noErr { return }
        destroy()
        guard attempts > 1 else { return }
        let work = DispatchWorkItem { [weak self] in self?.start(attempts: attempts - 1) }
        retry = work
        control.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// A new sample rate moves every band and can change the channel count: build everything again.
    private func rateChanged() {
        guard ioProc != nil, AudioDevice.number(device, kAudioDevicePropertyNominalSampleRate) != rate else { return }
        stop()
        start()
    }

    /// Whatever this made before failing is cleaned up by `destroy`.
    private func setUp() -> Bool {
        guard let device = AudioDevice.interface(), let uid = AudioDevice.string(device, kAudioDevicePropertyDeviceUID) else { return false }
        // Listen before reading the rate, so no change slips between the two.
        var rateAddress = AudioDevice.address(kAudioDevicePropertyNominalSampleRate)
        self.device = device
        hasRateListener = AudioObjectAddPropertyListener(device, &rateAddress, Self.rateListener, Unmanaged.passUnretained(self).toOpaque()) == noErr
        rate = AudioDevice.number(device, kAudioDevicePropertyNominalSampleRate) ?? 48000
        let inputs = Self.inputChannels(device)
        DispatchQueue.main.async { Live.playbackOffset = inputs }

        // Passive tap on everything any app plays to the interface.
        let description = CATapDescription(excludingProcesses: [], deviceUID: uid, stream: 0)
        description.name = "URMix"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        let hasTap = AudioHardwareCreateProcessTap(description, &tap) == noErr

        var settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "URMix Capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
        ]
        if hasTap {
            settings[kAudioAggregateDeviceTapAutoStartKey] = true
            settings[kAudioAggregateDeviceTapListKey] = [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
        }
        guard AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate) == noErr else { return false }
        // Big buffers: a picture needs no low latency, and every wake-up costs.
        var bufferFrames = UInt32(Self.size)
        var bufferAddress = AudioDevice.address(kAudioDevicePropertyBufferFrameSize)
        AudioObjectSetPropertyData(aggregate, &bufferAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &bufferFrames)

        let binWidth = rate / Double(Self.size)
        let edges = (0...Live.bands).map { 40 * pow(20000 / 40, Double($0) / Double(Live.bands)) / binWidth }
        let ranges = (0..<Live.bands).map { band in
            let lower = min(Int(edges[band]), Self.size / 2 - 1)
            return lower..<min(max(lower + 1, Int(edges[band + 1])), Self.size / 2)
        }
        queue.sync { bandRanges = ranges }

        return AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, queue) { [weak self] _, input, _, output, _ in
            // We never play anything: hand back silence.
            for buffer in UnsafeMutableAudioBufferListPointer(output) { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
            self?.consume(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        } == noErr
    }

    /// Takes everything down, back to how it was before `setUp`.
    private func stop() {
        retry?.cancel()
        let wasSetUp = ioProc != nil
        destroy()
        if wasSetUp { forget() }
    }

    private func destroy() {
        if let ioProc {
            AudioDeviceStop(aggregate, ioProc)
            AudioDeviceDestroyIOProcID(aggregate, ioProc)
        }
        if hasRateListener {
            var address = AudioDevice.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListener(device, &address, Self.rateListener, Unmanaged.passUnretained(self).toOpaque())
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        ioProc = nil
        hasRateListener = false
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        device = AudioObjectID(kAudioObjectUnknown)
    }

    /// Drops the sound still held here and on screen, which would otherwise stand still and read as a level.
    private func forget() {
        // Also waits out a buffer being worked on, so its picture cannot arrive after the clearing.
        queue.sync {
            rings = []
            writeIndex = 0
            sinceAnalysis = 0
        }
        DispatchQueue.main.async { [live] in live.clear() }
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
