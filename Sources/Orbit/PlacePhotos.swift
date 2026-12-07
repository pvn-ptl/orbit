import AppKit
import ImageIO
import MapKit
import OrbitCore
import SQLite3

// Place Photos: finds pictures without a location, suggests where each was taken by matching its capture
// time against known positions (phone photos in Lightroom's cloud library, and any geotagged photo
// Spotlight knows), lets you search for a place for the rest, and writes the location into the files.

// MARK: - Known positions

enum LocationTrack {
    /// Every known position, oldest first. Slow-ish (reads catalogs): call off the main thread.
    static func load() -> (points: [TrackPoint], sources: [String: Int]) {
        var pts: [TrackPoint] = []
        var sources: [String: Int] = [:]
        for cat in lightroomCatalogs() {
            let p = fromLightroom(cat)
            pts += p
            sources["Lightroom", default: 0] += p.count
        }
        let s = fromSpotlight()
        pts += s
        sources["geotagged", default: 0] += s.count
        pts.sort { $0.date < $1.date }
        return (pts, sources)
    }

    /// Lightroom (cloud) libraries keep a local catalog: <library>.lrlibrary/<id>/Managed Catalog.mcat.
    static func lightroomCatalogs() -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var roots = [home.appendingPathComponent("Pictures")]
        roots += (try? fm.contentsOfDirectory(at: home.appendingPathComponent("Pictures"), includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var out: [URL] = []
        for r in roots {
            for lib in (try? fm.contentsOfDirectory(at: r, includingPropertiesForKeys: nil)) ?? [] where lib.pathExtension == "lrlibrary" {
                for sub in (try? fm.contentsOfDirectory(at: lib, includingPropertiesForKeys: nil)) ?? [] {
                    let cat = sub.appendingPathComponent("Managed Catalog.mcat")
                    if fm.fileExists(atPath: cat.path), !out.contains(cat) { out.append(cat) }
                }
            }
        }
        return out
    }

    /// Reads a copy, so Lightroom's own use of the catalog is never disturbed.
    static func fromLightroom(_ catalog: URL) -> [TrackPoint] {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("orbit-lr-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        guard (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return [] }
        for ext in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: catalog.path + ext)
            if fm.fileExists(atPath: src.path) { try? fm.copyItem(at: src, to: tmp.appendingPathComponent("c.mcat" + ext)) }
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp.appendingPathComponent("c.mcat").path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return [] }
        defer { sqlite3_close(db) }
        let sql = "select r.content from revs r join docs d on d.winningRevSequence = r.sequence where instr(r.content, 'latitude') > 0"
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        var out: [TrackPoint] = []
        while sqlite3_step(st) == SQLITE_ROW {
            guard let p = sqlite3_column_blob(st, 0) else { continue }
            let n = Int(sqlite3_column_bytes(st, 0))
            let bytes = Array(UnsafeRawBufferPointer(start: p, count: n))
            if let t = LightroomCloudRecord.trackPoint(bytes) { out.append(t) }
        }
        return out
    }

    /// Geotagged pictures anywhere Spotlight looks.
    static func fromSpotlight() -> [TrackPoint] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["kMDItemLatitude == * && kMDItemContentTypeTree == public.image"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var res: [TrackPoint] = []
        let paths = out.split(separator: "\n").prefix(50_000)
        for path in paths {
            guard let item = MDItemCreate(nil, String(path) as CFString),
                  let la = MDItemCopyAttribute(item, kMDItemLatitude) as? Double, let lo = MDItemCopyAttribute(item, kMDItemLongitude) as? Double,
                  var d = MDItemCopyAttribute(item, kMDItemContentCreationDate) as? Date else { continue }
            // Spotlight's date can disagree with the camera's offset; read the file's own, as the photos being placed are read.
            if paths.count < 10_000, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: String(path)) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], let own = UnplacedFinder.captureDate(props).0 { d = own }
            res.append(TrackPoint(date: d, lat: la, lon: lo, city: MDItemCopyAttribute(item, kMDItemCity) as? String,
                                  region: MDItemCopyAttribute(item, kMDItemStateOrProvince) as? String,
                                  country: MDItemCopyAttribute(item, kMDItemCountry) as? String, source: "geotagged"))
        }
        return res
    }
}

