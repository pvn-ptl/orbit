import AppKit
import AVFoundation
import AVKit
import ImageIO
import OrbitCore

// Photo Desk: cull and import from a card, a camera or a folder.
// Grid by shooting day → loupe → compare; P/X/U, 0–5 stars; focus check, bursts, RAW+JPEG as one shot,
// "already imported" detection, and an import with folder/name templates, backup copy, verification and XMP ratings.

// MARK: Model

final class PhotoLibrary {
    let source: PhotoSource
    private(set) var shots: [Shot] = []
    /// Each shot's mark key, made once.
    private var keys: [String] = []
    private(set) var totalBytes: Int64 = 0, pairCount = 0, videoCount = 0
    /// The middle focus score of each shooting day, for the inspector's meter.
    private(set) var dayMedian: [Date: Double] = [:]
    let marks: CullStore
    static let ledger = ImportLedger(file: StateStore.directory.appendingPathComponent("Photo Desk/imports.json"))
    private(set) var imported = Set<String>()
    private(set) var soft = Set<String>()
    var onProgress: ((String, Double) -> Void)?

    init(source: PhotoSource) {
        self.source = source
        marks = CullStore.forSource(id: source.id, in: StateStore.directory.appendingPathComponent("Photo Desk/Marks", isDirectory: true))
    }

    /// Reads the card: lists files, pairs them into shots, reads capture data, finds bursts.
    func load(_ done: @escaping () -> Void) {
        let roots = source.mediaRoots
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t0 = CACurrentMediaTime()
            var files: [(path: String, size: Int64, modified: Date)] = []
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            for r in roots {
                guard let e = FileManager.default.enumerator(at: r, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let u as URL in e {
                    let ext = u.pathExtension.lowercased()
                    guard PhotoTypes.kind(ext) != nil || PhotoTypes.sidecar.contains(ext) else { continue }
                    let v = try? u.resourceValues(forKeys: Set(keys))
                    guard v?.isRegularFile == true else { continue }
                    files.append((u.path, Int64(v?.fileSize ?? 0), v?.contentModificationDate ?? Date()))
                }
                DispatchQueue.main.async { self?.onProgress?("Found \(files.count) files…", 0.05) }
            }
            Perf.log(String(format: "desk: listed %d files in %.0f ms", files.count, (CACurrentMediaTime() - t0) * 1000))
            var shots = ShotGrouper.group(files)
            let n = shots.count
            // Capture data (and focus scores) remembered from last time are used as they are; only new or changed files are read.
            var mtime: [String: Date] = [:]
            for f in files { mtime[f.path] = f.modified }
            let stamps = shots.map { s in "\(s.totalSize)|\(Int(s.files.compactMap { mtime[$0.path]?.timeIntervalSince1970 }.max() ?? 0))" }
            let known = ShotInfoCache.shared.lookup(shots.map(\.id))
            var todo: [Int] = []
            for i in 0..<n {
                if let k = known[shots[i].id], k.stamp == stamps[i] { k.apply(to: &shots[i]) } else { todo.append(i) }
            }
            let lock = NSLock()
            var doneCount = 0
            DispatchQueue.concurrentPerform(iterations: todo.count) { k in
                let i = todo[k]
                let info = PhotoLibrary.capture(shots[i])
                lock.lock()
                if let d = info.date { shots[i].date = d }
                shots[i].camera = info.camera
                shots[i].lens = info.lens
                shots[i].latitude = info.lat
                shots[i].longitude = info.lon
                doneCount += 1
                let c = doneCount
                lock.unlock()
                if c % 40 == 0 { DispatchQueue.main.async { self?.onProgress?("Reading \(c) of \(todo.count) new shots…", 0.05 + 0.95 * Double(c) / Double(max(1, todo.count))) } }
            }
            ShotInfoCache.shared.store(todo.map { (shots[$0], stamps[$0]) })
            Perf.log(String(format: "desk: read capture data for %d shots, %.0f ms total", n, (CACurrentMediaTime() - t0) * 1000))
            shots.sort { $0.date < $1.date }
            ShotGrouper.markBursts(&shots)
            let imported = Set(shots.filter { PhotoLibrary.ledger.wasImported($0) }.map(\.id))
            let markKeys = shots.map(CullStore.key)
            DispatchQueue.main.async {
                guard let self else { return }
                self.shots = shots
                self.keys = markKeys
                self.totalBytes = shots.reduce(0) { $0 + $1.totalSize }
                self.pairCount = shots.filter(\.isRawPlusJpeg).count
                self.videoCount = shots.filter(\.isVideo).count
                self.updateSoft()
                self.imported = imported
                done()
            }
        }
    }

    /// Capture time, camera, lens and position from the file's metadata.
    static func capture(_ s: Shot) -> (date: Date?, camera: String?, lens: String?, lat: Double?, lon: Double?) {
        var props: [CFString: Any]?
        for f in [s.files.first { $0.kind == .raw }, s.display].compactMap({ $0 }) where f.kind != .video {
            if let src = CGImageSourceCreateWithURL(f.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], p[kCGImagePropertyExifDictionary] != nil { props = p; break }
        }
        guard let p = props else { return (nil, nil, nil, nil, nil) }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        var date: Date?
        if let ds = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let off = exif["OffsetTimeOriginal" as CFString] as? String { df.dateFormat += "xxx"; date = df.date(from: ds + off) }
            if date == nil { df.dateFormat = "yyyy:MM:dd HH:mm:ss"; date = df.date(from: ds) }
            if let sub = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String, let v = Double("0." + sub) { date = date?.addingTimeInterval(v) }
        }
        let make = tiff[kCGImagePropertyTIFFMake] as? String, model = tiff[kCGImagePropertyTIFFModel] as? String
        let camera = model.map { m in (make.map { m.hasPrefix($0.components(separatedBy: " ")[0]) } ?? true) ? m : "\(make!) \(m)" }
        var lat: Double?, lon: Double?
        if let g = p[kCGImagePropertyGPSDictionary] as? [CFString: Any], let la = g[kCGImagePropertyGPSLatitude] as? Double, let lo = g[kCGImagePropertyGPSLongitude] as? Double {
            lat = (g[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -la : la
            lon = (g[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lo : lo
        }
        return (date, camera, exif[kCGImagePropertyExifLensModel] as? String, lat, lon)
    }

    func setSharpness(_ i: Int, _ v: Double) {
        guard shots.indices.contains(i) else { return }
        shots[i].sharpness = v
        ShotInfoCache.shared.setSharpness(shots[i].id, v)
    }

    /// Recomputes which shots are soft compared with the rest of their day, and each day's middle score.
    func updateSoft() {
        var out = Set<String>()
        var med: [Date: Double] = [:]
        for d in ShotGrouper.days(shots) {
            let scores = d.indices.map { shots[$0].sharpness }
            let flags = Sharpness.soft(scores)
            for (k, i) in d.indices.enumerated() where flags[k] { out.insert(shots[i].id) }
            let known = scores.compactMap { $0 }.sorted()
            if !known.isEmpty { med[d.day] = known[known.count / 2] }
        }
        soft = out
        dayMedian = med
    }

    func mark(_ i: Int) -> CullMark { marks[key: keys[i]] }
    func setMark(_ i: Int, _ m: CullMark) { marks[key: keys[i]] = m }

    /// Writes marks a moment after the last change, so marking quickly doesn't write the file on every key.
    func saveSoon() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.marks.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }
    private var saveWork: DispatchWorkItem?
    func saveNow() { saveWork?.cancel(); saveWork = nil; marks.save(); ShotInfoCache.shared.save() }
}

/// Thumbnails for the grid, filmstrip and inspector: the embedded camera preview when there is one, so RAW is fast.
/// What's on screen loads first; prefetches (the focus check, the shots around the loupe) wait behind it.
/// Small thumbnails are also kept on disk, so a folder or card opened again draws at once.
final class ThumbCache {
    static let shared = ThumbCache()
    private let cache = NSCache<NSString, CGImage>()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = max(4, ProcessInfo.processInfo.activeProcessorCount - 2)
        q.qualityOfService = .userInitiated
        return q
    }()
    private var waiting: [NSString: [(CGImage?) -> Void]] = [:]
    private var ops: [NSString: Operation] = [:]
    private var loadedSinceIdle = 0

    init() { cache.totalCostLimit = 640 << 20 }

    static func tier(_ px: CGFloat) -> Int { px <= 400 ? 400 : (px <= 900 ? 900 : 1800) }

    /// The image if it's ready; otherwise nil (or a smaller one standing in), and `done` when it is.
    func image(_ u: URL, px: CGFloat, video: Bool = false, _ done: @escaping (CGImage?) -> Void) -> CGImage? {
        let t = Self.tier(px)
        let key = "\(t)|\(u.path)" as NSString
        if let img = cache.object(forKey: key) { return img }
        load(u, t, key, video, .high, done)
        // A smaller tier stands in while the bigger one loads.
        if t > 400 { return cache.object(forKey: "\(t == 1800 ? 900 : 400)|\(u.path)" as NSString) ?? cache.object(forKey: "400|\(u.path)" as NSString) }
        return nil
    }

    /// Loads in the background, behind anything on screen; `done` runs on the main thread (at once if it's cached).
    func prefetch(_ u: URL, px: CGFloat, video: Bool = false, _ done: @escaping (CGImage?) -> Void = { _ in }) {
        let t = Self.tier(px)
        let key = "\(t)|\(u.path)" as NSString
        if let img = cache.object(forKey: key) { done(img); return }
        load(u, t, key, video, .low, done)
    }

    private func load(_ u: URL, _ t: Int, _ key: NSString, _ video: Bool, _ priority: Operation.QueuePriority, _ done: @escaping (CGImage?) -> Void) {
        if waiting[key] != nil {
            waiting[key]!.append(done)
            if priority == .high, let op = ops[key], op.queuePriority != .high { op.queuePriority = .high }
            return
        }
        waiting[key] = [done]
        let op = BlockOperation {
            var img = ThumbDisk.read(u, tier: t)
            if img == nil {
                img = video ? Self.videoFrame(u, px: CGFloat(t)) : PreviewStage.decode(u, maxPixels: CGFloat(t))
                if let img { ThumbDisk.write(img, for: u, tier: t) }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let img { self.cache.setObject(img, forKey: key, cost: img.bytesPerRow * img.height) }
                self.ops[key] = nil
                let cbs = self.waiting.removeValue(forKey: key) ?? []
                cbs.forEach { $0(img) }
                self.loadedSinceIdle += 1
                if self.waiting.isEmpty { Perf.log("thumbs: \(self.loadedSinceIdle) loaded, queue idle"); self.loadedSinceIdle = 0 }
            }
        }
        op.queuePriority = priority
        ops[key] = op
        queue.addOperation(op)
    }

    static func videoFrame(_ u: URL, px: CGFloat) -> CGImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: u))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: px, height: px)
        return try? g.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil)
    }

    /// Focus score of a decoded preview, measured at 384 pixels wide.
    static func sharpness(_ img: CGImage) -> Double {
        let w = 384, h = max(8, Int(384 * CGFloat(img.height) / CGFloat(max(1, img.width))))
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Sharpness.score(px, width: w, height: h)
    }
}

