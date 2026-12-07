import AppKit
import OrbitCore

// Mac Care: Orbit's front end for Mole (https://github.com/tw93/mole). Orbit runs the user's own `mo` command and shows
// what it reports, all in this window. Every scan ends in a list to tick; nothing is removed until you confirm it here.
// Where Mole would wait for a key ("y", Enter) Orbit answers for you after you've confirmed; a password is asked for by macOS.

enum MoleCLI {
    static var executable: String? {
        ["/opt/homebrew/bin/mo", "/usr/local/bin/mo", NSHomeDirectory() + "/.local/bin/mo"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var installed: Bool { executable != nil }

    /// Mole's own scripts, for the lists built into it (its default keep list, its optimize tasks).
    static func script(_ relative: String) -> String? {
        guard let exe = executable else { return nil }
        let dir = URL(fileURLWithPath: exe).resolvingSymlinksInPath().deletingLastPathComponent()
        return try? String(contentsOf: dir.appendingPathComponent(relative), encoding: .utf8)
    }

    /// Runs `mo`. `input` is typed into it, for the questions it asks after you've already said yes here.
    @discardableResult
    static func run(_ args: [String], input: String? = nil, keepTail: Int? = nil, stream: ((String) -> Void)? = nil, done: @escaping (Int32, String) -> Void) -> Process? {
        guard let exe = executable else { done(-1, "Mole isn't installed. Install it with: brew install mole"); return nil }
        return Shell.run(exe, args, input: input, keepTail: keepTail, stream: stream, done: done)
    }

    /// Mole's answers to read-only questions, kept between launches so a page can show the last one at once.
    enum Memory {
        static var dir: URL { StateStore.directory.appendingPathComponent("Mac Care", isDirectory: true) }
        private static func file(_ args: [String]) -> URL { dir.appendingPathComponent(Hashing.hex(args.joined(separator: "\u{1f}")) + ".txt") }
        static func get(_ args: [String]) -> (out: String, at: Date)? {
            let f = file(args)
            guard let s = try? String(contentsOf: f, encoding: .utf8),
                  let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
            return (s, d)
        }
        static func put(_ args: [String], _ out: String) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? out.write(to: file(args), atomically: true, encoding: .utf8)
        }
        static func forget(_ args: [String]) { try? FileManager.default.removeItem(at: file(args)) }
    }

    private static var inflight: [String: [(Int32, String) -> Void]] = [:]
    /// Runs a read-only command once however many pages ask for it at the same time, and remembers a good answer.
    @discardableResult
    static func fetch(_ args: [String], input: String? = nil, stream: ((String) -> Void)? = nil, done: @escaping (Int32, String) -> Void) -> Process? {
        let k = args.joined(separator: "\u{1f}")
        if inflight[k] != nil { inflight[k]!.append(done); return nil }
        inflight[k] = [done]
        let t0 = CACurrentMediaTime()
        return run(args, input: input, stream: stream) { code, out in
            Perf.log(String(format: "care: mo %@ took %.1f s", args.joined(separator: " "), CACurrentMediaTime() - t0))
            if code == 0 { Memory.put(args, out) }
            (inflight.removeValue(forKey: k) ?? []).forEach { $0(code, out) }
        }
    }

    static func ago(_ d: Date) -> String {
        if Date().timeIntervalSince(d) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: d, relativeTo: Date())
    }

    static func version(_ done: @escaping (String?) -> Void) {
        run(["--version"]) { _, out in
            let line = MoleOutput.plain(out).components(separatedBy: "\n").first { $0.range(of: #"\d+\.\d+"#, options: .regularExpression) != nil }
            done(line.flatMap { l in l.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression).map { String(l[$0]) } })
        }
    }

    static func freeSpace() -> Int64 { Volumes.freeSpace(at: URL(fileURLWithPath: NSHomeDirectory())) ?? 0 }
}

/// Gives a Mole settings file different text for one run and puts the original back afterwards. If Orbit quits before
/// the run ends, the next Mac Care window puts it back. A change someone else made in the meantime is left alone.
final class MoleLease {
    private struct Record: Codable { var path: String; var original: String?; var lent: String }
    private static var dir: URL { MoleCLI.Memory.dir.appendingPathComponent("Lent", isDirectory: true) }
    private let record: URL
    private var returned = false

    init?(_ file: URL, text: String) {
        let fm = FileManager.default
        record = Self.dir.appendingPathComponent(Hashing.hex(file.path) + ".json")
        let original = try? String(contentsOf: file, encoding: .utf8)
        do {
            try fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(Record(path: file.path, original: original, lent: text)).write(to: record, options: .atomic)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            try? fm.removeItem(at: record)
            return nil
        }
    }

