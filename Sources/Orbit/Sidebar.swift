import AppKit
import OrbitCore

private let entryType = NSPasteboard.PasteboardType("io.github.pvn-ptl.orbit.sidebar-entry")
private let categoryType = NSPasteboard.PasteboardType("io.github.pvn-ptl.orbit.sidebar-category")

final class SidebarNode {
    enum Kind {
        case category(SidebarCategory)
        case entry(category: UUID, SidebarEntry)
        case placeholder(category: UUID)
        case newCategory
        case section(BuiltinSection)
        case volume(VolumeInfo)
        case cloud(CloudPlaces.Place)
        case remote(RemoteLocation)
        case connect
        case service(NetworkBrowser.Service)
        case card(PhotoSource)
        case tool(Tool)
    }
    enum Tool: String { case photoDesk, globe, rewind, macCare }
    let kind: Kind
    var children: [SidebarNode] = []
    init(_ kind: Kind, children: [SidebarNode] = []) { self.kind = kind; self.children = children }

    var isHeader: Bool { if case .category = kind { true } else if case .section = kind { true } else { false } }
    /// Key for remembering whether a heading is collapsed.
    var collapseKey: String? {
        switch kind {
        case .category(let c): "cat:\(c.id)"
        case .section(let s): "sec:\(s.rawValue)"
        default: nil
        }
    }
    var folderURL: URL? {
        switch kind {
        case .entry(_, let e): e.workspace == nil ? e.url : nil
        case .volume(let v): v.url
        case .cloud(let c): c.url
        case .remote(let r): r.rootURL
        default: nil
        }
    }
}

