import ServiceManagement
import SwiftUI

/// Matte charcoal hardware: near-black surfaces, hairline seams, thin type, one gold accent.
enum Theme {
    static let gold = Color(red: 0.93, green: 0.72, blue: 0.33)
    static let mint = Color(red: 0.45, green: 0.93, blue: 0.68)
    static let red = Color(red: 0.96, green: 0.26, blue: 0.24)
    static let blue = Color(red: 0.45, green: 0.62, blue: 0.98)
    static let yellow = Color(red: 1, green: 0.8, blue: 0.16)
    static let text = Color(white: 0.86)
    static let dim = Color(white: 0.5)
    static let faint = Color(white: 0.36)
    static let backdrop = LinearGradient(colors: [Color(white: 0.1), Color(white: 0.055)], startPoint: .top, endPoint: .bottom)
    static let slab = LinearGradient(colors: [Color(white: 0.135), Color(white: 0.105)], startPoint: .top, endPoint: .bottom)
    static let bevel = LinearGradient(colors: [.white.opacity(0.1), .white.opacity(0.015)], startPoint: .top, endPoint: .bottom)
    static let ring = AngularGradient(
        colors: [gold, Color(red: 0.5, green: 0.33, blue: 0.1), Color(red: 1, green: 0.93, blue: 0.7), gold,
                 Color(red: 0.5, green: 0.33, blue: 0.1), gold],
        center: .center)
}

extension View {
    /// A raised matte panel.
    func slab(radius: CGFloat = 14) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius).fill(Theme.slab)
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.bevel, lineWidth: 1) }
                .shadow(color: .black.opacity(0.6), radius: 14, y: 8)
        }
    }

    func caption(_ color: Color = Theme.dim) -> some View {
        font(.system(size: 10, weight: .medium)).kerning(1.3).foregroundStyle(color).lineLimit(1)
    }
}

func readout(_ level: Int) -> String {
    let decibels = Wire.decibels(level)
    return decibels.isInfinite ? "−∞" : String(format: "%+.1f", decibels).replacingOccurrences(of: "-", with: "−")
}

/// In map mode every control becomes a click target that waits for a controller movement.
private struct MidiLearn: ViewModifier {
    let control: Control
    @Environment(MidiControl.self) private var midi

    func body(content: Content) -> some View {
        let isLearning = midi.learning == control
        let isBound = midi.isBound(control)
        content
            .overlay {
                if midi.isMapping {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isLearning ? Theme.gold.opacity(0.3) : isBound ? Theme.mint.opacity(0.18) : Color.white.opacity(0.05))
                        .strokeBorder(isLearning ? Theme.gold : Theme.faint, lineWidth: 1)
                        .padding(-3)
                        .contentShape(Rectangle())
                        .onTapGesture { midi.learning = isLearning ? nil : control }
                        .contextMenu { if isBound { Button("Forget") { midi.forget(control) } } }
                }
            }
    }
}

/// Level bar on the fader's own scale. Where audio is captured, the bar is a scrolling spectrogram
/// and everything above the current level is dimmed.
/// Drawn with plain layers fed straight from `Live`: many updates a second must not run through SwiftUI.
struct Meter: NSViewRepresentable {
    let source: MeterSource
    var isHorizontal = false
    @Environment(Live.self) private var live

    func makeNSView(context: Context) -> MeterView {
        MeterView()
    }

    func updateNSView(_ view: MeterView, context: Context) {
        view.isHorizontal = isHorizontal
        view.show(source, from: live)
    }
}

