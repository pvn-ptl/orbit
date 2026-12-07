import AppKit
import CoreServices
import QuickLookThumbnailing
import UniformTypeIdentifiers
import OrbitCore

// Rewind: a timeline of your work over the last weeks, from the dates Spotlight keeps for every file.
// Sessions per project, a strip of activity hour by hour, and plain questions ("the pdf I downloaded last week").

/// Reads the last weeks' activity from Spotlight. Your own folders only: app data in Library is left out,
/// and in cloud folders only real edits and opens count (a sync touches every file's "added" date).
enum RewindStore {
    struct Snapshot {
        var events: [WorkEvent]
        var sessions: [WorkSession]
        var made: Date
        var days: Int
    }
    nonisolated(unsafe) static var last: Snapshot?
    /// Whose work this is: the home folder, or a demo one for README screenshots.
    nonisolated(unsafe) static var home = NSHomeDirectory()

    static func load(days: Int = 30, done: @escaping (Snapshot) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let t0 = Date()
            let home = RewindStore.home
            let fm = FileManager.default
            let since = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Calendar.current.startOfDay(for: Date()))!
            var local: [String] = []
            for name in (try? fm.contentsOfDirectory(atPath: home)) ?? [] where !name.hasPrefix(".") && name != "Library" {
                let p = home + "/" + name
                // A link to a cloud folder (~/OneDrive) is read through the cloud query instead.
                if (try? fm.destinationOfSymbolicLink(atPath: p)) != nil { continue }
                var dir: ObjCBool = false
                if fm.fileExists(atPath: p, isDirectory: &dir), dir.boolValue { local.append(p) }
            }
            var cloud = [home + "/Library/Mobile Documents/com~apple~CloudDocs"].filter { fm.fileExists(atPath: $0) }
            cloud += ((try? fm.contentsOfDirectory(atPath: home + "/Library/CloudStorage")) ?? []).map { home + "/Library/CloudStorage/" + $0 }
            let n = days
            let dates = "kMDItemFSContentChangeDate >= $time.today(-\(n)) || kMDItemLastUsedDate >= $time.today(-\(n))"
            var files = query("(\(dates) || kMDItemDateAdded >= $time.today(-\(n))) && kMDItemContentType != public.folder", scopes: local, cloud: false)
            files += query("(\(dates)) && kMDItemContentType != public.folder", scopes: cloud, cloud: true)
            var events: [WorkEvent] = []
            for f in files where !Rewind.skip(f.path, home: home) {
                events += Rewind.events(for: f, home: home, since: since).filter { $0.date <= Date().addingTimeInterval(300) }
            }
            let snap = Snapshot(events: events, sessions: Rewind.sessions(events, home: home), made: Date(), days: days)
            Perf.log(String(format: "rewind: %d files → %d events, %d sessions in %.2fs", files.count, events.count, snap.sessions.count, Date().timeIntervalSince(t0)))
            DispatchQueue.main.async { last = snap; done(snap) }
        }
    }

    private static func query(_ text: String, scopes: [String], cloud: Bool) -> [WorkFile] {
        guard !scopes.isEmpty, let q = MDQueryCreate(kCFAllocatorDefault, text as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(q, scopes as CFArray, 0)
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        let count = min(MDQueryGetResultCount(q), 60_000)
        var out: [WorkFile] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            let froms = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] ?? []
            out.append(WorkFile(path: path, created: MDItemCopyAttribute(item, kMDItemFSCreationDate) as? Date,
                                modified: MDItemCopyAttribute(item, kMDItemFSContentChangeDate) as? Date,
                                lastUsed: MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date,
                                added: MDItemCopyAttribute(item, kMDItemDateAdded) as? Date,
                                source: froms.isEmpty ? nil : Rewind.host(froms), cloud: cloud))
        }
        return out
    }
}

/// Thumbnails for files (Quick Look), with the file type's icon until one arrives.
enum RewindThumbs {
    private static let cache = NSCache<NSString, NSImage>()
    private static var asked = Set<String>()
    private static var icons: [String: NSImage] = [:]

