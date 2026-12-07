import AppKit
import AVKit
import ImageIO
import OrbitCore
import PDFKit
import QuickLookThumbnailing
import Quartz
import UniformTypeIdentifiers

/// The preview pane (⌘P) along the window's right edge: a large preview of the active pane's selection,
/// then details you can copy, media information, all metadata, and permissions.
final class PreviewPane: NSView {
    weak var controller: BrowserWindowController?
    private let scroll = NSScrollView()
    private let doc = FlippedView()
    private let stage = PreviewStage()
    private var sections: [NSView] = []
    private var urls: [URL] = []
    private var token = 0
    private var showAllMetadata = false

    private let histogram = HistogramView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.orbitScroller()
        scroll.autohidesScrollers = true
        addSubview(scroll)
        doc.addSubview(stage)
        doc.addSubview(histogram)
        histogram.isHidden = true
        stage.onKindChange = { [weak self] in self?.relayout() }
        stage.onImage = { [weak self] img in
            guard let self else { return }
            self.histogram.isHidden = img == nil
            self.histogram.update(img)
            self.relayout()
        }
    }

    /// The pane closed: stop any playing video.
    func stop() { stage.stop(); urls = [] }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        scroll.frame = bounds.insetBy(dx: 0, dy: 0)
        relayout()
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.current.border.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    /// Shows the selection (or the pane's folder when nothing is selected).
    func show(_ urls: [URL], folder: URL) {
        let list = urls.isEmpty ? [folder] : urls
        guard list != self.urls else { return }
        self.urls = list
        token += 1
        let t = token
        stage.show(list, token: t)
        rebuildSections()
        Anim.fade(self, duration: 0.14)
    }

    func refresh() { let u = urls; urls = []; if let c = controller { show(u, folder: c.activePane.currentURL) } }

    private func rebuildSections() {
        sections.forEach { $0.removeFromSuperview() }
        sections = []
        guard let first = urls.first else { return }
        if urls.count > 1 {
            let total = urls.compactMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }.reduce(0, +)
            add(DetailsSection(title: "\(urls.count) items", rows: [("Total size", SizeFormat.string(Int64(total), units: Settings.shared.sizeUnits))]))
            relayout()
            return
        }
        let u = first
        guard u.isFileURL else {
            add(DetailsSection(title: u.lastPathComponent, rows: [("Where", u.absoluteString)]))
            relayout()
            return
        }
        let item = DirectoryLoader.item(at: u)
        var rows: [(String, String)] = []
        rows.append(("Name", u.lastPathComponent))
        if let item {
            rows.append(("Kind", item.kind))
            if let s = item.size { rows.append(("Size", "\(SizeFormat.string(s, units: Settings.shared.sizeUnits)) (\(SizeFormat.exactBytes(s)))")) }
            else if item.isFolder, let s = SizeCache.shared.size(for: item) { rows.append(("Size", SizeFormat.string(s, units: Settings.shared.sizeUnits))) }
            let dd = Settings.shared.dateDisplay
            if let d = item.created { rows.append(("Created", dd.string(d))) }
            if let d = item.modified { rows.append(("Modified", dd.string(d))) }
            if let d = item.accessed { rows.append(("Opened", dd.string(d))) }
            if let c = item.cloud { rows.append(("iCloud", c.title)) }
            if let a = item.allocatedSize { rows.append(("On disk", SizeFormat.string(a, units: Settings.shared.sizeUnits))) }
        }
        rows.append(("Where", u.deletingLastPathComponent().path))
        if let item, item.isFolder, let n = try? FileManager.default.contentsOfDirectory(atPath: u.path).count { rows.insert(("Contains", "\(n) items"), at: 2) }
        let details = DetailsSection(title: "Details", rows: rows)
        add(details)
        let t = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let media = PreviewPane.mediaInfo(u)
            DispatchQueue.main.async {
                guard let self, self.token == t, !media.rows.isEmpty else { return }
                let s = DetailsSection(title: "Media", rows: media.rows)
                if let gps = media.gps {
                    s.addAction("Show in Maps") {
                        NSWorkspace.shared.open(URL(string: "http://maps.apple.com/?ll=\(gps.0),\(gps.1)&q=\(u.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")!)
                    }
                }
                self.insert(s, after: details)
            }
        }
        if let item, let mode = item.permissions { add(PermissionsSection(url: u, mode: mode, owner: item.ownerName ?? "", group: item.groupName ?? "")) }
        let more = DetailsSection(title: "All Metadata", rows: showAllMetadata ? PreviewPane.allMetadata(u) : [])
        more.addAction(showAllMetadata ? "Hide" : "Show All Metadata") { [weak self] in
            guard let self else { return }
            self.showAllMetadata.toggle()
            self.rebuildSections()
        }
        add(more)
        relayout()
    }

    private func add(_ v: NSView) { sections.append(v); doc.addSubview(v) }
    private func insert(_ v: NSView, after: NSView) {
        let i = (sections.firstIndex { $0 === after } ?? sections.count - 1) + 1
        sections.insert(v, at: i)
        doc.addSubview(v)
        relayout()
        Anim.fade(v)
    }

    private func relayout() {
        let w = scroll.contentSize.width
        let pad = Theme.s(14)
        let ph = scroll.contentSize.height
        // A wide pane (an ultrawide window) puts the details in a column beside the stage instead of under it.
        let wide = w > Theme.s(760)
        let side = wide ? min(Theme.s(420), (w - pad * 3) * 0.4) : 0
        let stageW = wide ? w - pad * 3 - side : w - pad * 2
        // Photos, video and documents get most of the pane; icons and stacks stay compact.
        let sh: CGFloat
        switch stage.kind {
        case .document: sh = wide ? ph - pad * 2 : max(Theme.s(260), ph * 0.72)
        case .media, .image: sh = wide ? ph - pad * 2 : max(Theme.s(220), min(ph * 0.62, stageW * 1.25))
        case .small, .none: sh = min(max(Theme.s(160), stageW * 0.75), Theme.s(300))
        }
        stage.frame = NSRect(x: pad, y: pad, width: stageW, height: sh)
        let x = wide ? stage.frame.maxX + pad : pad
        let cw = wide ? side : stageW
        var y = wide ? pad : stage.frame.maxY + pad
        if !histogram.isHidden {
            histogram.frame = NSRect(x: x, y: y, width: cw, height: histogram.preferredHeight)
            y = histogram.frame.maxY + Theme.s(10)
        }
        for s in sections {
            let h = (s as? DetailsSection)?.height(for: cw) ?? (s as? PermissionsSection)?.preferredHeight ?? 60
            s.frame = NSRect(x: x, y: y, width: cw, height: h)
            y += h + Theme.s(10)
        }
        doc.frame = NSRect(x: 0, y: 0, width: w, height: max(max(y, stage.frame.maxY) + pad, scroll.contentSize.height))
    }

    // MARK: Metadata

    /// Image EXIF (camera, lens, exposure, GPS) or video/audio facts.
    static func mediaInfo(_ u: URL) -> (rows: [(String, String)], gps: (Double, Double)?) {
        var rows: [(String, String)] = []
        var gps: (Double, Double)?
        if let src = CGImageSourceCreateWithURL(u as CFURL, nil), CGImageSourceGetCount(src) > 0,
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            if let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
                rows.append(("Dimensions", "\(w) × \(h)"))
                rows.append(("Megapixels", String(format: "%.1f MP", Double(w * h) / 1e6)))
            }
            let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let make = tiff[kCGImagePropertyTIFFMake] as? String, model = tiff[kCGImagePropertyTIFFModel] as? String
            if let model { rows.append(("Camera", model.hasPrefix(make ?? "~") ? model : [make, model].compactMap { $0 }.joined(separator: " "))) }
            if let lens = exif[kCGImagePropertyExifLensModel] as? String { rows.append(("Lens", lens)) }
            var exp: [String] = []
            if let f = exif[kCGImagePropertyExifFocalLength] as? Double { exp.append("\(Int(f.rounded())) mm") }
            if let a = exif[kCGImagePropertyExifFNumber] as? Double { exp.append(String(format: "ƒ/%.1f", a)) }
            if let t = exif[kCGImagePropertyExifExposureTime] as? Double { exp.append(t >= 1 ? "\(t) s" : "1/\(Int((1 / t).rounded())) s") }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { exp.append("ISO \(iso)") }
            if !exp.isEmpty { rows.append(("Exposure", exp.joined(separator: "  "))) }
            if let d = exif[kCGImagePropertyExifDateTimeOriginal] as? String { rows.append(("Taken", d)) }
            if let space = p[kCGImagePropertyProfileName] as? String { rows.append(("Color profile", space)) }
            if let g = p[kCGImagePropertyGPSDictionary] as? [CFString: Any], var lat = g[kCGImagePropertyGPSLatitude] as? Double, var lon = g[kCGImagePropertyGPSLongitude] as? Double {
                if (g[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
                if (g[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
                rows.append(("Location", String(format: "%.5f, %.5f", lat, lon)))
                gps = (lat, lon)
            }
        }
        let ext = u.pathExtension.lowercased()
        if ["mov", "mp4", "m4v", "mp3", "m4a", "wav", "aiff", "aif", "flac", "aac", "mkv", "webm", "caf"].contains(ext) {
            let asset = AVURLAsset(url: u)
            let sem = DispatchSemaphore(value: 0)
            var dur: Double = 0, size: CGSize?, rate: Float?
            Task.detached {
                if let d = try? await asset.load(.duration) { dur = d.seconds }
                if let v = try? await asset.loadTracks(withMediaType: .video).first {
                    size = try? await v.load(.naturalSize)
                    rate = try? await v.load(.nominalFrameRate)
                }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 3)
            if dur > 0 {
                let s = Int(dur.rounded())
                rows.append(("Duration", s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)))
            }
            if let size { rows.append(("Resolution", "\(Int(size.width)) × \(Int(size.height))")) }
            if let rate, rate > 0 { rows.append(("Frame rate", String(format: "%.2f fps", rate))) }
        }
        return (rows, gps)
    }

    /// Everything Spotlight knows about the file.
    static func allMetadata(_ u: URL) -> [(String, String)] {
        guard let item = MDItemCreateWithURL(nil, u as CFURL), let names = MDItemCopyAttributeNames(item) as? [String] else { return [] }
        return names.sorted().compactMap { n in
            guard let v = MDItemCopyAttribute(item, n as CFString) else { return nil }
            let label = n.replacingOccurrences(of: "kMDItem", with: "").replacingOccurrences(of: "_kMDItem", with: "")
            let text: String
            switch v {
            case let a as [Any]: text = a.map { "\($0)" }.joined(separator: ", ")
            case let d as Date: text = DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .medium)
            default: text = "\(v)"
            }
            return (label, text.count > 300 ? String(text.prefix(300)) + "…" : text)
        }
    }
}