/// A layer-backed view redrawn straight from `Live`, outside SwiftUI's update cycle.
class LiveView: NSView {
    private(set) var source = MeterSource.none
    private(set) weak var live: Live?
    private var observer: NSObjectProtocol?

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func show(_ source: MeterSource, from live: Live) {
        self.source = source
        if self.live !== live {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            self.live = live
            observer = NotificationCenter.default.addObserver(forName: Live.changed, object: live, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    func refresh() {}
}

/// The live level in decibels as a number, coloured as it nears clipping. Blank when silent.
struct LevelText: NSViewRepresentable {
    let source: MeterSource
    @Environment(Live.self) private var live

    func makeNSView(context: Context) -> LevelTextView {
        LevelTextView()
    }

    func updateNSView(_ view: LevelTextView, context: Context) {
        view.show(source, from: live)
    }
}

final class LevelTextView: LiveView {
    private let text = CATextLayer()
    private var shown = Int.min
    private var lastUpdate = Date.distantPast

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        text.font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        text.fontSize = 9
        text.alignmentMode = .right
        text.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        text.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(text)
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 26, height: 11)
    }

    override func refresh() {
        guard let live else { return }
        text.frame = bounds
        // A number is read, not watched: a few updates a second is plenty, and redrawing text is the costly part.
        let now = Date()
        guard now.timeIntervalSince(lastUpdate) > 0.3 else { return }
        let level = live.level(source)
        // The device's own noise floor sits near -80; below that there is nothing worth a number.
        let isSilent = level <= -75
        let rounded = isSilent ? Int.min + 1 : Int(level.rounded())
        guard rounded != shown else { return }
        shown = rounded
        lastUpdate = now
        text.string = isSilent ? "" : "\(rounded)".replacingOccurrences(of: "-", with: "−")
        text.foregroundColor = NSColor(rounded >= 0 ? Theme.red : rounded >= -6 ? Theme.gold : Theme.dim).cgColor
    }
}

final class MeterView: LiveView {
    private let picture = CALayer(), bar = CAGradientLayer(), shade = CALayer(), line = CALayer()
    var isHorizontal = false { didSet { if isHorizontal != oldValue { quietUpdates = 0 } } }
    private var quietUpdates = 0
    private var drawnSize = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let layer else { return }
        layer.cornerRadius = 3
        layer.masksToBounds = true
        layer.backgroundColor = CGColor(gray: 0, alpha: 0.55)
        picture.magnificationFilter = .nearest
        picture.contentsGravity = .resize
        bar.colors = [Theme.mint, Theme.mint, Theme.gold, Theme.red].map { NSColor($0).cgColor }
        line.backgroundColor = .white
        let still: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        for sublayer in [picture, bar, shade, line] {
            if sublayer !== shade, sublayer !== line { sublayer.actions = still }
            layer.addSublayer(sublayer)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func refresh() {
        guard let live else { return }
        let size = bounds.size
        let level = live.level(source)
        // Most lanes are silent most of the time. Once a silent meter's picture has scrolled away
        // there is nothing left to draw, so stop touching its layers until sound or a resize returns.
        quietUpdates = level <= -75 && size == drawnSize ? quietUpdates + 1 : 0
        guard quietUpdates <= Live.columns * 2 else { return }
        drawnSize = size
        let fraction = CGFloat(Wire.position(decibels: Double(level)))
        let image = live.image(source)
        CATransaction.begin()
        // The level glides between updates, so few updates still look smooth.
        CATransaction.setAnimationDuration(0.08)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        picture.frame = bounds
        bar.frame = bounds
        picture.contents = image
        picture.isHidden = image == nil
        bar.isHidden = image != nil || (source.slots.isEmpty && source.audio.isEmpty)
        shade.backgroundColor = CGColor(gray: 0, alpha: image == nil ? 0.88 : 0.62)
        bar.startPoint = isHorizontal ? CGPoint(x: 0, y: 0.5) : CGPoint(x: 0.5, y: 0)
        bar.endPoint = isHorizontal ? CGPoint(x: 1, y: 0.5) : CGPoint(x: 0.5, y: 1)
        if isHorizontal {
            let reach = size.width * fraction
            shade.frame = CGRect(x: reach, y: 0, width: size.width - reach, height: size.height)
            line.frame = CGRect(x: reach - 0.75, y: 0, width: 1.5, height: size.height)
        } else {
            let rise = size.height * fraction
            shade.frame = CGRect(x: 0, y: rise, width: size.width, height: size.height - rise)
            line.frame = CGRect(x: 0, y: rise - 0.75, width: size.width, height: 1.5)
        }
        line.opacity = fraction > 0 ? 0.9 : 0
        CATransaction.commit()
    }
}

/// Groove, glowing fill and a cap that carries its own value. Runs bottom to top, or left to right in row layout.
struct Fader: View {
    let control: Control
    var tint: Color = Theme.text
    var meter: MeterSource = .none
    @Environment(Mixer.self) private var mixer
    @AppStorage("horizontal") private var isHorizontal = false
    @State private var dragStart: Int?

