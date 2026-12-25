import SwiftUI

/// Lane title: double-click or use the menu to rename, clear it to restore the original.
struct NameField: View {
    let key: String
    let fallback: String
    @Binding var isEditing: Bool
    @Environment(Mixer.self) private var mixer
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing {
            TextField(fallback, text: $draft)
                .textFieldStyle(.plain).font(.system(size: 11, weight: .medium)).multilineTextAlignment(.center)
                .focused($isFocused)
                .onSubmit { commit() }
                .onChange(of: isFocused) { _, focused in if !focused { commit() } }
                .onExitCommand { isEditing = false }
                .onAppear {
                    draft = mixer.name(key, default: fallback)
                    isFocused = true
                }
        } else {
            Text(mixer.name(key, default: fallback)).font(.system(size: 11, weight: .medium)).kerning(0.8)
                .foregroundStyle(Theme.text).lineLimit(1)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { isEditing = true }
                .help("Double-Click To Rename")
        }
    }

    private func commit() {
        guard isEditing else { return }
        mixer.rename(key, to: draft)
        isEditing = false
    }
}

/// Types a level exactly: Return sets it, Escape leaves it alone, and anything that is not a level is ignored.
private struct LevelEntry: View {
    let control: Control
    @Binding var isPresented: Bool
    @Environment(Mixer.self) private var mixer
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("Level", text: $draft)
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64)
                .focused($isFocused)
                .onSubmit {
                    // Above the top of the fader is refused, not clamped: "60" meant as "-60" must not turn the speakers right up.
                    guard let decibels = parseDecibels(draft), decibels <= 6 else { return }
                    mixer.put(control, Wire.level(decibels: decibels))
                    isPresented = false
                }
                .onExitCommand { isPresented = false }
            Text("dB").foregroundStyle(Theme.dim)
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(12)
        .preferredColorScheme(.dark)
        .onAppear {
            draft = readout(mixer.get(control))
            isFocused = true
        }
    }
}

/// The other mixes one mix can be copied onto, for the master lane and the matrix headings.
struct CopySendsMenu: View {
    let mix: Int
    @Environment(Mixer.self) private var mixer

    var body: some View {
        Menu("Copy These Sends To") {
            ForEach(0..<Mixer.buses, id: \.self) { other in
                if other != mix {
                    Button(mixer.destinations(bus: other)) { mixer.copyMix(from: mix, to: other) }
                }
            }
        }
    }
}

struct Lane: View {
    let model: LaneModel
    @Environment(Mixer.self) private var mixer
    @Environment(MidiControl.self) private var midi
    @AppStorage("horizontal") private var isHorizontal = false
    /// The output whose sends the source lanes show, by its routing parameter.
    @AppStorage("output") private var selectedOutput = 71
    @State private var isRenaming = false
    @State private var isShowingDetail = false
    @State private var isSettingLevel = false
    @State private var widthAtDragStart: Double?

    private static let defaultWidth = 106.0

    private var isFollowing: Bool {
        model.line.map(mixer.linkedLines.contains) == true
    }

    /// Lit when the source has processing or a reverb send switched in.
    private var hasProcessing: Bool {
        if let reverb = model.reverb, mixer.value(reverb.isOn) == 1, mixer.value(reverb.level) > 0 { return true }
        if let input = model.input, mixer.insert(input: input) != nil { return true }
        if case .stream(let stream) = model.source { return mixer.value(Param(id: ID.duckerOn, index: stream)) == 1 }
        return false
    }

    private var isSelected: Bool {
        model.patch == selectedOutput
    }

    /// Outputs playing the same sends as the selected one light up with it: they cannot differ.
    private var sharesSelection: Bool {
        guard let patch = model.patch, let bus = mixer.patchedBus(patch) else { return false }
        return bus == mixer.patchedBus(selectedOutput)
    }

