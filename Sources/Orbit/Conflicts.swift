import AppKit
import OrbitCore
import QuickLookThumbnailing

/// Asks what to do when an item being copied or moved meets one with the same name.
/// One question at a time; each job's worker waits on its answer.
final class ConflictResolver: NSObject, NSWindowDelegate {
    static let shared = ConflictResolver()
    /// The self-test answers without showing the window.
    var autoAnswer: ((ConflictQuestion) -> ConflictDecision)?

    private var queue: [(ConflictQuestion, Job, (ConflictDecision) -> Void)] = []
    private var panel: NSPanel?
    private var current: ((ConflictDecision) -> Void)?
    private var applyAll: NSButton?

    func ask(_ q: ConflictQuestion, job: Job, completion: @escaping (ConflictDecision) -> Void) {
        if let autoAnswer { completion(autoAnswer(q)); return }
        queue.append((q, job, completion))
        if current == nil { next() }
    }

    private func next() {
        guard !queue.isEmpty else { panel?.orderOut(nil); current = nil; return }
        let (q, job, done) = queue.removeFirst()
        current = done
        job.state = .needsAttention
        show(q, job: job)
        Haptics.shared.alert()
    }

    private func answer(_ a: ConflictAnswer, job: Job?) {
        let all = applyAll?.state == .on
        if let job, job.state == .needsAttention { job.state = .running }
        let c = current
        current = nil
        c?(ConflictDecision(a, forAll: all))
        next()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        answer(.abort, job: nil)
        return false
    }

    // MARK: Window

    private func show(_ q: ConflictQuestion, job: Job) {
        let p = panel ?? {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300), styleMask: [.titled, .closable, .fullSizeContentView],
                            backing: .buffered, defer: false)
            p.titlebarAppearsTransparent = true
            p.isFloatingPanel = true
            p.level = .floating
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.delegate = self
            panel = p
            return p
        }()
        p.appearance = Theme.current.appearance
        p.title = "Name Conflict"

        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 560, height: 300))
        let bg = NSVisualEffectView(frame: root.bounds)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.autoresizingMask = [.width, .height]
        root.addSubview(bg)

        let noun: String
        switch q.kind {
        case .folder: noun = "folder"
        case .package: noun = "package"
        case .link: noun = "link"
        case .file: noun = "file"
        }
        let title = makeLabel("A \(noun) named “\(q.existing.lastPathComponent)” already exists", size: 14, weight: .semibold)
        title.frame = NSRect(x: 24, y: 34, width: 512, height: 20)
        root.addSubview(title)
        let sub = makeLabel("in “\(q.existing.deletingLastPathComponent().lastPathComponent)” · \(job.title)", size: 12, color: Theme.current.dimText)
        sub.frame = NSRect(x: 24, y: 56, width: 512, height: 16)
        root.addSubview(sub)

        let left = ConflictCard(url: q.source, caption: q.op == .copy ? "Copying" : "Moving")
        let right = ConflictCard(url: q.existing, caption: "Already there")
        left.frame = NSRect(x: 24, y: 86, width: 248, height: 120)
        right.frame = NSRect(x: 288, y: 86, width: 248, height: 120)
        left.compare(to: right)
        root.addSubview(left)
        root.addSubview(right)

        let all = NSButton(checkboxWithTitle: "Apply to all \(noun)s", target: nil, action: nil)
        all.frame = NSRect(x: 24, y: 222, width: 220, height: 18)
        root.addSubview(all)
        applyAll = all

        var buttons: [(String, ConflictAnswer)] = [("Stop", .abort), ("Skip", .skip), ("Keep Both", .keepBoth)]
        switch q.kind {
        case .folder: buttons += [("Merge", .merge), ("Replace", .trashAndReplace)]
        case .file: buttons += [("Replace", .overwrite)]
        case .package, .link: buttons += [("Replace", .trashAndReplace)]
        }
        var x: CGFloat = 536
        for (i, (t, a)) in buttons.enumerated().reversed() {
            let b = ClosureButton(title: t) { [weak self, weak job] in self?.answer(a, job: job) }
            b.bezelStyle = .rounded
            b.sizeToFit()
            b.frame.size.width = max(b.frame.width + 8, 72)
            x -= b.frame.width
            b.frame.origin = NSPoint(x: x, y: 254)
            x -= 8
            if i == buttons.count - 1 { b.keyEquivalent = "\r" }
            if a == .abort { b.keyEquivalent = "\u{1b}" }
            if a == .overwrite || a == .trashAndReplace { b.hasDestructiveAction = true }
            root.addSubview(b)
        }
        let tip = makeLabel(q.kind == .folder ? "Merge keeps both folders' contents; Replace moves the existing folder to the Trash." : "", size: 11, color: Theme.current.faintText)
        tip.frame = NSRect(x: 24, y: 242, width: 512, height: 14)
        tip.isHidden = true
        root.addSubview(tip)
        p.contentView = root
        p.setContentSize(root.frame.size)
        if !p.isVisible {
            if let w = NSApp.keyWindow ?? NSApp.mainWindow {
                p.setFrameOrigin(NSPoint(x: w.frame.midX - 280, y: w.frame.midY - 100))
            } else { p.center() }
        }
        p.makeKeyAndOrderFront(nil)
        Anim.pulse(root)
    }
}