    static let marks: [(label: String, decibels: Double)] =
        [("+6", 6), ("0", 0), ("−6", -6), ("−12", -12), ("−24", -24), ("−48", -48), ("−∞", -100)]
    private static let unity = 103

    var body: some View {
        let range = mixer.range(control)
        let span = CGFloat(range.upperBound - range.lowerBound)
        let value = mixer.get(control)
        let fraction = CGFloat(value - range.lowerBound) / span
        // The cap is always wide enough to print the level on; `cap` is its size along the travel.
        let cap: CGFloat = isHorizontal ? 42 : 18
        let capAcross: CGFloat = isHorizontal ? 20 : 42
        let stack = isHorizontal ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 5))
        stack {
            GeometryReader { geometry in
                let length = isHorizontal ? geometry.size.width : geometry.size.height
                let travel = max(length - cap, 1)
                let reach = cap / 2 + travel * fraction
                // Positions are given along the travel and across it, whichever way the fader lies.
                let place = { (along: CGFloat, across: CGFloat) in
                    isHorizontal ? CGPoint(x: along, y: across) : CGPoint(x: across, y: length - along)
                }
                let size = { (along: CGFloat, across: CGFloat) in
                    isHorizontal ? CGSize(width: along, height: across) : CGSize(width: across, height: along)
                }
                let groove: CGFloat = isHorizontal ? 11 : 47
                ZStack {
                    ForEach(Self.marks, id: \.label) { mark in
                        let along = cap / 2 + travel * Wire.position(decibels: mark.decibels)
                        let isUnity = mark.decibels == 0
                        Text(mark.label).font(.system(size: 8, weight: .light).monospacedDigit())
                            .foregroundStyle(isUnity ? Theme.dim : Theme.faint)
                            .frame(width: 20, alignment: isHorizontal ? .center : .trailing)
                            .position(place(along, isHorizontal ? 37 : 9))
                        Rectangle().fill(isUnity ? Theme.dim : Theme.faint)
                            .frame(width: size(1, isUnity ? 6 : 3).width, height: size(1, isUnity ? 6 : 3).height)
                            .position(place(along, isHorizontal ? 27 : 23))
                    }
                    Capsule().fill(.black.opacity(0.7))
                        .overlay { Capsule().strokeBorder(.white.opacity(0.06), lineWidth: 0.5) }
                        .frame(width: size(length, 5).width, height: size(length, 5).height)
                        .position(place(length / 2, groove))
                    Capsule()
                        .fill(LinearGradient(colors: [tint.opacity(0.25), tint.opacity(0.95)],
                                             startPoint: isHorizontal ? .leading : .bottom, endPoint: isHorizontal ? .trailing : .top))
                        .frame(width: size(reach, 3).width, height: size(reach, 3).height)
                        .shadow(color: tint.opacity(0.45), radius: 3)
                        .position(place(reach / 2, groove))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(LinearGradient(colors: [Color(white: 0.34), Color(white: 0.17)], startPoint: .top, endPoint: .bottom))
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.bevel, lineWidth: 1) }
                        .overlay(alignment: .bottom) { Capsule().fill(tint).frame(width: 18, height: 1.5).padding(.bottom, 2) }
                        .overlay {
                            Text(readout(value)).font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white).minimumScaleFactor(0.8).lineLimit(1).padding(.bottom, 2)
                        }
                        .frame(width: size(cap, capAcross).width, height: size(cap, capAcross).height)
                        .shadow(color: .black.opacity(0.65), radius: 3, y: 2)
                        .position(place(reach, groove))
                }
                .contentShape(Rectangle())
                // Relative drag: a stray click never jumps the level.
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let start = dragStart ?? value
                        dragStart = start
                        let moved = isHorizontal ? drag.translation.width : -drag.translation.height
                        // Hold Shift to slow the fader to a quarter speed for fine moves.
                        let gearing: CGFloat = NSEvent.modifierFlags.contains(.shift) ? 0.25 : 1
                        mixer.put(control, start + Int((moved / travel * span * gearing).rounded()))
                    }
                    .onEnded { _ in dragStart = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded { mixer.put(control, Self.unity) })
            }
            .frame(width: isHorizontal ? nil : 70, height: isHorizontal ? 44 : nil)
            Meter(source: meter, isHorizontal: isHorizontal)
                .frame(minWidth: 8, minHeight: 8)
                .frame(height: isHorizontal ? 8 : nil)
                .padding(isHorizontal ? .horizontal : .vertical, cap / 2)
        }
        .frame(minHeight: isHorizontal ? nil : 96)
        .modifier(MidiLearn(control: control))
    }
}

