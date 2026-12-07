import AppKit
import ImageIO
import OrbitCore
import Vision

/// Pictures › Screenshots, made smart: every screenshot on the Mac in one place, in time order, searchable by the words in
/// them, with ways to gather and file them. The pane shows this instead of a file list for that folder.

/// One screenshot, wherever it is.
final class Capture {
    let url: URL
    let name: String
    let parsed: ScreenshotName?
    let date: Date
    let here: Bool
    let place: String
    let loose: Bool
    let bytes: Int64
    let video: Bool
    /// In a cloud folder and not downloaded: reading it would download it, so it isn't read until you ask.
    var cloudOnly: Bool
    var text: String?
    var title: String?

    init(url: URL, parsed: ScreenshotName?, date: Date, here: Bool, place: String, loose: Bool, bytes: Int64, cloudOnly: Bool) {
        self.url = url
        name = url.lastPathComponent
        self.parsed = parsed
        self.date = date
        self.here = here
        self.place = place
        self.loose = loose
        self.bytes = bytes
        video = Screenshots.isVideo(url.path)
        self.cloudOnly = cloudOnly
    }

    var path: String { url.path }
    var origin: ScreenshotOrigin { video ? .recording : (parsed?.origin ?? .other) }
    var app: String? { parsed?.app }
    var readable: Bool { !video && !cloudOnly && Screenshots.imageExtensions.contains(url.pathExtension.lowercased()) }
    var fields: [String] { [name, place, app ?? "", title ?? "", text ?? ""] }
    var old: Bool { date < Date().addingTimeInterval(-90 * 86400) }
}

/// Finds the screenshots, reads the text in them (on this Mac, with Vision), and remembers it.
final class ShotLibrary {
    static let shared = ShotLibrary()
    static let changed = Notification.Name("OrbitShotsChanged")
    /// The self-test's folder instead of Pictures › Screenshots; nothing is looked for elsewhere then.
    static var testHome: URL?
    static var home: URL { testHome ?? URL(fileURLWithPath: Screenshots.defaultHome(home: NSHomeDirectory()), isDirectory: true) }
    static func isHome(_ url: URL) -> Bool { url.isFileURL && url.standardizedFileURL.path == home.standardizedFileURL.path }

    private(set) var shots: [Capture] = []
    private(set) var loaded = false
    private(set) var reading: (done: Int, total: Int) = (0, 0)
    /// Screenshots sent to be read so far (the self-test checks nothing is read twice).
    private(set) var requested = 0
    private(set) var downloading = 0
    private var loadToken = 0
    private var elsewhere: (at: Date, paths: [String])?
    private var queued = Set<String>()
    private let ocr: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()

    // MARK: Finding

