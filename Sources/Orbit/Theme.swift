import AppKit
import OrbitCore

extension Notification.Name {
    /// The theme (or the list of themes) changed.
    static let orbitThemeChanged = Notification.Name("OrbitThemeChanged")
}

/// Colors and shape. Themes are JSON files in Orbit's Themes folder; the built-in ones live here.
///
/// Orbit is an observatory at night: graphite surfaces, text in three greys, and one accent — the Mac's own, from
/// System Settings › Appearance — kept for icons, the main action, the selection and the figure that matters.
/// Color otherwise belongs to what's shown: photos, file icons, planets.
struct Theme: Equatable {
    var name = "Orbit Dark"
    var isDark = true
    var background = NSColor(srgbRed: 0.078, green: 0.078, blue: 0.086, alpha: 1)
    var foreground = NSColor(srgbRed: 0.925, green: 0.918, blue: 0.906, alpha: 1)
    var primary = NSColor.controlAccentColor
    var selection = NSColor.controlAccentColor
    var destructive = NSColor(srgbRed: 0.91, green: 0.42, blue: 0.38, alpha: 1)
    /// The one accent: the system's, so it changes when the person changes it in System Settings. Theme files may
    /// name their own. (`accent2` is read from older theme files and ignored: there are no gradients.)
    var accent = NSColor.controlAccentColor
    var accent2 = NSColor.controlAccentColor
    /// The soft light behind the window's content: the lamp, in the accent, and the night outside.
    var halo: [NSColor] = [NSColor.controlAccentColor, NSColor(srgbRed: 0.36, green: 0.44, blue: 0.58, alpha: 1)]
    /// Corner radius of cards and dialogs; rows use a smaller one.
    var radius: CGFloat = 10
    /// How solid the window is: 1 is opaque, lower lets more of the desktop through.
    var windowOpacity: CGFloat = 0.62
    /// Built in (can't be deleted or overwritten; editing makes a copy).
    var builtIn = false

    static var current = Theme()

    var text: NSColor { foreground }
    var dimText: NSColor { foreground.withAlphaComponent(0.6) }
    var faintText: NSColor { foreground.withAlphaComponent(0.4) }
    var border: NSColor { foreground.withAlphaComponent(0.08) }
    /// Text and marks drawn on the accent: white, or dark ink on a light accent (yellow, green).
    var onAccent: NSColor {
        let c = accent.usingColorSpace(.sRGB) ?? accent
        let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        return lum > 0.6 ? NSColor(srgbRed: 0.09, green: 0.075, blue: 0.055, alpha: 1) : .white
    }
    var hover: NSColor { foreground.withAlphaComponent(0.07) }
    var card: NSColor { foreground.withAlphaComponent(0.07) }
    /// The surface the files sit on, right of the sidebar; the sidebar's current row is the same color, a tab into it.
    var sheet: NSColor { isDark ? foreground.withAlphaComponent(0.06) : NSColor.white.withAlphaComponent(0.6) }
    var selectionFill: NSColor { selection.withAlphaComponent(isDark ? 0.24 : 0.28) }
    var selectionInactive: NSColor { foreground.withAlphaComponent(0.13) }
    var dropHighlight: NSColor { selection.withAlphaComponent(0.28) }
    /// Selected-row corners, as macOS draws them (about 10 on a 28-point row), growing with the window.
    var rowRadius: CGFloat { Theme.s(max(3, radius * 0.8)) }
    var appearance: NSAppearance? { NSAppearance(named: isDark ? .darkAqua : .aqua) }

