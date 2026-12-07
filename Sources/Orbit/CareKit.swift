import AppKit
import OrbitCore

// Mac Care's own parts: a planet for each tool that turns while the tool works, the list you tick items in after a
// scan, the bar that says what will happen, chips, and the sheet that asks before anything is removed.

// MARK: Bodies

/// Each tool is a body in orbit.
enum CelestialBody: String, CaseIterable {
    case earth, comet, saturn, jupiter, mars, moon, sun
    var name: String { rawValue.capitalized }
    fileprivate var startPhase: CGFloat {
        switch self { case .earth: 0.1; case .comet: 0.3; case .saturn: 0.55; case .jupiter: 0.2; case .mars: 0.7; case .moon: 0.45; case .sun: 0 }
    }
}

/// A body that turns while `spinning`; still otherwise. With Reduce Motion on it stays still and shows a ring instead.
final class BodyView: NSView {
    var body: CelestialBody { didSet { needsDisplay = true } }
    var spinning = false { didSet { if spinning != oldValue { sync() } } }
    /// Turns per second.
    var speed: CGFloat = 0.42
    private var phase: CGFloat
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    override var isFlipped: Bool { true }

    init(_ body: CelestialBody) {
        self.body = body
        phase = body.startPhase
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sync() }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func sync() {
        let run = spinning && window != nil && !reduceMotion
        if run, timer == nil {
            last = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !run {
            timer?.invalidate()
            timer = nil
        }
        needsDisplay = true
    }

    private func tick() {
        let now = CACurrentMediaTime()
        phase += CGFloat(now - last) * speed
        if phase > 1000 { phase -= 1000 }
        last = now
        if !isHiddenOrHasHiddenAncestor { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        BodyPainter.draw(body, in: bounds, phase: phase, busy: spinning)
        if spinning, reduceMotion {
            let side = min(bounds.width, bounds.height)
            let p = NSBezierPath(ovalIn: NSRect(x: bounds.midX - side / 2 + 1, y: bounds.midY - side / 2 + 1, width: side - 2, height: side - 2))
            p.lineWidth = max(1, side * 0.04)
            Theme.current.accent.withAlphaComponent(0.8).setStroke()
            p.stroke()
        }
    }
}

enum BodyPainter {
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    private static let tau = CGFloat.pi * 2

    static func draw(_ b: CelestialBody, in box: NSRect, phase: CGFloat, busy: Bool) {
        let side = min(box.width, box.height)
        let c = NSPoint(x: box.midX, y: box.midY)
        switch b {
        case .saturn:
            let r = side * 0.27
            ring(c, r, phase, back: true)
            sphere(b, c, r, phase)
            ring(c, r, phase, back: false)
        case .comet:
            let r = side * 0.22
            let nc = NSPoint(x: c.x - side * 0.15, y: c.y + side * 0.15)
            tail(nc, r, side, phase, busy)
            sphere(b, nc, r, phase)
        case .sun:
            let r = side * 0.29
            corona(c, r, phase, busy)
            sphere(b, c, r, phase)
        default:
            sphere(b, c, side * 0.38, phase)
        }
    }

    private static func colors(_ b: CelestialBody) -> (NSColor, NSColor, NSColor) {
        switch b {
        case .earth: (rgb(0.36, 0.68, 1.0), rgb(0.07, 0.26, 0.76), rgb(0.30, 0.62, 1.0))
        case .comet: (rgb(0.88, 0.98, 1.0), rgb(0.32, 0.66, 0.96), rgb(0.55, 0.88, 1.0))
        case .saturn: (rgb(1.0, 0.89, 0.62), rgb(0.84, 0.60, 0.30), rgb(1.0, 0.80, 0.45))
        case .jupiter: (rgb(0.99, 0.89, 0.76), rgb(0.80, 0.55, 0.38), rgb(1.0, 0.72, 0.50))
        case .mars: (rgb(1.0, 0.56, 0.32), rgb(0.70, 0.20, 0.11), rgb(1.0, 0.45, 0.25))
        case .moon: (rgb(0.92, 0.92, 0.95), rgb(0.52, 0.53, 0.60), rgb(0.80, 0.82, 0.92))
        case .sun: (rgb(1.0, 0.98, 0.74), rgb(1.0, 0.60, 0.16), rgb(1.0, 0.70, 0.25))
        }
    }

    private static func sphere(_ b: CelestialBody, _ c: NSPoint, _ r: CGFloat, _ phase: CGFloat) {
        let rect = NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        let circle = NSBezierPath(ovalIn: rect)
        let (top, bottom, glow) = colors(b)

        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = glow.withAlphaComponent(b == .sun ? 0.9 : 0.5)
        sh.shadowBlurRadius = r * (b == .sun ? 0.9 : 0.45)
        sh.shadowOffset = .zero
        sh.set()
        bottom.setFill()
        circle.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        circle.addClip()
        if b == .sun {
            NSGradient(colors: [top, rgb(1.0, 0.86, 0.40), bottom])?.draw(fromCenter: NSPoint(x: c.x - r * 0.15, y: c.y - r * 0.15), radius: 0,
                                                                         toCenter: c, radius: r, options: [.drawsAfterEndingLocation])
        } else {
            NSGradient(starting: top, ending: bottom)?.draw(from: NSPoint(x: c.x - r * 0.4, y: c.y - r), to: NSPoint(x: c.x + r * 0.4, y: c.y + r), options: [])
        }
        surface(b, c, r, phase)
        if b != .sun {
            // Lit from the top left: a soft highlight, and the far side in shadow.
            NSGradient(colors: [NSColor.white.withAlphaComponent(0.42), NSColor.white.withAlphaComponent(0)])?
                .draw(fromCenter: NSPoint(x: c.x - r * 0.4, y: c.y - r * 0.45), radius: 0, toCenter: NSPoint(x: c.x - r * 0.4, y: c.y - r * 0.45), radius: r * 0.95, options: [])
            NSGradient(colors: [NSColor.black.withAlphaComponent(0), NSColor.black.withAlphaComponent(0.55)])?
                .draw(fromCenter: NSPoint(x: c.x - r * 0.3, y: c.y - r * 0.3), radius: r * 0.5, toCenter: NSPoint(x: c.x - r * 0.12, y: c.y - r * 0.12), radius: r * 1.4,
                      options: [.drawsAfterEndingLocation])
        }
        NSGraphicsContext.restoreGraphicsState()

        circle.lineWidth = max(0.5, r * 0.035)
        NSColor.white.withAlphaComponent(b == .sun ? 0.25 : 0.16).setStroke()
        circle.stroke()
    }

    /// Features on the surface, carried round as the body turns.
    private static func surface(_ b: CelestialBody, _ c: NSPoint, _ r: CGFloat, _ phase: CGFloat) {
        func spot(_ lon: CGFloat, _ lat: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor, spin: CGFloat = 1) {
            let a = (lon + phase * spin) * tau
            let z = cos(a)
            guard z > -0.2 else { return }
            let x = c.x + r * sin(a) * cos(lat)
            let y = c.y - r * sin(lat)
            let fw = w * r * max(0.12, z), fh = h * r
            color.withAlphaComponent(color.alphaComponent * min(1, (z + 0.2) * 2.5)).setFill()
            NSBezierPath(ovalIn: NSRect(x: x - fw / 2, y: y - fh / 2, width: fw, height: fh)).fill()
        }
        func band(_ y0: CGFloat, _ y1: CGFloat, _ color: NSColor, wave: CGFloat, seed: CGFloat) {
            let p = NSBezierPath()
            let steps = 28
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let pt = NSPoint(x: c.x - r + t * r * 2, y: c.y + y0 * r + wave * r * sin(t * 9 + seed + phase * tau * 2))
                if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
            }
            for i in (0...steps).reversed() {
                let t = CGFloat(i) / CGFloat(steps)
                p.line(to: NSPoint(x: c.x - r + t * r * 2, y: c.y + y1 * r + wave * r * sin(t * 7 + seed * 2 - phase * tau * 2)))
            }
            p.close()
            color.setFill()
            p.fill()
        }
        switch b {
        case .earth:
            let land = rgb(0.34, 0.80, 0.46, 0.95), sand = rgb(0.86, 0.76, 0.48, 0.9)
            for (lon, lat, w, h, col) in [(0.0, 0.35, 0.7, 0.55, land), (0.08, -0.15, 0.45, 0.7, land), (0.38, 0.45, 0.9, 0.45, land),
                                          (0.45, 0.05, 0.35, 0.35, sand), (0.62, -0.35, 0.5, 0.5, land), (0.80, 0.2, 0.55, 0.6, land)] as [(CGFloat, CGFloat, CGFloat, CGFloat, NSColor)] {
                spot(lon, lat, w, h, col)
            }
            for (lon, lat) in [(0.2, 0.6), (0.55, -0.1), (0.9, 0.5), (0.7, 0.75)] as [(CGFloat, CGFloat)] {
                spot(lon, lat, 0.7, 0.14, NSColor.white.withAlphaComponent(0.55), spin: 1.3)
            }
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - r * 0.55, y: c.y - r * 1.08, width: r * 1.1, height: r * 0.32)).fill()
        case .comet:
            for (lon, lat) in [(0.1, 0.3), (0.35, -0.25), (0.6, 0.1), (0.85, -0.4)] as [(CGFloat, CGFloat)] {
                spot(lon, lat, 0.45, 0.35, rgb(0.2, 0.5, 0.85, 0.35))
                spot(lon + 0.04, lat + 0.12, 0.3, 0.12, NSColor.white.withAlphaComponent(0.6))
            }
        case .saturn:
            band(-0.55, -0.35, rgb(0.90, 0.70, 0.40, 0.55), wave: 0.02, seed: 0)
            band(-0.1, 0.12, rgb(0.82, 0.58, 0.30, 0.5), wave: 0.03, seed: 2)
            band(0.35, 0.55, rgb(0.92, 0.74, 0.45, 0.45), wave: 0.02, seed: 4)
        case .jupiter:
            band(-0.75, -0.5, rgb(0.74, 0.48, 0.30, 0.6), wave: 0.03, seed: 0)
            band(-0.3, -0.08, rgb(0.70, 0.40, 0.25, 0.7), wave: 0.04, seed: 1)
            band(0.05, 0.2, rgb(0.95, 0.85, 0.70, 0.6), wave: 0.03, seed: 3)
            band(0.3, 0.52, rgb(0.72, 0.44, 0.28, 0.65), wave: 0.04, seed: 5)
            band(0.68, 0.88, rgb(0.78, 0.55, 0.36, 0.5), wave: 0.02, seed: 2)
            spot(0.15, -0.35, 0.42, 0.24, rgb(0.86, 0.34, 0.22, 0.95))
            spot(0.15, -0.35, 0.22, 0.11, rgb(0.98, 0.62, 0.45, 0.8))
        case .mars:
            for (lon, lat, w, h) in [(0.05, 0.1, 0.6, 0.35), (0.3, -0.3, 0.5, 0.3), (0.55, 0.25, 0.7, 0.28), (0.8, -0.1, 0.45, 0.45)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                spot(lon, lat, w, h, rgb(0.48, 0.15, 0.08, 0.5))
            }
            for (lon, lat) in [(0.2, 0.4), (0.68, -0.45)] as [(CGFloat, CGFloat)] { spot(lon, lat, 0.16, 0.14, rgb(0.42, 0.12, 0.06, 0.6)) }
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - r * 0.42, y: c.y - r * 1.06, width: r * 0.84, height: r * 0.28)).fill()
        case .moon:
            for (lon, lat, w) in [(0.0, 0.3, 0.7), (0.3, -0.2, 0.55), (0.6, 0.35, 0.6), (0.85, -0.3, 0.5)] as [(CGFloat, CGFloat, CGFloat)] {
                spot(lon, lat, w, w * 0.75, rgb(0.48, 0.49, 0.56, 0.45))
            }
            for (lon, lat, w) in [(0.12, -0.4, 0.22), (0.25, 0.55, 0.16), (0.45, 0.05, 0.2), (0.72, -0.5, 0.18), (0.9, 0.45, 0.24)] as [(CGFloat, CGFloat, CGFloat)] {
                spot(lon, lat, w, w, rgb(0.40, 0.41, 0.48, 0.7))
                spot(lon - 0.012, lat + 0.04, w * 0.7, w * 0.6, NSColor.white.withAlphaComponent(0.25))
            }
        case .sun:
            for i in 0..<9 {
                let k = CGFloat(i)
                spot(k / 9, sin(k * 1.7) * 0.6, 0.28, 0.2, rgb(1.0, 0.95, 0.65, 0.35), spin: 0.6)
            }
        }
    }

    private static func ring(_ c: NSPoint, _ r: CGFloat, _ phase: CGFloat, back: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: -0.32)
        // The half behind the planet is drawn first, the half in front last.
        let big: CGFloat = r * 4
        ctx.clip(to: back ? CGRect(x: -big, y: -big, width: big * 2, height: big) : CGRect(x: -big, y: 0, width: big * 2, height: big))
        for (scale, width, alpha) in [(CGFloat(1.95), r * 0.20, CGFloat(0.85)), (1.62, r * 0.26, 0.95), (1.32, r * 0.12, 0.55)] {
            let e = NSBezierPath(ovalIn: NSRect(x: -r * scale, y: -r * scale * 0.3, width: r * scale * 2, height: r * scale * 0.6))
            e.lineWidth = width
            rgb(0.96, 0.86, 0.66, alpha * (back ? 0.75 : 1)).setStroke()
            if scale < 1.7 {
                let dash: [CGFloat] = [r * 0.5, r * 0.08]
                e.setLineDash(dash, count: 2, phase: phase * r * 6)
            }
            e.stroke()
        }
        ctx.restoreGState()
    }

    private static func tail(_ nc: NSPoint, _ r: CGFloat, _ side: CGFloat, _ phase: CGFloat, _ busy: Bool) {
        let dir = NSPoint(x: 0.72, y: -0.69)
        let len = side * (0.62 + (busy ? 0.04 * sin(phase * tau * 2) : 0))
        let tip = NSPoint(x: nc.x + dir.x * len, y: nc.y + dir.y * len)
        let perp = NSPoint(x: -dir.y, y: dir.x)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: nc.x + perp.x * r * 1.05, y: nc.y + perp.y * r * 1.05))
        p.curve(to: tip, controlPoint1: NSPoint(x: nc.x + perp.x * r + dir.x * len * 0.4, y: nc.y + perp.y * r + dir.y * len * 0.4),
                controlPoint2: NSPoint(x: tip.x + perp.x * r * 0.3, y: tip.y + perp.y * r * 0.3))
        p.curve(to: NSPoint(x: nc.x - perp.x * r * 1.05, y: nc.y - perp.y * r * 1.05),
                controlPoint1: NSPoint(x: tip.x - perp.x * r * 0.5, y: tip.y - perp.y * r * 0.5),
                controlPoint2: NSPoint(x: nc.x - perp.x * r + dir.x * len * 0.35, y: nc.y - perp.y * r + dir.y * len * 0.35))
        p.close()
        NSGraphicsContext.saveGraphicsState()
        p.addClip()
        NSGradient(colors: [rgb(0.62, 0.92, 1.0, 0.8), rgb(0.45, 0.70, 1.0, 0.35), rgb(0.6, 0.5, 1.0, 0)])?.draw(from: nc, to: tip, options: [])
        NSGraphicsContext.restoreGraphicsState()
        // Sparks drift down the tail.
        for i in 0..<5 {
            let t = (CGFloat(i) / 5 + phase * 0.8).truncatingRemainder(dividingBy: 1)
            let off = sin(CGFloat(i) * 2.3) * r * 0.55 * (1 - t)
            let pt = NSPoint(x: nc.x + dir.x * len * t + perp.x * off, y: nc.y + dir.y * len * t + perp.y * off)
            let s = max(0.8, r * 0.16 * (1 - t))
            NSColor.white.withAlphaComponent(0.85 * (1 - t)).setFill()
            NSBezierPath(ovalIn: NSRect(x: pt.x - s / 2, y: pt.y - s / 2, width: s, height: s)).fill()
        }
    }

    private static func corona(_ c: NSPoint, _ r: CGFloat, _ phase: CGFloat, _ busy: Bool) {
        NSGradient(colors: [rgb(1.0, 0.78, 0.30, 0.55), rgb(1.0, 0.60, 0.20, 0)])?
            .draw(fromCenter: c, radius: r * 0.9, toCenter: c, radius: r * 1.7, options: [])
        let rays = 12
        for i in 0..<rays {
            let a = CGFloat(i) / CGFloat(rays) * tau + phase * tau * 0.25
            let inner = r * 1.08, outer = r * (1.55 + 0.1 * sin(CGFloat(i) * 1.9 + phase * tau))
            let w: CGFloat = 0.12
            let p = NSBezierPath()
            p.move(to: NSPoint(x: c.x + cos(a - w) * inner, y: c.y + sin(a - w) * inner))
            p.line(to: NSPoint(x: c.x + cos(a) * outer, y: c.y + sin(a) * outer))
            p.line(to: NSPoint(x: c.x + cos(a + w) * inner, y: c.y + sin(a + w) * inner))
            p.close()
            rgb(1.0, 0.80, 0.32, i % 2 == 0 ? 0.55 : 0.35).setFill()
            p.fill()
        }
    }
}