    func load() {
        loadToken += 1
        let token = loadToken
        let home = Self.home, user = NSHomeDirectory(), test = Self.testHome != nil
        let recent = elsewhere.flatMap { Date().timeIntervalSince($0.at) < 60 ? $0.paths : nil }
        let t0 = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let mine = Self.scan(home)
            let other = test ? [] : (recent ?? Self.spotlight(user: user, skip: home.path))
            let found = (mine + other.filter { FileManager.default.fileExists(atPath: $0) }).compactMap { Self.make($0, folder: home.path, user: user) }
            DispatchQueue.main.async {
                guard token == self.loadToken else { return }
                self.loadText()
                for s in found {
                    if let e = self.text[s.path], e.stamp == Self.stamp(s) { s.text = e.text; s.title = e.title }
                }
                self.shots = found.sorted { $0.date > $1.date }
                self.loaded = true
                if !test { self.elsewhere = (Date(), other) }
                Perf.log(String(format: "screenshots: %d found in %.2fs", found.count, Date().timeIntervalSince(t0)))
                self.post()
                self.readText()
            }
        }
    }

    /// Looks again everywhere on the next load.
    func forgetElsewhere() { elsewhere = nil }

    /// Everything in the Screenshots folder and its folders counts, whatever it's called.
    private static func scan(_ folder: URL) -> [String] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { return [] }
        var out: [String] = []
        for case let u as URL in e where Screenshots.isMedia(u.path) { out.append(u.path) }
        return out
    }

    /// Screenshots elsewhere in your folders, iCloud Drive and cloud drives, by what Spotlight knows and by name.
    private static func spotlight(user: String, skip: String) -> [String] {
        let text = #"kMDItemIsScreenCapture == 1 || kMDItemFSName == "Screenshot*"cd || kMDItemFSName == "Screen Capture*"cd || kMDItemFSName == "Screen Recording*"cd || kMDItemFSName == "CleanShot*"cd"#
        guard let q = MDQueryCreate(kCFAllocatorDefault, text as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(q, [user] as CFArray, 0)
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var out: [String] = []
        for i in 0..<min(MDQueryGetResultCount(q), 20_000) {
            guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, Screenshots.isMedia(path),
                  !path.hasPrefix(skip + "/"), !path.contains(".app/"), !path.contains("/.Trash/"), !path.contains("/node_modules/") else { continue }
            // Your Library holds app files, except for iCloud Drive and cloud drives.
            if path.hasPrefix(user + "/Library/"), !path.hasPrefix(user + "/Library/Mobile Documents/"), !path.hasPrefix(user + "/Library/CloudStorage/") { continue }
            let flagged = (MDItemCopyAttribute(item, "kMDItemIsScreenCapture" as CFString) as? Bool) == true
            guard flagged || ScreenshotName.parse((path as NSString).lastPathComponent) != nil else { continue }
            out.append(path)
        }
        return out
    }

    private static func make(_ path: String, folder: String, user: String) -> Capture? {
        let u = URL(fileURLWithPath: path)
        let v = try? u.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey, .creationDateKey, .contentModificationDateKey])
        var st = stat()
        let cloudOnly = stat(path, &st) == 0 && st.st_flags & 0x4000_0000 != 0   // SF_DATALESS
        let parsed = ScreenshotName.parse(u.lastPathComponent)
        let here = path.hasPrefix(folder + "/")
        let place: (name: String, loose: Bool)
        if here {
            let sub = (path as NSString).deletingLastPathComponent
            place = (sub == folder ? "Screenshots" : "Screenshots › " + (sub as NSString).lastPathComponent, false)
        } else {
            place = Screenshots.place(of: path, home: user)
        }
        return Capture(url: u, parsed: parsed, date: parsed?.date ?? v?.creationDate ?? v?.contentModificationDate ?? .distantPast, here: here,
                    place: place.name, loose: place.loose, bytes: Int64(v?.fileSize ?? v?.totalFileAllocatedSize ?? 0), cloudOnly: cloudOnly)
    }

    // MARK: Reading the text in them

    private struct TextEntry: Codable { var stamp: Double; var text: String; var title: String? }
    private var text: [String: TextEntry] = [:]
    private var textLoaded = false
    private var unsaved = 0
    private static var textFile: URL { StateStore.directory.appendingPathComponent("Screenshots/text.json") }

    private static func stamp(_ s: Capture) -> Double {
        let m = (try? s.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        return m + Double(s.bytes) / 1e9
    }

    private func loadText() {
        guard !textLoaded else { return }
        textLoaded = true
        if let d = try? Data(contentsOf: Self.textFile), let t = try? JSONDecoder().decode([String: TextEntry].self, from: d) { text = t }
    }

    private func saveText() {
        unsaved = 0
        let all = text
        DispatchQueue.global(qos: .utility).async {
            let snapshot = all.filter { FileManager.default.fileExists(atPath: $0.key) }
            try? FileManager.default.createDirectory(at: Self.textFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: Self.textFile, options: .atomic) }
        }
    }

    /// Reads every screenshot that hasn't been read, newest first, two at a time in the background.
    func readText() {
        let todo = shots.filter { $0.readable && $0.text == nil && !queued.contains($0.path) }
        guard !todo.isEmpty else { return }
        if reading.done >= reading.total { reading = (0, 0) }
        reading.total += todo.count
        requested += todo.count
        for s in todo {
            queued.insert(s.path)
            ocr.addOperation { [weak self] in
                let r = Self.recognize(s.url)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.queued.remove(s.path)
                    let e = TextEntry(stamp: Self.stamp(s), text: r?.0 ?? "", title: r?.1)
                    self.text[s.path] = e
                    // A reload while it was read made new entries for the same files: they get the text too.
                    for c in [s] + self.shots.filter({ $0.path == s.path }) { c.text = e.text; c.title = e.title }
                    self.reading.done += 1
                    self.unsaved += 1
                    let finished = self.reading.done >= self.reading.total
                    if finished || self.unsaved >= 20 { self.saveText() }
                    if finished || self.reading.done % 8 == 0 { self.post() }
                }
            }
        }
        post()
    }

    static func recognize(_ url: URL) -> (String, String?)? {
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2600,
                    kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return nil }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        // Top to bottom, so the text reads in order.
        let obs = (req.results ?? []).sorted { abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.01 ? $0.boundingBox.midY > $1.boundingBox.midY : $0.boundingBox.minX < $1.boundingBox.minX }
        let lines = obs.compactMap { o in o.topCandidates(1).first.map { (text: $0.string, height: Double(o.boundingBox.height) * Double(img.height)) } }
        return (lines.map(\.text).joined(separator: "\n"), ShotNaming.title(lines: lines))
    }

    // MARK: Organizing

    /// Where macOS saves new screenshots now.
    var saveLocation: String {
        Screenshots.saveLocation(setting: CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String, home: NSHomeDirectory())
    }
    var savingHere: Bool { saveLocation == Self.home.path }

    /// Has macOS save new screenshots (⇧⌘3, ⇧⌘4, ⇧⌘5) in the Screenshots folder.
    func saveHere() {
        try? FileManager.default.createDirectory(at: Self.home, withIntermediateDirectories: true)
        CFPreferencesSetAppValue("location" as CFString, Self.home.path as CFString, "com.apple.screencapture" as CFString)
        CFPreferencesAppSynchronize("com.apple.screencapture" as CFString)
        post()
    }

    /// Moves screenshots into a folder, keeping both when a name is taken. Returns (from, to) for each one moved.
    func move(_ list: [Capture], into folder: URL) -> (moved: [(URL, URL)], failed: [String]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var moved: [(URL, URL)] = [], failed: [String] = []
        for s in list {
            let dest = VFS.uniqueName(for: folder.appendingPathComponent(s.name))
            do { try fm.moveItem(at: s.url, to: dest); moved.append((s.url, dest)) } catch { failed.append(s.name) }
        }
        carryText(moved)
        return (moved, failed)
    }

    /// What was read in a screenshot goes with it when it moves (its date and size, which the cache checks, stay the same).
    /// The old place keeps it too, so Undo doesn't read it again; saving drops places that no longer exist.
    func carryText(_ pairs: [(URL, URL)]) {
        for (from, to) in pairs { if let e = text[from.path] { text[to.path] = e } }
        if !pairs.isEmpty { saveText() }
    }

    /// Downloads cloud-only screenshots so they can be seen and read.
    func download(_ list: [Capture]) {
        let todo = list.filter(\.cloudOnly)
        guard !todo.isEmpty else { return }
        downloading += todo.count
        post()
        DispatchQueue.global(qos: .userInitiated).async {
            for s in todo {
                var err: NSError?
                NSFileCoordinator().coordinate(readingItemAt: s.url, options: [], error: &err) { u in
                    if let h = try? FileHandle(forReadingFrom: u) { _ = try? h.read(upToCount: 1); try? h.close() }
                }
                DispatchQueue.main.async {
                    var st = stat()
                    s.cloudOnly = stat(s.path, &st) == 0 && st.st_flags & 0x4000_0000 != 0
                    self.downloading -= 1
                    if self.downloading % 10 == 0 { self.post() }
                    if self.downloading == 0 { self.readText(); self.post() }
                }
            }
        }
    }

    func post() { NotificationCenter.default.post(name: Self.changed, object: self) }
}

