import AppKit
import OrbitCore
import UniformTypeIdentifiers

/// Orbit's own icon set, drawn in code so it stays sharp at every size.
///
/// - Folders: a two-layer folder in a gradient, with an embossed glyph for special places.
/// - Files at list sizes: a colored "chip" with the file type's glyph.
/// - Files at grid sizes: a page with a folded corner, the type's glyph, and a colored band naming the extension.
/// - Sidebar, address bar, menus and Mac Care's rail: the place's symbol filled with the system accent, lit from
///   above (lighter at the top) with a fine shadow under it. No box around it. A color the person gave a place wins.
/// Applications and other packages keep their own icons, so they stay recognisable.
enum OrbitIcons {
    struct Palette {
        let top: NSColor, bottom: NSColor
        init(_ t: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) {
            top = NSColor(srgbRed: t.0, green: t.1, blue: t.2, alpha: 1)
            bottom = NSColor(srgbRed: b.0, green: b.1, blue: b.2, alpha: 1)
        }
        /// One color, a shade deeper at the bottom.
        init(_ color: NSColor) {
            top = color.usingColorSpace(.sRGB) ?? color
            bottom = top.blended(withFraction: 0.16, of: .black) ?? top
        }
        var gradient: NSGradient { NSGradient(starting: top, ending: bottom)! }
        var mid: NSColor { top.blended(withFraction: 0.5, of: bottom) ?? top }
    }

    enum Category: String, CaseIterable {
        case folder, image, video, audio, pdf, code, text, document, spreadsheet, presentation, archive,
             diskImage, font, executable, web, design, model3d, data, generic

        /// Symbols to try, best first (newer SF Symbols names fall back to older ones).
        var glyphs: [String] {
            switch self {
            case .folder: ["folder.fill"]
            case .image: ["photo.fill"]
            case .video: ["play.fill"]
            case .audio: ["music.note"]
            case .pdf: ["richtext.page.fill", "doc.richtext.fill"]
            case .code: ["chevron.left.forwardslash.chevron.right"]
            case .text: ["text.alignleft"]
            case .document: ["pencil.line", "pencil"]
            case .spreadsheet: ["tablecells.fill"]
            case .presentation: ["chart.pie.fill"]
            case .archive: ["archivebox.fill"]
            case .diskImage: ["opticaldisc.fill", "opticaldiscdrive.fill"]
            case .font: ["textformat.characters", "textformat"]
            case .executable: ["terminal.fill"]
            case .web: ["globe"]
            case .design: ["paintpalette.fill"]
            case .model3d: ["cube.fill"]
            case .data: ["curlybraces"]
            case .generic: []
            }
        }

        var glyph: String { glyphs.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? "doc.fill" }
    }

    /// How much detail an icon gets: list rows, larger rows, grid.
    enum Tier: String {
        case small, medium, large
        init(_ size: CGFloat) { self = size < 24 ? .small : (size < 44 ? .medium : .large) }
    }

    // MARK: Classifying

    private static let byExtension: [String: Category] = {
        var m: [String: Category] = [:]
        func put(_ c: Category, _ exts: String) { for e in exts.split(separator: " ") { m[String(e)] = c } }
        put(.code, "swift m mm h hpp c cc cpp cs java kt kts go rs py rb php pl lua sh zsh bash fish js mjs cjs ts tsx jsx vue svelte dart scala r sql ex exs erl hs clj ml fs zig nim asm s gradle make cmake dockerfile")
        put(.web, "html htm css scss sass less webloc url")
        put(.text, "txt md markdown rst log ini cfg conf toml yaml yml env gitignore editorconfig tex")
        put(.data, "json xml plist csv tsv db sqlite sqlite3 parquet ndjson geojson")
        put(.document, "doc docx pages rtf rtfd odt epub")
        put(.spreadsheet, "xls xlsx numbers ods")
        put(.presentation, "ppt pptx key odp")
        put(.archive, "zip tar gz tgz bz2 xz 7z rar zst lz4 cpio xip")
        put(.diskImage, "dmg iso img sparseimage sparsebundle")
        put(.font, "ttf otf woff woff2 ttc")
        put(.design, "psd ai sketch fig xd afdesign afphoto indd svg")
        put(.model3d, "obj fbx stl usdz usd usda glb gltf blend 3ds dae")
        put(.executable, "command tool exe app bin run pkg mpkg")
        put(.pdf, "pdf")
        return m
    }()

