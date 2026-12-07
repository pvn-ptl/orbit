import AppKit
import OrbitCore

/// Advanced search (⇧⌘F): filter rows under the path bar. ⌥Return adds a row, ⌘Return searches.
final class AdvancedSearchPanel: NSView {
    weak var pane: PaneController?
    private var spec: SearchSpec
    private var rows: [FilterRow] = []
    private let join = NSPopUpButton()
    private let searchButton = ClosureButton(title: "Search") {}
    private let closeButton = HoverButton(symbol: "xmark", size: 9, target: nil, action: nil)
    private let hint = makeLabel("⌥↩ add filter   ⌘↩ search", size: 10.5, color: Theme.current.faintText)

    init(pane: PaneController) {
        self.pane = pane
        spec = pane.state.advancedSearch ?? SearchSpec()
        super.init(frame: .zero)
        join.addItems(withTitles: ["Match all filters", "Match any filter"])
        join.selectItem(at: spec.join == .all ? 0 : 1)
        join.controlSize = .small
        join.target = self
        join.action = #selector(joinChanged)
        searchButton.controlSize = .small
        searchButton.target = self
        searchButton.action = #selector(run)
        searchButton.keyEquivalent = "\r"
        searchButton.keyEquivalentModifierMask = .command
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.toolTip = "Close Advanced Search"
        for v in [join, searchButton, closeButton, hint] as [NSView] { addSubview(v) }
        rebuildRows()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var preferredHeight: CGFloat { CGFloat(rows.count) * Theme.st(30) + Theme.st(40) }

    private func rebuildRows() {
        rows.forEach { $0.removeFromSuperview() }
        rows = spec.filters.enumerated().map { i, f in
            let r = FilterRow(filter: f, canRemove: spec.filters.count > 1)
            r.onChange = { [weak self] nf in self?.spec.filters[i] = nf }
            r.onAdd = { [weak self] in self?.addFilter(after: i) }
            r.onRemove = { [weak self] in self?.removeFilter(i) }
            r.onSubmit = { [weak self] in self?.run() }
            addSubview(r)
            return r
        }
        pane?.view.needsLayout = true
        needsLayout = true
    }

    func addFilter(after i: Int? = nil) {
        spec.filters.insert(SearchFilter(), at: min((i ?? spec.filters.count - 1) + 1, spec.filters.count))
        rebuildRows()
        Anim.fade(self)
        DispatchQueue.main.async { self.focusRow(min((i ?? self.rows.count - 2) + 1, self.rows.count - 1)) }
    }

    private func removeFilter(_ i: Int) {
        guard spec.filters.count > 1 else { return }
        spec.filters.remove(at: i)
        rebuildRows()
    }

    func focusFirst() { focusRow(0) }
    private func focusRow(_ i: Int) { if rows.indices.contains(i) { rows[i].focus() } }

    override func layout() {
        super.layout()
        let rh = Theme.st(30)
        var y: CGFloat = 8
        for r in rows { r.frame = NSRect(x: 10, y: y, width: bounds.width - 20, height: rh); y += rh }
        join.sizeToFit()
        join.frame = NSRect(x: 12, y: y + 4, width: join.frame.width, height: 22)
        searchButton.sizeToFit()
        searchButton.frame = NSRect(x: bounds.width - searchButton.frame.width - 36, y: y + 4, width: searchButton.frame.width, height: 22)
        closeButton.frame = NSRect(x: bounds.width - 28, y: y + 5, width: 20, height: 20)
        hint.sizeToFit()
        hint.frame.origin = NSPoint(x: searchButton.frame.minX - hint.frame.width - 12, y: y + 8)
        hint.isHidden = hint.frame.minX < join.frame.maxX + 10
    }

    override func draw(_ dirtyRect: NSRect) {
        roundedFill(bounds.insetBy(dx: 6, dy: 2), Theme.current.card, Theme.current.radius)
        gradientStroke(bounds.insetBy(dx: 6, dy: 2), radius: Theme.current.radius, width: 1, alpha: 0.35)
    }

    @objc private func joinChanged() { spec.join = join.indexOfSelectedItem == 0 ? .all : .any }

    @objc func run() {
        rows.forEach { $0.commitEditing() }
        guard let pane else { return }
        pane.state.advancedSearch = spec
        pane.startSearch(pane.state.searchText, spec: spec)
    }

    @objc private func close() {
        guard let pane else { return }
        pane.state.advancedSearch = nil
        removeFromSuperview()
        pane.view.searchPanel = nil
        pane.view.needsLayout = true
        if pane.isSearching { pane.rerunSearch() }
        pane.focus()
    }
}

/// One filter: field, comparison, value, and − / + buttons.
final class FilterRow: NSView, NSTextFieldDelegate {
    private var filter: SearchFilter
    var onChange: ((SearchFilter) -> Void)?
    var onAdd: (() -> Void)?
    var onRemove: (() -> Void)?
    var onSubmit: (() -> Void)?
    private let field = NSPopUpButton()
    private let op = NSPopUpButton()
    private let text = NSTextField()
    private let kind = NSPopUpButton()
    private let date = NSDatePicker()
    private let unit = NSPopUpButton()
    private let minus = HoverButton(symbol: "minus", size: 10, target: nil, action: nil)
    private let plus = HoverButton(symbol: "plus", size: 10, target: nil, action: nil)

