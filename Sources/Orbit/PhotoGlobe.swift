import AppKit
import CoreLocation
import ImageIO
import MapKit
import OrbitCore
import simd

// The photo globe window: every photo with a location on a 3D planet (GlobeScene.swift), or on Apple's satellite globe.
// Places are grouped by park and city; a timeline narrows the years; search finds what's in the photos; Play the Years
// lights them up in order; Journey flies from trip to trip; Look and Color arrange them by what they show and their colour.

struct GlobePhoto: Codable {
    let url: URL
    let lat: Double
    let lon: Double
    let date: Date
    /// Names written into the photo (XMP / IPTC): the spot, then city or park, state, country.
    var place: String? = nil
    var city: String? = nil
    var region: String? = nil
    var country: String? = nil
    /// A roughly city-sized cell, for grouping places (worked out once; it's asked for constantly).
    let cell: String

    init(url: URL, lat: Double, lon: Double, date: Date) {
        self.url = url; self.lat = lat; self.lon = lon; self.date = date
        cell = Self.cell(lat, lon)
    }
    static func cell(_ lat: Double, _ lon: Double) -> String { String(format: "%.1f,%.1f", (lat * 2).rounded() / 2, (lon * 2).rounded() / 2) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }

    enum CodingKeys: String, CodingKey { case url, lat, lon, date, place, city, region, country }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        url = try c.decode(URL.self, forKey: .url)
        lat = try c.decode(Double.self, forKey: .lat)
        lon = try c.decode(Double.self, forKey: .lon)
        date = try c.decode(Date.self, forKey: .date)
        place = try c.decodeIfPresent(String.self, forKey: .place)
        city = try c.decodeIfPresent(String.self, forKey: .city)
        region = try c.decodeIfPresent(String.self, forKey: .region)
        country = try c.decodeIfPresent(String.self, forKey: .country)
        cell = Self.cell(lat, lon)
    }
}

/// The last list of located photos for each folder, so the globe opens with them at once and checks Spotlight after.
enum GlobeFolderCache {
    private static var file: URL { StateStore.directory.appendingPathComponent("Photo Desk/globe-folders.plist") }
    private static let lock = NSLock()
    static func load(_ folder: URL) -> [GlobePhoto]? {
        lock.lock(); defer { lock.unlock() }
        guard let d = try? Data(contentsOf: file), let all = try? PropertyListDecoder().decode([String: [GlobePhoto]].self, from: d) else { return nil }
        return all[folder.standardizedFileURL.path]
    }
    static func save(_ folder: URL, _ photos: [GlobePhoto]) {
        lock.lock(); defer { lock.unlock() }
        var all = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: [GlobePhoto]].self, from: $0) } ?? [:]
        all[folder.standardizedFileURL.path] = photos
        if all.count > 12 { for k in all.keys.sorted().prefix(all.count - 12) where k != folder.standardizedFileURL.path { all[k] = nil } }
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? enc.encode(all).write(to: file, options: .atomic)
    }
}

/// Place names read out of photos, remembered per file (path, size and date) so they're read once.
enum EmbeddedPlaceCache {
    struct Entry: Codable { var stamp: String; var place, city, region, country: String? }
    private static var file: URL { StateStore.directory.appendingPathComponent("Photo Desk/places.plist") }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var items: [String: Entry]?
    nonisolated(unsafe) private static var dirty = false

    static func stamp(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return "\(st.st_size)|\(st.st_mtimespec.tv_sec)"
    }

    static func get(_ path: String, read: () -> (place: String?, city: String?, region: String?, country: String?)?) -> (place: String?, city: String?, region: String?, country: String?)? {
        let s = stamp(path) ?? ""
        lock.lock()
        if items == nil { items = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: Entry].self, from: $0) } ?? [:] }
        let hit = items?[path]
        lock.unlock()
        if let hit, hit.stamp == s { return hit.place == nil && hit.city == nil && hit.region == nil && hit.country == nil ? nil : (hit.place, hit.city, hit.region, hit.country) }
        let v = read()
        lock.lock()
        items?[path] = Entry(stamp: s, place: v?.place, city: v?.city, region: v?.region, country: v?.country)
        dirty = true
        lock.unlock()
        return v
    }

    static func save() {
        lock.lock()
        guard dirty, let snapshot = items else { lock.unlock(); return }
        dirty = false
        lock.unlock()
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? enc.encode(snapshot).write(to: file, options: .atomic)
    }
}

final class PhotoAnnotation: NSObject, MKAnnotation {
    let photo: GlobePhoto
    @objc dynamic var coordinate: CLLocationCoordinate2D
    init(_ p: GlobePhoto) { photo = p; coordinate = p.coordinate }
    var title: String? { photo.url.lastPathComponent }
}

/// A round photo with a white rim.
final class PhotoPinView: MKAnnotationView {
    override var annotation: MKAnnotation? { didSet { clusteringIdentifier = "photos"; refresh() } }
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        clusteringIdentifier = "photos"
        collisionMode = .circle
        displayPriority = .defaultHigh
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        guard let a = annotation as? PhotoAnnotation else { return }
        let u = a.photo.url
        let img = ThumbCache.shared.image(u, px: 400) { [weak self] img in
            guard let self, (self.annotation as? PhotoAnnotation)?.photo.url == u else { return }
            self.image = Self.badge(img, count: nil, size: 50)
        }
        image = Self.badge(img, count: nil, size: 50)
        centerOffset = .zero
    }

    static func badge(_ cg: CGImage?, count: Int?, size: CGFloat) -> NSImage {
        let extra: CGFloat = count == nil ? 0 : 8
        return NSImage(size: NSSize(width: size + extra, height: size + extra), flipped: false) { _ in
            let r = NSRect(x: 2, y: 2 + extra, width: size - 4, height: size - 4)
            if count != nil {
                // A stack: two rims peeking out behind.
                for k in [2, 1] {
                    let o = CGFloat(k) * 3.5
                    let back = NSBezierPath(ovalIn: r.offsetBy(dx: o, dy: -o))
                    NSColor.white.withAlphaComponent(0.55 + 0.15 * CGFloat(2 - k)).setFill()
                    back.fill()
                }
            }
            let sh = NSShadow()
            sh.shadowBlurRadius = 4
            sh.shadowColor = NSColor.black.withAlphaComponent(0.5)
            sh.shadowOffset = NSSize(width: 0, height: -1)
            NSGraphicsContext.saveGraphicsState()
            sh.set()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: r).fill()
            NSGraphicsContext.restoreGraphicsState()
            let inner = r.insetBy(dx: 2.5, dy: 2.5)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(ovalIn: inner).addClip()
            if let cg {
                let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
                let f = max(inner.width / iw, inner.height / ih)
                NSImage(cgImage: cg, size: .zero).draw(in: NSRect(x: inner.midX - iw * f / 2, y: inner.midY - ih * f / 2, width: iw * f, height: ih * f))
            } else {
                NSGradient(starting: Theme.current.accent, ending: Theme.current.accent2)?.draw(in: inner, angle: -60)
            }
            NSGraphicsContext.restoreGraphicsState()
            if let n = count {
                let text = n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: NSColor.white]
                let ts = (text as NSString).size(withAttributes: a)
                let pr = NSRect(x: r.maxX - ts.width - 6, y: r.minY - 6, width: ts.width + 12, height: 18)
                let pill = NSBezierPath(roundedRect: pr, xRadius: 9, yRadius: 9)
                NSGradient(starting: Theme.current.accent, ending: Theme.current.accent2)?.draw(in: pill, angle: 0)
                (text as NSString).draw(at: NSPoint(x: pr.minX + 6, y: pr.minY + 2.5), withAttributes: a)
            }
            return true
        }
    }
}

