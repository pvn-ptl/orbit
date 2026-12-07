import AppKit
import OrbitCore

/// The ring in the tab bar: overall progress of running jobs, spinning when the total isn't known,
/// orange when something needs attention. Click for the Job Manager.
final class JobsButton: NSView {
    weak var controller: BrowserWindowController?
    private var spin: CGFloat = 0
    private var timer: Timer?
    private var hovering = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?
    private var shownFraction: CGFloat = 0
    private var popover: NSPopover?

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Jobs"
        NotificationCenter.default.addObserver(self, selector: #selector(jobsChanged), name: .orbitJobsChanged, object: nil)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Jobs")
    }
    required init?(coder: NSCoder) { fatalError() }

    var hasJobs: Bool { !JobManager.shared.jobs.isEmpty }

    @objc private func jobsChanged() {
        let overall = JobManager.shared.overall
        if overall?.indeterminate == true || (overall != nil && Anim.enabled) {
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.spin += 0.09
                    let target = CGFloat(JobManager.shared.overall?.fraction ?? 1)
                    self.shownFraction += (target - self.shownFraction) * 0.2
                    self.needsDisplay = true
                }
                RunLoop.main.add(timer!, forMode: .common)
            }
        } else {
            timer?.invalidate()
            timer = nil
            shownFraction = CGFloat(overall?.fraction ?? 1)
        }
        if overall == nil, timer != nil { timer?.invalidate(); timer = nil }
        let visible = hasJobs
        if visible != !isHidden {
            if visible { isHidden = false; alphaValue = 0; Anim.run(0.25, { self.animator().alphaValue = 1 }); if !Anim.enabled { alphaValue = 1 } }
            else { isHidden = true }
            controller?.layoutTitleRow()
        }
        needsDisplay = true
        (popover?.contentViewController as? JobsListController)?.reload()
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let d = min(bounds.width, bounds.height) - 8
        let rect = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        if hovering { roundedFill(bounds.insetBy(dx: 1, dy: 1), t.hover, bounds.height / 2.4) }
        let lw: CGFloat = max(2, d * 0.14)
        let track = NSBezierPath(ovalIn: rect.insetBy(dx: lw / 2, dy: lw / 2))
        track.lineWidth = lw
        t.foreground.withAlphaComponent(0.14).setStroke()
        track.stroke()
        let mgr = JobManager.shared
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let radius = d / 2 - lw / 2
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if mgr.needsAttention {
            NSColor.systemOrange.setStroke()
            track.stroke()
            let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4))
            NSColor.systemOrange.setFill()
            dot.fill()
            return
        }
        guard let overall = mgr.overall else {
            // Everything done: a full ring with a check.
            gradientArc(ctx, center: center, radius: radius, width: lw, from: 0, to: 1)
            if let img = NSImage.symbol("checkmark", d * 0.36 / UIScale.last, .semibold)?.tinted(t.text) {
                img.draw(in: NSRect(x: center.x - img.size.width / 2, y: center.y - img.size.height / 2, width: img.size.width, height: img.size.height))
            }
            return
        }
        if overall.indeterminate {
            let start = spin.truncatingRemainder(dividingBy: 1)
            gradientArc(ctx, center: center, radius: radius, width: lw, from: start, to: start + 0.3)
        } else {
            gradientArc(ctx, center: center, radius: radius, width: lw, from: 0, to: max(0.03, shownFraction))
        }
        let count = mgr.jobs.filter(\.isActive).count
        if count > 1 {
            let s = "\(count)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(8.5, .semibold), .foregroundColor: t.text]
            let sz = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2), withAttributes: attrs)
        }
    }

    /// An arc from `from` to `to` (fractions of a turn, from 12 o'clock clockwise) in the accent gradient.
    private func gradientArc(_ ctx: CGContext, center: NSPoint, radius: CGFloat, width: CGFloat, from: CGFloat, to: CGFloat) {
        let steps = max(2, Int((to - from) * 60))
        let c1 = Theme.current.accent.usingColorSpace(.sRGB)!, c2 = Theme.current.accent2.usingColorSpace(.sRGB)!
        ctx.setLineCap(.round)
        ctx.setLineWidth(width)
        for i in 0..<steps {
            let a = from + (to - from) * CGFloat(i) / CGFloat(steps)
            let b = from + (to - from) * CGFloat(i + 1) / CGFloat(steps)
            let f = CGFloat(i) / CGFloat(steps)
            let color = NSColor(srgbRed: c1.redComponent + (c2.redComponent - c1.redComponent) * f,
                                green: c1.greenComponent + (c2.greenComponent - c1.greenComponent) * f,
                                blue: c1.blueComponent + (c2.blueComponent - c1.blueComponent) * f, alpha: 1)
            ctx.setStrokeColor(color.cgColor)
            ctx.addArc(center: center, radius: radius, startAngle: .pi / 2 - a * 2 * .pi, endAngle: .pi / 2 - b * 2 * .pi, clockwise: true)
            ctx.strokePath()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; Haptics.shared.hover(self) }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { Anim.press(self); toggle() }

    func toggle() {
        if let p = popover, p.isShown { p.close(); return }
        let p = NSPopover()
        p.behavior = .transient
        p.appearance = Theme.current.appearance
        p.contentViewController = JobsListController()
        p.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        popover = p
    }

    var isShowingList: Bool { popover?.isShown ?? false }
}

