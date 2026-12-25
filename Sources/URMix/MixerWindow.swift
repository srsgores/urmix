import SwiftUI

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

/// Icon and title, or the icon alone when the window is too narrow for both. Every one has a hint to go by.
struct ToolbarLabelStyle: LabelStyle {
    let isNarrow: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            if !isNarrow { configuration.title.lineLimit(1).fixedSize() }
        }
        .frame(minHeight: 16)
    }
}

/// Undo and redo. On their own because the history changes with every fader step, which must not redraw the window.
struct HistoryButtons: View {
    @Environment(Mixer.self) private var mixer

    var body: some View {
        ChromeButton(symbol: "arrow.uturn.backward", hint: "Undo (⌘Z)") { mixer.undo() }.disabled(!mixer.connected || !mixer.canUndo)
        ChromeButton(symbol: "arrow.uturn.forward", hint: "Redo (⇧⌘Z)") { mixer.redo() }.disabled(!mixer.connected || !mixer.canRedo)
    }
}

/// A caption for a state worth knowing because it changes what you hear. Shown only while true; a click ends it.
struct StateCaption: View {
    let title: String
    let hint: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title).caption(tint).fixedSize().padding(.vertical, 4).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(hint)
    }
}

/// What the device is doing. On its own so a moving fader redraws these few words and not the window.
struct MixerStatus: View {
    @Environment(Mixer.self) private var mixer

    var body: some View {
        let dim = Param(id: ID.outputDim)
        if mixer.connected {
            if !mixer.soloed.isEmpty { StateCaption(title: "Solo", hint: "Clear Solo", tint: Theme.yellow) { mixer.releaseSolo() } }
            if mixer.value(Param(id: ID.outputMute)) == 1 {
                StateCaption(title: "Muted", hint: "Unmute", tint: Theme.red) { mixer.toggleMasterMute() }
            }
            if mixer.value(dim) == 1 { StateCaption(title: "Dimmed", hint: "Undim", tint: Theme.blue) { mixer.toggle(dim) } }
        }
        HStack(spacing: 6) {
            Circle().fill(mixer.connected ? Theme.mint : Theme.gold).frame(width: 6, height: 6)
                .shadow(color: (mixer.connected ? Theme.mint : Theme.gold).opacity(0.8), radius: 3)
            Text(mixer.connected ? "UR816C · " + mixer.sampleRate : "UR816C Not Found").caption()
        }
        .help(mixer.connected ? "Connected" : "Check Its USB Cable And Power")
        .fixedSize().layoutPriority(1)
        .padding(.trailing, 6)
    }
}

/// The fixed row along the top: sections, windows, snapshots, undo and what the device is doing.
struct MixerToolbar: View {
    /// Whether the volume keys may be taken; if not, a button asks for it.
    @Binding var keysAllowed: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(Mixer.self) private var mixer
    @Environment(MidiControl.self) private var midi
    @AppStorage("horizontal") private var isHorizontal = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            // Titles go as soon as they would be cut short, which depends on how many states are showing.
            ViewThatFits(in: .horizontal) {
                row.labelStyle(ToolbarLabelStyle(isNarrow: false))
                row.labelStyle(ToolbarLabelStyle(isNarrow: true))
            }
        }
        .padding(.horizontal, 20)
    }

    private var row: some View {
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
            SnapshotsMenu()
            HistoryButtons()
            Spacer(minLength: 12)
            if midi.isMapping {
                Toggle("Pick Up", isOn: Binding(get: { midi.picksUp }, set: { midi.picksUp = $0 }))
                    .toggleStyle(.checkbox).font(.system(size: 11)).fixedSize()
                    .help("A Knob Moves A Level Only Once It Reaches It, So Nothing Jumps")
                Text(midi.learning == nil ? "Click a Control" : "Move a Knob or Fader").caption(Theme.gold)
            }
            MixerStatus()
            if !keysAllowed {
                ChromeButton(symbol: "keyboard", hint: "Volume Keys") { keysAllowed = VolumeKeys.start(mixer, prompt: true) }
            }
            ChromeButton(symbol: isHorizontal ? "rectangle.split.1x2" : "rectangle.split.3x1",
                         hint: isHorizontal ? "Upright Faders" : "Flat Faders") { isHorizontal.toggle() }
            ChromeButton(symbol: "pianokeys", hint: "MIDI", isLit: midi.isMapping) { midi.isMapping.toggle() }
        }
    }
}

struct MixerWindow: View {
    @Environment(Mixer.self) private var mixer
    @State private var keysAllowed = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MixerToolbar(keysAllowed: $keysAllowed)
            MixerPage()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .disabled(!mixer.connected)
        }
        .padding(.top, 34)
        .frame(minWidth: 860, minHeight: 560)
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