final class ClusterPinView: MKAnnotationView {
    override var annotation: MKAnnotation? { didSet { refresh() } }
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        collisionMode = .circle
        displayPriority = .required
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        guard let c = annotation as? MKClusterAnnotation else { return }
        let members = c.memberAnnotations.compactMap { $0 as? PhotoAnnotation }
        let cover = members.max { $0.photo.date < $1.photo.date }?.photo.url
        let n = members.count
        let size: CGFloat = n > 200 ? 64 : n > 30 ? 58 : 52
        let img = cover.flatMap { u in ThumbCache.shared.image(u, px: 400) { [weak self] img in
            guard let self, (self.annotation as? MKClusterAnnotation) === c else { return }
            self.image = PhotoPinView.badge(img, count: n, size: size)
        } }
        image = PhotoPinView.badge(img, count: n, size: size)
    }
}

/// A row of pills where one is chosen.
final class PillChoice: NSView {
    private(set) var buttons: [PillButton] = []
    var selected = 0 { didSet { for (i, b) in buttons.enumerated() { b.prominent = i == selected } } }
    var onChange: ((Int) -> Void)?
    init(_ items: [(String, String)]) {
        super.init(frame: .zero)
        for (i, (t, s)) in items.enumerated() {
            let b = PillButton(t, symbol: s) { [weak self] in
                guard let self, self.selected != i else { return }
                self.selected = i
                self.onChange?(i)
            }
            buttons.append(b)
            addSubview(b)
        }
        selected = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    var preferredWidth: CGFloat { buttons.reduce(0) { $0 + $1.preferredWidth } + CGFloat(max(0, buttons.count - 1)) * 4 + 8 }
    override func layout() {
        super.layout()
        var x: CGFloat = 4
        for b in buttons { b.frame = NSRect(x: x, y: 3, width: b.preferredWidth, height: bounds.height - 6); x += b.preferredWidth + 4 }
    }
}

final class PhotoGlobeWindow: ToolWindowController, MKMapViewDelegate {
    private static var shared: PhotoGlobeWindow?

    private let globeView = GlobeSceneView()
    /// Apple's map, for the Satellite style: made the first time it's wanted.
    private var mapView: MKMapView?
    private var map: MKMapView {
        if let m = mapView { return m }
        let m = MKMapView()
        m.delegate = self
        m.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
        m.showsCompass = true
        m.showsZoomControls = true
        m.isPitchEnabled = true
        m.isRotateEnabled = true
        m.isHidden = true
        m.register(PhotoPinView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier)
        m.register(ClusterPinView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        m.frame = globeView.frame
        root.addSubview(m, positioned: .above, relativeTo: globeView)
        mapView = m
        return m
    }
    private var pinsStale = true
    private var satellite = false
    private let header = CardView()
    private let titleLabel = makeLabel(size: 16, weight: .semibold)
    private let countLabel = makeLabel(size: 11.5, color: Theme.current.dimText)
    private let scopePopup = NSPopUpButton()
    private let placesCard = CardView()
    private let places = RowList()
    private let timeline = GlobeTimeline()
    private let card = GlobePhotoCard()
    private let spinner = NSProgressIndicator()
    private let bigTitle = NSTextField(labelWithString: "")
    private let bigSubtitle = NSTextField(labelWithString: "")
    private let yearLabel = NSTextField(labelWithString: "")
    private let hoverTip = NSTextField(labelWithString: "")
    private let search = NSSearchField().capsule()
    private var chips: [PillButton] = []
    private let modeChoice = PillChoice([("Place", "globe.americas.fill"), ("Look", "eye"), ("Color", "paintpalette.fill")])
    private let styleChoice = PillChoice([("Lights", "light.max"), ("Bars", "chart.bar.fill"), ("Towers", "building.2.fill"), ("Satellite", "map.fill")])
    private lazy var playButton = PillButton("Play the Years", symbol: "play.fill", prominent: true) { [weak self] in self?.togglePlay() }
    private lazy var journeyButton = PillButton("", symbol: "airplane") { [weak self] in self?.toggleJourney() }
    private lazy var rhymeButton = PillButton("", symbol: "point.3.connected.trianglepath.dotted") { [weak self] in self?.toggleRhymes() }
    private lazy var placeButton = PillButton("", symbol: "mappin.and.ellipse") { [weak self] in self?.placePhotos() }
    private lazy var globeButton = PillButton("", symbol: "arrow.up.left.and.arrow.down.right") { [weak self] in self?.flyToGlobe() }

    private var photos: [GlobePhoto] = []
    private var shown: [GlobePhoto] = []
    private var placeRows: [(name: String, members: Set<URL>, count: Int, center: CLLocationCoordinate2D)] = []
    private var traits: [URL: PhotoTraits] = [:]
    private var rhymePairs: [(GlobePhoto, GlobePhoto, Double)] = []
    private var showingRhymes = false
    private var journey: [Int]?
    private var journeyTimer: Timer?
    private var playTimer: Timer?
    private var loadToken = 0
    private var folder: URL?
    private var glass: [(NSVisualEffectView, NSView)] = []
    private var titleShownAt = Date.distantPast

    static func show(folder: URL?) {
        let w = Perf.time("globe: window") { make() }
        w.load(folder: folder ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0])
    }

    static func show(photos: [GlobePhoto], title: String) {
        let w = make()
        w.folder = nil
        w.titleLabel.stringValue = title
        w.setPhotos(photos)
    }

    private static func make() -> PhotoGlobeWindow {
        let w = shared ?? PhotoGlobeWindow()
        shared = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return w
    }

