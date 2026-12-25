import SwiftUI

/// Everything one lane can show; the lane, its menu and its detail panel are all built from this.
struct LaneModel: Identifiable {
    let key: String
    let name: String
    /// The level fader. Phones have none: their level is the knob on the unit.
    let control: Control?
    let role: Role
    var symbol: String?
    var tint = Theme.text
    var meter = MeterSource.none
    var pan: Param?
    var mute: Param?
    /// The stored value that means muted: "on" switches are muted at zero.
    var mutedWhen = 1
    var dim: Param?

    /// What the lane stands for, which decides its switches and menu entries.
    enum Role {
        case main
        /// A line out, which can follow Main.
        case line(Int)
        case phones(Int)
        /// The feed back into the computer's recording input.
        case loopback
        case master(bus: Int)
        /// Something feeding a mix, which can be soloed within it.
        case source(bus: Int, Source)
        case trim
    }

    enum Source: Equatable {
        case input(Int), daw, stream(Int)
    }

    var id: String { key }
    var isMain: Bool { if case .main = role { true } else { false } }
    var line: Int? { if case .line(let line) = role { line } else { nil } }
    var mix: Int? { if case .master(let bus) = role { bus } else { nil } }
    var soloBus: Int? { if case .source(let bus, _) = role { bus } else { nil } }
    var source: Source? { if case .source(_, let source) = role { source } else { nil } }
    var input: Int? { if case .input(let input) = source { input } else { nil } }
    /// For a source: its switch and level into each of the device's four sets of sends.
    var sends: [(isOn: Param, level: Param)] {
        (0..<Mixer.buses).compactMap { bus in
            switch source {
            case .input(let input): (Param(id: URMix.ID.channelOn + bus, index: input), Param(id: URMix.ID.channelLevel + bus, index: input))
            case .daw: (Param(id: URMix.ID.dawOn + bus), Param(id: URMix.ID.dawLevel + bus))
            case .stream(let stream): (Param(id: URMix.ID.streamOn + bus, index: stream), Param(id: URMix.ID.streamLevel + bus, index: stream))
            case nil: nil
            }
        }
    }

    /// The reverb send switch and level, where the device has one.
    var reverb: (isOn: Param, level: Param)? {
        switch source {
        // `ID` alone would mean this type's own identifier here.
        case .input(let input): (Param(id: URMix.ID.channelReverbOn, index: input), Param(id: URMix.ID.channelReverbLevel, index: input))
        case .daw: (Param(id: URMix.ID.dawReverbOn), Param(id: URMix.ID.dawReverbLevel))
        default: nil
        }
    }
    /// The routing parameter of an output.
    var patch: Int? {
        switch role {
        case .main: 71
        case .line(let line): 72 + line
        case .phones(let phones): 69 + phones
        case .loopback: URMix.ID.streaming
        default: nil
        }
    }

    var isLoopback: Bool { if case .loopback = role { true } else { false } }
}