// MARK: - The gallery

final class ShotGalleryView: NSView, NSSearchFieldDelegate {
    weak var pane: PaneController?
    let canvas = ShotCanvas()
    private let scroll = NSScrollView()
    private let titleLabel = makeLabel("Screenshots", size: 22, weight: .semibold)
    private let statsLabel = makeLabel("", size: 12, color: Theme.current.dimText)
    let search = NSSearchField().capsule()
    private let chips = CareChips()
    private let banner = CareBanner()
    private let groupPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let organize = NSPopUpButton(frame: .zero, pullsDown: true)
    private lazy var filesButton = HoverButton(symbol: "list.bullet", size: 13, target: self, action: #selector(showFiles))
    var filter = "all" { didSet { if filter != oldValue { chips.selected = filter; apply() } } }
    var group = UserDefaults.standard.string(forKey: "shotsGroup") ?? "date" {
        didSet { UserDefaults.standard.set(group, forKey: "shotsGroup"); groupPopup.selectItem(at: ["date", "place", "app"].firstIndex(of: group) ?? 0); apply() }
    }
    private(set) var query = ""
    var lib: ShotLibrary { .shared }

    init(pane: PaneController) {
        self.pane = pane
        super.init(frame: .zero)
        canvas.gallery = self
        scroll.documentView = canvas
        scroll.hasVerticalScroller = true
        scroll.orbitScroller()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        addSubview(scroll)
        for v in [titleLabel, statsLabel, chips, banner, groupPopup, organize, search, filesButton] as [NSView] { addSubview(v) }
        statsLabel.lineBreakMode = .byTruncatingTail
        search.placeholderString = "Search, even the words in them"
        search.delegate = self
        search.isHidden = true   // the window's floating search types into it
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        (search.cell as? NSSearchFieldCell)?.font = Theme.font(12)
        groupPopup.addItems(withTitles: ["By date", "By place", "By app"])
        groupPopup.selectItem(at: ["date", "place", "app"].firstIndex(of: group) ?? 0)
        groupPopup.target = self
        groupPopup.action = #selector(groupChanged)
        groupPopup.controlSize = .small
        groupPopup.font = Theme.font(12)
        organize.controlSize = .small
        organize.font = Theme.font(12)
        organize.menu?.delegate = nil
        filesButton.toolTip = "Show as a file list (View › Show as Gallery brings this back)"
        chips.selected = "all"
        chips.onSelect = { [weak self] id in self?.filter = id }
        banner.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged), name: ShotLibrary.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.contentView.postsBoundsChangedNotifications = true
        buildOrganizeMenu()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    override var isFlipped: Bool { true }

    func show() {
        if !lib.loaded { apply() }
        lib.load()
    }

    @objc private func libraryChanged() { apply() }
    @objc private func scrolled() { canvas.needsDisplay = true }

    // MARK: What's shown

    private static let filters: [(id: String, title: String, help: String)] = [
        ("all", "All", "Every screenshot on this Mac"),
        ("recent", "Last 7 days", "Taken in the last week"),
        ("here", "In this folder", "Already in Pictures › Screenshots"),
        ("loose", "Lying around", "On the Desktop, in Downloads, Documents or iCloud Drive"),
        ("phone", "From phone", "Taken on a phone and synced here"),
        ("recordings", "Recordings", "Screen recordings"),
        ("old", "Older than 3 months", "Taken more than 3 months ago"),
    ]

    private func matches(_ s: Capture, _ f: String) -> Bool {
        switch f {
        case "recent": s.date > Date().addingTimeInterval(-7 * 86400)
        case "here": s.here
        case "loose": s.loose
        case "phone": s.origin == .phone
        case "recordings": s.video
        case "old": s.old
        default: true
        }
    }

    var visible: [Capture] { lib.shots.filter { matches($0, filter) && ShotSearch.matches(query, in: $0.fields) } }

    func apply() {
        let all = lib.shots
        chips.chips = Self.filters.compactMap { f in
            let n = all.filter { matches($0, f.id) }.count
            return f.id == "all" || n > 0 || f.id == filter ? CareChips.Chip(id: f.id, title: f.title, count: n, help: f.help) : nil
        }
        let shown = visible
        var sections: [ShotCanvas.Section] = []
        switch group {
        case "place":
            let by = Dictionary(grouping: shown, by: \.place)
            sections = by.map { ShotCanvas.Section(title: $0.key, items: $0.value) }
                .sorted { a, b in a.title.hasPrefix("Screenshots") != b.title.hasPrefix("Screenshots") ? a.title.hasPrefix("Screenshots") : a.items.count > b.items.count }
        case "app":
            func appName(_ s: Capture) -> String {
                if let a = s.app { return a }
                switch s.origin {
                case .phone: return "Phone"
                case .recording: return "Screen Recordings"
                case .windows: return "Windows"
                default: return "Mac"
                }
            }
            let by = Dictionary(grouping: shown, by: appName)
            sections = by.map { ShotCanvas.Section(title: $0.key, items: $0.value) }.sorted { $0.items.count != $1.items.count ? $0.items.count > $1.items.count : $0.title < $1.title }
        default:
            var order: [String: Int] = [:]
            let by = Dictionary(grouping: shown) { s -> String in let k = Screenshots.section(for: s.date); order[k.title] = k.order; return k.title }
            sections = by.keys.sorted { order[$0]! < order[$1]! }.map { ShotCanvas.Section(title: $0, items: by[$0]!) }
        }
        canvas.update(sections: sections, query: query)

        var stats = lib.loaded ? "\(all.count) screenshot\(all.count == 1 ? "" : "s") · \(all.reduce(Int64(0)) { $0 + $1.bytes }.bytesText)" : "Looking for screenshots…"
        let here = all.filter(\.here).count
        if lib.loaded, here != all.count { stats += " · \(here) in this folder" }
        if lib.reading.total > 0, lib.reading.done < lib.reading.total { stats += " · reading text \(lib.reading.done) of \(lib.reading.total)" }
        if lib.downloading > 0 { stats += " · downloading \(lib.downloading)" }
        if !query.isEmpty { stats = "\(shown.count) of \(all.count) match “\(query)”" }
        statsLabel.stringValue = stats
        updateBanner()
        buildOrganizeMenu()
        needsLayout = true
    }

    private func updateBanner() {
        let all = lib.shots
        let loose = all.filter(\.loose)
        let cloud = all.filter(\.cloudOnly)
        if !lib.savingHere {
            let whereNow = lib.saveLocation == NSHomeDirectory() + "/Desktop" ? "your Desktop" : tildePath(lib.saveLocation)
            banner.set("New screenshots go to \(whereNow). Save them here instead?", style: .info, symbol: "camera.viewfinder",
                       action: ("Save Here", { [weak self] in self?.lib.saveHere() }))
        } else if !loose.isEmpty {
            let places = Array(Set(loose.map(\.place))).sorted().prefix(3).joined(separator: ", ")
            banner.set("\(loose.count) screenshot\(loose.count == 1 ? " is" : "s are") lying around in \(places).", style: .info, symbol: "tray.and.arrow.down",
                       action: ("Gather Here…", { [weak self] in self?.gather() }))
        } else if !cloud.isEmpty, lib.downloading == 0 {
            let svc = Set(cloud.map { $0.place.components(separatedBy: " › ").first ?? "the cloud" }).sorted().joined(separator: " and ")
            banner.set("\(cloud.count) screenshot\(cloud.count == 1 ? " is" : "s are") only in \(svc) (\(cloud.reduce(Int64(0)) { $0 + $1.bytes }.bytesText)). Download them to see and search them.",
                       style: .info, symbol: "icloud.and.arrow.down", action: ("Download", { [weak self] in
                           guard let self else { return }
                           self.lib.download(self.lib.shots)
                       }))
        } else {
            banner.set("")
        }
    }

    // MARK: Organize

    private func buildOrganizeMenu() {
        let m = NSMenu()
        m.autoenablesItems = false
        m.addItem(NSMenuItem(title: "Organize", action: nil, keyEquivalent: ""))
        func add(_ title: String, _ enabled: Bool = true, state: Bool = false, _ run: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, run: run)
            i.isEnabled = enabled
            i.state = state ? .on : .off
            m.addItem(i)
        }
        let all = lib.shots
        add("Save New Screenshots Here", state: lib.savingHere) { [weak self] in self?.lib.saveHere() }
        let loose = all.filter(\.loose)
        add(loose.isEmpty ? "Gather Screenshots Here…" : "Gather \(loose.count) Lying Around Here…", !loose.isEmpty) { [weak self] in self?.gather() }
        let top = all.filter { $0.here && $0.url.deletingLastPathComponent().path == ShotLibrary.home.path }
        add("File Into Month Folders…", !top.isEmpty) { [weak self] in self?.fileByMonth() }
        m.addItem(.separator())
        let cloud = all.filter(\.cloudOnly)
        add(cloud.isEmpty ? "Download from the Cloud" : "Download \(cloud.count) from the Cloud", !cloud.isEmpty && lib.downloading == 0) { [weak self] in
            guard let self else { return }
            self.lib.download(self.lib.shots)
        }
        let old = all.filter { $0.old && ($0.here || $0.loose) && !$0.cloudOnly }
        add(old.isEmpty ? "Move Older Than 3 Months to Trash…" : "Move \(old.count) Older Than 3 Months to Trash…", !old.isEmpty) { [weak self] in self?.trashOld() }
        organize.menu = m
    }

