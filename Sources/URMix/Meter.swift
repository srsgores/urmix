import SwiftUI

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
        if self.source != source {
            self.source = source
            sourceChanged()
        }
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

    /// Called before the refresh that first shows another source: forget what belonged to the old one.
    func sourceChanged() {}
}

/// The live level in decibels as a number, coloured as it nears clipping. Blank when silent.
/// Once the level has clipped it stays red until clicked.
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
    private var shownClipped = false
    private var isClipped = false {
        didSet {
            guard isClipped != oldValue else { return }
            toolTip = isClipped ? "Clipped. Click To Clear" : "Live Level"
            lastUpdate = .distantPast
        }
    }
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
        toolTip = "Live Level"
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 26, height: 11)
    }

    /// Only a clipped number has anything to click; otherwise the lane underneath gets the mouse.
    override func hitTest(_ point: NSPoint) -> NSView? {
        isClipped ? super.hitTest(point) : nil
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        isClipped = false
        refresh()
    }

    override func sourceChanged() {
        isClipped = false
        lastUpdate = .distantPast
    }

    override func refresh() {
        guard let live else { return }
        text.frame = bounds
        let level = live.level(source)
        if level >= -0.1 { isClipped = true }
        // A number is read, not watched: a few updates a second is plenty, and redrawing text is the costly part.
        // Losing the device is announced only once, so that is never put off.
        let now = Date()
        guard live.isEmpty || now.timeIntervalSince(lastUpdate) > 0.3 else { return }
        // The device's own noise floor sits near -80; below that there is nothing worth a number.
        let isSilent = level <= -75
        let rounded = isSilent ? Int.min + 1 : Int(level.rounded())
        guard rounded != shown || isClipped != shownClipped else { return }
        shown = rounded
        shownClipped = isClipped
        lastUpdate = now
        // A latched clip needs something to see and click even in silence.
        text.string = isSilent ? (isClipped ? "Clip" : "") : "\(rounded)".replacingOccurrences(of: "-", with: "−")
        text.foregroundColor = NSColor(isClipped || rounded >= 0 ? Theme.red : rounded >= -6 ? Theme.gold : Theme.dim).cgColor
    }
}

final class MeterView: LiveView {
    private let picture = CALayer(), bar = CAGradientLayer(), shade = CALayer(), line = CALayer(), holdLine = CALayer()
    var isHorizontal = false { didSet { if isHorizontal != oldValue { quietUpdates = 0 } } }
    private var quietUpdates = 0
    private var drawnSize = CGSize.zero
    /// The highest recent level as a fraction of the scale, when it was reached, and when it was last worked out.
    private var held: CGFloat = 0
    private var heldSince: CFTimeInterval = 0
    private var lastRefresh: CFTimeInterval = 0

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
        holdLine.backgroundColor = .white
        holdLine.opacity = 0
        let still: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        picture.actions = still
        bar.actions = still
        for sublayer in [picture, bar, shade, holdLine, line] { layer.addSublayer(sublayer) }
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func sourceChanged() {
        held = 0
        quietUpdates = 0
    }

    override func refresh() {
        guard let live else { return }
        let size = bounds.size
        let level = live.level(source)
        let fraction = CGFloat(Wire.position(decibels: Double(level)))
        // The peak stands for 1.5 seconds, then falls at one full scale a second. It goes at once with the device.
        let now = CACurrentMediaTime()
        if live.isEmpty { held = 0 }
        if fraction >= held {
            held = fraction
            heldSince = now
        } else if now - heldSince > 1.5 {
            held = max(fraction, held - CGFloat(now - lastRefresh))
        }
        lastRefresh = now
        let isHolding = held > fraction
        // Most lanes are silent most of the time. Once a silent meter's picture has scrolled away
        // there is nothing left to draw, so stop touching its layers until sound or a resize returns.
        quietUpdates = level <= -75 && !isHolding && size == drawnSize ? quietUpdates + 1 : 0
        guard quietUpdates <= Live.columns * 2 else { return }
        drawnSize = size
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
            holdLine.frame = CGRect(x: size.width * held - 1, y: 0, width: 1, height: size.height)
        } else {
            let rise = size.height * fraction
            shade.frame = CGRect(x: 0, y: rise, width: size.width, height: size.height - rise)
            line.frame = CGRect(x: 0, y: rise - 0.75, width: size.width, height: 1.5)
            holdLine.frame = CGRect(x: 0, y: size.height * held - 1, width: size.width, height: 1)
        }
        line.opacity = fraction > 0 ? 0.9 : 0
        holdLine.opacity = isHolding ? 0.55 : 0
        CATransaction.commit()
    }
}