    init(filter: SearchFilter, canRemove: Bool) {
        self.filter = filter
        super.init(frame: .zero)
        for p in [field, op, kind, unit] { p.controlSize = .small; p.font = Theme.font(11.5) }
        field.addItems(withTitles: SearchFilter.Field.allCases.map(\.title))
        field.target = self
        field.action = #selector(fieldChanged)
        op.target = self
        op.action = #selector(opChanged)
        kind.addItems(withTitles: SearchFilter.kinds)
        kind.target = self
        kind.action = #selector(valueChanged)
        unit.addItems(withTitles: ["KB", "MB", "GB"])
        unit.target = self
        unit.action = #selector(valueChanged)
        text.controlSize = .small
        text.font = Theme.font(12)
        text.delegate = self
        text.bezelStyle = .roundedBezel
        date.datePickerStyle = .textFieldAndStepper
        date.datePickerElements = .yearMonthDay
        date.controlSize = .small
        date.target = self
        date.action = #selector(valueChanged)
        minus.target = self
        minus.action = #selector(removeTapped)
        minus.isEnabled = canRemove
        plus.target = self
        plus.action = #selector(addTapped)
        plus.toolTip = "Add Filter (⌥↩)"
        for v in [field, op, text, kind, date, unit, minus, plus] as [NSView] { addSubview(v) }
        load()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func load() {
        field.selectItem(at: SearchFilter.Field.allCases.firstIndex(of: filter.field) ?? 0)
        let ops = SearchFilter.ops(for: filter.field)
        op.removeAllItems()
        op.addItems(withTitles: ops.map(\.title))
        if !ops.contains(filter.op) { filter.op = ops[0] }
        op.selectItem(at: ops.firstIndex(of: filter.op) ?? 0)
        switch filter.field {
        case .size:
            let n = filter.number
            let (v, u) = n >= 1e9 ? (n / 1e9, 2) : n >= 1e6 ? (n / 1e6, 1) : (n / 1e3, 0)
            text.stringValue = v.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(v)) : String(format: "%.1f", v)
            unit.selectItem(at: u)
        case .modified, .created, .accessed:
            text.stringValue = filter.number.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(filter.number)) : String(filter.number)
            date.dateValue = filter.date
        case .kind:
            kind.selectItem(withTitle: filter.text.isEmpty ? SearchFilter.kinds[0] : filter.text)
            if filter.text.isEmpty { filter.text = SearchFilter.kinds[0] }
        default:
            text.stringValue = filter.text
        }
        text.placeholderString = filter.field == .name ? "Text" : "Number"
        updateVisibility()
        onChange?(filter)
    }

    private func updateVisibility() {
        let f = filter.field
        kind.isHidden = f != .kind
        date.isHidden = !(f == .modified || f == .created || f == .accessed) || !(filter.op == .after || filter.op == .before)
        unit.isHidden = f != .size
        text.isHidden = f == .kind || !date.isHidden
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 22, y = (bounds.height - h) / 2
        field.frame = NSRect(x: 0, y: y, width: 128, height: h)
        op.frame = NSRect(x: 134, y: y, width: 170, height: h)
        let vx: CGFloat = 310
        let vw = max(60, bounds.width - vx - 56 - (unit.isHidden ? 0 : 64))
        text.frame = NSRect(x: vx, y: y, width: vw, height: h)
        kind.frame = NSRect(x: vx, y: y, width: min(vw, 180), height: h)
        date.frame = NSRect(x: vx, y: y, width: min(vw, 140), height: h)
        unit.frame = NSRect(x: vx + vw + 4, y: y, width: 60, height: h)
        minus.frame = NSRect(x: bounds.width - 48, y: y + 1, width: 20, height: 20)
        plus.frame = NSRect(x: bounds.width - 24, y: y + 1, width: 20, height: 20)
    }