    private func gather() {
        let loose = lib.shots.filter(\.loose)
        guard !loose.isEmpty else { return }
        CareSheet.confirm(window, title: "Move \(loose.count) screenshot\(loose.count == 1 ? "" : "s") into Screenshots?",
                          text: "From \(Set(loose.map(\.place)).sorted().joined(separator: ", ")). Undo puts them back.",
                          lines: loose.map { "\($0.name)  —  \($0.place)" }, button: "Move Here", destructive: false) { [weak self] in
            self?.moveIn(loose, to: ShotLibrary.home, what: "Gathered")
        }
    }

    func moveIn(_ list: [Capture], to folder: URL, what: String) {
        let r = lib.move(list, into: folder)
        if !r.moved.isEmpty {
            UndoHistory.shared.record(.transfer(.move, r.moved))
            ToastCenter.shared.show("\(what) \(r.moved.count) screenshot\(r.moved.count == 1 ? "" : "s")" + (r.failed.isEmpty ? "" : " · couldn’t move \(r.failed.count)"),
                                    style: r.failed.isEmpty ? .success : .attention, symbol: "camera.viewfinder", action: ("Undo", { UndoHistory.shared.undo() }))
        }
        lib.forgetElsewhere()
        pane?.reload()
    }

    private func fileByMonth() {
        let top = lib.shots.filter { $0.here && $0.url.deletingLastPathComponent().path == ShotLibrary.home.path }
        guard !top.isEmpty else { return }
        let byMonth = Dictionary(grouping: top) { Screenshots.monthFolder($0.date) }
        CareSheet.confirm(window, title: "File \(top.count) screenshot\(top.count == 1 ? "" : "s") into month folders?",
                          text: "Each goes into a folder for the month it was taken, like 2026-12. They still all show here.",
                          lines: byMonth.keys.sorted(by: >).map { "\($0) — \(byMonth[$0]!.count)" }, button: "File Them", destructive: false) { [weak self] in
            guard let self else { return }
            var moved: [(URL, URL)] = []
            for (month, list) in byMonth { moved += self.lib.move(list, into: ShotLibrary.home.appendingPathComponent(month, isDirectory: true)).moved }
            if !moved.isEmpty {
                UndoHistory.shared.record(.transfer(.move, moved))
                ToastCenter.shared.show("Filed \(moved.count) screenshots into \(byMonth.count) month folder\(byMonth.count == 1 ? "" : "s")", style: .success,
                                        symbol: "folder", action: ("Undo", { UndoHistory.shared.undo() }))
            }
            self.pane?.reload()
        }
    }

