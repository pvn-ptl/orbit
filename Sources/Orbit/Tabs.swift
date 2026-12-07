import AppKit
import OrbitCore

/// A tab: a row of panes.
final class TabController {
    weak var window: BrowserWindowController?
    private(set) var panes: [PaneController] = []
    private(set) var activeIndex = 0
    var fractions: [CGFloat] = []
    let container = PaneContainerView()
    /// The pane used before the active one: the "other pane" for Copy/Move to Other Pane.
    private weak var lastOther: PaneController?
    static let minPaneWidth: CGFloat = 180

    init(state: TabState, window: BrowserWindowController) {
        self.window = window
        panes = state.panes.map { PaneController(state: $0) }
        panes.forEach { $0.tab = self }
        fractions = normalized(state.fractions.map { CGFloat($0) }, count: panes.count)
        activeIndex = min(state.activePane, panes.count - 1)
        container.tab = self
        container.reloadPanes()
        panes.forEach { $0.reload() }
    }

    var activePane: PaneController { panes[activeIndex] }
    var title: String { panes.map(\.displayName).joined(separator: " / ") }

    func snapshot() -> TabState {
        TabState(panes: panes.map { $0.snapshot() }, activePane: activeIndex, fractions: fractions.map(Double.init))
    }

    private func normalized(_ f: [CGFloat], count: Int) -> [CGFloat] {
        guard f.count == count, f.allSatisfy({ $0 > 0 }) else { return Array(repeating: 1 / CGFloat(max(1, count)), count: count) }
        let s = f.reduce(0, +)
        return f.map { $0 / s }
    }

    func setActivePane(_ p: PaneController) {
        guard let i = panes.firstIndex(where: { $0 === p }), i != activeIndex else { return }
        lastOther = panes[activeIndex]
        activeIndex = i
        panes.forEach { $0.activeStateChanged() }
        window?.activePaneChanged()
    }

    func otherPane(than p: PaneController) -> PaneController? {
        if let o = lastOther, o !== p, panes.contains(where: { $0 === o }) { return o }
        guard panes.count > 1, let i = panes.firstIndex(where: { $0 === p }) else { return nil }
        return panes[(i + 1) % panes.count]
    }

    func paneChangedFolder(_ p: PaneController) { window?.tabsChanged() }

    // MARK: Adding, closing, moving

    /// A new pane's settings: a copy of the active pane's view (unless Inherit Defaults is off), at the start folder.
    func newPaneState(at url: URL? = nil) -> PaneState {
        let path = url?.path ?? Settings.shared.defaultInitialPath
        return Settings.shared.inheritDefaults ? activePane.state.copy(at: path) : Settings.shared.defaultPaneState(path: path)
    }

    @discardableResult
    func insertPane(at index: Int, state: PaneState) -> PaneController {
        let p = PaneController(state: state)
        p.tab = self
        let n = CGFloat(panes.count)
        fractions = fractions.map { $0 * n / (n + 1) }
        let i = min(max(0, index), panes.count)
        fractions.insert(1 / (n + 1), at: i)
        panes.insert(p, at: i)
        if i <= activeIndex, panes.count > 1 { activeIndex += 1 }
        container.reloadPanes()
        p.reload()
        setActivePane(p)
        p.focus()
        window?.tabsChanged()
        window?.stateChanged()
        return p
    }

    func addPane(after p: PaneController, at url: URL) {
        let i = (panes.firstIndex { $0 === p } ?? activeIndex) + 1
        insertPane(at: i, state: newPaneState(at: url))
    }

    func newPane(left: Bool) {
        insertPane(at: left ? activeIndex : activeIndex + 1, state: newPaneState())
    }

    func closePane(_ p: PaneController) {
        guard panes.count > 1, let i = panes.firstIndex(where: { $0 === p }) else { NSSound.beep(); return }
        p.editor.cancelIfPending()
        let freed = fractions.remove(at: i)
        panes.remove(at: i)
        // The neighbour that's left gets the room.
        let j = min(i, panes.count - 1)
        fractions[j] += freed
        if activeIndex >= i { activeIndex = max(0, activeIndex - 1) }
        activeIndex = min(activeIndex, panes.count - 1)
        container.reloadPanes()
        panes.forEach { $0.activeStateChanged() }
        activePane.focus()
        window?.activePaneChanged()
        window?.tabsChanged()
        window?.stateChanged()
    }