// MARK: Choosing after a scan

/// Groups with a checkbox each (ticking it ticks all its rows) and rows with their own: what to remove and what to keep.
final class CheckList: NSScrollView {
    struct Badge {
        var text: String
        var color: NSColor
    }
    struct Row {
        var id: String
        var title: String
        var subtitle = ""
        var trailing = ""
        var icon: NSImage?
        /// A file whose icon is fetched when the row first shows.
        var iconPath: String?
        var symbol: String?
        var badges: [Badge] = []
        var checkable = true
        var checked = false
        var dim = false
        var bytes: Int64 = 0
    }
    struct Group {
        var id: String
        var title: String
        var subtitle = ""
        var trailing = ""
        var badge: Badge?
        var symbol: String?
        var icon: NSImage?
        var rows: [Row] = []
        var expanded = true
        /// Used when there are no rows to tick.
        var checked = false
        var checkable = true
    }

    var groups: [Group] = [] { didSet { reflow() } }
    var showHeaders = true { didSet { reflow() } }
    var rowHeight: CGFloat = 46
    var headerHeight: CGFloat = 62
    var emptyText = "" { didSet { doc.needsDisplay = true } }
    /// Something was ticked or unticked by hand.
    var onChange: (() -> Void)?
    var onSelect: ((Int, Int?) -> Void)?
    var onOpen: ((Int, Int) -> Void)?
    var menuFor: ((Int, Int?) -> NSMenu?)?
    private(set) var selected: (g: Int, r: Int?)?