/// The big preview at the top: image, video, audio, PDF, text, or a fanned stack for several items.
final class PreviewStage: NSView {
    /// What's showing decides how much of the pane the stage takes.
    enum Kind { case none, media, document, image, small }
    private(set) var kind: Kind = .none
    var onKindChange: (() -> Void)?
    /// The image shown, for the histogram.
    private(set) var image: CGImage?
    var onImage: ((CGImage?) -> Void)?
    private var content: NSView?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var token = 0

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        roundedFill(bounds, Theme.current.foreground.withAlphaComponent(0.04), Theme.current.radius)
    }

    static let codeExtensions: Set<String> = ["txt", "md", "markdown", "swift", "py", "js", "ts", "tsx", "jsx", "json", "yaml", "yml", "sh", "zsh",
                                              "c", "h", "m", "mm", "cpp", "hpp", "css", "scss", "xml", "csv", "tsv", "log", "rs", "go", "rb",
                                              "java", "kt", "toml", "ini", "conf", "sql", "lua", "php", "pl", "r", "env", "gitignore"]
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "mts", "m2ts", "3gp", "hevc", "webm"]
    static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "aiff", "aif", "aac", "caf", "flac", "alac", "ogg"]

    func show(_ urls: [URL], token t: Int) {
        token = t
        stop()
        guard let u = urls.first else { set(nil, .none); return }
        if urls.count > 1 { set(StackView(urls: Array(urls.prefix(5))), .small); return }
        if !u.isFileURL {
            // Remote: small files are fetched to a temporary copy first.
            set(iconView(NSImage.symbol("network", 48) ?? NSImage()), .small)
            RemoteManager.shared.previewCopy(of: u) { [weak self] local in
                guard let self, let local, self.token == t else { return }
                self.show([local], token: t)
            }
            return
        }
        let ext = u.pathExtension.lowercased()
        let values = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let isDir = values?.isDirectory ?? false
        if isDir, !(values?.isPackage ?? false) { set(FolderOverview(folder: u), .small); return }
        if Self.videoExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .movie) == true {
            // Video plays by itself, muted and looping; the controls are there to unmute or scrub.
            let v = AVPlayerView()
            v.controlsStyle = .floating
            v.showsFullScreenToggleButton = true
            let item = AVPlayerItem(url: u)
            let p = AVQueuePlayer(playerItem: item)
            p.isMuted = true
            looper = AVPlayerLooper(player: p, templateItem: item)
            v.player = p
            player = p
            set(v, .media)
            p.play()
            return
        }
        if Self.audioExtensions.contains(ext) {
            let v = AVPlayerView()
            v.controlsStyle = .inline
            let p = AVQueuePlayer(url: u)
            v.player = p
            player = p
            set(v, .small)
            return
        }
        if ext == "pdf" {
            let v = PDFView()
            v.document = PDFDocument(url: u)
            v.autoScales = true
            v.displayMode = .singlePageContinuous
            v.displaysPageBreaks = true
            v.backgroundColor = .clear
            set(v, .document)
            return
        }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .image) {
            let zv = ZoomImageView()
            set(zv, .image)
            let side = max(bounds.width, bounds.height) * (window?.backingScaleFactor ?? 2)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let img = PreviewStage.decode(u, maxPixels: max(1200, min(3200, side * 1.5)))
                DispatchQueue.main.async {
                    guard let self, self.token == t, self.content === zv else { return }
                    zv.cgImage = img
                    self.image = img
                    self.onImage?(img)
                    Anim.fade(zv)
                }
            }
            return
        }
        if Self.codeExtensions.contains(ext), let h = try? FileHandle(forReadingFrom: u) {
            let data = (try? h.read(upToCount: 128 * 1024)) ?? Data()
            try? h.close()
            let sv = NSTextView.scrollableTextView()
            let tv = sv.documentView as! NSTextView
            tv.isEditable = false
            tv.drawsBackground = false
            tv.font = Theme.mono(11.5)
            tv.textColor = Theme.current.text
            tv.string = String(decoding: data, as: UTF8.self)
            tv.textContainerInset = NSSize(width: 10, height: 10)
            sv.drawsBackground = false
            sv.hasVerticalScroller = true
            sv.orbitScroller()
            set(sv, .document)
            return
        }
        // Everything else (Office, iWork, RTF, HTML, 3D, fonts, archives…): the system's Quick Look previewer.
        if let ql = QLPreviewView(frame: bounds, style: .compact) {
            ql.autostarts = true
            ql.shouldCloseWithWindow = false
            ql.previewItem = u as NSURL
            set(ql, .document)
            return
        }
        let iv = iconView(NSWorkspace.shared.icon(forFile: u.path))
        set(iv, .small)
    }

    /// A display-sized image: the embedded preview when it's big enough (fast for RAW), else a full decode.
    static func decode(_ u: URL, maxPixels: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let base: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceCreateThumbnailWithTransform: true]
        var o = base
        o[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
        if let img = CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary), CGFloat(max(img.width, img.height)) >= min(maxPixels, 1500) { return img }
        o = base
        o[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary)
    }

    /// Stops playback (the pane hid, or the selection moved on).
    func stop() {
        player?.pause()
        looper = nil
        player = nil
        if let ql = content as? QLPreviewView {
            // Quick Look aborts if a preview view is closed twice, so it's released here once.
            ql.previewItem = nil
            ql.close()
            ql.removeFromSuperview()
            content = nil
        }
        image = nil
    }

    private func iconView(_ img: NSImage) -> NSImageView {
        let iv = NSImageView(image: img)
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.animates = true
        return iv
    }

    private func set(_ v: NSView?, _ k: Kind) {
        content?.removeFromSuperview()
        content = v
        if let v { addSubview(v) }
        let changed = k != kind
        kind = k
        if k != .image { onImage?(nil) }
        if changed { onKindChange?() }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        content?.frame = bounds.insetBy(dx: kind == .document || kind == .media ? 4 : 8, dy: kind == .document || kind == .media ? 4 : 8)
    }
}

