import AppKit
import QuartzCore

// MARK: - Scale

/// How big Orbit draws everything in a window. Text, icons, rows, the sidebar and the path bar all
/// grow and shrink together with the window: a little smaller in a half-width window, a little larger
/// full screen. A 34" 3440×1440 ultrawide full screen comes out near 1.38: height decides, so the extra
/// width goes to the content, not to giant type.
enum UIScale {
    static let minimum: CGFloat = 0.88
    static let maximum: CGFloat = 1.4
    /// The scale of the window that changed most recently, for views not yet in a window.
    static var last: CGFloat = 1

    /// The window part of the scale, from the window's size in points.
    static func forWindow(_ size: NSSize) -> CGFloat {
        guard Settings.shared.scaleWithWindow else { return 1 }
        // Width matters most; height keeps very wide but short windows (ultrawides) in check.
        let byWidth = 1 + 0.3 * log2(max(200, size.width) / 1200)
        let byHeight = 1 + 0.3 * log2(max(200, size.height) / 600)
        let s = min(byWidth, byHeight)
        // Steps of 0.02 so live resizing doesn't re-layout on every pixel.
        return (min(maximum, max(minimum, s)) * 50).rounded() / 50
    }

    /// Text Size setting on top of the window scale.
    static var textFactor: CGFloat {
        switch Settings.shared.textSize {
        case .large: 1.1
        case .larger: 1.2
        case .standard: 1
        }
    }
}

extension NSView {
    /// This view's window scale (1 outside Orbit's browser windows).
    var ui: CGFloat { (window?.delegate as? BrowserWindowController)?.ui ?? UIScale.last }
}

extension CGFloat {
    /// Rounded to the nearest half point, for font sizes.
    var halfPoint: CGFloat { (self * 2).rounded() / 2 }
}

// MARK: - Haptics

/// Haptic feedback: the MX Master 4's motor through the HapticWeb plug-in for Logi Options+,
/// and Force Touch trackpads through macOS.
final class Haptics {
    static let shared = Haptics()

    /// Waveforms the MX Master 4 can play (HapticWeb's numbering).
    enum Wave: UInt8 {
        case sharpCollision = 0, sharpStateChange = 1, knock = 2, dampCollision = 3, mad = 4, ringing = 5,
             subtleCollision = 6, completed = 7, jingle = 8, dampStateChange = 9, firework = 10, happyAlert = 11,
             wave = 12, angryAlert = 13, square = 14
    }

    enum Status { case off, connecting, connected, unavailable }
    private(set) var status: Status = .off { didSet { if status != oldValue { NotificationCenter.default.post(name: .orbitHapticsChanged, object: nil) } } }

    private var task: URLSessionWebSocketTask?
    private lazy var session = URLSession(configuration: .ephemeral)
    private var lastHover: CFTimeInterval = 0
    private var retryAt: Date = .distantPast
    private weak var lastTarget: AnyObject?

    /// The pointer moved onto a new item.
    func hover(_ target: AnyObject? = nil) {
        if let target, target === lastTarget { return }
        lastTarget = target
        let now = CACurrentMediaTime()
        guard now - lastHover > 0.045 else { return }
        lastHover = now
        play(Settings.shared.hoverWave, trackpad: .alignment)
    }

    /// Something snapped into place: a drop target, a pane or tab under a drag.
    func snap() { play(.sharpStateChange, trackpad: .levelChange) }
    func completed() { play(.completed, trackpad: .generic, hoverOnly: false) }
    func alert() { play(.angryAlert, trackpad: .generic, hoverOnly: false) }

    private func play(_ wave: Wave, trackpad: NSHapticFeedbackManager.FeedbackPattern, hoverOnly: Bool = true) {
        let s = Settings.shared
        guard s.hapticsEnabled else { return }
        if s.trackpadHaptics { NSHapticFeedbackManager.defaultPerformer.perform(trackpad, performanceTime: .now) }
        guard s.mouseHaptics else { return }
        if hoverOnly, !s.hoverHaptics { return }
        send(wave.rawValue)
    }

    private func send(_ byte: UInt8) {
        if task == nil || task?.state != .running { connect() }
        guard let task, status == .connected || status == .connecting else { return }
        task.send(.data(Data([byte]))) { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async { self?.dropConnection() }
        }
    }

