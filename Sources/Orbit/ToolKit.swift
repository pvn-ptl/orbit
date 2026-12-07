import AppKit
import OrbitCore

// Building blocks for Orbit's tool windows (Mac Care, Photo Desk, Globe): the same glass backdrop as the browser,
// pill buttons, cards, gauges, a navigation list, a log view and process running.

class ToolWindowController: NSWindowController, NSWindowDelegate {
    let root = RootView()
    private let backdrop = NSVisualEffectView()
    private let tint = NSView()

    init(title: String, size: NSSize, autosave: String) {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = title
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = false
        w.minSize = NSSize(width: 760, height: 500)
        w.appearance = Theme.current.appearance
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        w.contentView = root
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        tint.wantsLayer = true
        tint.layer?.backgroundColor = Theme.current.background.withAlphaComponent(Theme.current.windowOpacity).cgColor
        root.addSubview(backdrop)
        root.addSubview(tint)
        root.onLayout = { [weak self] in self?.layoutAll() }
        w.center()
        w.setFrameAutosaveName(autosave)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func layoutAll() {
        backdrop.frame = root.bounds
        tint.frame = root.bounds
        layoutContent(root.bounds)
    }

    /// Subclasses place their views; y = 0 is the top (the title bar is 28 points tall).
    func layoutContent(_ b: NSRect) {}
    func windowWillClose(_ notification: Notification) {}
}

/// A button: the accent with dark ink when `prominent` (one per screen), a quiet surface otherwise, red ink when destructive.
final class PillButton: NSButton {
    var prominent = false { didSet { needsDisplay = true } }
    var destructive = false { didSet { needsDisplay = true } }
    var symbol: String? { didSet { needsDisplay = true } }
    private var run: () -> Void = {}
    private var glow: CGFloat = 0
    private lazy var tween = Tween { [weak self] v in self?.glow = v; self?.needsDisplay = true }
    private var area: NSTrackingArea?

    convenience init(_ title: String, symbol: String? = nil, prominent: Bool = false, run: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.symbol = symbol
        self.prominent = prominent
        self.run = run
        isBordered = false
        target = self
        action = #selector(fire)
        setButtonType(.momentaryChange)
    }
    @objc private func fire() { Haptics.shared.snap(); Anim.press(self); run() }