/// Pan knob with a dotted ring: drag up or down, double-click to centre.
struct Dial: View {
    let param: Param
    @Environment(Mixer.self) private var mixer
    @State private var dragStart: Int?

    var body: some View {
        let value = mixer.value(param)
        ZStack {
            ForEach(-5...5, id: \.self) { dot in
                let position = Double(dot) / 5 * 16
                let isLit = dot == 0 ? value == 0 : value != 0 && position * Double(value) > 0 && abs(position) <= abs(Double(value)) + 1.6
                Circle().fill(isLit ? (dot == 0 ? Theme.text : Theme.gold) : Theme.faint.opacity(0.7))
                    .frame(width: 2.2, height: 2.2).offset(y: -17).rotationEffect(.degrees(Double(dot) * 27))
            }
            Circle().fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.12)], startPoint: .top, endPoint: .bottom))
                .overlay { Circle().strokeBorder(Theme.bevel, lineWidth: 1) }
                .frame(width: 24, height: 24)
                .shadow(color: .black.opacity(0.6), radius: 3, y: 2)
            Capsule().fill(Theme.text).frame(width: 1.5, height: 7).offset(y: -7)
                .rotationEffect(.degrees(Double(value) / 16 * 135))
        }
        .frame(width: 38, height: 38)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { drag in
                let start = dragStart ?? value
                dragStart = start
                mixer.set(param, start + Int(((drag.translation.width - drag.translation.height) / 4).rounded()))
            }
            .onEnded { _ in dragStart = nil })
        .onTapGesture(count: 2) { mixer.set(param, 0) }
        .help(value == 0 ? "Centre" : value < 0 ? "Left" : "Right")
        .modifier(MidiLearn(control: .param(param)))
    }
}

/// A small switch that glows when on.
struct Lamp: View {
    let symbol: String
    let hint: String
    let isLit: Bool
    var tint: Color = Theme.gold
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .regular))
                .foregroundStyle(isLit ? tint : Theme.dim)
                .frame(width: 24, height: 22)
                .background {
                    RoundedRectangle(cornerRadius: 7).fill(isLit ? tint.opacity(0.16) : .black.opacity(0.28))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(isLit ? tint.opacity(0.75) : .white.opacity(0.06), lineWidth: 1) }
                        .shadow(color: isLit ? tint.opacity(0.5) : .clear, radius: 4)
                }
        }
        .buttonStyle(.plain)
        .help(hint)
    }
}

/// A backlit switch cap as on a mixing desk: dark when off, solid colour when on.
struct Cap: View {
    let label: String
    let hint: String
    let isLit: Bool
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 9.5, weight: .bold)).foregroundStyle(isLit ? Color.black.opacity(0.8) : Theme.dim)
                .frame(width: 24, height: 19)
                .background {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isLit ? AnyShapeStyle(tint) : AnyShapeStyle(LinearGradient(colors: [Color(white: 0.23), Color(white: 0.14)],
                                                                                         startPoint: .top, endPoint: .bottom)))
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(isLit ? .white.opacity(0.35) : .white.opacity(0.08), lineWidth: 1) }
                        .shadow(color: isLit ? tint.opacity(0.7) : .black.opacity(0.5), radius: isLit ? 5 : 1, y: isLit ? 0 : 1)
                }
        }
        .buttonStyle(.plain)
        .help(hint)
    }
}

/// One end of the cable drawn from the master section to the outputs it plays.
struct CableEnd: Equatable {
    let isMaster: Bool
    /// The master itself, or an output currently playing it.
    let isLive: Bool
    let isSelected: Bool
    let frame: CGRect
}