/// One side of the conflict: thumbnail, name, size and date.
final class ConflictCard: NSView {
    let url: URL
    private let thumb = NSImageView()
    private let info = makeLabel("", size: 11.5, color: Theme.current.dimText)
    private let name = makeLabel("", size: 12.5, weight: .medium)
    private let caption: NSTextField
    var size: Int64?
    var modified: Date?

    init(url: URL, caption: String) {
        self.url = url
        self.caption = makeLabel(caption, size: 11.5, weight: .medium, color: Theme.current.faintText)
        super.init(frame: .zero)
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
        size = v?.fileSize.map(Int64.init)
        modified = v?.contentModificationDate
        if v?.isDirectory == true {
            size = nil
            let n = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
            info.toolTip = "\(n) items"
        }
        thumb.image = url.isFileURL ? NSWorkspace.shared.icon(forFile: url.path) : NSWorkspace.shared.icon(for: .data)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        name.stringValue = url.lastPathComponent
        info.maximumNumberOfLines = 2
        info.lineBreakMode = .byWordWrapping
        for v in [thumb, name, info, self.caption] as [NSView] { addSubview(v) }
        if url.isFileURL {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 64, height: 64), scale: 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                guard let rep else { return }
                DispatchQueue.main.async { self.thumb.image = rep.nsImage }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func compare(to other: ConflictCard) {
        func line(_ c: ConflictCard, _ o: ConflictCard) -> String {
            var parts: [String] = []
            if let s = c.size { parts.append(SizeFormat.string(s, units: Settings.shared.sizeUnits) + (o.size.map { s > $0 ? " · larger" : s < $0 ? " · smaller" : "" } ?? "")) }
            if let m = c.modified {
                let d = DateFormatter.localizedString(from: m, dateStyle: .medium, timeStyle: .short)
                parts.append(d + (o.modified.map { m > $0 ? " · newer" : m < $0 ? " · older" : "" } ?? ""))
            }
            return parts.joined(separator: "\n")
        }
        info.stringValue = line(self, other)
        other.info.stringValue = line(other, self)
    }

    override func layout() {
        super.layout()
        caption.frame = NSRect(x: 12, y: 10, width: bounds.width - 24, height: 14)
        thumb.frame = NSRect(x: 12, y: 32, width: 56, height: 56)
        name.frame = NSRect(x: 78, y: 34, width: bounds.width - 90, height: 18)
        info.frame = NSRect(x: 78, y: 56, width: bounds.width - 90, height: 34)
    }

    override func draw(_ dirtyRect: NSRect) {
        roundedFill(bounds, Theme.current.card, Theme.current.radius)
    }
}

/// A push button that runs a closure.
final class ClosureButton: NSButton {
    private var run: () -> Void = {}
    convenience init(title: String, run: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.run = run
        target = self
        action = #selector(fire)
        bezelStyle = .rounded
    }
    @objc private func fire() { run() }
}