    /// A fader where the device has a level to set, otherwise just the meter.
    @ViewBuilder private func level(_ tint: Color) -> some View {
        if let control = model.control {
            Fader(control: control, tint: tint, meter: model.meter, name: mixer.name(model.key, default: model.name))
                .popover(isPresented: $isSettingLevel) { LevelEntry(control: control, isPresented: $isSettingLevel).environment(mixer) }
        } else if isHorizontal {
            Meter(source: model.meter, isHorizontal: true).frame(height: 8).frame(maxWidth: .infinity).padding(.horizontal, 9)
        } else {
            // No fader to draw, so the lane becomes a proper meter: wider, with the same scale as its neighbours.
            HStack(spacing: 6) {
                GeometryReader { geometry in
                    let travel = max(geometry.size.height - 18, 1)
                    ForEach(Fader.marks, id: \.label) { mark in
                        let rise = 9 + travel * Wire.position(decibels: mark.decibels)
                        HStack(spacing: 3) {
                            Text(mark.label).font(.system(size: 8, weight: .light).monospacedDigit()).frame(width: 20, alignment: .trailing)
                            Rectangle().frame(width: mark.decibels == 0 ? 6 : 3, height: 1)
                        }
                        .foregroundStyle(mark.decibels == 0 ? Theme.dim : Theme.faint)
                        .position(x: 15, y: geometry.size.height - rise)
                    }
                }
                .frame(width: 30)
                Meter(source: model.meter).frame(width: 22).padding(.vertical, 9)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var body: some View {
        let tint = isFollowing ? Theme.gold : model.tint
        let name = HStack(spacing: 5) {
            if let symbol = model.symbol {
                Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(isSelected ? Theme.mint : Theme.dim)
            }
            NameField(key: model.key, fallback: model.name, isEditing: $isRenaming)
        }
        Group {
            if isHorizontal {
                HStack(spacing: 12) {
                    if model.isMain || model.line != nil { rail }
                    VStack(alignment: .leading, spacing: 4) {
                        name
                        status
                    }
                    .frame(width: 96, alignment: .leading)
                    buttons.frame(width: 84, alignment: .leading)
                    if let pan = model.pan { Dial(param: pan) }
                    level(tint)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            } else {
                // Laid out like a channel strip on a desk: pan, switches, fader, and the name on a scribble strip.
                VStack(spacing: 7) {
                    status
                    if let pan = model.pan { Dial(param: pan) }
                    if model.mute != nil || model.dim != nil || model.source != nil || model.patch != nil { buttons.frame(height: 20) }
                    level(tint)
                    name.padding(.horizontal, 4).frame(maxWidth: .infinity).frame(height: 22)
                        .background {
                            RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.4))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(isSelected ? Theme.mint.opacity(0.8) : .white.opacity(0.06), lineWidth: 1)
                                }
                        }
                }
                .padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 10)
                .opacity(model.isLoopback && mixer.patchedBus(ID.streaming) == nil ? 0.45 : 1)
                .frame(width: mixer.widths[model.key] ?? Self.defaultWidth)
                // The wire sits in the top padding, so linked lanes keep the same fader scale as the rest.
                .overlay(alignment: .top) { if model.isMain || model.line != nil { rail.padding(.top, 2) } }
                .overlay(alignment: .trailing) { resizeHandle }
            }
        }
        .background { if sharesSelection { Color.white.opacity(isSelected ? 0.055 : 0.025) } }
        .overlay(alignment: .leading) {
            if sharesSelection, isHorizontal { Rectangle().fill(Theme.mint.opacity(isSelected ? 0.9 : 0.3)).frame(width: 2) }
        }
        // Where the cable from the master section should start or land.
        .background {
            if model.patch != nil || model.mix != nil {
                GeometryReader { geometry in
                    Color.clear.preference(key: CableEnds.self, value: [
                        CableEnd(isMaster: model.mix != nil, isLive: model.mix != nil || sharesSelection,
                                 frame: geometry.frame(in: .named(CableEnds.space))),
                    ])
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if let patch = model.patch { selectedOutput = patch } }
        .contextMenu { menu }
        // Groups the lane's switches under its name, so VoiceOver can tell one Mute from the next.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mixer.name(model.key, default: model.name))
    }

    /// One line under the name saying what the lane is doing right now, with its live level on the right.
    private var status: some View {
        ZStack {
            if model.patch != nil {
                // Outputs, lying flat: which one the sources belong to. Upright, the drawn cable shows this.
                if isHorizontal {
                    Text(isSelected ? "Sends Shown" : sharesSelection ? "Same Sends" : "")
                        .foregroundStyle(Theme.mint.opacity(isSelected ? 1 : 0.65))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if !model.sends.isEmpty {
                // Sources: a small lamp tray, one lamp per set of sends, lit where this source is heard.
                let heard = model.sends.map { mixer.value($0.isOn) == 1 && mixer.value($0.level) > 0 }
                let shown = mixer.patchedBus(selectedOutput) ?? 0
                HStack(spacing: 4) {
                    ForEach(heard.indices, id: \.self) { bus in
                        Circle().fill(heard[bus] ? (bus == shown ? Theme.mint : Theme.text) : Theme.faint.opacity(0.45))
                            .frame(width: 4.5, height: 4.5)
                    }
                    if let input = model.input {
                        if mixer.value(Param(id: ID.channelPhase, index: input)) == 1 { Text("Ø").help("Phase Inverted") }
                        if mixer.value(Param(id: ID.channelHighPass, index: input)) == 1 { Text("HP").help("High-Pass Filter On") }
                    }
                }
                .padding(.horizontal, 6).frame(height: 11)
                .background(.black.opacity(0.35), in: Capsule())
                .help(heard.contains(true)
                    ? "Heard On " + heard.indices.filter { heard[$0] }.map { mixer.destinations(bus: $0) }.joined(separator: " · ")
                    : "Not Sent Anywhere")
            }
            LevelText(source: model.meter).frame(width: 24, height: 11)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 8.5, weight: .medium)).foregroundStyle(Theme.gold).lineLimit(1)
        .frame(height: 11)
    }

    /// Mute, solo, dim and effects always share one row.
    private var buttons: some View {
        HStack(spacing: 6) {
            if let mute = model.mute {
                Cap(label: "M", hint: "Mute", isLit: mixer.value(mute) == model.mutedWhen, tint: Theme.red) { mixer.toggle(mute) }
                    .modifier(MidiLearn(control: .param(mute)))
                if let bus = model.soloBus {
                    Cap(label: "S", hint: "Solo", isLit: mixer.soloed.contains(mute), tint: Theme.yellow) { mixer.toggleSolo(mute, bus: bus) }
                }
            }
            if let dim = model.dim {
                Cap(label: "D", hint: "Dim", isLit: mixer.value(dim) == 1, tint: Theme.blue) { mixer.toggle(dim) }
                    .modifier(MidiLearn(control: .param(dim)))
            }
            if model.source != nil {
                Cap(label: "FX", hint: "Effects And Sends", isLit: hasProcessing, tint: Theme.mint) { isShowingDetail = true }
                    .popover(isPresented: $isShowingDetail) { LaneDetail(model: model).environment(mixer) }
            }
            if case .phones = model.role {
                // Stands where the other outputs have switches: this one's level lives on the hardware.
                Image(systemName: "dial.low").font(.system(size: 13)).foregroundStyle(Theme.faint)
                    .help("Level Is Set By The Knob On The Unit")
            }
            if model.isLoopback {
                Cap(label: "ON", hint: "Send This Back To The Computer For Recording", isLit: mixer.value(Param(id: ID.streaming)) == 1,
                    tint: Theme.mint) { mixer.toggle(Param(id: ID.streaming)) }
            }
        }
        .fixedSize()
    }

    /// A wire running from Main through the line outs: a filled tap means that output follows Main.
    private var rail: some View {
        let reaches = mixer.linkedLines.contains { $0 > model.line ?? -1 }
        let stack = isHorizontal ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let wire = { (isShown: Bool, isLive: Bool) in
            Rectangle().fill(isShown ? (isLive ? Theme.gold : Theme.faint) : .clear)
                .frame(width: isHorizontal ? 1 : nil, height: isHorizontal ? nil : 1)
        }
        let isTapped = model.isMain || isFollowing
        return ZStack {
            stack {
                wire(!model.isMain, isFollowing || reaches)
                wire(model.line != Mixer.lines - 1, reaches)
            }
            // The wire bridges the seam (and, lying flat, the padding) between neighbouring lanes.
            .padding(isHorizontal ? .vertical : .horizontal, isHorizontal ? -9 : -1)
            Circle().fill(isTapped ? Theme.gold : Color(white: 0.12))
                .overlay { Circle().strokeBorder(isTapped ? Theme.gold : Theme.dim, lineWidth: 1) }
                .frame(width: 9, height: 9)
                .shadow(color: isTapped ? Theme.gold.opacity(0.6) : .clear, radius: 4)
                .contentShape(Rectangle().inset(by: -6))
                .onTapGesture { if let line = model.line { mixer.toggleLink(line) } }
                .help(model.isMain ? "Main" : "Follow Main")
                .accessibilityElement()
                .accessibilityLabel("Follow Main")
                .accessibilityValue(isTapped ? "On" : "Off")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if let line = model.line { mixer.toggleLink(line) } }
                .accessibilityHidden(model.isMain)
        }
        .frame(width: isHorizontal ? 12 : nil, height: isHorizontal ? nil : 12)
        .frame(maxWidth: isHorizontal ? nil : .infinity, maxHeight: isHorizontal ? .infinity : nil)
    }

    /// Drag the seam to size the lane; double-click to reset it.
    private var resizeHandle: some View {
        Color.clear.frame(width: 9).contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(coordinateSpace: .global)
                .onChanged { drag in
                    let start = widthAtDragStart ?? mixer.widths[model.key] ?? Self.defaultWidth
                    widthAtDragStart = start
                    mixer.setWidth(model.key, min(max(start + drag.translation.width, 96), 360))
                }
                .onEnded { _ in widthAtDragStart = nil })
            .onTapGesture(count: 2) { mixer.setWidth(model.key, nil) }
            .offset(x: 4)
    }

    private func flag(_ param: Param, onValue: Int = 1) -> Binding<Bool> {
        Binding(get: { mixer.value(param) == onValue }, set: { mixer.set(param, $0 ? onValue : 1 - onValue) })
    }

    @ViewBuilder private var menu: some View {
        if let control = model.control {
            Button("Unity Gain") { mixer.put(control, 103) }
            Button("Silence") { mixer.put(control, 0) }
            Button("Set Level…") { isSettingLevel = true }
            if let pan = model.pan { Button("Centre Pan") { mixer.set(pan, 0) } }
            Divider()
        }
        if let mute = model.mute {
            Toggle("Mute", isOn: flag(mute, onValue: model.mutedWhen))
            if let bus = model.soloBus {
                Toggle("Solo", isOn: Binding(get: { mixer.soloed.contains(mute) }, set: { _ in mixer.toggleSolo(mute, bus: bus) }))
            }
        }
        if let dim = model.dim { Toggle("Dim", isOn: flag(dim)) }
        if model.source != nil {
            Button("Effects And Sends…") { isShowingDetail = true }
        }
        if let input = model.input {
            Toggle("Invert Phase", isOn: flag(Param(id: ID.channelPhase, index: input)))
            Toggle("High-Pass Filter", isOn: flag(Param(id: ID.channelHighPass, index: input)))
        }
        if let reverb = model.reverb { Toggle("Reverb Send", isOn: flag(reverb.isOn)) }
        if let line = model.line {
            Toggle("Follow Main", isOn: Binding(get: { mixer.linkedLines.contains(line) }, set: { _ in mixer.toggleLink(line) }))
            Menu("Hardware Controls") {
                Toggle("Output Knob", isOn: flag(Param(id: ID.followsKnob, index: line)))
                Toggle("Mute Switch", isOn: flag(Param(id: ID.followsMute, index: line)))
                Toggle("Dim Switch", isOn: flag(Param(id: ID.followsDim, index: line)))
            }
        }
        if let patch = model.patch, !isSelected { Button("Show What Feeds It") { selectedOutput = patch } }
        if let patch = model.patch.map({ Param(id: $0) }), !model.isLoopback {
            let current = mixer.value(patch)
            // Outputs have no mixer of their own: each plays one of four, alone or alongside others.
            Menu("Share Sends With") {
                ForEach(0..<Mixer.buses, id: \.self) { bus in
                    if bus != current, mixer.spareBus != bus || mixer.names["total\(bus)"] != nil {
                        Button(mixer.destinations(bus: bus)) { mixer.set(patch, bus) }
                    }
                }
            }
            Button("Give It Its Own Sends") { mixer.separate(patch) }
                .disabled(mixer.spareBus == nil || !mixer.sharesSends(patch))
        }
        if let control = model.control {
            Divider()
            Button("Copy Settings") {
                mixer.copied = LaneSettings(level: mixer.get(control), pan: model.pan.map(mixer.value),
                                             isMuted: model.mute.map { mixer.lasting($0) == model.mutedWhen })
            }
            Button("Paste Settings") {
                guard let copied = mixer.copied else { return }
                mixer.put(control, copied.level)
                if let pan = model.pan, let value = copied.pan { mixer.set(pan, value) }
                if let mute = model.mute, let isMuted = copied.isMuted { mixer.set(mute, isMuted ? model.mutedWhen : 1 - model.mutedWhen) }
            }
            .disabled(mixer.copied == nil)
        }
        if let mix = model.mix { CopySendsMenu(mix: mix).environment(mixer) }
        Divider()
        Button("Rename") { isRenaming = true }
        if mixer.names[model.key] != nil { Button("Reset Name") { mixer.rename(model.key, to: "") } }
        if mixer.widths[model.key] != nil { Button("Reset Width") { mixer.setWidth(model.key, nil) } }
        if let control = model.control {
            Divider()
            if midi.isBound(control) {
                Button("Forget MIDI Control") { midi.forget(control) }
            } else {
                Button("Learn MIDI Control") {
                    midi.isMapping = true
                    midi.learning = control
                }
            }
        }
    }
}

/// A titled slab.
struct Panel<Header: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header.frame(height: 16).padding(.leading, 4)
            content.slab()
        }
    }
}

/// A titled slab of lanes divided by seams.
struct LaneGroup<Header: View>: View {
    let lanes: [LaneModel]
    @ViewBuilder var header: Header
    @AppStorage("horizontal") private var isHorizontal = false

    var body: some View {
        let stack = isHorizontal ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        Panel {
            header
        } content: {
            stack {
                ForEach(Array(lanes.enumerated()), id: \.element.id) { index, lane in
                    if index > 0 {
                        Rectangle().fill(.black.opacity(0.55))
                            .frame(width: isHorizontal ? nil : 1, height: isHorizontal ? 1 : nil)
                            .shadow(color: .white.opacity(0.07), radius: 0, x: isHorizontal ? 0 : 1, y: isHorizontal ? 1 : 0)
                    }
                    Lane(model: lane)
                }
            }
        }
    }
}

extension LaneGroup where Header == Label<Text, Image> {
    init(_ filter: Filter, lanes: [LaneModel]) {
        self.init(lanes: lanes) { Label(filter.title, systemImage: filter.symbol) }
    }
}