// MARK: Window

final class PhotoDeskWindow: ToolWindowController {
    enum Mode: Int { case grid, loupe, compare }
    enum Filter: Int, CaseIterable { case all, picks, rejects, unmarked, rated, videos, soft, new
        var title: String { ["All", "Picks", "Rejects", "Unmarked", "★ 3+", "Videos", "Soft", "Not Imported"][rawValue] }
    }
    private static var shared: PhotoDeskWindow?
    static var current: PhotoDeskWindow? { shared }

    private(set) var library: PhotoLibrary?
    private(set) var visible: [Int] = []
    private(set) var sections: [(day: Date, items: [Int])] = []
    var selection = Set<Int>()
    var focus: Int? { didSet { focusChanged(from: oldValue) } }
    private(set) var mode: Mode = .grid
    var filter: Filter = .all
    var dayFilter: Date?
    var compareSet: [Int] = []

    let rail = PhotoRail()
    let grid = ShotGrid()
    let gridScroll = NSScrollView()
    let loupe = LoupeView()
    let compare = CompareView()
    let inspector = PhotoInspector()
    private let titleLabel = makeLabel(size: 17, weight: .semibold)
    private let stats = makeLabel(size: 11.5, color: Theme.current.dimText)
    private let status = makeLabel(size: 11, color: Theme.current.dimText)
    private let filterControl = NSSegmentedControl()
    private let modeControl = NSSegmentedControl()
    private let sizeSlider = NSSlider(value: 180, minValue: 110, maxValue: 340, target: nil, action: nil)
    private let advance = NSButton(checkboxWithTitle: "Auto-advance", target: nil, action: nil)
    private lazy var actionsButton = PillButton("Actions", symbol: "wand.and.stars") { [weak self] in self?.showActions() }
    private lazy var globeButton = PillButton("Globe", symbol: "globe.europe.africa.fill") { [weak self] in self?.openGlobe() }
    private let loading = NSView()
    private let loadingLabel = makeLabel(size: 13, weight: .medium)
    private let loadingBar = NSProgressIndicator()
    private var focusPass = 0

    static func show(source: PhotoSource? = nil, folder: URL? = nil) {
        let w = shared ?? PhotoDeskWindow()
        shared = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let s = source ?? folder.map(PhotoSource.folder) { w.open(s) }
        else if w.library == nil, let card = CardWatcher.shared.cards.first { w.open(card) }
    }