    /// Fonts grow and shrink with the window (see `UIScale`) and the Text Size setting.
    static func font(_ size: CGFloat = 13, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: (size * UIScale.last * UIScale.textFactor).halfPoint, weight: weight)
    }
    static func mono(_ size: CGFloat = 12) -> NSFont {
        .monospacedDigitSystemFont(ofSize: (size * UIScale.last * UIScale.textFactor).halfPoint, weight: .regular)
    }
    /// A length scaled with the window.
    static func s(_ v: CGFloat) -> CGFloat { (v * UIScale.last).rounded() }
    /// A length scaled with the window and text size (row heights).
    static func st(_ v: CGFloat) -> CGFloat { (v * UIScale.last * (1 + (UIScale.textFactor - 1) * 0.8)).rounded() }

    /// The accent at both ends, for code that draws a gradient: Orbit has no hue gradients.
    func accentColors(_ alpha: CGFloat = 1) -> [NSColor] { [accent.withAlphaComponent(alpha), accent.withAlphaComponent(alpha)] }

    // MARK: Built-in themes

    static let orbitDark = Theme(builtIn: true)

    static let orbitLight: Theme = {
        var t = Theme()
        t.name = "Orbit Light"
        t.isDark = false
        t.background = NSColor(srgbRed: 0.957, green: 0.953, blue: 0.945, alpha: 1)
        t.foreground = NSColor(srgbRed: 0.11, green: 0.105, blue: 0.098, alpha: 1)
        t.destructive = NSColor(srgbRed: 0.72, green: 0.22, blue: 0.19, alpha: 1)
        t.halo = [NSColor.controlAccentColor, NSColor(srgbRed: 0.55, green: 0.62, blue: 0.74, alpha: 1)]
        t.windowOpacity = 0.72
        t.builtIn = true
        return t
    }()

    static let builtIns = [orbitDark, orbitLight]
}

// MARK: - Theme files

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let a = s.count == 8 ? CGFloat(v & 0xFF) / 255 : 1
        let rgb = s.count == 8 ? v >> 8 : v
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: a)
    }

    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()), b = Int((c.blueComponent * 255).rounded())
        let a = Int((c.alphaComponent * 255).rounded())
        return a == 255 ? String(format: "#%02X%02X%02X", r, g, b) : String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }
}

/// What a theme file holds.
struct ThemeFile: Codable {
    var name: String
    var isDark: Bool
    var background: String
    var foreground: String
    var primary: String
    var selection: String
    var destructive: String
    var accent: String?
    var accent2: String?
    var halo: [String]?
    var radius: Double
    var windowOpacity: Double

    init(_ t: Theme) {
        name = t.name; isDark = t.isDark; background = t.background.hex; foreground = t.foreground.hex; primary = t.primary.hex
        selection = t.selection.hex; destructive = t.destructive.hex; accent = t.accent.hex; accent2 = t.accent2.hex
        halo = t.halo.map(\.hex); radius = Double(t.radius); windowOpacity = Double(t.windowOpacity)
    }

    var theme: Theme {
        var t = isDark ? Theme.orbitDark : Theme.orbitLight
        t.builtIn = false
        t.name = name
        t.isDark = isDark
        t.background = NSColor(hex: background) ?? t.background
        t.foreground = NSColor(hex: foreground) ?? t.foreground
        t.primary = NSColor(hex: primary) ?? t.primary
        t.selection = NSColor(hex: selection) ?? t.selection
        t.destructive = NSColor(hex: destructive) ?? t.destructive
        if let a = accent.flatMap(NSColor.init(hex:)) { t.accent = a }
        t.accent2 = t.accent   // older files name a second gradient color; Orbit draws one accent
        if let h = halo?.compactMap(NSColor.init(hex:)), !h.isEmpty { t.halo = h }
        t.radius = CGFloat(min(max(0, radius), 24))
        t.windowOpacity = CGFloat(min(max(0.2, windowOpacity), 1))
        return t
    }
}

/// Loads themes from the Themes folder, picks the current one, and reloads when files change.
final class ThemeStore {
    static let shared = ThemeStore()
    private(set) var userThemes: [Theme] = []
    private var source: DispatchSourceFileSystemObject?
    private var appearanceObserver: NSKeyValueObservation?

    var folder: URL { StateStore.directory.appendingPathComponent("Themes", isDirectory: true) }
    var all: [Theme] { Theme.builtIns + userThemes }

    func start() {
        // The accent is the system's: when it changes in System Settings, everything drawn with it redraws.
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { _ in
            NotificationCenter.default.post(name: .orbitThemeChanged, object: nil)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        reload()
        watch()
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { if Settings.shared.matchSystemTheme { self?.apply() } }
        }
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        userThemes = files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { u in
            (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(ThemeFile.self, from: $0) }?.theme
        }
        apply()
    }