    private func trashOld() {
        let old = lib.shots.filter { $0.old && ($0.here || $0.loose) && !$0.cloudOnly }
        guard !old.isEmpty else { return }
        CareSheet.confirm(window, title: "Move \(old.count) screenshot\(old.count == 1 ? "" : "s") older than 3 months to the Trash?",
                          text: "\(old.reduce(Int64(0)) { $0 + $1.bytes }.bytesText) from this folder and the places screenshots pile up. Undo brings them back.",
                          lines: old.map { "\($0.name)  —  \($0.place)" }, button: "Move to Trash") { [weak self] in self?.trash(old) }
    }

    func trash(_ list: [Capture]) {
        let r = FileOps.trash(list.map(\.url))
        let undoable = r.moved.compactMap { p in p.trashed.map { (original: p.original, trashed: $0) } }
        if !undoable.isEmpty { UndoHistory.shared.record(.trash(undoable)) }
        let n = r.moved.count
        if n > 0 || r.failed.isEmpty {
            ToastCenter.shared.show("Moved \(n) screenshot\(n == 1 ? "" : "s") to the Trash" + (r.failed.isEmpty ? "" : " · couldn’t move \(r.failed.count)"),
                                    style: r.failed.isEmpty ? .info : .attention, symbol: "trash.fill", action: ("Undo", { UndoHistory.shared.undo() }))
        } else if let f = r.failed.first { ToastCenter.shared.show(f.error.localizedDescription, style: .attention) }
        lib.forgetElsewhere()
        pane?.reload()
    }

    /// Names screenshots after their biggest line of text, date first: 2026-12-06 Mac Care Clean.png.
    func nameFromText(_ list: [Capture]) {
        let fm = FileManager.default
        var moved: [(URL, URL)] = []
        for s in list {
            guard let t = s.title else { continue }
            let named = s.url.deletingLastPathComponent().appendingPathComponent(ShotNaming.fileName(title: t, date: s.date, ext: s.url.pathExtension))
            if named.path == s.path { continue }
            let dest = VFS.uniqueName(for: named)
            if (try? fm.moveItem(at: s.url, to: dest)) != nil { moved.append((s.url, dest)) }
        }
        guard !moved.isEmpty else { ToastCenter.shared.show("No titles found in the text of those screenshots", style: .attention); return }
        lib.carryText(moved)
        UndoHistory.shared.record(.transfer(.move, moved))
        ToastCenter.shared.show(moved.count == 1 ? "Renamed to “\(moved[0].1.lastPathComponent)”" : "Renamed \(moved.count) screenshots from their text",
                                style: .success, symbol: "character.cursor.ibeam", action: ("Undo", { UndoHistory.shared.undo() }))
        lib.forgetElsewhere()
        pane?.reload(select: moved.map(\.1))
    }

    // MARK: Selection and actions

    func selectedShots() -> [Capture] { canvas.order.filter { canvas.selection.contains($0.path) } }

    func selectedNodes() -> [FileNode] {
        selectedShots().compactMap { s in DirectoryLoader.item(at: s.url).map { FileNode($0, parent: nil) } }
    }

    func selectionChanged() { pane?.selectionDidChange() }

    func open(_ list: [Capture]) {
        for s in list { NSWorkspace.shared.open(s.url) }
        if !list.isEmpty { Haptics.shared.snap() }
    }

    func reveal(_ s: Capture) {
        if s.url.deletingLastPathComponent().path == ShotLibrary.home.path { pane?.hideGalleryHere(select: s.url) }
        else { pane?.navigate(to: s.url.deletingLastPathComponent(), select: [s.url]) }
    }

