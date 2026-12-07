import AppKit
import CoreServices
import OrbitCore

// The Applications folder as a gallery: big icons by category, what's open, what you use, what you don't,
// how big each app is and whether it's still made for Intel. A pane shows it in place of its file list.

/// What the gallery learns beyond the bundle: when an app was last opened (Spotlight) and its size on disk
/// (measured once, remembered until the app changes).
enum AppFacts {
    static func lastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    struct Size: Codable { var stamp: Double; var bytes: Int64 }
    private static let file = StateStore.directory.appendingPathComponent("Apps/sizes.json")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sizes: [String: Size] = {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Size].self, from: $0) } ?? [:]
    }()

    /// Changes when the app is updated: its Contents folder and Info.plist dates.
    static func stamp(_ path: String) -> Double {
        let fm = FileManager.default
        let a = (try? fm.attributesOfItem(atPath: path + "/Contents"))?[.modificationDate] as? Date
        let b = (try? fm.attributesOfItem(atPath: path + "/Contents/Info.plist"))?[.modificationDate] as? Date
        let c = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return [a, b, c].compactMap { $0?.timeIntervalSince1970 }.max() ?? 0
    }

    static func cachedSize(_ path: String, stamp: Double) -> Int64? {
        lock.lock(); defer { lock.unlock() }
        guard let s = sizes[path], s.stamp == stamp else { return nil }
        return s.bytes
    }

    /// Bytes on disk, every file in the bundle counted once. Slow for big apps: call off the main thread.
    static func measure(_ path: String, stamp: Double) -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        if let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) {
            for case let u as URL in e {
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                total += Int64(v.totalFileAllocatedSize ?? 0)
            }
        }
        lock.lock(); sizes[path] = Size(stamp: stamp, bytes: total); lock.unlock()
        return total
    }

    static func save() {
        lock.lock(); let s = sizes; lock.unlock()
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: file, options: .atomic) }
    }
}

/// One app as the gallery shows it.
final class AppEntry {
    let info: AppInfo
    var lastUsed: Date?
    /// When it arrived in its folder (installed or last updated).
    var added: Date?
    var size: Int64?
    var running = false
    var icon: NSImage?
    init(_ info: AppInfo) { self.info = info }

    var isSystem: Bool { info.path.hasPrefix("/System/") }
    /// Not opened in three months: never, as far as Spotlight knows, and installed longer ago than that.
    var unused: Bool { !running && (lastUsed ?? added ?? .distantPast) < Date().addingTimeInterval(-90 * 86400) }
    var recent: Bool { running || (lastUsed ?? .distantPast) > Date().addingTimeInterval(-7 * 86400) }
}

final class AppGalleryView: NSView, NSSearchFieldDelegate {
    enum Filter: Int, CaseIterable {
        case all, running, recent, unused, large, intel, appStore
        var title: String {
            switch self {
            case .all: "All"
            case .running: "Open"
            case .recent: "Recent"
            case .unused: "Unused"
            case .large: "Large"
            case .intel: "Intel"
            case .appStore: "App Store"
            }
        }
        var help: String {
            switch self {
            case .all: "Every app in this folder"
            case .running: "Apps that are open now"
            case .recent: "Opened in the last 7 days"
            case .unused: "Not opened in 3 months or more"
            case .large: "1 GB or more on disk"
            case .intel: "Made for Intel only: they run through Rosetta"
            case .appStore: "From the Mac App Store"
            }
        }
    }
    enum Sort: Int, CaseIterable {
        case category, name, lastUsed, size
        var title: String { ["Category", "Name", "Last Opened", "Size"][rawValue] }
    }

