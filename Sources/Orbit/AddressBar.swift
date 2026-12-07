import AppKit
import OrbitCore

/// The toolbar under the tabs: back, forward, up and refresh; an address field showing the active pane's
/// folder (click to type or paste a path, Return to go there; crumbs and their ▸ menus jump around);
/// copy-path and recent-places buttons. Search is the floating button at the bottom-right of the files.
final class AddressBar: NSView {
    weak var controller: BrowserWindowController?
    private let back = HoverButton(symbol: "chevron.left", size: 12, target: nil, action: #selector(BrowserWindowController.goBack(_:)))
    private let forward = HoverButton(symbol: "chevron.right", size: 12, target: nil, action: #selector(BrowserWindowController.goForward(_:)))
    private let up = HoverButton(symbol: "arrow.up", size: 12, target: nil, action: #selector(BrowserWindowController.goToParent(_:)))
    private let refresh = HoverButton(symbol: "arrow.clockwise", size: 11.5, target: nil, action: #selector(BrowserWindowController.refresh(_:)))
    let field = AddressField()

    override init(frame: NSRect) {
        super.init(frame: frame)
        back.toolTip = "Back (⌘[)"
        forward.toolTip = "Forward (⌘])"
        up.toolTip = "Enclosing Folder (⌘↑)"
        refresh.toolTip = "Refresh (⌘R)"
        for v in [back, forward, up, refresh, field] as [NSView] { addSubview(v) }
        field.bar = self
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = bounds.height
        let b = Theme.s(26)
        var x = Theme.s(10)
        for btn in [back, forward, up, refresh] {
            btn.frame = NSRect(x: x, y: (h - b) / 2, width: b, height: b)
            btn.rescale()
            x += b + Theme.s(2)
        }
        x += Theme.s(6)
        let fh = Theme.st(28)
        field.frame = NSRect(x: x, y: (h - fh) / 2, width: max(60, bounds.width - x - Theme.s(12)), height: fh)
    }

    /// The active pane changed folder (or a different pane became active).
    func update() {
        guard let pane = controller?.activePane else { return }
        back.isEnabled = pane.canGoBack
        forward.isEnabled = pane.canGoForward
        up.isEnabled = pane.currentURL.path != "/" && pane.currentURL.path != ""
        field.url = pane.currentURL
        field.searchTitle = pane.isSearching ? pane.searchTitle : nil
    }

    func rescale() {
        for b in [back, forward, up, refresh] { b.rescale() }
        field.needsLayout = true
        field.rebuild()
        needsLayout = true
    }
}

// MARK: - Address field

/// Breadcrumbs inside a field. Click the empty part (or press ⌘L) to type a path; the whole path is
/// selected so ⌘C copies it and a paste replaces it. Return goes there.
final class AddressField: NSView, NSTextFieldDelegate {
    weak var bar: AddressBar?
    var url = URL(fileURLWithPath: "/") { didSet { if url != oldValue { rebuild() } } }
    var searchTitle: String? { didSet { if searchTitle != oldValue { rebuild() } } }
    private var crumbs: [AddressCrumb] = []
    private let iconView = NSImageView()
    private let copyButton = HoverButton(symbol: "doc.on.doc", size: 11, target: nil, action: nil)
    private let recentButton = HoverButton(symbol: "clock.arrow.circlepath", size: 11, target: nil, action: nil)
    private(set) var editor: NSTextField?
    private let suggestions = SuggestionList()
    private var hovering = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)
        copyButton.target = self
        copyButton.action = #selector(copyPath)
        copyButton.toolTip = "Copy Path (⌥⌘C)"
        recentButton.target = self
        recentButton.action = #selector(showRecents)
        recentButton.toolTip = "Recent Places"
        addSubview(copyButton)
        addSubview(recentButton)
        suggestions.onPick = { [weak self] u in self?.go(to: u) }
        setAccessibilityRole(.group)
        setAccessibilityLabel("Address")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    var pane: PaneController? { bar?.controller?.activePane }

    func rebuild() {
        crumbs.forEach { $0.removeFromSuperview() }
        crumbs = []
        if let searchTitle {
            let c = AddressCrumb(title: searchTitle, url: nil, isLast: true, field: self)
            crumbs = [c]
        } else {
            let parts = AddressField.parts(for: url)
            crumbs = parts.enumerated().map { i, p in AddressCrumb(title: p.title, url: p.url, isLast: i == parts.count - 1, field: self) }
        }
        crumbs.forEach { addSubview($0) }
        iconView.image = searchTitle != nil ? NSImage.symbol("magnifyingglass", 12, .semibold)
            : url.isFileURL ? OrbitIcons.chip(for: url.path, isVolume: url.path == "/" || url.path.hasPrefix("/Volumes/") && url.pathComponents.count == 3, external: false)
            : NSImage.symbol("network", 12, .semibold)
        iconView.contentTintColor = Theme.current.accent
        needsLayout = true
    }

    /// Crumbs for a local folder or a server location.
    static func parts(for url: URL) -> [(title: String, url: URL)] {
        if url.isFileURL { return PathInput.crumbs(for: url) }
        var out: [(String, URL)] = []
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        c.path = "/"
        let root = c.url!
        out.append((RemoteManager.shared.location(for: url)?.displayName ?? url.host ?? "Server", root))
        var path = ""
        for comp in url.path.split(separator: "/") {
            path += "/" + comp
            c.path = path
            out.append((String(comp), c.url!))
        }
        return out
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let isz = Theme.s(16)
        iconView.frame = NSRect(x: Theme.s(9), y: (h - isz) / 2, width: isz, height: isz)
        let bs = Theme.s(22)
        recentButton.frame = NSRect(x: bounds.width - bs - 4, y: (h - bs) / 2, width: bs, height: bs)
        copyButton.frame = NSRect(x: recentButton.frame.minX - bs, y: (h - bs) / 2, width: bs, height: bs)
        copyButton.rescale(); recentButton.rescale()
        if let editor {
            editor.font = Theme.font(12.5)
            let eh = ceil(editor.font!.ascender - editor.font!.descender + editor.font!.leading) + 4
            editor.frame = NSRect(x: iconView.frame.maxX + 6, y: (h - eh) / 2, width: copyButton.frame.minX - iconView.frame.maxX - 10, height: eh)
            crumbs.forEach { $0.isHidden = true }
            return
        }
        // Crumbs from the right: the current folder always shows; earlier ones fold into the first crumb's menu.
        let start = iconView.frame.maxX + 4
        let avail = copyButton.frame.minX - start - 6
        var widths = crumbs.map(\.naturalWidth)
        var first = 0
        func total() -> CGFloat { widths[first...].reduce(0, +) }
        while total() > avail, first < crumbs.count - 1 { first += 1 }
        if total() > avail { widths[crumbs.count - 1] = max(40, avail) }
        var x = start
        for (i, c) in crumbs.enumerated() {
            c.isHidden = i < first
            c.foldedBefore = i == first && first > 0 ? Array(crumbs[..<first].compactMap { $0.url }) : []
            guard !c.isHidden else { continue }
            c.frame = NSRect(x: x, y: (h - Theme.st(22)) / 2, width: widths[i], height: Theme.st(22))
            x += widths[i]
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let r = bounds.height / 2
        let editing = editor != nil
        roundedFill(bounds.insetBy(dx: 0.5, dy: 0.5), t.foreground.withAlphaComponent(editing ? 0.1 : hovering ? 0.085 : 0.06), r)
        if editing { gradientStroke(bounds.insetBy(dx: 0.5, dy: 0.5), radius: r, width: 1.3, alpha: 0.9) }
        else {
            t.border.setStroke()
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
            p.lineWidth = 1
            p.stroke()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func cursorUpdate(with event: NSEvent) { NSCursor.iBeam.set() }

    override func mouseDown(with event: NSEvent) { beginEditing() }

    // MARK: Editing

    func beginEditing(text: String? = nil) {
        guard editor == nil else { editor?.currentEditor()?.selectAll(nil); return }
        let f = NSTextField(string: text ?? PathInput.display(url))
        f.isBezeled = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.textColor = Theme.current.text
        f.font = Theme.font(12.5)
        f.delegate = self
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        f.lineBreakMode = .byClipping
        f.placeholderString = "Type or paste a path"
        addSubview(f)
        editor = f
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(f)
        if text == nil { f.currentEditor()?.selectAll(nil) }
        else { f.currentEditor()?.selectedRange = NSRange(location: (f.stringValue as NSString).length, length: 0) }
        needsDisplay = true
    }

    func endEditing() {
        guard let f = editor else { return }
        editor = nil
        f.delegate = nil
        f.removeFromSuperview()
        suggestions.close()
        crumbs.forEach { $0.isHidden = false }
        needsLayout = true
        needsDisplay = true
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = editor, let pane else { return }
        let list = PathInput.suggestions(f.stringValue, relativeTo: pane.currentURL, showHidden: Settings.shared.showHidden)
        if list.isEmpty { suggestions.close() } else { suggestions.show(list, below: self) }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // Clicking elsewhere puts the crumbs back.
        DispatchQueue.main.async { [weak self] in
            guard let self, let f = self.editor, self.window?.firstResponder !== f.currentEditor() else { return }
            self.endEditing()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(cancelOperation(_:)):
            if suggestions.isOpen { suggestions.close(); return true }
            endEditing()
            pane?.focus()
            return true
        case #selector(insertNewline(_:)):
            if let u = suggestions.selected { go(to: u) } else { commit() }
            return true
        case #selector(moveDown(_:)): if suggestions.isOpen { suggestions.move(1); return true }
        case #selector(moveUp(_:)): if suggestions.isOpen { suggestions.move(-1); return true }
        case #selector(insertTab(_:)):
            // Tab completes the highlighted (or first) suggestion and keeps typing.
            if let u = suggestions.selected ?? suggestions.first, let f = editor {
                f.stringValue = u.path + "/"
                f.currentEditor()?.selectedRange = NSRange(location: (f.stringValue as NSString).length, length: 0)
                controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                return true
            }
        default: break
        }
        return false
    }

    private func commit() {
        guard let f = editor, let pane else { return }
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Server addresses open a connection; local paths are resolved against the folder.
        if text.contains("://"), !text.hasPrefix("file://") {
            endEditing()
            RemoteManager.shared.open(address: text, in: pane)
            return
        }
        guard let u = PathInput.resolve(text.replacingOccurrences(of: "\\ ", with: " "), relativeTo: pane.currentURL) else { endEditing(); return }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) {
            if isDir.boolValue { go(to: u) }
            else {
                // A file: show it selected in its folder.
                endEditing()
                pane.navigate(to: u.deletingLastPathComponent(), select: [u])
                pane.focus()
            }
        } else {
            NSSound.beep()
            Haptics.shared.alert()
            ToastCenter.shared.show("“\(text)” doesn't exist", style: .attention)
            shake()
        }
    }

    func go(to u: URL) {
        endEditing()
        pane?.navigate(to: u)
        pane?.focus()
    }

    private func shake() {
        guard Anim.enabled else { return }
        wantsLayer = true
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [0, -7, 6, -4, 3, 0]
        a.duration = 0.32
        layer?.add(a, forKey: "shake")
    }

    @objc func copyPath() {
        let s = PathInput.display(url)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        copyButton.image = .symbol("checkmark", 11, .bold)
        copyButton.contentTintColor = Theme.current.accent
        Anim.press(copyButton)
        ToastCenter.shared.show("Copied “\(s)”", style: .success, symbol: "doc.on.clipboard.fill")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.copyButton.rescale() }
    }

    @objc private func showRecents() {
        let m = NSMenu()
        let recents = Settings.shared.recentLocations.filter { $0 != PathInput.display(url) }
        if recents.isEmpty { m.addItem(withTitle: "No recent places", action: nil, keyEquivalent: "").isEnabled = false }
        for p in recents.prefix(15) {
            let u = p.contains("://") ? URL(string: p) : URL(fileURLWithPath: p)
            guard let u else { continue }
            let item = ClosureMenuItem(title: u.isFileURL ? FileManager.default.displayName(atPath: p) : p) { [weak self] in self?.go(to: u) }
            item.toolTip = p
            item.image = u.isFileURL ? OrbitIcons.chip(for: p, isVolume: false, external: false) : NSImage.symbol("network", 12)
            m.addItem(item)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Clear Recent Places") { Settings.shared.recentLocations = [] })
        m.popUp(positioning: nil, at: NSPoint(x: recentButton.frame.minX, y: bounds.maxY + 4), in: self)
    }

    func crumbClicked(_ c: AddressCrumb) {
        guard let u = c.url else { return }
        if NSEvent.modifierFlags.contains(.command) { bar?.controller?.openInNewTab(u) } else { go(to: u) }
    }

    /// The ▸ after a crumb lists the folders inside it, Windows-style.
    func showChildren(of u: URL, from c: AddressCrumb) {
        let m = NSMenu()
        if !c.foldedBefore.isEmpty {
            for f in c.foldedBefore {
                m.addItem(ClosureMenuItem(title: f.isFileURL ? (f.path == "/" ? "This Mac" : FileManager.default.displayName(atPath: f.path)) : f.lastPathComponent) { [weak self] in self?.go(to: f) })
            }
            m.addItem(.separator())
        }
        let kids: [URL]
        if u.isFileURL {
            kids = ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                                  options: Settings.shared.showHidden ? [] : [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        } else { kids = [] }
        for k in kids.prefix(60) {
            let item = ClosureMenuItem(title: k.lastPathComponent) { [weak self] in self?.go(to: k) }
            item.image = OrbitIcons.chip(for: k.path, isVolume: false, external: false)
            m.addItem(item)
        }
        if kids.isEmpty, c.foldedBefore.isEmpty { m.addItem(withTitle: "No folders", action: nil, keyEquivalent: "").isEnabled = false }
        m.popUp(positioning: nil, at: NSPoint(x: c.frame.maxX - Theme.s(16), y: bounds.maxY + 4), in: self)
    }
}

/// One crumb: its name (click to go) and a ▸ (click for the folders inside).
final class AddressCrumb: NSView {
    let title: String
    let url: URL?
    let isLast: Bool
    weak var field: AddressField?
    var foldedBefore: [URL] = []
    private var hoverPart = 0 { didSet { if hoverPart != oldValue { needsDisplay = true; if hoverPart != 0 { Haptics.shared.hover(self) } } } }
    private var area: NSTrackingArea?

    init(title: String, url: URL?, isLast: Bool, field: AddressField) {
        self.title = title
        self.url = url
        self.isLast = isLast
        self.field = field
        super.init(frame: .zero)
        toolTip = url.map(PathInput.display)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var attrs: [NSAttributedString.Key: Any] {
        [.font: Theme.font(12.5, isLast ? .semibold : .regular), .foregroundColor: isLast ? Theme.current.text : Theme.current.dimText]
    }
    private var chevronW: CGFloat { url == nil ? 0 : Theme.s(16) }
    var naturalWidth: CGFloat { ceil((title as NSString).size(withAttributes: attrs).width) + Theme.s(12) + chevronW }

    override func draw(_ dirtyRect: NSRect) {
        let textRect = NSRect(x: 0, y: 0, width: bounds.width - chevronW, height: bounds.height)
        if hoverPart == 1 { roundedFill(textRect.insetBy(dx: 1, dy: 1), Theme.current.hover, 6) }
        if hoverPart == 2 { roundedFill(NSRect(x: textRect.maxX, y: 1, width: chevronW, height: bounds.height - 2), Theme.current.hover, 6) }
        if dropping { gradientFill(textRect.insetBy(dx: 1, dy: 1), radius: 6, alpha: 0.4) }
        let s = title as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(with: NSRect(x: Theme.s(6), y: (bounds.height - sz.height) / 2, width: textRect.width - Theme.s(10), height: sz.height),
               options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attrs)
        if url != nil, let img = NSImage.symbol("chevron.right", 8, .semibold)?.tinted(Theme.current.faintText) {
            img.draw(in: NSRect(x: textRect.maxX + (chevronW - img.size.width) / 2, y: (bounds.height - img.size.height) / 2,
                                width: img.size.width, height: img.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area!)
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hoverPart = p.x > bounds.width - chevronW ? 2 : 1
    }
    override func mouseExited(with event: NSEvent) { hoverPart = 0 }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let url else { field?.beginEditing(); return }
        if p.x > bounds.width - chevronW { field?.showChildren(of: url, from: self) }
        else if !foldedBefore.isEmpty && p.x < Theme.s(14) { field?.showChildren(of: url, from: self) }
        else { Anim.press(self); field?.crumbClicked(self) }
    }

    // Dropping files on a crumb copies or moves them there.
    private var dropping = false { didSet { needsDisplay = true } }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let url, url.isFileURL else { return [] }
        let op = Transfers.validate(sender, onto: url)
        if !op.isEmpty, !dropping { dropping = true; Haptics.shared.snap() }
        return op
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropping = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropping = false
        guard let url else { return false }
        return Transfers.performDrop(sender, onto: url, window: window)
    }
}

/// The drop-down of folder suggestions under the address field.
final class SuggestionList: NSView {
    private var items: [URL] = []
    private var index = -1
    private weak var anchor: NSView?
    var onPick: ((URL) -> Void)?
    var isOpen: Bool { superview != nil }
    var selected: URL? { items.indices.contains(index) ? items[index] : nil }
    var first: URL? { items.first }
    private var area: NSTrackingArea?

    override var isFlipped: Bool { true }

    func show(_ list: [URL], below anchor: NSView) {
        items = list
        index = -1
        self.anchor = anchor
        guard let root = anchor.window?.contentView else { return }
        let rowH = Theme.st(26)
        let r = anchor.convert(anchor.bounds, to: root)
        let flipped = root.isFlipped
        let h = CGFloat(list.count) * rowH + 10
        frame = NSRect(x: r.minX, y: flipped ? r.maxY + 4 : r.minY - 4 - h, width: max(r.width * 0.7, 320), height: h)
        if superview == nil {
            root.addSubview(self)
            wantsLayer = true
            layer?.shadowOpacity = 0.35
            layer?.shadowRadius = 16
            alphaValue = 0
            Anim.run(0.15, { self.animator().alphaValue = 1 })
            if !Anim.enabled { alphaValue = 1 }
        }
        needsDisplay = true
    }

    func close() { removeFromSuperview() }

    func move(_ d: Int) {
        guard !items.isEmpty else { return }
        index = (index + d + items.count + (index < 0 && d < 0 ? 1 : 0)) % items.count
        Haptics.shared.hover(items[index] as NSURL)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let bg = t.isDark ? NSColor(white: 0.11, alpha: 0.97) : NSColor(white: 0.985, alpha: 0.98)
        roundedFill(bounds, bg, t.radius)
        t.border.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: t.radius, yRadius: t.radius).stroke()
        let rowH = Theme.st(26)
        for (i, u) in items.enumerated() {
            let row = NSRect(x: 5, y: 5 + CGFloat(i) * rowH, width: bounds.width - 10, height: rowH)
            if i == index { roundedFill(row, t.selectionFill, t.rowRadius) }
            let icon = OrbitIcons.chip(for: u.path, isVolume: false, external: false)
            let isz = Theme.s(16)
            icon.draw(in: NSRect(x: row.minX + 8, y: row.midY - isz / 2, width: isz, height: isz), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let name = NSAttributedString(string: u.lastPathComponent, attributes: [.font: Theme.font(12.5, .medium), .foregroundColor: t.text])
            let dir = NSAttributedString(string: "  " + (u.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                                         attributes: [.font: Theme.font(11), .foregroundColor: t.faintText])
            let s = NSMutableAttributedString(attributedString: name)
            s.append(dir)
            let sz = s.size()
            s.draw(with: NSRect(x: row.minX + 16 + isz, y: row.midY - sz.height / 2, width: row.width - 30 - isz, height: sz.height),
                   options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = Int((p.y - 5) / Theme.st(26))
        if items.indices.contains(i), i != index { index = i; needsDisplay = true; Haptics.shared.hover(items[i] as NSURL) }
    }
    override func mouseDown(with event: NSEvent) {
        if let u = selected { onPick?(u) }
    }
}