    fileprivate enum Line { case header(Int), row(Int, Int) }
    fileprivate var lines: [Line] = []
    fileprivate var tops: [CGFloat] = []
    private let doc = Doc()

    override init(frame: NSRect) {
        super.init(frame: frame)
        documentView = doc
        doc.owner = self
        drawsBackground = false
        hasVerticalScroller = true
        orbitScroller()
        autohidesScrollers = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func reflow() {
        lines = []
        tops = []
        var y: CGFloat = 4
        for (gi, g) in groups.enumerated() {
            if showHeaders {
                lines.append(.header(gi)); tops.append(y); y += headerHeight + 6
            }
            if g.expanded || !showHeaders {
                for ri in g.rows.indices { lines.append(.row(gi, ri)); tops.append(y); y += rowHeight }
                if showHeaders, !g.rows.isEmpty { y += 8 }
            }
        }
        if let s = selected, !groups.indices.contains(s.g) || (s.r.map { !groups[s.g].rows.indices.contains($0) } ?? false) { selected = nil }
        contentHeight = y + 8
        needsLayout = true
        doc.needsDisplay = true
    }
    private var contentHeight: CGFloat = 0

    override func layout() {
        super.layout()
        doc.frame = NSRect(x: 0, y: 0, width: contentSize.width, height: max(contentSize.height, contentHeight))
    }

    // Ticks.
    func state(_ g: Int) -> NSControl.StateValue {
        let rows = groups[g].rows.filter(\.checkable)
        if rows.isEmpty { return groups[g].checked ? .on : .off }
        let n = rows.filter(\.checked).count
        return n == 0 ? .off : n == rows.count ? .on : .mixed
    }
    /// Ticks rows (and groups without rows) by a rule; nil leaves one as it is.
    func tick(_ rule: (Group, Row?) -> Bool?) {
        var gs = groups
        for gi in gs.indices {
            if gs[gi].rows.isEmpty { if let v = rule(gs[gi], nil), gs[gi].checkable { gs[gi].checked = v } }
            for ri in gs[gi].rows.indices where gs[gi].rows[ri].checkable {
                if let v = rule(gs[gi], gs[gi].rows[ri]) { gs[gi].rows[ri].checked = v }
            }
        }
        groups = gs
    }
    var checkedRows: [Row] { groups.flatMap { $0.rows.filter { $0.checkable && $0.checked } } }
    var uncheckedRows: [Row] { groups.flatMap { $0.rows.filter { $0.checkable && !$0.checked } } }
    var checkedBytes: Int64 { checkedRows.reduce(0) { $0 + $1.bytes } }

    fileprivate func toggle(_ line: Line) {
        switch line {
        case .header(let g):
            guard groups[g].checkable else { return }
            let on = state(g) != .on
            var gr = groups[g]
            gr.checked = on
            for i in gr.rows.indices where gr.rows[i].checkable { gr.rows[i].checked = on }
            groups[g] = gr
        case .row(let g, let r):
            guard groups[g].rows[r].checkable else { return }
            groups[g].rows[r].checked.toggle()
        }
        Haptics.shared.snap()
        onChange?()
    }

    fileprivate func select(_ line: Line?) {
        switch line {
        case .header(let g)?: selected = (g, nil)
        case .row(let g, let r)?: selected = (g, r)
        case nil: selected = nil
        }
        doc.needsDisplay = true
        if let s = selected {
            onSelect?(s.g, s.r)
            if let i = lineIndex(of: s) { doc.scrollToVisible(NSRect(x: 0, y: tops[i] - 4, width: 10, height: height(lines[i]) + 8)) }
        }
    }
    fileprivate func lineIndex(of s: (g: Int, r: Int?)) -> Int? {
        lines.firstIndex { l in
            switch l {
            case .header(let g): return s.r == nil && g == s.g
            case .row(let g, let r): return g == s.g && r == s.r
            }
        }
    }
    fileprivate func height(_ l: Line) -> CGFloat { if case .header = l { return headerHeight } else { return rowHeight } }

    func expand(_ g: Int, _ on: Bool) { guard groups.indices.contains(g) else { return }; groups[g].expanded = on }

    /// Selects the row with this id, opening its group.
    func selectRow(id: String) {
        for (gi, g) in groups.enumerated() {
            guard let ri = g.rows.firstIndex(where: { $0.id == id }) else { continue }
            if showHeaders, !g.expanded { groups[gi].expanded = true }
            layoutSubtreeIfNeeded()
            select(.row(gi, ri))
            return
        }
    }
    var selectedRow: Row? { selected.flatMap { s in s.r.flatMap { groups[safe: s.g]?.rows[safe: $0] } } }

    // MARK: Drawing

    fileprivate static let icons = NSCache<NSString, NSImage>()
    fileprivate static var loading = Set<String>()

    final class Doc: NSView {
        weak var owner: CheckList?
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        private func line(at p: NSPoint) -> Int? {
            guard let o = owner else { return nil }
            var lo = 0, hi = o.tops.count - 1, hit: Int?
            while lo <= hi {
                let mid = (lo + hi) / 2
                if o.tops[mid] <= p.y { hit = mid; lo = mid + 1 } else { hi = mid - 1 }
            }
            guard let i = hit, p.y <= o.tops[i] + o.height(o.lines[i]) else { return nil }
            return i
        }

        private func checkZone(_ l: Line) -> ClosedRange<CGFloat> {
            guard let o = owner else { return 0...0 }
            switch l {
            case .header: return 0...44
            case .row: let x = o.showHeaders ? 30.0 : 4.0; return x...(x + 34)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard let o = owner else { return }
            window?.makeFirstResponder(self)
            let p = convert(event.locationInWindow, from: nil)
            guard let i = line(at: p) else { return }
            let l = o.lines[i]
            if checkZone(l).contains(p.x) {
                if case .header(let g) = l, !o.groups[g].checkable { } else { o.toggle(l); return }
            }
            switch l {
            case .header(let g):
                o.select(l)
                if !o.groups[g].rows.isEmpty { o.groups[g].expanded.toggle() }
            case .row(let g, let r):
                o.select(l)
                if event.clickCount == 2 { o.onOpen?(g, r) }
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let o = owner, let i = line(at: convert(event.locationInWindow, from: nil)) else { return nil }
            o.select(o.lines[i])
            switch o.lines[i] {
            case .header(let g): return o.menuFor?(g, nil)
            case .row(let g, let r): return o.menuFor?(g, r)
            }
        }

        override func keyDown(with event: NSEvent) {
            guard let o = owner else { return }
            let cur = o.selected.flatMap { o.lineIndex(of: $0) }
            switch event.keyCode {
            case 49: if let c = cur { o.toggle(o.lines[c]) }                        // space
            case 125: o.select(o.lines[safe: min(o.lines.count - 1, (cur ?? -1) + 1)])   // down
            case 126: o.select(o.lines[safe: max(0, (cur ?? 1) - 1)])                    // up
            case 124: if case .header(let g)? = cur.map({ o.lines[$0] }) { o.expand(g, true) }
            case 123: if case .header(let g)? = cur.map({ o.lines[$0] }) { o.expand(g, false) }
            case 36: if case .row(let g, let r)? = cur.map({ o.lines[$0] }) { o.onOpen?(g, r) }
            default: super.keyDown(with: event)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let o = owner else { return }
            let t = Theme.current
            if o.lines.isEmpty, !o.emptyText.isEmpty {
                let a: [NSAttributedString.Key: Any] = [.font: Theme.font(13), .foregroundColor: t.dimText]
                let s = (o.emptyText as NSString).size(withAttributes: a)
                (o.emptyText as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: 60), withAttributes: a)
                return
            }
            for (i, l) in o.lines.enumerated() {
                let top = o.tops[i], h = o.height(l)
                guard top + h >= dirtyRect.minY, top <= dirtyRect.maxY else { continue }
                switch l {
                case .header(let g): drawHeader(g, NSRect(x: 4, y: top, width: bounds.width - 8, height: h))
                case .row(let g, let r): drawRow(g, r, NSRect(x: o.showHeaders ? 30 : 4, y: top, width: bounds.width - (o.showHeaders ? 34 : 8), height: h))
                }
            }
        }

        private func checkbox(_ r: NSRect, _ state: NSControl.StateValue, enabled: Bool) {
            let t = Theme.current
            guard enabled else { return }
            if state == .off {
                let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 5, yRadius: 5)
                p.lineWidth = 1.5
                t.foreground.withAlphaComponent(0.35).setStroke()
                p.stroke()
                return
            }
            gradientFill(r, radius: 5)
            let p = NSBezierPath()
            if state == .on {
                p.move(to: NSPoint(x: r.minX + r.width * 0.26, y: r.midY + 0.5))
                p.line(to: NSPoint(x: r.minX + r.width * 0.44, y: r.maxY - r.height * 0.28))
                p.line(to: NSPoint(x: r.maxX - r.width * 0.24, y: r.minY + r.height * 0.3))
            } else {
                p.move(to: NSPoint(x: r.minX + r.width * 0.28, y: r.midY))
                p.line(to: NSPoint(x: r.maxX - r.width * 0.28, y: r.midY))
            }
            p.lineWidth = 2
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            t.onAccent.setStroke()
            p.stroke()
        }

        /// Draws a badge ending at `right` (a small dot in its color, then quiet text); returns where the next one should end.
        private func pill(_ b: Badge, right: CGFloat, midY: CGFloat) -> CGFloat {
            let a: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: Theme.current.dimText]
            let s = (b.text as NSString).size(withAttributes: a)
            let x = right - s.width
            (b.text as NSString).draw(at: NSPoint(x: x, y: midY - s.height / 2), withAttributes: a)
            b.color.setFill()
            NSBezierPath(ovalIn: NSRect(x: x - 10, y: midY - 3, width: 6, height: 6)).fill()
            return x - 22
        }

        private func image(for row: Row) -> NSImage? {
            if let i = row.icon { return i }
            if let s = row.symbol { return NSImage.symbol(s, 13)?.tinted(Theme.current.dimText) }
            guard let p = row.iconPath else { return nil }
            if let i = CheckList.icons.object(forKey: p as NSString) { return i }
            if !CheckList.loading.contains(p) {
                CheckList.loading.insert(p)
                let px = 52 * (window?.backingScaleFactor ?? 2) / 2
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let icon = NSWorkspace.shared.icon(forFile: p)
                    var r = NSRect(x: 0, y: 0, width: px * 2, height: px * 2)
                    let small = icon.cgImage(forProposedRect: &r, context: nil, hints: nil).map { NSImage(cgImage: $0, size: NSSize(width: px, height: px)) } ?? icon
                    DispatchQueue.main.async {
                        CheckList.icons.setObject(small, forKey: p as NSString)
                        CheckList.loading.remove(p)
                        self?.needsDisplay = true
                    }
                }
            }
            return nil
        }

        private func drawHeader(_ gi: Int, _ r: NSRect) {
            guard let o = owner else { return }
            let t = Theme.current
            let g = o.groups[gi]
            let isSel = o.selected.map { $0.g == gi && $0.r == nil } ?? false
            roundedFill(r, t.card, 12)
            if isSel { roundedFill(r, t.selectionFill.withAlphaComponent(0.5), 12) }
            checkbox(NSRect(x: r.minX + 14, y: r.midY - 9, width: 18, height: 18), o.state(gi), enabled: g.checkable)
            var x = r.minX + (g.checkable ? 44 : 16)
            if !g.rows.isEmpty, let ch = NSImage.symbol(g.expanded ? "chevron.down" : "chevron.right", 10, .semibold)?.tinted(t.dimText) {
                ch.draw(in: NSRect(x: x, y: r.midY - ch.size.height / 2, width: ch.size.width, height: ch.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += 18
            }
            if let icon = g.icon {
                icon.draw(in: NSRect(x: x, y: r.midY - 15, width: 30, height: 30), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += 40
            } else if let s = g.symbol, let img = NSImage.symbol(s, 15)?.tinted(t.dimText) {
                img.draw(in: NSRect(x: x + 15 - img.size.width / 2, y: r.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x += 40
            }
            let ta: [NSAttributedString.Key: Any] = [.font: Theme.font(14, .medium), .foregroundColor: t.text]
            let tra: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .medium), .foregroundColor: t.text]
            let tw = (g.trailing as NSString).size(withAttributes: tra).width
            (g.trailing as NSString).draw(at: NSPoint(x: r.maxX - tw - 16, y: r.midY - 9), withAttributes: tra)
            var right = r.maxX - tw - 28
            if let b = g.badge { right = pill(b, right: right, midY: r.minY + 21) }
            let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
            (g.title as NSString).draw(in: NSRect(x: x, y: r.minY + 12, width: max(20, right - x), height: 19), withAttributes: ta.merging([.paragraphStyle: style]) { $1 })
            let sa: [NSAttributedString.Key: Any] = [.font: Theme.font(11.5), .foregroundColor: t.dimText, .paragraphStyle: style]
            (g.subtitle as NSString).draw(in: NSRect(x: x, y: r.minY + 33, width: max(20, r.maxX - tw - 30 - x), height: 16), withAttributes: sa)
        }

        private func drawRow(_ gi: Int, _ ri: Int, _ r: NSRect) {
            guard let o = owner else { return }
            let t = Theme.current
            let row = o.groups[gi].rows[ri]
            let isSel = o.selected.map { $0.g == gi && $0.r == ri } ?? false
            if isSel { roundedFill(r.insetBy(dx: 0, dy: 1), t.selectionFill.withAlphaComponent(0.45), 9) }
            checkbox(NSRect(x: r.minX + 10, y: r.midY - 8, width: 16, height: 16), row.checked ? .on : .off, enabled: row.checkable)
            var x = r.minX + 36
            let isz = min(28, o.rowHeight - 14)
            if let img = image(for: row) {
                img.draw(in: NSRect(x: x, y: r.midY - isz / 2, width: isz, height: isz), from: .zero, operation: .sourceOver, fraction: row.dim ? 0.5 : 1, respectFlipped: true, hints: nil)
            }
            if row.icon != nil || row.iconPath != nil || row.symbol != nil { x += isz + 10 }
            let fade: CGFloat = row.dim ? 0.55 : 1
            let tra: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: t.dimText]
            let tw = (row.trailing as NSString).size(withAttributes: tra).width
            (row.trailing as NSString).draw(at: NSPoint(x: r.maxX - tw - 12, y: r.midY - 8), withAttributes: tra)
            var right = r.maxX - tw - 22
            for b in row.badges.reversed() { right = pill(b, right: right, midY: r.midY) }
            let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
            let ta: [NSAttributedString.Key: Any] = [.font: Theme.font(13), .foregroundColor: t.text.withAlphaComponent(fade), .paragraphStyle: style]
            let sa: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: (isSel ? t.text.withAlphaComponent(0.75) : t.dimText).withAlphaComponent(fade), .paragraphStyle: style]
            if row.subtitle.isEmpty {
                (row.title as NSString).draw(in: NSRect(x: x, y: r.midY - 9, width: max(20, right - x), height: 18), withAttributes: ta)
            } else {
                (row.title as NSString).draw(in: NSRect(x: x, y: r.minY + 6, width: max(20, right - x), height: 18), withAttributes: ta)
                (row.subtitle as NSString).draw(in: NSRect(x: x, y: r.minY + 25, width: max(20, right - x), height: 16), withAttributes: sa)
            }
        }
    }
}

// MARK: Bars, chips, banners

/// What will happen, and the buttons that do it, along the bottom of a page.
final class CareActionBar: NSView {
    let summary = makeLabel(size: 13.5, weight: .medium)
    let detail = makeLabel(size: 11.5, color: Theme.current.dimText)
    var buttons: [PillButton] = [] {
        didSet { oldValue.forEach { $0.removeFromSuperview() }; buttons.forEach(addSubview); needsLayout = true }
    }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        summary.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = .byTruncatingTail
        addSubview(summary)
        addSubview(detail)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        roundedFill(bounds, Theme.current.card, 12)
        Theme.current.border.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12).stroke()
    }

    override func layout() {
        super.layout()
        var x = bounds.width - 12
        for b in buttons.reversed() where !b.isHidden {
            let w = b.preferredWidth
            x -= w
            b.frame = NSRect(x: x, y: (bounds.height - 32) / 2, width: w, height: 32)
            x -= 8
        }
        let tw = max(60, x - 18)
        summary.frame = NSRect(x: 18, y: detail.stringValue.isEmpty ? (bounds.height - 20) / 2 : 9, width: tw, height: 20)
        detail.frame = NSRect(x: 18, y: 30, width: tw, height: 16)
    }

    func set(_ s: String, _ d: String = "") {
        summary.stringValue = s
        detail.stringValue = d
        needsLayout = true
    }
}