    init() {
        super.init(title: "Photo Globe", size: NSSize(width: 1280, height: 820), autosave: "OrbitPhotoGlobe")
        window?.backgroundColor = .black
        root.addSubview(globeView)
        globeView.nameFor = { [weak self] in self?.placeName(for: $0) }
        globeView.onPick = { [weak self] p, sibs in
            guard let self else { return }
            Haptics.shared.snap()
            self.card.show(p, siblings: sibs, place: self.placeName(for: p))
            self.root.needsLayout = true
        }
        globeView.onHover = { [weak self] text, pt in self?.hover(text, pt) }
        globeView.onInteract = { [weak self] in self?.hideTitle() }

        header.addSubview(titleLabel)
        header.addSubview(countLabel)
        header.addSubview(scopePopup)
        header.addSubview(spinner)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        scopePopup.controlSize = .small
        scopePopup.target = self
        scopePopup.action = #selector(scopeChosen)
        placesCard.title = "Places"
        placesCard.symbol = "mappin.and.ellipse"
        placesCard.addSubview(places)
        places.rowHeight = 38
        places.onSelect = { [weak self] i in self?.rowChosen(i) }
        timeline.onChange = { [weak self] in self?.applyFilters() }
        card.isHidden = true
        card.nameFor = { [weak self] in self?.placeName(for: $0) }
        card.onClose = { [weak self] in self?.card.isHidden = true; self?.mapView?.selectedAnnotations.forEach { self?.mapView?.deselectAnnotation($0, animated: true) } }

        // The big quiet title over the planet, as it opens.
        bigTitle.font = NSFont.systemFont(ofSize: 50, weight: .ultraLight)
        bigTitle.textColor = NSColor.white.withAlphaComponent(0.92)
        bigTitle.alignment = .center
        bigSubtitle.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        bigSubtitle.textColor = NSColor.white.withAlphaComponent(0.72)
        bigSubtitle.alignment = .center
        for l in [bigTitle, bigSubtitle] {
            l.wantsLayer = true
            l.shadow = { let s = NSShadow(); s.shadowBlurRadius = 12; s.shadowColor = NSColor(red: 0.2, green: 0.35, blue: 1, alpha: 0.9); return s }()
        }
        yearLabel.font = NSFont.systemFont(ofSize: 64, weight: .thin)
        yearLabel.textColor = NSColor.white.withAlphaComponent(0.9)
        yearLabel.alignment = .center
        yearLabel.isHidden = true
        yearLabel.wantsLayer = true
        yearLabel.shadow = bigTitle.shadow
        hoverTip.font = Theme.font(11.5, .semibold)
        hoverTip.textColor = .white
        hoverTip.drawsBackground = true
        hoverTip.backgroundColor = NSColor(white: 0.05, alpha: 0.78)
        hoverTip.wantsLayer = true
        hoverTip.layer?.cornerRadius = 7
        hoverTip.isHidden = true

        search.placeholderString = "Search: mountains, lake, snow, New York, 2025…"
        search.target = self
        search.action = #selector(searchChanged)
        search.sendsSearchStringImmediately = false
        search.sendsWholeSearchString = false

        modeChoice.onChange = { [weak self] i in self?.modeChanged(i) }
        styleChoice.onChange = { [weak self] i in self?.styleChanged(i) }
        playButton.toolTip = "Play the years: watch your photos light up where and when they were made"
        journeyButton.toolTip = "Journey: fly from trip to trip in order"
        rhymeButton.toolTip = "Photos that rhyme: look-alike photos made far apart"
        placeButton.toolTip = "Place Photos: add locations to photos that have none"
        globeButton.toolTip = "Whole globe"

        for v in [header, placesCard, timeline, card, modeChoice, styleChoice, playButton, journeyButton, rhymeButton, placeButton, globeButton, search,
                  bigTitle, bigSubtitle, yearLabel, hoverTip] as [NSView] {
            v.wantsLayer = true
            root.addSubview(v)
        }
        for v in [header, placesCard, timeline, modeChoice, styleChoice, journeyButton, rhymeButton, placeButton, globeButton] as [NSView] {
            let fx = NSVisualEffectView()
            fx.material = .hudWindow
            fx.blendingMode = .withinWindow
            fx.state = .active
            fx.wantsLayer = true
            fx.layer?.cornerRadius = v is PillButton || v is PillChoice ? 15 : 14
            fx.layer?.masksToBounds = true
            root.addSubview(fx, positioned: .below, relativeTo: v)
            glass.append((fx, v))
        }
        rebuildScopeMenu()
        titleLabel.stringValue = "Photo Globe"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func windowWillClose(_ notification: Notification) {
        journeyTimer?.invalidate(); journey = nil
        stopPlay()
    }

    // MARK: Loading

    private func rebuildScopeMenu() {
        scopePopup.removeAllItems()
        let pics = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        scopePopup.addItem(withTitle: "Pictures")
        scopePopup.lastItem?.representedObject = pics
        if let cur = AppDelegate.shared?.windows.first?.activePane.currentURL, cur.isFileURL, cur != pics {
            scopePopup.addItem(withTitle: "Current Folder: \(cur.lastPathComponent)")
            scopePopup.lastItem?.representedObject = cur
        }
        if let f = folder, f != pics {
            scopePopup.addItem(withTitle: f.lastPathComponent)
            scopePopup.lastItem?.representedObject = f
            scopePopup.select(scopePopup.lastItem)
        }
        scopePopup.menu?.addItem(.separator())
        scopePopup.addItem(withTitle: "Choose Folder…")
    }

    @objc private func scopeChosen() {
        if let u = scopePopup.selectedItem?.representedObject as? URL { load(folder: u); return }
        guard let w = window else { return }
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = false
        o.beginSheetModal(for: w) { [weak self] r in if r == .OK, let u = o.url { self?.load(folder: u) } else { self?.rebuildScopeMenu() } }
    }

    /// Photos here without a location: match them to your other photos by time, or pick a place.
    private func placePhotos() {
        guard let f = folder else { return }
        PlacePhotosWindow.show(folder: f) { [weak self] in
            // Spotlight needs a moment to see the new locations.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if let f = self?.folder { self?.load(folder: f) } }
        }
    }

    /// Spotlight knows where most photos were taken; anything it hasn't indexed (cards, new folders) is read directly.
    func load(folder f: URL) {
        folder = f
        rebuildScopeMenu()
        titleLabel.stringValue = FileManager.default.displayName(atPath: f.path)
        countLabel.stringValue = "Finding photos with a location…"
        spinner.startAnimation(nil)
        loadToken += 1
        let token = loadToken
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // What was here last time shows at once; Spotlight's answer follows and replaces it only if something changed.
            let cached = GlobeFolderCache.load(f)
            if let cached, !cached.isEmpty {
                DispatchQueue.main.async {
                    guard let self, self.loadToken == token else { return }
                    Perf.time("globe: setPhotos from cache (\(cached.count))") { self.setPhotos(cached) }
                }
            }
            var found = Perf.time("globe: spotlight + places") { PhotoGlobeWindow.spotlight(in: f) }
            if found.isEmpty { found = PhotoGlobeWindow.scan(f) { n in DispatchQueue.main.async { self?.countLabel.stringValue = "Reading… \(n) photos checked" } } }
            let same = cached.map { c in Self.signature(c) == Self.signature(found) } ?? false
            if !same { GlobeFolderCache.save(f, found) }
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                self.spinner.stopAnimation(nil)
                if same { return }
                Perf.time("globe: setPhotos (\(found.count))") { self.setPhotos(found) }
            }
        }
    }

    /// Enough to tell whether two lists of photos would draw the same globe.
    static func signature(_ ps: [GlobePhoto]) -> [String] {
        ps.map { "\($0.url.path)|\($0.lat)|\($0.lon)|\($0.date.timeIntervalSince1970)|\($0.place ?? "")|\($0.city ?? "")|\($0.region ?? "")|\($0.country ?? "")" }.sorted()
    }

    static func spotlight(in folder: URL) -> [GlobePhoto] {
        // NSMetadataQuery needs a run loop; a short synchronous mdfind is simpler off the main thread.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", folder.path, "kMDItemLatitude == * && kMDItemContentTypeTree == public.image"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let paths = Array(out.split(separator: "\n").map(String.init).prefix(60_000))
        var slots = [GlobePhoto?](repeating: nil, count: paths.count)
        let lock = NSLock()
        // Spotlight doesn't index the spot's own name; it's read from the file (once; then remembered) while the set is small.
        let readNames = paths.count < 20_000
        DispatchQueue.concurrentPerform(iterations: (paths.count + 31) / 32) { k in
            for i in (k * 32)..<min(paths.count, k * 32 + 32) {
                let path = paths[i]
                guard let item = MDItemCreate(nil, path as CFString),
                      let la = MDItemCopyAttribute(item, kMDItemLatitude) as? Double, let lo = MDItemCopyAttribute(item, kMDItemLongitude) as? Double else { continue }
                let d = (MDItemCopyAttribute(item, kMDItemContentCreationDate) as? Date) ?? Date.distantPast
                var g = GlobePhoto(url: URL(fileURLWithPath: path), lat: la, lon: lo, date: d)
                g.city = MDItemCopyAttribute(item, kMDItemCity) as? String
                g.region = MDItemCopyAttribute(item, kMDItemStateOrProvince) as? String
                g.country = MDItemCopyAttribute(item, kMDItemCountry) as? String
                if readNames, let e = EmbeddedPlaceCache.get(path, read: { embeddedPlace(g.url) }) {
                    g.place = e.place; g.city = g.city ?? e.city; g.region = g.region ?? e.region; g.country = g.country ?? e.country
                }
                lock.lock(); slots[i] = g; lock.unlock()
            }
        }
        EmbeddedPlaceCache.save()
        return slots.compactMap { $0 }
    }