    func giveBack() {
        guard !returned else { return }
        returned = true
        if let d = try? Data(contentsOf: record), let rec = try? JSONDecoder().decode(Record.self, from: d) { Self.restore(rec) }
        try? FileManager.default.removeItem(at: record)
    }

    private static func restore(_ rec: Record) {
        let u = URL(fileURLWithPath: rec.path)
        let now = try? String(contentsOf: u, encoding: .utf8)
        guard now == rec.lent || now == nil else { return }
        if let o = rec.original { try? o.write(to: u, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: u) }
    }

    /// Puts back whatever was still lent when Orbit last quit.
    static func recover() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            if let d = try? Data(contentsOf: f), let rec = try? JSONDecoder().decode(Record.self, from: d) { restore(rec) }
            try? fm.removeItem(at: f)
        }
    }
}

final class MacCareWindow: ToolWindowController {
    enum Section: Int, CaseIterable {
        case overview, clean, uninstall, disk, projects, installers, optimize
        var title: String { ["Status", "Clean", "Apps", "Disk Space", "Project Junk", "Installers", "Optimize"][rawValue] }
        var body: CelestialBody { [.earth, .comet, .saturn, .jupiter, .mars, .moon, .sun][rawValue] }
    }
    private(set) static var shared: MacCareWindow?

    private let rail = CareRail()
    /// The surface the pages sit on, as in the browser; the rail's selected row is a tab into it.
    private let sheet = NSView()
    private let footer = makeLabel(size: 10.5, color: Theme.current.faintText)
    private var pages: [Section: CarePage] = [:]
    private(set) var current: Section = .overview

    static func show(_ section: Section = .overview, app: String? = nil, folder: URL? = nil) {
        let w = shared ?? MacCareWindow()
        shared = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.select(section)
        if let app { (w.page(.uninstall) as? AppsPage)?.focus(appPath: app) }
        if let folder { (w.page(.disk) as? DiskPage)?.analyze(folder) }
    }