/// Filters as chips: "All 56", "Unused 12"…
final class CareChips: NSView {
    struct Chip {
        var id: String
        var title: String
        var count: Int?
        var help: String?
    }
    var chips: [Chip] = [] { didSet { needsDisplay = true } }
    var selected = "" { didSet { needsDisplay = true } }
    var onSelect: ((String) -> Void)?
    private var frames: [(String, NSRect)] = []
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        frames = []
        var x: CGFloat = 0
        for c in chips {
            let on = c.id == selected
            let title = c.count.map { "\(c.title)  \($0)" } ?? c.title
            let s = NSAttributedString(string: title, attributes: [.font: Theme.font(12, on ? .medium : .regular), .foregroundColor: on ? t.text : t.dimText])
            let w = s.size().width + 24
            guard x + w <= bounds.width else { break }
            let r = NSRect(x: x, y: 1, width: w, height: bounds.height - 2)
            roundedFill(r, on ? t.selectionFill : t.card, r.height / 2)
            s.draw(at: NSPoint(x: r.minX + 11, y: r.midY - s.size().height / 2))
            frames.append((c.id, r))
            x += w + 4
        }
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let hit = frames.first(where: { $0.1.contains(p) }) else { return }
        Haptics.shared.snap()
        selected = hit.0
        onSelect?(hit.0)
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let id = frames.first { $0.1.contains(p) }?.0
        toolTip = chips.first { $0.id == id }?.help
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
}