/// The Job Manager: one row per job with its controls.
final class JobsListController: NSViewController {
    private let stack = FlippedView()
    private let scroll = NSScrollView()
    private let clear = ClosureButton(title: "Clear Finished") { JobManager.shared.clearFinished() }
    private let empty = makeLabel("No jobs", size: 12, color: Theme.current.dimText)

    override func loadView() {
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        scroll.documentView = stack
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.orbitScroller()
        scroll.autohidesScrollers = true
        clear.controlSize = .small
        clear.bezelStyle = .inline
        v.addSubview(scroll)
        v.addSubview(clear)
        v.addSubview(empty)
        view = v
        reload()
    }

    func reload() {
        stack.subviews.forEach { $0.removeFromSuperview() }
        let jobs = JobManager.shared.jobs
        var y: CGFloat = 0
        for j in jobs {
            let row = JobRowView(job: j)
            row.frame = NSRect(x: 0, y: y, width: 400, height: 64)
            stack.addSubview(row)
            y += 64
        }
        let h = min(max(64, y), 64 * 5)
        stack.frame = NSRect(x: 0, y: 0, width: 400, height: max(y, 1))
        view.setFrameSize(NSSize(width: 400, height: h + 36))
        preferredContentSize = view.frame.size
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: h)
        clear.sizeToFit()
        clear.frame.origin = NSPoint(x: 400 - clear.frame.width - 12, y: h + 7)
        clear.isEnabled = jobs.contains { $0.state == .finished }
        empty.isHidden = !jobs.isEmpty
        empty.frame = NSRect(x: 16, y: 24, width: 200, height: 16)
    }
}

final class JobRowView: NSView {
    let job: Job
    private let title = makeLabel("", size: 12.5, weight: .medium)
    private let status = makeLabel("", size: 11, color: Theme.current.dimText)
    private let icon = NSImageView()
    private var buttons: [HoverButton] = []

    init(job: Job) {
        self.job = job
        super.init(frame: .zero)
        title.stringValue = job.title
        title.lineBreakMode = .byTruncatingMiddle
        status.stringValue = job.statusText
        status.lineBreakMode = .byTruncatingMiddle
        let sym: String
        switch job {
        case is TransferJob: sym = (job as! TransferJob).op == .copy ? "doc.on.doc.fill" : "arrow.right.doc.on.clipboard"
        case is SizeJob: sym = "scalemass.fill"
        case is CompressJob: sym = "archivebox.fill"
        default: sym = "magnifyingglass"
        }
        icon.image = .symbol(sym, 15, .medium)
        icon.contentTintColor = job.state == .needsAttention ? .systemOrange : Theme.current.accent
        for v in [icon, title, status] as [NSView] { addSubview(v) }
        func add(_ s: String, _ tip: String, _ run: @escaping () -> Void) {
            let b = HoverButton(symbol: s, size: 11, target: nil, action: nil)
            b.toolTip = tip
            let c = ClosureButton(title: "", run: run)
            b.target = c
            b.action = #selector(NSButton.performClick(_:))
            objc_setAssociatedObject(b, "run", c, .OBJC_ASSOCIATION_RETAIN)
            buttons.append(b)
            addSubview(b)
        }
        if job.canPause { add("pause.fill", "Pause") { job.pause() } }
        if job.canResume { add("play.fill", "Resume") { job.resume() } }
        if job.canRetry { add("arrow.clockwise", "Retry") { job.retry() } }
        if let t = job as? TransferJob, t.canPutBack { add("arrow.uturn.backward", "Stop and Put Back (undo what's done so far)") { t.stopAndPutBack() } }
        if job.canCancel { add("xmark", "Cancel") { job.cancel() } }
        if job.canDiscard { add("trash", "Discard (removes partly copied files)") { job.discard() } }
        if job.state == .finished { add("checkmark.circle", "Dismiss") { JobManager.shared.remove(job) } }
        var tip = job.items.prefix(30).map(\.lastPathComponent).joined(separator: "\n")
        if job.items.count > 30 { tip += "\n…and \(job.items.count - 30) more" }
        if let to = job.to { tip += "\n→ \(to.path)" }
        if !job.failures.isEmpty { tip += "\n\n" + job.failures.prefix(8).map { "⚠︎ \($0.item.lastPathComponent): \($0.reason)" }.joined(separator: "\n") }
        toolTip = tip
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 14, y: 14, width: 20, height: 20)
        let bw = CGFloat(buttons.count) * 24
        title.frame = NSRect(x: 44, y: 10, width: bounds.width - 56 - bw, height: 17)
        status.frame = NSRect(x: 44, y: 28, width: bounds.width - 56 - bw, height: 15)
        for (i, b) in buttons.enumerated() { b.frame = NSRect(x: bounds.width - 12 - bw + CGFloat(i) * 24, y: 16, width: 22, height: 22) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let bar = NSRect(x: 44, y: 49, width: bounds.width - 58, height: 4)
        roundedFill(bar, Theme.current.foreground.withAlphaComponent(0.1), 2)
        if job.indeterminate && job.isActive {
            gradientFill(bar, radius: 2, alpha: 0.5)
        } else {
            let f = job.state == .finished ? 1 : CGFloat(job.fraction)
            if f > 0 {
                if job.state == .needsAttention { roundedFill(NSRect(x: bar.minX, y: bar.minY, width: bar.width * f, height: 4), .systemOrange, 2) }
                else { gradientFill(NSRect(x: bar.minX, y: bar.minY, width: max(4, bar.width * f), height: 4), radius: 2) }
            }
        }
        Theme.current.border.setFill()
        NSRect(x: 14, y: bounds.height - 1, width: bounds.width - 28, height: 1).fill()
    }
}
