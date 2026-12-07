import AppKit
import OrbitCore

extension PaneController {
    /// Plain keys the file views hand to the pane. Returns true when handled.
    func handleKey(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        switch e.keyCode {
        case 36 where flags.isEmpty, 76 where flags.isEmpty: // Return renames
            beginRename()
            return true
        case 49 where flags.isEmpty:                         // Space: Quick Look
            window?.toggleQuickLook()
            return true
        case 48 where flags.isEmpty || flags == .shift:      // Tab / ⇧Tab: next pane
            window?.cyclePane(forward: !flags.contains(.shift))
            return true
        case 96 where flags.isEmpty:                         // F5
            sendSelectionToOtherPane(move: false)
            return true
        case 97 where flags.isEmpty:                         // F6
            sendSelectionToOtherPane(move: true)
            return true
        case 53 where flags.isEmpty && isSearching:          // Esc leaves a search
            endSearch()
            return true
        default:
            return false
        }
    }

    /// Redraws what depends on whether this pane is the active one.
    func activeStateChanged() {
        view.topBar.needsDisplay = true
        view.needsDisplay = true
        // Side by side, the active pane is the one whose path reads at full strength (the address bar shows it too).
        view.pathBar.alphaValue = !isActive && (tab?.panes.count ?? 1) > 1 ? 0.5 : 1
        view.contentAlpha = Settings.shared.dimNonFocusedPanes && !isActive && (tab?.panes.count ?? 1) > 1 ? 0.55 : 1
        fileView.focusView.needsDisplay = true
        if let lv = fileView as? FileListController {
            lv.outline.enumerateAvailableRowViews { rv, _ in rv.needsDisplay = true }
        }
    }
}

// MARK: - Pane view

final class PaneView: NSView {
    weak var pane: PaneController?
    let topBar = PaneTopBar()
    let pathBar = PathBarView()
    let statusBar = StatusBarView()
    private let message = PaneMessageView()
    private let spinner = NSProgressIndicator()
    private(set) var content: NSView?
    /// Advanced search filters, under the path bar.
    var searchPanel: AdvancedSearchPanel?
    /// What's in the Trash and Empty, when the pane shows a Trash folder.
    var trashBar: TrashBar?
    var dropHighlight = false { didSet { if dropHighlight != oldValue { needsDisplay = true } } }
    var contentAlpha: CGFloat = 1 { didSet { content?.alphaValue = contentAlpha } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for v in [topBar, pathBar, statusBar, message, spinner] as [NSView] { addSubview(v) }
        message.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func setContent(_ v: NSView) {
        content?.removeFromSuperview()
        content = v
        v.alphaValue = contentAlpha
        addSubview(v, positioned: .below, relativeTo: message)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        topBar.frame = NSRect(x: 0, y: 0, width: w, height: 10)
        // With the address bar on, a lone pane's path bar would repeat it; panes side by side each need their own.
        let own = !Settings.shared.showAddressBar || (pathBar.pane?.tab?.panes.count ?? 1) > 1
        let ph: CGFloat = Settings.shared.showPanePathBars && own ? (Settings.shared.pathbarWrap ? pathBar.wrappedHeight(width: w) : Theme.st(26)) : 0
        pathBar.isHidden = ph == 0
        pathBar.frame = NSRect(x: 0, y: 10, width: w, height: ph)
        var y = 10 + ph
        if let p = searchPanel { p.frame = NSRect(x: 0, y: y, width: w, height: p.preferredHeight); y += p.preferredHeight }
        if let t = trashBar { t.frame = NSRect(x: 0, y: y, width: w, height: t.preferredHeight); y += t.preferredHeight }
        let sb: CGFloat = Settings.shared.showStatusBar ? Theme.st(22) : 0
        let contentRect = NSRect(x: 0, y: y, width: w, height: max(0, h - y - sb))
        content?.frame = contentRect
        message.frame = contentRect
        statusBar.frame = NSRect(x: 0, y: h - sb, width: w, height: sb)
        statusBar.isHidden = sb == 0
        spinner.frame = NSRect(x: contentRect.midX - 8, y: contentRect.minY + 40, width: 16, height: 16)
    }

    func showMessage(_ m: PaneMessage?) {
        message.show(m, pane: pane)
        content?.isHidden = m != nil
    }

    func setLoading(_ on: Bool) {
        if on {
            // Only show the spinner if loading takes a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.pane?.rootNodes.isEmpty == true, self.loadingRequested else { return }
                self.spinner.startAnimation(nil)
            }
        } else {
            spinner.stopAnimation(nil)
        }
        loadingRequested = on
    }
    private var loadingRequested = false

