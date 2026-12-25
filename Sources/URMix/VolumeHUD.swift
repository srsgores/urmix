import AppKit
import SwiftUI

/// The level display that appears while the volume keys are in use, standing in for the system's own,
/// which no longer shows because URMix takes the keys. One per display, upright on upright displays.
@MainActor
final class VolumeHUD {
    static let shared = VolumeHUD()

    /// What the displays watch to know whether to be on screen.
    @Observable final class Presence {
        var isShown = false
    }

    /// Panels by the frame of the display they were built for, so a changed arrangement rebuilds them.
    private var panels: [String: NSPanel] = [:]
    private let presence = Presence()
    private var dismissal: DispatchWorkItem?

    func show(for mixer: Mixer) {
        let screens = NSScreen.screens
        let wanted = Set(screens.map { NSStringFromRect($0.frame) })
        for (key, panel) in panels where !wanted.contains(key) {
            panel.orderOut(nil)
            panels[key] = nil
        }
        for screen in screens {
            let key = NSStringFromRect(screen.frame)
            let panel = panels[key] ?? makePanel(mixer, isVertical: screen.frame.height > screen.frame.width)
            panels[key] = panel
            // Top right, where the system puts its own.
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: screen.frame.maxX - panel.frame.width, y: visible.maxY - panel.frame.height - 30))
            panel.orderFrontRegardless()
        }
        // A turn of the run loop later, so a panel that has only just come forward draws its resting state first.
        DispatchQueue.main.async { self.presence.isShown = true }
        dismissal?.cancel()
        let dismissal = DispatchWorkItem { [weak self] in
            guard let self else { return }
            presence.isShown = false
            // Taken off screen once the exit has played, unless a key press brought it back meanwhile.
            DispatchQueue.main.asyncAfter(deadline: .now() + VolumeHUDView.exit + 0.05) {
                if !self.presence.isShown { for panel in self.panels.values { panel.orderOut(nil) } }
            }
        }
        self.dismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: dismissal)
    }

    private func makePanel(_ mixer: Mixer, isVertical: Bool) -> NSPanel {
        let content = NSHostingView(rootView: VolumeHUDView(isVertical: isVertical).environment(mixer).environment(presence))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = content
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }
}

struct VolumeHUDView: View {
    let isVertical: Bool
    @Environment(Mixer.self) private var mixer
    @Environment(VolumeHUD.Presence.self) private var presence

    /// It appears at once, so the keys feel immediate, and fades away when left alone.
    static let exit = 0.35
    /// Gap kept between the display and the screen edge once it has arrived.
    private static let margin: CGFloat = 28
    private static let curve = (0.23, 1.0, 0.32, 1.0)


    var body: some View {
        let level = mixer.get(.master)
        let isMuted = mixer.value(Param(id: ID.outputMute)) == 1
        let fraction = CGFloat(level) / 127
        let symbol = isMuted || level == 0 ? "speaker.slash.fill"
            : fraction < 0.4 ? "speaker.wave.1.fill" : fraction < 0.75 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        // Upright it is a slim column: a shorter bar and the number stacked over its unit.
        let length: CGFloat = isVertical ? 120 : 190
        let stack = isVertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        stack {
            // Upright, the bar fills from the bottom, so the number sits above it and the speaker below.
            if isVertical { value(level) }
            if !isVertical { icon(symbol, isMuted: isMuted) }
            ZStack(alignment: isVertical ? .bottom : .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule().fill(isMuted ? Theme.dim : Theme.gold)
                    .frame(width: isVertical ? nil : length * fraction, height: isVertical ? length * fraction : nil)
            }
            .frame(width: isVertical ? 5 : length, height: isVertical ? length : 6)
            .animation(.timingCurve(Self.curve.0, Self.curve.1, Self.curve.2, Self.curve.3, duration: 0.14), value: level)
            if isVertical { icon(symbol, isMuted: isMuted) }
            if !isVertical { value(level) }
        }
        // Upright, the panel hugs its contents: the space inside it is what made it look oversized.
        .padding(.horizontal, isVertical ? 5 : 18).padding(.vertical, isVertical ? 8 : 12)
        .glassEffect(.regular, in: .rect(cornerRadius: isVertical ? 14 : 22))
        .padding(8)
        .padding(.trailing, Self.margin)
        .opacity(presence.isShown ? 1 : 0)
        .animation(presence.isShown ? nil : .easeOut(duration: Self.exit), value: presence.isShown)
        .preferredColorScheme(.dark)
    }

    private func icon(_ symbol: String, isMuted: Bool) -> some View {
        Image(systemName: symbol).font(.system(size: isVertical ? 13 : 15)).foregroundStyle(isMuted ? Theme.red : Theme.text)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: isVertical ? 18 : 24, height: isVertical ? 14 : 18)
    }

    private func value(_ level: Int) -> some View {
        let stack = isVertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 3))
        return stack {
            Text(readout(level)).font(.system(size: isVertical ? 11 : 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
            Text("dB").font(.system(size: isVertical ? 8.5 : 10, weight: .medium)).foregroundStyle(Theme.dim)
        }
        .lineLimit(1).fixedSize()
        // Upright, only as wide as the widest reading it can show, so the number sets the panel's width.
        .frame(width: isVertical ? 32 : 62, alignment: isVertical ? .center : .trailing)
    }
}
