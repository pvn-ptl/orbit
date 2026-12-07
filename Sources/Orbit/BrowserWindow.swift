import AppKit
import OrbitCore
import Quartz

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// The window's root: lays everything out and feeds pointer movement to the halo.
final class RootView: NSView {
    var onLayout: (() -> Void)?
    var onPointer: ((NSPoint?) -> Void)?
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); onLayout?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseMoved(with event: NSEvent) { onPointer?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil) }
}

/// A drag handle along an edge (sidebar, preview).
final class EdgeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var startX: CGFloat = 0
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { startX = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) { onDrag?(event.locationInWindow.x - startX) }
    override func mouseUp(with event: NSEvent) { onEnd?() }
}

/// The current workspace's name in the title row; click for the picker.
final class WorkspaceButton: NSView {
    weak var controller: BrowserWindowController?
    private var hovering = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }

    var title: String? { controller?.workspace?.name }

    var preferredWidth: CGFloat {
        guard let t = title else { return Theme.s(28) }
        return min(Theme.s(180), ceil((t as NSString).size(withAttributes: [.font: Theme.font(11.5, .semibold)]).width) + Theme.s(36))
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 3)
        if hovering { roundedFill(r, Theme.current.hover, r.height / 2) }
        if let t = title { gradientStroke(r, radius: r.height / 2, width: 1, alpha: 0.6)
            let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(11.5, .semibold), .foregroundColor: Theme.current.text]
            let s = t as NSString
            let sz = s.size(withAttributes: attrs)
            s.draw(with: NSRect(x: Theme.s(26), y: (bounds.height - sz.height) / 2, width: r.width - Theme.s(32), height: sz.height),
                   options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attrs)
        }
        if let img = NSImage.symbol("square.stack.3d.up.fill", 11, .semibold)?.tinted(title == nil ? Theme.current.dimText : Theme.current.accent) {
            let x = title == nil ? (bounds.width - img.size.width) / 2 : Theme.s(9)
            img.draw(in: NSRect(x: x, y: (bounds.height - img.size.height) / 2, width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; Haptics.shared.hover(self) }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { Anim.press(self); controller?.showWorkspacePicker(nil) }
}

/// One browser window: tabs, address bar, sidebar, the active tab's panes and the preview pane,
/// over a translucent backdrop with a colored halo.
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let root = RootView()
    private let backdrop = NSVisualEffectView()
    private let tint = FlippedView()
    let halo = HaloView()
    let tabBar = TabBarView()
    let jobsButton = JobsButton()
    let workspaceButton = WorkspaceButton()
    let addressBar = AddressBar()
    let sidebar = SidebarController()
    private let sidebarHandle = EdgeHandle()
    private let contentHost = FlippedView()
    /// The surface under the panes and the preview; the sidebar's current row is a tab into it.
    private let sheet = NSView()
    let search = FloatingSearch()
    let preview = PreviewPane()
    private let previewHandle = EdgeHandle()
    let toastHost = ToastHost()
    private(set) var tabs: [TabController] = []
    private(set) var activeTabIndex = 0
    private var closedTabs: [(state: TabState, index: Int)] = []
    private(set) var sidebarVisible = true
    private(set) var sidebarWidth: CGFloat = 216
    private(set) var previewVisible = false
    private(set) var previewWidth: CGFloat = 300
    var workspaceID: UUID?
    private var quickLookURLs: [URL] = []
    private var ready = false
    /// How big this window draws everything (see `UIScale`).
    private(set) var ui: CGFloat = 1
    private var dragStartWidth: CGFloat = 0

    var activeTab: TabController { tabs[activeTabIndex] }
    var activePane: PaneController { activeTab.activePane }

    var titleBarHeight: CGFloat { min(40, max(32, Theme.s(34))) }
    var addressBarHeight: CGFloat { Settings.shared.showAddressBar ? Theme.st(42) : 0 }

    init(state: WindowState?) {
        let w = OrbitWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isOpaque = false
        w.backgroundColor = .clear
        w.tabbingMode = .disallowed
        w.appearance = Theme.current.appearance
        w.minSize = NSSize(width: 560, height: 360)
        w.isReleasedWhenClosed = false
        w.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: w)
        w.delegate = self
        w.contentView = root

        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        tint.wantsLayer = true
        applyTint(fullScreen: false)
        for v in [backdrop, tint, halo, sheet, sidebar.view, contentHost, preview, sidebarHandle, previewHandle, addressBar, tabBar,
                  workspaceButton, jobsButton, search, toastHost] as [NSView] { root.addSubview(v) }
        sidebar.window = self
        tabBar.controller = self
        jobsButton.controller = self
        jobsButton.isHidden = JobManager.shared.jobs.isEmpty
        workspaceButton.controller = self
        addressBar.controller = self
        search.controller = self
        preview.controller = self
        root.onLayout = { [weak self] in self?.layoutRoot() }
        root.onPointer = { [weak self] p in
            guard let self else { return }
            if let p { self.halo.pointerMoved(to: self.root.convert(p, to: self.halo)) } else { self.halo.pointerLeft() }
        }
        sidebarHandle.onDrag = { [weak self] dx in self?.dragSidebar(by: dx) }
        sidebarHandle.onEnd = { [weak self] in self?.endSidebarDrag() }
        previewHandle.onDrag = { [weak self] dx in self?.dragPreview(by: dx) }
        previewHandle.onEnd = { [weak self] in self?.dragStartWidth = 0; self?.stateChanged() }

        let st = state ?? Self.defaultState()
        if let f = st.frame { w.setFrame(from: f) } else { w.center() }
        updateScale(force: true)
        apply(st, keepFrame: true)
        ready = true
        showActiveTab()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(themeChanged), name: .orbitThemeChanged, object: nil)
        nc.addObserver(self, selector: #selector(settingsChanged(_:)), name: .orbitSettingsChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Loads a window layout (session restore, workspaces, Restore Saved Layout).
    func apply(_ st: WindowState, keepFrame: Bool) {
        if !keepFrame, let f = st.frame { window?.setFrame(from: f) }
        sidebarVisible = st.sidebarVisible
        sidebarWidth = CGFloat(min(max(150, st.sidebarWidth), 440))
        // In automatic mode the pane follows the selection, so a window opens without it.
        previewVisible = Settings.shared.autoPreview ? false : st.previewVisible
        previewWidth = CGFloat(min(max(220, st.previewWidth), 640))
        workspaceID = st.workspace ?? workspaceID
        sidebar.collapsed = Set(st.collapsedSections)
        sidebar.rebuild()
        tabs.forEach { $0.panes.forEach { $0.editor.cancelIfPending() } }
        tabs = st.tabs.map { TabController(state: $0, window: self) }
        if tabs.isEmpty { tabs = [TabController(state: Self.defaultState().tabs[0], window: self)] }
        activeTabIndex = min(max(0, st.activeTab), tabs.count - 1)
        if ready { showActiveTab(); layoutRoot(); stateChanged() }
    }

    static func defaultState() -> WindowState {
        let s = Settings.shared
        return WindowState(tabs: [TabState(panes: (0..<s.defaultPaneCount).map { _ in s.defaultPaneState() })],
                           sidebarVisible: s.showSidebar)
    }

    func windowState() -> WindowState {
        WindowState(frame: window?.frameDescriptor, tabs: tabs.map { $0.snapshot() }, activeTab: activeTabIndex,
                    sidebarVisible: sidebarVisible, sidebarWidth: Double(sidebarWidth), collapsedSections: sidebar.collapsed.sorted(),
                    previewVisible: previewVisible, previewWidth: Double(previewWidth), workspace: workspaceID)
    }

    private func applyTint(fullScreen: Bool) {
        let t = Theme.current
        tint.layer?.backgroundColor = t.background.withAlphaComponent(fullScreen ? min(1, t.windowOpacity + 0.25) : t.windowOpacity).cgColor
        sheet.wantsLayer = true
        sheet.layer?.backgroundColor = t.sheet.cgColor
        sheet.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        sidebar.view.needsDisplay = true
    }

    @objc private func themeChanged() {
        window?.appearance = Theme.current.appearance
        applyTint(fullScreen: window?.styleMask.contains(.fullScreen) ?? false)
        OrbitIcons.clearCache()
        applyScale()
    }

    @objc private func settingsChanged(_ n: Notification) {
        switch n.object as? String {
        case "scaleWithWindow", "textSize", "iconStyle":
            OrbitIcons.clearCache()
            updateScale(force: true)
        case "appGallery":
            tabs.forEach { $0.panes.forEach { $0.updateGallery() } }
        case "showAddressBar", "showDropzone", "locationIndication":
            layoutRoot()
            sidebar.rebuild()
            tabs.forEach { $0.panes.forEach { $0.view.needsDisplay = true; $0.view.needsLayout = true } }
        default: break
        }
    }

    // MARK: Scale

    /// Works out the scale from the window's size; when it changes, everything is laid out again.
    func updateScale(force: Bool = false) {
        guard let w = window else { return }
        let s = UIScale.forWindow(w.frame.size)
        UIScale.last = s
        guard force || s != ui else { return }
        ui = s
        applyScale()
    }

    private func applyScale() {
        UIScale.last = ui
        guard ready || !tabs.isEmpty else { return }
        tabBar.tabsChanged()
        addressBar.rescale()
        sidebar.rescale()
        for t in tabs { for p in t.panes { p.applyScale() } }
        preview.refresh()
        jobsButton.needsDisplay = true
        workspaceButton.needsDisplay = true
        layoutRoot()
    }

    // MARK: Layout

    private func layoutRoot() {
        let b = root.bounds
        let th = titleBarHeight
        let ah = addressBarHeight
        backdrop.frame = b
        tint.frame = b
        halo.frame = b
        toastHost.frame = b
        layoutTitleRow()
        addressBar.isHidden = ah == 0
        addressBar.frame = NSRect(x: 0, y: th, width: b.width, height: ah)
        let top = th + ah
        let h = max(0, b.height - top)
        // Widths are kept at scale 1 and grow with the window, like the text in them.
        let sw = sidebarVisible ? (sidebarWidth * ui).rounded() : 0
        var pw = previewVisible ? (previewWidth * ui).rounded() : 0
        // Very wide windows: the list stops at a reading width and the preview takes the rest.
        if previewVisible, !tabs.isEmpty { pw = max(pw, b.width - sw - listMaxWidth) }
        sidebar.view.frame = NSRect(x: 0, y: top, width: sw, height: h)
        sidebar.view.isHidden = !sidebarVisible
        sidebarHandle.frame = NSRect(x: sw - 3, y: top, width: 6, height: h)
        sidebarHandle.isHidden = !sidebarVisible
        preview.isHidden = !previewVisible
        preview.frame = NSRect(x: b.width - pw, y: top, width: pw, height: h)
        previewHandle.frame = NSRect(x: b.width - pw - 3, y: top, width: 6, height: h)
        previewHandle.isHidden = !previewVisible
        contentHost.frame = NSRect(x: sw, y: top, width: max(0, b.width - sw - pw), height: h)
        sheet.frame = NSRect(x: sw, y: top, width: max(0, b.width - sw), height: h)
        sheet.layer?.cornerRadius = sw > 0 ? Theme.s(12) : 0
        if !tabs.isEmpty { activeTab.container.frame = contentHost.bounds }
        layoutSearch()
    }

    /// The search button sits at the bottom-right of the files, clear of the scroll bar and the status bar.
    func layoutSearch() {
        let c = contentHost.frame, m = Theme.s(20), h = FloatingSearch.height
        let w = min(search.preferredWidth, max(h, c.width - 2 * m))
        let bottom = c.maxY - m - (Settings.shared.showStatusBar ? Theme.st(22) : 0)
        search.frame = NSRect(x: c.maxX - m - w, y: bottom - h, width: w, height: h)
    }

    func layoutTitleRow() {
        let b = root.bounds
        let th = titleBarHeight
        let fullScreen = window?.styleMask.contains(.fullScreen) ?? false
        let tabX: CGFloat = fullScreen ? 10 : 80
        let bs = th - 4
        var right = b.width - 10
        jobsButton.frame = NSRect(x: right - bs, y: 2, width: bs, height: bs)
        if !jobsButton.isHidden { right -= bs + 6 }
        let ww = workspaceButton.preferredWidth
        workspaceButton.frame = NSRect(x: right - ww, y: 2, width: ww, height: bs)
        workspaceButton.needsDisplay = true
        right -= ww + 8
        tabBar.frame = NSRect(x: tabX, y: 0, width: max(0, right - tabX), height: th)
    }

    private func dragSidebar(by dx: CGFloat) {
        if dragStartWidth == 0 { dragStartWidth = sidebarVisible ? sidebarWidth * ui : 0 }
        let width = dragStartWidth + dx
        if width < 90 { sidebarVisible = false } else {
            sidebarVisible = true
            sidebarWidth = min(max(150, width / ui), 440)
        }
        layoutRoot()
    }

    private func endSidebarDrag() {
        dragStartWidth = 0
        if !sidebarVisible { sidebarWidth = max(sidebarWidth, 180) }
        stateChanged()
    }

    private func dragPreview(by dx: CGFloat) {
        if dragStartWidth == 0 { dragStartWidth = previewWidth * ui }
        previewWidth = min(max(220, (dragStartWidth - dx) / ui), min(640, root.bounds.width * 0.5 / ui))
        layoutRoot()
    }

    private func showActiveTab() {
        guard ready else { return }
        let old = contentHost.subviews.first
        contentHost.subviews.forEach { $0.removeFromSuperview() }
        contentHost.addSubview(activeTab.container)
        activeTab.container.frame = contentHost.bounds
        if old != nil, old !== activeTab.container { Anim.fade(contentHost, duration: 0.14) }
        activeTab.panes.forEach { $0.activeStateChanged() }
        activePane.focus()
        tabsChanged()
        activePaneChanged()
    }

    // MARK: Notifications from tabs and panes

    func tabsChanged() {
        tabBar.tabsChanged()
        window?.title = tabs.isEmpty ? "Orbit" : activeTab.title
        sidebar.activeFolderChanged()
        addressBar.update()
        search.update()
    }

    func activePaneChanged() {
        guard ready, !tabs.isEmpty else { return }
        sidebar.activeFolderChanged()
        tabBar.needsDisplay = true
        window?.title = activeTab.title
        addressBar.update()
        search.update()
        activeSelectionChanged()
    }

    private var previewHide: DispatchWorkItem?
    /// ⌘P in automatic mode pauses the preview until pressed again.
    private(set) var previewPaused = false

    /// The widest the file list gets before the preview takes the extra room: about 1200 points a pane.
    private var listMaxWidth: CGFloat { Theme.s(1200) * CGFloat(max(1, activeTab.panes.count)) }

    /// A window so wide that the list has stopped growing: the automatic preview stays open and shows the folder
    /// when nothing is selected, instead of leaving the right side empty.
    private var isWide: Bool {
        !tabs.isEmpty && root.bounds.width - (sidebarVisible ? sidebarWidth * ui : 0) > listMaxWidth + Theme.s(320)
    }

    /// Opens or closes the automatic preview as the window crosses the wide mark, while nothing is selected.
    private func previewForWidth() {
        guard !tabs.isEmpty, Settings.shared.autoPreview, !previewPaused, activePane.selectedURLs.isEmpty, isWide != previewVisible else { return }
        setPreview(isWide)
        layoutRoot()
    }

    func activeSelectionChanged() {
        let sel = activePane.selectedURLs
        if Settings.shared.autoPreview, !previewPaused {
            previewHide?.cancel()
            if sel.isEmpty, isWide {
                if !previewVisible { setPreview(true) }
            } else if sel.isEmpty {
                if previewVisible {
                    // A short grace period, so clicking from one file to another doesn't flicker the pane.
                    let w = DispatchWorkItem { [weak self] in
                        guard let self, self.activePane.selectedURLs.isEmpty else { return }
                        self.setPreview(false)
                    }
                    previewHide = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
                }
            } else if !previewVisible {
                setPreview(true)
            }
        }
        if previewVisible, !(Settings.shared.autoPreview && !previewPaused && sel.isEmpty && !isWide) { preview.show(sel, folder: activePane.currentURL) }
        guard QLPreviewPanel.sharedPreviewPanelExists(), let p = QLPreviewPanel.shared(), p.isVisible, p.dataSource === self else { return }
        quickLookURLs = activePane.selectedURLs
        p.reloadData()
    }

    func stateChanged() {
        guard ready else { return }
        AppDelegate.shared?.scheduleSave()
    }

    func showJobs() {
        if jobsButton.isHidden { jobsButton.isHidden = false; layoutTitleRow() }
        if !jobsButton.isShowingList { jobsButton.toggle() }
    }

    // MARK: Tabs

    /// A new tab copies this one: same panes and views, at the start folder (or `url` in the active pane's spot).
    func newTabState(url: URL? = nil) -> TabState {
        let s = Settings.shared
        if s.inheritDefaults, !tabs.isEmpty {
            let t = activeTab
            let panes = t.panes.enumerated().map { i, p in
                p.state.copy(at: url != nil && i == t.activeIndex ? PathInput.display(url!) : s.defaultInitialPath)
            }
            return TabState(panes: panes, activePane: t.activeIndex, fractions: t.fractions.map(Double.init))
        }
        var panes = (0..<s.defaultPaneCount).map { _ in s.defaultPaneState() }
        if let url { panes[0] = s.defaultPaneState(path: PathInput.display(url)) }
        return TabState(panes: panes)
    }

    func addTab(_ state: TabState, at index: Int? = nil) {
        let t = TabController(state: state, window: self)
        let i = min(max(0, index ?? activeTabIndex + 1), tabs.count)
        tabs.insert(t, at: i)
        selectTab(i)
        stateChanged()
    }

    func openInNewTab(_ url: URL) { addTab(newTabState(url: url)) }

    func selectTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        if i != activeTabIndex { activePane.editor.cancelIfPending() }
        activeTabIndex = i
        showActiveTab()
        stateChanged()
    }

    func closeTab(at i: Int) {
        guard tabs.indices.contains(i) else { return }
        tabs[i].panes.forEach { $0.editor.cancelIfPending() }
        closedTabs.append((tabs[i].snapshot(), i))
        if closedTabs.count > 10 { closedTabs.removeFirst() }
        if tabs.count == 1 { window?.performClose(nil); return }
        tabs.remove(at: i)
        if activeTabIndex > i || activeTabIndex == tabs.count { activeTabIndex -= 1 }
        showActiveTab()
        stateChanged()
    }

    func moveTab(from: Int, to: Int) {
        guard from != to, tabs.indices.contains(from), tabs.indices.contains(to) else { return }
        let active = activeTab
        tabs.insert(tabs.remove(at: from), at: to)
        activeTabIndex = tabs.firstIndex { $0 === active } ?? 0
        tabsChanged()
        stateChanged()
    }

    func cyclePane(forward: Bool) {
        let t = activeTab
        guard t.panes.count > 1 else { forward ? nextTab(nil) : previousTab(nil); return }
        let i = (t.activeIndex + (forward ? 1 : t.panes.count - 1)) % t.panes.count
        t.setActivePane(t.panes[i])
        t.panes[i].focus()
    }

    // MARK: Menu actions — tabs and windows

    @objc func newTab(_ sender: Any?) { addTab(newTabState()) }
    @objc func closeTab(_ sender: Any?) { closeTab(at: activeTabIndex) }
    @objc func reopenClosedTab(_ sender: Any?) {
        guard let (st, i) = closedTabs.popLast() else { NSSound.beep(); return }
        addTab(st, at: min(i, tabs.count))
    }
    @objc func nextTab(_ sender: Any?) { selectTab((activeTabIndex + 1) % tabs.count) }
    @objc func previousTab(_ sender: Any?) { selectTab((activeTabIndex + tabs.count - 1) % tabs.count) }
    @objc func selectTabNumber(_ sender: NSMenuItem) {
        selectTab(sender.tag == 9 ? tabs.count - 1 : sender.tag - 1)
    }

    // MARK: Menu actions — panes

    @objc func newPaneLeft(_ sender: Any?) { activeTab.newPane(left: true) }
    @objc func newPaneRight(_ sender: Any?) { activeTab.newPane(left: false) }
    @objc func closePane(_ sender: Any?) { activeTab.closePane(activePane) }

    // MARK: Menu actions — navigation

    @objc func goBack(_ sender: Any?) { activePane.goBack() }
    @objc func goForward(_ sender: Any?) { activePane.goForward() }
    @objc func goToParent(_ sender: Any?) { activePane.goUp() }
    @objc func openSelection(_ sender: Any?) { activePane.openSelection() }
    @objc func goToFolder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        activePane.navigate(to: URL(fileURLWithPath: path))
        activePane.focus()
    }
    /// ⌘L / ⇧⌘G: type a path in the address bar (or the pane's path bar when the address bar is off).
    @objc func goToTypedFolder(_ sender: Any?) {
        if Settings.shared.showAddressBar { addressBar.field.beginEditing() } else { activePane.view.pathBar.beginEditing() }
    }
    @objc func copyFolderPath(_ sender: Any?) { addressBar.field.copyPath() }
    @objc func connectToServer(_ sender: Any?) { ConnectWindow.show(pane: activePane) }

    // MARK: Menu actions — search

    @objc func findInFolder(_ sender: Any?) { search.open() }
    @objc func advancedSearch(_ sender: Any?) { activePane.showAdvancedSearch() }

    // MARK: Menu actions — view

    @objc func showListView(_ sender: Any?) { activePane.setViewMode(.list) }
    @objc func showGridView(_ sender: Any?) { activePane.setViewMode(.grid) }
    @objc func sortByKey(_ sender: NSMenuItem) { activePane.sort(by: SortKey.allCases[sender.tag]) }
    @objc func zoomInIcons(_ sender: Any?) { activePane.zoomIcons(1) }
    @objc func zoomOutIcons(_ sender: Any?) { activePane.zoomIcons(-1) }
    @objc func resetIconSize(_ sender: Any?) { activePane.zoomIcons(0) }
    @objc func toggleHiddenFiles(_ sender: Any?) { Settings.shared.showHidden.toggle() }
    @objc func toggleOrbitSidebar(_ sender: Any?) {
        sidebarVisible.toggle()
        if sidebarVisible { sidebarWidth = max(sidebarWidth, 180) }
        Anim.run(0.22) { self.layoutRoot() }
        stateChanged()
    }
    @objc func togglePreview(_ sender: Any?) {
        if Settings.shared.autoPreview {
            previewPaused.toggle()
            if previewPaused { setPreview(false) } else if !activePane.selectedURLs.isEmpty { setPreview(true) }
            ToastCenter.shared.show(previewPaused ? "Automatic preview paused — ⌘P to resume" : "Automatic preview on",
                                    symbol: previewPaused ? "eye.slash.fill" : "eye.fill", in: self)
            return
        }
        setPreview(!previewVisible)
    }

    func setPreview(_ on: Bool) {
        guard on != previewVisible else { return }
        previewVisible = on
        if on { preview.show(activePane.selectedURLs, folder: activePane.currentURL) } else { preview.stop() }
        Anim.run(0.24) { self.layoutRoot() }
        stateChanged()
    }
    @objc func toggleAddressBar(_ sender: Any?) { Settings.shared.showAddressBar.toggle() }
    @objc func toggleStatusBar(_ sender: Any?) { Settings.shared.showStatusBar.toggle() }
    @objc func toggleAlternatingRows(_ sender: Any?) { Settings.shared.alternatingRows.toggle() }
    @objc func toggleDimPanes(_ sender: Any?) { Settings.shared.dimNonFocusedPanes.toggle() }
    @objc func refresh(_ sender: Any?) { activePane.reload() }

    // MARK: Menu actions — files

    @objc func newFile(_ sender: Any?) { activePane.beginCreate(.file) }
    @objc func newFolder(_ sender: Any?) { activePane.beginCreate(.folder) }
    @objc func newFolderWithSelection(_ sender: Any?) { activePane.newFolderWithSelection() }
    @objc func renameSelection(_ sender: Any?) { activePane.beginRename() }
    @objc func duplicateSelection(_ sender: Any?) { activePane.duplicateSelection() }
    @objc func createSymlink(_ sender: Any?) { activePane.createSymlinks() }
    @objc func moveToTrash(_ sender: Any?) { activePane.moveSelectionToTrash() }
    @objc func deletePermanently(_ sender: Any?) { activePane.deleteSelectionPermanently() }
    @objc func copyPath(_ sender: Any?) { activePane.copyPaths() }
    @objc func cut(_ sender: Any?) { activePane.copySelection(cut: true) }
    @objc func copy(_ sender: Any?) { activePane.copySelection(cut: false) }
    @objc func paste(_ sender: Any?) { activePane.paste(forceMove: false) }
    @objc func moveFromClipboard(_ sender: Any?) { activePane.paste(forceMove: true) }
    @objc func copyToOtherPane(_ sender: Any?) { activePane.sendSelectionToOtherPane(move: false) }
    @objc func moveToOtherPane(_ sender: Any?) { activePane.sendSelectionToOtherPane(move: true) }
    @objc func invertSelection(_ sender: Any?) { activePane.invertSelection() }
    @objc override func selectAll(_ sender: Any?) {
        if let g = activePane.shownGallery { g.canvas.select(Set(g.canvas.order.map(\.info.path))) }
        else if let g = activePane.shownShots { g.canvas.select(Set(g.canvas.order.map(\.path))) }
        else { activePane.fileView.selectAllItems() }
    }
    @objc func toggleAppGallery(_ sender: Any?) { activePane.toggleGallery() }
    @objc func calculateSize(_ sender: Any?) { activePane.calculateSize() }
    @objc func compressSelection(_ sender: Any?) { activePane.compressSelection() }
    @objc func showJobsList(_ sender: Any?) { showJobs() }

    // MARK: Menu validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard !tabs.isEmpty else { return false }
        // While a name or path is being typed, shortcuts belong to the text field.
        let typing = window?.firstResponder is NSText
        let pane = activePane
        let hasSelection = !pane.selectedNodes.isEmpty
        let behavior = Settings.shared.moveBehavior
        switch item.action {
        case #selector(cut(_:)): return !typing && hasSelection && behavior != .copyMove
        case #selector(copy(_:)): return !typing && hasSelection
        case #selector(paste(_:)): return !typing && !Clipboard.urls.isEmpty && pane.loadError == nil && !pane.isSearching
        case #selector(moveFromClipboard(_:)): return !typing && !Clipboard.urls.isEmpty && behavior != .cutPaste && pane.loadError == nil && !pane.isSearching
        case #selector(renameSelection(_:)), #selector(duplicateSelection(_:)), #selector(createSymlink(_:)),
             #selector(moveToTrash(_:)), #selector(deletePermanently(_:)), #selector(copyPath(_:)),
             #selector(newFolderWithSelection(_:)), #selector(openSelection(_:)), #selector(compressSelection(_:)):
            return !typing && hasSelection
        case #selector(calculateSize(_:)): return !typing && !pane.isRemote
        case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)): return !typing && hasSelection && activeTab.panes.count > 1
        case #selector(newFile(_:)), #selector(newFolder(_:)): return !typing && pane.loadError == nil && !pane.isSearching
        case #selector(goBack(_:)): return !typing && pane.canGoBack
        case #selector(goForward(_:)): return !typing && pane.canGoForward
        case #selector(goToParent(_:)): return !typing && (pane.currentURL.path != "/" || pane.isSearching)
        case #selector(invertSelection(_:)): return !typing
        case #selector(showListView(_:)): item.state = pane.state.viewMode == .list ? .on : .off; return true
        case #selector(showGridView(_:)): item.state = pane.state.viewMode == .grid ? .on : .off; return true
        case #selector(sortByKey(_:)):
            item.state = SortKey.allCases[item.tag] == pane.state.sort.key ? .on : .off
            return true
        case #selector(toggleHiddenFiles(_:)): item.title = Settings.shared.showHidden ? "Hide Hidden Files" : "Show Hidden Files"; return true
        case #selector(toggleOrbitSidebar(_:)): item.title = sidebarVisible ? "Hide Sidebar" : "Show Sidebar"; return true
        case #selector(togglePreview(_:)):
            item.title = Settings.shared.autoPreview ? (previewPaused ? "Resume Automatic Preview" : "Pause Automatic Preview")
                                                     : (previewVisible ? "Hide Preview" : "Show Preview")
            return true
        case #selector(toggleAddressBar(_:)): item.state = Settings.shared.showAddressBar ? .on : .off; return true
        case #selector(toggleAppGallery(_:)):
            item.state = pane.shownGallery != nil || pane.shownShots != nil || (Settings.shared.appGallery && pane.galleryHiddenAt == nil) ? .on : .off
            return !pane.isRemote
        case #selector(toggleStatusBar(_:)): item.state = Settings.shared.showStatusBar ? .on : .off; return true
        case #selector(toggleAlternatingRows(_:)): item.state = Settings.shared.alternatingRows ? .on : .off; return true
        case #selector(toggleDimPanes(_:)): item.state = Settings.shared.dimNonFocusedPanes ? .on : .off; return true
        case #selector(closePane(_:)): return activeTab.panes.count > 1
        case #selector(reopenClosedTab(_:)): return !closedTabs.isEmpty
        case #selector(nextTab(_:)), #selector(previousTab(_:)): return tabs.count > 1
        case #selector(selectTabNumber(_:)): return item.tag == 9 || item.tag <= tabs.count
        case #selector(zoomInIcons(_:)), #selector(zoomOutIcons(_:)), #selector(resetIconSize(_:)): return !typing
        case #selector(restoreSavedLayout(_:)): return workspace != nil
        case #selector(saveWorkspace(_:)): item.title = workspace.map { "Save Workspace “\($0.name)”" } ?? "Save Workspace…"; return true
        default: return true
        }
    }

    // MARK: Quick Look

    func toggleQuickLook() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let p = QLPreviewPanel.shared(), p.isVisible { p.orderOut(nil); return }
        guard !activePane.selectedURLs.isEmpty else { NSSound.beep(); return }
        QLPreviewPanel.shared()?.makeKeyAndOrderFront(nil)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        quickLookURLs = activePane.selectedURLs.filter(\.isFileURL)
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { quickLookURLs[index] as NSURL }

    /// Arrow keys in the Quick Look panel move the selection in the pane, and the panel follows.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 49 { panel.orderOut(nil); return true }
        activePane.fileView.focusView.keyDown(with: event)
        return true
    }

    // MARK: Window delegate

    func windowWillClose(_ notification: Notification) {
        tabs.forEach { $0.panes.forEach { $0.editor.cancelIfPending() } }
        WorkspaceStore.shared.noteClosed(windowState())
        AppDelegate.shared?.windowClosed(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        UIScale.last = ui
        activePane.activeStateChanged()
        sidebar.activeFolderChanged()
    }
    func windowDidResignKey(_ notification: Notification) { activePane.activeStateChanged() }
    func windowDidResize(_ notification: Notification) { updateScale(); previewForWidth(); stateChanged() }
    func windowDidEndLiveResize(_ notification: Notification) { updateScale() }
    func windowDidMove(_ notification: Notification) { stateChanged() }
    func windowWillEnterFullScreen(_ notification: Notification) { applyTint(fullScreen: true) }
    func windowDidEnterFullScreen(_ notification: Notification) { updateScale(); layoutRoot(); previewForWidth() }
    func windowWillExitFullScreen(_ notification: Notification) { applyTint(fullScreen: false) }
    func windowDidExitFullScreen(_ notification: Notification) { updateScale(); layoutRoot(); previewForWidth() }
    func windowDidChangeScreen(_ notification: Notification) { updateScale() }
}