    func focus() { if !text.isHidden { window?.makeFirstResponder(text) } else { window?.makeFirstResponder(field) } }

    @objc private func fieldChanged() {
        filter.field = SearchFilter.Field.allCases[field.indexOfSelectedItem]
        filter.op = SearchFilter.ops(for: filter.field)[0]
        filter.text = ""
        filter.number = filter.field == .size ? 1_000_000 : 7
        load()
    }

    @objc private func opChanged() {
        filter.op = SearchFilter.ops(for: filter.field)[op.indexOfSelectedItem]
        updateVisibility()
        onChange?(filter)
    }

    @objc private func valueChanged() { commitEditing() }

    func commitEditing() {
        switch filter.field {
        case .size:
            let m: [Double] = [1e3, 1e6, 1e9]
            filter.number = (Double(text.stringValue) ?? 0) * m[max(0, unit.indexOfSelectedItem)]
        case .modified, .created, .accessed:
            filter.number = Double(text.stringValue) ?? filter.number
            filter.date = date.dateValue
        case .kind:
            filter.text = kind.titleOfSelectedItem ?? ""
        default:
            filter.text = text.stringValue
        }
        onChange?(filter)
    }

    func controlTextDidChange(_ obj: Notification) { commitEditing() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(insertNewline(_:)) {
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.option) { onAdd?(); return true }
            commitEditing()
            onSubmit?()
            return true
        }
        if sel == #selector(insertNewlineIgnoringFieldEditor(_:)) { onAdd?(); return true }   // ⌥↩
        return false
    }

    @objc private func addTapped() { onAdd?() }
    @objc private func removeTapped() { onRemove?() }
}

extension PaneController {
    /// ⇧⌘F: opens (or focuses) the advanced search panel for this pane.
    func showAdvancedSearch() {
        if let p = view.searchPanel { p.focusFirst(); return }
        if state.advancedSearch == nil { state.advancedSearch = SearchSpec() }
        let p = AdvancedSearchPanel(pane: self)
        view.searchPanel = p
        view.addSubview(p)
        view.needsLayout = true
        Anim.run(0.22) { self.view.layoutSubtreeIfNeeded() }
        p.focusFirst()
    }
}

// MARK: - Floating search

/// Search lives in a round accent button at the bottom-right of the files (⌘F). It opens leftward into a glass bar;
/// Escape, or leaving it empty, closes it. While a search runs it stays open and shows the words.
final class FloatingSearch: NSView, NSTextFieldDelegate {
    weak var controller: BrowserWindowController?
    let field = NSTextField()
    private let glass = NSVisualEffectView()
    private let clear = HoverButton(symbol: "xmark.circle.fill", size: 12, target: nil, action: nil)
    private let orb = SearchOrb()
    private var timer: Timer?
    private(set) var isOpen = false