    static func image(_ path: String, px: CGFloat, ready: @escaping () -> Void) -> NSImage {
        let key = "\(path)|\(Int(px))" as NSString
        if let i = cache.object(forKey: key) { return i }
        if !asked.contains(key as String), !wantsIcon(path) {
            asked.insert(key as String)
            let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: px, height: px),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: [.thumbnail, .icon])
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                guard let rep else { return }
                DispatchQueue.main.async { cache.setObject(rep.nsImage, forKey: key); ready() }
            }
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if let i = icons[ext] { return i }
        let i = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        icons[ext] = i
        return i
    }

    /// Text and code: a page of tiny text says nothing at 56 points, the type's icon with its name badge does.
    static func wantsIcon(_ path: String) -> Bool {
        guard let t = UTType(filenameExtension: (path as NSString).pathExtension) else { return false }
        return (t.conforms(to: .text) || t.conforms(to: .propertyList)) && !t.conforms(to: .html) && !t.conforms(to: .rtf)
    }
}

final class RewindWindow: ToolWindowController, NSSearchFieldDelegate {
    private static var shared: RewindWindow?
    static var current: RewindWindow? { shared }

    private let titleLabel = makeLabel("Rewind", size: 26, weight: .semibold)
    private let subtitle = makeLabel("", size: 12, color: Theme.current.dimText)
    let ask = NSSearchField().capsule()
    private let understood = makeLabel("", size: 12, weight: .medium, color: Theme.current.accent)
    private let range = NSSegmentedControl(labels: ["7 days", "14 days", "30 days"], trackingMode: .selectOne, target: nil, action: nil)
    private lazy var refresh = HoverButton(symbol: "arrow.clockwise", size: 13, target: self, action: #selector(reload))
    let strip = ActivityStrip()
    let canvas = RewindCanvas()
    private let scroll = NSScrollView()

    private(set) var snapshot: RewindStore.Snapshot?
    private(set) var query = RewindQuery()
    private var shownDays: Int { [7, 14, 30][max(0, range.selectedSegment)] }

    /// `load: false` is for tests, which give it activity instead of reading Spotlight.
    static func show(load: Bool = true) {
        let w = shared ?? RewindWindow()
        shared = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.window?.makeFirstResponder(w.ask)
        // Fresh when opened, unless it was read moments ago.
        if load, w.snapshot == nil || Date().timeIntervalSince(w.snapshot!.made) > 120 { w.reload() }
    }

    init() {
        super.init(title: "Rewind", size: NSSize(width: 1180, height: 820), autosave: "OrbitRewind")
        for v in [titleLabel, subtitle, ask, understood, range, refresh, strip, scroll] as [NSView] { root.addSubview(v) }
        subtitle.stringValue = "What you made, changed, opened and downloaded, from the dates Spotlight keeps. Nothing is recorded."
        subtitle.lineBreakMode = .byTruncatingTail
        ask.placeholderString = "Ask: “the pdf I downloaded last week”, “photos from saturday”, “what I worked on yesterday afternoon”"
        ask.font = Theme.font(15)
        ask.delegate = self
        ask.sendsSearchStringImmediately = true
        ask.target = self
        ask.action = #selector(asked)
        range.selectedSegment = UserDefaults.standard.object(forKey: "rewindRange") as? Int ?? 1
        range.target = self
        range.action = #selector(rangeChanged)
        range.controlSize = .small
        refresh.toolTip = "Read Spotlight again"
        scroll.documentView = canvas
        scroll.hasVerticalScroller = true
        scroll.orbitScroller()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        canvas.owner = self
        strip.onSelect = { [weak self] _ in self?.apply() }
        if let s = RewindStore.last, !SelfTest.requested { snapshot = s; apply() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutContent(_ b: NSRect) {
        let pad: CGFloat = 26, w = b.width
        refresh.frame = NSRect(x: w - pad - 26, y: 40, width: 26, height: 26)
        range.sizeToFit()
        range.frame.origin = NSPoint(x: refresh.frame.minX - 10 - range.frame.width, y: 42)
        titleLabel.frame = NSRect(x: pad, y: 34, width: 200, height: 34)
        subtitle.frame = NSRect(x: pad, y: 70, width: w - pad * 2, height: 18)
        ask.frame = NSRect(x: pad, y: 98, width: w - pad * 2, height: 34)
        understood.frame = NSRect(x: pad + 4, y: 138, width: w - pad * 2, height: 18)
        strip.frame = NSRect(x: pad, y: 162, width: w - pad * 2, height: 104)
        scroll.frame = NSRect(x: 0, y: 276, width: w, height: max(0, b.height - 276))
        canvas.relayout(width: scroll.contentSize.width)
    }

    // MARK: Data

    @objc func reload() {
        if snapshot == nil { canvas.loading = true }
        refresh.isEnabled = false
        RewindStore.load(days: 30) { [weak self] snap in
            guard let self else { return }
            self.refresh.isEnabled = true
            self.canvas.loading = false
            self.snapshot = snap
            self.apply()
        }
    }

    /// For tests: activity that didn't come from Spotlight.
    func inject(_ events: [WorkEvent]) {
        snapshot = RewindStore.Snapshot(events: events, sessions: Rewind.sessions(events, home: RewindStore.home), made: Date(), days: 30)
        canvas.loading = false
        apply()
    }

    @objc private func rangeChanged() {
        UserDefaults.standard.set(range.selectedSegment, forKey: "rewindRange")
        strip.clearSelection()
        apply()
    }

    @objc private func asked() {
        query = RewindQuery.parse(ask.stringValue)
        apply()
    }

    func apply() {
        guard let snap = snapshot else { canvas.update(sessions: [], results: [], days: shownDays); return }
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(shownDays - 1), to: cal.startOfDay(for: Date()))!
        // The strip's selection narrows everything to those hours.
        if query.isEmpty {
            understood.stringValue = ""
            strip.update(start: start, days: shownDays, events: snap.events, highlight: nil)
            let sessions = snap.sessions.filter { s in s.end >= start && (strip.selectedInterval.map { iv in s.events.contains { iv.contains($0.date) } } ?? true) }
            canvas.update(sessions: sessions, results: [], days: shownDays)
        } else {
            // A question looks across all 30 days, whatever the strip shows.
            let all = snap.events.filter { query.matches($0) && (strip.selectedInterval?.contains($0.date) ?? true) }
            var seen = Set<String>(), results: [WorkEvent] = []
            for e in all.sorted(by: { $0.date > $1.date }) where seen.insert(e.path).inserted { results.append(e) }
            understood.stringValue = query.summary + " — " + (results.isEmpty ? "nothing found" : "\(results.count) file\(results.count == 1 ? "" : "s")")
            strip.update(start: start, days: shownDays, events: snap.events, highlight: all)
            canvas.update(sessions: [], results: results, days: shownDays)
        }
    }

    // MARK: Asking with the keyboard

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): canvas.moveSelection(1); return true
        case #selector(NSResponder.moveUp(_:)): canvas.moveSelection(-1); return true
        case #selector(NSResponder.insertNewline(_:)):
            if NSEvent.modifierFlags.contains(.command) { canvas.revealSelected() } else { canvas.openSelected() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if ask.stringValue.isEmpty, strip.selectedInterval != nil { strip.clearSelection(); apply(); return true }
            return false
        default: return false
        }
    }

