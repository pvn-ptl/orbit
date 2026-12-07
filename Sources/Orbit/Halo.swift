import AppKit
import QuartzCore

/// Soft light behind the window's content, under the blur: two small pools (the lamp and the night outside) drifting
/// slowly, and a small glow that follows the pointer with a little lag. Purely decorative; it never takes clicks.
final class HaloView: NSView {
    private let pointerGlow = CAGradientLayer()
    private let pointerCore = CAGradientLayer()
    private var blobs: [CAGradientLayer] = []
    private var target = CGPoint(x: 0.5, y: 0.5)
    private var current = CGPoint(x: 0.5, y: 0.5)
    private var timer: Timer?
    private var lastMove = Date.distantPast
    private var visible = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        for _ in 0..<2 {
            let b = CAGradientLayer()
            b.type = .radial
            b.startPoint = CGPoint(x: 0.5, y: 0.5)
            b.endPoint = CGPoint(x: 1, y: 1)
            layer?.addSublayer(b)
            blobs.append(b)
        }
        for g in [pointerGlow, pointerCore] {
            g.type = .radial
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 1)
            layer?.addSublayer(g)
        }
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .orbitThemeChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)), name: .orbitSettingsChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    @objc private func themeChanged() { applyTheme() }
    @objc private func settingsChanged(_ n: Notification) {
        if ["showHalo", "haloStrength", "animations"].contains(n.object as? String ?? "") { applyTheme() }
    }

    var strength: CGFloat { Settings.shared.showHalo ? CGFloat(Settings.shared.haloStrength) : 0 }

    func applyTheme() {
        let t = Theme.current
        let s = strength
        isHidden = s <= 0.01
        let base: CGFloat = t.isDark ? 1 : 0.7
        let colors = t.halo.isEmpty ? [t.accent] : t.halo
        for (i, b) in blobs.enumerated() {
            let c = colors[i % colors.count]
            b.colors = [c.withAlphaComponent(0.2 * s * base).cgColor, c.withAlphaComponent(0.07 * s * base).cgColor, c.withAlphaComponent(0).cgColor]
            b.locations = [0, 0.45, 1]
        }
        pointerGlow.colors = [t.accent.withAlphaComponent(0.16 * s * base).cgColor, t.accent.withAlphaComponent(0.05 * s * base).cgColor,
                              t.accent.withAlphaComponent(0).cgColor]
        pointerGlow.locations = [0, 0.4, 1]
        pointerCore.colors = [NSColor.white.withAlphaComponent((t.isDark ? 0.06 : 0.25) * s).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        pointerCore.locations = [0, 1]
        layoutLayers()
        startDrift()
    }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        let big = max(b.width, b.height)
        let starts: [CGPoint] = [CGPoint(x: 0.15, y: 0.2), CGPoint(x: 0.85, y: 0.75)]
        for (i, blob) in blobs.enumerated() {
            let d = big * [0.46, 0.4][i]
            blob.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            if blob.animation(forKey: "drift") == nil {
                blob.position = CGPoint(x: b.width * starts[i].x, y: b.height * starts[i].y)
            }
        }
        let g = min(300, max(180, b.width * 0.2))
        pointerGlow.bounds = CGRect(x: 0, y: 0, width: g, height: g)
        pointerCore.bounds = CGRect(x: 0, y: 0, width: g * 0.4, height: g * 0.4)
        place()
        CATransaction.commit()
    }

    /// The blobs wander slowly around the window, forever.
    private func startDrift() {
        let b = bounds
        guard b.width > 0 else { return }
        for (i, blob) in blobs.enumerated() {
            blob.removeAnimation(forKey: "drift")
            guard Anim.enabled, strength > 0 else { continue }
            let a = CAKeyframeAnimation(keyPath: "position")
            let pts: [[CGPoint]] = [
                [CGPoint(x: 0.15, y: 0.2), CGPoint(x: 0.4, y: 0.55), CGPoint(x: 0.2, y: 0.85), CGPoint(x: 0.1, y: 0.45), CGPoint(x: 0.15, y: 0.2)],
                [CGPoint(x: 0.85, y: 0.75), CGPoint(x: 0.6, y: 0.4), CGPoint(x: 0.9, y: 0.15), CGPoint(x: 0.95, y: 0.5), CGPoint(x: 0.85, y: 0.75)],
                [CGPoint(x: 0.55, y: 0.1), CGPoint(x: 0.75, y: 0.35), CGPoint(x: 0.45, y: 0.65), CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.55, y: 0.1)],
            ]
            a.values = pts[i].map { NSValue(point: NSPoint(x: $0.x * b.width, y: $0.y * b.height)) }
            a.duration = [46, 58, 38][i]
            a.repeatCount = .infinity
            a.calculationMode = .cubic
            a.isRemovedOnCompletion = false
            blob.add(a, forKey: "drift")
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 0.85
            breathe.toValue = 1.12
            breathe.duration = [11, 14, 9][i]
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            blob.add(breathe, forKey: "breathe")
        }
    }

    /// The pointer moved, in this view's coordinates.
    func pointerMoved(to p: NSPoint) {
        guard strength > 0, bounds.width > 0 else { return }
        target = CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)
        lastMove = Date()
        if !visible {
            visible = true
            let f = CABasicAnimation(keyPath: "opacity")
            f.fromValue = 0
            f.toValue = 1
            f.duration = 0.4
            pointerGlow.add(f, forKey: "in")
            pointerGlow.opacity = 1
            pointerCore.opacity = 1
        }
        guard timer == nil else { return }
        if !Anim.enabled { current = target; place(); return }
        // Ease toward the pointer each frame, so the light trails it.
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            self.current.x += (self.target.x - self.current.x) * 0.12
            self.current.y += (self.target.y - self.current.y) * 0.12
            self.place()
            if abs(self.target.x - self.current.x) < 0.0005, abs(self.target.y - self.current.y) < 0.0005 {
                t.invalidate()
                self.timer = nil
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func pointerLeft() {
        visible = false
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.6)
        pointerGlow.opacity = 0
        pointerCore.opacity = 0
        CATransaction.commit()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let p = CGPoint(x: current.x * bounds.width, y: current.y * bounds.height)
        pointerGlow.position = p
        pointerCore.position = p
        CATransaction.commit()
    }

    /// A short bright ripple from a point: a drop landed, a job finished.
    func ripple(at p: NSPoint) {
        guard strength > 0, Anim.enabled else { return }
        let r = CAGradientLayer()
        r.type = .radial
        r.startPoint = CGPoint(x: 0.5, y: 0.5)
        r.endPoint = CGPoint(x: 1, y: 1)
        r.colors = [Theme.current.accent.withAlphaComponent(0.3).cgColor, Theme.current.accent.withAlphaComponent(0).cgColor]
        r.bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
        r.position = p
        layer?.addSublayer(r)
        let s = CABasicAnimation(keyPath: "transform.scale")
        s.fromValue = 0.1
        s.toValue = 1.6
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 1
        o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [s, o]
        g.duration = 0.7
        g.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
        r.opacity = 0
        r.add(g, forKey: "ripple")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { r.removeFromSuperlayer() }
    }
}