/// An image that fits the stage; double-click for 100% at that spot, pinch to zoom, double-click again to fit.
final class ZoomImageView: NSScrollView {
    private let imageView = NSImageView()
    var cgImage: CGImage? {
        didSet {
            guard let cg = cgImage else { imageView.image = nil; return }
            let size = NSSize(width: cg.width, height: cg.height)
            imageView.image = NSImage(cgImage: cg, size: size)
            imageView.frame = NSRect(origin: .zero, size: size)
            fit()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        allowsMagnification = true
        hasVerticalScroller = false
        hasHorizontalScroller = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        documentView = imageView
        contentView = CenteringClipView()
        documentView = imageView
        contentView.drawsBackground = false
    }
    required init?(coder: NSCoder) { fatalError() }

    private func fit() {
        guard let cg = cgImage, bounds.width > 1, bounds.height > 1, cg.width > 0, cg.height > 0 else { return }
        let m = min(bounds.width / CGFloat(cg.width), bounds.height / CGFloat(cg.height))
        guard m.isFinite, m > 0 else { return }
        // The maximum first: a minimum above the current maximum raises an exception.
        maxMagnification = max(m * 8, 2)
        minMagnification = m
        magnification = m
    }

    override func layout() {
        let wasFit = abs(magnification - minMagnification) < 0.0001
        super.layout()
        if wasFit { fit() }
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2 else { super.mouseDown(with: event); return }
        let p = imageView.convert(event.locationInWindow, from: nil)
        if magnification > minMagnification * 1.01 { animator().magnification = minMagnification }
        else { animator().setMagnification(max(1, minMagnification * 2), centeredAt: p) }
    }
}

/// Keeps a smaller-than-the-view document centered.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}

/// A folder in the preview: its first items as thumbnails, and how many there are.
final class FolderOverview: NSView {
    private var images: [NSImage] = []
    private var count = 0
    override var isFlipped: Bool { true }