    weak var pane: PaneController?
    private(set) var folder: URL?
    private(set) var apps: [AppEntry] = []
    var filter = Filter.all { didSet { if filter != oldValue { chips.needsDisplay = true; apply() } } }
    var sort = Sort(rawValue: UserDefaults.standard.integer(forKey: "appGallerySort")) ?? .category {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "appGallerySort"); sortPopup.selectItem(at: sort.rawValue); apply() }
    }
    private(set) var query = ""

    let canvas = AppCanvas()
    private let scroll = NSScrollView()
    private let titleLabel = makeLabel("", size: 22, weight: .semibold)
    private let statsLabel = makeLabel("", size: 12, color: Theme.current.dimText)
    let search = NSSearchField().capsule()
    private let chips = AppChipBar()
    private let sortPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private lazy var filesButton = HoverButton(symbol: "list.bullet", size: 13, target: self, action: #selector(showFiles))
    private var loadToken = 0
    private var sizing = false

    init(pane: PaneController) {
        self.pane = pane
        super.init(frame: .zero)
        canvas.gallery = self
        scroll.documentView = canvas
        scroll.hasVerticalScroller = true
        scroll.orbitScroller()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        titleLabel.lineBreakMode = .byTruncatingTail
        for v in [titleLabel, statsLabel, chips, sortPopup, search, filesButton] as [NSView] { addSubview(v) }
        search.placeholderString = "Find an app"
        search.delegate = self
        search.isHidden = true   // the window's floating search types into it
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        (search.cell as? NSSearchFieldCell)?.font = Theme.font(12)
        sortPopup.addItems(withTitles: Sort.allCases.map { "Sort by " + $0.title })
        sortPopup.selectItem(at: sort.rawValue)
        sortPopup.target = self
        sortPopup.action = #selector(sortChanged)
        sortPopup.controlSize = .small
        sortPopup.font = Theme.font(12)
        filesButton.toolTip = "Show as a file list (View › Show Apps as Gallery brings this back)"
        chips.gallery = self
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(runningChanged), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(runningChanged), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self); NotificationCenter.default.removeObserver(self) }

    override var isFlipped: Bool { true }

    // MARK: Loading

    /// Shows a folder's apps. Reading bundles is quick; sizes follow in the background.
    func show(folder f: URL) {
        let same = folder?.path == f.path
        folder = f
        titleLabel.stringValue = FileManager.default.displayName(atPath: f.path)
        if !same { apps = []; canvas.selection = []; query = ""; search.stringValue = ""; filter = .all; apply() }
        load()
    }

    func load() {
        guard let folder else { return }
        loadToken += 1
        let token = loadToken
        let t0 = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let urls = AppCatalog.apps(in: folder)
            var infos = [AppInfo?](repeating: nil, count: urls.count)
            var used = [Date?](repeating: nil, count: urls.count)
            var added = [Date?](repeating: nil, count: urls.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: urls.count) { i in
                let info = AppCatalog.info(at: urls[i], in: folder)
                let d = info.flatMap { AppFacts.lastUsed($0.path) }
                let v = try? urls[i].resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
                lock.lock(); infos[i] = info; used[i] = d; added[i] = v?.addedToDirectoryDate ?? v?.creationDate; lock.unlock()
            }
            let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
            DispatchQueue.main.async {
                guard let self, token == self.loadToken else { return }
                let old = Dictionary(self.apps.map { ($0.info.path, $0) }, uniquingKeysWith: { a, _ in a })
                self.apps = infos.indices.compactMap { i in
                    guard let info = infos[i] else { return nil }
                    let e = old[info.path].map { $0.info == info ? $0 : AppEntry(info) } ?? AppEntry(info)
                    e.lastUsed = used[i]
                    e.added = added[i]
                    e.running = running.contains(info.path)
                    return e
                }
                Perf.log(String(format: "apps: %d read in %.3fs", self.apps.count, Date().timeIntervalSince(t0)))
                self.canvas.selection = self.canvas.selection.filter { p in self.apps.contains { $0.info.path == p } }
                self.apply()
                self.loadIcons()
                self.measureSizes()
            }
        }
    }

    /// Icons drawn once at tile size off the main thread, so scrolling never waits on Icon Services.
    private func loadIcons() {
        let todo = apps.filter { $0.icon == nil }
        guard !todo.isEmpty else { return }
        let px = Theme.s(72) * (window?.backingScaleFactor ?? 2)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var done: [(AppEntry, NSImage)] = []
            for (k, e) in todo.enumerated() {
                let icon = NSWorkspace.shared.icon(forFile: e.info.path)
                var r = NSRect(x: 0, y: 0, width: px, height: px)
                if let cg = icon.cgImage(forProposedRect: &r, context: nil, hints: nil) {
                    done.append((e, NSImage(cgImage: cg, size: NSSize(width: px / 2, height: px / 2))))
                }
                if done.count == 24 || k == todo.count - 1 {
                    let batch = done
                    done = []
                    DispatchQueue.main.async { for (e, i) in batch { e.icon = i }; self?.canvas.needsDisplay = true }
                }
            }
        }
    }

    private func measureSizes() {
        guard !sizing else { return }
        let entries = apps
        var todo: [(AppEntry, Double)] = []
        for e in entries {
            let st = AppFacts.stamp(e.info.path)
            if let s = AppFacts.cachedSize(e.info.path, stamp: st) { e.size = s } else { todo.append((e, st)) }
        }
        apply()
        guard !todo.isEmpty else { return }
        sizing = true
        let t0 = Date()
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        var pending = 0
        for (e, st) in todo {
            q.addOperation { [weak self] in
                let b = AppFacts.measure(e.info.path, stamp: st)
                DispatchQueue.main.async {
                    e.size = b
                    pending += 1
                    guard let self else { return }
                    // Redraw in batches so the numbers settle in rather than flicker.
                    if pending == todo.count { self.sizing = false }
                    if pending % 6 == 0 || pending == todo.count { self.apply() }
                    if pending == todo.count {
                        AppFacts.save()
                        Perf.log(String(format: "apps: %d sizes measured in %.2fs", todo.count, Date().timeIntervalSince(t0)))
                    }
                }
            }
        }
    }

    @objc private func runningChanged() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
        var changed = false
        for e in apps where e.running != running.contains(e.info.path) {
            e.running.toggle()
            if !e.running { e.lastUsed = Date() }
            changed = true
        }
        if changed { apply() }
    }

    // MARK: What's shown

    func count(_ f: Filter) -> Int { apps.filter { matches($0, f) }.count }

    private func matches(_ e: AppEntry, _ f: Filter) -> Bool {
        switch f {
        case .all: true
        case .running: e.running
        case .recent: e.recent
        case .unused: e.unused
        case .large: (e.size ?? 0) >= 1_000_000_000
        case .intel: e.info.arch == .intel
        case .appStore: e.info.appStore
        }
    }

    var visible: [AppEntry] {
        let q = query.lowercased()
        let list = apps.filter { e in
            matches(e, filter) && (q.isEmpty || e.info.name.lowercased().contains(q) || e.info.category.lowercased().contains(q)
                                   || (e.info.bundleID ?? "").lowercased().contains(q))
        }
        let byName: (AppEntry, AppEntry) -> Bool = { $0.info.name.localizedStandardCompare($1.info.name) == .orderedAscending }
        // A filter about time or size sorts by that, whatever the menu says.
        let effective: Sort = filter == .recent ? .lastUsed : filter == .large ? .size : sort
        switch effective {
        case .category, .name: return list.sorted(by: byName)
        case .lastUsed: return list.sorted { a, b in
            if a.running != b.running { return a.running }
            return (a.lastUsed ?? .distantPast, b.info.name) > (b.lastUsed ?? .distantPast, a.info.name)
        }
        case .size: return list.sorted { ($0.size ?? -1) > ($1.size ?? -1) }
        }
    }

    func apply() {
        let list = visible
        var sections: [AppCanvas.Section] = []
        if sort == .category, filter == .all || filter == .appStore || filter == .intel || filter == .unused || filter == .running {
            let groups = Dictionary(grouping: list, by: \.info.category)
            sections = groups.keys.sorted { a, b in
                if (a == "Other") != (b == "Other") { return b == "Other" }
                return a.localizedStandardCompare(b) == .orderedAscending
            }.map { AppCanvas.Section(title: $0, symbol: AppCatalog.categorySymbol($0), items: groups[$0]!) }
        } else {
            sections = [AppCanvas.Section(title: nil, symbol: nil, items: list)]
        }
        let showExtras = filter == .all && query.isEmpty
        canvas.update(sections: sections, insights: showExtras ? insights() : [],
                      recent: showExtras && sort == .category ? jumpBackIn() : [],
                      maxSize: apps.compactMap(\.size).max() ?? 1, showSizeBars: sort == .size || filter == .large)
        updateStats()
        chips.needsDisplay = true
        pane?.updateStatusBar()
    }

    /// Apps used lately that aren't open now: the ones you'd reach for next.
    private func jumpBackIn() -> [AppEntry] {
        Array(apps.filter { !$0.running && $0.lastUsed != nil }.sorted { $0.lastUsed! > $1.lastUsed! }.prefix(12))
    }

    private func insights() -> [AppCanvas.Insight] {
        var out: [AppCanvas.Insight] = []
        let units = Settings.shared.sizeUnits
        let open = apps.filter(\.running)
        out.append(.init(symbol: "circle.circle.fill", title: "Open now", value: open.isEmpty ? "Nothing" : "\(open.count) app\(open.count == 1 ? "" : "s")",
                         detail: open.isEmpty ? "No apps from here are open" : open.prefix(3).map(\.info.name).joined(separator: ", "),
                         apps: Array(open.prefix(6)), filter: open.isEmpty ? nil : .running))
        let unused = apps.filter { $0.unused && !$0.isSystem }
        if !unused.isEmpty {
            let bytes = unused.compactMap(\.size).reduce(0, +)
            out.append(.init(symbol: "moon.zzz.fill", title: "Not opened in 3 months",
                             value: "\(unused.count) app\(unused.count == 1 ? "" : "s")" + (bytes > 0 ? " · " + SizeFormat.string(bytes, units: units) : ""),
                             detail: "Space you could get back", apps: Array(unused.sorted { ($0.size ?? 0) > ($1.size ?? 0) }.prefix(6)), filter: .unused))
        }
        let intel = apps.filter { $0.info.arch == .intel }
        if intel.isEmpty {
            out.append(.init(symbol: "cpu.fill", title: "Apple silicon", value: "All native", detail: "No app here needs Rosetta", apps: [], filter: nil))
        } else {
            out.append(.init(symbol: "cpu", title: "Made for Intel", value: "\(intel.count) app\(intel.count == 1 ? "" : "s")",
                             detail: "They run through Rosetta, slower and soon unsupported", apps: Array(intel.prefix(6)), filter: .intel))
        }
        if let big = apps.filter({ $0.size != nil }).max(by: { $0.size! < $1.size! }), let s = big.size, s > 0 {
            let total = apps.compactMap(\.size).reduce(0, +)
            out.append(.init(symbol: "externaldrive.fill", title: "Largest", value: big.info.name,
                             detail: SizeFormat.string(s, units: units) + (total > 0 ? " of \(SizeFormat.string(total, units: units)) in all" : ""),
                             apps: [big], filter: .large))
        }
        return out
    }

    private func updateStats() {
        var parts = ["\(apps.count) app\(apps.count == 1 ? "" : "s")"]
        let sized = apps.compactMap(\.size)
        if !sized.isEmpty { parts.append(SizeFormat.string(sized.reduce(0, +), units: Settings.shared.sizeUnits) + (sized.count < apps.count ? "+" : "")) }
        let open = apps.filter(\.running).count
        if open > 0 { parts.append("\(open) open") }
        if sizing { parts.append("measuring…") }
        statsLabel.stringValue = parts.joined(separator: "  ·  ")
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let pad = Theme.s(20), w = bounds.width
        let sw: CGFloat = 0
        filesButton.frame = NSRect(x: w - pad - Theme.s(26), y: Theme.s(16), width: Theme.s(26), height: Theme.s(26))
        search.frame = NSRect(x: filesButton.frame.minX - Theme.s(8) - sw, y: Theme.s(16), width: sw, height: Theme.s(26))
        titleLabel.font = Theme.font(22, .semibold)
        let tw = min(titleLabel.intrinsicContentSize.width + 4, max(80, search.frame.minX - pad - Theme.s(12)))
        titleLabel.frame = NSRect(x: pad, y: Theme.s(12), width: tw, height: Theme.s(30))
        statsLabel.font = Theme.font(12)
        let stX = titleLabel.frame.maxX + Theme.s(10)
        statsLabel.frame = NSRect(x: stX, y: Theme.s(21), width: max(0, search.frame.minX - stX - Theme.s(8)), height: Theme.s(18))
        let rowY = Theme.s(52)
        sortPopup.sizeToFit()
        sortPopup.frame = NSRect(x: w - pad - sortPopup.frame.width, y: rowY, width: sortPopup.frame.width, height: Theme.s(24))
        chips.frame = NSRect(x: pad - Theme.s(4), y: rowY, width: max(0, sortPopup.frame.minX - pad - Theme.s(4)), height: Theme.s(26))
        let top = rowY + Theme.s(34)
        scroll.frame = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top))
        canvas.relayout(width: scroll.contentSize.width)
    }

    override func draw(_ dirtyRect: NSRect) {
        // A hairline under the header.
        Theme.current.border.setFill()
        NSRect(x: Theme.s(20), y: scroll.frame.minY - 1, width: bounds.width - Theme.s(40), height: 1).fill()
    }

    @objc private func scrolled() { canvas.hover = nil }

    // MARK: Actions

    @objc private func searchChanged() {
        defer { floatingSearch?.update() }
        query = search.stringValue.trimmingCharacters(in: .whitespaces)
        apply()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.userInfo?["NSTextMovement"] as? Int) == NSReturnTextMovement, let first = canvas.order.first {
            canvas.selection = [first.info.path]
            open([first])
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.moveDown(_:)) || sel == #selector(NSResponder.cancelOperation(_:)) {
            if sel == #selector(NSResponder.cancelOperation(_:)), !search.stringValue.isEmpty { return false }
            window?.makeFirstResponder(canvas)
            if canvas.selection.isEmpty, let f = canvas.order.first { canvas.select([f.info.path]) }
            return true
        }
        return false
    }

    @objc private func sortChanged() { sort = Sort(rawValue: sortPopup.indexOfSelectedItem) ?? .category }

    @objc func showFiles() { pane?.hideGalleryHere() }

    func selectedNodes() -> [FileNode] {
        canvas.order.filter { canvas.selection.contains($0.info.path) }.compactMap { e in
            DirectoryLoader.item(at: e.info.url).map { FileNode($0, parent: nil) }
        }
    }

    func selectionChanged() { pane?.selectionDidChange() }

    func open(_ entries: [AppEntry]) {
        for e in entries {
            NSWorkspace.shared.openApplication(at: e.info.url, configuration: NSWorkspace.OpenConfiguration()) { _, err in
                if let err { DispatchQueue.main.async { ToastCenter.shared.show(err.localizedDescription, style: .attention) } }
            }
        }
        if !entries.isEmpty { Haptics.shared.snap() }
    }

    func quit(_ e: AppEntry) {
        for r in NSWorkspace.shared.runningApplications where r.bundleURL?.standardizedFileURL.path == e.info.path { r.terminate() }
    }

    func menu(for entries: [AppEntry]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        func add(_ title: String, _ enabled: Bool = true, _ run: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, run: run)
            i.isEnabled = enabled
            m.addItem(i)
        }
        let one = entries.count == 1 ? entries[0] : nil
        add(one?.running == true ? "Show" : (entries.count > 1 ? "Open \(entries.count) Apps" : "Open")) { [weak self] in self?.open(entries) }
        let open = entries.filter(\.running)
        if !open.isEmpty { add(open.count == 1 ? "Quit" : "Quit \(open.count) Apps") { [weak self] in open.forEach { self?.quit($0) } } }
        m.addItem(.separator())
        if let one {
            add("Show Package Contents") { [weak self] in self?.pane?.navigate(to: one.info.url) }
            add("Show in File List") { [weak self] in self?.pane?.hideGalleryHere(select: one.info.url) }
            add("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(one.info.path, forType: .string) }
            if let id = one.info.bundleID {
                add("Copy Bundle ID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(id, forType: .string) }
            }
        }
        let removable = entries.filter { !$0.isSystem }
        if !removable.isEmpty {
            m.addItem(.separator())
            if let one, !one.isSystem, MoleCLI.installed {
                add("Uninstall with Mac Care…") { MacCareWindow.show(.uninstall, app: one.info.path) }
            }
            add("Move to Trash") { [weak self] in self?.pane?.moveSelectionToTrash() }
        }
        return m
    }

    /// Keys the gallery's canvas doesn't use itself go to the pane (Space for Quick Look, Tab, F5…).
    func passKey(_ e: NSEvent) -> Bool { pane?.handleKey(e) ?? false }

    /// Typing a letter starts a search.
    func startTyping(_ e: NSEvent) {
        floatingSearch?.open(typing: e.characters)
    }
}