    func menu(for list: [Capture]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        func add(_ title: String, _ enabled: Bool = true, _ run: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, run: run)
            i.isEnabled = enabled
            m.addItem(i)
        }
        let one = list.count == 1 ? list[0] : nil
        add(list.count > 1 ? "Open \(list.count)" : "Open") { [weak self] in self?.open(list) }
        m.addItem(.separator())
        if let one, !one.cloudOnly, !one.video {
            add("Copy Image") {
                NSPasteboard.general.clearContents()
                if let img = NSImage(contentsOf: one.url) { NSPasteboard.general.writeObjects([img]) }
            }
        }
        let texts = list.compactMap(\.text).filter { !$0.isEmpty }
        add(texts.isEmpty ? "Copy Text" : (list.count > 1 ? "Copy Text of \(texts.count)" : "Copy Text"), !texts.isEmpty) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(texts.joined(separator: "\n\n"), forType: .string)
            ToastCenter.shared.show("Copied the text", symbol: "doc.on.doc")
        }
        let titled = list.filter { $0.title != nil }
        add(titled.count > 1 ? "Name \(titled.count) from Their Text" : "Name from Its Text" + (one?.title.map { ": “\($0)”" } ?? ""), !titled.isEmpty) { [weak self] in
            self?.nameFromText(titled)
        }
        m.addItem(.separator())
        let away = list.filter { !$0.here }
        if !away.isEmpty {
            add(away.count > 1 ? "Move \(away.count) into Screenshots" : "Move into Screenshots") { [weak self] in self?.moveIn(away, to: ShotLibrary.home, what: "Moved") }
        }
        let cloud = list.filter(\.cloudOnly)
        if !cloud.isEmpty { add(cloud.count > 1 ? "Download \(cloud.count)" : "Download") { [weak self] in self?.lib.download(cloud) } }
        if let one {
            add("Show in Folder") { [weak self] in self?.reveal(one) }
            add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([one.url]) }
        }
        m.addItem(.separator())
        add("Move to Trash") { [weak self] in self?.pane?.moveSelectionToTrash() }
        return m
    }

    @objc func showFiles() { pane?.hideGalleryHere() }
    @objc private func groupChanged() { group = ["date", "place", "app"][max(0, groupPopup.indexOfSelectedItem)] }
    @objc private func searchChanged() {
        defer { floatingSearch?.update() }
        query = search.stringValue.trimmingCharacters(in: .whitespaces)
        apply()
        canvas.scroll(.zero)
    }

    func controlTextDidEndEditing(_ obj: Notification) {}

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.moveDown(_:)) || sel == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(canvas)
            if canvas.selection.isEmpty, let first = canvas.order.first { canvas.select([first.path]) }
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            search.stringValue = ""
            searchChanged()
            window?.makeFirstResponder(canvas)
            return true
        }
        return false
    }

    func passKey(_ e: NSEvent) -> Bool { pane?.handleKey(e) ?? false }

    func startTyping(_ e: NSEvent) {
        floatingSearch?.open(typing: e.characters)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, pad = Theme.s(20)
        titleLabel.frame = NSRect(x: pad, y: Theme.s(12), width: min(300, w - 2 * pad), height: Theme.s(28))
        statsLabel.frame = NSRect(x: pad, y: Theme.s(42), width: max(0, w - 2 * pad - Theme.s(380)), height: Theme.s(16))
        var x = w - pad
        filesButton.frame = NSRect(x: x - Theme.s(24), y: Theme.s(16), width: Theme.s(24), height: Theme.s(24)); x -= Theme.s(32)
        organize.sizeToFit()
        let ow = max(organize.frame.width, Theme.s(96))
        organize.frame = NSRect(x: x - ow, y: Theme.s(16), width: ow, height: Theme.s(24)); x -= ow + Theme.s(8)
        groupPopup.sizeToFit()
        groupPopup.frame = NSRect(x: x - groupPopup.frame.width, y: Theme.s(16), width: groupPopup.frame.width, height: Theme.s(24)); x -= groupPopup.frame.width + Theme.s(10)
        let sw: CGFloat = 0
        search.frame = NSRect(x: x - sw, y: Theme.s(16), width: sw, height: Theme.s(24))
        var y = Theme.s(66)
        chips.frame = NSRect(x: pad, y: y, width: w - 2 * pad, height: Theme.s(26)); y += Theme.s(36)
        if !banner.isHidden { banner.frame = NSRect(x: pad, y: y, width: w - 2 * pad, height: Theme.s(40)); y += Theme.s(48) }
        scroll.frame = NSRect(x: 0, y: y, width: w, height: max(0, bounds.height - y))
        canvas.relayout(width: scroll.contentSize.width)
    }

    override func draw(_ dirtyRect: NSRect) {}
}

// MARK: - The grid

final class ShotCanvas: NSView, NSDraggingSource {
    struct Section { var title: String; var items: [Capture] }

    weak var gallery: ShotGalleryView?
    private var sections: [Section] = []
    private(set) var tiles: [(Capture, NSRect)] = []
    private var headers: [(Section, NSRect)] = []
    private var query = ""
    private var failed = Set<String>()
    var order: [Capture] { tiles.map(\.0) }
    var selection: Set<String> = [] { didSet { if selection != oldValue { needsDisplay = true } } }
    private var anchor: String?
    private var hover: String? { didSet { if hover != oldValue { needsDisplay = true } } }
    private var downPoint: NSPoint?
    private var downShot: Capture?
    private static var icons: [String: NSImage] = [:]

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(sections: [Section], query: String) {
        self.sections = sections
        self.query = query
        let present = Set(sections.flatMap(\.items).map(\.path))
        selection = selection.filter { present.contains($0) }
        relayout(width: enclosingScrollView?.contentSize.width ?? bounds.width)
        needsDisplay = true
    }