    override func draw(_ dirtyRect: NSRect) {
        let r = Theme.current.radius
        if dropHighlight {
            gradientStroke(bounds.insetBy(dx: 2, dy: 2), radius: r, width: 2)
            return
        }
        // Location Indication: the drive's color around panes showing it.
        guard let pane, Settings.shared.locationIndication != .off, let c = DriveColors.color(for: pane.currentURL) else { return }
        let rect = bounds.insetBy(dx: 2.5, dy: 2.5)
        if Settings.shared.locationIndication == .glow {
            for i in 0..<5 {
                c.withAlphaComponent(0.12 - CGFloat(i) * 0.022).setStroke()
                let p = NSBezierPath(roundedRect: rect.insetBy(dx: CGFloat(i) * 2, dy: CGFloat(i) * 2), xRadius: r, yRadius: r)
                p.lineWidth = 3
                p.stroke()
            }
        }
        c.withAlphaComponent(pane.isActive ? 0.85 : 0.45).setStroke()
        let p = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        p.lineWidth = 1.5
        p.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        pane?.activate()
        pane?.focus()
    }

    // Mouse buttons 4 and 5 go back and forward.
    override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 3: pane?.goBack()
        case 4: pane?.goForward()
        default: super.otherMouseDown(with: event)
        }
    }
}

// MARK: - Top bar

/// The thin bar along a pane's top: colored when the pane is active, × on hover, drag to reorder.
final class PaneTopBar: NSView {
    private var hovering = false { didSet { needsDisplay = true; updateClose() } }
    private lazy var close = HoverButton(symbol: "xmark", size: 8, target: self, action: #selector(closePane))
    private var area: NSTrackingArea?
    private var dragStart: NSPoint?
    private var dragging = false
    private var escMonitor: Any?

    var pane: PaneController? { (superview as? PaneView)?.pane }

    override init(frame: NSRect) {
        super.init(frame: frame)
        close.isHidden = true
        close.toolTip = "Close Pane"
        addSubview(close)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        close.frame = NSRect(x: bounds.maxX - 22, y: -3, width: 16, height: 16)
    }

    private func updateClose() {
        close.isHidden = !(hovering && Settings.shared.showPaneButtons && (pane?.tab?.panes.count ?? 1) > 1)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let pane else { return }
        let many = (pane.tab?.panes.count ?? 1) > 1
        // A short grabber, centered, only under the pointer: drag it to reorder panes. At rest nothing is drawn, so
        // the panes' headers don't read as a second row of tabs under the window's own.
        guard many, hovering else { return }
        let grab = NSRect(x: (bounds.width - 30) / 2, y: 3.5, width: 30, height: 3)
        roundedFill(grab, Theme.current.faintText, 1.5)
    }

    @objc private func closePane() {
        guard let pane else { return }
        pane.tab?.closePane(pane)
    }

    override func mouseDown(with event: NSEvent) {
        pane?.activate()
        dragStart = event.locationInWindow
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let pane, let container = pane.tab?.container, (pane.tab?.panes.count ?? 1) > 1 else { return }
        let dx = event.locationInWindow.x - start.x
        if !dragging, abs(dx) > 4 {
            dragging = true
            NSCursor.closedHand.push()
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                if e.keyCode == 53 { self?.cancelDrag(); return nil }
                return e
            }
        }
        if dragging { container.dragPane(pane, offset: dx) }
    }

    override func mouseUp(with event: NSEvent) {
        if dragging, let pane { pane.tab?.container.endPaneDrag(pane, commit: true) }
        finishDrag()
    }

    private func cancelDrag() {
        if dragging, let pane { pane.tab?.container.endPaneDrag(pane, commit: false) }
        finishDrag()
    }

    private func finishDrag() {
        if dragging { NSCursor.pop() }
        dragging = false
        dragStart = nil
        if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
    }
}

// MARK: - Path bar

/// Breadcrumbs for the pane's folder. Clicking the empty space turns it into a text field.
final class PathBarView: NSView, NSTextFieldDelegate {
    weak var pane: PaneController?
    var url = URL(fileURLWithPath: "/") { didSet { if url != oldValue || crumbs.isEmpty { rebuild() } } }
    private var crumbs: [CrumbButton] = []
    private var chevrons: [NSImageView] = []
    private var field: NSTextField?

