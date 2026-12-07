import AppKit

/// Short messages that slide up from the bottom of the front window: "Path copied", "Saved", errors.
final class ToastCenter {
    static let shared = ToastCenter()
    enum Style { case info, success, attention }

    /// The last message shown (the self-test reads it).
    private(set) var lastMessage: String?

    func show(_ text: String, style: Style = .info, symbol: String? = nil, action: (String, () -> Void)? = nil,
              in window: BrowserWindowController? = nil) {
        lastMessage = text
        let w = window ?? (NSApp.keyWindow?.delegate as? BrowserWindowController) ?? (NSApp.mainWindow?.delegate as? BrowserWindowController)
            ?? AppDelegate.shared?.windows.first
        guard let host = w?.toastHost else { return }
        host.show(ToastView(text: text, style: style, symbol: symbol, action: action))
    }
}

/// Holds the toasts of one window, stacked from the bottom.
final class ToastHost: NSView {
    private var toasts: [ToastView] = []
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v   // clicks fall through except on a toast
    }

    func show(_ t: ToastView) {
        // The same message again replaces the old one instead of stacking.
        if let old = toasts.first(where: { $0.text == t.text }) { dismiss(old, animated: false) }
        toasts.append(t)
        if toasts.count > 3 { dismiss(toasts[0], animated: false) }
        addSubview(t)
        t.host = self
        t.frame = targetFrame(for: t, index: toasts.count - 1)
        t.frame.origin.y += 24
        t.alphaValue = 0
        Anim.run(0.32, { self.relayout() })
        if !Anim.enabled { relayout() }
        let life: TimeInterval = t.style == .attention ? 6 : (t.action != nil ? 5 : 2.6)
        DispatchQueue.main.asyncAfter(deadline: .now() + life) { [weak self, weak t] in
            guard let self, let t, !t.hovering else {
                if let t { t.dismissWhenUnhovered = true }
                return
            }
            self.dismiss(t, animated: true)
        }
    }

    func dismiss(_ t: ToastView, animated: Bool) {
        guard let i = toasts.firstIndex(where: { $0 === t }) else { return }
        toasts.remove(at: i)
        if animated && Anim.enabled {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                t.animator().alphaValue = 0
                t.animator().frame.origin.y += 16
            }, completionHandler: { t.removeFromSuperview() })
            Anim.run(0.26, { self.relayout() })
        } else {
            t.removeFromSuperview()
            relayout()
        }
    }

    private func targetFrame(for t: ToastView, index: Int) -> NSRect {
        let size = t.fittingSize
        let w = min(size.width, bounds.width - 40)
        var y = bounds.height - Theme.s(22)
        for other in toasts[index...].reversed() { y -= other.fittingSize.height + 8; if other === t { break } }
        return NSRect(x: (bounds.width - w) / 2, y: y, width: w, height: size.height)
    }

    func relayout() {
        for (i, t) in toasts.enumerated() {
            let f = targetFrame(for: t, index: i)
            if Anim.enabled { t.animator().frame = f; t.animator().alphaValue = 1 } else { t.frame = f; t.alphaValue = 1 }
        }
    }

    override func layout() {
        super.layout()
        for (i, t) in toasts.enumerated() { t.frame = targetFrame(for: t, index: i) }
    }
}

final class ToastView: NSView {
    let text: String
    let style: ToastCenter.Style
    let action: (String, () -> Void)?
    weak var host: ToastHost?
    private let label: NSTextField
    private let icon = NSImageView()
    private var button: NSButton?
    private var area: NSTrackingArea?
    private(set) var hovering = false
    var dismissWhenUnhovered = false

    init(text: String, style: ToastCenter.Style, symbol: String?, action: (String, () -> Void)?) {
        self.text = text
        self.style = style
        self.action = action
        label = makeLabel(text, size: 12.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        let sym = symbol ?? (style == .success ? "checkmark.circle.fill" : style == .attention ? "exclamationmark.triangle.fill" : "info.circle.fill")
        icon.image = .symbol(sym, 13, .semibold)
        icon.contentTintColor = style == .attention ? NSColor.systemOrange : Theme.current.accent
        addSubview(icon)
        addSubview(label)
        if let action {
            let b = NSButton(title: action.0, target: self, action: #selector(tapped))
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: action.0, attributes: [.font: Theme.font(12, .semibold), .foregroundColor: Theme.current.accent])
            addSubview(b)
            button = b
        }
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        let tw = ceil(label.attributedStringValue.size().width)
        let bw = button.map { ceil($0.attributedTitle.size().width) + 18 } ?? 0
        return NSSize(width: Theme.s(14) + Theme.s(16) + 8 + tw + bw + Theme.s(16), height: Theme.st(34))
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let x = Theme.s(14)
        let isz = Theme.s(16)
        icon.frame = NSRect(x: x, y: (h - isz) / 2, width: isz, height: isz)
        let bw = button.map { ceil($0.attributedTitle.size().width) + 18 } ?? 0
        let lh = ceil(label.attributedStringValue.size().height)
        label.frame = NSRect(x: icon.frame.maxX + 8, y: (h - lh) / 2, width: bounds.width - icon.frame.maxX - 8 - bw - Theme.s(12), height: lh)
        button?.frame = NSRect(x: bounds.width - bw - Theme.s(8), y: (h - 22) / 2, width: bw, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.height / 2
        let base = Theme.current.isDark ? NSColor(white: 0.1, alpha: 0.94) : NSColor(white: 0.99, alpha: 0.96)
        roundedFill(bounds.insetBy(dx: 0.5, dy: 0.5), base, r)
        gradientStroke(bounds.insetBy(dx: 0.5, dy: 0.5), radius: r, width: 1.2, alpha: style == .attention ? 0.35 : 0.7)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        if dismissWhenUnhovered { host?.dismiss(self, animated: true) }
    }
    override func mouseDown(with event: NSEvent) { host?.dismiss(self, animated: true) }

    @objc private func tapped() {
        action?.1()
        host?.dismiss(self, animated: true)
    }
}
