import SwiftUI

/// One cell of the send matrix: click to switch the send, drag sideways to set its level.
struct SendCell: View {
    let isOn: Param
    let level: Param
    /// What VoiceOver calls it.
    let name: String
    @Environment(Mixer.self) private var mixer
    @State private var drag = GearedDrag()

    var body: some View {
        let on = mixer.value(isOn) == 1
        let value = mixer.value(level)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.35))
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 5).fill(on ? Theme.gold.opacity(0.5) : Theme.faint.opacity(0.35))
                    .frame(width: geometry.size.width * CGFloat(value) / 127)
            }
            Text(readout(value)).font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(on ? Theme.text : Theme.dim).frame(maxWidth: .infinity)
        }
        .frame(width: 58, height: 20)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { mixer.set(level, drag.move(from: value, start: $0.startLocation, distance: $0.translation.width, perPoint: 1 / 1.5)) }
            .onEnded { _ in drag.end() })
        .onTapGesture { mixer.toggle(isOn) }
        .contextMenu {
            Button("Unity Gain") { mixer.set(level, 103) }
            Button("Silence") { mixer.set(level, 0) }
            Toggle("Send", isOn: Binding(get: { on }, set: { mixer.set(isOn, $0 ? 1 : 0) }))
        }
        .help("Click To Switch, Drag To Set Level")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("\(on ? "On" : "Off"), \(readout(value)) dB")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { mixer.toggle(isOn) }
        .adjustable { mixer.set(level, mixer.value(level) + $0 * 2) }
    }
}

/// Every source against every mix, then every mix against every physical output.
struct MatrixView: View {
    @Environment(Mixer.self) private var mixer
    private struct Row: Identifiable {
        let id: String
        let name: String
        /// On/off and level parameter for a bus.
        let send: (Int) -> (Param, Param)
        var reverb: (Param, Param)?
    }

    private var rows: [Row] {
        let inputs = (0..<Mixer.inputs).map { input in
            Row(id: "input\(input)", name: "\(input + 1)",
                send: { (Param(id: ID.channelOn + $0, index: input), Param(id: ID.channelLevel + $0, index: input)) },
                reverb: (Param(id: ID.channelReverbOn, index: input), Param(id: ID.channelReverbLevel, index: input)))
        }
        let daw = Row(id: "daw", name: "DAW", send: { (Param(id: ID.dawOn + $0), Param(id: ID.dawLevel + $0)) },
                      reverb: (Param(id: ID.dawReverbOn), Param(id: ID.dawReverbLevel)))
        let streams = ["Music", "Voice"].enumerated().map { stream, name in
            Row(id: "stream\(stream)", name: name,
                send: { (Param(id: ID.streamOn + $0, index: stream), Param(id: ID.streamLevel + $0, index: stream)) })
        }
        return inputs + [daw] + streams
    }

    /// The headings over the four mixes, with what can be done to a whole one.
    private var headings: some View {
        ForEach(0..<Mixer.buses, id: \.self) { bus in
            Text(mixer.shortTitle(bus)).lineLimit(1).frame(width: 58).contentShape(Rectangle())
                .contextMenu { CopySendsMenu(mix: bus).environment(mixer) }
                .help(mixer.destinations(bus: bus))
        }
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 5, verticalSpacing: 5) {
            GridRow {
                Label("Sends", systemImage: "arrow.right")
                headings
                Text("Reverb").frame(width: 58)
            }
            ForEach(rows) { row in
                let name = mixer.name(row.id, default: row.name)
                GridRow {
                    Text(name).foregroundStyle(Theme.text).lineLimit(1).frame(width: 76, alignment: .leading)
                    ForEach(0..<Mixer.buses, id: \.self) { bus in
                        let send = row.send(bus)
                        SendCell(isOn: send.0, level: send.1, name: "\(name) To \(mixer.shortTitle(bus))")
                    }
                    if let reverb = row.reverb { SendCell(isOn: reverb.0, level: reverb.1, name: "\(name) To Reverb") }
                }
            }
            Divider().padding(.vertical, 4)
            GridRow {
                Label("Routing", systemImage: "arrow.down")
                headings
                Text("Direct").frame(width: 58)
            }
            ForEach(Mixer.outputs, id: \.param) { output in
                let source = mixer.value(output.param)
                GridRow {
                    Text(output.name).foregroundStyle(Theme.text).frame(width: 76, alignment: .leading)
                    ForEach(0..<Mixer.buses, id: \.self) { bus in
                        Circle().fill(source == bus ? Theme.gold : Color.black.opacity(0.4))
                            .overlay { Circle().strokeBorder(source == bus ? Theme.gold : Theme.faint, lineWidth: 1) }
                            .frame(width: 10, height: 10)
                            .shadow(color: source == bus ? Theme.gold.opacity(0.6) : .clear, radius: 3)
                            .frame(width: 58, height: 20).contentShape(Rectangle())
                            .onTapGesture { mixer.set(output.param, bus) }
                            .accessibilityElement()
                            .accessibilityLabel("\(output.name) Plays Mix \(bus + 1)")
                            .accessibilityValue(source == bus ? "On" : "Off")
                            .accessibilityAddTraits(source == bus ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { mixer.set(output.param, bus) }
                    }
                    // Sources beyond the four mixes are shown, not set: their meaning is not mapped yet.
                    Circle().fill(source >= Mixer.buses ? Theme.mint : .clear).frame(width: 8, height: 8).frame(width: 58, height: 20)
                        .accessibilityElement()
                        .accessibilityLabel("\(output.name) Plays A Direct Source")
                        .accessibilityHidden(source < Mixer.buses)
                }
            }
        }
        .padding(14)
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) { grid }
            .labelStyle(.titleAndIcon).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.dim)
            .padding(.top, 28)
            .frame(minWidth: 460, minHeight: 360)
            .background(Theme.backdrop)
            .ignoresSafeArea()
            .preferredColorScheme(.dark)
            .onAppear { mixer.refresh() }
    }
}
