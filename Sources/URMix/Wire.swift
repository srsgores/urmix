import Foundation

/// One device parameter: an id from the UR816C table plus a channel index.
struct Param: Hashable, Codable {
    var id: Int
    var index: Int = 0
}

/// Parameter ids recovered from MemAPI_UR816C. Per-bus ids are `base + bus`.
enum ID {
    static let channelPhase = 2, channelHighPass = 3
    static let channelOn = 16, channelLevel = 21, channelPan = 26
    static let dawOn = 38, dawLevel = 43, dawBalance = 48
    static let busOn = 57, busLevel = 61, busBalance = 65
    /// Which mix each output plays.
    static let phonesSource = 69, mainSource = 71, lineSource = 72, digitalSource = 76
    static let mainLevel = 90, lineLevel = 91, lineMute = 96, lineDim = 101
    /// Per line out: whether it obeys the hardware output knob, mute switch and dim switch.
    static let followsKnob = 95, followsMute = 100, followsDim = 105
    /// The unit's own dim and mute switches.
    static let outputDim = 118, outputMute = 119
    static let channelReverbOn = 20, channelReverbLevel = 25, dawReverbOn = 42, dawReverbLevel = 47
    /// Two insert slots per input: slot ids are `base + slot`.
    static let insertPoint = 4, insertOn = 5, insertPatch = 7, insertType = 9
    static let stripDrive = 124, stripMorph = 134, ampType = 185, pitchFixOn = 301, sampleRateCode = 84
    static let highPassFrequency = 85
    /// Mix 4 doubles as the bus sent back to the computer.
    static let streaming = 381
    static let duckerOn = 345, duckerSource = 346
    static let streamOn = 276, streamLevel = 280, streamBalance = 284
}

/// Insert effects in the order dspMixFx lists them; the raw value is the device's type code.
enum Insert: Int, CaseIterable {
    case none, channelStrip, clean, crunch, lead, drive, pitchFix

    enum Kind { case none, strip, amp, pitch }

    var kind: Kind {
        switch self {
        case .none: .none
        case .channelStrip: .strip
        case .pitchFix: .pitch
        default: .amp
        }
    }

    var title: String {
        switch self {
        case .none: "No Effect"
        case .channelStrip: "Channel Strip"
        case .clean: "Clean Amp"
        case .crunch: "Crunch Amp"
        case .lead: "Lead Amp"
        case .drive: "Drive Amp"
        case .pitchFix: "Pitch Fix"
        }
    }
}

/// Yamaha SysEx framing used on the UR-C control port.
/// set: F0 43 10 3E 14 01 01 id(3) index(3) value(5) F7
/// get: F0 43 30 3E 14 01 01 id(3) index(3) F7   (device answers with a set message)
enum Wire {
    static let setHeader: [UInt8] = [0xF0, 0x43, 0x10, 0x3E, 0x14]
    static let getHeader: [UInt8] = [0xF0, 0x43, 0x30, 0x3E, 0x14]

    static func septets(_ value: UInt32, count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8((value >> (7 * UInt32($0))) & 0x7F) }
    }

    static func address(_ param: Param) -> [UInt8] {
        [1, 1] + septets(UInt32(param.id), count: 3) + septets(UInt32(param.index), count: 3)
    }

    static func get(_ param: Param) -> [UInt8] {
        getHeader + address(param) + [0xF7]
    }

    static func set(_ param: Param, _ value: Int) -> [UInt8] {
        setHeader + address(param) + septets(UInt32(bitPattern: Int32(value)), count: 5) + [0xF7]
    }

    static func parse(_ message: [UInt8]) -> (param: Param, value: Int)? {
        guard message.count == 19, Array(message[0..<5]) == setHeader, message[5] == 1 else { return nil }
        func number(_ range: Range<Int>) -> UInt64 {
            message[range].reduce(0) { ($0 << 7) | UInt64($1) }
        }
        let value = Int32(truncatingIfNeeded: number(13..<18))
        return (Param(id: Int(number(7..<10)), index: Int(number(10..<13))), Int(value))
    }

    static let startMeters: [UInt8] = getHeader + [0x02, 0x03, 0x32, 0x7F, 0xF7]
    /// "Active sense": without one every few seconds the device stops streaming meters.
    static let keepAlive: [UInt8] = setHeader + [0x00, 0x04, 0x00, 0xF7]

    /// Meter frame: F0 43 10 3E 14 02 03, then signed 14-bit tenths of a decibel per slot.
    static func isMeters(_ message: [UInt8]) -> Bool {
        message.count > 8 && message.starts(with: setHeader) && message[5] == 2
    }

    static func meters(_ message: [UInt8]) -> [Float] {
        stride(from: 7, to: message.count - 2, by: 2).map { offset in
            let raw = Int(message[offset]) << 7 | Int(message[offset + 1])
            return Float(raw >= 8192 ? raw - 16384 : raw) / 10
        }
    }

    /// Fader travel (0...1) for a level in decibels: the continuous inverse of `decibels`.
    static func position(decibels: Double) -> Double {
        let level: Double
        switch decibels {
        case ..<(-74): level = 0
        case ..<(-50): level = (decibels + 76) / 2
        case ..<(-20): level = decibels + 63
        case ..<(-10): level = 44 + (decibels + 19.5) * 2
        default: level = 64 + (decibels + 9.75) * 4
        }
        return min(max(level / 127, 0), 1)
    }

    static func range(_ id: Int) -> ClosedRange<Int> {
        ParamTable.ranges.indices.contains(id) ? ParamTable.ranges[id] : 0...1
    }

    /// Fader law from the device's own string table: 103 is unity, 127 is +6.
    static func decibels(_ value: Int) -> Double {
        switch value {
        case ...0: return -.infinity
        case 1...13: return -76 + 2 * Double(value)
        case 14...43: return -63 + Double(value)
        case 44...63: return -19.5 + 0.5 * Double(value - 44)
        default: return -9.75 + 0.25 * Double(min(value, 127) - 64)
        }
    }

    /// Where a line that sits `offset` decibels from Main belongs when Main is at `main`.
    static func follow(main: Int, offset: Double) -> Int {
        main <= 0 ? 0 : level(decibels: min(decibels(main) + offset, 6))
    }

    static func level(decibels target: Double) -> Int {
        guard target > -75 else { return 0 }
        return (1...127).min { abs(decibels($0) - target) < abs(decibels($1) - target) } ?? 0
    }
}

/// Cuts the device's byte stream into complete messages. A message that was cut short, or bytes that arrive
/// before the first start mark, are dropped rather than glued to the next message.
struct SysExStream {
    private var pending: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) -> [[UInt8]] {
        var messages: [[UInt8]] = []
        for byte in bytes {
            switch byte {
            case 0xF0: pending = [byte]
            case 0xF7:
                if !pending.isEmpty { messages.append(pending + [byte]) }
                pending = []
            // Clock and other real-time bytes may legally appear inside a message.
            case 0xF8...: continue
            case 0x80...: pending = []
            default: if !pending.isEmpty { pending.append(byte) }
            }
        }
        return messages
    }
}