    private func watch() {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in
            // Editors often write in two steps; wait for the dust to settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.reload() }
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    func theme(named name: String) -> Theme? { all.first { $0.name == name } }

    /// The theme Orbit should show right now.
    var chosen: Theme {
        let s = Settings.shared
        if s.matchSystemTheme {
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return theme(named: dark ? s.darkThemeName : s.lightThemeName) ?? (dark ? .orbitDark : .orbitLight)
        }
        return theme(named: s.themeName) ?? .orbitDark
    }

    func apply() {
        let t = chosen
        guard t != Theme.current else { return }
        Theme.current = t
        NotificationCenter.default.post(name: .orbitThemeChanged, object: nil)
    }

    func fileURL(for name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return folder.appendingPathComponent(safe + ".json")
    }

    func save(_ t: Theme, replacing old: String? = nil) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(ThemeFile(t))
        if let old, old != t.name { try? FileManager.default.removeItem(at: fileURL(for: old)) }
        try data.write(to: fileURL(for: t.name), options: .atomic)
        reload()
    }

    /// Moves a theme file to the Trash.
    func delete(_ name: String) throws {
        try FileManager.default.trashItem(at: fileURL(for: name), resultingItemURL: nil)
        reload()
    }

    func uniqueName(_ base: String) -> String {
        var n = base, i = 2
        while theme(named: n) != nil { n = "\(base) \(i)"; i += 1 }
        return n
    }
}

extension NSImage {
    static func symbol(_ name: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: (size * UIScale.last).halfPoint, weight: weight))
    }
}

extension NSView {
    func roundedFill(_ rect: NSRect, _ color: NSColor, _ radius: CGFloat) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Fills a rounded rect with Orbit's accent gradient.
    func gradientFill(_ rect: NSRect, radius: CGFloat, alpha: CGFloat = 1, angle: CGFloat = 0) {
        let p = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGradient(colors: Theme.current.accentColors(alpha))?.draw(in: p, angle: angle)
    }

    /// Strokes a rounded rect with the accent gradient.
    func gradientStroke(_ rect: NSRect, radius: CGFloat, width: CGFloat = 1.5, alpha: CGFloat = 1) {
        guard let ctx = NSGraphicsContext.current else { return }
        ctx.saveGraphicsState()
        let outer = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let inner = NSBezierPath(roundedRect: rect.insetBy(dx: width, dy: width), xRadius: max(0, radius - width), yRadius: max(0, radius - width))
        outer.append(inner.reversed)
        outer.windingRule = .evenOdd
        outer.addClip()
        NSGradient(colors: Theme.current.accentColors(alpha))?.draw(in: rect, angle: 0)
        ctx.restoreGraphicsState()
    }
}

/// A label that never takes clicks or the keyboard.
func makeLabel(_ text: String = "", size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = Theme.current.text) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = Theme.font(size, weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingMiddle
    l.cell?.truncatesLastVisibleLine = true
    l.drawsBackground = false
    l.isBordered = false
    return l
}

/// A borderless icon button that glows on hover, springs when pressed and ticks the mouse's haptics.
final class HoverButton: NSButton {
    var hoverColor: NSColor?
    var symbolName: String?
    var symbolSize: CGFloat = 12
    /// Draw the accent gradient behind the icon while on.
    var isOn = false { didSet { needsDisplay = true } }
    private var glow: CGFloat = 0
    private lazy var tween = Tween { [weak self] v in self?.glow = v; self?.needsDisplay = true }
    private var area: NSTrackingArea?

    convenience init(symbol: String, size: CGFloat = 12, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        symbolName = symbol
        symbolSize = size
        image = .symbol(symbol, size, .medium)
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = Theme.current.dimText
        self.target = target
        self.action = action
        setButtonType(.momentaryChange)
    }

    /// Re-renders the symbol after the window scale changed.
    func rescale() {
        if let symbolName { image = .symbol(symbolName, symbolSize, .medium) }
        contentTintColor = isOn ? Theme.current.text : Theme.current.dimText
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        tween.animate(to: 1, speed: 0.35)
        contentTintColor = Theme.current.text
        Haptics.shared.hover(self)
    }
    override func mouseExited(with event: NSEvent) {
        tween.animate(to: 0, speed: 0.2)
        contentTintColor = isOn ? Theme.current.text : Theme.current.dimText
    }
    override func mouseDown(with event: NSEvent) {
        Anim.press(self)
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = min(bounds.height, bounds.width) / 2.6
        if isOn { gradientFill(bounds.insetBy(dx: 1, dy: 1), radius: r, alpha: 0.45) }
        if glow > 0.01 { roundedFill(bounds, (hoverColor ?? Theme.current.foreground.withAlphaComponent(0.1)).withAlphaComponent(0.1 * glow + 0.02 * glow), r) }
        super.draw(dirtyRect)
    }
}