    /// Place names written into a photo: XMP (Iptc4xmpCore / photoshop), then legacy IPTC.
    static func embeddedPlace(_ url: URL) -> (place: String?, city: String?, region: String?, country: String?)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var place: String?, city: String?, region: String?, country: String?
        if let md = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            func tag(_ path: String) -> String? {
                guard let t = CGImageMetadataCopyTagWithPath(md, nil, path as CFString), let v = CGImageMetadataTagCopyValue(t) as? String,
                      !v.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return v
            }
            place = tag("Iptc4xmpCore:Location"); city = tag("photoshop:City"); region = tag("photoshop:State"); country = tag("photoshop:Country")
        }
        if city == nil || place == nil,
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], let iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] {
            place = place ?? iptc[kCGImagePropertyIPTCSubLocation] as? String
            city = city ?? iptc[kCGImagePropertyIPTCCity] as? String
            region = region ?? iptc[kCGImagePropertyIPTCProvinceState] as? String
            country = country ?? iptc[kCGImagePropertyIPTCCountryPrimaryLocationName] as? String
        }
        return place == nil && city == nil && region == nil && country == nil ? nil : (place, city, region, country)
    }

    static func scan(_ folder: URL, progress: (Int) -> Void) -> [GlobePhoto] {
        var res: [GlobePhoto] = []
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var n = 0
        for case let u as URL in e {
            guard let k = PhotoTypes.kind(u.pathExtension), k != .video else { continue }
            n += 1
            if n % 200 == 0 { progress(n) }
            if n > 40_000 { break }
            var s = Shot(id: u.path, name: u.lastPathComponent, files: [ShotFile(path: u.path, size: 0, kind: k)], date: .distantPast)
            let info = PhotoLibrary.capture(s)
            guard let la = info.lat, let lo = info.lon else { continue }
            s.date = info.date ?? .distantPast
            var g = GlobePhoto(url: u, lat: la, lon: lo, date: s.date)
            if let e = embeddedPlace(u) { g.place = e.place; g.city = e.city; g.region = e.region; g.country = e.country }
            res.append(g)
        }
        return res
    }

    private func setPhotos(_ p: [GlobePhoto]) {
        photos = p.filter { abs($0.lat) > 0.0001 || abs($0.lon) > 0.0001 }
        timeline.dates = photos.map(\.date).filter { $0 != .distantPast }
        traits = [:]
        rhymePairs = []
        showingRhymes = false
        rhymeButton.prominent = false
        globeView.setRhymes([])
        applyFilters()
        groupPlaces()
        globeView.frame(shown, animated: false, whole: true)
        showTitle()
        analyze()
    }

    /// Vision works out what's in each photo, in the background; Look, Color, search and rhymes use it.
    private func analyze() {
        let urls = photos.map(\.url)
        guard !urls.isEmpty else { return }
        let token = loadToken
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let t0 = CACurrentMediaTime()
            defer { Perf.log(String(format: "globe: looks + rhymes %.0f ms", (CACurrentMediaTime() - t0) * 1000)) }
            let t = PhotoLooks.analyze(urls) { d, n in
                DispatchQueue.main.async { guard let self, self.loadToken == token else { return }; self.countLabel.stringValue = "Looking at photos… \(d) of \(n)" }
            }
            let r = PhotoLooks.rhymes(self?.photos ?? [], t)
            DispatchQueue.main.async {
                guard let self, self.loadToken == token else { return }
                self.traits = t
                self.rhymePairs = r
                self.globeView.setTraits(t)
                self.updateCount()
                self.makeChips(PhotoLooks.suggestions(t))
                if !self.search.stringValue.isEmpty { self.applyFilters() }
            }
        }
    }

    /// A camera move made before the view is on screen is dropped, so wait for it.
    private func frameWhenReady(attempt: Int = 0) {
        guard let w = window, w.isVisible, w.occlusionState.contains(.visible) || attempt > 6, (mapView?.bounds.width ?? 0) > 10 || globeView.bounds.width > 10 else {
            if attempt < 30 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.frameWhenReady(attempt: attempt + 1) } }
            return
        }
        frameShown(animated: true)
    }

    /// Turns the globe to the photos: their middle, from far enough away to see them all.
    private func frameShown(animated: Bool) {
        guard !shown.isEmpty else { return }
        globeView.frame(shown, animated: animated, whole: true)
        guard satellite else { return }
        if shown.count < 5, let first = shown.first {
            map.setCamera(MKMapCamera(lookingAtCenter: first.coordinate, fromDistance: 60_000, pitch: 45, heading: 0), animated: animated)
            return
        }
        var x = 0.0, y = 0.0, z = 0.0
        for p in shown {
            let la = p.lat * .pi / 180, lo = p.lon * .pi / 180
            x += cos(la) * cos(lo); y += cos(la) * sin(lo); z += sin(la)
        }
        let center = CLLocationCoordinate2D(latitude: atan2(z, (x * x + y * y).squareRoot()) * 180 / .pi, longitude: atan2(y, x) * 180 / .pi)
        let c = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let far = shown.map { c.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) }.sorted()
        let reach = far[min(far.count - 1, Int(Double(far.count) * 0.9))]
        map.setCamera(MKMapCamera(lookingAtCenter: center, fromDistance: min(24_000_000, max(80_000, reach * 3.2)), pitch: 0, heading: 0), animated: animated)
    }

    /// What to call where a photo was taken: its own names first, then a looked-up city.
    func placeName(for p: GlobePhoto) -> String? {
        let area = p.city ?? PlaceNames.shared.name(for: p.cell)?.city
        if let spot = p.place, spot != area { return [spot, area ?? p.region].compactMap { $0 }.joined(separator: ", ") }
        if let area { return [area, p.region ?? PlaceNames.shared.name(for: p.cell)?.country].compactMap { $0 }.joined(separator: ", ") }
        return nil
    }

    // MARK: Filters: time range and search

    private func applyFilters() {
        let r = timeline.range
        shown = photos.filter { r == nil || ($0.date >= r!.lowerBound && $0.date <= r!.upperBound) }
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        var hits: Set<URL>?
        if !q.isEmpty {
            hits = Set(shown.filter { PhotoLooks.matches(q, $0, traits[$0.url], place: placeName(for: $0)) }.map(\.url))
        }
        globeView.setPhotos(shown, highlight: hits)
        lastHits = hits
        pinsStale = true
        if satellite { syncPins() }
        updateCount(matches: hits?.count)
    }

    private var lastHits: Set<URL>?
    /// The map's pins (each with a thumbnail), made only while the map is showing.
    private func syncPins() {
        guard pinsStale else { return }
        pinsStale = false
        map.removeAnnotations(map.annotations)
        map.addAnnotations(shown.filter { lastHits?.contains($0.url) ?? true }.map(PhotoAnnotation.init))
    }

    private func updateCount(matches: Int? = nil) {
        let cells = Set(shown.map(\.cell)).count
        var s = shown.isEmpty ? (photos.isEmpty ? "No photos with a location here" : "No photos in this time range")
            : "\(shown.count) photo\(shown.count == 1 ? "" : "s") · \(cells) place\(cells == 1 ? "" : "s")"
        if timeline.range != nil { s += " · filtered by time" }
        if let m = matches { s = "\(m) match\(m == 1 ? "" : "es") · " + s }
        countLabel.stringValue = s
    }

    @objc private func searchChanged() {
        applyFilters()
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let found = lastHits else { return }
        let hits = shown.filter { found.contains($0.url) }
        if hits.isEmpty { NSSound.beep() } else if globeView.mode == .place { globeView.frame(hits) }
        if traits.isEmpty { ToastCenter.shared.show("Still looking at your photos; place and year searches work now", symbol: "sparkles") }
    }

    private func makeChips(_ words: [String]) {
        chips.forEach { $0.removeFromSuperview() }
        glass.removeAll { g in if g.1 is PillButton, chips.contains(where: { $0 === g.1 }) { g.0.removeFromSuperview(); return true }; return false }
        chips = words.prefix(4).map { w in
            let b = PillButton(w, symbol: nil) { [weak self] in
                guard let self else { return }
                self.search.stringValue = self.search.stringValue == w ? "" : w
                self.searchChanged()
            }
            root.addSubview(b)
            let fx = NSVisualEffectView()
            fx.material = .hudWindow; fx.blendingMode = .withinWindow; fx.state = .active
            fx.wantsLayer = true; fx.layer?.cornerRadius = 14; fx.layer?.masksToBounds = true
            root.addSubview(fx, positioned: .below, relativeTo: b)
            glass.append((fx, b))
            return b
        }
        root.needsLayout = true
    }

    // MARK: Title, year, hover

    private func showTitle() {
        let name = titleLabel.stringValue.uppercased()
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.kern: 16, .font: NSFont.systemFont(ofSize: 50, weight: .ultraLight), .foregroundColor: NSColor.white.withAlphaComponent(0.92),
                                                    .paragraphStyle: para]
        bigTitle.attributedStringValue = NSAttributedString(string: name, attributes: attrs)
        let dates = photos.map(\.date).filter { $0 != .distantPast }
        let df = DateFormatter(); df.dateStyle = .long
        let countries = Set(photos.compactMap { $0.country }).count
        let regions = Set(photos.compactMap { $0.region }).count
        var parts = ["\(photos.count.formatted()) photographs"]
        if let first = dates.min() { parts[0] += " since \(df.string(from: first))" }
        if regions > 1 { parts.append("\(regions) states") }
        if countries > 1 { parts.append("\(countries) countries") }
        bigSubtitle.stringValue = photos.isEmpty ? "No photos with a location here yet" : parts.joined(separator: "  ·  ")
        titleShownAt = Date()
        for l in [bigTitle, bigSubtitle] { l.isHidden = false; l.alphaValue = 0; NSAnimationContext.runAnimationGroup { $0.duration = 1.2; l.animator().alphaValue = 1 } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.hideTitle() }
    }

    private func hideTitle() {
        guard !bigTitle.isHidden, Date().timeIntervalSince(titleShownAt) > 0.8 else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.8; bigTitle.animator().alphaValue = 0; bigSubtitle.animator().alphaValue = 0 }) { [weak self] in
            self?.bigTitle.isHidden = true; self?.bigSubtitle.isHidden = true
        }
    }

    private func hover(_ text: String?, _ p: NSPoint) {
        guard let text, !satellite else { hoverTip.isHidden = true; return }
        hoverTip.stringValue = "  " + text + "  "
        let s = hoverTip.intrinsicContentSize
        let flippedY = root.bounds.height - p.y
        hoverTip.frame = NSRect(x: min(p.x + 14, root.bounds.width - s.width - 8), y: flippedY + 14, width: s.width, height: s.height + 4)
        hoverTip.isHidden = false
        NSCursor.pointingHand.set()
    }

    // MARK: Modes and styles

    private func modeChanged(_ i: Int) {
        let m: GlobeSceneView.Mode = [.place, .look, .color][i]
        stopJourney(); stopPlay()
        if m != .place, satellite { styleChoice.selected = 0; styleChanged(0) }
        globeView.setMode(m)
        if m != .place, traits.isEmpty { ToastCenter.shared.show("Looking at your photos first — Look and Color fill in as soon as that's done", symbol: "sparkles") }
        card.isHidden = true
        root.needsLayout = true
    }

    private func styleChanged(_ i: Int) {
        let sat = i == 3
        if sat != satellite {
            satellite = sat
            map.isHidden = !sat
            globeView.isHidden = sat
            if sat {
                syncPins()
                let t = globeView.cameraTarget
                map.camera = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: t.lat, longitude: t.lon),
                                         fromDistance: max(20_000, (t.dist - 1) * 6_371_000 * 1.6), pitch: 0, heading: 0)
            }
        }
        if !sat {
            globeView.style = [.lights, .bars, .towers][i]
            // Towers are worth seeing up close: go to where the most photos stand near each other.
            if i == 2, globeView.cameraTarget.dist > 1.6, let spot = busiestRegion() {
                globeView.fly(to: spot.latitude - 3, spot.longitude, dist: 1.17)
            }
        }
        root.needsLayout = true
    }

    /// The place with the most photos within ~700 km.
    private func busiestRegion() -> CLLocationCoordinate2D? {
        placeRows.max { a, b in
            func near(_ c: CLLocationCoordinate2D) -> Int {
                placeRows.filter { LocationMatcher.distanceKm(c.latitude, c.longitude, $0.center.latitude, $0.center.longitude) < 700 }.reduce(0) { $0 + $1.count }
            }
            return near(a.center) < near(b.center)
        }?.center
    }

    // MARK: Places and rhymes

    private func groupPlaces() {
        var byCell: [String: [GlobePhoto]] = [:]
        for p in photos { byCell[p.cell, default: []].append(p) }
        let cache = PlaceNames.shared
        placeRows = []
        refreshPlaceRows(byCell)
        // Name the busiest unnamed places first; Apple limits how fast places can be looked up.
        let todo = byCell.filter { $0.value.contains { $0.city == nil } }.sorted { $0.value.count > $1.value.count }.map(\.key)
            .filter { cache.name(for: $0) == nil }.prefix(60)
        cache.lookUp(Array(todo), center: { k in
            let ps = byCell[k]!
            return CLLocation(latitude: ps.map(\.lat).reduce(0, +) / Double(ps.count), longitude: ps.map(\.lon).reduce(0, +) / Double(ps.count))
        }) { [weak self] in self?.refreshPlaceRows(byCell) }
    }

    private var placeRowsUI: [RowList.Row] = []
    private func refreshPlaceRows(_ byCell: [String: [GlobePhoto]]) {
        // One row per park or city (from the photos' own names, else looked up), busiest first.
        struct Group { var title: String; var region: String?; var members: Set<URL> = []; var lat = 0.0; var lon = 0.0; var spots: [String: Int] = [:] }
        var groups: [String: Group] = [:]
        for (k, ps) in byCell {
            for p in ps {
                let looked = PlaceNames.shared.name(for: k)
                let title = p.city ?? looked?.city ?? String(format: "Near %.1f°, %.1f°", p.lat, p.lon)
                let region = p.city != nil ? (p.region ?? p.country) : looked?.country
                let key = title + "|" + (region ?? "")
                var g = groups[key] ?? Group(title: title, region: region)
                g.members.insert(p.url)
                g.lat += p.lat; g.lon += p.lon
                if let spot = p.place, spot != title { g.spots[spot, default: 0] += 1 }
                groups[key] = g
            }
        }
        let sorted = groups.values.sorted { $0.members.count != $1.members.count ? $0.members.count > $1.members.count : $0.title < $1.title }
        placeRows = sorted.map { g in
            (g.title, g.members, g.members.count, CLLocationCoordinate2D(latitude: g.lat / Double(g.members.count), longitude: g.lon / Double(g.members.count)))
        }
        placeRowsUI = sorted.map { g in
            let spots = g.spots.sorted { $0.value > $1.value }.prefix(2).map(\.key)
            let sub = spots.isEmpty ? (g.region ?? "") : spots.joined(separator: " · ") + (g.region.map { " — \($0)" } ?? "")
            return RowList.Row(icon: OrbitIcons.chip(symbol: "mappin.circle.fill"),
                               title: g.title, subtitle: sub, trailing: "\(g.members.count)")
        }
        if !showingRhymes { places.rows = placeRowsUI }
        root.needsLayout = true
    }

    private func rowChosen(_ i: Int) {
        if showingRhymes { showRhyme(i) } else { flyToPlace(i) }
    }

    private func flyToPlace(_ i: Int) {
        guard placeRows.indices.contains(i) else { return }
        stopJourney()
        if globeView.mode != .place { modeChoice.selected = 0; modeChanged(0) }
        let members = shown.filter { placeRows[i].members.contains($0.url) }
        if satellite {
            let anns = map.annotations.compactMap { $0 as? PhotoAnnotation }.filter { placeRows[i].members.contains($0.photo.url) }
            if anns.count > 1 { map.showAnnotations(anns, animated: true) }
            else { map.setCamera(MKMapCamera(lookingAtCenter: placeRows[i].center, fromDistance: 400_000, pitch: 30, heading: 0), animated: true) }
        } else {
            let c = placeRows[i].center
            globeView.fly(to: c.latitude - (globeView.style == .towers ? 1.4 : 0.6), c.longitude, dist: globeView.style == .towers ? 1.09 : 1.11)
        }
        if let best = members.max(by: { $0.date < $1.date }) { card.show(best, siblings: members, place: placeName(for: best)); root.needsLayout = true }
    }

    private func toggleRhymes() {
        showingRhymes.toggle()
        rhymeButton.prominent = showingRhymes
        if showingRhymes {
            guard !rhymePairs.isEmpty else {
                showingRhymes = false; rhymeButton.prominent = false
                ToastCenter.shared.show(traits.isEmpty ? "Still looking at your photos — try again in a moment" : "No look-alike photos far apart yet", symbol: "sparkles")
                return
            }
            if globeView.mode != .place { modeChoice.selected = 0; modeChanged(0) }
            globeView.setRhymes(rhymePairs.map { ($0.0, $0.1) })
            placesCard.title = "Photos That Rhyme"
            placesCard.symbol = "point.3.connected.trianglepath.dotted"
            let miles = Locale.current.measurementSystem == .us
            places.rows = rhymePairs.map { a, b, km in
                let d = miles ? "\(Int(km * 0.621371).formatted()) mi" : "\(Int(km).formatted()) km"
                let na = a.city ?? placeName(for: a) ?? "Here", nb = b.city ?? placeName(for: b) ?? "There"
                return RowList.Row(icon: OrbitIcons.chip(symbol: "eye"),
                                   title: na, subtitle: "↔ \(nb) · \(d) apart", trailing: "")
            }
            places.selected = -1
            globeView.flyToGlobe()
        } else {
            globeView.setRhymes([])
            placesCard.title = "Places"
            placesCard.symbol = "mappin.and.ellipse"
            places.rows = placeRowsUI
        }
        root.needsLayout = true
    }

    private func showRhyme(_ i: Int) {
        guard rhymePairs.indices.contains(i) else { return }
        let (a, b, _) = rhymePairs[i]
        let mid = Geo.latLon(Geo.point(a.lat, a.lon) + Geo.point(b.lat, b.lon))
        let ang = acos(max(-1, min(1, Double(simd_dot(Geo.point(a.lat, a.lon), Geo.point(b.lat, b.lon))))))
        globeView.fly(to: mid.0, mid.1, dist: min(3.6, 1.4 + ang * 1.4))
        card.show(a, siblings: [a, b], place: placeName(for: a))
        root.needsLayout = true
    }

    private func flyToGlobe() {
        stopJourney()
        card.isHidden = true
        if satellite {
            map.setCamera(MKMapCamera(lookingAtCenter: map.centerCoordinate, fromDistance: 24_000_000, pitch: 0, heading: 0), animated: true)
        } else {
            globeView.flyToGlobe()
            showTitle()
        }
    }

    // MARK: Play the years

    private func togglePlay() {
        if playTimer != nil { stopPlay(); return }
        let dates = shown.map(\.date).filter { $0 != .distantPast }.sorted()
        guard let first = dates.first, let last = dates.last, last > first else { NSSound.beep(); return }
        stopJourney()
        if globeView.mode != .place { modeChoice.selected = 0; modeChanged(0) }
        if satellite { styleChoice.selected = 0; styleChanged(0) }
        hideTitle()
        card.isHidden = true
        globeView.frame(shown, whole: true)
        playButton.title = "Stop"
        playButton.symbol = "stop.fill"
        root.needsLayout = true
        let span = last.timeIntervalSince(first)
        let years = span / (365.25 * 86_400)
        let duration = max(9, min(32, years * 3.2))
        let start = Date()
        yearLabel.isHidden = false
        yearLabel.alphaValue = 1
        // Hold a moment on the empty planet, then let the photos light up in order.
        globeView.setTime(first.addingTimeInterval(-1))
        let ym = DateFormatter(); ym.dateFormat = years < 1.5 ? "MMMM yyyy" : "yyyy"
        playTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let f = Date().timeIntervalSince(start) / duration
            let now = first.addingTimeInterval(span * min(1, max(0, f)))
            self.globeView.setTime(now)
            self.yearLabel.stringValue = ym.string(from: now)
            if f >= 1.15 { self.stopPlay() }
        }
    }

    private func stopPlay() {
        guard playTimer != nil else { return }
        playTimer?.invalidate(); playTimer = nil
        globeView.setTime(nil)
        playButton.title = "Play the Years"
        playButton.symbol = "play.fill"
        NSAnimationContext.runAnimationGroup({ $0.duration = 1; yearLabel.animator().alphaValue = 0 }) { [weak self] in self?.yearLabel.isHidden = true }
        root.needsLayout = true
    }

    // MARK: Journey

    /// Flies from place to place in date order, showing a photo from each stop.
    private func toggleJourney() {
        if journey != nil { stopJourney(); return }
        stopPlay()
        if globeView.mode != .place { modeChoice.selected = 0; modeChanged(0) }
        let ordered = shown.indices.sorted { shown[$0].date < shown[$1].date }
        var stops: [Int] = []
        for i in ordered where stops.last.map({ shown[$0].cell != shown[i].cell }) ?? true { stops.append(i) }
        guard stops.count >= 1 else { NSSound.beep(); return }
        journey = stops
        journeyButton.prominent = true
        hideTitle()
        nextStop(0)
    }

    private func nextStop(_ k: Int) {
        guard let stops = journey, k < stops.count else { stopJourney(); return }
        let p = shown[stops[k]]
        let same = shown.filter { $0.cell == p.cell }
        if satellite {
            map.setCamera(MKMapCamera(lookingAtCenter: p.coordinate, fromDistance: 9_000_000, pitch: 0, heading: 0), animated: true)
            journeyTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
                guard let self, self.journey != nil else { return }
                self.map.setCamera(MKMapCamera(lookingAtCenter: p.coordinate, fromDistance: 25_000, pitch: 55, heading: Double(k * 37 % 360)), animated: true)
                self.card.show(p, siblings: same, place: self.placeName(for: p))
                self.journeyTimer = Timer.scheduledTimer(withTimeInterval: 3.2, repeats: false) { [weak self] _ in self?.nextStop(k + 1) }
            }
        } else {
            globeView.fly(to: p.lat - 0.6, p.lon, dist: 1.1, duration: 3.0)
            journeyTimer = Timer.scheduledTimer(withTimeInterval: 2.4, repeats: false) { [weak self] _ in
                guard let self, self.journey != nil else { return }
                self.card.show(p, siblings: same, place: self.placeName(for: p))
                self.root.needsLayout = true
                self.journeyTimer = Timer.scheduledTimer(withTimeInterval: 3.4, repeats: false) { [weak self] _ in self?.nextStop(k + 1) }
            }
        }
    }

    private func stopJourney() {
        journeyTimer?.invalidate()
        journey = nil
        journeyButton.prominent = false
    }

    static func debugPickCheck() -> (tried: Int, ok: Int)? { shared?.globeView.debugPickCheck() }
    static var debugSettled: Bool { shared?.globeView.isFlying == false }

    /// For timing runs: hover picks across the globe, and frames drawn while it turns.
    static func debugPerf(report: @escaping (String, [Double]) -> Void) {
        guard let w = shared else { return }
        let g = w.globeView, b = g.bounds
        var v: [Double] = []
        for k in 0..<40 {
            let p = NSPoint(x: b.midX + CGFloat(k % 8 - 4) * b.width * 0.05, y: b.midY + CGFloat(k / 8 - 2) * b.height * 0.06)
            let t = CACurrentMediaTime(); _ = g.pick(p); v.append((CACurrentMediaTime() - t) * 1000)
        }
        report("globe: hover pick", v)
        let c = g.debugPickCheck()
        Perf.log("globe: pick check \(c.ok) of \(c.tried) prints found where they're drawn")
        let f0 = g.framesDrawn
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Perf.log("globe: \(Double(g.framesDrawn - f0) / 2) frames/s while idle-spinning") }
    }

    /// For the snapshot tool: open the busiest place's photo card.
    static func debugSelectFirst() {
        guard let w = shared, let row = w.placeRows.first else { return }
        let members = w.shown.filter { row.members.contains($0.url) }
        guard let p = members.max(by: { $0.date < $1.date }) else { return }
        w.card.show(p, siblings: members, place: w.placeName(for: p))
        w.root.needsLayout = true
    }

    /// For the snapshot tool: `--globe-mode look|color`, `--globe-style bars|towers|satellite`, `--globe-rhymes`, `--globe-play`.
    static func debugApply(_ args: [String]) {
        guard let w = shared else { return }
        func val(_ k: String) -> String? { args.firstIndex(of: k).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        if let s = val("--globe-style"), let i = ["lights", "bars", "towers", "satellite"].firstIndex(of: s) { w.styleChoice.selected = i; w.styleChanged(i) }
        if let m = val("--globe-mode"), let i = ["place", "look", "color"].firstIndex(of: m) { w.modeChoice.selected = i; w.modeChanged(i) }
        if let q = val("--globe-search") { w.search.stringValue = q; w.searchChanged() }
        if args.contains("--globe-rhymes") { w.toggleRhymes() }
        if args.contains("--globe-play") { w.togglePlay() }
        if let d = val("--globe-zoom").flatMap(Double.init) { let t = w.globeView.cameraTarget; w.globeView.fly(to: t.lat, t.lon, dist: d, duration: 0.6) }
    }
    static var debugCounts: (photos: Int, prints: Int, ring: Int, atlas: Bool, traits: Int)? {
        guard let w = shared else { return nil }
        let s = w.globeView.debugState
        return (s.photos, s.prints, s.ring, s.atlas, w.traits.count)
    }

    // MARK: Map (Satellite)

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if let c = annotation as? MKClusterAnnotation {
            return mapView.dequeueReusableAnnotationView(withIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier, for: c)
        }
        if annotation is PhotoAnnotation {
            return mapView.dequeueReusableAnnotationView(withIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier, for: annotation)
        }
        return nil
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        Haptics.shared.snap()
        if let c = view.annotation as? MKClusterAnnotation {
            let members = c.memberAnnotations.compactMap { $0 as? PhotoAnnotation }
            mapView.showAnnotations(members, animated: true)
            if let best = members.max(by: { $0.photo.date < $1.photo.date }) {
                card.show(best.photo, siblings: members.map(\.photo), place: placeName(for: best.photo))
            }
            mapView.deselectAnnotation(c, animated: false)
        } else if let a = view.annotation as? PhotoAnnotation {
            card.show(a.photo, siblings: shown.filter { $0.cell == a.photo.cell }, place: placeName(for: a.photo))
        }
        root.needsLayout = true
    }

    // MARK: Layout

    override func layoutContent(_ b: NSRect) {
        let left: CGFloat = 332
        globeView.frame = b
        globeView.leftInset = left
        mapView?.frame = b
        header.frame = NSRect(x: 16, y: 40, width: 300, height: 86)
        titleLabel.frame = NSRect(x: 16, y: 12, width: 240, height: 22)
        spinner.frame = NSRect(x: 270, y: 14, width: 16, height: 16)
        countLabel.frame = NSRect(x: 16, y: 34, width: 270, height: 16)
        scopePopup.frame = NSRect(x: 12, y: 54, width: 276, height: 24)
        placesCard.frame = NSRect(x: 16, y: header.frame.maxY + 10, width: 300,
                                  height: min(CGFloat(max(1, places.rows.count)) * places.rowHeight + 58, min(460, b.height - header.frame.maxY - 140)))
        places.frame = NSRect(x: 8, y: 38, width: placesCard.frame.width - 16, height: placesCard.frame.height - 46)
        timeline.frame = NSRect(x: left, y: b.height - 92, width: b.width - left - 16, height: 76)

        // Top right: play, then the quiet icon buttons.
        var x = b.width - 16
        for v in [globeButton, placeButton, rhymeButton, journeyButton] as [PillButton] {
            let w: CGFloat = 36
            x -= w
            v.frame = NSRect(x: x, y: 40, width: w, height: 30)
            x -= 6
        }
        x -= playButton.preferredWidth
        playButton.frame = NSRect(x: x, y: 40, width: playButton.preferredWidth, height: 30)

        // Top middle: what to see, and how.
        let mid = left + (x - 12 - left) / 2
        let mw = modeChoice.preferredWidth
        modeChoice.frame = NSRect(x: mid - mw / 2, y: 38, width: mw, height: 34)
        let sw = styleChoice.preferredWidth
        styleChoice.frame = NSRect(x: left + (b.width - 16 - left) / 2 - sw / 2, y: 78, width: sw, height: 34)
        styleChoice.isHidden = globeView.mode != .place
        if modeChoice.frame.maxX > x - 8 { modeChoice.frame.origin.x = max(left, x - 8 - mw) }

        // Bottom: search and suggestions above the timeline.
        let sy = timeline.frame.minY - 38
        search.frame = NSRect(x: left, y: sy + 3, width: 300, height: 26)
        var cx = search.frame.maxX + 8
        for c in chips {
            let w = c.preferredWidth
            c.isHidden = cx + w > b.width - 16
            c.frame = NSRect(x: cx, y: sy + 1, width: w, height: 28)
            cx += w + 6
        }

        // The title floats over the planet's middle.
        let cxm = left + (b.width - left) / 2
        bigTitle.frame = NSRect(x: cxm - 420, y: b.height / 2 - 52, width: 840, height: 64)
        bigSubtitle.frame = NSRect(x: cxm - 420, y: b.height / 2 + 14, width: 840, height: 20)
        yearLabel.frame = NSRect(x: cxm - 300, y: 118, width: 600, height: 80)

        card.frame = NSRect(x: b.width - 356, y: 84, width: 340, height: min((340 - 28) * 0.75 + 186, b.height - 84 - 150))
        for (fx, v) in glass { fx.frame = v.frame; fx.isHidden = v.isHidden }
    }
}