// MARK: - In a pane

extension PaneController {
    /// The gallery, when it's what the pane shows.
    var shownGallery: AppGalleryView? {
        guard let g = appGallery, view.content === g else { return nil }
        return g
    }

    /// Shows the gallery in app folders and the file view everywhere else.
    func updateGallery() {
        defer { view.floatingSearch?.update() }
        let base = !isSearching && loadError == nil && currentURL.isFileURL && galleryHiddenAt != currentURL.path
        // Pictures › Screenshots shows every screenshot on the Mac.
        let wantShots = base && ShotLibrary.isHome(currentURL)
        let want = !wantShots && base && Settings.shared.appGallery
            && (AppCatalog.isAppFolder(currentURL.path) || AppCatalog.looksLikeAppFolder(rootNodes.map(\.item.name)))
        if wantShots {
            let g = shotGallery ?? ShotGalleryView(pane: self)
            shotGallery = g
            let wasFocused = isActive && view.window?.firstResponder === fileView.focusView
            if view.content !== g {
                view.setContent(g)
                if wasFocused || isActive { focus() }
            }
            g.show()
        } else if want {
            let g = appGallery ?? AppGalleryView(pane: self)
            appGallery = g
            let wasFocused = isActive && view.window?.firstResponder === fileView.focusView
            if view.content !== g {
                view.setContent(g)
                if wasFocused || isActive { focus() }
            }
            g.show(folder: currentURL)
        } else if shownGallery != nil || shownShots != nil {
            installFileView()
            fileView.reloadAll()
            if isActive { focus() }
        }
        updateTrashBar()
    }