    /// Opens the plug-in's local socket (it answers on 127.0.0.1 under the name local.jmw.nz,
    /// which carries a matching certificate).
    func connect() {
        guard Date() >= retryAt, task == nil || task?.state != .running else { return }
        status = .connecting
        let t = session.webSocketTask(with: URL(string: "wss://local.jmw.nz:41443/ws")!)
        task = t
        t.resume()
        // Reading tells us whether the socket opened; the plug-in never sends anything back.
        t.receive { [weak self] result in
            DispatchQueue.main.async {
                if case .failure = result { self?.dropConnection() }
            }
        }
        t.sendPing { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.task === t else { return }
                if error == nil { self.status = .connected } else { self.dropConnection() }
            }
        }
    }

    private func dropConnection() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        status = .unavailable
        retryAt = Date().addingTimeInterval(20)
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        status = .off
    }

    /// Plays one pulse now (Settings › Test).
    func test() {
        retryAt = .distantPast
        connect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.send(Settings.shared.hoverWave.rawValue) }
    }
}

// MARK: - Animation

enum Anim {
    static var enabled: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && Settings.shared.animations }

    /// Runs `changes` inside an animation context (or straight away when motion is reduced).
    static func run(_ duration: TimeInterval = 0.22, _ changes: () -> Void, done: (() -> Void)? = nil) {
        guard enabled else { changes(); done?(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            ctx.allowsImplicitAnimation = true
            changes()
        }, completionHandler: done)
    }

    /// Cross-fades a layer-backed view's next redraw.
    static func fade(_ view: NSView, duration: CFTimeInterval = 0.16) {
        guard enabled else { return }
        view.wantsLayer = true
        let t = CATransition()
        t.type = .fade
        t.duration = duration
        view.layer?.add(t, forKey: "fade")
    }

    /// Slides new content in from one side (into a folder: from the right; back: from the left).
    static func push(_ view: NSView, fromRight: Bool) {
        guard enabled else { return }
        view.wantsLayer = true
        let t = CATransition()
        t.type = .push
        t.subtype = fromRight ? .fromRight : .fromLeft
        t.duration = 0.2
        t.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
        view.layer?.add(t, forKey: "push")
        // A soft fade on top keeps it from feeling mechanical.
        let f = CABasicAnimation(keyPath: "opacity")
        f.fromValue = 0.4
        f.toValue = 1
        f.duration = 0.2
        view.layer?.add(f, forKey: "pushFade")
    }

    /// A springy press: shrink a touch, then settle back.
    static func press(_ view: NSView) {
        guard enabled, let layer = view.layer ?? { view.wantsLayer = true; return view.layer }() else { return }
        let b = view.bounds
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = CGPoint(x: view.frame.midX, y: view.frame.midY)
        _ = b
        let s = CASpringAnimation(keyPath: "transform.scale")
        s.fromValue = 0.86
        s.toValue = 1
        s.damping = 11
        s.stiffness = 320
        s.mass = 0.6
        s.duration = s.settlingDuration
        layer.add(s, forKey: "press")
    }

    /// A short pulse, for something that just accepted a drop or finished.
    static func pulse(_ view: NSView) {
        guard enabled else { return }
        view.wantsLayer = true
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [1, 0.55, 1]
        a.keyTimes = [0, 0.4, 1]
        a.duration = 0.35
        view.layer?.add(a, forKey: "pulse")
    }
}

/// Eases a value toward a target over a few frames; used for drawn things (tabs, hover glows).
final class Tween {
    private var timer: Timer?
    private(set) var value: CGFloat
    private var target: CGFloat
    private let onChange: (CGFloat) -> Void

    init(_ value: CGFloat = 0, onChange: @escaping (CGFloat) -> Void) {
        self.value = value
        target = value
        self.onChange = onChange
    }

    func animate(to t: CGFloat, speed: CGFloat = 0.28) {
        target = t
        guard Anim.enabled else { value = t; onChange(t); return }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] tm in
            guard let self else { tm.invalidate(); return }
            self.value += (self.target - self.value) * speed
            if abs(self.target - self.value) < 0.01 { self.value = self.target; tm.invalidate(); self.timer = nil }
            self.onChange(self.value)
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func set(_ t: CGFloat) {
        timer?.invalidate()
        timer = nil
        value = t
        target = t
        onChange(t)
    }
}