struct CableEnds: PreferenceKey {
    static let space = "mixer"
    static let defaultValue: [CableEnd] = []

    static func reduce(value: inout [CableEnd], nextValue: () -> [CableEnd]) {
        value += nextValue()
    }
}

/// The cable itself: down from the master, along the gap between the rows, and into every output that plays it.
struct Cable: View {
    let ends: [CableEnd]

    var body: some View {
        Canvas { context, _ in
            guard let master = ends.first(where: \.isMaster) else { return }
            let outputs = ends.filter { !$0.isMaster && $0.isLive }
            guard let nearest = outputs.map(\.frame.minY).min(), nearest > master.frame.maxY else { return }
            let start = CGPoint(x: master.frame.midX, y: master.frame.maxY)
            // Sockets sit right of centre and just above each lane, clear of the section title and the link wire.
            let sockets = outputs.map { CGPoint(x: $0.frame.minX + $0.frame.width * 0.72, y: $0.frame.minY - 3) }
            let trunk = start.y + 12
            var path = Path()
            path.move(to: start)
            path.addLine(to: CGPoint(x: start.x, y: trunk))
            let reach = sockets.map(\.x) + [start.x]
            path.move(to: CGPoint(x: reach.min() ?? start.x, y: trunk))
            path.addLine(to: CGPoint(x: reach.max() ?? start.x, y: trunk))
            for socket in sockets {
                path.move(to: CGPoint(x: socket.x, y: trunk))
                path.addLine(to: socket)
            }
            context.addFilter(.shadow(color: Theme.mint.opacity(0.6), radius: 4))
            context.stroke(path, with: .color(Theme.mint), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            // Plugs: a jack where the cable leaves the master, and one at each output it lands on.
            for point in [start] + sockets {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)), with: .color(Theme.mint))
            }
        }
        .allowsHitTesting(false)
    }
}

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

/// The two insert slots of an input, plus the channel strip's two main knobs when one is loaded.
struct InsertEditor: View {
    let input: Int
    @Environment(Mixer.self) private var mixer