    override var isFlipped: Bool { true }

    private func rebuild() {
        crumbs.forEach { $0.removeFromSuperview() }
        chevrons.forEach { $0.removeFromSuperview() }
        let parts = PathInput.crumbs(for: url)
        crumbs = parts.enumerated().map { i, p in
            let b = CrumbButton(title: p.title, url: p.url, isLast: i == parts.count - 1)
            b.bar = self
            addSubview(b)
            return b
        }
        chevrons = (0..<max(0, parts.count - 1)).map { _ in
            let iv = NSImageView(image: NSImage.symbol("chevron.right", 8, .semibold) ?? NSImage())
            iv.contentTintColor = Theme.current.faintText
            addSubview(iv)
            return iv
        }
        needsLayout = true
        // Wrapped, the bar's height follows the path.
        if Settings.shared.pathbarWrap { superview?.needsLayout = true }
    }

    private let overflow = OverflowCrumb()

    /// The window's scale changed: crumbs are re-measured at the new text size.
    func rescale() { rebuild() }

    /// Wrap mode: every folder shown in full, flowing onto more lines.
    private func wrapLayout(width: CGFloat, apply: Bool) -> CGFloat {
        let chevW: CGFloat = 14, avail = width - 16
        let ch = Theme.st(18), lineH = ch + 4
        var x: CGFloat = 8, y: CGFloat = 4
        for (i, b) in crumbs.enumerated() {
            let w = min(b.naturalWidth, avail)
            if x > 8, x + w > avail + 8 { x = 8; y += lineH }
            if apply { b.isHidden = false; b.frame = NSRect(x: x, y: y, width: w, height: ch); b.toolTip = w < b.naturalWidth ? b.fullTitle : nil }
            x += w
            if i < chevrons.count {
                if apply { chevrons[i].isHidden = false; chevrons[i].frame = NSRect(x: x + 2, y: y + ch / 2 - 5, width: 10, height: 10) }
                x += chevW
            }
        }
        return y + lineH + 2
    }

    func wrappedHeight(width: CGFloat) -> CGFloat { max(Theme.st(26), wrapLayout(width: width, apply: false)) }

    override func layout() {
        super.layout()
        guard field == nil else { field?.frame = NSRect(x: 6, y: 3, width: bounds.width - 12, height: min(bounds.height - 6, Theme.st(20))); return }
        if overflow.superview == nil { addSubview(overflow) }
        if Settings.shared.pathbarWrap { overflow.isHidden = true; _ = wrapLayout(width: bounds.width, apply: true); return }
        let avail = bounds.width - 16
        let chevW: CGFloat = 14
        let overflowW: CGFloat = 26
        var widths = crumbs.map { $0.naturalWidth }
        var shown = Array(crumbs.indices)
        var folded: [Int] = []
        func total() -> CGFloat {
            shown.reduce(0) { $0 + widths[$1] } + CGFloat(max(0, shown.count - 1)) * chevW + (folded.isEmpty ? 0 : overflowW + chevW)
        }
        // 1. Cap long earlier names so one long folder doesn't push the rest out.
        if total() > avail { for i in shown.dropLast() { widths[i] = min(widths[i], 120) } }
        // 2. Still too long: fold the earliest folders into a “…” menu.
        while total() > avail, shown.count > 1 { folded.append(shown.removeFirst()) }
        // 3. Last resort: shorten the current folder too.
        if total() > avail, let last = shown.last { widths[last] = max(40, widths[last] - (total() - avail)) }

        var x: CGFloat = 8
        let ch = min(bounds.height - 4, Theme.st(18))
        let cy = (bounds.height - ch) / 2
        overflow.isHidden = folded.isEmpty
        overflow.folded = folded.map { (crumbs[$0].fullTitle, crumbs[$0].url) }
        overflow.bar = self
        if !folded.isEmpty {
            overflow.frame = NSRect(x: x, y: cy, width: overflowW, height: ch)
            x += overflowW + chevW
        }
        for (i, b) in crumbs.enumerated() {
            b.isHidden = folded.contains(i)
            if i < chevrons.count { chevrons[i].isHidden = i < (folded.last ?? -1) }
            if let f = folded.last, i == f { chevrons[i].frame = NSRect(x: x - chevW + 2, y: bounds.midY - 5, width: 10, height: 10) }
            guard !b.isHidden else { continue }
            b.frame = NSRect(x: x, y: cy, width: widths[i], height: ch)
            b.toolTip = widths[i] < b.naturalWidth ? b.fullTitle : nil
            x += widths[i]
            if i < chevrons.count {
                chevrons[i].frame = NSRect(x: x + 2, y: bounds.midY - 5, width: 10, height: 10)
                x += chevW
            }
        }
    }