    /// The file list for this folder, until the pane goes elsewhere.
    func hideGalleryHere(select url: URL? = nil) {
        galleryHiddenAt = currentURL.path
        updateGallery()
        if let url { fileView.select([url], scroll: true) }
        selectionDidChange()
    }

    /// View › Show Apps as Gallery: brings back a gallery hidden here, or turns galleries on or off everywhere.
    func toggleGallery() {
        if ShotLibrary.isHome(currentURL) {
            if galleryHiddenAt == currentURL.path { galleryHiddenAt = nil; updateGallery() } else { hideGalleryHere() }
            return
        }
        if galleryHiddenAt == currentURL.path, Settings.shared.appGallery {
            let keep = Set(selectedURLs.map(\.path))
            galleryHiddenAt = nil
            updateGallery()
            shownGallery?.canvas.select(keep)
        } else {
            Settings.shared.appGallery.toggle()
        }
    }
}

// MARK: - Filter chips

final class AppChipBar: NSView {
    weak var gallery: AppGalleryView?
    private var frames: [(AppGalleryView.Filter, NSRect)] = []
    override var isFlipped: Bool { true }

    private func label(_ f: AppGalleryView.Filter) -> String {
        guard let g = gallery, f != .all else { return f.title }
        let n = g.count(f)
        return n > 0 ? "\(f.title)  \(n)" : f.title
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let g = gallery else { return }
        frames = []
        var x: CGFloat = Theme.s(4)
        let t = Theme.current
        for f in AppGalleryView.Filter.allCases {
            if f == .intel, g.count(.intel) == 0 { continue }
            if f == .appStore, g.count(.appStore) == 0 { continue }
            let on = g.filter == f
            let s = NSAttributedString(string: label(f), attributes: [.font: Theme.font(12, on ? .semibold : .medium), .foregroundColor: on ? t.text : t.dimText])
            let w = s.size().width + Theme.s(20)
            guard x + w <= bounds.width else { break }
            let r = NSRect(x: x, y: 1, width: w, height: bounds.height - 2)
            roundedFill(r, on ? t.selectionFill : t.card, r.height / 2)
            s.draw(at: NSPoint(x: r.minX + Theme.s(10), y: r.midY - s.size().height / 2))
            frames.append((f, r))
            x += w + Theme.s(6)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let hit = frames.first(where: { $0.1.contains(p) }) else { return }
        Haptics.shared.snap()
        gallery?.filter = gallery?.filter == hit.0 && hit.0 != .all ? .all : hit.0
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        toolTip = frames.first { $0.1.contains(p) }?.0.help
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
}

// MARK: - Canvas

/// The scrolling part: insight cards, a "jump back in" row, then the app tiles by category. All drawn by hand.
final class AppCanvas: NSView, NSDraggingSource {
    struct Section { var title: String?; var symbol: String?; var items: [AppEntry] }
    struct Insight { var symbol: String; var title: String; var value: String; var detail: String; var apps: [AppEntry]; var filter: AppGalleryView.Filter? }

    weak var gallery: AppGalleryView?
    private var sections: [Section] = []
    private var insights: [Insight] = []
    private var recent: [AppEntry] = []
    private var maxSize: Int64 = 1
    private var sizeBars = false

    private(set) var tiles: [(AppEntry, NSRect)] = []
    private var recentTiles: [(AppEntry, NSRect)] = []
    private var insightFrames: [(Insight, NSRect)] = []
    private var headers: [(Section, NSRect)] = []
    /// Category shelves, side by side where they fit.
    private var cards: [NSRect] = []
    private var recentHeader: NSRect = .zero
    /// The tiles in reading order, for the keyboard.
    var order: [AppEntry] { tiles.map(\.0) }

    var selection: Set<String> = [] { didSet { if selection != oldValue { needsDisplay = true } } }
    private var anchor: String?
    var hover: String? { didSet { if hover != oldValue { needsDisplay = true; updateTip() } } }
    private var downPoint: NSPoint?
    private var downEntry: AppEntry?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(sections: [Section], insights: [Insight], recent: [AppEntry], maxSize: Int64, showSizeBars: Bool) {
        self.sections = sections
        self.insights = insights
        self.recent = recent
        self.maxSize = max(1, maxSize)
        self.sizeBars = showSizeBars
        relayout(width: enclosingScrollView?.contentSize.width ?? bounds.width)
        needsDisplay = true
    }

    private var tileSize: NSSize { NSSize(width: Theme.s(128), height: Theme.st(150)) }

    func relayout(width: CGFloat) {
        guard width > 0 else { return }
        let pad = Theme.s(20), gap = Theme.s(8)
        var y = Theme.s(14)
        insightFrames = []
        if !insights.isEmpty {
            let n = CGFloat(insights.count)
            let cols = width > Theme.s(900) ? n : min(n, 2)
            let w = (width - pad * 2 - Theme.s(10) * (cols - 1)) / cols
            let h = Theme.s(92)
            for (i, ins) in insights.enumerated() {
                let c = CGFloat(i).truncatingRemainder(dividingBy: cols), r = (CGFloat(i) / cols).rounded(.down)
                insightFrames.append((ins, NSRect(x: pad + c * (w + Theme.s(10)), y: y + r * (h + Theme.s(10)), width: w, height: h)))
            }
            y = (insightFrames.map(\.1.maxY).max() ?? y) + Theme.s(22)
        }
        recentTiles = []
        if !recent.isEmpty {
            recentHeader = NSRect(x: pad, y: y, width: width - pad * 2, height: Theme.s(22))
            y += Theme.s(28)
            let w = Theme.s(84), h = Theme.st(96)
            let fit = max(1, Int((width - pad * 2 + gap) / (w + gap)))
            for (i, e) in recent.prefix(fit).enumerated() {
                recentTiles.append((e, NSRect(x: pad + CGFloat(i) * (w + gap), y: y, width: w, height: h)))
            }
            y += h + Theme.s(22)
        }
        tiles = []
        headers = []
        cards = []
        let ts = tileSize
        let cols = max(1, Int((width - pad * 2 + gap) / (ts.width + gap)))
        let tw = min(ts.width * 1.25, (width - pad * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols))
        if sections.count > 1 {
            // Shelves: each category a card as wide as its apps need, packed left to right.
            let inner = Theme.s(10), headH = Theme.s(36), sgap = Theme.s(12), avail = width - pad * 2
            let maxCols = max(1, Int((avail - inner * 2 + gap) / (ts.width + gap)))
            var x = pad, rowY = y, rowH: CGFloat = 0
            for s in sections {
                let n = max(1, s.items.count), c = min(n, maxCols), rows = (n + c - 1) / c
                let title = NSAttributedString(string: (s.title ?? "") + "   \(s.items.count)", attributes: [.font: Theme.font(12.5, .medium)])
                let headW = title.size().width + Theme.s(40) + inner * 2
                let cw = min(avail, max(CGFloat(c) * (ts.width + gap) - gap + inner * 2, headW))
                let ch = headH + CGFloat(rows) * (ts.height + gap) - gap + inner
                if x > pad, x + cw > pad + avail + 0.5 { x = pad; rowY += rowH + sgap; rowH = 0 }
                let card = NSRect(x: x, y: rowY, width: cw, height: ch)
                cards.append(card)
                headers.append((s, NSRect(x: x + inner + Theme.s(2), y: rowY + Theme.s(8), width: cw - inner * 2 - Theme.s(4), height: Theme.s(22))))
                let tx = x + (cw - (CGFloat(c) * (ts.width + gap) - gap)) / 2
                for (i, e) in s.items.enumerated() {
                    tiles.append((e, NSRect(x: tx + CGFloat(i % c) * (ts.width + gap), y: rowY + headH + CGFloat(i / c) * (ts.height + gap), width: ts.width, height: ts.height)))
                }
                x += cw + sgap
                rowH = max(rowH, ch)
            }
            y = rowY + rowH + Theme.s(20)
        }
        for s in sections where sections.count == 1 {
            if s.title != nil {
                headers.append((s, NSRect(x: pad, y: y, width: width - pad * 2, height: Theme.s(22))))
                y += Theme.s(30)
            }
            for (i, e) in s.items.enumerated() {
                let c = i % cols, r = i / cols
                tiles.append((e, NSRect(x: pad + CGFloat(c) * (tw + gap), y: y + CGFloat(r) * (ts.height + gap), width: tw, height: ts.height)))
            }
            let rows = (s.items.count + cols - 1) / cols
            y += CGFloat(rows) * (ts.height + gap) + Theme.s(14)
        }
        if tiles.isEmpty { y += Theme.s(80) }
        let h = max(y + Theme.s(20), enclosingScrollView?.contentSize.height ?? 0)
        if frame.size != NSSize(width: width, height: h) { setFrameSize(NSSize(width: width, height: h)) }
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        for (ins, r) in insightFrames where r.intersects(dirtyRect) { drawInsight(ins, r, t) }
        if !recentTiles.isEmpty, recentHeader.intersects(dirtyRect) {
            drawHeader("Recently used", symbol: "clock.arrow.circlepath", count: nil, recentHeader, t)
        }
        for (e, r) in recentTiles where r.intersects(dirtyRect) { drawSmallTile(e, r, t) }
        for c in cards where c.intersects(dirtyRect) { roundedFill(c, t.foreground.withAlphaComponent(0.035), t.radius + 2) }
        for (s, r) in headers where r.intersects(dirtyRect) { drawHeader(s.title!, symbol: s.symbol, count: s.items.count, r, t) }
        for (e, r) in tiles where r.intersects(dirtyRect) { drawTile(e, r, t) }
        if tiles.isEmpty, let g = gallery {
            let msg = g.apps.isEmpty ? "Reading apps…" : g.query.isEmpty ? "No apps match “\(g.filter.title)”" : "No apps match “\(g.query)”"
            let s = NSAttributedString(string: msg, attributes: [.font: Theme.font(13), .foregroundColor: t.dimText])
            let y = (tiles.isEmpty ? (insightFrames.map(\.1.maxY).max() ?? 0) : 0) + Theme.s(40)
            s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: y))
        }
    }