// MARK: - Photos without a location

struct UnplacedPhoto {
    let url: URL
    /// The capture moment, when the photo records one (film scans usually don't).
    let date: Date?
    /// The photo's own clock offset was missing, so the Mac's time zone was assumed.
    let zoneGuessed: Bool
    var suggestion: PlaceSuggestion?
    var chosen: (lat: Double, lon: Double, place: String?, city: String?, region: String?, country: String?)?
}

enum UnplacedFinder {
    static func find(in folder: URL, progress: (Int) -> Void) -> [UnplacedPhoto] {
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var res: [UnplacedPhoto] = []
        var n = 0
        for case let u as URL in e {
            if u.hasDirectoryPath, u.lastPathComponent == "Screenshots" { e.skipDescendants(); continue }
            guard let k = PhotoTypes.kind(u.pathExtension), k != .video, !u.lastPathComponent.hasPrefix("Screenshot") else { continue }
            n += 1
            if n % 100 == 0 { progress(n) }
            if n > 5_000 { break }
            guard let src = CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { continue }
            if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any], gps[kCGImagePropertyGPSLatitude] != nil { continue }
            if k == .raw, let x = try? String(contentsOf: u.deletingPathExtension().appendingPathExtension("xmp"), encoding: .utf8), x.contains("GPSLatitude") { continue }
            let (date, guessed) = captureDate(props)
            res.append(UnplacedPhoto(url: u, date: date, zoneGuessed: guessed))
        }
        return res.sorted { ($0.date ?? .distantFuture, $0.url.path) < ($1.date ?? .distantFuture, $1.url.path) }
    }

    /// The camera's own record of when: DateTimeOriginal with its offset (else the Mac's time zone).
    static func captureDate(_ props: [CFString: Any]) -> (Date?, zoneGuessed: Bool) {
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        guard let s = exif?[kCGImagePropertyExifDateTimeOriginal] as? String else { return (nil, false) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        var guessed = false
        if let off = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String, let tz = zone(off) { f.timeZone = tz } else { f.timeZone = .current; guessed = true }
        return (f.date(from: s), guessed)
    }

    static func zone(_ off: String) -> TimeZone? {
        let s = off.replacingOccurrences(of: ":", with: "")
        guard s.count == 5, let h = Int(s.dropFirst().prefix(2)), let m = Int(s.suffix(2)) else { return nil }
        return TimeZone(secondsFromGMT: (s.hasPrefix("-") ? -1 : 1) * (h * 3600 + m * 60))
    }
}

// MARK: - Writing

enum LocationWriter {
    struct Item { let url: URL; let lat: Double; let lon: Double; let place: String?; let city: String?; let region: String?; let country: String? }

    /// The self-test turns ExifTool off to exercise the built-in writer.
    nonisolated(unsafe) static var useExifTool = true