    func crumbClicked(_ b: CrumbButton) {
        pane?.activate()
        if NSEvent.modifierFlags.contains(.command) { pane?.window?.openInNewTab(b.url) }
        else { pane?.navigate(to: b.url) }
    }

    override func mouseDown(with event: NSEvent) {
        pane?.activate()
        beginEditing()
    }

    func beginEditing() {
        guard field == nil else { return }
        let f = NSTextField(string: PathInput.display(url))
        f.font = Theme.font(12)
        f.isBezeled = false
        f.focusRingType = .none
        f.drawsBackground = true
        f.backgroundColor = Theme.current.foreground.withAlphaComponent(0.08)
        f.textColor = Theme.current.text
        f.delegate = self
        f.wantsLayer = true
        f.layer?.cornerRadius = 5
        field = f
        crumbs.forEach { $0.isHidden = true }
        chevrons.forEach { $0.isHidden = true }
        overflow.isHidden = true
        addSubview(f)
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
    }

    func endEditing() {
        guard let f = field else { return }
        field = nil
        f.delegate = nil
        f.removeFromSuperview()
        crumbs.forEach { $0.isHidden = false }
        chevrons.forEach { $0.isHidden = false }
        needsLayout = true
        pane?.focus()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { endEditing(); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            guard let pane, let target = PathInput.resolve(control.stringValue, relativeTo: url) else { NSSound.beep(); return true }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) else { NSSound.beep(); return true }
            endEditing()
            if isDir.boolValue { pane.navigate(to: target) }
            else { pane.navigate(to: target.deletingLastPathComponent(), select: [target]) }
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { endEditing() }
}

/// “…” in the path bar: the folders that didn't fit, as a menu.
final class OverflowCrumb: NSView {
    var folded: [(String, URL)] = []
    weak var bar: PathBarView?
    private var hovering = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?

    override func draw(_ dirtyRect: NSRect) {
        if hovering { roundedFill(bounds, Theme.current.hover, 5) }
        let s = "…" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .semibold), .foregroundColor: Theme.current.dimText]
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2), withAttributes: attrs)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        let m = NSMenu()
        for (title, url) in folded.reversed() {
            let i = ClosureMenuItem(title: title) { [weak self] in
                guard let pane = self?.bar?.pane else { return }
                pane.activate()
                if NSEvent.modifierFlags.contains(.command) { pane.window?.openInNewTab(url) } else { pane.navigate(to: url) }
            }
            i.image = Icons.icon(forPath: url.path)
            i.image?.size = NSSize(width: 16, height: 16)
            m.addItem(i)
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

    override var isFlipped: Bool { true }
}

/// One folder in the path bar; also takes dropped files.
final class CrumbButton: NSView {
    let url: URL
    let fullTitle: String
    weak var bar: PathBarView?
    private let label: NSTextField
    private var hovering = false { didSet { needsDisplay = true } }
    private var dropping = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?