    private func drawHeader(_ title: String, symbol: String?, count: Int?, _ r: NSRect, _ t: Theme) {
        var x = r.minX
        if let symbol, let img = NSImage.symbol(symbol, 11, .semibold)?.tinted(t.accent) {
            img.draw(in: NSRect(x: x, y: r.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += img.size.width + Theme.s(7)
        }
        let s = NSMutableAttributedString(string: title, attributes: [.font: Theme.font(12.5, .medium), .foregroundColor: t.dimText])
        if let count { s.append(NSAttributedString(string: "   \(count)", attributes: [.font: Theme.mono(11.5), .foregroundColor: t.faintText])) }
        s.draw(at: NSPoint(x: x, y: r.midY - s.size().height / 2))
        t.border.setFill()
        let lx = x + s.size().width + Theme.s(10)
        if lx < r.maxX { NSRect(x: lx, y: r.midY, width: r.maxX - lx, height: 1).fill() }
    }

    private func drawInsight(_ ins: Insight, _ r: NSRect, _ t: Theme) {
        let hot = hover == "insight:" + ins.title && ins.filter != nil
        roundedFill(r, t.foreground.withAlphaComponent(hot ? 0.1 : 0.06), t.radius)
        if hot { gradientStroke(r, radius: t.radius, width: 1.2, alpha: 0.7) }
        let p = Theme.s(14)
        if let img = NSImage.symbol(ins.symbol.replacingOccurrences(of: ".fill", with: ""), 12)?.tinted(t.faintText) {
            img.draw(in: NSRect(x: r.minX + p, y: r.minY + p, width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let tp = NSMutableParagraphStyle()
        tp.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: ins.title, attributes: [.font: Theme.font(11.5, .medium), .foregroundColor: t.dimText, .paragraphStyle: tp])
        title.draw(with: NSRect(x: r.minX + p + Theme.s(20), y: r.minY + p - 1, width: r.width - p * 2 - Theme.s(20), height: Theme.s(14)),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        // Little icons at the right of the value, overlapping like a stack.
        let iconS = Theme.s(28)
        let shown = Array(ins.apps.prefix(r.width > Theme.s(260) ? 4 : 2))
        let stackW = shown.isEmpty ? 0 : iconS + CGFloat(shown.count - 1) * iconS * 0.62
        var ix = r.maxX - p - iconS
        for e in shown.reversed() {
            if let icon = e.icon { icon.draw(in: NSRect(x: ix, y: r.minY + Theme.s(33), width: iconS, height: iconS), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            ix -= iconS * 0.62
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let textW = r.width - p * 2
        let value = NSAttributedString(string: ins.value, attributes: [.font: Theme.font(17, .semibold), .foregroundColor: t.text, .paragraphStyle: para])
        value.draw(with: NSRect(x: r.minX + p, y: r.minY + Theme.s(36), width: max(20, textW - stackW - Theme.s(8)), height: Theme.s(24)),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let detail = NSAttributedString(string: ins.detail, attributes: [.font: Theme.font(11), .foregroundColor: t.dimText, .paragraphStyle: para])
        detail.draw(with: NSRect(x: r.minX + p, y: r.minY + Theme.s(62), width: textW, height: Theme.s(16)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func iconBox(_ r: NSRect, size: CGFloat, top: CGFloat) -> NSRect {
        NSRect(x: r.midX - size / 2, y: r.minY + top, width: size, height: size)
    }

    private func drawIcon(_ e: AppEntry, in box: NSRect, t: Theme) {
        let sel = selection.contains(e.info.path)
        let back = box.insetBy(dx: -Theme.s(7), dy: -Theme.s(7))
        if sel {
            roundedFill(back, t.foreground.withAlphaComponent(0.1), t.rowRadius + 4)
            gradientStroke(back, radius: t.rowRadius + 4, width: 1.6)
        } else if hover == e.info.path {
            roundedFill(back, t.foreground.withAlphaComponent(0.07), t.rowRadius + 4)
        }
        let fade: CGFloat = e.unused && !sel ? 0.55 : 1
        if let icon = e.icon {
            icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: fade, respectFlipped: true, hints: nil)
        } else {
            roundedFill(box.insetBy(dx: box.width * 0.1, dy: box.height * 0.1), t.card, box.width * 0.22)
        }
        if e.running {
            // A glowing dot under the icon, as in the Dock.
            let d = Theme.s(5)
            let dot = NSRect(x: box.midX - d / 2, y: back.maxY - d - Theme.s(1), width: d, height: d)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = t.accent
            sh.shadowBlurRadius = 6
            sh.set()
            gradientFill(dot, radius: d / 2)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// A quiet tag beside an app's icon: "Intel", "iPad".
    private func chip(_ text: String, at p: NSPoint, rightAligned: Bool = true) {
        let t = Theme.current
        let s = NSAttributedString(string: text, attributes: [.font: Theme.font(9.5, .medium), .foregroundColor: t.dimText])
        let w = s.size().width + Theme.s(8), h = s.size().height + 1
        let r = NSRect(x: rightAligned ? p.x - w : p.x, y: p.y, width: w, height: h)
        roundedFill(r, t.foreground.withAlphaComponent(0.1), 4)
        s.draw(at: NSPoint(x: r.minX + Theme.s(4), y: r.minY + 0.5))
    }

    private func drawTile(_ e: AppEntry, _ r: NSRect, _ t: Theme) {
        let size = Theme.s(64)
        let box = iconBox(r, size: size, top: Theme.s(10))
        drawIcon(e, in: box, t: t)
        if e.info.arch == .intel { chip("Intel", at: NSPoint(x: box.maxX + Theme.s(8), y: box.minY - Theme.s(4))) }
        else if e.info.isIOS { chip("iPad", at: NSPoint(x: box.maxX + Theme.s(8), y: box.minY - Theme.s(4))) }

        let sel = selection.contains(e.info.path)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let textW = r.width - Theme.s(8)
        let name = NSAttributedString(string: e.info.name, attributes: [.font: Theme.font(12, .medium), .foregroundColor: t.text, .paragraphStyle: para])
        var nameRect = name.boundingRect(with: NSSize(width: textW, height: Theme.st(34)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        nameRect.size.width = min(textW, ceil(nameRect.width))
        nameRect.size.height = min(Theme.st(32), ceil(nameRect.height))
        nameRect.origin = NSPoint(x: r.midX - nameRect.width / 2, y: box.maxY + Theme.s(14))
        if sel {
            roundedFill(nameRect.insetBy(dx: -4, dy: -1), t.selectionFill, 5)
            gradientFill(nameRect.insetBy(dx: -4, dy: -1), radius: 5, alpha: 0.3)
        }
        name.draw(with: nameRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        var y = nameRect.maxY + Theme.s(3)
        var detail: [String] = []
        if let v = e.info.version, !v.isEmpty { detail.append(v.count > 10 ? String(v.prefix(10)) + "…" : v) }
        if let s = e.size { detail.append(SizeFormat.string(s, units: Settings.shared.sizeUnits, compact: true)) }
        if !detail.isEmpty {
            let d = NSAttributedString(string: detail.joined(separator: " · "), attributes: [.font: Theme.font(10.5), .foregroundColor: t.dimText, .paragraphStyle: para])
            d.draw(with: NSRect(x: r.minX + 4, y: y, width: textW, height: Theme.st(15)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            y += Theme.st(14)
        }
        let when = AppCanvas.whenText(e)
        let w = NSAttributedString(string: when.0, attributes: [.font: Theme.font(10.5, when.1 ? .medium : .regular),
                                                                .foregroundColor: when.1 ? t.accent : t.faintText, .paragraphStyle: para])
        w.draw(with: NSRect(x: r.minX + 4, y: y, width: textW, height: Theme.st(15)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if sizeBars, let s = e.size {
            let bw = r.width * 0.6, bx = r.midX - bw / 2, by = r.maxY - Theme.s(6)
            roundedFill(NSRect(x: bx, y: by, width: bw, height: 3), t.foreground.withAlphaComponent(0.1), 1.5)
            roundedFill(NSRect(x: bx, y: by, width: max(3, bw * CGFloat(Double(s) / Double(maxSize))), height: 3), t.foreground.withAlphaComponent(0.4), 1.5)
        }
    }

    private func drawSmallTile(_ e: AppEntry, _ r: NSRect, _ t: Theme) {
        let box = iconBox(r, size: Theme.s(48), top: Theme.s(6))
        drawIcon(e, in: box, t: t)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: e.info.name, attributes: [.font: Theme.font(11, .medium), .foregroundColor: t.text, .paragraphStyle: para])
        name.draw(with: NSRect(x: r.minX, y: box.maxY + Theme.s(11), width: r.width, height: Theme.st(15)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let when = NSAttributedString(string: e.running ? "Open now" : AppCanvas.ago(e.lastUsed), attributes: [.font: Theme.font(10), .foregroundColor: t.faintText, .paragraphStyle: para])
        when.draw(with: NSRect(x: r.minX, y: box.maxY + Theme.s(11) + Theme.st(15), width: r.width, height: Theme.st(14)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// "Open now", "Today", "3 days ago", or "Unused 5 mo" (true: worth pointing out).
    static func whenText(_ e: AppEntry) -> (String, Bool) {
        if e.running { return ("Open now", false) }
        guard let d = e.lastUsed else {
            if e.isSystem { return ("", false) }
            if !e.unused, let a = e.added { return ("Added " + ago(a).lowercased(), false) }
            return ("Never opened", true)
        }
        let days = Int(Date().timeIntervalSince(d) / 86400)
        if days >= 90 {
            let months = days / 30
            return (months >= 24 ? "Unused \(months / 12) yr" : "Unused \(months) mo", true)
        }
        return (ago(d), false)
    }

    static func ago(_ d: Date?) -> String {
        guard let d else { return "" }
        let s = Date().timeIntervalSince(d)
        if Calendar.current.isDateInToday(d) { return s < 3600 ? "Just now" : "Today" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        let days = Int(s / 86400)
        if days < 14 { return "\(max(2, days)) days ago" }
        if days < 60 { return "\(days / 7) weeks ago" }
        return "\(days / 30) months ago"
    }

    // MARK: Mouse

    private func entry(at p: NSPoint) -> AppEntry? {
        (tiles + recentTiles).first { $0.1.contains(p) }?.0
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let e = entry(at: p) {
            if hover != e.info.path { Haptics.shared.hover(self) }
            hover = e.info.path
        } else if let ins = insightFrames.first(where: { $0.1.contains(p) })?.0 {
            hover = "insight:" + ins.title
        } else { hover = nil }
    }
    override func mouseExited(with event: NSEvent) { hover = nil }

    private func updateTip() {
        guard let h = hover, let e = (tiles + recentTiles).first(where: { $0.0.info.path == h })?.0 else {
            toolTip = hover.flatMap { h in insightFrames.first { "insight:" + $0.0.title == h && $0.0.filter != nil } }.map { "Show: " + $0.0.filter!.help } ?? nil
            return
        }
        var lines = [e.info.name + (e.info.version.map { " " + $0 } ?? ""), e.info.path]
        lines.append([e.info.category, e.info.arch == .unknown ? nil : e.info.arch.label, e.info.appStore ? "App Store" : nil].compactMap { $0 }.joined(separator: " · "))
        if let d = e.lastUsed { lines.append("Last opened " + DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .short)) }
        toolTip = lines.joined(separator: "\n")
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        downEntry = nil
        if let ins = insightFrames.first(where: { $0.1.contains(p) })?.0 {
            if let f = ins.filter { Haptics.shared.snap(); gallery?.filter = f }
            return
        }
        guard let e = entry(at: p) else { select([]); return }
        downEntry = e
        let path = e.info.path
        if event.clickCount == 2 { gallery?.open([e]); return }
        if event.modifierFlags.contains(.command) {
            if selection.contains(path) { selection.remove(path) } else { selection.insert(path) }
            anchor = path
            gallery?.selectionChanged()
        } else if event.modifierFlags.contains(.shift), let a = anchor, let i = order.firstIndex(where: { $0.info.path == a }),
                  let j = order.firstIndex(where: { $0.info.path == path }) {
            selection = Set(order[min(i, j)...max(i, j)].map(\.info.path))
            gallery?.selectionChanged()
        } else if !selection.contains(path) {
            select([path])
        }
    }

    override func mouseUp(with event: NSEvent) {
        // A plain click on one of several selected keeps the selection for a drag; let go and it's just that one.
        if let e = downEntry, event.clickCount == 1, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift),
           selection.count > 1, selection.contains(e.info.path) { select([e.info.path]) }
        downEntry = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, let e = downEntry else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        downEntry = nil
        // Drag apps to the Dock, a folder, or another pane.
        let picked = order.filter { selection.contains($0.info.path) }
        let items = (picked.isEmpty ? [e] : picked).compactMap { a -> NSDraggingItem? in
            let it = NSDraggingItem(pasteboardWriter: a.info.url as NSURL)
            let r = (tiles + recentTiles).first { $0.0 === a }?.1 ?? NSRect(origin: p, size: .zero)
            let s = Theme.s(64)
            it.setDraggingFrame(NSRect(x: r.midX - s / 2, y: r.minY + Theme.s(10), width: s, height: s), contents: a.icon)
            return it
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic, .move, .delete] : [.copy, .link, .generic, .move]
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let e = entry(at: p) else { return nil }
        if !selection.contains(e.info.path) { select([e.info.path]) }
        return gallery?.menu(for: order.filter { selection.contains($0.info.path) })
    }

    func select(_ paths: Set<String>, scroll: Bool = false) {
        selection = paths
        anchor = paths.first
        if scroll, let p = paths.first, let r = tiles.first(where: { $0.0.info.path == p })?.1 { scrollToVisible(r.insetBy(dx: 0, dy: -Theme.s(30))) }
        gallery?.selectionChanged()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        let cur = selection.count == 1 ? tiles.firstIndex { selection.contains($0.0.info.path) } : nil
        func move(to i: Int?) {
            guard let i, tiles.indices.contains(i) else { return }
            if flags.contains(.shift) { selection.insert(tiles[i].0.info.path); gallery?.selectionChanged() } else { select([tiles[i].0.info.path]) }
            scrollToVisible(tiles[i].1.insetBy(dx: 0, dy: -Theme.s(30)))
        }
        func vertical(_ down: Bool) -> Int? {
            guard let c = cur else { return tiles.isEmpty ? nil : 0 }
            let r = tiles[c].1
            let candidates = tiles.indices.filter { down ? tiles[$0].1.minY > r.maxY - 1 : tiles[$0].1.maxY < r.minY + 1 }
            guard let rowY = (down ? candidates.map { tiles[$0].1.minY }.min() : candidates.map { tiles[$0].1.minY }.max()) else { return nil }
            return candidates.filter { tiles[$0].1.minY == rowY }.min { abs(tiles[$0].1.midX - r.midX) < abs(tiles[$1].1.midX - r.midX) }
        }
        switch event.keyCode {
        case 123: move(to: cur.map { $0 - 1 } ?? 0); return
        case 124: move(to: cur.map { $0 + 1 } ?? 0); return
        case 126:
            if flags.contains(.command) { break }
            if let v = vertical(false) { move(to: v) } else if cur != nil { gallery?.floatingSearch?.open() }
            return
        case 125:
            if flags.contains(.command) { gallery?.open(order.filter { selection.contains($0.info.path) }); return }
            move(to: vertical(true)); return
        case 36, 76:
            gallery?.open(order.filter { selection.contains($0.info.path) }); return
        case 53:
            if !(gallery?.query.isEmpty ?? true) { gallery?.search.stringValue = ""; gallery?.search.sendAction(gallery?.search.action, to: gallery?.search.target); return }
            if gallery?.filter != .all { gallery?.filter = .all; return }
        default: break
        }
        if flags.isEmpty || flags == .shift, let c = event.characters, let ch = c.unicodeScalars.first,
           CharacterSet.alphanumerics.contains(ch) { gallery?.startTyping(event); return }
        if gallery?.passKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if window?.firstResponder === self, flags == .command, event.charactersIgnoringModifiers == "f" {
            gallery?.floatingSearch?.open()
            return true
        }
        if window?.firstResponder === self, flags == .command, event.charactersIgnoringModifiers == "a" {
            select(Set(order.map(\.info.path)))
            return true
        }
        if window?.firstResponder === self, flags == .command, event.charactersIgnoringModifiers == "o" {
            gallery?.open(order.filter { selection.contains($0.info.path) })
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