    var preferredWidth: CGFloat {
        let w = (title as NSString).size(withAttributes: [.font: Theme.font(12.5, .medium)]).width
        return ceil(w) + 28 + (symbol == nil ? 0 : 20)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { if isEnabled { tween.animate(to: 1); Haptics.shared.hover(self) } }
    override func mouseExited(with event: NSEvent) { tween.animate(to: 0) }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let r = bounds.insetBy(dx: 1, dy: 1)
        let rad = r.height / 2
        alphaValue = isEnabled ? 1 : 0.45
        if destructive {
            roundedFill(r, t.destructive.withAlphaComponent(0.16 + glow * 0.08), rad)
        } else if prominent {
            roundedFill(r, t.accent.blended(withFraction: glow * 0.12, of: .white) ?? t.accent, rad)
        } else {
            roundedFill(r, t.foreground.withAlphaComponent(0.08 + glow * 0.05), rad)
        }
        let color: NSColor = prominent ? t.onAccent : destructive ? t.destructive : t.text
        let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(12.5, .medium), .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attrs)
        var x = (bounds.width - size.width - (symbol == nil ? 0 : 20)) / 2
        if let s = symbol, let img = NSImage.symbol(s, 12, .medium)?.tinted(color) {
            img.draw(in: NSRect(x: x, y: bounds.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 20
        }
        (title as NSString).draw(at: NSPoint(x: x, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }
    override var isFlipped: Bool { true }
}

/// A soft rounded card with an optional title.
class CardView: NSView {
    var title: String? { didSet { needsDisplay = true } }
    var symbol: String?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        roundedFill(bounds, t.card, 12)
        t.border.setStroke()
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        p.lineWidth = 1
        p.stroke()
        guard let title else { return }
        var x: CGFloat = 16
        if let s = symbol, let img = NSImage.symbol(s, 12, .regular)?.tinted(t.faintText) {
            img.draw(in: NSRect(x: x, y: 22 - img.size.height / 2, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 20
        }
        (title as NSString).draw(at: NSPoint(x: x, y: 14), withAttributes: [.font: Theme.font(12, .medium), .foregroundColor: t.dimText])
    }
}

/// Orbit's measure: a thin orbit, the part reached drawn in the accent, and a small planet where it stops. 0…1.
final class RingGauge: NSView {
    var value: Double = 0 { didSet { needsDisplay = true } }
    var text = "" { didSet { needsDisplay = true } }
    var caption = "" { didSet { needsDisplay = true } }
    var lineWidth: CGFloat = 3
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t = Theme.current
        let planet = max(8, lineWidth * 3.4)
        let side = min(bounds.width, bounds.height) - planet - 2
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = side / 2
        OrbitLine.draw(in: ctx, center: c, radius: r, value: value, width: lineWidth, planet: planet, flipped: isFlipped)
        let big: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: side * 0.28, weight: .medium), .foregroundColor: t.text]
        let ts = (text as NSString).size(withAttributes: big)
        let small: [NSAttributedString.Key: Any] = [.font: Theme.font(max(10, side * 0.09), .medium), .foregroundColor: t.dimText]
        let cs2 = (caption as NSString).size(withAttributes: small)
        let total = ts.height + (caption.isEmpty ? 0 : cs2.height)
        (text as NSString).draw(at: NSPoint(x: c.x - ts.width / 2, y: c.y - total / 2), withAttributes: big)
        (caption as NSString).draw(at: NSPoint(x: c.x - cs2.width / 2, y: c.y - total / 2 + ts.height), withAttributes: small)
    }
}

/// A slim horizontal meter with a label on the left and a value on the right.
final class MeterBar: NSView {
    var label = "" { didSet { needsDisplay = true } }
    var valueText = "" { didSet { needsDisplay = true } }
    var value: Double = 0 { didSet { needsDisplay = true } }
    var warnAbove: Double = 0.9
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let a: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .medium), .foregroundColor: t.text]
        let d: [NSAttributedString.Key: Any] = [.font: Theme.font(11.5), .foregroundColor: t.dimText]
        (label as NSString).draw(at: NSPoint(x: 0, y: 0), withAttributes: a)
        let vs = (valueText as NSString).size(withAttributes: d)
        (valueText as NSString).draw(at: NSPoint(x: bounds.width - vs.width, y: 1), withAttributes: d)
        OrbitLine.draw(NSRect(x: 0, y: bounds.height - 8, width: bounds.width, height: 8), value: value, color: value >= warnAbove ? t.destructive : t.accent)
    }
}

extension NSSearchField {
    /// The capsule macOS 26+ gives search fields, kept at Orbit's taller, scaled heights too.
    func capsule() -> Self {
        if #available(macOS 26, *) { borderShape = .capsule }
        return self
    }
}

/// The orbit line, Orbit's one way of showing how far something has got: a hairline track, the part reached in a
/// color, and a small planet riding its end.
enum OrbitLine {
    /// Straight, across `r` (the planet's height is `r`'s height).
    static func draw(_ r: NSRect, value: Double, color: NSColor = Theme.current.accent) {
        let t = Theme.current
        let v = CGFloat(min(1, max(0, value)))
        let d = r.height, y = r.midY
        t.foreground.withAlphaComponent(0.12).setFill()
        NSRect(x: r.minX, y: y - 0.75, width: r.width, height: 1.5).fill()
        let end = r.minX + d / 2 + (r.width - d) * v
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: r.minX, y: y - 1, width: end - r.minX, height: 2), xRadius: 1, yRadius: 1).fill()
        planet(at: NSPoint(x: end, y: y), d: d, color: color)
    }

    /// Round, starting at the top and going clockwise.
    static func draw(in ctx: CGContext, center c: CGPoint, radius r: CGFloat, value: Double, width: CGFloat, planet d: CGFloat, flipped: Bool) {
        let t = Theme.current
        let v = CGFloat(min(1, max(0, value)))
        ctx.setLineCap(.round)
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(t.foreground.withAlphaComponent(0.12).cgColor)
        ctx.addArc(center: c, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        let start = flipped ? -CGFloat.pi / 2 : CGFloat.pi / 2
        let end = flipped ? start + .pi * 2 * v : start - .pi * 2 * v
        ctx.setLineWidth(width)
        ctx.setStrokeColor(t.accent.cgColor)
        ctx.addArc(center: c, radius: r, startAngle: start, endAngle: end, clockwise: !flipped)
        ctx.strokePath()
        planet(at: NSPoint(x: c.x + r * cos(end), y: c.y + r * sin(end)), d: d, color: t.accent)
    }

    /// The planet: the color, ringed with the background so it sits on the line rather than on top of it.
    static func planet(at p: NSPoint, d: CGFloat, color: NSColor) {
        let o = NSRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)
        Theme.current.background.setFill()
        NSBezierPath(ovalIn: o).fill()
        color.setFill()
        NSBezierPath(ovalIn: o.insetBy(dx: d * 0.18, dy: d * 0.18)).fill()
    }
}