    // MARK: Acting on files

    static func open(_ paths: [String]) {
        for p in paths { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
        if !paths.isEmpty { Haptics.shared.snap() }
    }

    static func reveal(_ paths: [String]) {
        guard let app = AppDelegate.shared else { return }
        app.reveal(Array(paths.prefix(12)).map { URL(fileURLWithPath: $0) })
    }

    static func openFolder(_ root: String) {
        guard let app = AppDelegate.shared else { return }
        let w = app.frontWindow()
        w.openInNewTab(URL(fileURLWithPath: root, isDirectory: true))
        w.window?.makeKeyAndOrderFront(nil)
    }

    /// Picks up where a session left off: its folder in Orbit, its documents in their apps.
    func reopenMenu(for s: WorkSession) -> NSMenu {
        let m = NSMenu()
        let docs = s.files.filter { ![.archive, .app, .code].contains($0.kind) }.prefix(8).map(\.path)
        m.addItem(ClosureMenuItem(title: "Open “\(s.name)” in Orbit") { RewindWindow.openFolder(s.root) })
        if !docs.isEmpty {
            m.addItem(ClosureMenuItem(title: docs.count == 1 ? "Reopen “\((docs[0] as NSString).lastPathComponent)”" : "Reopen \(docs.count) Documents") { RewindWindow.open(docs) })
            m.addItem(ClosureMenuItem(title: "Reopen Folder and Documents") { RewindWindow.openFolder(s.root); RewindWindow.open(docs) })
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Show Files in Orbit") { RewindWindow.reveal(s.files.map(\.path)) })
        m.addItem(ClosureMenuItem(title: "Copy File List") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s.files.map(\.path).joined(separator: "\n"), forType: .string)
        })
        return m
    }

    static func fileMenu(_ path: String) -> NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem(title: "Open") { open([path]) })
        m.addItem(ClosureMenuItem(title: "Show in Orbit") { reveal([path]) })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) })
        return m
    }
}

// MARK: - The strip

/// Activity hour by hour as a row of bars, one band per day. Click a day, or drag across hours, to narrow the list.
final class ActivityStrip: NSView {
    var onSelect: ((DateInterval?) -> Void)?
    private var start = Date()
    private var days = 14
    private var counts: [Int] = []
    private var lit: [Int]?
    private var hover: Int?
    private var dragFrom: Int?
    private var selection: ClosedRange<Int>?