    /// ExifTool writes every format safely (RAW included); Lightroom-friendly tools often bundle it.
    static var exiftool: String? {
        guard useExifTool else { return nil }
        return ["/opt/homebrew/bin/exiftool", "/usr/local/bin/exiftool", "/usr/local/LRTimelapse/exiftool", "/usr/bin/exiftool"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var backupFolder: URL {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return StateStore.directory.appendingPathComponent("Backups/locations-\(f.string(from: Date()))")
    }

    /// Backs each file up (an APFS clone: no extra space until it changes), then writes GPS and place names.
    static func write(_ items: [Item], progress: @escaping (Int) -> Void) -> (written: Int, failed: [(URL, String)]) {
        let fm = FileManager.default
        let backup = backupFolder
        try? fm.createDirectory(at: backup, withIntermediateDirectories: true)
        var failed: [(URL, String)] = []
        var ready: [Item] = []
        for it in items {
            var dest = backup.appendingPathComponent(it.url.deletingLastPathComponent().lastPathComponent).appendingPathComponent(it.url.lastPathComponent)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                dest = dest.deletingLastPathComponent().appendingPathComponent("\(it.url.deletingPathExtension().lastPathComponent) \(n).\(it.url.pathExtension)"); n += 1
            }
            do { try fm.copyItem(at: it.url, to: dest); ready.append(it) } catch { failed.append((it.url, "couldn't back it up: \(error.localizedDescription)")) }
        }
        var written = 0
        if let tool = exiftool {
            let r = viaExifTool(tool, ready)
            written = r.written; failed += r.failed
            progress(ready.count)
        } else {
            for (i, it) in ready.enumerated() {
                if let err = viaImageIO(it) { failed.append((it.url, err)) } else { written += 1 }
                progress(i + 1)
            }
        }
        // Spotlight picks changes up on its own; asking speeds it up so the globe sees them at once.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdimport")
        p.arguments = ready.map(\.url.path)
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        return (written, failed)
    }

    private static func viaExifTool(_ tool: String, _ items: [Item]) -> (written: Int, failed: [(URL, String)]) {
        guard !items.isEmpty else { return (0, []) }
        func q(_ s: String?) -> String { "\"" + (s ?? "").replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var csv = "SourceFile,EXIF:GPSLatitude,EXIF:GPSLatitudeRef,EXIF:GPSLongitude,EXIF:GPSLongitudeRef,EXIF:GPSVersionID,XMP-exif:GPSLatitude,XMP-exif:GPSLongitude,XMP-iptcCore:Location,XMP-photoshop:City,XMP-photoshop:State,XMP-photoshop:Country\n"
        for it in items {
            let g = GPSFormat.exif(it.lat, it.lon)
            csv += [q(it.url.path), String(format: "%.6f", g.lat), g.latRef, String(format: "%.6f", g.lon), g.lonRef, "2 3 0 0",
                    String(format: "%.6f", it.lat), String(format: "%.6f", it.lon), q(it.place), q(it.city), q(it.region), q(it.country)].joined(separator: ",") + "\n"
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-gps-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let csvURL = tmp.appendingPathComponent("gps.csv"), list = tmp.appendingPathComponent("files.txt")
        try? csv.write(to: csvURL, atomically: true, encoding: .utf8)
        try? items.map(\.url.path).joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        // -P keeps the files' dates; RAW files get the tags too (ExifTool writes them in place safely).
        p.arguments = ["-q", "-q", "-P", "-overwrite_original", "-charset", "filename=utf8", "-csv=\(csvURL.path)", "-@", list.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (0, items.map { ($0.url, "ExifTool didn't start") }) }
        let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var failed: [(URL, String)] = []
        for it in items where !hasGPS(it.url) { failed.append((it.url, msg.split(separator: "\n").first { $0.contains(it.url.lastPathComponent) }.map(String.init) ?? "not written")) }
        return (items.count - failed.count, failed)
    }

    /// Without ExifTool: JPEG, HEIC, PNG and TIFF are rewritten losslessly with ImageIO; RAW files get an XMP sidecar.
    private static func viaImageIO(_ it: Item) -> String? {
        if PhotoTypes.raw.contains(it.url.pathExtension.lowercased()) { return sidecar(it) }
        guard let src = CGImageSourceCreateWithURL(it.url as CFURL, nil), let type = CGImageSourceGetType(src) else { return "can't read it" }
        let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        let g = GPSFormat.exif(it.lat, it.lon)
        let gps: [(CFString, Any)] = [(kCGImagePropertyGPSLatitude, g.lat), (kCGImagePropertyGPSLatitudeRef, g.latRef),
                                      (kCGImagePropertyGPSLongitude, g.lon), (kCGImagePropertyGPSLongitudeRef, g.lonRef)]
        for (k, v) in gps { CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyGPSDictionary, k, v as CFTypeRef) }
        func set(_ ns: CFString, _ prefix: String, _ name: String, _ v: String?) {
            guard let v else { return }
            CGImageMetadataRegisterNamespaceForPrefix(meta, ns, prefix as CFString, nil)
            CGImageMetadataSetValueWithPath(meta, nil, "\(prefix):\(name)" as CFString, v as CFString)
        }
        set(kCGImageMetadataNamespaceIPTCCore, "Iptc4xmpCore", "Location", it.place)
        set(kCGImageMetadataNamespacePhotoshop, "photoshop", "City", it.city)
        set(kCGImageMetadataNamespacePhotoshop, "photoshop", "State", it.region)
        set(kCGImageMetadataNamespacePhotoshop, "photoshop", "Country", it.country)
        let tmp = it.url.deletingLastPathComponent().appendingPathComponent(".\(it.url.lastPathComponent).orbit-part")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil) else { return "this format can't be updated without ExifTool" }
        let opts: [CFString: Any] = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: true]
        var err: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(dest, src, opts as CFDictionary, &err) else {
            try? FileManager.default.removeItem(at: tmp)
            return "this format can't be updated without ExifTool"
        }
        do { _ = try FileManager.default.replaceItemAt(it.url, withItemAt: tmp) } catch { return error.localizedDescription }
        return nil
    }