    init(folder: URL) {
        super.init(frame: .zero)
        let showHidden = Settings.shared.showHidden
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let kids = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                       options: showHidden ? [] : [.skipsHiddenFiles])) ?? [])
                .sorted { ($0.lastPathComponent as NSString).localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            DispatchQueue.main.async {
                guard let self else { return }
                self.count = kids.count
                let shown = Array(kids.prefix(9))
                self.images = shown.map { NSWorkspace.shared.icon(forFile: $0.path) }
                self.needsDisplay = true
                for (i, u) in shown.enumerated() {
                    let req = QLThumbnailGenerator.Request(fileAt: u, size: CGSize(width: 160, height: 160), scale: 2, representationTypes: .thumbnail)
                    QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                        guard let rep else { return }
                        DispatchQueue.main.async { if i < self.images.count { self.images[i] = rep.nsImage; self.needsDisplay = true } }
                    }
                }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let footer = ceil(Theme.font(11).boundingRectForFont.height) + 8
        let area = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - footer)
        let cols = 3, gap: CGFloat = 8
        let cell = min((area.width - gap * 2) / 3, (area.height - gap * 2) / 3)
        let gridW = cell * 3 + gap * 2
        let x0 = (bounds.width - gridW) / 2
        for (i, img) in images.enumerated() {
            let r = NSRect(x: x0 + CGFloat(i % cols) * (cell + gap), y: CGFloat(i / cols) * (cell + gap), width: cell, height: cell)
            roundedFill(r, t.foreground.withAlphaComponent(0.05), 8)
            let s = img.size
            let f = min((cell - 10) / max(1, s.width), (cell - 10) / max(1, s.height))
            let w = s.width * f, h = s.height * f
            img.draw(in: NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let text = count == 0 ? "Empty folder" : "\(count) item\(count == 1 ? "" : "s")"
        let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .medium), .foregroundColor: t.dimText]
        let sz = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: bounds.height - footer + 4), withAttributes: attrs)
    }
}