/// Country and city names for places, looked up once and remembered.
final class PlaceNames {
    static let shared = PlaceNames()
    struct Name: Codable { var country: String?; var city: String?; var display: String { [city, country].compactMap { $0 }.joined(separator: ", ") } }
    private var names: [String: Name] = [:]
    private let file = StateStore.directory.appendingPathComponent("Photo Desk/places.json")
    private let geocoder = CLGeocoder()
    private var busy = false

    init() {
        if let d = try? Data(contentsOf: file), let n = try? JSONDecoder().decode([String: Name].self, from: d) { names = n }
    }
    func name(for cell: String) -> Name? { names[cell] }

    func lookUp(_ cells: [String], center: @escaping (String) -> CLLocation, updated: @escaping () -> Void) {
        guard !busy, !cells.isEmpty else { return }
        busy = true
        var queue = cells
        func next() {
            guard let k = queue.first else {
                busy = false
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let d = try? JSONEncoder().encode(names) { try? d.write(to: file, options: .atomic) }
                updated()
                return
            }
            queue.removeFirst()
            geocoder.reverseGeocodeLocation(center(k)) { [weak self] marks, _ in
                if let m = marks?.first { self?.names[k] = Name(country: m.country, city: m.locality ?? m.administrativeArea ?? m.name) }
                if queue.count % 6 == 0 { updated() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { next() }
            }
        }
        next()
    }
}

/// Months along the bottom with how many photos each has; drag across to narrow the globe to that time.
final class GlobeTimeline: NSView {
    var dates: [Date] = [] { didSet { rebuild() } }
    private(set) var range: ClosedRange<Date>?
    var onChange: (() -> Void)?
    private var bins: [(start: Date, count: Int)] = []
    private var drag: (Int, Int)?
    override var isFlipped: Bool { true }

