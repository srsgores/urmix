import Foundation

/// Where things go: which outputs play which mix, and copying one mix onto another.
extension Mixer {
    /// Every parameter the app shows, read on connecting and whenever the app comes forward.
    static let allParams: [Param] = {
        var params = outputParams + outputs.map(\.param)
        params += [ID.highPassFrequency, ID.streaming, ID.dawReverbOn, ID.dawReverbLevel, ID.sampleRateCode].map { Param(id: $0) }
        for line in 0..<lines {
            params += [ID.followsKnob, ID.followsMute, ID.followsDim].map { Param(id: $0, index: line) }
        }
        for stream in 0..<2 {
            params += (ID.duckerOn...ID.duckerSource + 2).map { Param(id: $0, index: stream) }
        }
        for bus in 0..<buses {
            params += [ID.busOn, ID.busLevel, ID.busBalance, ID.dawOn, ID.dawLevel, ID.dawBalance].map { Param(id: $0 + bus) }
            for stream in 0..<2 {
                params += [ID.streamOn, ID.streamLevel, ID.streamBalance].map { Param(id: $0 + bus, index: stream) }
            }
            for input in 0..<inputs {
                params += [ID.channelOn, ID.channelLevel, ID.channelPan].map { Param(id: $0 + bus, index: input) }
            }
        }
        for input in 0..<inputs {
            let perInput = [ID.channelPhase, ID.channelHighPass, ID.channelReverbOn, ID.channelReverbLevel, ID.stripDrive, ID.stripMorph]
                + Array(ID.insertPoint...ID.insertType + 1)
            params += perInput.map { Param(id: $0, index: input) }
        }
        return params
    }()

    /// Polled continuously: the levels and switches dspMixFx or the unit's buttons can change.
    static let outputParams = ([ID.outputDim, ID.outputMute] + Array(ID.mainLevel...ID.lineDim + 3))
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

    /// Every source feeding a mix, by its on/off parameter.
    static func sources(bus: Int) -> [Param] {
        (0..<inputs).map { Param(id: ID.channelOn + bus, index: $0) } + [Param(id: ID.dawOn + bus)]
            + (0..<2).map { Param(id: ID.streamOn + bus, index: $0) }
    }

    /// One undo step. Switches a solo is holding in the target change underneath it.
    func copyMix(from: Int, to: Int) {
        var levels: [Param: Int] = [:]
        func copy(_ bases: [Int], indices: Range<Int>) {
            for base in bases { for index in indices { levels[Param(id: base + to, index: index)] = lasting(Param(id: base + from, index: index)) } }
        }
        copy([ID.channelOn, ID.channelLevel, ID.channelPan], indices: 0..<Self.inputs)
        copy([ID.dawOn, ID.dawLevel, ID.dawBalance], indices: 0..<1)
        copy([ID.streamOn, ID.streamLevel, ID.streamBalance], indices: 0..<2)
        apply(levels, isUndoable: true)
    }

    /// The outputs a mix bus is patched to, e.g. "Main · Line 1".
    func destinations(bus: Int) -> String {
        var names = Self.outputs.filter { values[$0.param] == bus }.map(\.name)
        if patchedBus(ID.streaming) == bus { names.append("Computer") }
        return names.isEmpty ? "Spare" : names.joined(separator: " · ")
    }

    /// Compact column heading: the first output a mix feeds, and how many more.
    func shortTitle(_ bus: Int) -> String {
        let fed = Self.outputs.filter { values[$0.param] == bus }.map(\.name) + (patchedBus(ID.streaming) == bus ? ["Computer"] : [])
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
        (0..<Self.buses).first { bus in patchedBus(ID.streaming) != bus && !Self.outputs.contains { values[$0.param] == bus } }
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
}