    init() {
        super.init(title: "Mac Care", size: NSSize(width: 1120, height: 760), autosave: "OrbitMacCare")
        window?.minSize = NSSize(width: 900, height: 600)
        MoleLease.recover()
        rail.items = Section.allCases.map { .init(title: $0.title, body: $0.body) }
        rail.onSelect = { [weak self] i in self?.select(Section(rawValue: i)!) }
        sheet.wantsLayer = true
        sheet.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        restyleSheet()
        NotificationCenter.default.addObserver(self, selector: #selector(restyleSheet), name: .orbitThemeChanged, object: nil)
        root.addSubview(sheet)
        root.addSubview(rail)
        root.addSubview(footer)
        footer.stringValue = MoleCLI.installed ? "Powered by Mole" : "Mole isn't installed — brew install mole"
        MoleCLI.version { [weak self] v in if let v { self?.footer.stringValue = "Powered by Mole \(v) · GPL-3.0" } }
        // The app list takes Mole several seconds: start it now, so Apps is ready when it's opened.
        if MoleCLI.installed { MoleCLI.fetch(["uninstall", "--list"]) { _, _ in } }
        rail.setDetail(Section.disk.rawValue, "\(MoleCLI.freeSpace().bytesText) free")
        select(.overview)
        // Every tool's news in the rail, from its last run or a quick look, without waiting for it to be opened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            for s in Section.allCases where s != self.current { self.page(s).prefetch() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @discardableResult
    func page(_ s: Section) -> CarePage {
        if let p = pages[s] { return p }
        let p: CarePage
        switch s {
        case .overview: p = OverviewPage()
        case .clean: p = CleanPage()
        case .uninstall: p = AppsPage()
        case .disk: p = DiskPage()
        case .projects: p = ProjectsPage()
        case .installers: p = InstallersPage()
        case .optimize: p = OptimizePage()
        }
        p.hero.body = s.body
        p.onWorking = { [weak self] on in self?.rail.setWorking(s.rawValue, on) }
        p.onDetail = { [weak self] t in self?.rail.setDetail(s.rawValue, t) }
        p.isHidden = s != current
        pages[s] = p
        root.addSubview(p)
        root.needsLayout = true
        return p
    }

    func select(_ s: Section) {
        if let old = pages[current], current != s { old.disappear(); old.isHidden = true }
        current = s
        rail.selected = s.rawValue
        let p = page(s)
        p.isHidden = false
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
        p.appear()
        Anim.fade(p)
    }

    @objc private func restyleSheet() {
        sheet.layer?.backgroundColor = Theme.current.sheet.cgColor
        sheet.layer?.cornerRadius = Theme.s(12)
        rail.needsDisplay = true
    }

    override func layoutContent(_ b: NSRect) {
        let navW: CGFloat = 214
        sheet.frame = NSRect(x: navW, y: Theme.s(10), width: b.width - navW, height: b.height - Theme.s(10))
        rail.frame = NSRect(x: 0, y: 0, width: navW, height: b.height - 30)
        footer.frame = NSRect(x: 20, y: b.height - 28, width: navW - 24, height: 16)
        for p in pages.values { p.frame = NSRect(x: navW, y: 0, width: b.width - navW, height: b.height) }
    }

    override func windowWillClose(_ notification: Notification) { pages.values.forEach { $0.disappear() } }
}

/// One tool of Mac Care: its body, which turns while it works, a title and a line about it.
class CarePage: NSView {
    let hero: BodyView
    let heading = makeLabel(size: 24, weight: .semibold)
    let blurb = makeLabel(size: 12.5, color: Theme.current.dimText)
    /// The window's rail follows these.
    var onWorking: ((Bool) -> Void)?
    var onDetail: ((String?) -> Void)?
    var working = false { didSet { if working != oldValue { hero.spinning = working; onWorking?(working) } } }
    var railDetail: String? { didSet { if railDetail != oldValue { onDetail?(railDetail) } } }
    override var isFlipped: Bool { true }

    init(title: String, blurb text: String, body: CelestialBody = .earth) {
        hero = BodyView(body)
        super.init(frame: .zero)
        heading.stringValue = title
        blurb.stringValue = text
        blurb.maximumNumberOfLines = 2
        blurb.lineBreakMode = .byWordWrapping
        blurb.cell?.wraps = true
        addSubview(hero)
        addSubview(heading)
        addSubview(blurb)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The area under the heading.
    var body: NSRect { NSRect(x: 28, y: 118, width: bounds.width - 56, height: bounds.height - 142) }
    /// The bar along the bottom, and the area above it.
    var barFrame: NSRect { NSRect(x: 28, y: bounds.height - 22 - 58, width: bounds.width - 56, height: 58) }
    var bodyAboveBar: NSRect { let b = body; return NSRect(x: b.minX, y: b.minY, width: b.width, height: barFrame.minY - 12 - b.minY) }

    override func layout() {
        super.layout()
        hero.frame = NSRect(x: 20, y: 30, width: 72, height: 72)
        heading.frame = NSRect(x: 100, y: 40, width: max(100, bounds.width - 100 - 340), height: 32)
        blurb.frame = NSRect(x: 100, y: 74, width: max(200, min(660, bounds.width - 100 - 300)), height: 36)
    }
    func appear() {}
    func disappear() {}
    /// Loads enough to put news in the rail, without showing anything.
    func prefetch() {}

    /// Places buttons right-aligned at the top.
    func layoutButtons(_ buttons: [PillButton]) {
        var x = bounds.width - 28
        for b in buttons.reversed() where !b.isHidden {
            let w = b.preferredWidth
            x -= w
            b.frame = NSRect(x: x, y: 42, width: w, height: 30)
            x -= 8
        }
    }
}

// MARK: Overview

private final class OverviewPage: CarePage {
    private let ring = RingGauge()
    private let headline = makeLabel(size: 17, weight: .semibold)
    private let machine = makeLabel(size: 12, color: Theme.current.dimText)
    private let cpuCard = CardView(), memCard = CardView(), diskCard = CardView(), netCard = CardView(), procCard = CardView()
    private let cpu = MeterBar(), cores = CoreBars()
    private let mem = MeterBar(), swap = MeterBar()
    private var disks: [MeterBar] = []
    private let net = makeLabel(size: 12.5), battery = makeLabel(size: 12.5), thermal = makeLabel(size: 12.5, color: Theme.current.dimText)
    private let procs = makeLabel(size: 12)
    private var process: Process?
    private var buffer = ""

    init() {
        super.init(title: "Status", blurb: "Processor, memory, disks, network, battery, temperature and the busiest apps, live from Mole’s status collector every two seconds.", body: .earth)
        ring.text = "–"
        ring.caption = "health"
        for (c, t, s) in [(cpuCard, "Processor", "cpu"), (memCard, "Memory", "memorychip"), (diskCard, "Disks", "internaldrive"),
                          (netCard, "Network and power", "antenna.radiowaves.left.and.right"), (procCard, "Busiest apps", "list.bullet.rectangle")] {
            c.title = t; c.symbol = s; addSubview(c)
        }
        cpuCard.addSubview(cpu); cpuCard.addSubview(cores)
        memCard.addSubview(mem); memCard.addSubview(swap)
        netCard.addSubview(net); netCard.addSubview(battery); netCard.addSubview(thermal)
        procs.maximumNumberOfLines = 0
        procs.font = Theme.mono(11.5)
        procCard.addSubview(procs)
        [ring, headline, machine].forEach(addSubview)
        machine.lineBreakMode = .byTruncatingTail
    }
    required init?(coder: NSCoder) { fatalError() }

    override func appear() {
        hero.speed = 0.12
        hero.spinning = MoleCLI.installed
        guard process == nil else { return }
        guard MoleCLI.installed else { headline.stringValue = "Mole isn't installed"; machine.stringValue = "Install it with: brew install mole"; return }
        // The last reading at once, a fresh one in a moment, then the live stream (of which only the tail is kept).
        if let last = MoleCLI.Memory.get(["status", "--json"]) { apply(Data(last.out.utf8)) }
        MoleCLI.fetch(["status", "--json"]) { [weak self] _, out in self?.apply(Data(out.utf8)) }
        buffer = ""
        process = MoleCLI.run(["status", "--watch", "--interval", "2s"], keepTail: 64_000, stream: { [weak self] all in
            guard let self else { return }
            let lines = all.components(separatedBy: "\n")
            if lines.count >= 2, let last = lines[lines.count - 2].data(using: .utf8) { self.apply(last) }
        }, done: { [weak self] _, _ in self?.process = nil })
    }
    override func disappear() { process?.terminate(); process = nil; hero.spinning = false }
    override func prefetch() { if let last = MoleCLI.Memory.get(["status", "--json"]) { apply(Data(last.out.utf8)) } }

    private func apply(_ data: Data) {
        guard let s = MoleStatus.parse(data) else { return }
        let score = s.health_score ?? 0
        ring.value = Double(score) / 100
        ring.text = "\(score)"
        railDetail = "Health \(score) · \((s.health_score_msg ?? "").lowercased())"
        headline.stringValue = "Your Mac is in \((s.health_score_msg ?? "good").lowercased()) shape"
        let h = s.hardware
        machine.stringValue = [h?.model, h?.cpu_model, h?.total_ram, h?.os_version, s.uptime.map { "up \($0)" }].compactMap { $0 }.joined(separator: "  ·  ")
        if let c = s.cpu {
            cpu.label = "Usage"
            cpu.value = c.usage / 100
            cpu.valueText = String(format: "%.0f%%  ·  load %.2f", c.usage, c.load1 ?? 0)
            cores.values = (c.per_core ?? []).map { $0 / 100 }
        }
        if let m = s.memory {
            mem.label = "In use"
            mem.value = m.used_percent / 100
            mem.warnAbove = 0.92
            mem.valueText = "\(SizeFormat.string(m.used, units: .binary)) of \(SizeFormat.string(m.total, units: .binary))"
            swap.label = "Swap"
            let st = max(1, m.swap_total ?? 1)
            swap.value = Double(m.swap_used ?? 0) / Double(st)
            swap.valueText = "\(SizeFormat.string(m.swap_used ?? 0, units: .binary)) of \(SizeFormat.string(st, units: .binary))"
        }
        let ds = s.disks ?? []
        while disks.count < ds.count { let m = MeterBar(); disks.append(m); diskCard.addSubview(m) }
        while disks.count > ds.count { disks.removeLast().removeFromSuperview() }
        for (m, d) in zip(disks, ds) {
            m.label = d.mount == "/" ? "Macintosh HD" : (d.mount as NSString).lastPathComponent
            m.value = d.used_percent / 100
            m.valueText = "\(SizeFormat.string(max(0, d.total - d.used), units: .decimal)) free"
        }
        if let n = s.network?.first(where: { ($0.rx_rate_mbs ?? 0) + ($0.tx_rate_mbs ?? 0) > 0 }) ?? s.network?.first {
            net.stringValue = String(format: "↓ %.2f MB/s   ↑ %.2f MB/s   %@", n.rx_rate_mbs ?? 0, n.tx_rate_mbs ?? 0, n.name)
        }
        if let b = s.batteries?.first {
            battery.stringValue = String(format: "Battery %.0f%%", b.percent ?? 0) + [b.status, b.health.map { "health \($0)" }, b.cycle_count.map { "\($0) cycles" }].compactMap { $0 }.map { "  ·  \($0)" }.joined()
        } else { battery.stringValue = "On power adapter" }
        var th: [String] = []
        if let t = s.thermal?.cpu_temp, t > 0 { th.append(String(format: "CPU %.0f °C", t)) }
        if let p = s.thermal?.system_power, p > 0 { th.append(String(format: "%.1f W", p)) }
        if let n = s.thermal?.fan_count { th.append(n == 0 ? "Fanless" : String(format: "Fans %.0f rpm", s.thermal?.fan_speed ?? 0)) }
        if let n = s.procs { th.append("\(n) processes") }
        if let t = s.trash_size, t > 0 { th.append("Trash \(SizeFormat.string(t, units: .decimal))") }
        thermal.stringValue = th.joined(separator: "  ·  ")
        top = s.top_processes ?? []
        drawProcs()
        needsLayout = true
    }

    private var top: [MoleStatus.Proc] = []
    private var lastProcWidth: CGFloat = 0
    /// Name, CPU and memory in columns, via tab stops set from the card's width.
    private func drawProcs() {
        let style = NSMutableParagraphStyle()
        let w = max(200, procCard.frame.width - 32)
        style.tabStops = [NSTextTab(textAlignment: .right, location: w - 96), NSTextTab(textAlignment: .right, location: w - 6)]
        style.lineSpacing = 5
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString()
        for (k, p) in top.prefix(7).enumerated() {
            let name = p.name.count > 30 ? String(p.name.prefix(29)) + "…" : p.name
            text.append(NSAttributedString(string: (k > 0 ? "\n" : "") + name, attributes: [.font: Theme.font(12), .foregroundColor: Theme.current.text, .paragraphStyle: style]))
            text.append(NSAttributedString(string: String(format: "\t%.1f%%\t", p.cpu) + SizeFormat.string(p.memory_bytes ?? 0, units: .binary),
                                           attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: Theme.current.dimText, .paragraphStyle: style]))
        }
        procs.attributedStringValue = text
    }

    override func layout() {
        super.layout()
        let b = body
        ring.frame = NSRect(x: b.minX, y: b.minY, width: 150, height: 150)
        headline.frame = NSRect(x: b.minX + 172, y: b.minY + 44, width: b.width - 172, height: 24)
        machine.frame = NSRect(x: b.minX + 172, y: b.minY + 74, width: b.width - 172, height: 18)
        let top = b.minY + 170
        let gap: CGFloat = 14
        let cw = (b.width - gap) / 2
        let ch: CGFloat = 150
        cpuCard.frame = NSRect(x: b.minX, y: top, width: cw, height: ch)
        memCard.frame = NSRect(x: b.minX + cw + gap, y: top, width: cw, height: ch)
        diskCard.frame = NSRect(x: b.minX, y: top + ch + gap, width: cw, height: max(ch, CGFloat(46 + 36 * disks.count)))
        netCard.frame = NSRect(x: b.minX + cw + gap, y: top + ch + gap, width: cw, height: 110)
        procCard.frame = NSRect(x: b.minX + cw + gap, y: netCard.frame.maxY + gap, width: cw, height: max(80, b.maxY - netCard.frame.maxY - gap))
        let iw = cw - 32
        cpu.frame = NSRect(x: 16, y: 44, width: iw, height: 30)
        cores.frame = NSRect(x: 16, y: 88, width: iw, height: 46)
        mem.frame = NSRect(x: 16, y: 44, width: iw, height: 30)
        swap.frame = NSRect(x: 16, y: 92, width: iw, height: 30)
        for (i, d) in disks.enumerated() { d.frame = NSRect(x: 16, y: 44 + CGFloat(i) * 36, width: iw, height: 30) }
        net.frame = NSRect(x: 16, y: 40, width: iw, height: 18)
        battery.frame = NSRect(x: 16, y: 62, width: iw, height: 18)
        thermal.frame = NSRect(x: 16, y: 84, width: iw, height: 18)
        procs.frame = NSRect(x: 16, y: 40, width: iw, height: procCard.frame.height - 48)
        if abs(lastProcWidth - iw) > 1 { lastProcWidth = iw; drawProcs() }
    }
}

/// One bar per core.
private final class CoreBars: NSView {
    var values: [Double] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard !values.isEmpty else { return }
        let gap: CGFloat = 4
        let w = (bounds.width - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
        for (i, v) in values.enumerated() {
            let x = CGFloat(i) * (w + gap)
            roundedFill(NSRect(x: x, y: 0, width: w, height: bounds.height), Theme.current.foreground.withAlphaComponent(0.07), 3)
            let h = max(3, bounds.height * CGFloat(min(1, v)))
            roundedFill(NSRect(x: x, y: bounds.height - h, width: w, height: h), Theme.current.foreground.withAlphaComponent(0.32), 3)
        }
    }
}

final class RowList: NSScrollView {
    struct Row { var icon: NSImage?; var title: String; var subtitle: String; var trailing: String }
    var rows: [Row] = [] { didSet { if selected >= rows.count { selected = rows.isEmpty ? -1 : 0 }; doc.needsDisplay = true; needsLayout = true } }
    var selected = 0 { didSet { doc.needsDisplay = true } }
    var onSelect: ((Int) -> Void)?
    var onDoubleClick: ((Int) -> Void)?
    var menuFor: ((Int) -> NSMenu?)?
    var rowHeight: CGFloat = 46
    private let doc = Doc()

    override init(frame: NSRect) {
        super.init(frame: frame)
        documentView = doc
        doc.owner = self
        drawsBackground = false
        hasVerticalScroller = true
        orbitScroller()
        autohidesScrollers = true
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = Theme.current.foreground.withAlphaComponent(0.04).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        doc.frame = NSRect(x: 0, y: 0, width: contentSize.width, height: max(contentSize.height, CGFloat(rows.count) * rowHeight + 8))
    }
    func scrollTo(_ i: Int) { doc.scrollToVisible(NSRect(x: 0, y: CGFloat(i) * rowHeight, width: 10, height: rowHeight * 2)) }

    final class Doc: NSView {
        weak var owner: RowList?
        override var isFlipped: Bool { true }
        private func index(_ e: NSEvent) -> Int? {
            guard let o = owner else { return nil }
            let i = Int((convert(e.locationInWindow, from: nil).y - 4) / o.rowHeight)
            return o.rows.indices.contains(i) ? i : nil
        }
        override func mouseDown(with event: NSEvent) {
            guard let o = owner, let i = index(event) else { return }
            o.selected = i
            o.onSelect?(i)
            if event.clickCount == 2 { o.onDoubleClick?(i) }
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            guard let o = owner, let i = index(event) else { return nil }
            o.selected = i
            o.onSelect?(i)
            return o.menuFor?(i)
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let o = owner else { return }
            let t = Theme.current
            let first = max(0, Int((dirtyRect.minY - 4) / o.rowHeight)), last = min(o.rows.count, Int((dirtyRect.maxY - 4) / o.rowHeight) + 1)
            guard first < last else { return }
            for i in first..<last {
                let r = NSRect(x: 6, y: 4 + CGFloat(i) * o.rowHeight, width: bounds.width - 12, height: o.rowHeight - 2)
                if i == o.selected { roundedFill(r, t.selectionFill, 9) }
                let row = o.rows[i]
                let isz = o.rowHeight - 14
                row.icon?.draw(in: NSRect(x: r.minX + 8, y: r.midY - isz / 2, width: isz, height: isz), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let tx = r.minX + (row.icon == nil ? 12 : isz + 18)
                let ta: [NSAttributedString.Key: Any] = [.font: Theme.font(13, .medium), .foregroundColor: t.text]
                let sa: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: i == o.selected ? t.text.withAlphaComponent(0.75) : t.dimText]
                let ra: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .semibold), .foregroundColor: t.dimText]
                let rw = (row.trailing as NSString).size(withAttributes: ra).width
                let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
                (row.title as NSString).draw(in: NSRect(x: tx, y: r.minY + 5, width: r.maxX - tx - rw - 20, height: 18), withAttributes: ta.merging([.paragraphStyle: style]) { $1 })
                (row.subtitle as NSString).draw(in: NSRect(x: tx, y: r.minY + 24, width: r.maxX - tx - rw - 20, height: 16), withAttributes: sa.merging([.paragraphStyle: style]) { $1 })
                (row.trailing as NSString).draw(at: NSPoint(x: r.maxX - rw - 10, y: r.midY - 8), withAttributes: ra)
            }
        }
    }
}