    /// Months, or days when everything falls within a couple of months.
    private var unit: Calendar.Component = .month

    private func rebuild() {
        range = nil
        drag = nil
        guard let lo = dates.min(), let hi = dates.max() else { bins = []; needsDisplay = true; return }
        let cal = Calendar.current
        unit = hi.timeIntervalSince(lo) < 62 * 86_400 ? .day : .month
        var start = unit == .day ? cal.startOfDay(for: lo) : lo.startOfMonth
        let end = unit == .day ? cal.startOfDay(for: hi) : hi.startOfMonth
        // At least a month of days, so a weekend trip doesn't fill the whole bar.
        if unit == .day, let early = cal.date(byAdding: .day, value: -30, to: end), early < start { start = early }
        var b: [(Date, Int)] = []
        var m = start
        while m <= end, b.count < 600 { b.append((m, 0)); m = cal.date(byAdding: unit, value: 1, to: m)! }
        for d in dates {
            let k = cal.dateComponents([unit], from: start, to: d).value(for: unit) ?? 0
            if b.indices.contains(k) { b[k].1 += 1 }
        }
        bins = b
        needsDisplay = true
    }

    private func bin(at x: CGFloat) -> Int {
        guard !bins.isEmpty else { return 0 }
        return max(0, min(bins.count - 1, Int((x - 12) / ((bounds.width - 24) / CGFloat(bins.count)))))
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { range = nil; drag = nil; needsDisplay = true; onChange?(); return }
        let i = bin(at: convert(event.locationInWindow, from: nil).x)
        drag = (i, i)
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let d = drag else { return }
        drag = (d.0, bin(at: convert(event.locationInWindow, from: nil).x))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let d = drag, !bins.isEmpty else { return }
        let a = min(d.0, d.1), b = max(d.0, d.1)
        let end = Calendar.current.date(byAdding: unit, value: 1, to: bins[b].start)!.addingTimeInterval(-1)
        range = bins[a].start...end
        Haptics.shared.snap()
        onChange?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let inner = NSRect(x: 12, y: 16, width: bounds.width - 24, height: bounds.height - 34)
        guard !bins.isEmpty else {
            ("No dates" as NSString).draw(at: NSPoint(x: 16, y: 12), withAttributes: [.font: Theme.font(11), .foregroundColor: t.dimText])
            return
        }
        let peak = CGFloat(max(1, bins.map(\.count).max()!))
        let w = inner.width / CGFloat(bins.count)
        let sel = drag.map { min($0.0, $0.1)...max($0.0, $0.1) }
        for (i, b) in bins.enumerated() where b.count > 0 {
            let h = max(2, inner.height * sqrt(CGFloat(b.count) / peak))
            let r = NSRect(x: inner.minX + CGFloat(i) * w + 0.5, y: inner.maxY - h, width: max(1, w - 1), height: h)
            if sel == nil || sel!.contains(i) { gradientFill(r, radius: min(2, w / 2), angle: 90) }
            else { roundedFill(r, t.foreground.withAlphaComponent(0.2), min(2, w / 2)) }
        }
        let df = DateFormatter(); df.dateFormat = unit == .day ? "MMM d" : "yyyy"
        var lastYear = ""
        let a: [NSAttributedString.Key: Any] = [.font: Theme.font(10, .medium), .foregroundColor: t.dimText]
        var lastX: CGFloat = -100
        for (i, b) in bins.enumerated() {
            let y = df.string(from: b.start)
            let x = inner.minX + CGFloat(i) * w
            if y != lastYear, x - lastX > (unit == .day ? 60 : 34) { (y as NSString).draw(at: NSPoint(x: x, y: inner.maxY + 3), withAttributes: a); lastX = x }
            lastYear = y
        }
        if range == nil, drag == nil {
            ("Drag across the bars to choose a time · double-click for all" as NSString).draw(at: NSPoint(x: inner.minX, y: 0), withAttributes: [.font: Theme.font(10), .foregroundColor: t.faintText])
        }
    }
}

extension Date {
    var startOfMonth: Date { Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: self))! }
}

