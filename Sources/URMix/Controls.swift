import SwiftUI

/// In map mode every control becomes a click target that waits for a controller movement.
struct MidiLearn: ViewModifier {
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

/// A drag that moves a value by its own steps. Shift slows it to a quarter speed for fine moves; each step is geared
/// as it happens, so pressing or letting go of Shift half-way never makes the level jump.
struct GearedDrag {
    private var position: Double?
    private var last: CGFloat = 0
    private var start: CGPoint?

    /// Where the value belongs now that the pointer has travelled `distance` in all.
    mutating func move(from value: Int, start: CGPoint, distance: CGFloat, perPoint: CGFloat) -> Int {
        // A drag cut off by the unit disconnecting never reports its end; the next press must not pick up where it left off.
        if start != self.start || distance == 0 { end() }
        self.start = start
        let gearing: CGFloat = NSEvent.modifierFlags.contains(.shift) ? 0.25 : 1
        let next = (position ?? Double(value)) + Double((distance - last) * perPoint * gearing)
        position = next
        last = distance
        return Int(next.rounded())
    }

    mutating func end() {
        self = GearedDrag()
    }
}

extension View {
    /// Up and down for VoiceOver on a control that is drawn rather than built from a system one.
    func adjustable(_ step: @escaping (Int) -> Void) -> some View {
        accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }
}

/// Groove, glowing fill and a cap that carries its own value. Runs bottom to top, or left to right in row layout.
struct Fader: View {
    let control: Control
    var tint: Color = Theme.text
    var meter: MeterSource = .none
    /// What VoiceOver calls it.
    var name = "Level"
    @Environment(Mixer.self) private var mixer
    @AppStorage("horizontal") private var isHorizontal = false
    @State private var drag = GearedDrag()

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
                    .onChanged { pointer in
                        let distance = isHorizontal ? pointer.translation.width : -pointer.translation.height
                        mixer.put(control, drag.move(from: value, start: pointer.startLocation, distance: distance, perPoint: span / travel))
                    }
                    .onEnded { _ in drag.end() })
                .simultaneousGesture(TapGesture(count: 2).onEnded { mixer.put(control, Self.unity) })
            }
            .frame(width: isHorizontal ? nil : 70, height: isHorizontal ? 44 : nil)
            Meter(source: meter, isHorizontal: isHorizontal)
                .frame(minWidth: 8, minHeight: 8)
                .frame(height: isHorizontal ? 8 : nil)
                .padding(isHorizontal ? .horizontal : .vertical, cap / 2)
        }
        .frame(minHeight: isHorizontal ? nil : 96)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(readout(value) + " dB")
        // Two notches: half a decibel where it matters, like the volume keys.
        .adjustable { mixer.put(control, mixer.get(control) + $0 * 2) }
        .modifier(MidiLearn(control: control))
    }
}

/// Pan knob with a dotted ring: drag up or down, double-click to centre.
struct Dial: View {
    let param: Param
    @Environment(Mixer.self) private var mixer
    @State private var drag = GearedDrag()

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
            .onChanged { pointer in
                let distance = pointer.translation.width - pointer.translation.height
                mixer.set(param, drag.move(from: value, start: pointer.startLocation, distance: distance, perPoint: 0.25))
            }
            .onEnded { _ in drag.end() })
        .onTapGesture(count: 2) { mixer.set(param, 0) }
        .help(panReadout(value))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pan")
        .accessibilityValue(panReadout(value))
        .adjustable { mixer.set(param, mixer.value(param) + $0) }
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
        .accessibilityLabel(hint)
        .accessibilityValue(isLit ? "On" : "Off")
        .accessibilityAddTraits(isLit ? .isSelected : [])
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
        .accessibilityLabel(hint)
        .accessibilityValue(isLit ? "On" : "Off")
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }
}