/// Red, green and blue levels of the previewed photo, with clipping marks at either end.
final class HistogramView: NSView {
    private var bins: [[Float]] = []
    private(set) var clipped: (shadows: Double, highlights: Double) = (0, 0)
    var preferredHeight: CGFloat { Theme.s(78) }
    override var isFlipped: Bool { true }

    func update(_ img: CGImage?) {
        bins = []
        needsDisplay = true
        guard let img else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let w = 256, h = max(1, Int(256 * CGFloat(img.height) / CGFloat(max(1, img.width))))
            var px = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            var b = [[Float]](repeating: [Float](repeating: 0, count: 256), count: 4)
            var lo = 0, hi = 0
            for i in stride(from: 0, to: px.count, by: 4) {
                let r = Int(px[i]), g = Int(px[i + 1]), bl = Int(px[i + 2])
                b[0][r] += 1; b[1][g] += 1; b[2][bl] += 1
                let l = (r * 299 + g * 587 + bl * 114) / 1000
                b[3][l] += 1
                if l <= 2 { lo += 1 } else if l >= 253 { hi += 1 }
            }
            let total = Double(w * h)
            DispatchQueue.main.async {
                self?.bins = b
                self?.clipped = (Double(lo) / total, Double(hi) / total)
                self?.needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        roundedFill(bounds, t.foreground.withAlphaComponent(0.04), Theme.current.radius)
        guard bins.count == 4 else { return }
        let r = bounds.insetBy(dx: 8, dy: 8)
        // Ignore the extreme bins when scaling, so a clipped sky doesn't flatten the rest.
        let peak = max(1, bins[0...2].map { $0[3..<253].max() ?? 1 }.max() ?? 1)
        let colors: [NSColor] = [NSColor(srgbRed: 1, green: 0.3, blue: 0.35, alpha: 0.55), NSColor(srgbRed: 0.3, green: 0.9, blue: 0.45, alpha: 0.5),
                                 NSColor(srgbRed: 0.35, green: 0.55, blue: 1, alpha: 0.55)]
        NSGraphicsContext.current?.compositingOperation = t.isDark ? .plusLighter : .multiply
        for c in 0..<3 {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: r.minX, y: r.maxY))
            for i in 0..<256 {
                let v = CGFloat(min(1, bins[c][i] / peak))
                path.line(to: NSPoint(x: r.minX + r.width * CGFloat(i) / 255, y: r.maxY - v * r.height))
            }
            path.line(to: NSPoint(x: r.maxX, y: r.maxY))
            path.close()
            colors[c].setFill()
            path.fill()
        }
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        if clipped.shadows > 0.01 { NSColor.systemBlue.setFill(); NSRect(x: r.minX, y: r.minY, width: 3, height: 3).fill() }
        if clipped.highlights > 0.01 { NSColor.systemRed.setFill(); NSRect(x: r.maxX - 3, y: r.minY, width: 3, height: 3).fill() }
    }
}