    private static func sidecar(_ it: Item) -> String? {
        let x = it.url.deletingPathExtension().appendingPathExtension("xmp")
        if FileManager.default.fileExists(atPath: x.path) { return "has a sidecar already; install ExifTool to add the location to it" }
        func esc(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;") }
        let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
         <rdf:Description rdf:about="" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
          xmlns:Iptc4xmpCore="http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/"
          exif:GPSLatitude="\(GPSFormat.xmp(it.lat, positive: "N", negative: "S"))" exif:GPSLongitude="\(GPSFormat.xmp(it.lon, positive: "E", negative: "W"))"
          Iptc4xmpCore:Location="\(esc(it.place))" photoshop:City="\(esc(it.city))" photoshop:State="\(esc(it.region))" photoshop:Country="\(esc(it.country))"/>
        </rdf:RDF></x:xmpmeta>
        """
        do { try xml.write(to: x, atomically: true, encoding: .utf8) } catch { return error.localizedDescription }
        return nil
    }

    static func hasGPS(_ u: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] else { return false }
        return gps[kCGImagePropertyGPSLatitude] != nil
    }
}

// MARK: - Window

final class PlacePhotosWindow: ToolWindowController, NSSearchFieldDelegate {
    private static var current: PlacePhotosWindow?
    private let folder: URL
    private var photos: [UnplacedPhoto] = []
    private var selection = IndexSet()
    private var track: [TrackPoint] = []
    var onWritten: (() -> Void)?

    private let heading = makeLabel(size: 20, weight: .semibold)
    private let blurb = makeLabel(size: 12.5, color: Theme.current.dimText)
    private let status = makeLabel(size: 12, color: Theme.current.dimText)
    private let spinner = NSProgressIndicator()
    private let scroll = NSScrollView()
    private let grid = TileGrid()
    private let search = NSSearchField().capsule()
    private lazy var applyButton = PillButton("Write Locations", symbol: "mappin.and.ellipse", prominent: true) { [weak self] in self?.apply() }
    private lazy var selectMatched = PillButton("Select Matched", symbol: "checkmark.circle") { [weak self] in self?.selectSuggested() }
    private lazy var clearButton = PillButton("Clear Choice", symbol: "xmark.circle") { [weak self] in self?.clearChoice() }

    static func show(folder: URL, onWritten: (() -> Void)? = nil) {
        current?.close()
        let w = PlacePhotosWindow(folder: folder)
        w.onWritten = onWritten
        current = w
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.reload()
    }

    init(folder: URL) {
        self.folder = folder
        super.init(title: "Place Photos", size: NSSize(width: 1040, height: 700), autosave: "OrbitPlacePhotos")
        heading.stringValue = "Place Photos"
        blurb.stringValue = "Photos in “\(FileManager.default.displayName(atPath: folder.path))” without a location. Matches come from photos taken at the same time "
            + "with a location (your phone's photos in Lightroom, and geotagged pictures on this Mac). Select photos and search for a place to set the rest."
        blurb.maximumNumberOfLines = 2
        blurb.lineBreakMode = .byWordWrapping
        spinner.style = .spinning
        spinner.controlSize = .small
        search.placeholderString = "Place selected photos at… (a park, landmark, city or address)"
        search.delegate = self
        search.target = self
        search.action = #selector(searchPlace)
        search.sendsWholeSearchString = true
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.orbitScroller()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        grid.owner = self
        for v in [heading, blurb, status, spinner, scroll, search, applyButton, selectMatched, clearButton] as [NSView] { root.addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutContent(_ b: NSRect) {
        let pad: CGFloat = 22
        heading.frame = NSRect(x: pad, y: 36, width: b.width - pad * 2, height: 28)
        blurb.frame = NSRect(x: pad, y: 66, width: b.width - pad * 2, height: 34)
        let rowY: CGFloat = 108
        var x = b.width - pad
        for btn in [applyButton, clearButton, selectMatched] {
            let w = btn.preferredWidth
            x -= w
            btn.frame = NSRect(x: x, y: rowY, width: w, height: 30)
            x -= 8
        }
        search.frame = NSRect(x: pad, y: rowY + 3, width: max(220, x - pad - 8), height: 24)
        spinner.frame = NSRect(x: pad, y: b.height - 30, width: 16, height: 16)
        status.frame = NSRect(x: pad + (spinner.isHidden ? 0 : 24), y: b.height - 31, width: b.width - pad * 2, height: 18)
        scroll.frame = NSRect(x: pad - 6, y: rowY + 42, width: b.width - pad * 2 + 12, height: b.height - rowY - 42 - 40)
        grid.relayout(width: scroll.contentSize.width)
    }

    private func reload() {
        spinner.isHidden = false
        spinner.startAnimation(nil)
        status.stringValue = "Looking for photos without a location…"
        let f = folder
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = UnplacedFinder.find(in: f) { n in DispatchQueue.main.async { self?.status.stringValue = "Checked \(n) photos…" } }
            DispatchQueue.main.async { self?.status.stringValue = "Reading where your other photos were taken…" }
            let (track, sources) = LocationTrack.load()
            var matched = found
            for i in matched.indices { if let d = matched[i].date { matched[i].suggestion = LocationMatcher.suggest(for: d, in: track) } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.track = track
                self.photos = matched
                self.spinner.stopAnimation(nil)
                self.spinner.isHidden = true
                let n = matched.filter { $0.suggestion != nil }.count
                let src = sources.filter { $0.value > 0 }.map { "\($0.value) \($0.key)" }.sorted().joined(separator: ", ")
                self.status.stringValue = matched.isEmpty ? "Every photo here has a location." :
                    "\(matched.count) without a location · \(n) matched by time · known positions: \(src.isEmpty ? "none found" : src)"
                self.selectSuggested()
                self.root.needsLayout = true
            }
        }
    }

    fileprivate func tileCount() -> Int { photos.count }
    fileprivate func photo(_ i: Int) -> UnplacedPhoto { photos[i] }
    fileprivate func isSelected(_ i: Int) -> Bool { selection.contains(i) }

    fileprivate func click(_ i: Int, extend: Bool, range: Bool) {
        if range, let last = selection.last { selection.insert(integersIn: min(last, i)...max(last, i)) }
        else if extend { if selection.contains(i) { selection.remove(i) } else { selection.insert(i) } }
        else { selection = [i] }
        Haptics.shared.snap()
        updateApply()
    }

    private func selectSuggested() {
        selection = IndexSet(photos.indices.filter { photos[$0].suggestion != nil || photos[$0].chosen != nil })
        updateApply()
    }

    private func clearChoice() {
        for i in selection { photos[i].chosen = nil }
        updateApply()
    }

    private func updateApply() {
        let n = selection.filter { photos[$0].chosen != nil || photos[$0].suggestion != nil }.count
        applyButton.title = n == 0 ? "Write Locations" : "Write Locations to \(n)"
        applyButton.isEnabled = n > 0
        grid.needsDisplay = true
        for v in grid.subviews { v.needsDisplay = true }
        root.needsLayout = true
    }

    @objc private func searchPlace() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        guard !selection.isEmpty else { ToastCenter.shared.show("Select the photos to place first", symbol: "hand.tap"); return }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        // Lean toward where the selection's neighbours were, if any are known.
        if let s = selection.compactMap({ photos[$0].suggestion }).first {
            req.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: s.lat, longitude: s.lon), latitudinalMeters: 400_000, longitudinalMeters: 400_000)
        }
        status.stringValue = "Searching for “\(q)”…"
        MKLocalSearch(request: req).start { [weak self] r, _ in
            guard let self else { return }
            let items = Array((r?.mapItems ?? []).prefix(8))
            guard !items.isEmpty else { self.status.stringValue = "Nothing found for “\(q)”"; NSSound.beep(); return }
            let menu = NSMenu()
            for m in items {
                let pm = m.placemark
                let sub = [pm.locality, pm.administrativeArea, pm.country].compactMap { $0 }.joined(separator: ", ")
                menu.addItem(ClosureMenuItem(title: [m.name ?? "", sub].filter { !$0.isEmpty }.joined(separator: " — ")) { [weak self] in
                    self?.choose(lat: pm.coordinate.latitude, lon: pm.coordinate.longitude, place: m.name, city: pm.locality ?? pm.administrativeArea,
                                 region: pm.administrativeArea, country: pm.country)
                })
            }
            self.status.stringValue = "Choose a place for \(self.selection.count) photo\(self.selection.count == 1 ? "" : "s")"
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.search.bounds.height + 4), in: self.search)
        }
    }

    private func choose(lat: Double, lon: Double, place: String?, city: String?, region: String?, country: String?) {
        for i in selection { photos[i].chosen = (lat, lon, place, city, region, country) }
        status.stringValue = "\(selection.count) photo\(selection.count == 1 ? "" : "s") set to \(place ?? city ?? "that place") — Write Locations saves it into the files"
        updateApply()
    }

    private func apply() {
        let items: [LocationWriter.Item] = selection.compactMap { i in
            let p = photos[i]
            if let c = p.chosen { return .init(url: p.url, lat: c.lat, lon: c.lon, place: c.place, city: c.city, region: c.region, country: c.country) }
            if let s = p.suggestion { return .init(url: p.url, lat: s.lat, lon: s.lon, place: nil, city: s.city, region: s.region, country: s.country) }
            return nil
        }
        guard !items.isEmpty, let w = window else { return }
        let alert = NSAlert()
        alert.messageText = "Write locations into \(items.count) photo\(items.count == 1 ? "" : "s")?"
        alert.informativeText = "Each original is backed up first, to \(LocationWriter.backupFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")). "
            + (LocationWriter.exiftool != nil ? "Written with ExifTool; pixels are untouched." : "JPEG, HEIC, PNG and TIFF are updated without re-compressing; RAW files get an XMP sidecar.")
        alert.addButton(withTitle: "Write Locations")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: w) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            self.spinner.isHidden = false
            self.spinner.startAnimation(nil)
            self.status.stringValue = "Writing…"
            self.root.needsLayout = true
            DispatchQueue.global(qos: .userInitiated).async {
                let r = LocationWriter.write(items) { n in DispatchQueue.main.async { self.status.stringValue = "Writing… \(n) of \(items.count)" } }
                DispatchQueue.main.async {
                    Haptics.shared.completed()
                    ToastCenter.shared.show(r.failed.isEmpty ? "Added locations to \(r.written) photo\(r.written == 1 ? "" : "s")"
                                                             : "Added \(r.written); \(r.failed.count) couldn't be written",
                                            style: r.failed.isEmpty ? .success : .attention, symbol: "mappin.and.ellipse")
                    if let f = r.failed.first { self.status.stringValue = "\(f.0.lastPathComponent): \(f.1)" }
                    self.onWritten?()
                    self.selection = []
                    self.reload()
                }
            }
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {}
}

/// The photos as tiles: thumbnail, name, date and where it probably was.
private final class TileGrid: NSView {
    weak var owner: PlacePhotosWindow?
    private var tiles: [PlaceTile] = []
    private let tileW: CGFloat = 196, tileH: CGFloat = 206, gap: CGFloat = 10
    override var isFlipped: Bool { true }

    func relayout(width: CGFloat) {
        guard let o = owner else { return }
        let n = o.tileCount()
        while tiles.count < n { let t = PlaceTile(); t.grid = self; addSubview(t); tiles.append(t) }
        while tiles.count > n { tiles.removeLast().removeFromSuperview() }
        let cols = max(1, Int((width - gap) / (tileW + gap)))
        let w = (width - gap * CGFloat(cols + 1)) / CGFloat(cols)
        for (i, t) in tiles.enumerated() {
            t.index = i
            t.configure(o.photo(i))
            t.frame = NSRect(x: gap + CGFloat(i % cols) * (w + gap), y: gap + CGFloat(i / cols) * (tileH + gap), width: w, height: tileH)
        }
        let rows = (n + cols - 1) / cols
        setFrameSize(NSSize(width: width, height: max(CGFloat(rows) * (tileH + gap) + gap, superview?.bounds.height ?? 0)))
    }

    fileprivate func clicked(_ i: Int, _ e: NSEvent) {
        owner?.click(i, extend: e.modifierFlags.contains(.command), range: e.modifierFlags.contains(.shift))
    }
    fileprivate func isSelected(_ i: Int) -> Bool { owner?.isSelected(i) ?? false }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "a", let o = owner {
            for i in 0..<o.tileCount() where !o.isSelected(i) { o.click(i, extend: true, range: false) }
        } else { super.keyDown(with: e) }
    }
}

private final class PlaceTile: NSView {
    weak var grid: TileGrid?
    var index = 0
    private var img: CGImage?
    private var url: URL?
    private var title = "", line1 = "", line2 = "", line2Color = Theme.current.dimText
    override var isFlipped: Bool { true }

    func configure(_ p: UnplacedPhoto) {
        if url != p.url {
            url = p.url
            img = ThumbCache.shared.image(p.url, px: 400) { [weak self] i in self?.img = i; self?.needsDisplay = true }
        }
        title = p.url.lastPathComponent
        let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
        line1 = p.date.map { df.string(from: $0) + (p.zoneGuessed ? " (Mac time zone)" : "") } ?? "No capture date (film scan?)"
        if let c = p.chosen {
            line2 = "→ " + ([c.place, c.city].compactMap { $0 }.first ?? String(format: "%.3f, %.3f", c.lat, c.lon)); line2Color = Theme.current.accent
        } else if let s = p.suggestion {
            line2 = s.summary; line2Color = NSColor.systemGreen
        } else {
            line2 = p.date == nil ? "Select it and search for a place" : "No photo nearby in time"; line2Color = Theme.current.faintText
        }
        needsDisplay = true
    }

    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(grid); grid?.clicked(index, e) }

    override func draw(_ dirtyRect: NSRect) {
        let sel = grid?.isSelected(index) ?? false
        let card = bounds.insetBy(dx: 1, dy: 1)
        roundedFill(card, sel ? Theme.current.accent.withAlphaComponent(0.18) : Theme.current.foreground.withAlphaComponent(0.05), 12)
        if sel {
            let p = NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12)
            p.lineWidth = 2
            Theme.current.accent.setStroke()
            p.stroke()
        }
        let ib = NSRect(x: 8, y: 8, width: bounds.width - 16, height: 128)
        if let img {
            let s = min(ib.width / CGFloat(img.width), ib.height / CGFloat(img.height))
            let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
            NSGraphicsContext.current?.cgContext.saveGState()
            let r = NSRect(x: ib.midX - w / 2, y: ib.midY - h / 2, width: w, height: h)
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).addClip()
            NSImage(cgImage: img, size: r.size).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.current?.cgContext.restoreGState()
        }
        if sel, let check = NSImage.symbol("checkmark.circle.fill", 16, .semibold)?.tinted(Theme.current.accent) {
            check.draw(in: NSRect(x: bounds.width - 30, y: 14, width: 18, height: 18), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingMiddle
        (title as NSString).draw(in: NSRect(x: 10, y: 142, width: bounds.width - 20, height: 17),
                                 withAttributes: [.font: Theme.font(12, .semibold), .foregroundColor: Theme.current.text, .paragraphStyle: para])
        (line1 as NSString).draw(in: NSRect(x: 10, y: 160, width: bounds.width - 20, height: 15),
                                 withAttributes: [.font: Theme.font(10.5), .foregroundColor: Theme.current.dimText, .paragraphStyle: para])
        let wrap = NSMutableParagraphStyle(); wrap.lineBreakMode = .byTruncatingTail
        (line2 as NSString).draw(in: NSRect(x: 10, y: 176, width: bounds.width - 20, height: 28),
                                 withAttributes: [.font: Theme.font(10.5, .medium), .foregroundColor: line2Color, .paragraphStyle: wrap])
    }
}