    static var height: CGFloat { Theme.s(40) }
    var preferredWidth: CGFloat { isOpen ? Theme.s(340) : Self.height }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        glass.material = .popover
        glass.blendingMode = .withinWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.borderWidth = 1
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.delegate = self
        field.toolTip = "Search this folder and everything in it. Try kind:pdf  size:>10mb  modified:<7d  tag:red  ext:png  -word"
        clear.target = self
        clear.action = #selector(clearClicked)
        clear.toolTip = "Clear"
        orb.onClick = { [weak self] in self?.orbClicked() }
        for v in [glass, field, clear, orb] as [NSView] { addSubview(v) }
        restyle()
        NotificationCenter.default.addObserver(self, selector: #selector(restyle), name: .orbitThemeChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc private func restyle() {
        let t = Theme.current
        field.font = Theme.font(13)
        field.textColor = t.text
        glass.layer?.borderColor = t.border.cgColor
        orb.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        glass.frame = bounds
        glass.layer?.cornerRadius = h / 2
        glass.alphaValue = isOpen ? 1 : 0
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
        orb.frame = NSRect(x: w - h, y: 0, width: h, height: h)
        let cw = Theme.s(22)
        clear.frame = NSRect(x: orb.frame.minX - cw - Theme.s(4), y: (h - cw) / 2, width: cw, height: cw)
        clear.isHidden = !isOpen || field.stringValue.isEmpty
        let fh = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: Theme.s(16), y: (h - fh) / 2, width: max(0, clear.frame.minX - Theme.s(20)), height: fh)
        field.isHidden = !isOpen
    }

    /// The Applications and Screenshots galleries keep their query in their own (hidden) field; this bar types into it.
    private var gallerySearch: NSSearchField? {
        let p = controller?.activePane
        return p?.shownGallery?.search ?? p?.shownShots?.search
    }

    /// The active pane changed folder, search or gallery.
    func update() {
        guard let c = controller, !c.tabs.isEmpty else { isHidden = true; return }
        isHidden = false
        let pane = c.activePane
        let name = pane.currentURL.isFileURL ? PathInput.title(FileManager.default.displayName(atPath: pane.currentURL.path)) : (pane.currentURL.host ?? "Server")
        let g = gallerySearch
        field.placeholderAttributedString = NSAttributedString(string: g?.placeholderString ?? "Search “\(name)”",
            attributes: [.foregroundColor: Theme.current.faintText, .font: Theme.font(13)])
        guard !editing else { return }
        let text = g?.stringValue ?? pane.state.searchText
        if field.stringValue != text { field.stringValue = text }
        setOpen(!text.isEmpty)
    }

    private var editing: Bool { window?.firstResponder === field.currentEditor() && field.currentEditor() != nil }

    /// Opens with the field ready; `typing` is a first letter typed over a gallery.
    func open(typing: String? = nil) {
        isHidden = false
        setOpen(true)
        window?.makeFirstResponder(field)
        guard let typing else { field.currentEditor()?.selectAll(nil); return }
        field.stringValue = typing
        field.currentEditor()?.selectedRange = NSRange(location: typing.utf16.count, length: 0)
        needsLayout = true
        run()
    }

    private func clearSearch() {
        timer?.invalidate()
        field.stringValue = ""
        if let g = gallerySearch { g.stringValue = ""; g.sendAction(g.action, to: g.target) } else { controller?.activePane.endSearch() }
    }

    private func setOpen(_ on: Bool) {
        orb.toolTip = on ? "Close Search" : "Search (⌘F)"
        guard on != isOpen else { needsLayout = true; return }
        isOpen = on
        Anim.run(0.26) { controller?.layoutSearch(); layoutSubtreeIfNeeded() }
    }

    private func orbClicked() {
        if !isOpen { open(); return }
        clearSearch()
        setOpen(false)
        controller?.activePane.focus()
    }

    @objc private func clearClicked() {
        clearSearch()
        needsLayout = true
        window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ obj: Notification) {
        needsLayout = true
        timer?.invalidate()
        // Type-to-search: results stream in a moment after typing stops.
        timer = Timer.scheduledTimer(withTimeInterval: 0.28, repeats: false) { [weak self] _ in self?.run() }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { setOpen(false) }
    }

    private func run() {
        guard let pane = controller?.activePane else { return }
        if let g = gallerySearch { g.stringValue = field.stringValue; g.sendAction(g.action, to: g.target); return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { pane.endSearch() } else { pane.startSearch(text) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(cancelOperation(_:)) {
            clearSearch()
            setOpen(false)
            controller?.activePane.focus()
            return true
        }
        if sel == #selector(insertNewline(_:)) { timer?.invalidate(); run() }
        if sel == #selector(moveDown(_:)) || sel == #selector(insertNewline(_:)) && controller?.activePane.isSearching == true {
            controller?.activePane.focus()
            return true
        }
        return sel == #selector(insertNewline(_:))
    }
}

extension NSView {
    /// The browser window's search bar, for views inside it.
    var floatingSearch: FloatingSearch? { (window?.delegate as? BrowserWindowController)?.search }
}

/// The round button: the accent, a shade lighter at the top, with a white magnifier.
final class SearchOrb: NSView {
    var onClick: (() -> Void)?
    private var hover = false { didSet { needsDisplay = true } }
    private var down = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func mouseDown(with event: NSEvent) { down = true }
    override func mouseUp(with event: NSEvent) {
        down = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let p = OrbitIcons.Palette(t.accent)
        let lift: CGFloat = down ? 0 : hover ? 0.28 : 0.18
        let r = bounds.insetBy(dx: 1, dy: 1)
        let circle = NSBezierPath(ovalIn: r)
        NSGradient(starting: p.top.blended(withFraction: lift, of: .white) ?? p.top, ending: p.bottom)?.draw(in: circle, angle: -90)
        // A hairline of light along the top edge, so it reads as a lit button and not a flat dot.
        NSColor.white.withAlphaComponent(0.22).setStroke()
        let rim = NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5))
        rim.lineWidth = 1
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height * 0.5)).addClip()
        rim.stroke()
        NSGraphicsContext.restoreGraphicsState()
        if let g = NSImage.symbol("magnifyingglass", 15, .semibold)?.tinted(t.onAccent) {
            g.draw(in: NSRect(x: bounds.midX - g.size.width / 2, y: bounds.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