/// A one-line finding with an optional button: "You haven't opened 12 apps in 3 months — Select Them".
final class CareBanner: NSView {
    enum Style { case info, good, attention }
    var style = Style.info { didSet { needsDisplay = true } }
    var symbol = "info.circle" { didSet { needsDisplay = true } }
    private let label = makeLabel(size: 12.5, weight: .medium)
    private var button: PillButton?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String, style: Style = .info, symbol: String = "info.circle", action: (String, () -> Void)? = nil) {
        label.stringValue = text
        self.style = style
        self.symbol = symbol
        button?.removeFromSuperview()
        button = action.map { a in PillButton(a.0, prominent: false, run: a.1) }
        if let b = button { addSubview(b) }
        isHidden = text.isEmpty
        needsLayout = true
    }

    private var color: NSColor {
        switch style {
        case .info: Theme.current.dimText
        case .good: NSColor(srgbRed: 0.45, green: 0.74, blue: 0.52, alpha: 1)
        case .attention: Theme.current.accent
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        roundedFill(bounds, Theme.current.card, 10)
        if let img = NSImage.symbol(symbol, 13)?.tinted(color) {
            img.draw(in: NSRect(x: 14, y: bounds.midY - img.size.height / 2, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 8
        if let b = button {
            let w = b.preferredWidth
            b.frame = NSRect(x: right - w, y: (bounds.height - 28) / 2, width: w, height: 28)
            right -= w + 8
        }
        label.frame = NSRect(x: 38, y: (bounds.height - 18) / 2, width: max(40, right - 38), height: 18)
    }
}

/// The left column: a body per tool, its name, and a line of news ("9.1 GB to clean").
final class CareRail: NSView {
    struct Item {
        var title: String
        var body: CelestialBody
    }
    /// Each tool's lit symbol in the accent, drawn like the sidebar's; its planet is the one rendered object at the
    /// top of its page.
    static func icon(_ b: CelestialBody) -> NSImage {
        let symbol = switch b {
        case .earth: "gauge.with.dots.needle.50percent"
        case .comet: "wind"
        case .saturn: "square.grid.2x2.fill"
        case .jupiter: "internaldrive.fill"
        case .mars: "shippingbox.fill"
        case .moon: "opticaldiscdrive.fill"
        case .sun: "slider.horizontal.3"
        }
        return OrbitIcons.chip(symbol: symbol)
    }
    private final class Row: NSView {
        let icon = NSImageView()
        let title = makeLabel(size: 13)
        let detail = makeLabel(size: 11, color: Theme.current.dimText)
        var selected = false { didSet { needsDisplay = true; style() } }
        var hover = false { didSet { needsDisplay = true } }
        /// Mole is working on this tool: a small live dot.
        var working = false { didSet { needsDisplay = true } }
        override var isFlipped: Bool { true }
        init(_ item: Item) {
            super.init(frame: .zero)
            title.stringValue = item.title
            detail.lineBreakMode = .byTruncatingTail
            icon.image = CareRail.icon(item.body)
            icon.imageScaling = .scaleProportionallyUpOrDown
            [icon, title, detail].forEach(addSubview)
            style()
        }
        required init?(coder: NSCoder) { fatalError() }
        private func style() {
            let t = Theme.current
            title.textColor = selected ? t.text : t.text.withAlphaComponent(0.85)
            title.font = Theme.font(13, selected ? .medium : .regular)
        }
        override func draw(_ dirtyRect: NSRect) {
            let t = Theme.current
            // The selected row is drawn by the rail, as a tab into the page's sheet.
            if hover && !selected { roundedFill(bounds, t.hover, 10) }
            if working {
                t.accent.setFill()
                NSBezierPath(ovalIn: NSRect(x: bounds.width - 16, y: bounds.midY - 3, width: 6, height: 6)).fill()
            }
        }
        override func layout() {
            super.layout()
            icon.frame = NSRect(x: 8, y: (bounds.height - 20) / 2, width: 20, height: 20)
            let hasDetail = !detail.stringValue.isEmpty
            title.frame = NSRect(x: 36, y: hasDetail ? 6 : (bounds.height - 18) / 2, width: bounds.width - 60, height: 18)
            detail.frame = NSRect(x: 36, y: 24, width: bounds.width - 60, height: 15)
        }
    }

    private var rows: [Row] = []
    var selected = 0 { didSet { for (i, r) in rows.enumerated() { r.selected = i == selected }; needsDisplay = true } }
    var onSelect: ((Int) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        guard rows.indices.contains(selected) else { return }
        let r = rows[selected].frame
        Theme.current.sheet.setFill()
        sheetTab(NSRect(x: r.minX, y: r.minY, width: bounds.maxX - r.minX, height: r.height), radius: 10).fill()
    }
    var top: CGFloat = 44
    private var hover: Int?
    override var isFlipped: Bool { true }

    var items: [Item] = [] {
        didSet {
            rows.forEach { $0.removeFromSuperview() }
            rows = items.map(Row.init)
            rows.forEach(addSubview)
            selected = min(selected, max(0, rows.count - 1))
            needsLayout = true
        }
    }

    func setDetail(_ i: Int, _ text: String?) {
        guard rows.indices.contains(i) else { return }
        rows[i].detail.stringValue = text ?? ""
        rows[i].needsLayout = true
    }
    func setWorking(_ i: Int, _ on: Bool) { if rows.indices.contains(i) { rows[i].working = on } }
    func detail(_ i: Int) -> String { rows.indices.contains(i) ? rows[i].detail.stringValue : "" }

    override func layout() {
        super.layout()
        for (i, r) in rows.enumerated() { r.frame = NSRect(x: 8, y: top + CGFloat(i) * 48, width: bounds.width - 16, height: 44) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    private func index(_ e: NSEvent) -> Int? {
        let p = convert(e.locationInWindow, from: nil)
        return rows.firstIndex { $0.frame.contains(p) }
    }
    override func mouseMoved(with event: NSEvent) {
        let h = index(event)
        if h != hover { hover = h; for (i, r) in rows.enumerated() { r.hover = i == h }; if h != nil { Haptics.shared.hover() } }
    }
    override func mouseExited(with event: NSEvent) { hover = nil; rows.forEach { $0.hover = false } }
    override func mouseDown(with event: NSEvent) {
        guard let i = index(event) else { return }
        Haptics.shared.snap()
        selected = i
        onSelect?(i)
    }
    // Rows are drawn by themselves; clicks land here.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
}

// MARK: Asking first

enum CareSheet {
    /// The self-test answers yes without showing the sheet.
    static var autoConfirm = false

    /// Asks before anything changes, listing exactly what will. `done` runs only on the go-ahead.
    static func confirm(_ window: NSWindow?, title: String, text: String, lines: [String] = [], button: String, destructive: Bool = true, done: @escaping () -> Void) {
        if autoConfirm { print("care: confirmed “\(title)”\n" + lines.joined(separator: "\n")); done(); return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        let go = a.addButton(withTitle: button)
        go.hasDestructiveAction = destructive
        a.addButton(withTitle: "Cancel")
        if !lines.isEmpty {
            let shown = lines.prefix(400)
            let body = shown.joined(separator: "\n") + (lines.count > shown.count ? "\n… and \(lines.count - shown.count) more" : "")
            let sv = NSTextView.scrollableTextView()
            sv.frame = NSRect(x: 0, y: 0, width: 420, height: min(220, CGFloat(lines.count) * 17 + 16))
            sv.hasVerticalScroller = true
            sv.orbitScroller()
            sv.borderType = .bezelBorder
            if let tv = sv.documentView as? NSTextView {
                tv.isEditable = false
                tv.font = NSFont.systemFont(ofSize: 11.5)
                tv.string = body
                tv.textContainerInset = NSSize(width: 4, height: 6)
            }
            a.accessoryView = sv
        }
        guard let window else { if a.runModal() == .alertFirstButtonReturn { done() }; return }
        a.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { done() } }
    }
}

/// Moves files to the Trash off the main thread, one by one, reporting progress; what couldn't be moved is listed.
enum CareTrash {
    static func move(_ paths: [String], progress: @escaping (Int) -> Void, done: @escaping (_ moved: [String], _ failed: [(String, String)]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var moved: [String] = [], failed: [(String, String)] = []
            for (i, p) in paths.enumerated() {
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
                    moved.append(p)
                } catch {
                    if !FileManager.default.fileExists(atPath: p) { moved.append(p) } else { failed.append((p, error.localizedDescription)) }
                }
                if i % 3 == 0 || i == paths.count - 1 { DispatchQueue.main.async { progress(i + 1) } }
            }
            DispatchQueue.main.async { done(moved, failed) }
        }
    }
}

extension Int64 {
    /// "2.4 GB".
    var bytesText: String { SizeFormat.string(self, units: .decimal) }
}

/// "~/Library/Caches" for a path in the home folder.
func tildePath(_ p: String) -> String {
    let h = NSHomeDirectory()
    return p == h ? "~" : p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
}