/// The sidebar: the user's categories (shared by all windows), then Orbit's own sections, then the Dropzone.
final class SidebarController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    weak var window: BrowserWindowController? { didSet { dropzone.controller = window } }
    let scroll = NSScrollView()
    let outline = SidebarOutlineView()
    let dropzone = DropzoneView()
    private let host = SidebarHost()
    private(set) var roots: [SidebarNode] = []
    /// Collapsed headings in this window.
    var collapsed = Set<String>()
    private var volumes: [VolumeInfo] = Volumes.list()
    private var editing: (node: SidebarNode, field: NSTextField)?
    private let spring = SpringLoader()
    var view: NSView { host }

    override init() {
        super.init()
        outline.controller = self
        outline.headerView = nil
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.indentationPerLevel = 0
        outline.selectionHighlightStyle = .none
        outline.allowsEmptySelection = true
        outline.floatsGroupRows = false
        let col = NSTableColumn(identifier: .init("main"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.registerForDraggedTypes([.fileURL, entryType, categoryType, .orbitRemoteFolder])
        outline.setDraggingSourceOperationMask([.move, .copy, .link, .generic], forLocal: true)
        outline.setDraggingSourceOperationMask([.copy, .link, .generic], forLocal: false)
        outline.onDragExit = { [weak self] in self?.spring.cancel() }
        scroll.documentView = outline
        scroll.drawsBackground = false
        // No bar: round chevrons at the top and bottom say there's more (SidebarHost).
        scroll.hasVerticalScroller = false
        scroll.contentView.postsBoundsChangedNotifications = true
        host.scroll = scroll
        host.dropzone = dropzone
        host.addSubview(scroll)
        host.addSubview(dropzone)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(rebuild), name: .orbitSidebarChanged, object: nil)
        // The current-row tab is drawn by the host: move it when the rows scroll, fold or reload.
        nc.addObserver(self, selector: #selector(moveTab), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        nc.addObserver(self, selector: #selector(moveTab), name: NSView.frameDidChangeNotification, object: outline)
        nc.addObserver(self, selector: #selector(volumesChanged), name: .orbitVolumesChanged, object: nil)
        nc.addObserver(self, selector: #selector(iconsRefreshed), name: .orbitIconsRefreshed, object: nil)
        nc.addObserver(self, selector: #selector(settingsChanged(_:)), name: .orbitSettingsChanged, object: nil)
        nc.addObserver(self, selector: #selector(iconsRefreshed), name: .orbitRemoteChanged, object: nil)
        nc.addObserver(self, selector: #selector(iconsRefreshed), name: .orbitWorkspacesChanged, object: nil)
        nc.addObserver(self, selector: #selector(iconsRefreshed), name: .orbitPhotoSourcesChanged, object: nil)
        rebuild()
    }

    @objc private func iconsRefreshed() { if editing == nil { rebuild() } }
    @objc private func volumesChanged() { volumes = Volumes.list(); rebuild() }
    @objc private func settingsChanged(_ n: Notification) {
        if ["showVolumes", "volumeSpace", "driveColors", "iconStyle"].contains(n.object as? String) { rebuild() }
        if n.object as? String == "showDropzone" { host.needsLayout = true }
    }

    /// The window's scale changed: rows and text are re-measured.
    func rescale() {
        rebuild()
        dropzone.needsDisplay = true
        host.needsLayout = true
    }

    @objc func rebuild() {
        let cfg = SidebarStore.shared.config
        var r: [SidebarNode] = cfg.categories.map { c in
            SidebarNode(.category(c), children: c.entries.isEmpty ? [SidebarNode(.placeholder(category: c.id))]
                                                                  : c.entries.map { SidebarNode(.entry(category: c.id, $0)) })
        }
        r.append(SidebarNode(.newCategory))
        for s in cfg.sectionOrder {
            switch s {
            case .cloud:
                let places = CloudPlaces.list()
                if !places.isEmpty { r.append(SidebarNode(.section(.cloud), children: places.map { SidebarNode(.cloud($0)) })) }
            case .remote:
                let locs = RemoteManager.shared.all
                r.append(SidebarNode(.section(.remote), children: locs.map { SidebarNode(.remote($0)) } + [SidebarNode(.connect)]))
            case .network:
                let services = NetworkBrowser.shared.services
                if !services.isEmpty { r.append(SidebarNode(.section(.network), children: services.map { SidebarNode(.service($0)) })) }
            case .volumes where Settings.shared.showVolumes:
                r.append(SidebarNode(.section(.volumes), children: volumes.map { SidebarNode(.volume($0)) }))
            case .photos:
                let cards = CardWatcher.shared.cards.map { SidebarNode(.card($0)) }
                r.append(SidebarNode(.section(.photos), children: cards + [SidebarNode(.tool(.photoDesk)), SidebarNode(.tool(.globe))]))
            case .tools:
                r.append(SidebarNode(.section(.tools), children: [SidebarNode(.tool(.rewind)), SidebarNode(.tool(.macCare))]))
            default: break
            }
        }
        roots = r
        outline.reloadData()
        for n in roots where n.isHeader && !collapsed.contains(n.collapseKey ?? "") { outline.expandItem(n) }
    }

    @objc private func moveTab() { host.needsDisplay = true; host.updateHints() }

    /// Highlights the sidebar folder the active pane is showing.
    func activeFolderChanged() {
        outline.enumerateAvailableRowViews { rv, row in
            (rv.view(atColumn: 0) as? SidebarCell)?.current = self.isCurrent(self.outline.item(atRow: row) as? SidebarNode)
        }
    }

    private func isCurrent(_ n: SidebarNode?) -> Bool {
        guard let w = window, !w.tabs.isEmpty else { return false }
        guard let n, let pane = window?.activePane, !pane.isSearching else { return false }
        guard let u = n.folderURL else { return false }
        let cur = pane.currentURL
        if u.isFileURL != cur.isFileURL { return false }
        if u.isFileURL { return u.standardizedFileURL.path == cur.path }
        let trim = { (s: String) in s.hasSuffix("/") ? String(s.dropLast()) : s }
        return trim(u.absoluteString) == trim(cur.absoluteString)
    }

    // MARK: Data

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarNode)?.children.count ?? roots.count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SidebarNode)?.children[index] ?? roots[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? SidebarNode)?.isHeader ?? false }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let n = item as? SidebarNode else { return Theme.st(26) }
        switch n.kind {
        case .category, .section: return Theme.st(n === roots.first ? 26 : 32)
        case .volume: return Theme.st(Settings.shared.volumeSpace == .usageBar ? 38 : 26)
        case .newCategory: return Theme.st(28)
        default: return Theme.st(26)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? SidebarNode else { return nil }
        let cell = SidebarCell()
        cell.configure(n, current: isCurrent(n))
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { SidebarRowView() }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let k = (notification.userInfo?["NSObject"] as? SidebarNode)?.collapseKey { collapsed.insert(k); window?.stateChanged() }
    }
    func outlineViewItemDidExpand(_ notification: Notification) {
        if let k = (notification.userInfo?["NSObject"] as? SidebarNode)?.collapseKey { collapsed.remove(k); window?.stateChanged() }
    }

    // MARK: Clicks

    @objc private func clicked() {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? SidebarNode, let w = window else { return }
        let cmd = NSEvent.modifierFlags.contains(.command)
        let cellView = outline.view(atColumn: 0, row: row, makeIfNecessary: false)
        // A drive's "63% free": a getting-full startup disk goes to Clean, anything else to Disk Space.
        if case .volume(let v) = n.kind, let cell = cellView as? SidebarCell, let e = NSApp.currentEvent,
           cell.spaceFigureHit(cell.convert(e.locationInWindow, from: nil)) {
            let full = v.total.flatMap { t in v.available.map { DiskSpace.level(free: $0, total: t, system: v.isRoot) } } ?? .fine
            if v.isRoot && full != .fine { MacCareWindow.show(.clean) } else { MacCareWindow.show(.disk, folder: v.isRoot ? nil : v.url) }
            return
        }
        if let cell = cellView { Anim.press(cell) }
        switch n.kind {
        case .category, .section:
            if outline.isItemExpanded(n) { outline.animator().collapseItem(n) } else { outline.animator().expandItem(n) }
        case .entry(_, let e) where e.workspace != nil:
            if let ws = WorkspaceStore.shared.workspace(e.workspace) { w.open(ws, newWindow: cmd) } else { NSSound.beep() }
        case .remote(let loc):
            if RemoteManager.shared.isConnected(loc) {
                if cmd { w.openInNewTab(loc.rootURL) } else { w.activePane.navigate(to: loc.rootURL); w.activePane.focus() }
            } else {
                RemoteManager.shared.connect(loc, secret: nil, in: w.activePane) { err in
                    if let err { w.activePane.showError(err, "Couldn't connect to \(loc.displayName)") }
                }
            }
        case .connect: ConnectWindow.show(pane: w.activePane)
        case .service(let s):
            ConnectWindow.show(prefill: RemoteLocation(name: s.name, kind: NetworkBrowser.kind(for: s.type), host: s.host), pane: w.activePane)
        case .entry, .volume, .cloud:
            guard let u = n.folderURL else { return }
            if cmd { w.openInNewTab(u) } else { w.activePane.navigate(to: u); w.activePane.focus() }
        case .newCategory: beginEditing(n, text: "")
        case .placeholder: break
        case .card(let c): PhotoDeskWindow.show(source: c)
        case .tool(.photoDesk): PhotoDeskWindow.show()
        case .tool(.globe): PhotoGlobeWindow.show(folder: nil)
        case .tool(.macCare): MacCareWindow.show()
        case .tool(.rewind): RewindWindow.show()
        }
    }

    func menu(forRow row: Int) -> NSMenu? {
        guard row >= 0, let n = outline.item(atRow: row) as? SidebarNode else { return nil }
        let m = NSMenu()
        func add(_ title: String, _ run: @escaping () -> Void) { m.addItem(ClosureMenuItem(title: title, run: run)) }
        switch n.kind {
        case .entry(_, let e) where e.workspace != nil:
            if let ws = WorkspaceStore.shared.workspace(e.workspace) {
                add("Open Here") { [weak self] in self?.window?.open(ws, newWindow: false) }
                add("Open in New Window") { [weak self] in self?.window?.open(ws, newWindow: true) }
                m.addItem(.separator())
            }
            add("Remove") { SidebarStore.shared.update { $0.removeEntry(e.id) } }
        case .entry(_, let e):
            add("Open in New Tab") { [weak self] in self?.window?.openInNewTab(e.url) }
            add("Open in New Pane") { [weak self] in
                guard let w = self?.window else { return }
                w.activeTab.addPane(after: w.activePane, at: e.url)
            }
            if !e.isRemote { add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([e.url]) } }
            if TrashCan.isTrash(e.url.path) {
                m.addItem(.separator())
                add("Empty Trash…") { [weak self] in TrashEmptier.shared.confirm(in: self?.view.window) }
                m.addItem(.separator())
            }
            add("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(PathInput.display(e.url), forType: .string) }
            m.addItem(.separator())
            add("Remove") { SidebarStore.shared.update { $0.removeEntry(e.id) } }
        case .category(let c):
            add("Rename…") { [weak self] in self?.beginEditing(n, text: c.name) }
            add("Move Up") { SidebarStore.shared.update { $0.moveCategory(c.id, by: -1) } }
            add("Move Down") { SidebarStore.shared.update { $0.moveCategory(c.id, by: 1) } }
            m.addItem(.separator())
            add("Remove Category…") { [weak self] in self?.confirmRemove(c) }
        case .volume(let v):
            add("Open in New Tab") { [weak self] in self?.window?.openInNewTab(v.url) }
            if !v.isRoot { m.addItem(.separator()); m.addItem(DriveColors.menu(for: v.url)) }
            if v.ejectable {
                m.addItem(.separator())
                add("Eject “\(v.name)”") { [weak self] in self?.eject(v) }
            }
        case .cloud(let c):
            add("Open in New Tab") { [weak self] in self?.window?.openInNewTab(c.url) }
            add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        case .remote(let loc):
            add("Open in New Tab") { [weak self] in self?.window?.openInNewTab(loc.rootURL) }
            add("Edit…") { [weak self] in ConnectWindow.show(prefill: loc, pane: self?.window?.activePane) }
            add("Copy Address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(loc.rootURL.absoluteString, forType: .string) }
            m.addItem(.separator())
            add(loc.saved ? "Forget “\(loc.displayName)”…" : "Disconnect") { [weak self] in self?.confirmForget(loc) }
        case .service(let s):
            add("Connect…") { [weak self] in
                ConnectWindow.show(prefill: RemoteLocation(name: s.name, kind: NetworkBrowser.kind(for: s.type), host: s.host), pane: self?.window?.activePane)
            }
        case .card(let c):
            add("Open in Photo Desk") { PhotoDeskWindow.show(source: c) }
            add("Open in New Tab") { [weak self] in self?.window?.openInNewTab(c.root) }
            add("Show on Globe") { PhotoGlobeWindow.show(folder: c.root) }
            m.addItem(.separator())
            add("Eject “\(c.name)”") {
                DispatchQueue.global().async {
                    do { try NSWorkspace.shared.unmountAndEjectDevice(at: c.root) }
                    catch { DispatchQueue.main.async { ToastCenter.shared.show(error.localizedDescription, style: .attention) } }
                }
            }
        case .tool(.globe):
            add("Pictures Folder") { PhotoGlobeWindow.show(folder: nil) }
            add("Current Folder") { [weak self] in PhotoGlobeWindow.show(folder: self?.window?.activePane.currentURL) }
        case .tool: return nil
        default: return nil
        }
        return m
    }

    private func confirmRemove(_ c: SidebarCategory) {
        let a = NSAlert()
        a.messageText = "Remove the “\(c.name)” category?"
        a.informativeText = "Its folders are removed from the sidebar. The folders themselves aren't touched."
        a.addButton(withTitle: "Remove").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        guard let w = outline.window else { return }
        a.beginSheetModal(for: w) { if $0 == .alertFirstButtonReturn { SidebarStore.shared.update { $0.removeCategory(c.id) } } }
    }

    private func confirmForget(_ loc: RemoteLocation) {
        guard loc.saved else { RemoteManager.shared.forget(loc); return }
        let a = NSAlert()
        a.messageText = "Forget “\(loc.displayName)”?"
        a.informativeText = "Orbit removes the saved location and its password from your Keychain. Files on the server aren't touched."
        a.addButton(withTitle: "Forget").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        guard let w = outline.window else { return }
        a.beginSheetModal(for: w) { if $0 == .alertFirstButtonReturn { RemoteManager.shared.forget(loc) } }
    }

    private func eject(_ v: VolumeInfo) {
        DispatchQueue.global().async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: v.url)
                DispatchQueue.main.async { ToastCenter.shared.show("Ejected “\(v.name)”", style: .success, symbol: "eject.fill") }
            } catch {
                DispatchQueue.main.async {
                    let a = NSAlert(error: error)
                    a.messageText = "“\(v.name)” couldn't be ejected"
                    a.runModal()
                }
            }
        }
    }

    // MARK: Naming categories

    private func beginEditing(_ n: SidebarNode, text: String) {
        let row = outline.row(forItem: n)
        guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell else { return }
        let f = cell.label
        f.stringValue = text
        f.placeholderString = "New Category"
        f.isEditable = true
        f.isSelectable = true
        f.drawsBackground = true
        f.backgroundColor = Theme.current.foreground.withAlphaComponent(0.08)
        f.textColor = Theme.current.text
        f.focusRingType = .none
        f.delegate = self
        editing = (n, f)
        cell.needsLayout = true
        outline.window?.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { endEditing(commit: false); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) { endEditing(commit: true); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { endEditing(commit: false) }

    private func endEditing(commit: Bool) {
        guard let (n, f) = editing else { return }
        let name = f.stringValue.trimmingCharacters(in: .whitespaces)
        if commit {
            do {
                switch n.kind {
                case .newCategory: try SidebarStore.shared.update { try $0.addCategory(name) }
                case .category(let c): try SidebarStore.shared.update { try $0.renameCategory(c.id, to: name) }
                default: break
                }
            } catch let e as SidebarConfig.EditError {
                // Keep the field open so the name can be changed.
                NSSound.beep()
                f.toolTip = e == .duplicateName ? "Another category already has that name." : "A category needs a name."
                return
            } catch {}
        }
        editing = nil
        f.delegate = nil
        rebuild()
        window?.activePane.focus()
    }

    // MARK: Dragging

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? SidebarNode else { return nil }
        let pi = NSPasteboardItem()
        switch n.kind {
        case .entry(_, let e):
            pi.setString(e.id.uuidString, forType: entryType)
            if !e.isRemote, e.workspace == nil { pi.setString(e.url.absoluteString, forType: .fileURL) }
        case .category(let c):
            pi.setString(c.id.uuidString, forType: categoryType)
        case .volume(let v):
            pi.setString(v.url.absoluteString, forType: .fileURL)
        case .cloud(let c):
            pi.setString(c.url.absoluteString, forType: .fileURL)
        default: return nil
        }
        return pi
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let pb = info.draggingPasteboard
        let n = item as? SidebarNode
        let cfg = SidebarStore.shared.config

        // Reordering a category heading: only between categories at the top level.
        if pb.availableType(from: [categoryType]) != nil {
            guard n == nil, index >= 0, index <= cfg.categories.count else {
                outlineView.setDropItem(nil, dropChildIndex: min(cfg.categories.count, roots.firstIndex { if case .newCategory = $0.kind { true } else { false } } ?? 0))
                return .move
            }
            return .move
        }

        // Moving a sidebar folder: between folders of a category.
        if pb.availableType(from: [entryType]) != nil {
            return retargetIntoCategory(n, index) ? .move : []
        }

        // Files: onto a folder or drive moves/copies them there; between folders adds folders.
        if let n, index == NSOutlineViewDropOnItemIndex, let u = n.folderURL {
            spring.hover(u) { [weak self] url in self?.window?.activePane.navigate(to: url) }
            return Transfers.validate(info, onto: u)
        }
        spring.cancel()
        let folders = Transfers.fileURLs(info).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true } + remoteFolders(info)
        guard !folders.isEmpty, retargetIntoCategory(n, index) else { return [] }
        return .link
    }

    /// Server folders dragged from a remote pane.
    private func remoteFolders(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .orbitRemoteFolder) }.compactMap(URL.init(string:))
    }

    /// Points a drop at a slot between a category's folders. False if there's no sensible slot.
    private func retargetIntoCategory(_ n: SidebarNode?, _ index: Int) -> Bool {
        guard let n else { return false }
        switch n.kind {
        case .category(let c):
            if index == NSOutlineViewDropOnItemIndex { outline.setDropItem(n, dropChildIndex: c.entries.count) }
            return true
        case .entry(let cid, let e):
            guard let parent = roots.first(where: { if case .category(let c) = $0.kind { c.id == cid } else { false } }),
                  case .category(let c) = parent.kind, let i = c.entries.firstIndex(where: { $0.id == e.id }) else { return false }
            outline.setDropItem(parent, dropChildIndex: i)
            return true
        case .placeholder(let cid):
            guard let parent = roots.first(where: { if case .category(let c) = $0.kind { c.id == cid } else { false } }) else { return false }
            outline.setDropItem(parent, dropChildIndex: 0)
            return true
        default: return false
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        spring.cancel()
        let pb = info.draggingPasteboard
        let n = item as? SidebarNode
        if let s = pb.string(forType: categoryType), let id = UUID(uuidString: s) {
            SidebarStore.shared.update { $0.moveCategory(id, to: index) }
            return true
        }
        if let s = pb.string(forType: entryType), let id = UUID(uuidString: s), case .category(let c)? = n?.kind {
            SidebarStore.shared.update { $0.moveEntry(id, toCategory: c.id, at: index) }
            return true
        }
        if let n, index == NSOutlineViewDropOnItemIndex, let u = n.folderURL {
            return Transfers.performDrop(info, onto: u, window: outlineView.window)
        }
        if case .category(let c)? = n?.kind {
            let folders = Transfers.fileURLs(info).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            // Server folders are kept by address (sftp://host/path) and open through Remote.
            let paths = folders.map(\.path) + remoteFolders(info).map(\.absoluteString)
            SidebarStore.shared.update { $0.addEntries(paths, to: c.id, at: index) }
            return true
        }
        return false
    }
}

// MARK: - Views

/// A selected row drawn as a tab: rounded on the left, running out to `r.maxX` (the sheet's edge), where concave
/// corners join it to the sheet. In a flipped view.
func sheetTab(_ r: NSRect, radius rad: CGFloat) -> NSBezierPath {
    let c = Theme.s(8), w = r.maxX
    let p = NSBezierPath()
    p.move(to: NSPoint(x: r.minX + rad, y: r.minY))
    p.line(to: NSPoint(x: w - c, y: r.minY))
    p.curve(to: NSPoint(x: w, y: r.minY - c), controlPoint1: NSPoint(x: w, y: r.minY), controlPoint2: NSPoint(x: w, y: r.minY))
    p.line(to: NSPoint(x: w, y: r.maxY + c))
    p.curve(to: NSPoint(x: w - c, y: r.maxY), controlPoint1: NSPoint(x: w, y: r.maxY), controlPoint2: NSPoint(x: w, y: r.maxY))
    p.line(to: NSPoint(x: r.minX + rad, y: r.maxY))
    p.appendArc(from: NSPoint(x: r.minX, y: r.maxY), to: NSPoint(x: r.minX, y: r.minY), radius: rad)
    p.appendArc(from: NSPoint(x: r.minX, y: r.minY), to: NSPoint(x: r.minX + rad, y: r.minY), radius: rad)
    p.close()
    return p
}

/// Holds the sidebar's list and, under it, the Dropzone. It draws the current row as a tab: the sheet's color, run
/// to the sidebar's edge, where curved corners join it to the sheet so the two read as one surface.
final class SidebarHost: NSView {
    weak var scroll: NSScrollView? { didSet { for h in [up, down] { addSubview(h); h.onClick = { [weak self, h] in self?.scroll?.page(down: h.down) } } } }
    weak var dropzone: DropzoneView?
    private let up = ScrollHint(down: false), down = ScrollHint(down: true)
    override var isFlipped: Bool { true }

    /// Shows a chevron where rows run past the edge, and fades the rows there.
    func updateHints() {
        guard let scroll, let doc = scroll.documentView else { return }
        let clip = scroll.contentView
        let above = clip.bounds.minY > 1, below = clip.bounds.maxY < doc.frame.height - 1
        up.show(above)
        down.show(below)
        clip.fadeEdges(top: above ? Theme.s(22) : 0, bottom: below ? Theme.s(22) : 0, gap: Theme.s(30))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let scroll, let outline = scroll.documentView as? NSOutlineView else { return }
        var row: NSRect?
        outline.enumerateAvailableRowViews { rv, _ in
            if let c = rv.view(atColumn: 0) as? SidebarCell, c.current { row = c.convert(c.bounds, to: self) }
        }
        guard let cell = row else { return }
        let r = NSRect(x: cell.minX + 8, y: cell.minY + 1, width: bounds.maxX - cell.minX - 8, height: cell.height - 2)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: scroll.frame).addClip()
        Theme.current.sheet.setFill()
        sheetTab(r, radius: Theme.current.rowRadius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    /// "New Category" only shows while the pointer is over a sidebar, like Finder's section controls.
    static var pointerInside = false
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { showNewCategory(true) }
    override func mouseExited(with event: NSEvent) { showNewCategory(false) }
    private func showNewCategory(_ on: Bool) {
        SidebarHost.pointerInside = on
        guard let outline = scroll?.documentView as? NSOutlineView else { return }
        for row in 0..<outline.numberOfRows {
            guard let n = outline.item(atRow: row) as? SidebarNode, case .newCategory = n.kind,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) else { continue }
            // Typing a name keeps it visible, wherever the pointer goes.
            if !on, let editor = window?.firstResponder as? NSView, editor.isDescendant(of: cell) { continue }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; cell.animator().alphaValue = on ? 1 : 0 }
        }
    }
    override func layout() {
        super.layout()
        let show = Settings.shared.showDropzone
        let dh = show ? dropzone?.preferredHeight ?? 0 : 0
        dropzone?.isHidden = !show
        dropzone?.frame = NSRect(x: 10, y: bounds.height - dh - 10, width: bounds.width - 20, height: dh)
        scroll?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - (show ? dh + 16 : 0))
        let s = Theme.s(26), f = scroll?.frame ?? bounds
        up.frame = NSRect(x: (bounds.width - s) / 2, y: f.minY + Theme.s(2), width: s, height: s)
        down.frame = NSRect(x: (bounds.width - s) / 2, y: f.maxY - s - Theme.s(4), width: s, height: s)
        updateHints()
    }
}