    static func category(for item: FileItem) -> Category {
        if item.isFolder { return .folder }
        return category(forExtension: item.url.pathExtension)
    }

    static func category(forExtension raw: String) -> Category {
        let ext = raw.lowercased()
        if let c = byExtension[ext] { return c }
        guard let t = UTType(filenameExtension: ext) else { return .generic }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .pdf) { return .pdf }
        if t.conforms(to: .sourceCode) || t.conforms(to: .script) { return .code }
        if t.conforms(to: .archive) { return .archive }
        if t.conforms(to: .font) { return .font }
        if t.conforms(to: .presentation) { return .presentation }
        if t.conforms(to: .spreadsheet) { return .spreadsheet }
        if t.conforms(to: .html) { return .web }
        if t.conforms(to: .plainText) { return .text }
        if t.conforms(to: .text) || t.conforms(to: .content) { return .document }
        if t.conforms(to: .executable) || t.conforms(to: .unixExecutable) { return .executable }
        return .generic
    }

    /// Glyphs for folders with a known role.
    static func folderGlyph(_ path: String) -> String? {
        let home = NSHomeDirectory()
        switch path {
        case home: return "house.fill"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Documents": return "doc.fill"
        case home + "/Downloads": return "arrow.down.circle.fill"
        case home + "/Pictures": return "photo.fill"
        case home + "/Music": return "music.note"
        case home + "/Movies": return "film.fill"
        case home + "/Public": return "person.2.fill"
        case home + "/Library", "/Library", "/System/Library": return "books.vertical.fill"
        case home + "/Applications", "/Applications", "/System/Applications": return "square.grid.3x3.fill"
        case home + "/Sites": return "globe"
        case home + "/.Trash": return "trash.fill"
        case home + "/Pictures/Screenshots": return "camera.viewfinder"
        case "/Users": return "person.crop.circle.fill"
        case "/System": return "gearshape.fill"
        default:
            if path.hasPrefix(home + "/Library/Mobile Documents/com~apple~CloudDocs") && path.count == (home + "/Library/Mobile Documents/com~apple~CloudDocs").count { return "icloud.fill" }
            if path.hasPrefix(home + "/Library/CloudStorage/"), (path as NSString).pathComponents.count == (home as NSString).pathComponents.count + 3 { return "cloud.fill" }
            return nil
        }
    }

    // MARK: Public API

    private static let cache = NSCache<NSString, NSImage>()

    /// The icon for a file or folder at a point size. `nil` means "use the system icon" (apps, packages).
    static func icon(for item: FileItem, size: CGFloat, tint: NSColor? = nil) -> NSImage? {
        guard Settings.shared.iconStyle == .orbit else { return nil }
        if item.isPackage { return nil }
        let tier = Tier(size)
        if item.isFolder {
            let glyph = folderGlyph(item.url.path)
            let key = "folder|\(glyph ?? "")|\(tint?.hexString ?? "")|\(item.isSymlink)|\(tier.rawValue)" as NSString
            return cached(key) { folder(glyph: glyph, tint: tint, alias: item.isSymlink, tier: tier) }
        }
        let cat = category(for: item)
        let label = tier == .large ? extensionLabel(item.url.pathExtension) : ""
        let key = "file|\(cat.rawValue)|\(label)|\(tier.rawValue)|\(item.isSymlink)" as NSString
        return cached(key) { file(cat, label: label, alias: item.isSymlink, tier: tier) }
    }

    /// Up to five letters of the extension, or nothing when it's longer (it would only be cut off).
    static func extensionLabel(_ ext: String) -> String {
        let e = ext.uppercased()
        return e.count <= 5 ? e : ""
    }

    /// A sidebar, address-bar or menu icon for a place: its symbol, filled with the place's gradient.
    static func chip(for path: String, isVolume: Bool = false, external: Bool = false) -> NSImage {
        let key = "chip|\(path)|\(isVolume)|\(external)" as NSString
        return cached(key) {
            if isVolume { return chip(external ? "externaldrive.fill" : "internaldrive.fill", accent) }
            if path == "/" { return chip("desktopcomputer", accent) }
            return chip(folderGlyph(path) ?? "folder.fill", accent)
        }
    }

    static func chip(symbol: String, palette: Palette = accent) -> NSImage {
        cached("chip-s|\(symbol)|\(palette.top)|\(palette.bottom)" as NSString) { chip(symbol, palette) }
    }

    /// Every place icon's color: the system accent, read when drawn (the cache clears when it changes).
    static var accent: Palette { Palette(Theme.current.accent) }

    private static func cached(_ key: NSString, _ make: () -> NSImage) -> NSImage {
        if let i = cache.object(forKey: key) { return i }
        let i = make()
        cache.setObject(i, forKey: key)
        return i
    }

    static func clearCache() { cache.removeAllObjects() }

    // MARK: Drawing helpers

    /// Icons are drawn as vectors on a 64-point grid and re-rendered crisply at whatever size they're shown.
    private static func image(_ draw: @escaping (CGRect) -> Void) -> NSImage {
        NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in draw(r); return true }
    }

    private static func symbol(_ name: String, _ pointSize: CGFloat, _ weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
    }

    /// Draws a symbol fitted into `rect`, its shape filled by `fill`. It goes straight into the destination through a
    /// transparency layer, so it rasterizes at the size it's shown (an offscreen image here was drawn ~56 pt and
    /// shrunk, which blurred small icons). `design` picks the symbol's optical size: small designs have sturdier strokes.
    private static func drawGlyph(_ name: String, in rect: CGRect, weight: NSFont.Weight = .semibold, design: CGFloat? = nil, fill: @escaping (CGContext, CGRect) -> Void) {
        guard let base = symbol(name, design ?? rect.height, weight), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let s = base.size
        let f = min(rect.width / s.width, rect.height / s.height)
        let w = s.width * f, h = s.height * f
        let r = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        ctx.beginTransparencyLayer(in: r, auxiliaryInfo: nil)
        base.draw(in: r)
        ctx.saveGState()
        ctx.setBlendMode(.sourceIn)
        fill(ctx, r)
        ctx.restoreGState()
        ctx.endTransparencyLayer()
    }

    private static func drawGlyph(_ name: String, in rect: CGRect, color: NSColor, weight: NSFont.Weight = .semibold) {
        drawGlyph(name, in: rect, weight: weight) { ctx, b in ctx.setFillColor(color.cgColor); ctx.fill(b) }
    }

    /// Top to bottom, as light falls on a raised shape.
    private static func vertical(_ ctx: CGContext, _ top: NSColor, _ bottom: NSColor, _ b: CGRect) {
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1]) else { return }
        ctx.drawLinearGradient(g, start: CGPoint(x: b.midX, y: b.maxY), end: CGPoint(x: b.midX, y: b.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func withShadow(_ color: NSColor, blur: CGFloat, dy: CGFloat, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = color
        sh.shadowBlurRadius = blur
        sh.shadowOffset = NSSize(width: 0, height: dy)
        sh.set()
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func clipped(_ path: NSBezierPath, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A small white disc with an arrow, bottom-left: this is a link.
    private static func aliasBadge(_ r: CGRect) {
        let d = r.width * 0.28
        let c = CGRect(x: r.minX + r.width * 0.01, y: r.minY + r.height * 0.01, width: d, height: d)
        withShadow(NSColor.black.withAlphaComponent(0.3), blur: d * 0.12, dy: -d * 0.04) {
            NSColor.white.setFill()
            NSBezierPath(ovalIn: c).fill()
        }
        drawGlyph("arrow.turn.up.right", in: c.insetBy(dx: d * 0.25, dy: d * 0.25), color: NSColor(white: 0.18, alpha: 1), weight: .heavy)
    }

    // MARK: Place symbols

    /// A place's symbol, filled and lit: its color from a lighter top to a deeper bottom, with a fine shadow under it
    /// so it sits on the sidebar like a raised key. Drawn from SF Symbols' 15-point design, so it stays sharp at 1x.
    static func chip(_ glyph: String, _ p: Palette, alias: Bool = false) -> NSImage {
        let filled = glyph.hasSuffix(".fill") || NSImage(systemSymbolName: glyph + ".fill", accessibilityDescription: nil) == nil ? glyph : glyph + ".fill"
        let top = p.top.blended(withFraction: 0.18, of: .white) ?? p.top
        return image { r in
            let box = r.insetBy(dx: r.width * 0.06, dy: r.height * 0.06)
            withShadow(NSColor.black.withAlphaComponent(0.45), blur: 0.9, dy: -1) {
                drawGlyph(filled, in: box, weight: .medium, design: 15) { ctx, b in vertical(ctx, top, p.bottom, b) }
            }
            if alias { aliasBadge(r) }
        }
    }

    // MARK: Folders

    /// A folder's or file's color: the one the person gave it, otherwise the system accent.
    private static func folderPalette(_ tint: NSColor?) -> Palette {
        guard let t = (tint ?? Theme.current.accent).usingColorSpace(.sRGB) else { return accent }
        let light = t.blended(withFraction: 0.3, of: .white) ?? t
        let dark = t.blended(withFraction: 0.08, of: .black) ?? t
        return Palette((light.redComponent, light.greenComponent, light.blueComponent), (dark.redComponent, dark.greenComponent, dark.blueComponent))
    }

    /// A folder: a darker back with its tab, a bright front with a lit top edge, and a white symbol for special places.
    static func folder(glyph: String?, tint: NSColor? = nil, alias: Bool = false, tier: Tier = .large) -> NSImage {
        let p = folderPalette(tint)
        return image { r in
            let u = r.width / 64
            let x0 = 4 * u, x1 = 60 * u, y0 = (tier == .small ? 8 : 9) * u
            let backTop = 50 * u, tabTop = 55.5 * u, tabEnd = 25 * u
            let frontTop = (tier == .small ? 44.5 : 45.5) * u
            let rad = 6 * u

            let back = NSBezierPath()
            back.move(to: CGPoint(x: x0 + rad, y: y0))
            back.appendArc(from: CGPoint(x: x1, y: y0), to: CGPoint(x: x1, y: backTop), radius: rad)
            back.appendArc(from: CGPoint(x: x1, y: backTop), to: CGPoint(x: tabEnd, y: backTop), radius: rad)
            back.line(to: CGPoint(x: tabEnd + 6 * u, y: backTop))
            back.curve(to: CGPoint(x: tabEnd, y: tabTop), controlPoint1: CGPoint(x: tabEnd + 3 * u, y: backTop), controlPoint2: CGPoint(x: tabEnd + 3 * u, y: tabTop))
            back.appendArc(from: CGPoint(x: x0, y: tabTop), to: CGPoint(x: x0, y: y0), radius: rad * 0.8)
            back.appendArc(from: CGPoint(x: x0, y: y0), to: CGPoint(x: x1, y: y0), radius: rad)
            back.close()

            let backTopColor = p.mid.blended(withFraction: 0.12, of: .black) ?? p.mid
            let backBottomColor = p.bottom.blended(withFraction: 0.28, of: .black) ?? p.bottom
            let lift: () -> Void = { NSGradient(starting: backTopColor, ending: backBottomColor)!.draw(in: back, angle: -90) }
            if tier == .small { lift() } else { withShadow(NSColor.black.withAlphaComponent(0.28), blur: 2.4 * u, dy: -1.2 * u, lift) }

            // Front panel.
            let front = NSBezierPath(roundedRect: CGRect(x: x0, y: y0, width: x1 - x0, height: frontTop - y0), xRadius: rad, yRadius: rad)
            withShadow(NSColor.black.withAlphaComponent(0.22), blur: 2 * u, dy: 0.6 * u) {
                NSGradient(starting: p.top, ending: p.bottom)!.draw(in: front, angle: -90)
            }
            clipped(front) {
                // Soft sheen on the upper part, and a lit top edge.
                NSGradient(starting: NSColor.white.withAlphaComponent(0.26), ending: NSColor.white.withAlphaComponent(0))!
                    .draw(in: CGRect(x: x0, y: frontTop - 14 * u, width: x1 - x0, height: 14 * u), angle: -90)
                NSColor.white.withAlphaComponent(0.55).setFill()
                CGRect(x: x0, y: frontTop - 1.3 * u, width: x1 - x0, height: 1.3 * u).fill()
                // A faint darker floor gives the panel weight.
                NSGradient(starting: NSColor.black.withAlphaComponent(0), ending: NSColor.black.withAlphaComponent(0.12))!
                    .draw(in: CGRect(x: x0, y: y0, width: x1 - x0, height: 9 * u), angle: -90)
            }
            if let glyph {
                let size: CGFloat = tier == .small ? 26 : 22
                let cy = (y0 + frontTop) / 2 - 0.5 * u
                let box = CGRect(x: 32 * u - size * u / 2, y: cy - size * u / 2, width: size * u, height: size * u)
                withShadow(NSColor.black.withAlphaComponent(0.22), blur: 1.2 * u, dy: -0.6 * u) {
                    drawGlyph(glyph, in: box, color: NSColor.white.withAlphaComponent(0.95), weight: tier == .small ? .bold : .semibold)
                }
            }
            if alias { aliasBadge(r) }
        }
    }

    // MARK: Files

    /// A file: a page with a folded corner in the type's gradient, its symbol in white, and — at grid sizes — the extension.
    static func file(_ c: Category, label: String = "", alias: Bool = false, tier: Tier = .small) -> NSImage {
        // Every type in the accent; the symbol and the extension label tell them apart.
        let p = folderPalette(nil)
        let glyph: String? = c == .generic ? nil : c.glyph
        return image { r in
            let u = r.width / 64
            let pg: CGRect = tier == .small ? CGRect(x: 9 * u, y: 3 * u, width: 46 * u, height: 58 * u)
                                            : CGRect(x: 12 * u, y: 4 * u, width: 40 * u, height: 56 * u)
            let rad = (tier == .small ? 8 : 7) * u
            let fold = pg.width * 0.34
            let page = NSBezierPath()
            page.move(to: CGPoint(x: pg.minX + rad, y: pg.minY))
            page.appendArc(from: CGPoint(x: pg.maxX, y: pg.minY), to: CGPoint(x: pg.maxX, y: pg.maxY), radius: rad)
            page.appendArc(from: CGPoint(x: pg.maxX, y: pg.maxY - fold), to: CGPoint(x: pg.maxX - fold, y: pg.maxY), radius: 2.2 * u)
            page.appendArc(from: CGPoint(x: pg.maxX - fold, y: pg.maxY), to: CGPoint(x: pg.minX, y: pg.maxY), radius: 2.2 * u)
            page.appendArc(from: CGPoint(x: pg.minX, y: pg.maxY), to: CGPoint(x: pg.minX, y: pg.minY), radius: rad)
            page.appendArc(from: CGPoint(x: pg.minX, y: pg.minY), to: CGPoint(x: pg.maxX, y: pg.minY), radius: rad)
            page.close()

            let body = { NSGradient(starting: p.top, ending: p.bottom)!.draw(in: page, angle: -90) }
            if tier == .small { withShadow(NSColor.black.withAlphaComponent(0.18), blur: 1.4 * u, dy: -0.7 * u, body) }
            else { withShadow(NSColor.black.withAlphaComponent(0.26), blur: 2.6 * u, dy: -1.3 * u, body) }

            clipped(page) {
                // Light from the top left.
                NSGradient(starting: NSColor.white.withAlphaComponent(0.24), ending: NSColor.white.withAlphaComponent(0))!
                    .draw(in: pg, angle: -60)
                // The folded corner's shadow on the page.
                NSGradient(starting: NSColor.black.withAlphaComponent(0.16), ending: NSColor.black.withAlphaComponent(0))!
                    .draw(in: CGRect(x: pg.maxX - fold - 1 * u, y: pg.maxY - fold - 5 * u, width: fold + 1 * u, height: fold + 5 * u), angle: -135)
            }
            // The fold itself: a lighter triangle with a rounded inner corner.
            let flap = NSBezierPath()
            flap.move(to: CGPoint(x: pg.maxX - fold, y: pg.maxY - 1.2 * u))
            flap.line(to: CGPoint(x: pg.maxX - fold, y: pg.maxY - fold + rad * 0.9))
            flap.appendArc(from: CGPoint(x: pg.maxX - fold, y: pg.maxY - fold), to: CGPoint(x: pg.maxX, y: pg.maxY - fold), radius: rad * 0.9)
            flap.line(to: CGPoint(x: pg.maxX - 1.2 * u, y: pg.maxY - fold))
            flap.close()
            let flapTop = p.top.blended(withFraction: 0.55, of: .white) ?? p.top
            let flapBottom = p.top.blended(withFraction: 0.25, of: .white) ?? p.top
            NSGradient(starting: flapTop, ending: flapBottom)!.draw(in: flap, angle: -45)

            // A hairline keeps the edge crisp on dark backgrounds.
            NSColor.white.withAlphaComponent(0.16).setStroke()
            page.lineWidth = 0.8 * u
            page.stroke()

            if let glyph {
                let gs: CGFloat, cy: CGFloat
                switch tier {
                case .small: gs = 25 * u; cy = pg.minY + pg.height * 0.40
                case .medium: gs = 20 * u; cy = pg.minY + pg.height * 0.42
                case .large: gs = 18 * u; cy = pg.minY + pg.height * (label.isEmpty ? 0.44 : 0.53)
                }
                withShadow(NSColor.black.withAlphaComponent(0.18), blur: 1 * u, dy: -0.5 * u) {
                    drawGlyph(glyph, in: CGRect(x: pg.midX - gs / 2, y: cy - gs / 2, width: gs, height: gs),
                              color: NSColor.white.withAlphaComponent(0.97), weight: tier == .small ? .bold : .semibold)
                }
            }
            if !label.isEmpty {
                var fs = 7.6 * u
                var attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fs, weight: .bold),
                                                            .foregroundColor: NSColor.white.withAlphaComponent(0.92), .kern: 0.5 * u]
                var size = (label as NSString).size(withAttributes: attrs)
                let maxW = pg.width - 8 * u
                if size.width > maxW {
                    fs *= maxW / size.width
                    attrs[.font] = NSFont.systemFont(ofSize: fs, weight: .bold)
                    size = (label as NSString).size(withAttributes: attrs)
                }
                (label as NSString).draw(at: CGPoint(x: pg.midX - size.width / 2, y: pg.minY + 9 * u - size.height / 2), withAttributes: attrs)
            }
            if alias { aliasBadge(r) }
        }
    }
}

private extension NSColor {
    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return description }
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