    func movePane(from: Int, to: Int) {
        guard from != to, panes.indices.contains(from) else { return }
        let p = panes.remove(at: from)
        let f = fractions.remove(at: from)
        let t = min(max(0, to), panes.count)
        panes.insert(p, at: t)
        fractions.insert(f, at: t)
        activeIndex = panes.firstIndex { $0 === p } ?? activeIndex
        container.reloadPanes()
        window?.tabsChanged()
        window?.stateChanged()
    }
}

// MARK: - Panes side by side

final class PaneContainerView: NSView {
    weak var tab: TabController?
    private var dividers: [PaneDivider] = []
    private var dragOffset: CGFloat = 0
    private weak var draggedPane: PaneController?

    override var isFlipped: Bool { true }

    func reloadPanes() {
        subviews.forEach { $0.removeFromSuperview() }
        guard let tab else { return }
        for p in tab.panes { addSubview(p.view) }
        dividers = (0...tab.panes.count).map { PaneDivider(index: $0, isEdge: $0 == 0 || $0 == tab.panes.count, container: self) }
        dividers.forEach { addSubview($0) }
        tab.panes.forEach { $0.activeStateChanged() }
        needsLayout = true
        needsDisplay = true
    }

    /// x positions where each pane starts, and the usable width.
    private func paneFrames() -> [NSRect] {
        guard let tab else { return [] }
        let n = tab.panes.count
        let gap: CGFloat = 1
        let usable = bounds.width - CGFloat(n - 1) * gap
        var x: CGFloat = 0
        return (0..<n).map { i in
            let w = (usable * tab.fractions[i]).rounded()
            defer { x += w + gap }
            return NSRect(x: x, y: 0, width: i == n - 1 ? bounds.width - x : w, height: bounds.height)
        }
    }

    override func layout() {
        super.layout()
        guard let tab else { return }
        let frames = paneFrames()
        for (i, p) in tab.panes.enumerated() {
            var f = frames[i]
            if p === draggedPane { f.origin.x += dragOffset }
            p.view.frame = f
        }
        for d in dividers {
            if d.index == 0 { d.frame = NSRect(x: 0, y: 0, width: 5, height: bounds.height) }
            else if d.index == tab.panes.count { d.frame = NSRect(x: bounds.width - 5, y: 0, width: 5, height: bounds.height) }
            else { d.frame = NSRect(x: frames[d.index].minX - 4, y: 0, width: 7, height: bounds.height) }
        }
        if let p = draggedPane { addSubview(p.view, positioned: .above, relativeTo: nil); dividers.forEach { addSubview($0) } }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tab, tab.panes.count > 1 else { return }
        Theme.current.border.setFill()
        for f in paneFrames().dropFirst() { NSRect(x: f.minX - 1, y: 0, width: 1, height: bounds.height).fill() }
    }

    // Resizing: dragging the line between panes `i-1` and `i`.
    func resize(divider i: Int, by dx: CGFloat, from start: [CGFloat]) {
        guard let tab, i > 0, i < tab.panes.count else { return }
        let usable = bounds.width - CGFloat(tab.panes.count - 1)
        let minF = TabController.minPaneWidth / usable
        let pair = start[i - 1] + start[i]
        var left = start[i - 1] + dx / usable
        left = min(max(minF, left), pair - minF)
        tab.fractions = start
        tab.fractions[i - 1] = left
        tab.fractions[i] = pair - left
        needsLayout = true
        needsDisplay = true
    }

    // Reordering by dragging a pane's top bar.
    func dragPane(_ p: PaneController, offset: CGFloat) {
        draggedPane = p
        dragOffset = offset
        p.view.wantsLayer = true
        p.view.layer?.shadowOpacity = 0.35
        p.view.layer?.shadowRadius = 12
        needsLayout = true
    }