    override var isFlipped: Bool { true }

    var selectedInterval: DateInterval? {
        guard let s = selection else { return nil }
        let a = start.addingTimeInterval(Double(s.lowerBound) * 3600), b = start.addingTimeInterval(Double(s.upperBound + 1) * 3600)
        return DateInterval(start: a, end: b)
    }

    func update(start: Date, days: Int, events: [WorkEvent], highlight: [WorkEvent]?) {
        if start != self.start || days != self.days { selection = nil }
        self.start = start
        self.days = days
        func bucket(_ evs: [WorkEvent]) -> [Int] {
            var c = [Int](repeating: 0, count: days * 24)
            for e in evs {
                let h = Int(e.date.timeIntervalSince(start) / 3600)
                if h >= 0, h < c.count { c[h] += 1 }
            }
            return c
        }
        counts = bucket(events)
        lit = highlight.map(bucket)
        needsDisplay = true
    }

    func clearSelection() { selection = nil; needsDisplay = true }

    /// For tests: choose a whole day, as a click on it does (0 is the first day shown).
    func selectDay(_ d: Int) {
        selection = (d * 24)...(d * 24 + 23)
        needsDisplay = true
        onSelect?(selectedInterval)
    }

    private var barArea: NSRect { NSRect(x: 0, y: 22, width: bounds.width, height: bounds.height - 44) }
    private func index(at x: CGFloat) -> Int { max(0, min(days * 24 - 1, Int(x / max(1, bounds.width) * CGFloat(days * 24)))) }
    private func x(of i: Int) -> CGFloat { CGFloat(i) / CGFloat(days * 24) * bounds.width }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let area = barArea
        let dayW = bounds.width / CGFloat(days)
        let cal = Calendar.current
        let label: [NSAttributedString.Key: Any] = [.font: Theme.font(10, .medium), .foregroundColor: t.dimText]
        let faint: [NSAttributedString.Key: Any] = [.font: Theme.font(10), .foregroundColor: t.faintText]
        let wd = DateFormatter()
        wd.setLocalizedDateFormatFromTemplate(days > 14 ? "d" : "EEE d")
        for d in 0..<days {
            let r = NSRect(x: CGFloat(d) * dayW, y: area.minY - 4, width: dayW, height: area.height + 8)
            let date = cal.date(byAdding: .day, value: d, to: start)!
            let weekend = cal.isDateInWeekend(date)
            roundedFill(r.insetBy(dx: 1, dy: 0), t.foreground.withAlphaComponent(weekend ? 0.05 : 0.03), 6)
            // Day names under the bars; every few when the days are narrow.
            let every = days > 14 ? 2 : 1
            if d % every == 0 || d == days - 1 {
                let s = NSAttributedString(string: cal.isDateInToday(date) ? "Today" : wd.string(from: date), attributes: cal.isDateInToday(date) ? label : faint)
                if d < days - 1 || s.size().width < dayW * 1.6 {
                    s.draw(at: NSPoint(x: r.midX - s.size().width / 2, y: area.maxY + 7))
                }
            }
        }
        // A log scale, so a quiet hour still shows next to a busy one.
        let maxC = max(1, counts.max() ?? 1)
        func height(_ c: Int) -> CGFloat { max(3, area.height * log(1 + CGFloat(c)) / log(1 + CGFloat(maxC))) }
        let bw = bounds.width / CGFloat(days * 24)
        let path = NSBezierPath(), litPath = NSBezierPath()
        for (i, c) in counts.enumerated() where c > 0 {
            let h = height(c)
            let r = NSRect(x: x(of: i) + bw * 0.12, y: area.maxY - h, width: max(1, bw * 0.76), height: h)
            path.append(NSBezierPath(roundedRect: r, xRadius: min(1.5, r.width / 2), yRadius: min(1.5, r.width / 2)))
            if let lit, lit[i] > 0 {
                let lh = height(lit[i])
                litPath.append(NSBezierPath(roundedRect: NSRect(x: r.minX, y: area.maxY - lh, width: r.width, height: lh), xRadius: 1.5, yRadius: 1.5))
            }
        }
        // Neutral bars; the accent goes to what a search found.
        t.foreground.withAlphaComponent(lit != nil ? 0.16 : 0.42).setFill()
        path.fill()
        if lit != nil {
            t.accent.setFill()
            litPath.fill()
        }
        if let s = selection {
            let r = NSRect(x: x(of: s.lowerBound), y: area.minY - 6, width: x(of: s.upperBound + 1) - x(of: s.lowerBound), height: area.height + 12)
            gradientFill(r, radius: 5, alpha: 0.16)
            gradientStroke(r, radius: 5, width: 1.2, alpha: 0.8)
        }
        if let hover {
            let hx = x(of: hover) + bw / 2
            t.foreground.withAlphaComponent(0.4).setFill()
            NSRect(x: hx - 0.5, y: area.minY - 4, width: 1, height: area.height + 8).fill()
            let date = start.addingTimeInterval(Double(hover) * 3600)
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate("EEE d MMM, j a")
            let n = counts[hover], l = lit?[hover]
            let text = f.string(from: date) + " · " + (l.map { "\($0) of \(n)" } ?? "\(n)") + (n == 1 ? " change" : " changes")
            let s = NSAttributedString(string: text, attributes: [.font: Theme.font(11, .semibold), .foregroundColor: t.text])
            let px = min(max(0, hx - s.size().width / 2), bounds.width - s.size().width)
            s.draw(at: NSPoint(x: px, y: 0))
        } else {
            let total = counts.reduce(0, +)
            let s = NSAttributedString(string: selection == nil ? "\(total) changes · click a day or drag across hours to narrow" : "Showing the highlighted hours · Esc or double-click to show all",
                                       attributes: [.font: Theme.font(11), .foregroundColor: t.faintText])
            s.draw(at: NSPoint(x: 0, y: 0))
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { hover = index(at: convert(event.locationInWindow, from: nil).x); needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { selection = nil; needsDisplay = true; onSelect?(nil); return }
        dragFrom = index(at: convert(event.locationInWindow, from: nil).x)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let a = dragFrom else { return }
        let b = index(at: convert(event.locationInWindow, from: nil).x)
        hover = b
        selection = min(a, b)...max(a, b)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let a = dragFrom else { return }
        dragFrom = nil
        let b = index(at: convert(event.locationInWindow, from: nil).x)
        if a == b {
            // A click: the whole day, or back to everything if that day is already chosen.
            let day = a / 24
            let whole = (day * 24)...(day * 24 + 23)
            selection = selection == whole ? nil : whole
        }
        Haptics.shared.snap()
        needsDisplay = true
        onSelect?(selectedInterval)
    }
}

// MARK: - Sessions and answers

final class RewindCanvas: NSView, NSDraggingSource {
    weak var owner: RewindWindow?
    var loading = false { didSet { needsDisplay = true } }
    private(set) var sessions: [WorkSession] = []
    private(set) var results: [WorkEvent] = []
    private var days = 14

