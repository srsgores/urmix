import SwiftUI

/// The whole mixer on one surface; filters decide which sections show.
struct MixerPage: View {
    @Environment(Mixer.self) private var mixer
    /// The output whose sends the source lanes show, by its routing parameter.
    @AppStorage("output") private var selectedOutput = 71
    @AppStorage("horizontal") private var isHorizontal = false
    @AppStorage("show.outputs") private var showOutputs = true
    @AppStorage("show.computer") private var showComputer = true
    @AppStorage("show.inputs") private var showInputs = true
    @AppStorage("show.surround") private var showSurround = false
    @State private var sourcesHeight: CGFloat = 0
    private let pairs = [("Front", ["L", "R"]), ("Centre · Sub", ["C", "LFE"]), ("Rear", ["Ls", "Rs"])]

    private func meter(patch: Int) -> MeterSource {
        mixer.patchedBus(patch).map(MeterSource.bus) ?? .none
    }

    /// The set of sends the selected output plays. Several outputs can play the same set.
    private var bus: Int {
        mixer.patchedBus(selectedOutput) ?? 0
    }

    private var inputs: [LaneModel] {
        (0..<Mixer.inputs).map { input in
            LaneModel(key: "input\(input)", name: "\(input + 1)", control: .param(Param(id: ID.channelLevel + bus, index: input)),
                      role: .source(bus: bus, .input(input)), meter: .input(input), pan: Param(id: ID.channelPan + bus, index: input),
                      mute: Param(id: ID.channelOn + bus, index: input), mutedWhen: 0)
        }
    }

    private var computer: [LaneModel] {
        let daw = LaneModel(key: "daw", name: "DAW", control: .param(Param(id: ID.dawLevel + bus)), role: .source(bus: bus, .daw),
                            tint: Theme.blue, meter: .computer(bus: bus), pan: Param(id: ID.dawBalance + bus), mute: Param(id: ID.dawOn + bus),
                            mutedWhen: 0)
        return [daw] + ["Music", "Voice"].enumerated().map { stream, name in
            LaneModel(key: "stream\(stream)", name: name, control: .param(Param(id: ID.streamLevel + bus, index: stream)),
                      role: .source(bus: bus, .stream(stream)), tint: Theme.blue,
                      pan: Param(id: ID.streamBalance + bus, index: stream), mute: Param(id: ID.streamOn + bus, index: stream),
                      mutedWhen: 0)
        }
    }

    /// Everything feeding the selected output, summed: one fader after all its sends.
    private var master: LaneModel {
        LaneModel(key: "total\(bus)", name: "Master", control: .param(Param(id: ID.busLevel + bus)), role: .master(bus: bus),
                  tint: Theme.mint, meter: .bus(bus), pan: Param(id: ID.busBalance + bus), mute: Param(id: ID.busOn + bus), mutedWhen: 0)
    }

    private var outputs: [LaneModel] {
        let loopback = LaneModel(key: "loopback", name: "Computer", control: nil, role: .loopback, symbol: "desktopcomputer.and.arrow.down",
                                 meter: .bus(Mixer.buses - 1))
        let main = LaneModel(key: "main", name: "Main", control: .master, role: .main, symbol: "hifispeaker.2", tint: Theme.gold,
                             meter: meter(patch: 71), mute: Param(id: ID.outputMute), dim: Param(id: ID.outputDim))
        let lines = (0..<Mixer.lines).map { line in
            LaneModel(key: "line\(line)", name: "Line \(line + 1)", control: .param(Param(id: ID.lineLevel + line)), role: .line(line),
                      symbol: "cable.connector", meter: meter(patch: 72 + line), mute: Param(id: ID.lineMute + line),
                      dim: Param(id: ID.lineDim + line))
        }
        let phones = (0..<2).map { phones in
            LaneModel(key: "phones\(phones)", name: "Phones \(phones + 1)", control: nil, role: .phones(phones), symbol: "headphones",
                      meter: meter(patch: 69 + phones))
        }
        return [main] + lines + phones + [loopback]
    }

    /// Top row: everything that can be sent to the selected output.
    @ViewBuilder private var sourceGroups: some View {
        if showComputer { LaneGroup(.computer, lanes: computer) }
        if showInputs { LaneGroup(.inputs, lanes: inputs) }
    }

    /// The master section, as at the right-hand end of a desk: every source above, summed, on one fader.
    private var masterSection: some View {
        let selected = outputs.first { $0.patch == selectedOutput }
        let name = mixer.name(selected?.key ?? "main", default: selected?.name ?? "Main")
        return LaneGroup(lanes: [master]) { Label("Master", systemImage: "sum") }
            .help("Everything Sent To \(name), Summed, Before Its Own Fader")
    }

    /// Bottom row: the physical outputs. Click one to see what feeds it.
    @ViewBuilder private var outputGroups: some View {
        if showOutputs { LaneGroup(.outputs, lanes: outputs) }
        if showSurround {
            ForEach(Array(pairs.enumerated()), id: \.offset) { pair, names in
                let lanes = (0..<2).map { side in
                    LaneModel(key: "trim\(pair * 2 + side)", name: names.1[side], control: .trim(pair * 2 + side), role: .trim,
                              meter: .busSide(mixer.surroundBuses[pair], side: side))
                }
                LaneGroup(lanes: lanes) {
                    HStack(spacing: 8) {
                        Label(names.0, systemImage: Filter.surround.symbol)
                        Menu(mixer.destinations(bus: mixer.surroundBuses[pair])) {
                            ForEach(0..<Mixer.buses, id: \.self) { bus in
                                Button(mixer.destinations(bus: bus)) { mixer.setSurroundBus(pair: pair, bus: bus) }
                            }
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("Speaker Output")
                    }
                }
            }
        }
    }

    var body: some View {
        let showsSources = showComputer || showInputs
        Group {
            if isHorizontal {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 22) {
                        if showsSources {
                            sourceGroups
                            masterSection
                        }
                        outputGroups
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 28)
                }
            } else {
                // Sources above with the master at their right-hand end, outputs below: signal runs along, then down.
                VStack(alignment: .leading, spacing: 18) {
                    if showsSources {
                        HStack(alignment: .top, spacing: 0) {
                            Row(contentHeight: $sourcesHeight) { sourceGroups }
                            // Matched to the lanes beside it, whatever room the scroll bar takes.
                            masterSection.frame(height: sourcesHeight > 0 ? sourcesHeight : nil).padding(.trailing, 20)
                        }
                    }
                    if showOutputs || showSurround { Row { outputGroups } }
                }
                .coordinateSpace(name: CableEnds.space)
                .overlayPreferenceValue(CableEnds.self) { Cable(ends: $0) }
            }
        }
        .labelStyle(.titleAndIcon).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.dim)
    }
}

/// One horizontally scrolling band of lane groups.
struct Row<Content: View>: View {
    /// Reports how tall the groups came out, for anything that must stand beside them.
    var contentHeight: Binding<CGFloat> = .constant(0)
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 22) { content }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight.wrappedValue = $0 }
                .padding(.horizontal, 20).padding(.bottom, 14)
        }
    }
}