    func endPaneDrag(_ p: PaneController, commit: Bool) {
        guard let tab, let from = tab.panes.firstIndex(where: { $0 === p }) else { return }
        let center = paneFrames()[from].midX + dragOffset
        draggedPane = nil
        dragOffset = 0
        p.view.layer?.shadowOpacity = 0
        if commit {
            let to = paneFrames().firstIndex { center < $0.maxX } ?? tab.panes.count - 1
            tab.movePane(from: from, to: to)
        }
        needsLayout = true
    }
}

/// The line between two panes (or an outer edge): hovering shows a + that adds a pane there;
/// dragging it, or dragging from the +, resizes.
final class PaneDivider: NSView {
    let index: Int
    let isEdge: Bool
    private weak var container: PaneContainerView?
    private let plus = NSImageView(image: NSImage.symbol("plus.circle.fill", 15, .medium) ?? NSImage())
    private var area: NSTrackingArea?
    private var downAt: NSPoint?
    private var startFractions: [CGFloat] = []
    private var moved = false

    init(index: Int, isEdge: Bool, container: PaneContainerView) {
        self.index = index
        self.isEdge = isEdge
        self.container = container
        super.init(frame: .zero)
        plus.contentTintColor = Theme.current.dimText
        plus.isHidden = true
        addSubview(plus)
        toolTip = "Add a pane here"
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let s: CGFloat = 18
        let x: CGFloat = isEdge ? (index == 0 ? 0 : bounds.width - s) : (bounds.width - s) / 2
        plus.frame = NSRect(x: x, y: (bounds.height - s) / 2, width: s, height: s)
    }

    /// The + sticks out past a thin edge, so let it take clicks there too.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if !plus.isHidden, plus.frame.insetBy(dx: -4, dy: -4).contains(p) { return self }
        return bounds.contains(p) ? self : nil
    }

    override func resetCursorRects() {
        if !isEdge { addCursorRect(bounds, cursor: .resizeLeftRight) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { plus.isHidden = !Settings.shared.showPaneButtons }
    override func mouseExited(with event: NSEvent) { if downAt == nil { plus.isHidden = true } }

    override func mouseDown(with event: NSEvent) {
        downAt = event.locationInWindow
        startFractions = container?.tab?.fractions ?? []
        moved = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, !isEdge else { return }
        let dx = event.locationInWindow.x - start.x
        if abs(dx) > 2 { moved = true }
        container?.resize(divider: index, by: dx, from: startFractions)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downAt = nil; plus.isHidden = !bounds.contains(convert(event.locationInWindow, from: nil)) }
        if moved { container?.tab?.window?.stateChanged(); return }
        guard Settings.shared.showPaneButtons, let tab = container?.tab else { return }
        tab.insertPane(at: index, state: tab.newPaneState())
    }
}

// MARK: - Tab bar

/// Tabs in the title-bar row: click to switch, × to close, drag to reorder, + for a new tab.
/// Files dropped on a tab's folder name go into that pane's folder; holding them over a tab switches to it.
final class TabBarView: NSView {
    weak var controller: BrowserWindowController?
    private var frames: [NSRect] = []
    private var plusFrame = NSRect.zero
    private var hover: Int?
    private var hoverClose = false
    private var area: NSTrackingArea?
    private var dragIndex: Int?
    private var dragStartX: CGFloat = 0
    private var dragDX: CGFloat = 0
    private var dropTab: Int?
    private var dropSegment: Int?
    private var dropTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var tabs: [TabController] { controller?.tabs ?? [] }
    private var titleFont: NSFont { Theme.font(12, .medium) }
    /// Eases the active tab's highlight between tabs.
    private var slideX: CGFloat?
    private lazy var slide = Tween { [weak self] _ in self?.needsDisplay = true }

    override func layout() {
        super.layout()
        computeFrames()
    }