    init() {
        super.init(title: "Photo Desk", size: NSSize(width: 1320, height: 840), autosave: "OrbitPhotoDesk")
        window?.minSize = NSSize(width: 980, height: 600)
        rail.desk = self
        grid.desk = self
        loupe.desk = self
        compare.desk = self
        inspector.desk = self
        gridScroll.documentView = grid
        gridScroll.drawsBackground = false
        gridScroll.hasVerticalScroller = true
        gridScroll.orbitScroller()
        gridScroll.autohidesScrollers = true
        filterControl.segmentCount = Filter.allCases.count
        for f in Filter.allCases { filterControl.setLabel(f.title, forSegment: f.rawValue); filterControl.setWidth(0, forSegment: f.rawValue) }
        filterControl.selectedSegment = 0
        filterControl.segmentStyle = .capsule
        filterControl.controlSize = .small
        filterControl.target = self
        filterControl.action = #selector(filterChanged)
        modeControl.segmentCount = 3
        for (i, s) in ["square.grid.3x3.fill", "photo.fill", "rectangle.split.2x1.fill"].enumerated() {
            modeControl.setImage(NSImage.symbol(s, 12, .medium), forSegment: i)
            modeControl.setWidth(34, forSegment: i)
        }
        modeControl.setToolTip("Grid (G)", forSegment: 0)
        modeControl.setToolTip("Loupe (Space)", forSegment: 1)
        modeControl.setToolTip("Compare (C)", forSegment: 2)
        modeControl.selectedSegment = 0
        modeControl.segmentStyle = .capsule
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        sizeSlider.controlSize = .small
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeChanged)
        advance.state = Settings.shared.cullAutoAdvance ? .on : .off
        advance.target = self
        advance.action = #selector(advanceChanged)
        advance.font = Theme.font(11.5)
        advance.toolTip = "Move to the next shot after marking one. Hold ⇧ while marking to stay."
        loupe.isHidden = true
        compare.isHidden = true
        loading.wantsLayer = true
        loadingBar.style = .bar
        loadingBar.isIndeterminate = false
        loadingBar.minValue = 0
        loadingBar.maxValue = 1
        loading.addSubview(loadingLabel)
        loading.addSubview(loadingBar)
        loading.isHidden = true
        loadingLabel.alignment = .center
        status.lineBreakMode = .byTruncatingTail
        for v in [rail, gridScroll, loupe, compare, inspector, titleLabel, stats, status, filterControl, modeControl, sizeSlider, advance,
                  actionsButton, globeButton, loading] as [NSView] { root.addSubview(v) }
        titleLabel.stringValue = "Photo Desk"
        stats.stringValue = "Connect a card or camera, or open a folder."
        NotificationCenter.default.addObserver(self, selector: #selector(sourcesChanged), name: .orbitPhotoSourcesChanged, object: nil)
        rail.reload()
        updateStatus()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func sourcesChanged() {
        rail.reload()
        // The card was removed: keep showing what was read, but say so.
        if let l = library, l.source.kind == .card, !FileManager.default.fileExists(atPath: l.source.root.path) {
            stats.stringValue = "“\(l.source.name)” was removed — reconnect it to import."
        }
    }

    // MARK: Opening

    func open(_ s: PhotoSource) {
        if library?.source.id == s.id, library?.shots.isEmpty == false { return }
        library?.saveNow()
        let lib = PhotoLibrary(source: s)
        library = lib
        if s.kind == .folder {
            var r = Settings.shared.recentPhotoFolders.filter { $0 != s.root.path }
            r.insert(s.root.path, at: 0)
            Settings.shared.recentPhotoFolders = Array(r.prefix(8))
        }
        titleLabel.stringValue = s.name
        stats.stringValue = "Reading…"
        selection = []
        focus = nil
        dayFilter = nil
        showLoading("Reading “\(s.name)”…", 0)
        lib.onProgress = { [weak self] text, f in self?.showLoading(text, f) }
        rail.reload()
        lib.load { [weak self, weak lib] in
            guard let self, let lib, self.library === lib else { return }
            self.loading.isHidden = true
            self.refilter()
            self.focus = self.visible.first
            if let f = self.focus { self.selection = [f] }
            self.rail.reload()
            self.startFocusPass()
            self.window?.makeFirstResponder(self.grid)
        }
    }

    private func showLoading(_ text: String, _ f: Double) {
        loading.isHidden = false
        loadingLabel.stringValue = text
        loadingBar.doubleValue = f
        root.needsLayout = true
    }

    /// Measures focus for every still from its small thumbnail (which the grid then has ready too), in the order they're shown.
    /// Scores are remembered, so this only runs for new shots; it waits behind whatever is on screen.
    private func startFocusPass() {
        guard let lib = library else { return }
        focusPass += 1
        let pass = focusPass
        let order = visible + lib.shots.indices.filter { !Set(visible).contains($0) }
        let todo = order.filter { !lib.shots[$0].isVideo && lib.shots[$0].sharpness == nil }
        guard !todo.isEmpty else { lib.updateSoft(); return }
        let t0 = CACurrentMediaTime()
        var done = 0
        let measure = DispatchQueue(label: "orbit.focus", qos: .utility, attributes: .concurrent)
        for i in todo {
            let s = lib.shots[i]
            ThumbCache.shared.prefetch(s.display.url, px: 400) { [weak self] img in
                guard let self, self.focusPass == pass else { return }
                measure.async {
                    let v = img.map(ThumbCache.sharpness)
                    DispatchQueue.main.async {
                        guard self.focusPass == pass, let lib = self.library, lib.shots.indices.contains(i), lib.shots[i].id == s.id else { return }
                        if let v { lib.setSharpness(i, v) }
                        done += 1
                        if done % 25 == 0 || done == todo.count {
                            lib.updateSoft()
                            self.grid.needsDisplay = true
                            self.updateStatus(checking: done < todo.count ? Double(done) / Double(todo.count) : nil)
                            if done == todo.count {
                                self.inspector.update()
                                ShotInfoCache.shared.save()
                                Perf.log(String(format: "desk: focus pass over %d stills, %.0f ms", todo.count, (CACurrentMediaTime() - t0) * 1000))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Filtering

    @objc private func filterChanged() { filter = Filter(rawValue: filterControl.selectedSegment) ?? .all; refilter() }
    @objc private func modeChanged() { setMode(Mode(rawValue: modeControl.selectedSegment) ?? .grid) }
    @objc private func sizeChanged() { grid.cell = CGFloat(sizeSlider.doubleValue); grid.relayout() }
    @objc private func advanceChanged() { Settings.shared.cullAutoAdvance = advance.state == .on }

    func passes(_ i: Int) -> Bool {
        guard let lib = library else { return false }
        let s = lib.shots[i], m = lib.mark(i)
        if let d = dayFilter, !Calendar.current.isDate(s.date, inSameDayAs: d) { return false }
        switch filter {
        case .all: return true
        case .picks: return m.flag > 0
        case .rejects: return m.flag < 0
        case .unmarked: return m.flag == 0 && m.rating == 0
        case .rated: return m.rating >= 3
        case .videos: return s.isVideo
        case .soft: return lib.soft.contains(s.id)
        case .new: return !lib.imported.contains(s.id)
        }
    }

    func refilter(keepFocus: Bool = true) {
        guard let lib = library else { visible = []; sections = []; grid.relayout(); return }
        let days = ShotGrouper.days(lib.shots).reversed()
        sections = days.map { d in (d.day, d.indices.filter(passes)) }.filter { !$0.items.isEmpty }
        visible = sections.flatMap(\.items)
        let shown = Set(visible)
        selection = selection.filter { shown.contains($0) }
        if keepFocus, let f = focus, !shown.contains(f) { focus = visible.first }
        grid.relayout()
        rail.needsDisplay = true
        updateStatus()
        loupe.update()
    }

    // MARK: Modes

    func setMode(_ m: Mode) {
        if m == .compare {
            let sel = visible.filter { selection.contains($0) }
            compareSet = Array((sel.count >= 2 ? sel : [focus].compactMap { $0 } + visible.drop { $0 != focus }.dropFirst().prefix(1)).prefix(4))
            if compareSet.count < 2 { NSSound.beep(); modeControl.selectedSegment = mode.rawValue; return }
        }
        mode = m
        modeControl.selectedSegment = m.rawValue
        gridScroll.isHidden = m != .grid
        loupe.isHidden = m != .loupe
        compare.isHidden = m != .compare
        switch m {
        case .grid: window?.makeFirstResponder(grid); if let f = focus { grid.reveal(f) }
        case .loupe: loupe.update(); window?.makeFirstResponder(loupe)
        case .compare: compare.update(); window?.makeFirstResponder(compare)
        }
        Anim.fade(m == .grid ? gridScroll : (m == .loupe ? loupe : compare))
        root.needsLayout = true
    }

    private func focusChanged(from old: Int?) {
        grid.refreshMarks()
        if mode == .loupe { loupe.update(); prefetchAround() }
        inspector.update()
        updateStatus()
    }

    /// The next shots in the loupe, decoded ahead so stepping through them is instant.
    private func prefetchAround() {
        guard let lib = library, let f = focus, let pos = visible.firstIndex(of: f) else { return }
        let px = max(loupe.bounds.width, loupe.bounds.height) * (window?.backingScaleFactor ?? 2)
        for d in [1, 2, -1] where visible.indices.contains(pos + d) {
            let s = lib.shots[visible[pos + d]]
            if !s.isVideo { ThumbCache.shared.prefetch(s.display.url, px: px) }
        }
    }

    // MARK: Marking

    /// The shots a mark applies to: the selection when the focused shot is part of it, else the focused shot.
    private var targets: [Int] {
        if mode == .compare, let f = focus { return [f] }
        guard let f = focus else { return [] }
        return selection.contains(f) && selection.count > 1 ? visible.filter { selection.contains($0) } : [f]
    }

    func apply(_ change: (inout CullMark) -> Void, advance stay: Bool = false) {
        guard let lib = library else { return }
        let ts = targets
        guard !ts.isEmpty else { return }
        for i in ts { var m = lib.mark(i); change(&m); lib.setMark(i, m) }
        lib.saveSoon()
        Haptics.shared.snap()
        grid.refreshMarks(ts)
        if ts.count == 1, Settings.shared.cullAutoAdvance != stay, mode != .compare { move(1) }
        if !passes(ts[0]) { refilter() }
        loupe.needsDisplay = true
        compare.refreshBadges()
        inspector.update()
        updateStatus()
    }

    func move(_ d: Int, extend: Bool = false) {
        guard !visible.isEmpty else { return }
        let cur = focus.flatMap { visible.firstIndex(of: $0) } ?? -1
        let n = max(0, min(visible.count - 1, cur + d))
        let i = visible[n]
        if extend { selection.insert(i) } else { selection = [i] }
        focus = i
        grid.reveal(i)
        Haptics.shared.hover()
    }

    /// Keys shared by the grid, loupe and compare views. Returns false for keys it doesn't handle.
    func handleKey(_ e: NSEvent) -> Bool {
        let shift = e.modifierFlags.contains(.shift), cmd = e.modifierFlags.contains(.command)
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if cmd {
            switch ch {
            case "a": selection = Set(visible); grid.needsDisplay = true; updateStatus(); return true
            case "d": selection = Set([focus].compactMap { $0 }); grid.refreshMarks(); updateStatus(); return true
            case "o": chooseFolder(); return true
            default: return false
            }
        }
        switch e.keyCode {
        case 123: move(-1, extend: shift); return true
        case 124: move(1, extend: shift); return true
        case 125: if mode == .grid { move(grid.columns, extend: shift) } else { move(1) }; return true
        case 126: if mode == .grid { move(-grid.columns, extend: shift) } else { move(-1) }; return true
        case 49, 36: setMode(mode == .loupe ? .grid : .loupe); return true
        case 53: if mode != .grid { setMode(.grid) } else { selection = Set([focus].compactMap { $0 }); grid.refreshMarks() }; return true
        case 51, 117: apply({ $0.flag = -1 }, advance: shift); return true
        default: break
        }
        switch ch {
        case "p": apply({ $0.flag = $0.flag == 1 ? 0 : 1 }, advance: shift)
        case "x": apply({ $0.flag = $0.flag == -1 ? 0 : -1 }, advance: shift)
        case "u": apply({ $0.flag = 0 }, advance: shift)
        case "0", "1", "2", "3", "4", "5": let r = Int(ch)!; apply({ $0.rating = $0.rating == r ? 0 : r }, advance: shift)
        case "!", ")", "@", "#", "$", "%": let map: [String: Int] = [")": 0, "!": 1, "@": 2, "#": 3, "$": 4, "%": 5]; let r = map[ch]!; apply({ $0.rating = r }, advance: true)
        case "g": setMode(.grid)
        case "e": setMode(.loupe)
        case "c": setMode(.compare)
        case "z": if mode != .loupe { setMode(.loupe) }; loupe.toggleZoom()
        case "b": pickBestOfBurst(only: focus)
        default: return false
        }
        return true
    }

    // MARK: Actions

    private func showActions() {
        let m = NSMenu()
        func add(_ t: String, _ run: @escaping () -> Void) { m.addItem(ClosureMenuItem(title: t, run: run)) }
        add("Pick the Sharpest Frame of Each Burst") { [weak self] in self?.pickBestOfBurst(only: nil) }
        add("Reject Soft Shots") { [weak self] in self?.rejectSoft() }
        m.addItem(.separator())
        add("Select This Burst") { [weak self] in self?.selectBurst() }
        add("Select This Day") { [weak self] in self?.selectDay() }
        m.addItem(.separator())
        add("Show in Orbit") { [weak self] in self.map { AppDelegate.shared?.reveal($0.targetURLs) } }
        add("Open in Default App") { [weak self] in self?.targetURLs.forEach { NSWorkspace.shared.open($0) } }
        add("Open Folder…") { [weak self] in self?.chooseFolder() }
        m.addItem(.separator())
        add("Clear All Marks…") { [weak self] in self?.clearMarks() }
        m.popUp(positioning: nil, at: NSPoint(x: actionsButton.frame.minX, y: actionsButton.frame.maxY + 4), in: root)
    }

    var targetURLs: [URL] { guard let lib = library else { return [] }; return targets.flatMap { lib.shots[$0].files.map(\.url) } }

    func pickBestOfBurst(only: Int?) {
        guard let lib = library else { return }
        var groups: [Int: [Int]] = [:]
        for (i, s) in lib.shots.enumerated() { if let b = s.burst { groups[b, default: []].append(i) } }
        if let o = only { guard let b = lib.shots[o].burst else { NSSound.beep(); return }; groups = [b: groups[b] ?? []] }
        var picked = 0
        for (_, members) in groups {
            guard let best = members.max(by: { (lib.shots[$0].sharpness ?? 0) < (lib.shots[$1].sharpness ?? 0) }), lib.shots[best].sharpness != nil else { continue }
            var m = lib.mark(best)
            if m.flag != 1 { m.flag = 1; lib.setMark(best, m); picked += 1 }
        }
        lib.marks.save()
        refilter()
        inspector.update()
        ToastCenter.shared.show(picked == 0 ? "No bursts with focus data yet" : "Picked the sharpest frame in \(picked) burst\(picked == 1 ? "" : "s")", symbol: "wand.and.stars")
    }

    private func rejectSoft() {
        guard let lib = library else { return }
        var n = 0
        for (i, s) in lib.shots.enumerated() where lib.soft.contains(s.id) && lib.mark(i).flag == 0 {
            var m = lib.mark(i); m.flag = -1; lib.setMark(i, m); n += 1
        }
        lib.marks.save()
        refilter()
        ToastCenter.shared.show("Rejected \(n) soft shot\(n == 1 ? "" : "s")", symbol: "eye.trianglebadge.exclamationmark")
    }

    private func selectBurst() {
        guard let lib = library, let f = focus, let b = lib.shots[f].burst else { NSSound.beep(); return }
        selection = Set(visible.filter { lib.shots[$0].burst == b })
        grid.needsDisplay = true
        updateStatus()
    }

    private func selectDay() {
        guard let lib = library, let f = focus else { return }
        selection = Set(visible.filter { Calendar.current.isDate(lib.shots[$0].date, inSameDayAs: lib.shots[f].date) })
        grid.needsDisplay = true
        updateStatus()
    }

    private func clearMarks() {
        guard let lib = library, let w = window else { return }
        let a = NSAlert()
        a.messageText = "Clear every pick, reject and rating for “\(lib.source.name)”?"
        a.addButton(withTitle: "Clear")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: w) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            for i in lib.shots.indices { lib.setMark(i, CullMark()) }
            lib.marks.save()
            self?.refilter()
        }
    }

    func chooseFolder() {
        guard let w = window else { return }
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = false
        o.message = "Choose a folder of photos to cull"
        o.beginSheetModal(for: w) { [weak self] r in if r == .OK, let u = o.url { self?.open(.folder(u)) } }
    }

    private func openGlobe() {
        guard let lib = library else { PhotoGlobeWindow.show(folder: nil); return }
        let pins = lib.shots.compactMap { s -> GlobePhoto? in
            guard let la = s.latitude, let lo = s.longitude else { return nil }
            return GlobePhoto(url: s.display.url, lat: la, lon: lo, date: s.date)
        }
        if pins.isEmpty { ToastCenter.shared.show("None of these shots has a location", symbol: "location.slash") }
        PhotoGlobeWindow.show(photos: pins, title: lib.source.name)
    }

    // MARK: Import

    /// The shots the Import button would bring in.
    func importCandidates() -> [(Shot, CullMark)] {
        guard let lib = library else { return [] }
        let which = Settings.shared.importWhich
        return lib.shots.indices.compactMap { i in
            let m = lib.mark(i)
            switch which {
            case "picks": return m.flag > 0 ? (lib.shots[i], m) : nil
            case "selected": return selection.contains(i) ? (lib.shots[i], m) : nil
            case "all": return (lib.shots[i], m)
            default: return m.flag < 0 ? nil : (lib.shots[i], m)
            }
        }
    }

    func runImport(event: String) {
        guard let lib = library else { return }
        let opts = ImportOptions.current(event: event, eject: lib.source.kind == .card ? lib.source.root : nil)
        let plan = ImportPlan.make(importCandidates(), options: opts, ledger: PhotoLibrary.ledger)
        guard !plan.items.isEmpty else {
            ToastCenter.shared.show(plan.skipped > 0 ? "Everything here was already imported" : "Nothing to import — pick some shots first", symbol: "tray")
            return
        }
        let job = ImportJob(plan: plan, options: opts, ledger: PhotoLibrary.ledger, sourceName: lib.source.name)
        job.onFinish = { [weak self] urls in
            guard let self else { return }
            Haptics.shared.completed()
            let folder = urls.first?.deletingLastPathComponent()
            let text = "Imported \(job.doneItems) shot\(job.doneItems == 1 ? "" : "s")" + (plan.skipped > 0 ? " · skipped \(plan.skipped) already imported" : "")
            self.inspector.importFinished(text, folder: folder)
            ToastCenter.shared.show(text, style: .success, symbol: "checkmark.circle.fill",
                                    action: folder.map { f in ("Show", { AppDelegate.shared?.reveal([f]) }) })
            let ids = Set(plan.items.map(\.shot.id))
            lib.markImported(ids)
            self.grid.needsDisplay = true
            self.updateStatus()
        }
        job.start()
        inspector.importStarted(job)
    }

    func updateStatus(checking: Double? = nil) {
        guard let lib = library else { status.stringValue = "P pick · X reject · 1–5 stars · Space loupe · C compare · ⇧ stay"; return }
        var picks = 0, rejects = 0
        for i in lib.shots.indices { let f = lib.mark(i).flag; if f > 0 { picks += 1 } else if f < 0 { rejects += 1 } }
        let bytes = lib.totalBytes, pairs = lib.pairCount, vids = lib.videoCount
        stats.stringValue = "\(lib.shots.count) shots · \(SizeFormat.string(bytes, units: .decimal))" + (pairs > 0 ? " · \(pairs) RAW+JPEG" : "")
            + (vids > 0 ? " · \(vids) videos" : "") + (lib.imported.isEmpty ? "" : " · \(lib.imported.count) already imported")
        var parts = ["\(visible.count) shown", "\(selection.count) selected", "\(picks) picks", "\(rejects) rejects"]
        if !lib.soft.isEmpty { parts.append("\(lib.soft.count) soft") }
        if let c = checking { parts.append("checking focus \(Int(c * 100))%") }
        status.stringValue = parts.joined(separator: " · ") + "     P pick · X reject · 1–5 stars · Space loupe · C compare · ⇧ stay"
        inspector.updateImportSummarySoon()
    }

    // MARK: Layout

    override func layoutContent(_ b: NSRect) {
        let railW: CGFloat = 220, inspW: CGFloat = min(340, max(280, b.width * 0.24))
        rail.frame = NSRect(x: 0, y: 0, width: railW, height: b.height)
        inspector.frame = NSRect(x: b.width - inspW, y: 0, width: inspW, height: b.height)
        let cx = railW, cw = b.width - railW - inspW
        titleLabel.frame = NSRect(x: cx + 18, y: 30, width: cw * 0.5, height: 24)
        stats.frame = NSRect(x: cx + 18, y: 54, width: cw - 36, height: 16)
        var x = cx + cw - 18
        for v in [globeButton, actionsButton] as [PillButton] { x -= v.preferredWidth; v.frame = NSRect(x: x, y: 26, width: v.preferredWidth, height: 28); x -= 8 }
        modeControl.sizeToFit()
        x -= modeControl.frame.width
        modeControl.frame.origin = NSPoint(x: x, y: 28)
        filterControl.sizeToFit()
        filterControl.frame.origin = NSPoint(x: cx + 16, y: 78)
        let sliderX = max(filterControl.frame.maxX + 16, cx + cw - 250)
        advance.sizeToFit()
        advance.frame.origin = NSPoint(x: cx + cw - 18 - advance.frame.width, y: 80)
        sizeSlider.frame = NSRect(x: sliderX, y: 80, width: max(60, advance.frame.minX - sliderX - 14), height: 18)
        sizeSlider.isHidden = mode != .grid || sizeSlider.frame.width < 60
        let area = NSRect(x: cx + 8, y: 110, width: cw - 16, height: b.height - 110 - 28)
        gridScroll.frame = area
        loupe.frame = area
        compare.frame = area
        status.frame = NSRect(x: cx + 18, y: b.height - 22, width: cw - 36, height: 16)
        loading.frame = area
        loadingLabel.frame = NSRect(x: 0, y: area.height / 2 - 30, width: area.width, height: 20)
        loadingBar.frame = NSRect(x: area.width * 0.25, y: area.height / 2, width: area.width * 0.5, height: 12)
        grid.relayout()
    }

    override func windowWillClose(_ notification: Notification) { library?.saveNow() }
}

extension PhotoLibrary {
    func markImported(_ ids: Set<String>) { imported.formUnion(ids) }
}

// MARK: Rail

/// Sources (cards, cameras, recent folders) and the shooting days of the open one.
final class PhotoRail: NSView {
    weak var desk: PhotoDeskWindow?
    private enum Row { case header(String), hint(String, String), source(PhotoSource), camera(Int), openFolder, day(Date, Int), allDays }
    private var rows: [Row] = []
    private var hover: Int?
    private var area: NSTrackingArea?
    private let rowH: CGFloat = 30
    override var isFlipped: Bool { true }

    func reload() {
        var r: [Row] = [.header("Cards & Cameras")]
        let cards = CardWatcher.shared.cards
        r += cards.map { .source($0) }
        r += CardWatcher.shared.cameras.indices.map { .camera($0) }
        if cards.isEmpty && CardWatcher.shared.cameras.isEmpty { r.append(.hint("Insert a card…", "sdcard")) }
        let recents = Settings.shared.recentPhotoFolders.filter { FileManager.default.fileExists(atPath: $0) }
        r.append(.header("Folders"))
        r += recents.prefix(5).map { .source(.folder(URL(fileURLWithPath: $0))) }
        r.append(.openFolder)
        if let d = desk, let lib = d.library, !lib.shots.isEmpty {
            r.append(.header("Shooting Days"))
            r.append(.allDays)
            r += ShotGrouper.days(lib.shots).reversed().map { .day($0.day, $0.indices.count) }
        }
        rows = r
        needsDisplay = true
    }

    private func y(_ i: Int) -> CGFloat { 40 + CGFloat(i) * rowH }
    private func index(_ e: NSEvent) -> Int? {
        let p = convert(e.locationInWindow, from: nil)
        let i = Int((p.y - 40) / rowH)
        return rows.indices.contains(i) ? i : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseMoved(with event: NSEvent) { let h = index(event); if h != hover { hover = h; needsDisplay = true } }
    override func mouseExited(with event: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard let i = index(event), let d = desk else { return }
        Haptics.shared.snap()
        switch rows[i] {
        case .source(let s): d.open(s)
        case .camera(let c): if CardWatcher.shared.cameras.indices.contains(c) { CameraImporter.start(CardWatcher.shared.cameras[c]) }
        case .openFolder: d.chooseFolder()
        case .day(let day, _): d.dayFilter = d.dayFilter == day ? nil : day; d.refilter()
        case .allDays: d.dayFilter = nil; d.refilter()
        case .header, .hint: break
        }
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = index(event), case .source(let s) = rows[i], s.kind == .card else { return nil }
        let m = NSMenu()
        m.addItem(ClosureMenuItem(title: "Show in Orbit") { AppDelegate.shared?.reveal([s.root]) })
        m.addItem(ClosureMenuItem(title: "Eject “\(s.name)”") {
            DispatchQueue.global().async {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: s.root) }
                catch { DispatchQueue.main.async { ToastCenter.shared.show(error.localizedDescription, style: .attention) } }
            }
        })
        return m
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        t.border.setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        let df = DateFormatter()
        df.dateFormat = "EEE, MMM d, yyyy"
        for (i, row) in rows.enumerated() {
            let r = NSRect(x: 10, y: y(i), width: bounds.width - 20, height: rowH - 3)
            var title = "", detail = "", symbol: String?, current = false
            switch row {
            case .header(let h):
                let a: [NSAttributedString.Key: Any] = [.font: Theme.font(11.5, .medium), .foregroundColor: t.faintText]
                // Sentence case: "Cards & cameras".
                var sc = h.lowercased()
                if let i = sc.firstIndex(where: \.isLetter) { sc.replaceSubrange(i...i, with: sc[i].uppercased()) }
                (sc as NSString).draw(at: NSPoint(x: r.minX + 6, y: r.midY - 6), withAttributes: a)
                continue
            case .hint(let h, let s):
                // Waiting for something to arrive: a row's shape, quiet, with nothing to click.
                if let g = NSImage.symbol(s, 12)?.tinted(t.faintText) {
                    g.draw(in: NSRect(x: r.minX + 16 - g.size.width / 2, y: r.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                (h as NSString).draw(at: NSPoint(x: r.minX + 32, y: r.midY - 8), withAttributes: [.font: Theme.font(12.5), .foregroundColor: t.faintText])
                continue
            case .source(let s):
                title = s.name; symbol = s.symbol
                current = desk?.library?.source.id == s.id
                if s.kind == .card {
                    if let c = s.capacity { detail = SizeFormat.string(c, units: .decimal, compact: true) }
                }
            case .camera(let c):
                title = CardWatcher.shared.cameras.indices.contains(c) ? (CardWatcher.shared.cameras[c].name ?? "Camera") : "Camera"
                symbol = "camera.fill"; detail = "Copy…"
            case .openFolder:
                title = "Open Folder…"; symbol = "plus.circle.fill"
            case .allDays:
                title = "All Days"; symbol = "calendar"
                current = desk?.dayFilter == nil
            case .day(let d, let n):
                title = df.string(from: d); detail = "\(n)"
                current = desk?.dayFilter.map { Calendar.current.isDate($0, inSameDayAs: d) } ?? false
            }
            if current { roundedFill(r, t.card, 8); gradientFill(r, radius: 8, alpha: 0.16) }
            else if i == hover { roundedFill(r, t.hover, 8) }
            var tx = r.minX + 10
            if let s = symbol {
                OrbitIcons.chip(symbol: s).draw(in: NSRect(x: r.minX + 8, y: r.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                tx = r.minX + 32
            }
            let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
            let da: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: t.dimText]
            let dw = (detail as NSString).size(withAttributes: da).width
            (title as NSString).draw(in: NSRect(x: tx, y: r.midY - 8, width: r.maxX - tx - dw - 14, height: 17),
                                     withAttributes: [.font: Theme.font(12.5, current ? .semibold : .regular), .foregroundColor: t.text, .paragraphStyle: style])
            (detail as NSString).draw(at: NSPoint(x: r.maxX - dw - 8, y: r.midY - 7), withAttributes: da)
        }
    }
}

// MARK: Grid

final class ShotGrid: NSView, NSDraggingSource {
    weak var desk: PhotoDeskWindow?
    var cell: CGFloat = 180
    private(set) var columns = 1
    private var placed: [Int: NSRect] = [:]
    private var order: [(Int, NSRect)] = []
    private var headers: [(String, NSRect)] = []
    private var dragStart: NSPoint?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func relayout() {
        guard let d = desk, let sv = enclosingScrollView else { return }
        let w = sv.contentSize.width
        let gap: CGFloat = 10, pad: CGFloat = 8
        columns = max(1, Int((w - pad * 2 + gap) / (cell + gap)))
        let cw = (w - pad * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let ch = cw * 0.82
        var y: CGFloat = 4
        placed = [:]; order = []; headers = []
        let df = DateFormatter(); df.dateFormat = "EEEE, MMMM d, yyyy"
        for s in d.sections {
            let picks = s.items.filter { d.library?.mark($0).flag ?? 0 > 0 }.count
            headers.append(("\(df.string(from: s.day))  ·  \(s.items.count) shot\(s.items.count == 1 ? "" : "s")" + (picks > 0 ? "  ·  \(picks) picked" : ""),
                            NSRect(x: pad, y: y, width: w - pad * 2, height: 30)))
            y += 34
            for (k, i) in s.items.enumerated() {
                let r = NSRect(x: pad + CGFloat(k % columns) * (cw + gap), y: y + CGFloat(k / columns) * (ch + gap), width: cw, height: ch)
                placed[i] = r
                order.append((i, r))
            }
            y += CGFloat((s.items.count + columns - 1) / columns) * (ch + gap) + 10
        }
        frame = NSRect(x: 0, y: 0, width: w, height: max(y, sv.contentSize.height))
        needsDisplay = true
    }

    func reveal(_ i: Int) { if let r = placed[i] { scrollToVisible(r.insetBy(dx: 0, dy: -40)) } }

    /// Redraws only the cells whose focus, selection or marks changed since the last draw.
    private var drawnFocus: Int?
    private var drawnSelection = Set<Int>()
    func refreshMarks(_ also: [Int] = []) {
        guard let d = desk else { return }
        var dirty = d.selection.symmetricDifference(drawnSelection)
        if drawnFocus != d.focus { [drawnFocus, d.focus].compactMap { $0 }.forEach { dirty.insert($0) } }
        also.forEach { dirty.insert($0) }
        drawnFocus = d.focus
        drawnSelection = d.selection
        if dirty.count > 200 { needsDisplay = true; return }
        for i in dirty { if let r = placed[i] { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) } }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let d = desk, let lib = d.library else { return }
        drawnFocus = d.focus
        drawnSelection = d.selection
        let t = Theme.current
        for (h, r) in headers where r.intersects(dirtyRect) {
            (h as NSString).draw(at: NSPoint(x: r.minX + 4, y: r.minY + 8), withAttributes: [.font: Theme.font(13, .semibold), .foregroundColor: t.text])
        }
        let px = cell * (window?.backingScaleFactor ?? 2)
        for (i, r) in order where r.intersects(dirtyRect) {
            let s = lib.shots[i], m = lib.mark(i)
            let sel = d.selection.contains(i), foc = d.focus == i
            roundedFill(r, t.foreground.withAlphaComponent(sel ? 0.12 : 0.05), 10)
            let inner = r.insetBy(dx: 8, dy: 8).offsetBy(dx: 0, dy: -6)
            let imgArea = NSRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height - 12)
            if let img = ThumbCache.shared.image(s.display.url, px: px, video: s.isVideo, { [weak self] _ in self?.setNeedsDisplay(r) }) {
                let iw = CGFloat(img.width), ih = CGFloat(img.height)
                let f = min(imgArea.width / iw, imgArea.height / ih)
                let ir = NSRect(x: imgArea.midX - iw * f / 2, y: imgArea.midY - ih * f / 2, width: iw * f, height: ih * f)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: ir, xRadius: 4, yRadius: 4).addClip()
                NSImage(cgImage: img, size: .zero).draw(in: ir, from: .zero, operation: .sourceOver, fraction: m.flag < 0 ? 0.3 : 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            if sel || foc {
                let p = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 9, yRadius: 9)
                p.lineWidth = foc ? 3 : 2
                (foc ? t.accent : t.accent.withAlphaComponent(0.6)).setStroke()
                p.stroke()
            }
            drawBadges(s, m, lib: lib, in: r)
        }
    }

    private func drawBadges(_ s: Shot, _ m: CullMark, lib: PhotoLibrary, in r: NSRect) {
        let t = Theme.current
        // Bottom line: the name, and the stars on the right.
        let by = r.maxY - 17
        var nameW = r.width - 20
        if m.rating > 0 {
            let stars = NSAttributedString(string: String(repeating: "★", count: m.rating),
                                           attributes: [.font: Theme.font(11, .semibold), .foregroundColor: NSColor.systemYellow])
            stars.draw(at: NSPoint(x: r.maxX - 10 - stars.size().width, y: by - 2))
            nameW -= stars.size().width + 8
        }
        if cell >= 130 {
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            NSAttributedString(string: s.name, attributes: [.font: Theme.font(10.5), .foregroundColor: t.dimText, .paragraphStyle: para])
                .draw(with: NSRect(x: r.minX + 10, y: by - 1, width: nameW, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        var bx = r.maxX - 10
        // Tags on a photo share one dark scrim, so they read on any picture; the words and symbols say what they mean.
        func pill(_ text: String, _ ink: NSColor = .white, symbol: String? = nil) {
            let a: [NSAttributedString.Key: Any] = [.font: Theme.font(10, .medium), .foregroundColor: ink]
            let w = (text as NSString).size(withAttributes: a).width + (symbol == nil ? 12 : (text.isEmpty ? 16 : 24))
            let pr = NSRect(x: bx - w, y: r.minY + 8, width: w, height: 18)
            roundedFill(pr, NSColor.black.withAlphaComponent(0.55), 6)
            var tx = pr.minX + 6
            if let symbol, let img = Self.whiteSymbol(symbol, 9) {
                img.draw(in: NSRect(x: tx, y: pr.midY - img.size.height / 2, width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                tx += 13
            }
            (text as NSString).draw(at: NSPoint(x: tx, y: pr.minY + 2), withAttributes: a)
            bx = pr.minX - 4
        }
        if cell >= 150 { pill(s.badge) }
        if s.burstSize > 1 { pill("\(s.burstSize)", symbol: "square.stack.3d.down.right") }
        if lib.soft.contains(s.id) { pill("Soft", t.accent) }
        if lib.imported.contains(s.id) { pill("", symbol: "checkmark") }
        if m.flag != 0 {
            let fr = NSRect(x: r.minX + 8, y: r.minY + 8, width: 22, height: 22)
            roundedFill(fr, m.flag > 0 ? NSColor(srgbRed: 0.2, green: 0.78, blue: 0.45, alpha: 0.95) : t.destructive, 11)
            if let img = Self.whiteSymbol(m.flag > 0 ? "flag.fill" : "xmark", 10) {
                img.draw(in: NSRect(x: fr.midX - img.size.width / 2, y: fr.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    private static var symbols: [String: NSImage] = [:]
    /// Badge symbols, made once instead of on every draw.
    static func whiteSymbol(_ name: String, _ size: CGFloat) -> NSImage? {
        let k = "\(name)|\(size)"
        if let i = symbols[k] { return i }
        let i = NSImage.symbol(name, size, .semibold)?.tinted(.white)
        symbols[k] = i
        return i
    }

    private func index(at p: NSPoint) -> Int? { order.first { $0.1.contains(p) }?.0 }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let d = desk else { return }
        let p = convert(event.locationInWindow, from: nil)
        dragStart = p
        guard let i = index(at: p) else { d.selection = []; refreshMarks(); d.updateStatus(); return }
        if event.modifierFlags.contains(.command) {
            if d.selection.contains(i) { d.selection.remove(i) } else { d.selection.insert(i) }
        } else if event.modifierFlags.contains(.shift), let f = d.focus, let a = d.visible.firstIndex(of: f), let b = d.visible.firstIndex(of: i) {
            d.selection.formUnion(d.visible[min(a, b)...max(a, b)])
        } else if !d.selection.contains(i) {
            d.selection = [i]
        }
        d.focus = i
        if event.clickCount == 2 { d.setMode(.loupe) }
        refreshMarks()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = desk, let s = dragStart, let lib = d.library else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - s.x, p.y - s.y) > 6 else { return }
        dragStart = nil
        let urls = d.visible.filter { d.selection.contains($0) }.flatMap { lib.shots[$0].files.map(\.url) }
        let items = urls.map { u -> NSDraggingItem in
            let it = NSDraggingItem(pasteboardWriter: u as NSURL)
            it.setDraggingFrame(NSRect(x: p.x - 32, y: p.y - 32, width: 64, height: 64), contents: NSWorkspace.shared.icon(forFile: u.path))
            return it
        }
        if !items.isEmpty { beginDraggingSession(with: items, event: event, source: self) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    override func keyDown(with event: NSEvent) { if desk?.handleKey(event) != true { super.keyDown(with: event) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let d = desk, let i = index(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !d.selection.contains(i) { d.selection = [i] }
        d.focus = i
        let m = NSMenu()
        func add(_ t: String, _ k: String) {
            m.addItem(ClosureMenuItem(title: t) { [weak d] in
                guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0, windowNumber: 0, context: nil,
                                               characters: k, charactersIgnoringModifiers: k, isARepeat: false, keyCode: 0) else { return }
                _ = d?.handleKey(e)
            })
        }
        add("Pick (P)", "p"); add("Reject (X)", "x"); add("Clear Flag (U)", "u")
        m.addItem(.separator())
        for r in 1...5 { add(String(repeating: "★", count: r), "\(r)") }
        add("No Rating (0)", "0")
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Show in Orbit") { [weak d] in d.map { AppDelegate.shared?.reveal($0.targetURLs) } })
        m.addItem(ClosureMenuItem(title: "Open in Default App") { [weak d] in d?.targetURLs.prefix(1).forEach { NSWorkspace.shared.open($0) } })
        return m
    }
}

// MARK: Loupe

final class LoupeView: NSView {
    weak var desk: PhotoDeskWindow?
    private let image = ZoomImageView()
    private let strip = Filmstrip()
    private let caption = makeLabel(size: 12.5, weight: .semibold)
    private var shown: String?
    private var player: AVPlayerView?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(image)
        addSubview(strip)
        addSubview(caption)
        strip.loupe = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func update() {
        strip.desk = desk
        strip.needsDisplay = true
        needsDisplay = true
        guard let d = desk, let lib = d.library, let f = d.focus else { return }
        let s = lib.shots[f]
        let m = lib.mark(f)
        caption.stringValue = "\(s.name)   \(s.badge)   " + (m.rating > 0 ? String(repeating: "★", count: m.rating) : "") + (m.flag > 0 ? "   Picked" : m.flag < 0 ? "   Rejected" : "")
        guard shown != s.id else { return }
        shown = s.id
        player?.player?.pause()
        player?.removeFromSuperview()
        player = nil
        if s.isVideo {
            let pv = AVPlayerView()
            pv.player = AVPlayer(url: s.display.url)
            pv.controlsStyle = .floating
            addSubview(pv)
            player = pv
            image.isHidden = true
            needsLayout = true
            pv.player?.play()
            return
        }
        image.isHidden = false
        let px = max(bounds.width, bounds.height) * (window?.backingScaleFactor ?? 2)
        if let quick = ThumbCache.shared.image(s.display.url, px: px, { [weak self] img in
            guard let self, self.shown == s.id, let img else { return }
            self.image.cgImage = img
        }) { image.cgImage = quick }
    }

    /// Z: 100% at the center, from the full-resolution file.
    func toggleZoom() {
        guard let d = desk, let lib = d.library, let f = d.focus else { return }
        if image.magnification > image.minMagnification * 1.01 { image.animator().magnification = image.minMagnification; return }
        let s = lib.shots[f]
        let u = s.raw?.url ?? s.display.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let full = PreviewStage.decode(u, maxPixels: 12000)
            DispatchQueue.main.async {
                guard let self, self.shown == s.id, let full else { return }
                self.image.cgImage = full
                self.image.animator().magnification = max(self.image.minMagnification, 1 / (self.window?.backingScaleFactor ?? 2))
            }
        }
    }

    override func keyDown(with event: NSEvent) { if desk?.handleKey(event) != true { super.keyDown(with: event) } }

    override func layout() {
        super.layout()
        let sh: CGFloat = 96
        caption.frame = NSRect(x: 8, y: 0, width: bounds.width - 16, height: 20)
        image.frame = NSRect(x: 0, y: 24, width: bounds.width, height: bounds.height - sh - 32)
        player?.frame = image.frame
        strip.frame = NSRect(x: 0, y: bounds.height - sh, width: bounds.width, height: sh)
    }
}

/// The shots around the focused one, in a row.
final class Filmstrip: NSView {
    weak var desk: PhotoDeskWindow?
    weak var loupe: LoupeView?
    private var rects: [(Int, NSRect)] = []
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        rects = []
        guard let d = desk, let lib = d.library, let f = d.focus, let pos = d.visible.firstIndex(of: f) else { return }
        let t = Theme.current
        roundedFill(bounds, t.foreground.withAlphaComponent(0.04), 12)
        let h = bounds.height - 16, w = h * 1.4, gap: CGFloat = 6
        let count = Int(bounds.width / (w + gap)) | 1
        let first = max(0, min(d.visible.count - count, pos - count / 2))
        for k in 0..<min(count, d.visible.count) {
            let i = d.visible[first + k]
            let r = NSRect(x: 8 + CGFloat(k) * (w + gap), y: 8, width: w, height: h)
            rects.append((i, r))
            let m = lib.mark(i)
            if let img = ThumbCache.shared.image(lib.shots[i].display.url, px: 400, video: lib.shots[i].isVideo, { [weak self] _ in self?.needsDisplay = true }) {
                let iw = CGFloat(img.width), ih = CGFloat(img.height)
                let s = min(r.width / iw, r.height / ih)
                let ir = NSRect(x: r.midX - iw * s / 2, y: r.midY - ih * s / 2, width: iw * s, height: ih * s)
                NSImage(cgImage: img, size: .zero).draw(in: ir, from: .zero, operation: .sourceOver, fraction: m.flag < 0 ? 0.3 : (i == f ? 1 : 0.75), respectFlipped: true, hints: nil)
            }
            if i == f { let p = NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 5, yRadius: 5); p.lineWidth = 2.5; t.accent.setStroke(); p.stroke() }
            if m.flag > 0 { roundedFill(NSRect(x: r.minX + 4, y: r.minY + 4, width: 8, height: 8), .systemGreen, 4) }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let d = desk, let i = rects.first(where: { $0.1.contains(p) })?.0 else { return }
        d.selection = [i]
        d.focus = i
        window?.makeFirstResponder(loupe)
    }
}

// MARK: Compare

/// Two to four shots side by side; zoom and pan move together. Click one to make it the one P/X/stars apply to.
final class CompareView: NSView {
    weak var desk: PhotoDeskWindow?
    private var cells: [(ZoomImageView, NSTextField, Int)] = []
    private var syncing = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update() {
        cells.forEach { $0.0.removeFromSuperview(); $0.1.removeFromSuperview() }
        cells = []
        guard let d = desk, let lib = d.library else { return }
        for i in d.compareSet {
            let z = ZoomImageView()
            let l = makeLabel(size: 12, weight: .semibold)
            addSubview(z); addSubview(l)
            cells.append((z, l, i))
            let px = 1800 * (window?.backingScaleFactor ?? 2) / 2
            if let img = ThumbCache.shared.image(lib.shots[i].display.url, px: px, { img in if let img { z.cgImage = img } }) { z.cgImage = img }
            z.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: z.contentView)
        }
        if d.focus == nil || !d.compareSet.contains(d.focus!) { d.focus = d.compareSet.first }
        refreshBadges()
        needsLayout = true
    }

    func refreshBadges() {
        guard let d = desk, let lib = d.library else { return }
        for (_, l, i) in cells {
            let m = lib.mark(i)
            l.stringValue = lib.shots[i].name + (m.rating > 0 ? "  " + String(repeating: "★", count: m.rating) : "")
                + (m.flag > 0 ? "  · Picked" : m.flag < 0 ? "  · Rejected" : "") + (lib.shots[i].sharpness.map { String(format: "  · focus %.0f", $0) } ?? "")
            l.textColor = d.focus == i ? Theme.current.accent : Theme.current.text
        }
        needsDisplay = true
    }

    @objc private func scrolled(_ n: Notification) {
        guard !syncing, let clip = n.object as? NSClipView, let src = cells.first(where: { $0.0.contentView === clip })?.0 else { return }
        syncing = true
        let doc = src.documentView?.frame.size ?? .zero
        let fx = doc.width > 0 ? clip.bounds.midX / doc.width : 0.5, fy = doc.height > 0 ? clip.bounds.midY / doc.height : 0.5
        let rel = src.magnification / max(0.0001, src.minMagnification)
        for (z, _, _) in cells where z !== src {
            z.magnification = z.minMagnification * rel
            let d = z.documentView?.frame.size ?? .zero
            let b = z.contentView.bounds
            z.contentView.scroll(to: NSPoint(x: d.width * fx - b.width / 2, y: d.height * fy - b.height / 2))
        }
        syncing = false
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let c = cells.first(where: { $0.0.frame.insetBy(dx: 0, dy: -24).contains(p) }) { desk?.focus = c.2; refreshBadges() }
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        // ← → choose which shot marks apply to.
        if let d = desk, event.keyCode == 123 || event.keyCode == 124, let f = d.focus, let k = d.compareSet.firstIndex(of: f) {
            let n = max(0, min(d.compareSet.count - 1, k + (event.keyCode == 124 ? 1 : -1)))
            d.focus = d.compareSet[n]
            refreshBadges()
            return
        }
        if desk?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let d = desk else { return }
        for (z, _, i) in cells where i == d.focus {
            let p = NSBezierPath(roundedRect: z.frame.insetBy(dx: -3, dy: -3), xRadius: 8, yRadius: 8)
            p.lineWidth = 2.5
            Theme.current.accent.setStroke()
            p.stroke()
        }
    }

    override func layout() {
        super.layout()
        let n = max(1, cells.count)
        let cols = n <= 2 ? n : 2, rows = n <= 2 ? 1 : 2
        let gap: CGFloat = 12
        let w = (bounds.width - gap * CGFloat(cols - 1)) / CGFloat(cols), h = (bounds.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        for (k, c) in cells.enumerated() {
            let r = NSRect(x: CGFloat(k % cols) * (w + gap), y: CGFloat(k / cols) * (h + gap), width: w, height: h)
            c.1.frame = NSRect(x: r.minX + 4, y: r.minY, width: r.width - 8, height: 18)
            c.0.frame = NSRect(x: r.minX, y: r.minY + 22, width: r.width, height: r.height - 22)
        }
    }
}

// MARK: Inspector

final class PhotoInspector: NSView {
    weak var desk: PhotoDeskWindow?
    private let preview = NSImageView()
    private let histogram = HistogramView()
    private let details = makeLabel(size: 11.5, color: Theme.current.dimText)
    private let focusMeter = MeterBar()
    private let importCard = CardView()
    private let destButton = NSPopUpButton()
    private let folderField = NSComboBox()
    private let nameField = NSComboBox()
    private let eventField = NSTextField()
    private let whichPopup = NSPopUpButton()
    private let backupButton = NSPopUpButton()
    private let skipCheck = NSButton(checkboxWithTitle: "Skip shots already imported", target: nil, action: nil)
    private let xmpCheck = NSButton(checkboxWithTitle: "Save ratings for Lightroom (XMP)", target: nil, action: nil)
    private let verifyCheck = NSButton(checkboxWithTitle: "Verify copies (checksum)", target: nil, action: nil)
    private let ejectCheck = NSButton(checkboxWithTitle: "Eject the card when done", target: nil, action: nil)
    private let example = makeLabel(size: 10.5, color: Theme.current.faintText)
    private let progress = NSProgressIndicator()
    private lazy var importButton = PillButton("Import", symbol: "square.and.arrow.down.fill", prominent: true) { [weak self] in self?.startImport() }
    private weak var job: ImportJob?
    private var timer: Timer?
    private var infoToken = 0
    private static var infoCache: [URL: [(String, String)]] = [:]
    private static let dateFormat: DateFormatter = { let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .medium; return df }()
    override var isFlipped: Bool { true }

    private static let folderPresets = ["{yyyy}/{date} {event}", "{yyyy}/{MM} {MMM}/{date}", "{yyyy}/{date}", "{event}", ""]
    private static let namePresets = ["{name}", "{yyyy}{MM}{dd}_{time}_{seq}", "{date}_{event}_{seq}", "{date}_{camera}_{name}"]

    override init(frame: NSRect) {
        super.init(frame: frame)
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 8
        details.maximumNumberOfLines = 0
        details.lineBreakMode = .byWordWrapping
        details.cell?.wraps = true
        importCard.title = "Import"
        importCard.symbol = "square.and.arrow.down.fill"
        for v in [preview, histogram, details, focusMeter, importCard] as [NSView] { addSubview(v) }
        let s = Settings.shared
        destButton.target = self; destButton.action = #selector(destChosen)
        backupButton.target = self; backupButton.action = #selector(backupChosen)
        rebuildDestMenus()
        folderField.addItems(withObjectValues: Self.folderPresets)
        folderField.stringValue = s.importFolderTemplate
        folderField.target = self; folderField.action = #selector(templatesChanged)
        folderField.placeholderString = "No subfolders"
        nameField.addItems(withObjectValues: Self.namePresets)
        nameField.stringValue = s.importFileTemplate
        nameField.target = self; nameField.action = #selector(templatesChanged)
        eventField.placeholderString = "Event name, e.g. Lisbon"
        eventField.target = self; eventField.action = #selector(templatesChanged)
        whichPopup.addItems(withTitles: ["Everything except rejects", "Picks only", "Selected shots", "Everything"])
        whichPopup.selectItem(at: ["unrejected", "picks", "selected", "all"].firstIndex(of: s.importWhich) ?? 0)
        whichPopup.target = self; whichPopup.action = #selector(whichChanged)
        for (c, on) in [(skipCheck, s.importSkipImported), (xmpCheck, s.importWriteXMP), (verifyCheck, s.importVerify), (ejectCheck, s.importEject)] {
            c.state = on ? .on : .off
            c.target = self
            c.action = #selector(checksChanged)
            c.font = Theme.font(11.5)
        }
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.isHidden = true
        example.lineBreakMode = .byTruncatingMiddle
        for v in [destButton, folderField, nameField, eventField, whichPopup, backupButton, skipCheck, xmpCheck, verifyCheck, ejectCheck, example, progress, importButton] as [NSView] {
            importCard.addSubview(v)
            (v as? NSControl)?.controlSize = .small
            (v as? NSControl)?.font = Theme.font(11.5)
        }
        for v in [folderField, nameField, eventField] { v.font = Theme.font(11.5) }
        NotificationCenter.default.addObserver(self, selector: #selector(templatesChanged), name: NSControl.textDidChangeNotification, object: eventField)
        NotificationCenter.default.addObserver(self, selector: #selector(templatesChanged), name: NSControl.textDidChangeNotification, object: folderField)
        NotificationCenter.default.addObserver(self, selector: #selector(templatesChanged), name: NSControl.textDidChangeNotification, object: nameField)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func rebuildDestMenus() {
        let s = Settings.shared
        destButton.removeAllItems()
        destButton.addItem(withTitle: "To: " + (s.importDestination as NSString).abbreviatingWithTildeInPath)
        destButton.menu?.addItem(.separator())
        destButton.addItem(withTitle: "Choose Destination…")
        backupButton.removeAllItems()
        backupButton.addItem(withTitle: s.importBackup.map { "Backup: " + PathInput.display(URL(fileURLWithPath: $0)) } ?? "No backup copy")
        backupButton.menu?.addItem(.separator())
        backupButton.addItem(withTitle: "Choose Backup Folder…")
        if s.importBackup != nil { backupButton.addItem(withTitle: "No Backup Copy") }
    }

    @objc private func destChosen() {
        guard destButton.indexOfSelectedItem > 0 else { return }
        choose { u in Settings.shared.importDestination = u.path }
    }
    @objc private func backupChosen() {
        let t = backupButton.titleOfSelectedItem ?? ""
        if t == "No Backup Copy" { Settings.shared.importBackup = nil; rebuildDestMenus(); return }
        guard backupButton.indexOfSelectedItem > 0 else { return }
        choose { u in Settings.shared.importBackup = u.path }
    }
    private func choose(_ set: @escaping (URL) -> Void) {
        guard let w = window else { return }
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = false
        o.canCreateDirectories = true
        o.beginSheetModal(for: w) { [weak self] r in
            if r == .OK, let u = o.url { set(u) }
            self?.rebuildDestMenus()
            self?.updateImportSummary()
        }
    }

    @objc private func templatesChanged() {
        Settings.shared.importFolderTemplate = folderField.stringValue
        Settings.shared.importFileTemplate = nameField.stringValue.isEmpty ? "{name}" : nameField.stringValue
        updateImportSummary()
    }
    @objc private func whichChanged() {
        Settings.shared.importWhich = ["unrejected", "picks", "selected", "all"][max(0, whichPopup.indexOfSelectedItem)]
        updateImportSummary()
    }
    @objc private func checksChanged() {
        let s = Settings.shared
        s.importSkipImported = skipCheck.state == .on
        s.importWriteXMP = xmpCheck.state == .on
        s.importVerify = verifyCheck.state == .on
        s.importEject = ejectCheck.state == .on
        updateImportSummary()
    }

    /// The import plan renders a name for every shot: worked out once things settle, not on every key.
    func updateImportSummarySoon() {
        summaryWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.updateImportSummary() }
        summaryWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }
    private var summaryWork: DispatchWorkItem?

    func updateImportSummary() {
        guard let d = desk, d.library != nil else { importButton.title = "Import"; importButton.isEnabled = false; example.stringValue = ""; return }
        let opts = ImportOptions.current(event: eventField.stringValue, eject: nil)
        let plan = ImportPlan.make(d.importCandidates(), options: opts, ledger: PhotoLibrary.ledger)
        importButton.title = plan.items.isEmpty ? "Nothing to Import" : "Import \(plan.items.count) · \(SizeFormat.string(plan.bytes, units: .decimal, compact: true))"
        importButton.isEnabled = !plan.items.isEmpty && job == nil
        if let first = plan.items.first, let f = first.files.first(where: { $0.isDisplay }) ?? first.files.first {
            example.stringValue = "→ " + f.relative + (plan.skipped > 0 ? "   (\(plan.skipped) skipped)" : "")
        } else { example.stringValue = plan.skipped > 0 ? "All \(plan.skipped) were imported before" : "" }
        importCard.needsLayout = true
        needsLayout = true
    }

    private func startImport() { desk?.runImport(event: eventField.stringValue) }

    func importStarted(_ j: ImportJob) {
        job = j
        progress.isHidden = false
        importButton.isEnabled = false
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let j = self.job else { return }
            self.progress.doubleValue = j.fraction
            self.example.stringValue = j.statusText
        }
    }

    func importFinished(_ text: String, folder: URL?) {
        timer?.invalidate()
        job = nil
        progress.isHidden = true
        example.stringValue = text
        updateImportSummary()
        example.stringValue = text
    }

    func update() {
        guard let d = desk, let lib = d.library, let f = d.focus else { preview.image = nil; details.stringValue = ""; histogram.update(nil); return }
        let s = lib.shots[f]
        if let img = ThumbCache.shared.image(s.display.url, px: 900, video: s.isVideo, { [weak self] img in
            guard let self, self.desk?.focus == f else { return }
            self.preview.image = img.map { NSImage(cgImage: $0, size: .zero) }
            self.histogram.update(img)
        }) {
            preview.image = NSImage(cgImage: img, size: .zero)
            histogram.update(img)
        }
        var lines = ["\(s.files.map(\.name).joined(separator: " + "))"]
        lines.append(Self.dateFormat.string(from: s.date) + "  ·  " + SizeFormat.string(s.totalSize, units: .decimal))
        let head = lines
        var tail: [String] = []
        if s.burstSize > 1 { tail.append("Burst of \(s.burstSize)") }
        if lib.imported.contains(s.id), let p = PhotoLibrary.ledger.destination(name: s.display.name, size: s.display.size) { tail.append("Imported to \(PathInput.display(URL(fileURLWithPath: p)))") }
        // Camera, lens and exposure come from the file: read off the main thread, remembered per file.
        let u = s.raw?.url ?? s.display.url
        func show(_ info: [(String, String)]) {
            details.stringValue = (head + info.filter { ["Camera", "Lens", "Exposure", "Dimensions", "Duration", "Resolution"].contains($0.0) }.map { "\($0.0): \($0.1)" } + tail).joined(separator: "\n")
            needsLayout = true
        }
        if let known = Self.infoCache[u] { show(known) } else {
            show([])
            infoToken += 1
            let token = infoToken
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let rows = PreviewPane.mediaInfo(u).rows
                DispatchQueue.main.async {
                    if Self.infoCache.count > 4000 { Self.infoCache.removeAll() }
                    Self.infoCache[u] = rows
                    guard let self, self.infoToken == token else { return }
                    show(rows)
                }
            }
        }
        if let sh = s.sharpness {
            let med = lib.dayMedian[Calendar.current.startOfDay(for: s.date)] ?? sh
            let rel = sh / max(0.001, med)
            focusMeter.label = lib.soft.contains(s.id) ? "Focus — soft" : rel > 1.3 ? "Focus — crisp" : "Focus"
            focusMeter.value = min(1, rel / 2)
            focusMeter.warnAbove = 2
            focusMeter.valueText = String(format: "%.0f%% of the day’s median", rel * 100)
            focusMeter.isHidden = false
        } else { focusMeter.isHidden = s.isVideo; focusMeter.label = "Focus"; focusMeter.valueText = "checking…"; focusMeter.value = 0 }
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.current.border.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14, w = bounds.width - pad * 2
        let ph = min(w * 0.72, 230)
        preview.frame = NSRect(x: pad, y: 34, width: w, height: ph)
        histogram.frame = NSRect(x: pad, y: preview.frame.maxY + 8, width: w, height: 64)
        focusMeter.frame = NSRect(x: pad, y: histogram.frame.maxY + 10, width: w, height: 30)
        let ch: CGFloat = 372
        let detailsTop = focusMeter.frame.maxY + 10
        let cardY = max(detailsTop + 40, bounds.height - ch - 12)
        details.frame = NSRect(x: pad, y: detailsTop, width: w, height: max(20, cardY - detailsTop - 8))
        importCard.frame = NSRect(x: 10, y: cardY, width: bounds.width - 20, height: ch)
        let iw = importCard.bounds.width - 28
        var y: CGFloat = 40
        func row(_ v: NSView, _ h: CGFloat = 24) { v.frame = NSRect(x: 14, y: y, width: iw, height: h); y += h + 6 }
        row(whichPopup); row(destButton); row(folderField); row(nameField); row(eventField, 22); row(backupButton)
        for c in [skipCheck, xmpCheck, verifyCheck, ejectCheck] { row(c, 18) }
        example.frame = NSRect(x: 14, y: y, width: iw, height: 14)
        progress.frame = NSRect(x: 14, y: y + 16, width: iw, height: 6)
        importButton.frame = NSRect(x: 14, y: ch - 44, width: iw, height: 32)
    }
}

/// Small thumbnails kept in Caches, named by the file's path, size and modification time, so a changed file gets a new one.
enum ThumbDisk {
    /// Tests keep their thumbnails in their own sandbox.
    nonisolated(unsafe) static var root: URL?
    private static let standard: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("io.github.pvn-ptl.orbit/Thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 20) { prune() }
        return d
    }()
    static var dir: URL { root ?? standard }
    static var enabled = true
    private static let tiers: Set<Int> = [400]

    static func file(_ u: URL, tier: Int) -> URL? {
        guard enabled, tiers.contains(tier), u.isFileURL, let k = PhotoTypes.kind(u.pathExtension), k != .image else { return nil }
        var st = stat()
        guard stat(u.path, &st) == 0 else { return nil }
        let name = "\(u.path)|\(st.st_size)|\(st.st_mtimespec.tv_sec)|\(tier)"
        return dir.appendingPathComponent(Hashing.hex(name) + ".jpg")
    }

    static func read(_ u: URL, tier: Int) -> CGImage? {
        guard let f = file(u, tier: tier), let src = CGImageSourceCreateWithURL(f as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func write(_ img: CGImage, for u: URL, tier: Int) {
        guard let f = file(u, tier: tier), let d = CGImageDestinationCreateWithURL(f as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        CGImageDestinationFinalize(d)
    }

    /// Keeps the folder under about 1.5 GB, dropping the least recently used.
    static func prune(limit: Int64 = 1_500_000_000) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentAccessDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        var items = files.compactMap { u -> (URL, Int64, Date)? in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            return (u, Int64(v.fileSize ?? 0), v.contentAccessDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        items.sort { $0.2 < $1.2 }
        for (u, size, _) in items where total > limit * 8 / 10 { try? FileManager.default.removeItem(at: u); total -= size }
    }
}

/// A short, stable name for a string (the same across launches, unlike hashValue).
enum Hashing {
    static func hex(_ s: String) -> String {
        // 128 bits of FNV-1a over two seeds: plenty to tell cache files apart.
        var a: UInt64 = 0xcbf29ce484222325, b: UInt64 = 0x84222325cbf29ce4
        for byte in s.utf8 {
            a = (a ^ UInt64(byte)) &* 0x100000001b3
            b = (b ^ UInt64(byte)) &* 0x100000001b3 &+ 0x9e3779b97f4a7c15
        }
        return String(a, radix: 16) + String(b, radix: 16)
    }
}

/// Capture data and focus scores already read, so a card or folder opened again doesn't read every file.
final class ShotInfoCache {
    struct Info: Codable {
        var stamp: String
        var date: Date?
        var camera: String?, lens: String?
        var lat: Double?, lon: Double?
        var sharp: Double?
        func apply(to s: inout Shot) {
            if let date { s.date = date }
            s.camera = camera; s.lens = lens; s.latitude = lat; s.longitude = lon
            s.sharpness = sharp
        }
    }
    static let shared = ShotInfoCache()
    private let lock = NSLock()
    private var items: [String: Info]?
    private var dirty = false
    private var file: URL { StateStore.directory.appendingPathComponent("Photo Desk/shots.plist") }

    private func loaded() -> [String: Info] {
        if let i = items { return i }
        let i = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: Info].self, from: $0) } ?? [:]
        items = i
        return i
    }

    func lookup(_ ids: [String]) -> [String: Info] {
        lock.lock(); defer { lock.unlock() }
        let all = loaded()
        var out: [String: Info] = [:]
        for id in ids { if let v = all[id] { out[id] = v } }
        return out
    }

    func store(_ shots: [(Shot, String)]) {
        guard !shots.isEmpty else { return }
        lock.lock()
        _ = loaded()
        for (s, stamp) in shots {
            items![s.id] = Info(stamp: stamp, date: s.date, camera: s.camera, lens: s.lens, lat: s.latitude, lon: s.longitude, sharp: s.sharpness)
        }
        dirty = true
        lock.unlock()
        save()
    }

    func setSharpness(_ id: String, _ v: Double) {
        lock.lock()
        if items?[id] != nil { items![id]!.sharp = v; dirty = true }
        lock.unlock()
    }

    /// Writes in the background; keeps the newest 80,000 shots.
    func save() {
        lock.lock()
        guard dirty, var snapshot = items else { lock.unlock(); return }
        dirty = false
        lock.unlock()
        let f = file
        DispatchQueue.global(qos: .utility).async {
            if snapshot.count > 80_000 {
                for k in snapshot.sorted(by: { ($0.value.date ?? .distantPast) < ($1.value.date ?? .distantPast) }).prefix(snapshot.count - 80_000).map(\.key) { snapshot[k] = nil }
            }
            let enc = PropertyListEncoder()
            enc.outputFormat = .binary
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? enc.encode(snapshot).write(to: f, options: .atomic)
        }
    }
}