    private enum Item {
        case day(String, String)
        case card(WorkSession)
        case row(WorkEvent)
    }
    private var items: [(Item, NSRect)] = []
    /// The newest session: the only one whose Reopen is the accent button.
    private var lead: String?
    /// Hit areas inside cards: files, and the two buttons.
    private var thumbs: [(String, NSRect)] = []
    private var buttons: [(String, WorkSession, NSRect)] = []
    private var hover: String?
    private(set) var selected = 0
    private var downPath: String?
    private var downPoint: NSPoint = .zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(sessions: [WorkSession], results: [WorkEvent], days: Int) {
        self.sessions = sessions
        self.results = results
        self.days = days
        selected = 0
        relayout(width: enclosingScrollView?.contentSize.width ?? bounds.width)
        enclosingScrollView?.contentView.scroll(to: .zero)
    }

    private static func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE d MMMM")
        return f.string(from: d)
    }

    func relayout(width: CGFloat) {
        guard width > 0 else { return }
        let pad: CGFloat = 26
        var y: CGFloat = 8
        items = []
        lead = nil
        let cal = Calendar.current
        if !results.isEmpty {
            let byDay = Dictionary(grouping: results) { cal.startOfDay(for: $0.date) }
            for d in byDay.keys.sorted(by: >) {
                let evs = byDay[d]!
                items.append((.day(RewindCanvas.dayTitle(d), "\(evs.count) file\(evs.count == 1 ? "" : "s")"), NSRect(x: pad, y: y, width: width - pad * 2, height: 24)))
                y += 30
                for e in evs {
                    items.append((.row(e), NSRect(x: pad, y: y, width: width - pad * 2, height: 58)))
                    y += 62
                }
                y += 10
            }
        } else {
            let byDay = Dictionary(grouping: sessions) { cal.startOfDay(for: $0.end) }
            for d in byDay.keys.sorted(by: >) {
                let ss = byDay[d]!.sorted { $0.end > $1.end }
                let files = Set(ss.flatMap { $0.events.map(\.path) }).count
                items.append((.day(RewindCanvas.dayTitle(d), "\(ss.count) session\(ss.count == 1 ? "" : "s") · \(files) file\(files == 1 ? "" : "s")"),
                              NSRect(x: pad, y: y, width: width - pad * 2, height: 24)))
                y += 30
                for s in ss {
                    if lead == nil { lead = s.root + "\(s.start.timeIntervalSince1970)" }
                    items.append((.card(s), NSRect(x: pad, y: y, width: width - pad * 2, height: 176)))
                    y += 186
                }
                y += 10
            }
        }
        let h = max(y + 30, enclosingScrollView?.contentSize.height ?? 0)
        setFrameSize(NSSize(width: width, height: h))
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        thumbs = []
        buttons = []
        if items.isEmpty {
            let msg = loading ? "Reading Spotlight…" : (owner?.query.isEmpty ?? true) ? "Nothing in these days." : "Nothing matches. Try fewer words, or a wider time."
            let s = NSAttributedString(string: msg, attributes: [.font: Theme.font(14), .foregroundColor: t.dimText])
            s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: 60))
            return
        }
        var rowIndex = 0
        for (item, r) in items {
            if case .row = item { rowIndex += 1 }
            // Cards register their hit areas while drawing, so draw every card near the visible area.
            guard r.intersects(visibleRect.insetBy(dx: 0, dy: -200)) else { continue }
            switch item {
            case .day(let title, let detail):
                let s = NSMutableAttributedString(string: title, attributes: [.font: Theme.font(12.5, .medium), .foregroundColor: t.text])
                s.append(NSAttributedString(string: "   " + detail, attributes: [.font: Theme.font(11.5), .foregroundColor: t.faintText]))
                s.draw(at: NSPoint(x: r.minX, y: r.midY - s.size().height / 2))
                t.border.setFill()
                let lx = r.minX + s.size().width + 12
                if lx < r.maxX { NSRect(x: lx, y: r.midY, width: r.maxX - lx, height: 1).fill() }
            case .card(let s): drawCard(s, r, t)
            case .row(let e): drawRow(e, r, t, selected: rowIndex - 1 == selected)
            }
        }
    }

    private func ago(_ s: WorkSession) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        let mins = Int(s.end.timeIntervalSince(s.start) / 60)
        let span = mins < 2 ? f.string(from: s.end) : f.string(from: s.start) + " – " + f.string(from: s.end)
        let length = mins < 2 ? "" : mins < 60 ? " · \(mins) min" : " · \(mins / 60) h" + (mins % 60 >= 5 ? " \(mins % 60) min" : "")
        return span + length
    }

    private func drawCard(_ s: WorkSession, _ r: NSRect, _ t: Theme) {
        let hot = hover == "card:" + s.root + "\(s.start.timeIntervalSince1970)"
        roundedFill(r, t.foreground.withAlphaComponent(hot ? 0.075 : 0.05), t.radius + 2)
        let icon = NSWorkspace.shared.icon(forFile: s.root)
        icon.draw(in: NSRect(x: r.minX + 16, y: r.minY + 14, width: 38, height: 38), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let title = NSAttributedString(string: s.name, attributes: [.font: Theme.font(15, .semibold), .foregroundColor: t.text])
        title.draw(at: NSPoint(x: r.minX + 64, y: r.minY + 13))
        let home = RewindStore.home
        let parent = (s.root as NSString).deletingLastPathComponent
        let place = parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
        let sub = NSAttributedString(string: (s.root == home ? "" : place + " · ") + ago(s), attributes: [.font: Theme.font(11.5), .foregroundColor: t.dimText])
        sub.draw(at: NSPoint(x: r.minX + 64, y: r.minY + 35))

        // What happened, as one quiet line: "3 created · 11 edited".
        let what = s.counts.map { "\($0.1) \($0.0.verb)" }.joined(separator: "  ·  ")
        NSAttributedString(string: what, attributes: [.font: Theme.font(11.5), .foregroundColor: t.dimText]).draw(at: NSPoint(x: r.minX + 64, y: r.minY + 60))

        // Buttons, top right.
        var bx = r.maxX - 16
        let isLead = lead == s.root + "\(s.start.timeIntervalSince1970)"
        for (id, label, symbol) in [("reopen", "Reopen", "arrow.uturn.backward.circle"), ("folder", "Open Folder", "folder")] {
            let primary = id == "reopen" && isLead
            let ink = primary ? t.onAccent : t.text
            let text = NSAttributedString(string: label, attributes: [.font: Theme.font(12, .medium), .foregroundColor: ink])
            let w = text.size().width + 34
            let br = NSRect(x: bx - w, y: r.minY + 16, width: w, height: 26)
            let isHot = hover == "btn:" + id + s.root + "\(s.start.timeIntervalSince1970)"
            if primary { roundedFill(br, isHot ? (t.accent.blended(withFraction: 0.12, of: .white) ?? t.accent) : t.accent, br.height / 2) }
            else { roundedFill(br, t.foreground.withAlphaComponent(isHot ? 0.14 : 0.08), br.height / 2) }
            if let img = NSImage.symbol(symbol, 11, .medium)?.tinted(ink) {
                img.draw(in: NSRect(x: br.minX + 10, y: br.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            text.draw(at: NSPoint(x: br.minX + 26, y: br.midY - text.size().height / 2))
            buttons.append((id, s, br))
            bx = br.minX - 8
        }

        // The files, newest first.
        let files = s.files
        let tw: CGFloat = 84, size: CGFloat = 56
        let fit = max(1, Int((r.width - 32 + 8) / tw))
        let shown = files.count > fit ? fit - 1 : files.count
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingMiddle
        for (i, e) in files.prefix(shown).enumerated() {
            let cell = NSRect(x: r.minX + 16 + CGFloat(i) * tw, y: r.minY + 90, width: tw - 8, height: 78)
            let box = NSRect(x: cell.midX - size / 2, y: cell.minY, width: size, height: size)
            if hover == "file:" + e.path { roundedFill(box.insetBy(dx: -4, dy: -4), t.foreground.withAlphaComponent(0.1), 8) }
            drawThumb(e.path, in: box, r, t)
            let name = NSAttributedString(string: e.name, attributes: [.font: Theme.font(10), .foregroundColor: t.dimText, .paragraphStyle: para])
            name.draw(with: NSRect(x: cell.minX, y: box.maxY + 4, width: cell.width, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            thumbs.append((e.path, box.insetBy(dx: -4, dy: -4)))
        }
        if files.count > shown {
            let cell = NSRect(x: r.minX + 16 + CGFloat(shown) * tw, y: r.minY + 90, width: tw - 8, height: 56)
            let box = NSRect(x: cell.midX - size / 2, y: cell.minY, width: size, height: size)
            roundedFill(box, t.foreground.withAlphaComponent(0.07), 10)
            let more = NSAttributedString(string: "+\(files.count - shown)", attributes: [.font: Theme.font(14, .semibold), .foregroundColor: t.dimText])
            more.draw(at: NSPoint(x: box.midX - more.size().width / 2, y: box.midY - more.size().height / 2))
            buttons.append(("more", s, box))
        }
    }

    /// A file's Quick Look thumbnail; text and code get a quiet tile with a glyph and the file's extension, since a
    /// page of tiny text reads the same for every file.
    private func drawThumb(_ path: String, in box: NSRect, _ r: NSRect, _ t: Theme) {
        guard RewindThumbs.wantsIcon(path) else {
            drawFitted(RewindThumbs.image(path, px: box.width) { [weak self] in self?.setNeedsDisplay(r) }, in: box)
            return
        }
        let tile = box.insetBy(dx: box.width * 0.08, dy: box.width * 0.08)
        roundedFill(tile, t.foreground.withAlphaComponent(0.07), Theme.s(9))
        let code = UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .sourceCode) ?? false
        if let g = NSImage.symbol(code ? "chevron.left.forwardslash.chevron.right" : "doc.text", tile.width * 0.26, .medium)?.tinted(t.dimText) {
            g.draw(in: NSRect(x: tile.midX - g.size.width / 2, y: tile.midY - g.size.height / 2 - tile.height * 0.1, width: g.size.width, height: g.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let ext = NSAttributedString(string: (path as NSString).pathExtension.uppercased(),
                                     attributes: [.font: Theme.font(max(8, tile.width * 0.17), .semibold), .foregroundColor: t.faintText])
        ext.draw(at: NSPoint(x: tile.midX - ext.size().width / 2, y: tile.midY + tile.height * 0.14))
    }

    private func drawRow(_ e: WorkEvent, _ r: NSRect, _ t: Theme, selected: Bool) {
        if selected {
            roundedFill(r, t.selectionFill.withAlphaComponent(0.35), t.rowRadius + 2)
            gradientStroke(r, radius: t.rowRadius + 2, width: 1.2, alpha: 0.7)
        } else if hover == "file:" + e.path {
            roundedFill(r, t.foreground.withAlphaComponent(0.06), t.rowRadius + 2)
        }
        let box = NSRect(x: r.minX + 10, y: r.minY + 7, width: 44, height: 44)
        drawThumb(e.path, in: box, r, t)
        thumbs.append((e.path, r))
        let name = NSAttributedString(string: e.name, attributes: [.font: Theme.font(13, .medium), .foregroundColor: t.text])
        name.draw(with: NSRect(x: r.minX + 66, y: r.minY + 9, width: r.width - 120, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM j:mm")
        let home = RewindStore.home
        let folder = (e.path as NSString).deletingLastPathComponent
        var parts = [e.action.verb.prefix(1).uppercased() + e.action.verb.dropFirst() + " " + f.string(from: e.date)]
        if let src = e.source { parts.append("from " + src) }
        parts.append(folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder)
        let detail = NSAttributedString(string: parts.joined(separator: " · "), attributes: [.font: Theme.font(11), .foregroundColor: t.dimText])
        detail.draw(with: NSRect(x: r.minX + 66, y: r.minY + 30, width: r.width - 120, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let img = NSImage.symbol(e.action.symbol, 14, .regular)?.tinted(t.dimText) {
            img.draw(in: NSRect(x: r.maxX - 16 - img.size.width, y: r.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func drawFitted(_ img: NSImage, in box: NSRect) {
        let s = img.size
        guard s.width > 0, s.height > 0 else { return }
        let k = min(box.width / s.width, box.height / s.height)
        let r = NSRect(x: box.midX - s.width * k / 2, y: box.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func hit(_ p: NSPoint) -> String? {
        if let b = buttons.first(where: { $0.2.contains(p) }) { return "btn:" + b.0 + b.1.root + "\(b.1.start.timeIntervalSince1970)" }
        if let f = thumbs.first(where: { $0.1.contains(p) }) { return "file:" + f.0 }
        for (item, r) in items where r.contains(p) { if case .card(let s) = item { return "card:" + s.root + "\(s.start.timeIntervalSince1970)" } }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let h = hit(p)
        if h != hover {
            hover = h
            toolTip = h.flatMap { $0.hasPrefix("file:") ? String($0.dropFirst(5)) : nil }
            needsDisplay = true
        }
    }
    override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        downPath = nil
        if let b = buttons.first(where: { $0.2.contains(p) }) {
            Haptics.shared.snap()
            switch b.0 {
            case "reopen": if let m = owner?.reopenMenu(for: b.1) { m.popUp(positioning: nil, at: NSPoint(x: b.2.minX, y: b.2.maxY + 4), in: self) }
            case "folder": RewindWindow.openFolder(b.1.root)
            default: RewindWindow.reveal(b.1.files.map(\.path))
            }
            return
        }
        guard let f = thumbs.first(where: { $0.1.contains(p) }) else { return }
        downPath = f.0
        if let i = results.firstIndex(where: { $0.path == f.0 }) { selected = i; needsDisplay = true }
        if event.clickCount == 2 { RewindWindow.open([f.0]) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let path = downPath else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - downPoint.x, p.y - downPoint.y) > 4 else { return }
        downPath = nil
        let item = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
        let img = RewindThumbs.image(path, px: 56) {}
        item.setDraggingFrame(NSRect(x: p.x - 28, y: p.y - 28, width: 56, height: 56), contents: img)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .link, .generic] }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        if let f = thumbs.first(where: { $0.1.contains(p) }) { return RewindWindow.fileMenu(f.0) }
        for (item, r) in items where r.contains(p) { if case .card(let s) = item { return owner?.reopenMenu(for: s) } }
        return nil
    }

    // MARK: Keyboard (answers)

    func moveSelection(_ d: Int) {
        guard !results.isEmpty else { return }
        selected = max(0, min(results.count - 1, selected + d))
        var k = 0
        for (item, r) in items { if case .row = item { if k == selected { scrollToVisible(r.insetBy(dx: 0, dy: -20)) }; k += 1 } }
        needsDisplay = true
    }

    func openSelected() { if results.indices.contains(selected) { RewindWindow.open([results[selected].path]) } }
    func revealSelected() { if results.indices.contains(selected) { RewindWindow.reveal([results[selected].path]) } }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: moveSelection(1)
        case 126: moveSelection(-1)
        case 36, 76: event.modifierFlags.contains(.command) ? revealSelected() : openSelected()
        default: super.keyDown(with: event)
        }
    }
}