    private var thumbH: CGFloat { Theme.s(124) }
    private var captionH: CGFloat { Theme.s(40) }

    func relayout(width: CGFloat) {
        guard width > 0 else { return }
        let pad = Theme.s(20), gap = Theme.s(14)
        let want = Theme.s(196)
        let cols = max(1, Int((width - 2 * pad + gap) / (want + gap)))
        let tw = (width - 2 * pad - gap * CGFloat(cols - 1)) / CGFloat(cols)
        var y = Theme.s(4)
        tiles = []
        headers = []
        for s in sections {
            headers.append((s, NSRect(x: pad, y: y, width: width - 2 * pad, height: Theme.s(24))))
            y += Theme.s(32)
            for (i, shot) in s.items.enumerated() {
                let c = i % cols, r = i / cols
                tiles.append((shot, NSRect(x: pad + CGFloat(c) * (tw + gap), y: y + CGFloat(r) * (thumbH + captionH + gap), width: tw, height: thumbH + captionH)))
            }
            let rows = (s.items.count + cols - 1) / cols
            y += CGFloat(rows) * (thumbH + captionH + gap) + Theme.s(12)
        }
        let h = max(y + Theme.s(20), enclosingScrollView?.contentSize.height ?? 0)
        if frame.size != NSSize(width: width, height: h) { setFrameSize(NSSize(width: width, height: h)) }
        needsDisplay = true
    }