/// Several selected items: thumbnails fanned out like a hand of cards.
final class StackView: NSView {
    private var images: [NSImage] = []

    init(urls: [URL]) {
        super.init(frame: .zero)
        images = urls.map { NSWorkspace.shared.icon(forFile: $0.path) }
        for (i, u) in urls.enumerated() {
            let req = QLThumbnailGenerator.Request(fileAt: u, size: CGSize(width: 200, height: 200), scale: 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                guard let rep else { return }
                DispatchQueue.main.async { self.images[i] = rep.nsImage; self.needsDisplay = true }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = min(bounds.width, bounds.height) * 0.62
        let n = images.count
        for (i, img) in images.enumerated().reversed() {
            ctx.saveGState()
            ctx.translateBy(x: bounds.midX, y: bounds.midY - side * 0.05)
            let angle = (CGFloat(i) - CGFloat(n - 1) / 2) * -0.16
            ctx.rotate(by: angle)
            let r = NSRect(x: -side / 2 + CGFloat(i) * 6, y: -side / 2, width: side, height: side)
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            img.draw(in: r)
            ctx.restoreGState()
        }
    }
}

/// A titled list of label/value rows; click a row to copy its value.
final class DetailsSection: NSView {
    let title: String
    private(set) var rows: [(String, String)]
    private var actions: [(String, () -> Void)] = []
    private var hover = -1 { didSet { if hover != oldValue { needsDisplay = true; if hover >= 0 { Haptics.shared.hover(NSNumber(value: hover)) } } } }
    private var copied = -1
    private var area: NSTrackingArea?
    private var buttons: [NSButton] = []

    init(title: String, rows: [(String, String)]) {
        self.title = title
        self.rows = rows
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func addAction(_ title: String, _ run: @escaping () -> Void) {
        actions.append((title, run))
        let b = ClosureButton(title: title, run: run)
        b.bezelStyle = .inline
        b.controlSize = .small
        b.font = Theme.font(11)
        buttons.append(b)
        addSubview(b)
    }

    private var rowH: CGFloat { Theme.st(20) }
    private var labelW: CGFloat { Theme.s(86) }

    private func valueHeight(_ v: String, width: CGFloat) -> CGFloat {
        let r = (v as NSString).boundingRect(with: NSSize(width: width, height: 400), options: [.usesLineFragmentOrigin], attributes: [.font: Theme.font(11.5)])
        return max(rowH, ceil(r.height) + 5)
    }

    func height(for width: CGFloat) -> CGFloat {
        Theme.st(24) + rows.reduce(0) { $0 + valueHeight($1.1, width: width - labelW - 16) } + (actions.isEmpty ? 4 : Theme.st(28))
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 8
        for b in buttons {
            b.sizeToFit()
            b.frame = NSRect(x: x, y: bounds.height - Theme.st(24), width: b.frame.width + 8, height: 20)
            x = b.frame.maxX + 6
        }
    }

    private func rowRects() -> [NSRect] {
        var y = Theme.st(24)
        return rows.map { r in
            let h = valueHeight(r.1, width: bounds.width - labelW - 16)
            defer { y += h }
            return NSRect(x: 0, y: y, width: bounds.width, height: h)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        NSAttributedString(string: title.prefix(1).uppercased() + title.dropFirst().lowercased(), attributes: [.font: Theme.font(11.5, .medium), .foregroundColor: t.faintText])
            .draw(at: NSPoint(x: 4, y: 4))
        for (i, r) in rowRects().enumerated() {
            if i == hover { roundedFill(r, t.hover, t.rowRadius) }
            let (k, v) = rows[i]
            NSAttributedString(string: k, attributes: [.font: Theme.font(11.5), .foregroundColor: t.dimText])
                .draw(with: NSRect(x: 6, y: r.minY + 2, width: labelW - 8, height: rowH), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            let vx = k.isEmpty ? 6 : labelW
            NSAttributedString(string: i == copied ? "Copied" : v, attributes: [.font: Theme.font(11.5, i == copied ? .semibold : .regular),
                                                                               .foregroundColor: i == copied ? t.accent : t.text])
                .draw(with: NSRect(x: vx, y: r.minY + 2, width: bounds.width - vx - 10, height: r.height), options: [.usesLineFragmentOrigin])
            if i == hover, i != copied, let img = NSImage.symbol("doc.on.doc", 9)?.tinted(t.faintText) {
                img.draw(in: NSRect(x: r.maxX - 16, y: r.minY + 5, width: img.size.width, height: img.size.height))
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hover = rowRects().firstIndex { $0.contains(p) } ?? -1
    }
    override func mouseExited(with event: NSEvent) { hover = -1 }
    override func mouseDown(with event: NSEvent) {
        guard rows.indices.contains(hover) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rows[hover].1, forType: .string)
        copied = hover
        needsDisplay = true
        let c = hover
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in if self?.copied == c { self?.copied = -1; self?.needsDisplay = true } }
    }
}

/// Read / write / execute for owner, group and everyone, with the octal value; Apply runs chmod.
final class PermissionsSection: NSView {
    private let url: URL
    private var mode: Int
    private var boxes: [NSButton] = []
    private let octal = NSTextField()
    private let apply = ClosureButton(title: "Apply") {}
    private let owner: String, group: String

    init(url: URL, mode: Int, owner: String, group: String) {
        self.url = url
        self.mode = mode & 0o777
        self.owner = owner
        self.group = group
        super.init(frame: .zero)
        for i in 0..<9 {
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled))
            b.state = (self.mode >> (8 - i)) & 1 == 1 ? .on : .off
            b.controlSize = .small
            boxes.append(b)
            addSubview(b)
        }
        octal.stringValue = PermissionsFormat.octal(self.mode)
        octal.font = Theme.mono(11.5)
        octal.controlSize = .small
        octal.target = self
        octal.action = #selector(octalTyped)
        addSubview(octal)
        apply.controlSize = .small
        apply.target = self
        apply.action = #selector(applyTapped)
        apply.isEnabled = false
        addSubview(apply)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    var preferredHeight: CGFloat { Theme.st(24) + 3 * Theme.st(22) + Theme.st(34) }

    override func layout() {
        super.layout()
        let rh = Theme.st(22)
        let x0 = Theme.s(120)
        for i in 0..<9 {
            let row = i / 3, col = i % 3
            boxes[i].frame = NSRect(x: x0 + CGFloat(col) * Theme.s(44), y: Theme.st(24) + CGFloat(row) * rh + 2, width: 18, height: 18)
        }
        let y = Theme.st(24) + 3 * rh + 6
        octal.frame = NSRect(x: 6, y: y, width: 54, height: 22)
        apply.sizeToFit()
        apply.frame.origin = NSPoint(x: 68, y: y)
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        NSAttributedString(string: "Permissions", attributes: [.font: Theme.font(11.5, .medium), .foregroundColor: t.faintText]).draw(at: NSPoint(x: 4, y: 4))
        let x0 = Theme.s(120)
        for (i, h) in ["Read", "Write", "Run"].enumerated() {
            NSAttributedString(string: h, attributes: [.font: Theme.font(9.5, .medium), .foregroundColor: t.faintText])
                .draw(at: NSPoint(x: x0 + CGFloat(i) * Theme.s(44) - 4, y: Theme.st(24) - Theme.st(12)))
        }
        let rh = Theme.st(22)
        for (i, who) in ["Owner (\(owner))", "Group (\(group))", "Everyone"].enumerated() {
            NSAttributedString(string: who, attributes: [.font: Theme.font(11.5), .foregroundColor: t.dimText])
                .draw(with: NSRect(x: 6, y: Theme.st(24) + CGFloat(i) * rh + 3, width: x0 - 12, height: rh), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        }
    }

    @objc private func toggled() {
        mode = boxes.enumerated().reduce(0) { $0 | ($1.element.state == .on ? 1 << (8 - $1.offset) : 0) }
        octal.stringValue = PermissionsFormat.octal(mode)
        apply.isEnabled = true
    }

    @objc private func octalTyped() {
        guard let v = Int(octal.stringValue, radix: 8), v <= 0o777 else { NSSound.beep(); return }
        mode = v
        for (i, b) in boxes.enumerated() { b.state = (mode >> (8 - i)) & 1 == 1 ? .on : .off }
        apply.isEnabled = true
    }

    @objc private func applyTapped() {
        do {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            apply.isEnabled = false
            ToastCenter.shared.show("Permissions set to \(PermissionsFormat.octal(mode))", style: .success)
        } catch {
            ToastCenter.shared.show("Couldn't change permissions: \(error.localizedDescription)", style: .attention)
        }
    }
}