// MARK: Disk Space

private final class DiskPage: CarePage {
    private let pathLabel = makeLabel(size: 13, weight: .semibold)
    private let map = TreemapView()
    private let list = RowList()
    private let note = makeLabel(size: 12, color: Theme.current.dimText)
    private lazy var upButton = PillButton("Up", symbol: "chevron.up") { [weak self] in self?.goUp() }
    private lazy var chooseButton = PillButton("Choose…", symbol: "folder") { [weak self] in self?.choose() }
    private lazy var hereButton = PillButton("Current Folder", symbol: "scope") { [weak self] in
        if let u = AppDelegate.shared?.frontWindow().activePane.currentURL, u.isFileURL { self?.analyze(u) }
    }
    private var path: URL?
    private var report: MoleDiskReport?
    private var process: Process?

    init() {
        super.init(title: "Disk Space", blurb: "Folders on the left, their sizes as boxes on the right, biggest first. Click a folder to look inside; right-click to show it in Orbit or move it to the Trash.", body: .jupiter)
        list.rowHeight = 40
        [pathLabel, map, list, note, upButton, chooseButton, hereButton].forEach(addSubview)
        map.onOpen = { [weak self] e in if e.is_dir { self?.analyze(URL(fileURLWithPath: e.path)) } }
        map.menuFor = { [weak self] e in self?.menu(for: e) }
        list.onDoubleClick = { [weak self] i in
            guard let self, let e = self.report?.entries[safe: i], e.is_dir else { return }
            self.analyze(URL(fileURLWithPath: e.path))
        }
        list.onSelect = { [weak self] i in self?.map.highlight = self?.report?.entries[safe: i]?.path }
        list.menuFor = { [weak self] i in self?.report?.entries[safe: i].flatMap { self?.menu(for: $0) } }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func appear() { if report == nil && process == nil { analyze(URL(fileURLWithPath: NSHomeDirectory())) } }
    override func disappear() {}

    func analyze(_ u: URL) {
        process?.terminate()
        path = u
        pathLabel.stringValue = PathInput.display(u)
        note.stringValue = "Measuring…"
        working = true
        railDetail = "\(MoleCLI.freeSpace().bytesText) free"
        let args = ["analyze", "--json", u.path]
        if let last = MoleCLI.Memory.get(args) { show(last.out, for: u, measuring: "Measured \(MoleCLI.ago(last.at)) · measuring again…") }
        process = MoleCLI.fetch(args) { [weak self] code, out in
            guard let self, self.path == u else { return }
            self.process = nil
            self.working = false
            self.show(out, for: u, measuring: nil)
        }
    }

    private func show(_ out: String, for u: URL, measuring: String?) {
        guard path == u else { return }
        do {
            let json = out.firstIndex(of: "{").map { String(out[$0...]) } ?? out
            guard let r = MoleDiskReport.parse(Data(json.utf8)) else { if measuring == nil, report == nil { note.stringValue = "Couldn't measure this folder." }; return }
            var rep = r
            rep.entries.sort { $0.size > $1.size }
            self.report = rep
            let total = rep.entries.reduce(Int64(0)) { $0 + $1.size }
            self.note.stringValue = "\(SizeFormat.string(total, units: .decimal)) in \(rep.entries.count) items" + (rep.scan_status == "partial" ? " · some folders couldn't be read" : "")
                + (measuring.map { "  ·  " + $0 } ?? "")
            self.map.entries = rep.entries
            self.list.rows = rep.entries.map { e in
                RowList.Row(icon: DirectoryLoader.item(at: URL(fileURLWithPath: e.path)).map { Icons.display(for: $0, size: 28) } ?? NSWorkspace.shared.icon(forFile: e.path),
                            title: e.name, subtitle: e.is_dir ? "Folder" : (e.path as NSString).pathExtension.uppercased(), trailing: SizeFormat.string(e.size, units: .decimal))
            }
            Anim.fade(self.map)
        }
    }

    private func goUp() { if let p = path, p.path != "/" { analyze(p.deletingLastPathComponent()) } }

    private func choose() {
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = false
        o.directoryURL = path
        guard let w = window else { return }
        o.beginSheetModal(for: w) { [weak self] r in if r == .OK, let u = o.url { self?.analyze(u) } }
    }

    private func menu(for e: MoleDiskReport.Entry) -> NSMenu {
        let m = NSMenu()
        let u = URL(fileURLWithPath: e.path)
        if e.is_dir { m.addItem(ClosureMenuItem(title: "Look Inside") { [weak self] in self?.analyze(u) }) }
        m.addItem(ClosureMenuItem(title: "Show in Orbit") { AppDelegate.shared?.reveal([u]) })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Move to Trash") { [weak self] in
            NSWorkspace.shared.recycle([u]) { _, err in
                if let err { ToastCenter.shared.show(err.localizedDescription, style: .attention); return }
                ToastCenter.shared.show("Moved “\(e.name)” to the Trash", symbol: "trash")
                if let p = self?.path { self?.analyze(p) }
            }
        })
        return m
    }

    override func layout() {
        super.layout()
        layoutButtons([upButton, hereButton, chooseButton])
        let b = body
        pathLabel.frame = NSRect(x: b.minX, y: b.minY, width: b.width * 0.6, height: 20)
        note.frame = NSRect(x: b.minX + b.width * 0.6, y: b.minY + 1, width: b.width * 0.4, height: 18)
        note.alignment = .right
        let lw = min(320, b.width * 0.34)
        map.frame = NSRect(x: b.minX, y: b.minY + 30, width: b.width - lw - 14, height: b.height - 30)
        list.frame = NSRect(x: map.frame.maxX + 14, y: b.minY + 30, width: lw, height: b.height - 30)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// A squarified treemap: each item's area is its size.
final class TreemapView: NSView {
    var entries: [MoleDiskReport.Entry] = [] { didSet { rects = []; needsLayout = true; needsDisplay = true } }
    var highlight: String? { didSet { needsDisplay = true } }
    var onOpen: ((MoleDiskReport.Entry) -> Void)?
    var menuFor: ((MoleDiskReport.Entry) -> NSMenu?)?
    private var rects: [(NSRect, Int)] = []
    private var hover: Int?
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }

    private static let palettes: [(NSColor, NSColor)] = [
        (0.36, 0.62, 1.0, 0.45, 0.30, 0.95), (0.20, 0.85, 0.85, 0.12, 0.52, 0.78), (0.70, 0.45, 1.0, 0.45, 0.22, 0.85),
        (1.0, 0.50, 0.70, 0.80, 0.25, 0.55), (1.0, 0.70, 0.35, 0.90, 0.42, 0.20), (0.40, 0.90, 0.55, 0.15, 0.60, 0.45),
    ].map { (NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1), NSColor(srgbRed: $0.3, green: $0.4, blue: $0.5, alpha: 1)) }

    override func layout() { super.layout(); computeRects() }

    /// Whether a tile's gradient is light enough to need dark text (relative luminance of its middle).
    static func light(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let r = (x.redComponent + y.redComponent) / 2, g = (x.greenComponent + y.greenComponent) / 2, bl = (x.blueComponent + y.blueComponent) / 2
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(bl) > 0.30
    }

    private func computeRects() {
        rects = []
        let items = entries.enumerated().filter { $0.element.size > 0 }.map { ($0.offset, Double($0.element.size)) }
        guard !items.isEmpty, bounds.width > 10, bounds.height > 10 else { return }
        let total = items.reduce(0) { $0 + $1.1 }
        let scale = Double(bounds.width * bounds.height) / total
        var rest = items.map { ($0.0, $0.1 * scale) }
        var box = bounds
        // Squarify: fill rows along the short side while the worst aspect ratio improves.
        while !rest.isEmpty {
            let side = Double(min(box.width, box.height))
            var row: [(Int, Double)] = []
            func worst(_ r: [(Int, Double)]) -> Double {
                let s = r.reduce(0) { $0 + $1.1 }
                guard s > 0 else { return .infinity }
                let mx = r.map(\.1).max()!, mn = r.map(\.1).min()!
                return max(side * side * mx / (s * s), (s * s) / (side * side * mn))
            }
            while let next = rest.first, row.isEmpty || worst(row + [next]) <= worst(row) { row.append(next); rest.removeFirst() }
            let sum = row.reduce(0) { $0 + $1.1 }
            let thick = CGFloat(sum / side)
            var off: CGFloat = 0
            for (i, a) in row {
                let len = CGFloat(a) / max(thick, 0.0001)
                let r = box.width >= box.height ? NSRect(x: box.minX, y: box.minY + off, width: thick, height: len)
                                                : NSRect(x: box.minX + off, y: box.minY, width: len, height: thick)
                rects.append((r, i))
                off += len
            }
            if box.width >= box.height { box = NSRect(x: box.minX + thick, y: box.minY, width: box.width - thick, height: box.height) }
            else { box = NSRect(x: box.minX, y: box.minY + thick, width: box.width, height: box.height - thick) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        roundedFill(bounds, t.foreground.withAlphaComponent(0.04), 12)
        if rects.isEmpty { computeRects() }
        for (r, i) in rects {
            let e = entries[i]
            let tile = r.insetBy(dx: 1.5, dy: 1.5)
            guard tile.width > 1, tile.height > 1 else { continue }
            let p = Self.palettes[e.is_dir ? i % 3 : 3 + i % 3]
            let path = NSBezierPath(roundedRect: tile, xRadius: min(8, tile.width / 3), yRadius: min(8, tile.height / 3))
            let lit: CGFloat = (i == hover ? 1.0 : 0.82) * (highlight == nil || highlight == e.path ? 1 : 0.45)
            NSGradient(starting: p.0.withAlphaComponent(lit), ending: p.1.withAlphaComponent(lit))?.draw(in: path, angle: -60)
            if highlight == e.path || i == hover {
                NSColor.white.withAlphaComponent(0.85).setStroke()
                path.lineWidth = 2
                path.stroke()
            }
            if tile.width > 70, tile.height > 34 {
                // Dark text on light tiles, white on dark ones: always readable.
                let ink = Self.light(p.0, p.1) ? NSColor(srgbRed: 0.06, green: 0.07, blue: 0.12, alpha: 1) : NSColor.white
                let a: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .semibold), .foregroundColor: ink]
                let s: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .medium), .foregroundColor: ink.withAlphaComponent(0.78)]
                let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
                (e.name as NSString).draw(in: NSRect(x: tile.minX + 8, y: tile.minY + 7, width: tile.width - 16, height: 16), withAttributes: a.merging([.paragraphStyle: style]) { $1 })
                (SizeFormat.string(e.size, units: .decimal) as NSString).draw(at: NSPoint(x: tile.minX + 8, y: tile.minY + 24), withAttributes: s)
            }
        }
    }

    private func index(at e: NSEvent) -> Int? {
        let p = convert(e.locationInWindow, from: nil)
        return rects.first { $0.0.contains(p) }?.1
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseMoved(with event: NSEvent) {
        let h = index(at: event)
        if h != hover {
            hover = h
            if let h { toolTip = "\(entries[h].name) — \(SizeFormat.string(entries[h].size, units: .decimal))"; Haptics.shared.hover() }
            needsDisplay = true
        }
    }
    override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        guard let i = index(at: event) else { return }
        highlight = entries[i].path
        if event.clickCount == 2 || entries[i].is_dir { onOpen?(entries[i]) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { index(at: event).flatMap { menuFor?(entries[$0]) } }
}