    private static let timeFormat: DateFormatter = { let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f }()
    private static let dayFormat: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMdjmm"); return f }()
    private static let yearFormat: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("yMMMd"); return f }()

    private func when(_ s: Capture) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(s.date) || cal.isDateInYesterday(s.date) { return Self.timeFormat.string(from: s.date) }
        if cal.isDate(s.date, equalTo: Date(), toGranularity: .year) { return Self.dayFormat.string(from: s.date) }
        return Self.yearFormat.string(from: s.date)
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        if tiles.isEmpty {
            let msg = gallery?.lib.loaded == false ? "Looking for screenshots…" : (gallery?.query.isEmpty == false ? "No screenshots match." : "No screenshots yet. Press ⇧⌘4 to take one.")
            let s = NSAttributedString(string: msg, attributes: [.font: Theme.font(13), .foregroundColor: t.dimText])
            s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: Theme.s(60)))
            return
        }
        for (s, r) in headers where r.intersects(dirtyRect) {
            let title = NSMutableAttributedString(string: s.title, attributes: [.font: Theme.font(14, .semibold), .foregroundColor: t.text])
            title.append(NSAttributedString(string: "   \(s.items.count)", attributes: [.font: Theme.font(12), .foregroundColor: t.dimText]))
            title.draw(at: NSPoint(x: r.minX, y: r.minY + 2))
        }
        let scale = window?.backingScaleFactor ?? 2
        for (s, r) in tiles where r.insetBy(dx: -8, dy: -8).intersects(dirtyRect) {
            let selected = selection.contains(s.path)
            let thumb = NSRect(x: r.minX, y: r.minY, width: r.width, height: thumbH)
            if selected { gradientFill(r.insetBy(dx: -5, dy: -5), radius: Theme.s(12), alpha: 0.32) }
            else if hover == s.path { roundedFill(r.insetBy(dx: -5, dy: -5), t.card, Theme.s(12)) }
            roundedFill(thumb, t.foreground.withAlphaComponent(0.05), Theme.s(8))
            drawImage(s, in: thumb, px: thumb.width * scale)
            if s.video, let play = NSImage.symbol("play.circle.fill", 18)?.tinted(.white) {
                play.draw(in: NSRect(x: thumb.minX + 8, y: thumb.maxY - 26, width: 18, height: 18), from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
            }
            let line1 = s.app.map { "\($0) · \(when(s))" } ?? when(s)
            let snippet = gallery?.query.isEmpty == false ? s.text.flatMap { ShotSearch.snippet(gallery!.query, text: $0, width: 48) } : nil
            let line2 = snippet.map { "“\($0)”" } ?? s.title ?? (s.here ? s.name : s.place)
            let p = NSMutableParagraphStyle()
            p.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: line1, attributes: [.font: Theme.font(12, .semibold), .foregroundColor: t.text, .paragraphStyle: p])
                .draw(in: NSRect(x: r.minX + 2, y: thumb.maxY + Theme.s(5), width: r.width - 4, height: Theme.s(16)))
            NSAttributedString(string: line2, attributes: [.font: Theme.font(11), .foregroundColor: snippet != nil ? t.accent : t.dimText, .paragraphStyle: p])
                .draw(in: NSRect(x: r.minX + 2, y: thumb.maxY + Theme.s(21), width: r.width - 4, height: Theme.s(15)))
        }
    }

    private func drawImage(_ s: Capture, in box: NSRect, px: CGFloat) {
        let t = Theme.current
        if s.cloudOnly || failed.contains(s.path) || s.url.pathExtension.lowercased() == "pdf" {
            let symbol = s.cloudOnly ? "icloud.and.arrow.down" : "doc.richtext"
            if let img = NSImage.symbol(symbol, 26)?.tinted(t.dimText) {
                img.draw(in: NSRect(x: box.midX - img.size.width / 2, y: box.midY - img.size.height / 2 - 6, width: img.size.width, height: img.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let label = s.cloudOnly ? "In " + (s.place.components(separatedBy: " › ").first ?? "the cloud") : s.url.pathExtension.uppercased()
            let a = NSAttributedString(string: label, attributes: [.font: Theme.font(10.5, .medium), .foregroundColor: t.dimText])
            a.draw(at: NSPoint(x: box.midX - a.size().width / 2, y: box.midY + 14))
            return
        }
        let path = s.path
        let tileRect = box.insetBy(dx: -6, dy: -6)
        guard let cg = ThumbCache.shared.image(s.url, px: px, video: s.video, { [weak self] img in
            guard let self else { return }
            if img == nil { self.failed.insert(path) }
            self.setNeedsDisplay(tileRect)
        }) else { return }
        let inner = box.insetBy(dx: Theme.s(6), dy: Theme.s(6))
        let k = min(inner.width / CGFloat(cg.width), inner.height / CGFloat(cg.height))
        let size = NSSize(width: CGFloat(cg.width) * k, height: CGFloat(cg.height) * k)
        let r = NSRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: r, xRadius: Theme.s(4), yRadius: Theme.s(4)).addClip()
        NSImage(cgImage: cg, size: size).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        NSGraphicsContext.restoreGraphicsState()
        t.border.setStroke()
        let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.s(4), yRadius: Theme.s(4))
        b.lineWidth = 1
        b.stroke()
    }

    // MARK: Mouse

    private func shot(at p: NSPoint) -> Capture? { tiles.first { $0.1.contains(p) }?.0 }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        let s = shot(at: convert(event.locationInWindow, from: nil))
        hover = s?.path
        toolTip = s.map { [$0.name, $0.place, $0.title].compactMap { $0 }.joined(separator: "\n") }
    }
    override func mouseExited(with event: NSEvent) { hover = nil }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        downShot = nil
        guard let s = shot(at: p) else { select([]); return }
        downShot = s
        if event.clickCount == 2 { gallery?.open([s]); return }
        if event.modifierFlags.contains(.command) {
            if selection.contains(s.path) { selection.remove(s.path) } else { selection.insert(s.path) }
            anchor = s.path
            gallery?.selectionChanged()
        } else if event.modifierFlags.contains(.shift), let a = anchor, let i = order.firstIndex(where: { $0.path == a }), let j = order.firstIndex(where: { $0.path == s.path }) {
            selection = Set(order[min(i, j)...max(i, j)].map(\.path))
            gallery?.selectionChanged()
        } else if !selection.contains(s.path) {
            select([s.path])
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let s = downShot, event.clickCount == 1, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift),
           selection.count > 1, selection.contains(s.path) { select([s.path]) }
        downShot = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint, let s = downShot else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        downShot = nil
        let picked = order.filter { selection.contains($0.path) }
        let items = (picked.isEmpty ? [s] : picked).map { shot -> NSDraggingItem in
            let it = NSDraggingItem(pasteboardWriter: shot.url as NSURL)
            let r = tiles.first { $0.0 === shot }?.1 ?? NSRect(origin: p, size: .zero)
            let img = NSWorkspace.shared.icon(forFile: shot.path)
            it.setDraggingFrame(NSRect(x: r.midX - 32, y: r.minY + thumbH / 2 - 32, width: 64, height: 64), contents: img)
            return it
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic, .move, .delete] : [.copy, .link, .generic, .move]
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let s = shot(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !selection.contains(s.path) { select([s.path]) }
        return gallery?.menu(for: order.filter { selection.contains($0.path) })
    }

    func select(_ paths: Set<String>, scroll: Bool = false) {
        selection = paths
        anchor = paths.first
        if scroll, let p = paths.first, let r = tiles.first(where: { $0.0.path == p })?.1 { scrollToVisible(r.insetBy(dx: 0, dy: -Theme.s(30))) }
        gallery?.selectionChanged()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        let cur = selection.count == 1 ? tiles.firstIndex { selection.contains($0.0.path) } : nil
        func move(to i: Int?) {
            guard let i, tiles.indices.contains(i) else { return }
            if flags.contains(.shift) { selection.insert(tiles[i].0.path); gallery?.selectionChanged() } else { select([tiles[i].0.path]) }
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
            if flags.contains(.command) { gallery?.open(order.filter { selection.contains($0.path) }); return }
            move(to: vertical(true)); return
        case 36, 76:
            gallery?.open(order.filter { selection.contains($0.path) }); return
        case 53:
            if gallery?.query.isEmpty == false { gallery?.search.stringValue = ""; gallery?.search.sendAction(gallery?.search.action, to: gallery?.search.target); return }
            if gallery?.filter != "all" { gallery?.filter = "all"; return }
        default: break
        }
        if flags.isEmpty || flags == .shift, let c = event.characters, let ch = c.unicodeScalars.first,
           CharacterSet.alphanumerics.contains(ch) { gallery?.startTyping(event); return }
        if gallery?.passKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard window?.firstResponder === self, flags == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "f": gallery?.floatingSearch?.open(); return true
        case "a": select(Set(order.map(\.path))); return true
        case "o": gallery?.open(order.filter { selection.contains($0.path) }); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

// MARK: - In a pane

extension PaneController {
    var shownShots: ShotGalleryView? {
        guard let g = shotGallery, view.content === g else { return nil }
        return g
    }
}

extension AppDelegate {
    /// Puts Screenshots in the sidebar's Favorites once (before the Trash), making the folder if needed.
    static func addScreenshotsToSidebar() {
        let key = "sidebarHasScreenshots"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let path = ShotLibrary.home.path
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        SidebarStore.shared.update { cfg in
            guard !cfg.categories.contains(where: { $0.entries.contains { $0.path == path } }),
                  let c = cfg.categories.first(where: { $0.name == "Favorites" }) ?? cfg.categories.first else { return }
            cfg.addEntries([path], to: c.id, at: c.entries.firstIndex { $0.path.hasSuffix("/.Trash") })
        }
    }
}