final class SidebarOutlineView: NSOutlineView {
    weak var controller: SidebarController?
    var onDragExit: (() -> Void)?

    // No disclosure triangles: click a heading to fold it.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var f = super.frameOfCell(atColumn: column, row: row)
        f.origin.x = 0
        f.size.width = bounds.width
        return f
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.menu(forRow: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragExit?()
    }
}

final class SidebarRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        gradientFill(bounds.insetBy(dx: 8, dy: 1), radius: Theme.current.rowRadius, alpha: 0.4)
    }
}

final class SidebarCell: NSTableCellView {
    let icon = NSImageView()
    let label = makeLabel()
    private let detail = makeLabel(size: 10, color: Theme.current.faintText)
    private var bar: (used: Double, show: Bool) = (0, false)
    /// How full this row's drive is; nil on other rows. Its figure opens Mac Care.
    private var space: DiskSpace.Level?
    private var kindIsHeader = false
    private var isNewCategory = false
    private var driveColor: NSColor?
    private var glow: CGFloat = 0
    private lazy var tween = Tween { [weak self] v in self?.glow = v; self?.needsDisplay = true }
    private var area: NSTrackingArea?
    var current = false { didSet { needsDisplay = true; enclosingScrollView?.superview?.needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.lineBreakMode = .byTruncatingMiddle
        detail.alignment = .right
        detail.lineBreakMode = .byTruncatingHead
        addSubview(icon)
        addSubview(label)
        addSubview(detail)
        textField = label
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var orbitIcons: Bool { Settings.shared.iconStyle == .orbit }

    private static func palette(_ c: NSColor) -> OrbitIcons.Palette {
        let s = c.usingColorSpace(.sRGB) ?? c
        let r = s.redComponent, g = s.greenComponent, b = s.blueComponent
        return OrbitIcons.Palette((min(1, r + 0.12), min(1, g + 0.12), min(1, b + 0.12)), (r * 0.78, g * 0.78, b * 0.78))
    }

    func configure(_ n: SidebarNode, current: Bool) {
        self.current = current
        detail.stringValue = ""
        detail.font = Theme.font(10)
        detail.textColor = Theme.current.faintText
        bar = (0, false)
        space = nil
        alphaValue = 1
        driveColor = nil
        switch n.kind {
        case .category(let c):
            kindIsHeader = true
            label.stringValue = c.name
        case .section(let s):
            kindIsHeader = true
            label.stringValue = s.title
        case .entry(_, let e) where e.workspace != nil:
            let ws = WorkspaceStore.shared.workspace(e.workspace)
            label.stringValue = ws?.name ?? "Missing workspace"
            icon.image = OrbitIcons.chip(symbol: "square.stack.3d.up.fill")
            alphaValue = ws == nil ? 0.4 : 1
            toolTip = ws.map { "Workspace · \($0.window.tabs.count) tabs" }
        case .entry(_, let e) where e.isRemote:
            let loc = RemoteManager.shared.location(for: e.url)
            label.stringValue = e.url.path.isEmpty || e.url.path == "/" ? (loc?.displayName ?? e.url.host ?? e.path) : e.url.lastPathComponent
            icon.image = OrbitIcons.chip(symbol: "folder.fill", palette: Self.palette(loc.flatMap { NSColor(hex: $0.color) } ?? Theme.current.accent))
            alphaValue = loc == nil ? 0.4 : 1
            toolTip = e.path
        case .entry(_, let e):
            let exists = FileManager.default.fileExists(atPath: e.path)
            label.stringValue = e.path == "/" ? "This Mac" : FileManager.default.displayName(atPath: e.path)
            if e.path.hasSuffix("/.Trash") { label.stringValue = "Trash" }
            icon.image = orbitIcons ? OrbitIcons.chip(for: e.path) : (exists ? Icons.icon(forPath: e.path) : NSWorkspace.shared.icon(for: .folder))
            alphaValue = exists ? 1 : 0.4
            let shown = (e.path as NSString).abbreviatingWithTildeInPath
            toolTip = exists ? shown : "\(shown) — not found"
        case .placeholder:
            label.stringValue = "Drop folders here"
            label.textColor = Theme.current.faintText
            label.font = Theme.font(12)
            icon.image = nil
        case .newCategory:
            isNewCategory = true
            alphaValue = SidebarHost.pointerInside ? 1 : 0
            label.stringValue = ""
            label.placeholderAttributedString = NSAttributedString(string: "New Category",
                attributes: [.foregroundColor: Theme.current.faintText, .font: Theme.font(12)])
            icon.image = NSImage.symbol("plus", 10, .medium)?.tinted(Theme.current.faintText)
        case .connect:
            label.stringValue = "Connect to Server…"
            icon.image = OrbitIcons.chip(symbol: "plus.circle")
            toolTip = "SFTP, FTP, FTPS, WebDAV or SMB (⇧⌘K)"
        case .volume(let v):
            label.stringValue = v.name
            label.lineBreakMode = .byTruncatingTail
            icon.image = orbitIcons ? OrbitIcons.chip(for: v.url.path, isVolume: true, external: v.ejectable) : Icons.icon(forPath: v.url.path)
            driveColor = v.isRoot ? nil : DriveColors.color(for: v.url)
            if let c = driveColor, orbitIcons { icon.image = OrbitIcons.chip(symbol: v.ejectable ? "externaldrive.fill" : "internaldrive.fill", palette: Self.palette(c)) }
            toolTip = v.url.path
            if let t = v.total, let a = v.available, t > 0, Settings.shared.volumeSpace != .off {
                let units = Settings.shared.sizeUnits
                let level = DiskSpace.level(free: a, total: t, system: v.isRoot)
                let pct = DiskSpace.percentFree(free: a, total: t) + " free"
                space = level
                detail.textColor = level == .critical ? Theme.current.destructive : level == .low ? NSColor.systemOrange : Theme.current.faintText
                if level != .fine { detail.font = Theme.font(10, .medium) }
                let advice = switch level {
                case .critical: "Nearly full: macOS can't update and slows down like this. Click \(pct) to clear caches and leftovers."
                case .low: "Getting full: macOS wants room to update and stay quick. Click \(pct) to clear caches and leftovers."
                case .fine: "Click \(pct) to see what's using the space."
                }
                toolTip = "\(v.url.path)\n\(SizeFormat.string(a, units: units)) free of \(SizeFormat.string(t, units: units))\n\(advice)"
                if Settings.shared.volumeSpace == .usageBar {
                    bar = (Double(t - a) / Double(t), true)
                    detail.stringValue = pct + " · " + SizeFormat.string(a, units: units, compact: true)
                } else {
                    detail.stringValue = pct
                }
            }
        case .cloud(let c):
            label.stringValue = c.name
            icon.image = OrbitIcons.chip(symbol: c.symbol)
            toolTip = c.url.path
        case .remote(let loc):
            label.stringValue = loc.displayName
            let symbol = loc.kind == .smb ? "externaldrive.connected.to.line.below.fill" : loc.kind == .webdav ? "globe" : "server.rack"
            driveColor = NSColor(hex: loc.color)
            icon.image = OrbitIcons.chip(symbol: symbol, palette: Self.palette(driveColor ?? Theme.current.accent))
            detail.stringValue = loc.kind.rawValue.uppercased()
            if !RemoteManager.shared.isConnected(loc) { detail.textColor = Theme.current.faintText }
            toolTip = loc.rootURL.absoluteString + (loc.saved ? "" : " — this session only")
        case .service(let s):
            label.stringValue = s.name
            let kind = NetworkBrowser.kind(for: s.type)
            icon.image = OrbitIcons.chip(symbol: kind == .smb ? "desktopcomputer" : "network")
            detail.stringValue = kind.rawValue.uppercased()
            toolTip = "\(s.host) — click to connect"
        case .card(let c):
            label.stringValue = c.name
            icon.image = OrbitIcons.chip(symbol: c.symbol)
            detail.stringValue = "Card"
            toolTip = "\(c.root.path) — click to cull and import"
        case .tool(let tool):
            switch tool {
            case .photoDesk:
                label.stringValue = "Photo Desk"
                icon.image = OrbitIcons.chip(symbol: "photo.stack.fill")
                toolTip = "Cull and import from cards, cameras and folders"
            case .globe:
                label.stringValue = "Photo Globe"
                icon.image = OrbitIcons.chip(symbol: "globe.europe.africa.fill")
                toolTip = "Your photos on a 3D globe, by where they were taken"
            case .rewind:
                label.stringValue = "Rewind"
                icon.image = OrbitIcons.chip(symbol: "clock.arrow.circlepath")
                toolTip = "What you worked on, day by day: sessions, files, and plain questions"
            case .macCare:
                label.stringValue = "Mac Care"
                icon.image = OrbitIcons.chip(symbol: "stethoscope")
                toolTip = "Clean, uninstall, disk space and system health (Mole)"
            }
        }
        if kindIsHeader {
            label.font = Theme.font(11.5, .medium)
            label.textColor = Theme.current.faintText
            icon.image = nil
        } else if case .placeholder = n.kind {
        } else {
            label.font = Theme.font(13)
            label.textColor = Theme.current.text
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let lh = ceil((label.font ?? Theme.font(13)).boundingRectForFont.height) + (label.isEditable ? 3 : 0)
        if kindIsHeader {
            icon.frame = .zero
            label.frame = NSRect(x: Theme.s(14), y: h - lh - Theme.s(5), width: bounds.width - Theme.s(24), height: lh)
            return
        }
        let barH: CGFloat = bar.show ? Theme.s(12) : 0
        let rowMid = (h - barH) / 2
        let iconSize = Theme.s(18)
        let x = Theme.s(12) + iconSize + Theme.s(7)
        icon.frame = NSRect(x: Theme.s(12), y: rowMid - iconSize / 2, width: iconSize, height: iconSize)
        let dw = detail.stringValue.isEmpty || bar.show ? 0 : min(Theme.s(84), ceil(detail.intrinsicContentSize.width) + 6)
        label.frame = NSRect(x: x, y: rowMid - lh / 2, width: max(20, bounds.width - x - 10 - dw), height: lh)
        let dh = ceil(detail.font!.boundingRectForFont.height)
        detail.frame = bar.show ? NSRect(x: x, y: h - dh - Theme.s(3), width: bounds.width - x - 12, height: dh)
                                : NSRect(x: bounds.width - 10 - dw, y: rowMid - dh / 2, width: dw, height: dh)
        if bar.show { detail.alignment = .left }
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let r = bounds.insetBy(dx: 8, dy: 1)
        // The current row is drawn by the host, as a tab into the sheet beside the sidebar.
        if !current, glow > 0.01, !kindIsHeader, !isNewCategory {
            roundedFill(r, t.hover.withAlphaComponent(t.hover.alphaComponent * glow), t.rowRadius)
        }
        if let c = driveColor {
            let d = Theme.s(6)
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: Theme.s(14) + Theme.s(16) - d / 2, y: (bounds.height - (bar.show ? Theme.s(12) : 0)) / 2 + Theme.s(8) - d / 2, width: d, height: d)).fill()
        }
        if bar.show {
            // Used space as an orbit line under the figure, in the warning's color once the drive is getting full.
            let x = detail.frame.minX
            let color = space == .critical ? t.destructive : space == .low ? NSColor.systemOrange : t.dimText
            OrbitLine.draw(NSRect(x: x, y: bounds.height - Theme.s(9), width: bounds.width - x - 14, height: 8), value: bar.used, color: color)
        }
    }

    /// The drive's space figure, which opens Mac Care rather than the drive.
    func spaceFigureHit(_ p: NSPoint) -> Bool { space != nil && !detail.stringValue.isEmpty && detail.frame.insetBy(dx: -4, dy: -4).contains(p) }

    override func resetCursorRects() {
        if space != nil, !detail.stringValue.isEmpty { addCursorRect(detail.frame, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) {
        guard !kindIsHeader, !isNewCategory else { return }
        tween.animate(to: 1, speed: 0.4)
        Haptics.shared.hover(self)
    }
    override func mouseExited(with event: NSEvent) { tween.animate(to: 0, speed: 0.18) }
}

// MARK: - Dropzone

/// A shelf at the bottom of the sidebar: drop files to hold them, then drag them all out at once.
/// It empties itself when its items are dragged somewhere.
final class DropzoneView: NSView, NSDraggingSource {
    weak var controller: BrowserWindowController?
    private(set) var items: [URL] = [] { didSet { needsDisplay = true; toolTip = items.isEmpty ? nil : items.map(\.path).joined(separator: "\n") } }
    private var dragging = false { didSet { needsDisplay = true; if items.isEmpty, dragging != oldValue { superview?.needsLayout = true } } }
    private var hovering = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?
    private var downAt: NSPoint?

    /// A slim line until files are dragged onto it, then a full drop target.
    var preferredHeight: CGFloat { Theme.st(items.isEmpty ? (dragging ? 52 : 28) : 58) }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    private var clearRect: NSRect { NSRect(x: bounds.width - Theme.s(24), y: Theme.s(6), width: Theme.s(18), height: Theme.s(18)) }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let r = bounds.insetBy(dx: 1, dy: 1)
        let radius = t.radius + 2
        if items.isEmpty {
            if dragging {
                let p = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
                p.setLineDash([5, 4], count: 2, phase: 0)
                p.lineWidth = 1.2
                t.accent.withAlphaComponent(0.9).setStroke()
                p.stroke()
                gradientFill(r, radius: radius, alpha: 0.22)
            } else {
                roundedFill(r, t.foreground.withAlphaComponent(hovering ? 0.07 : 0.035), radius)
            }
            let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(11.5, .medium), .foregroundColor: dragging ? t.text : t.dimText]
            let s = "Dropzone" as NSString
            let sz = s.size(withAttributes: attrs)
            let img = NSImage.symbol("tray.and.arrow.down.fill", 12, .medium)?.tinted(dragging ? t.accent : t.dimText)
            let iw = img?.size.width ?? 0
            let x = (bounds.width - sz.width - iw - 6) / 2
            img?.draw(in: NSRect(x: x, y: (bounds.height - (img?.size.height ?? 0)) / 2, width: iw, height: img?.size.height ?? 0),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            s.draw(at: NSPoint(x: x + iw + 6, y: (bounds.height - sz.height) / 2), withAttributes: attrs)
            return
        }
        roundedFill(r, t.foreground.withAlphaComponent(hovering ? 0.1 : 0.06), radius)
        gradientStroke(r, radius: radius, width: dragging ? 2 : 1.2, alpha: dragging ? 1 : 0.7)
        // A little fanned stack of the first few icons.
        let size = Theme.s(30)
        for (i, u) in items.prefix(3).enumerated().reversed() {
            let img = NSWorkspace.shared.icon(forFile: u.path)
            let x = Theme.s(10) + CGFloat(i) * Theme.s(9)
            img.draw(in: NSRect(x: x, y: (bounds.height - size) / 2 - CGFloat(i), width: size, height: size),
                     from: .zero, operation: .sourceOver, fraction: 1 - CGFloat(i) * 0.15, respectFlipped: true, hints: nil)
        }
        let textX = Theme.s(10) + size + CGFloat(min(3, items.count) - 1) * Theme.s(9) + Theme.s(10)
        let title = items.count == 1 ? items[0].lastPathComponent : "\(items.count) items"
        let a1: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .semibold), .foregroundColor: t.text]
        let a2: [NSAttributedString.Key: Any] = [.font: Theme.font(10.5), .foregroundColor: t.dimText]
        let w = bounds.width - textX - Theme.s(28)
        let h1 = ceil(Theme.font(12, .semibold).boundingRectForFont.height)
        let h2 = ceil(Theme.font(10.5).boundingRectForFont.height)
        let top = (bounds.height - h1 - h2) / 2
        NSAttributedString(string: title, attributes: a1).draw(with: NSRect(x: textX, y: top, width: w, height: h1), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        NSAttributedString(string: "Drag out to move or copy", attributes: a2).draw(with: NSRect(x: textX, y: top + h1, width: w, height: h2), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        if hovering, let x = NSImage.symbol("xmark.circle.fill", 12, .medium)?.tinted(t.dimText) {
            x.draw(in: clearRect.insetBy(dx: (clearRect.width - x.size.width) / 2, dy: (clearRect.height - x.size.height) / 2),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func setItems(_ urls: [URL]) {
        let before = items.isEmpty
        items = urls
        if before != items.isEmpty { superview?.needsLayout = true }
    }

    // Dropping in
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource as? DropzoneView !== self, !Transfers.fileURLs(sender).filter(\.isFileURL).isEmpty else { return [] }
        dragging = true
        Haptics.shared.hover(self)
        return .link
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragging ? .link : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { dragging = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dragging = false
        let urls = Transfers.fileURLs(sender).filter(\.isFileURL)
        guard !urls.isEmpty else { return false }
        setItems(urls)
        Haptics.shared.snap()
        Anim.pulse(self)
        return true
    }

    // Dragging out
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !items.isEmpty, clearRect.contains(p) { setItems([]); return }
        downAt = p
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downAt, !items.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
        downAt = nil
        let drags = items.enumerated().map { i, u -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: u as NSURL)
            d.setDraggingFrame(NSRect(x: p.x - 16 + CGFloat(i) * 4, y: p.y - 16 - CGFloat(i) * 4, width: 32, height: 32),
                               contents: NSWorkspace.shared.icon(forFile: u.path))
            return d
        }
        beginDraggingSession(with: drags, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        downAt = nil
        if event.clickCount == 2, let pane = controller?.activePane, let first = items.first {
            pane.navigate(to: first.deletingLastPathComponent(), select: items)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .generic, .link] : [.copy, .move, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Emptied once its items land somewhere; items that moved no longer exist here anyway.
        if !operation.isEmpty { setItems([]) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; if !items.isEmpty { Haptics.shared.hover(self) } }
    override func mouseExited(with event: NSEvent) { hovering = false }
}