/// The selected photo, large, with its place, date and neighbours.
final class GlobePhotoCard: CardView {
    var onClose: (() -> Void)?
    /// What to call a photo's place, so a neighbour picked from the strip gets its own name.
    var nameFor: ((GlobePhoto) -> String?)?
    private let image = NSImageView()
    private let place = makeLabel(size: 15, weight: .semibold)
    private let date = makeLabel(size: 11.5, color: Theme.current.dimText)
    private let strip = FlippedView()
    private var siblings: [GlobePhoto] = []
    private var current: GlobePhoto?
    private lazy var showButton = PillButton("Show in Orbit", symbol: "folder") { [weak self] in if let u = self?.current?.url { AppDelegate.shared?.reveal([u]) } }
    private lazy var openButton = PillButton("Open") { [weak self] in if let u = self?.current?.url { NSWorkspace.shared.open(u) } }
    private lazy var closeButton = HoverButton(symbol: "xmark", size: 10, target: self, action: #selector(close))

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.blendingMode = .withinWindow
        fx.state = .active
        fx.autoresizingMask = [.width, .height]
        addSubview(fx)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = 10
        image.layer?.masksToBounds = true
        // Long spot names ("Sunset Point (Thor's Hammer), Bryce Canyon National Park") get a second line.
        place.maximumNumberOfLines = 2
        place.cell?.wraps = true
        place.cell?.truncatesLastVisibleLine = true
        place.lineBreakMode = .byWordWrapping
        [image, place, date, strip, showButton, openButton, closeButton].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func close() { onClose?() }

    func show(_ p: GlobePhoto, siblings s: [GlobePhoto], place name: String?) {
        current = p
        siblings = Array(s.sorted { $0.date > $1.date }.prefix(12))
        isHidden = false
        place.stringValue = name ?? String(format: "%.3f°, %.3f°", p.lat, p.lon)
        let df = DateFormatter(); df.dateStyle = .long; df.timeStyle = .short
        date.stringValue = (p.date == .distantPast ? "" : df.string(from: p.date)) + (s.count > 1 ? "  ·  \(s.count) photos here" : "")
        image.image = nil
        if let img = ThumbCache.shared.image(p.url, px: 900, { [weak self] img in
            guard let self, self.current?.url == p.url, let img else { return }
            self.image.image = NSImage(cgImage: img, size: .zero)
        }) { image.image = NSImage(cgImage: img, size: .zero) }
        strip.subviews.forEach { $0.removeFromSuperview() }
        for sib in siblings {
            let b = ThumbButton(sib) { [weak self] in self?.show(sib, siblings: s, place: self?.nameFor?(sib) ?? name) }
            strip.addSubview(b)
        }
        needsLayout = true
        Anim.fade(self)
    }

    override func layout() {
        super.layout()
        subviews.first?.frame = bounds
        let w = bounds.width - 28
        closeButton.frame = NSRect(x: bounds.width - 32, y: 10, width: 22, height: 22)
        let twoLines = place.attributedStringValue.size().width > w - 4
        let ph: CGFloat = twoLines ? 40 : 22
        let ih = min(w * 0.75, bounds.height - 186 - (ph - 22))
        image.frame = NSRect(x: 14, y: 14, width: w, height: ih)
        place.frame = NSRect(x: 14, y: image.frame.maxY + 10, width: w, height: ph)
        date.frame = NSRect(x: 14, y: place.frame.maxY + 2, width: w, height: 16)
        strip.frame = NSRect(x: 14, y: date.frame.maxY + 10, width: w, height: 46)
        for (i, v) in strip.subviews.enumerated() { v.frame = NSRect(x: CGFloat(i) * 50, y: 0, width: 46, height: 46); v.isHidden = CGFloat(i + 1) * 50 > w }
        showButton.frame = NSRect(x: 14, y: bounds.height - 44, width: showButton.preferredWidth, height: 30)
        openButton.frame = NSRect(x: showButton.frame.maxX + 8, y: bounds.height - 44, width: openButton.preferredWidth, height: 30)
    }
}

private final class ThumbButton: NSView {
    private let photo: GlobePhoto
    private let run: () -> Void
    private var img: CGImage?
    init(_ p: GlobePhoto, run: @escaping () -> Void) {
        photo = p
        self.run = run
        super.init(frame: .zero)
        img = ThumbCache.shared.image(p.url, px: 400) { [weak self] i in self?.img = i; self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { Haptics.shared.snap(); run() }
    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).addClip()
        guard let img else { roundedFill(bounds, Theme.current.card, 8); return }
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let f = max(bounds.width / iw, bounds.height / ih)
        NSImage(cgImage: img, size: .zero).draw(in: NSRect(x: bounds.midX - iw * f / 2, y: bounds.midY - ih * f / 2, width: iw * f, height: ih * f))
    }
}
