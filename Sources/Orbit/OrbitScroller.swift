import AppKit

/// Orbit's scroll bar: a thin accent line that grows into a grip under the pointer. While it's dragged it can show
/// where you are (a letter, a month), and it marks where the selected rows sit in the whole list.
///
/// It looks the same with a mouse or a trackpad: macOS's always-on track (what a mouse gets) would be the only opaque
/// strip on Orbit's translucent windows, and its overlay style hides the bar the selection marks live on.
final class OrbitScroller: NSScroller {
    /// What the top of the view shows, for the bubble while dragging: a big label and a small one.
    var index: (() -> (String, String)?)?
    /// The selected stretches of the list, as fractions from 0 (top) to 1 (bottom).
    var marks: (() -> [ClosedRange<CGFloat>])?

    private var grow: CGFloat = 0
    private lazy var tween = Tween { [weak self] v in self?.grow = v; self?.needsDisplay = true }
    private var area: NSTrackingArea?
    /// Where in the knob the pointer holds it, while dragging.
    private var grip: CGFloat?
    private var bubble: RailBubble?

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(styleChanged),
                                               name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// A gutter just wide enough for the grip; nothing is drawn in it at rest but the line.
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { Theme.s(12) }
    override var scrollerStyle: NSScroller.Style { get { .legacy } set { super.scrollerStyle = .legacy } }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var knobProportion: CGFloat { didSet { needsDisplay = true; updateEdge() } }
    override var doubleValue: Double { didSet { needsDisplay = true; if grip != nil { showBubble() }; updateEdge() } }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); updateEdge() }

    /// Once scrolled, what leaves at the top fades out over a short distance instead of being cut mid-line, and
    /// nothing shows under a floating header (a list's column titles): AppKit lays rows out beneath it.
    private func updateEdge() {
        guard let clip = (superview as? NSScrollView)?.contentView else { return }
        clip.fadeEdges(top: knobProportion < 0.999 && doubleValue > 0.0005 ? Theme.s(16) : 0)
    }

    /// A trackpad came or went: macOS moves scroll views to its preferred style; keep this one.
    @objc private func styleChanged() {
        DispatchQueue.main.async { [weak self] in (self?.superview as? NSScrollView)?.scrollerStyle = .legacy }
    }

    // MARK: Geometry

    private var slot: NSRect { bounds.insetBy(dx: 0, dy: Theme.s(4)) }

    private var knob: NSRect {
        let s = slot
        let h = min(s.height, max(Theme.s(28), s.height * knobProportion))
        let w = Theme.s(3) + (Theme.s(8) - Theme.s(3)) * grow
        return NSRect(x: bounds.midX - w / 2, y: s.minY + (s.height - h) * CGFloat(doubleValue), width: w, height: h)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard knobProportion < 1 else { return }
        let t = Theme.current
        let k = knob, s = slot
        if grow > 0.01 { roundedFill(NSRect(x: k.minX, y: s.minY, width: k.width, height: s.height), t.foreground.withAlphaComponent(0.07 * grow), k.width / 2) }
        // The selection: a short tick per selected stretch, a little wider than the line so it reads beside the knob.
        let mw = k.width + Theme.s(2)
        for m in marks?() ?? [] {
            let y0 = s.minY + s.height * m.lowerBound, y1 = s.minY + s.height * m.upperBound
            let h = max(Theme.s(3), y1 - y0)
            roundedFill(NSRect(x: bounds.midX - mw / 2, y: (y0 + y1) / 2 - h / 2, width: mw, height: h), t.accent.withAlphaComponent(0.9), min(mw, h) / 2)
        }
        roundedFill(k, t.accent.withAlphaComponent(0.7 + 0.25 * grow), k.width / 2)
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { tween.animate(to: 1, speed: 0.3) }
    override func mouseExited(with event: NSEvent) { if grip == nil { tween.animate(to: 0, speed: 0.2) } }

    /// On the knob it's held where it was grabbed; on the track it jumps there and keeps following the pointer.
    override func mouseDown(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        let k = knob
        grip = y >= k.minY && y <= k.maxY ? y - k.minY : k.height / 2
        tween.animate(to: 1, speed: 0.3)
        follow(y)
        showBubble()
    }
    override func mouseDragged(with event: NSEvent) { follow(convert(event.locationInWindow, from: nil).y) }
    override func mouseUp(with event: NSEvent) {
        grip = nil
        bubble?.removeFromSuperview()
        bubble = nil
        if !bounds.contains(convert(event.locationInWindow, from: nil)) { tween.animate(to: 0, speed: 0.2) }
    }

    private func follow(_ y: CGFloat) {
        guard let g = grip, let sv = superview as? NSScrollView, let doc = sv.documentView else { return }
        let s = slot, k = knob
        let f = max(0, min(1, (y - g - s.minY) / max(1, s.height - k.height)))
        let clip = sv.contentView
        let lo = -clip.contentInsets.top, hi = doc.frame.height - clip.bounds.height + clip.contentInsets.bottom
        guard hi > lo else { return }
        let top = lo + (hi - lo) * f
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: doc.isFlipped ? top : hi + lo - top))
        sv.reflectScrolledClipView(clip)
    }

    private func showBubble() {
        guard let sv = superview as? NSScrollView, let (big, small) = index?() else { return }
        let b = bubble ?? {
            let v = RailBubble()
            sv.addSubview(v, positioned: .above, relativeTo: nil)
            bubble = v
            return v
        }()
        let size = b.set(big, small)
        let k = convert(knob, to: sv)
        b.frame = NSRect(x: frame.minX - size.width - Theme.s(8), y: k.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// The label beside the grip while it's dragged: "M  15 of 48".
final class RailBubble: NSView {
    private var big = NSAttributedString(), small = NSAttributedString()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.4
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Sets the labels and returns the size they need.
    func set(_ b: String, _ s: String) -> NSSize {
        let t = Theme.current
        big = NSAttributedString(string: b, attributes: [.font: Theme.font(17, .semibold), .foregroundColor: t.text])
        small = NSAttributedString(string: s, attributes: [.font: Theme.font(10.5), .foregroundColor: t.dimText])
        needsDisplay = true
        let pad = Theme.s(12)
        return NSSize(width: ceil(big.size().width + Theme.s(6) + small.size().width) + pad * 2, height: Theme.s(38))
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        roundedFill(r, t.background.blended(withFraction: t.isDark ? 0.14 : 0.03, of: t.isDark ? .white : .black) ?? t.background, Theme.s(10))
        t.border.setStroke()
        NSBezierPath(roundedRect: r, xRadius: Theme.s(10), yRadius: Theme.s(10)).stroke()
        let x = Theme.s(12)
        big.draw(at: NSPoint(x: x, y: (bounds.height - big.size().height) / 2))
        small.draw(at: NSPoint(x: x + big.size().width + Theme.s(6), y: (bounds.height - small.size().height) / 2 + 1))
    }
}

extension NSClipView {
    /// Fades what scrolls out at the top over `top` points and at the bottom over `bottom`; 0 is a plain edge. A faded
    /// edge first keeps `gap` points fully clear (room for a button). Nothing shows under a floating header (a list's
    /// column titles), which AppKit lays rows out beneath.
    func fadeEdges(top: CGFloat, bottom: CGFloat = 0, gap: CGFloat = 0) {
        guard top > 0 || bottom > 0 else {
            if layer?.mask != nil { layer?.mask = nil }
            return
        }
        wantsLayer = true
        guard let layer else { return }
        let m = layer.mask as? CAGradientLayer ?? CAGradientLayer()
        let h = max(1, layer.bounds.height), inset = contentInsets.top
        func at(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(max(0, min(1, y / h)))) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        m.frame = layer.bounds
        let clear = NSColor.clear.cgColor, solid = NSColor.black.cgColor
        let t0 = top > 0 ? clear : solid, b0 = bottom > 0 ? clear : solid
        let gt = top > 0 ? gap : 0, gb = bottom > 0 ? gap : 0
        m.colors = [t0, t0, solid, solid, b0, b0]
        m.locations = [0, at(inset + gt), at(inset + gt + top), at(h - gb - bottom), at(h - gb), 1]
        // Unit space follows the layer's geometry: in a flipped one y = 0 is the top.
        let down = layer.contentsAreFlipped()
        m.startPoint = CGPoint(x: 0.5, y: down ? 0 : 1)
        m.endPoint = CGPoint(x: 0.5, y: down ? 1 : 0)
        if layer.mask !== m { layer.mask = m }
        CATransaction.commit()
    }
}

/// In place of a scroll bar: a round chevron at the bottom while more is below, and at the top once scrolled.
/// What runs under them fades out; a click turns a page.
final class ScrollHint: NSView {
    let down: Bool
    var onClick: (() -> Void)?
    private var hover = false { didSet { needsDisplay = true } }
    private(set) var shown = false

    init(down: Bool) {
        self.down = down
        super.init(frame: .zero)
        alphaValue = 0
        toolTip = down ? "Scroll Down" : "Scroll Up"
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        Anim.run(0.18) { animator().alphaValue = on ? 1 : 0 }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() } }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        guard let g = NSImage.symbol(down ? "chevron.down.circle" : "chevron.up.circle", 19, .light)?.tinted(hover ? t.text : t.dimText) else { return }
        g.draw(in: NSRect(x: bounds.midX - g.size.width / 2, y: bounds.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

extension NSScrollView {
    /// Turns a page up or down, eased.
    func page(down: Bool) {
        guard let doc = documentView else { return }
        let clip = contentView
        let step = max(Theme.s(40), clip.bounds.height - Theme.s(64))
        let maxY = max(0, doc.frame.height - clip.bounds.height)
        let y = max(0, min(maxY, clip.bounds.minY + (down ? step : -step)))
        Anim.run(0.32, { clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y)) }, done: { [weak self] in self?.reflectScrolledClipView(clip) })
    }

    /// Puts Orbit's scroll bar on this view's vertical axis.
    @discardableResult func orbitScroller() -> OrbitScroller {
        let s = OrbitScroller()
        verticalScroller = s
        scrollerStyle = .legacy
        return s
    }
}