    private func computeFrames() {
        let n = max(1, tabs.count)
        let avail = bounds.width - Theme.s(36)
        let w = min(Theme.s(240), max(Theme.s(70), (avail - CGFloat(n - 1) * 4) / CGFloat(n)))
        frames = (0..<tabs.count).map { NSRect(x: CGFloat($0) * (w + 4), y: 4, width: w, height: bounds.height - 8) }
        let x = (frames.last?.maxX ?? 0) + 6
        let ps = Theme.s(22)
        plusFrame = NSRect(x: x, y: (bounds.height - ps) / 2, width: ps, height: ps)
    }

    func tabsChanged() {
        computeFrames()
        needsDisplay = true
    }

    private func closeRect(_ f: NSRect) -> NSRect {
        let c = Theme.s(14)
        return NSRect(x: f.maxX - c - Theme.s(6), y: f.midY - c / 2, width: c, height: c)
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let active = controller?.activeTabIndex ?? 0
        let r = Theme.s(8)
        // The active tab: a raised glass chip (no underline), with a small glowing orb before its title.
        if frames.indices.contains(active) {
            var f = frames[active]
            if active == dragIndex { f.origin.x += dragDX }
            if dragIndex == nil, let sx = slideX, abs(sx - f.minX) > 0.5 {
                slideX = sx + (f.minX - sx) * 0.3
                f.origin.x = slideX!
                DispatchQueue.main.async { [weak self] in self?.needsDisplay = true }
            } else { slideX = f.minX }
            let chip = f.insetBy(dx: 1, dy: Theme.s(4))
            let cr = chip.height / 2
            roundedFill(chip, t.card, cr)
            t.border.setStroke()
            let rim = NSBezierPath(roundedRect: chip.insetBy(dx: 0.5, dy: 0.5), xRadius: cr, yRadius: cr)
            rim.lineWidth = 1
            rim.stroke()
            let d = Theme.s(7)
            let orb = NSRect(x: chip.minX + Theme.s(10), y: chip.midY - d / 2, width: d, height: d)
            t.accent.setFill()
            NSBezierPath(ovalIn: orb).fill()
        }
        for (i, tab) in tabs.enumerated() {
            var f = frames[i]
            if i == dragIndex { f.origin.x += dragDX }
            if i != active, i == hover || i == dropTab {
                let chip = f.insetBy(dx: 1, dy: Theme.s(4))
                roundedFill(chip, t.hover, chip.height / 2)
            }
            drawTitle(tab, in: f, active: i == active, dropSegment: i == dropTab ? dropSegment : nil)
            if i == hover || i == active {
                let cr = closeRect(f)
                if i == hover && hoverClose { roundedFill(cr.insetBy(dx: -2, dy: -2), t.hover, 4) }
                if let x = NSImage.symbol("xmark", 8, .semibold)?.tinted(t.dimText) {
                    x.draw(in: NSRect(x: cr.midX - x.size.width / 2, y: cr.midY - x.size.height / 2, width: x.size.width, height: x.size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
        }
        if let p = NSImage.symbol("plus", 11, .medium)?.tinted(t.dimText) {
            p.draw(in: NSRect(x: plusFrame.midX - p.size.width / 2, y: plusFrame.midY - p.size.height / 2, width: p.size.width, height: p.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    /// The tab title, one segment per pane ("Edits / Pictures"). Returns each segment's x range.
    @discardableResult
    private func drawTitle(_ tab: TabController, in f: NSRect, active: Bool, dropSegment: Int?, measureOnly: Bool = false) -> [ClosedRange<CGFloat>] {
        let names = tab.panes.map(\.displayName)
        let color = active ? Theme.current.text : Theme.current.dimText
        let sep = " / " as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: color]
        let sepW = sep.size(withAttributes: attrs).width
        let avail = f.width - Theme.s(40)
        var widths = names.map { ($0 as NSString).size(withAttributes: attrs).width }
        let total = widths.reduce(0, +) + sepW * CGFloat(max(0, names.count - 1))
        if total > avail {
            let share = (avail - sepW * CGFloat(max(0, names.count - 1))) / CGFloat(names.count)
            widths = widths.map { min($0, max(16, share)) }
        }
        var x = f.minX + Theme.s(active ? 23 : 14)
        var ranges: [ClosedRange<CGFloat>] = []
        for (i, name) in names.enumerated() {
            let lh = ceil(titleFont.ascender - titleFont.descender)
            let r = NSRect(x: x, y: f.midY - lh / 2, width: widths[i], height: lh)
            ranges.append(r.minX...r.maxX)
            if !measureOnly {
                if dropSegment == i { roundedFill(r.insetBy(dx: -3, dy: -1), Theme.current.dropHighlight, 4) }
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                (name as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                        attributes: attrs.merging([.paragraphStyle: style]) { $1 })
            }
            x += widths[i]
            if i < names.count - 1 {
                if !measureOnly { sep.draw(at: NSPoint(x: x, y: f.midY - ceil(titleFont.ascender - titleFont.descender) / 2), withAttributes: [.font: titleFont, .foregroundColor: Theme.current.faintText]) }
                x += sepW
            }
        }
        return ranges
    }

    private func tabIndex(at p: NSPoint) -> Int? { frames.firstIndex { $0.contains(p) } }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let h = tabIndex(at: p)
        let hc = h.map { closeRect(frames[$0]).insetBy(dx: -2, dy: -2).contains(p) } ?? false
        if h != hover || hc != hoverClose {
            if let h, h != hover { Haptics.shared.hover(tabs[h]) } else if hc { Haptics.shared.hover(NSNumber(value: -1)) }
            hover = h; hoverClose = hc; needsDisplay = true
        }
        toolTip = h.map { tabs[$0].panes.map { $0.currentURL.path }.joined(separator: "\n") }
    }

    override func mouseExited(with event: NSEvent) { hover = nil; hoverClose = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if plusFrame.insetBy(dx: -4, dy: -4).contains(p) { controller?.newTab(nil); return }
        guard let i = tabIndex(at: p) else {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
            return
        }
        if closeRect(frames[i]).insetBy(dx: -2, dy: -2).contains(p) { controller?.closeTab(at: i); return }
        controller?.selectTab(i)
        dragIndex = i
        dragStartX = p.x
        dragDX = 0
    }

    override func mouseDragged(with event: NSEvent) {
        guard let i = dragIndex else { return }
        dragDX = convert(event.locationInWindow, from: nil).x - dragStartX
        let center = frames[i].midX + dragDX
        if let j = frames.firstIndex(where: { center >= $0.minX && center <= $0.maxX }), j != i {
            controller?.moveTab(from: i, to: j)
            dragStartX += frames[j].minX - frames[i].minX
            dragDX = convert(event.locationInWindow, from: nil).x - dragStartX
            dragIndex = j
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragIndex = nil
        dragDX = 0
        needsDisplay = true
    }

    // MARK: Dropping files

    private func dropTarget(_ info: NSDraggingInfo) -> (tab: Int, pane: Int)? {
        let p = convert(info.draggingLocation, from: nil)
        guard let i = tabIndex(at: p) else { return nil }
        let ranges = drawTitle(tabs[i], in: frames[i], active: false, dropSegment: nil, measureOnly: true)
        guard let s = ranges.firstIndex(where: { $0.contains(p.x) }) else { return (i, -1) }
        return (i, s)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let t = dropTarget(sender) else { clearDrop(); return [] }
        if t.tab != dropTab {
            dropTimer?.invalidate()
            dropTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in self?.controller?.selectTab(t.tab) }
        }
        dropTab = t.tab
        dropSegment = t.pane >= 0 ? t.pane : nil
        needsDisplay = true
        guard t.pane >= 0 else { return [] }
        return Transfers.validate(sender, onto: tabs[t.tab].panes[t.pane].currentURL)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { clearDrop() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearDrop() }
        guard let t = dropTarget(sender), t.pane >= 0 else { return false }
        let pane = tabs[t.tab].panes[t.pane]
        return Transfers.performDrop(sender, onto: pane.currentURL, window: window) { results in pane.reload(select: results) }
    }

    private func clearDrop() {
        dropTimer?.invalidate()
        dropTimer = nil
        dropTab = nil
        dropSegment = nil
        needsDisplay = true
    }
}