    private func slider(_ title: String, _ param: Param) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 44, alignment: .leading)
            Slider(value: Binding(get: { Double(mixer.value(param)) }, set: { mixer.set(param, Int($0.rounded())) }),
                   in: Double(Wire.range(param.id).lowerBound)...Double(Wire.range(param.id).upperBound))
                .tint(Theme.gold).frame(width: 150)
        }
    }

    var body: some View {
        ForEach(0..<2, id: \.self) { slot in
            HStack(spacing: 10) {
                Picker(slot == 0 ? "Insert A" : "Insert B", selection: Binding(
                    get: { mixer.insert(input: input, slot: slot) }, set: { mixer.setInsert($0, input: input, slot: slot) })) {
                    ForEach(Insert.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .frame(width: 210)
                Toggle("On", isOn: Binding(get: { mixer.value(Param(id: ID.insertOn + slot, index: input)) == 1 },
                                           set: { mixer.setInsertOn($0, input: input, slot: slot) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .disabled(mixer.insert(input: input, slot: slot) == .none)
            }
        }
        if (0..<2).contains(where: { mixer.insert(input: input, slot: $0) == .channelStrip }) {
            slider("Drive", Param(id: ID.stripDrive, index: input))
            slider("Morph", Param(id: ID.stripMorph, index: input))
        }
    }
}

/// Sends and processing for one source, opened from its lane.
struct LaneDetail: View {
    let model: LaneModel
    @Environment(Mixer.self) private var mixer

    private func flag(_ param: Param) -> Binding<Bool> {
        Binding(get: { mixer.value(param) == 1 }, set: { mixer.set(param, $0 ? 1 : 0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(mixer.name(model.key, default: model.name)).font(.system(size: 12, weight: .semibold)).kerning(0.8)
            if let input = model.input {
                InsertEditor(input: input)
                Divider()
            }
            if let reverb = model.reverb {
                HStack(spacing: 10) {
                    Toggle("Reverb", isOn: flag(reverb.isOn)).toggleStyle(.switch).controlSize(.mini)
                    Slider(value: Binding(get: { Double(mixer.value(reverb.level)) }, set: { mixer.set(reverb.level, Int($0.rounded())) }),
                           in: 0...127)
                        .tint(Theme.gold).frame(width: 130).disabled(mixer.value(reverb.isOn) == 0)
                    Text(readout(mixer.value(reverb.level))).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                }
            }
            if let input = model.input {
                Toggle("Invert Phase", isOn: flag(Param(id: ID.channelPhase, index: input)))
                Toggle("High-Pass Filter", isOn: flag(Param(id: ID.channelHighPass, index: input)))
            }
            if case .stream(let stream) = model.source {
                Toggle("Duck Under Other Sources", isOn: flag(Param(id: ID.duckerOn, index: stream)))
                Group {
                    Toggle("Input 1", isOn: flag(Param(id: ID.duckerSource, index: stream)))
                    Toggle("Input 2", isOn: flag(Param(id: ID.duckerSource + 1, index: stream)))
                    Toggle("Voice", isOn: flag(Param(id: ID.duckerSource + 2, index: stream)))
                }
                .padding(.leading, 18).disabled(mixer.value(Param(id: ID.duckerOn, index: stream)) == 0)
            }
        }
        .toggleStyle(.checkbox).font(.system(size: 11.5))
        .padding(16).frame(minWidth: 260, alignment: .leading)
        .preferredColorScheme(.dark)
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
            Fader(control: control, tint: tint, meter: model.meter)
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
                        CableEnd(isMaster: model.mix != nil, isLive: model.mix != nil || sharesSelection, isSelected: isSelected,
                                 frame: geometry.frame(in: .named(CableEnds.space))),
                    ])
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if let patch = model.patch { selectedOutput = patch } }
        .contextMenu { menu }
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
            LevelText(source: model.meter).frame(width: 24, height: 11).help("Live Level")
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
        }
        .frame(width: isHorizontal ? 12 : nil, height: isHorizontal ? nil : 12)
        .frame(maxWidth: isHorizontal ? nil : .infinity, maxHeight: isHorizontal ? .infinity : nil)
    }

    /// Drag the seam to size the lane; double-click to reset it.
    private var resizeHandle: some View {
        Color.clear.frame(width: 9).contentShape(Rectangle())
            .onHover { isOver in
                if isOver { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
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
        }
        if let pan = model.pan { Button("Centre Pan") { mixer.set(pan, 0) } }
        Divider()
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
        if let patch = model.patch.map({ Param(id: $0) }), !isSelected { Button("Show What Feeds It") { selectedOutput = patch.id } }
        if let patch = model.patch.map({ Param(id: $0) }), !model.isLoopback {
            let current = mixer.value(patch)
            // Outputs have no mixer of their own: each plays one of four, alone or alongside others.
            Menu("Share Sends With") {
                ForEach(0..<Mixer.buses, id: \.self) { bus in
                    if bus != current, mixer.spareBus != bus || mixer.names["mix\(bus)"] != nil {
                        Button(mixer.destinations(bus: bus)) { mixer.set(patch, bus) }
                    }
                }
            }
            Button("Give It Its Own Sends") { mixer.separate(patch) }
                .disabled(mixer.spareBus == nil || !mixer.sharesSends(patch))
        }
        if let mix = model.mix {
        }
        Divider()
        if let control = model.control {
            Button("Copy Settings") {
                mixer.copied = (mixer.get(control), model.pan.map(mixer.value), model.mute.map(mixer.value))
            }
            Button("Paste Settings") {
                guard let copied = mixer.copied else { return }
                mixer.put(control, copied.level)
                if let pan = model.pan, let value = copied.pan { mixer.set(pan, value) }
                if let mute = model.mute, let value = copied.isOn { mixer.set(mute, value) }
            }
            .disabled(mixer.copied == nil)
        }
        if let mix = model.mix {
            Menu("Copy These Sends To") {
                ForEach(0..<Mixer.buses, id: \.self) { other in
                    if other != mix {
                        Button(mixer.destinations(bus: other)) { mixer.copyMix(from: mix, to: other) }
                    }
                }
            }
        }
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

/// The sections of the mixer. Any combination can be on screen at once.
enum Filter: String, CaseIterable {
    case outputs, computer, inputs, surround

    var title: String {
        switch self {
        case .inputs: "Inputs"
        case .computer: "Computer"
        case .outputs: "Outputs"
        case .surround: "Surround"
        }
    }

    var symbol: String {
        switch self {
        case .inputs: "mic"
        case .computer: "desktopcomputer"
        case .outputs: "hifispeaker"
        case .surround: "hifispeaker.2"
        }
    }

    var key: String { "show." + rawValue }
    var isShownAtFirst: Bool { self != .surround }
}

/// Toggle on the fixed toolbar that shows or hides one section.
struct FilterChip: View {
    let filter: Filter
    @AppStorage private var isOn: Bool

    init(_ filter: Filter) {
        self.filter = filter
        _isOn = AppStorage(wrappedValue: filter.isShownAtFirst, filter.key)
    }

    var body: some View {
        Button { isOn.toggle() } label: {
            Label {
                Text(filter.title).foregroundStyle(isOn ? Theme.text : Theme.dim)
            } icon: {
                Image(systemName: filter.symbol).foregroundStyle(isOn ? Theme.gold : Theme.dim)
            }
            .font(.system(size: 11.5, weight: .medium))
        }
        .buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 9))
        .help(isOn ? "Hide \(filter.title)" : "Show \(filter.title)")
    }
}

/// One cell of the send matrix: click to switch the send, drag sideways to set its level.
struct SendCell: View {
    let isOn: Param
    let level: Param
    @Environment(Mixer.self) private var mixer
    @State private var dragStart: Int?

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
            .onChanged { drag in
                let start = dragStart ?? value
                dragStart = start
                mixer.set(level, start + Int((drag.translation.width / 1.5).rounded()))
            }
            .onEnded { _ in dragStart = nil })
        .onTapGesture { mixer.toggle(isOn) }
        .contextMenu {
            Button("Unity Gain") { mixer.set(level, 103) }
            Button("Silence") { mixer.set(level, 0) }
            Toggle("Send", isOn: Binding(get: { on }, set: { mixer.set(isOn, $0 ? 1 : 0) }))
        }
        .help("Click To Switch, Drag To Set Level")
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

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 5, verticalSpacing: 5) {
            GridRow {
                Label("Sends", systemImage: "arrow.right")
                ForEach(0..<Mixer.buses, id: \.self) { Text(mixer.shortTitle($0)).lineLimit(1).frame(width: 58).help(mixer.destinations(bus: $0)) }
                Text("Reverb").frame(width: 58)
            }
            ForEach(rows) { row in
                GridRow {
                    Text(mixer.name(row.id, default: row.name)).foregroundStyle(Theme.text).lineLimit(1).frame(width: 76, alignment: .leading)
                    ForEach(0..<Mixer.buses, id: \.self) { bus in
                        let send = row.send(bus)
                        SendCell(isOn: send.0, level: send.1)
                    }
                    if let reverb = row.reverb { SendCell(isOn: reverb.0, level: reverb.1) }
                }
            }
            Divider().padding(.vertical, 4)
            GridRow {
                Label("Routing", systemImage: "arrow.down")
                ForEach(0..<Mixer.buses, id: \.self) { Text(mixer.shortTitle($0)).lineLimit(1).frame(width: 58).help(mixer.destinations(bus: $0)) }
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
                    }
                    // Sources beyond the four mixes are shown, not set: their meaning is not mapped yet.
                    Circle().fill(source >= Mixer.buses ? Theme.mint : .clear).frame(width: 8, height: 8).frame(width: 58, height: 20)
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

/// Toolbar button on the fixed chrome, where Liquid Glass belongs; lanes scroll, so their switches stay matte.
struct ChromeButton: View {
    let symbol: String
    let hint: String
    var isLit = false
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) { Image(systemName: symbol).frame(width: 18, height: 16) }
            .buttonBorderShape(.roundedRectangle(radius: 9))
            .help(hint)
        if isLit {
            button.buttonStyle(.glassProminent).tint(Theme.gold)
        } else {
            button.buttonStyle(.glass)
        }
    }
}

struct MixerWindow: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(Mixer.self) private var mixer
    @Environment(MidiControl.self) private var midi
    @AppStorage("horizontal") private var isHorizontal = false
    @State private var keysAllowed = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GlassEffectContainer(spacing: 8) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        ForEach(Filter.allCases, id: \.self) { FilterChip($0) }
                        Button { openWindow(id: "apps") } label: {
                            Label("Apps", systemImage: "macwindow.on.rectangle").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text)
                        }
                        .buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 9))
                        .keyboardShortcut("a", modifiers: [.command, .shift])
                        .help("Choose A Speaker Layout For Each App (⇧⌘A)")
                        Button { openWindow(id: "matrix") } label: {
                            Label("Matrix", systemImage: "square.grid.3x3").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text)
                        }
                        .buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 9))
                        .keyboardShortcut("m", modifiers: [.command, .shift])
                        .help("Open The Send And Routing Matrix In Its Own Window (⇧⌘M)")
                        Spacer(minLength: 12)
                        if midi.isMapping {
                            Text(midi.learning == nil ? "Click a Control" : "Move a Knob or Fader").caption(Theme.gold)
                        }
                        if mixer.connected {
                            // Only shown while true: states worth knowing because they change what you hear.
                            if mixer.value(Param(id: ID.outputMute)) == 1 { Text("Muted").caption(Theme.red) }
                            if mixer.value(Param(id: ID.outputDim)) == 1 { Text("Dimmed").caption(Theme.blue) }
                        }
                        HStack(spacing: 6) {
                            Circle().fill(mixer.connected ? Theme.mint : Theme.gold).frame(width: 6, height: 6)
                                .shadow(color: (mixer.connected ? Theme.mint : Theme.gold).opacity(0.8), radius: 3)
                            Text(mixer.connected ? "UR816C · " + mixer.sampleRate : "UR816C Not Found").caption()
                        }
                        .help(mixer.connected ? "Connected" : "Check Its USB Cable And Power")
                        .fixedSize().layoutPriority(1)
                        .padding(.trailing, 6)
                        if !keysAllowed {
                            ChromeButton(symbol: "keyboard", hint: "Volume Keys") { keysAllowed = VolumeKeys.start(mixer, prompt: true) }
                        }
                        ChromeButton(symbol: isHorizontal ? "rectangle.split.1x2" : "rectangle.split.3x1",
                                     hint: isHorizontal ? "Upright Faders" : "Flat Faders") { isHorizontal.toggle() }
                        ChromeButton(symbol: "pianokeys", hint: "MIDI", isLit: midi.isMapping) { midi.isMapping.toggle() }
                    }
                }
            }
            .padding(.horizontal, 20)
            MixerPage()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .disabled(!mixer.connected)
        }
        .padding(.top, 34)
        .frame(minWidth: 760, minHeight: 560)
        .background(Theme.backdrop)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .task {
            // Accessibility approval can arrive at any time; keep trying quietly.
            while !VolumeKeys.start(mixer) {
                keysAllowed = false
                try? await Task.sleep(for: .seconds(3))
            }
            keysAllowed = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in mixer.refresh() }
    }
}

struct MenuPanel: View {
    @Environment(Mixer.self) private var mixer
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let mute = Param(id: ID.outputMute)
        HStack(spacing: 10) {
            Lamp(symbol: "speaker.slash", hint: "Mute", isLit: mixer.value(mute) == 1, tint: Theme.red) { mixer.toggleMasterMute() }
            Slider(value: Binding(get: { Double(mixer.get(.master)) }, set: { mixer.put(.master, Int($0.rounded())) }), in: 0...127)
                .frame(width: 180).tint(Theme.gold)
            Text(readout(mixer.get(.master))).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
            Button("", systemImage: "slider.vertical.3") {
                openWindow(id: "mixer")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.borderless).help("Open Mixer")
            Lamp(symbol: "sunrise", hint: opensAtLogin ? "Opens At Login" : "Open At Login", isLit: opensAtLogin) {
                try? opensAtLogin ? SMAppService.mainApp.unregister() : SMAppService.mainApp.register()
                opensAtLogin = SMAppService.mainApp.status == .enabled
            }
            Button("", systemImage: "power") { NSApp.terminate(nil) }.buttonStyle(.borderless).help("Quit")
        }
        .padding(12)
        .preferredColorScheme(.dark)
    }
}