    init(title: String, url: URL, isLast: Bool) {
        self.url = url
        fullTitle = title
        label = makeLabel(title, size: 12, weight: isLast ? .medium : .regular, color: isLast ? Theme.current.text : Theme.current.dimText)
        label.lineBreakMode = .byTruncatingMiddle
        super.init(frame: .zero)
        addSubview(label)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    var naturalWidth: CGFloat { ceil(label.intrinsicContentSize.width) + 14 }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 5, y: (bounds.height - 16) / 2, width: bounds.width - 8, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        if dropping { roundedFill(bounds, Theme.current.dropHighlight, 5) }
        else if hovering { roundedFill(bounds, Theme.current.hover, 5) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { bar?.crumbClicked(self) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = Transfers.validate(sender, onto: url)
        dropping = !op.isEmpty
        return op
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropping = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropping = false
        return Transfers.performDrop(sender, onto: url, window: window)
    }
}

// MARK: - Status bar

final class StatusBarView: NSView {
    private let label = makeLabel(size: 11, color: Theme.current.dimText)
    var text = "" { didSet { label.stringValue = text } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 10, y: (bounds.height - 15) / 2, width: bounds.width - 20, height: 15)
    }
    override func draw(_ dirtyRect: NSRect) {
        Theme.current.border.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

// MARK: - Messages

struct PaneMessage {
    enum Action { case retry, openPrivacySettings, goHome, locate, connect }
    var title: String
    var detail: String
    var actions: [(String, Action)]

    static func forError(_ error: Error, url: URL) -> PaneMessage {
        let ns = error as NSError
        let name = url.path == "/" ? "This Mac" : PathInput.title(url.lastPathComponent)
        let denied = (ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError)
            || (ns.underlyingErrors.first as NSError?).map { $0.domain == NSPOSIXErrorDomain && ($0.code == Int(EPERM) || $0.code == Int(EACCES)) } == true
        if denied {
            return PaneMessage(title: "Orbit can't read “\(name)”",
                               detail: "macOS hasn't given Orbit access to this folder. Folders such as the Trash need Full Disk Access: turn Orbit on in System Settings › Privacy & Security › Full Disk Access, then retry.",
                               actions: [("Open Privacy Settings", .openPrivacySettings), ("Retry", .retry)])
        }
        if !url.isFileURL {
            return PaneMessage(title: "Couldn't open “\(name.isEmpty ? (url.host ?? "server") : name)”",
                               detail: error.localizedDescription,
                               actions: [("Retry", .retry), ("Connect…", .connect), ("Go to Home", .goHome)])
        }
        // A folder on a drive that isn't plugged in.
        let comps = url.standardizedFileURL.pathComponents
        if comps.count >= 3, comps[1] == "Volumes", !FileManager.default.fileExists(atPath: "/Volumes/" + comps[2]) {
            return PaneMessage(title: "“\(comps[2])” isn't connected",
                               detail: "This folder is on a drive that's unplugged or unmounted. Connect the drive and retry, or find the folder somewhere else.",
                               actions: [("Retry", .retry), ("Locate Folder…", .locate), ("Go to Home", .goHome)])
        }
        return PaneMessage(title: "Couldn't read “\(name)”",
                           detail: "It may have been moved, renamed or deleted.\n\(ns.localizedDescription)",
                           actions: [("Retry", .retry), ("Locate Folder…", .locate), ("Go to Home", .goHome)])
    }
}

final class PaneMessageView: NSView {
    private let title = makeLabel(size: 14, weight: .semibold)
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var buttons: [NSButton] = []
    private weak var pane: PaneController?
    private var actions: [PaneMessage.Action] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.alignment = .center
        detail.alignment = .center
        detail.font = Theme.font(12)
        detail.textColor = Theme.current.dimText
        addSubview(title)
        addSubview(detail)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ m: PaneMessage?, pane: PaneController?) {
        self.pane = pane
        isHidden = m == nil
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        guard let m else { return }
        title.stringValue = m.title
        detail.stringValue = m.detail
        actions = m.actions.map(\.1)
        for (i, a) in m.actions.enumerated() {
            let b = NSButton(title: a.0, target: self, action: #selector(tapped(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            addSubview(b)
            buttons.append(b)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = min(bounds.width - 40, 420)
        let x = (bounds.width - w) / 2
        var y = max(30, bounds.height * 0.3)
        title.frame = NSRect(x: x, y: y, width: w, height: 20)
        y += 28
        let h = detail.sizeThatFits(NSSize(width: w, height: 200)).height
        detail.frame = NSRect(x: x, y: y, width: w, height: h)
        y += h + 16
        let bw = buttons.map { $0.intrinsicContentSize.width + 8 }
        var bx = (bounds.width - bw.reduce(0, +) - CGFloat(max(0, buttons.count - 1)) * 8) / 2
        for (i, b) in buttons.enumerated() {
            b.frame = NSRect(x: bx, y: y, width: bw[i], height: 28)
            bx += bw[i] + 8
        }
    }

    @objc private func tapped(_ sender: NSButton) {
        guard let pane, sender.tag < actions.count else { return }
        switch actions[sender.tag] {
        case .retry: pane.reload()
        case .goHome: pane.navigate(to: FileManager.default.homeDirectoryForCurrentUser)
        case .connect: ConnectWindow.show(prefill: RemoteLocation.parse(pane.currentURL.absoluteString), pane: pane)
        case .locate:
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.canChooseFiles = false
            p.message = "Where is “\(pane.currentURL.lastPathComponent)” now?"
            if p.runModal() == .OK, let u = p.url { pane.navigate(to: u) }
        case .openPrivacySettings:
            Volumes.openFullDiskAccess()
        }
    }
}