/// Selectable monospaced output.
final class LogView: NSScrollView {
    let text: NSTextView
    override init(frame: NSRect) {
        let sv = NSTextView.scrollableTextView()
        text = sv.documentView as! NSTextView
        super.init(frame: frame)
        documentView = text
        text.isEditable = false
        text.drawsBackground = false
        text.font = Theme.mono(11.5)
        text.textColor = Theme.current.text
        text.textContainerInset = NSSize(width: 12, height: 12)
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.textContainer?.widthTracksTextView = true
        drawsBackground = false
        hasVerticalScroller = true
        orbitScroller()
        autohidesScrollers = true
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor.black.withAlphaComponent(Theme.current.isDark ? 0.22 : 0.05).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ s: String) {
        // While a tool runs its output only grows: add what's new rather than laying everything out again.
        let old = text.string as NSString, new = s as NSString
        if let storage = text.textStorage, old.length > 0, new.length > old.length, new.hasPrefix(old as String) {
            storage.append(NSAttributedString(string: new.substring(from: old.length), attributes: storage.attributes(at: old.length - 1, effectiveRange: nil)))
        } else if s != old as String {
            text.string = s
        }
        text.scrollToEndOfDocument(nil)
    }
}

enum Shell {
    /// A path that works from a GUI app, where PATH is minimal.
    static let path = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Runs a tool, streaming its combined output (on the main thread, at most about 12 times a second) and finishing with
    /// the exit status and all output. `keepTail` bounds what's kept, for tools that print forever (a live monitor).
    @discardableResult
    static func run(_ exe: String, _ args: [String], input: String? = nil, stdin: Pipe? = nil, keepTail: Int? = nil, stream: ((String) -> Void)? = nil, done: @escaping (Int32, String) -> Void) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        env["TERM"] = "dumb"
        env["NO_COLOR"] = "1"
        p.environment = env
        let inPipe = input.map { _ in Pipe() }
        p.standardInput = stdin ?? inPipe ?? FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let lock = NSLock()
        var all = Data()
        var pending = false
        var finished = false   // read and written on the main thread only
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            lock.lock()
            all.append(d)
            if let cap = keepTail, all.count > cap * 2 { all = Data(all.suffix(cap)) }
            let fire = stream != nil && !pending
            if fire { pending = true }
            lock.unlock()
            // Chunks that arrive close together are shown together.
            if fire, let stream {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    lock.lock(); let snapshot = all; pending = false; lock.unlock()
                    if !finished { stream(String(decoding: snapshot, as: UTF8.self)) }
                }
            }
        }
        p.terminationHandler = { proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            lock.lock(); all.append(rest); let out = String(decoding: all, as: UTF8.self); lock.unlock()
            DispatchQueue.main.async { finished = true; done(proc.terminationStatus, out) }
        }
        do {
            try p.run()
            if let inPipe, let input {
                // Typed in once; the end of input tells the tool there's nothing more.
                let h = inPipe.fileHandleForWriting
                DispatchQueue.global(qos: .userInitiated).async {
                    try? h.write(contentsOf: Data(input.utf8))
                    try? h.close()
                }
            }
        } catch { DispatchQueue.main.async { done(-1, error.localizedDescription) } }
        return p
    }
}
