import AppKit
import OrbitCore

private let nameCellID = NSUserInterfaceItemIdentifier("name-cell")
private let textCellID = NSUserInterfaceItemIdentifier("text-cell")

/// List view: an outline with columns, where folders open in place.
final class FileListController: NSObject, FileView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    unowned let pane: PaneController
    let outline = FileOutlineView()
    let scroll = SwipeScrollView()
    private let header: FileHeaderView
    private var hiddenForRoom: [ColumnID] = []
    private var dateLevels: [ColumnID: Int] = [:]
    private var compactSizes = false
    private var octalPermissions = false
    private var fitting = false
    private var restoringExpansion = false
    private var dates = Settings.shared.dateDisplay
    private var units = Settings.shared.sizeUnits
    private let spring = SpringLoader()

    var scrollView: NSScrollView { scroll }
    var focusView: NSView { outline }

    init(pane: PaneController) {
        self.pane = pane
        header = FileHeaderView(frame: NSRect(x: 0, y: 0, width: 400, height: 26))
        super.init()
        header.controller = self
        outline.pane = pane
        outline.dataSource = self
        outline.delegate = self
        outline.headerView = header
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.intercellSpacing = .zero
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.allowsColumnReordering = true
        outline.allowsColumnResizing = true
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.autoresizesOutlineColumn = false
        outline.indentationPerLevel = 16
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        outline.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        outline.draggingDestinationFeedbackStyle = .regular
        outline.onDragExit = { [weak self] in self?.spring.cancel() }
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let rail = scroll.orbitScroller()
        rail.index = { [weak self] in self?.railLabel() }
        rail.marks = { [weak self] in self?.selectionMarks() ?? [] }
        scroll.autohidesScrollers = true
        scroll.pane = pane
        scroll.contentView.postsFrameChangedNotifications = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        buildColumns()
    }

    // MARK: Columns

    private func buildColumns() {
        for c in outline.tableColumns { outline.removeTableColumn(c) }
        var layouts = pane.state.columns
        if let i = layouts.firstIndex(where: { $0.id == .name }), i != 0 { layouts.insert(layouts.remove(at: i), at: 0) }
        for l in layouts {
            let col = NSTableColumn(identifier: .init(l.id.rawValue))
            col.headerCell = FileHeaderCell(textCell: l.id.title)
            col.title = l.id.title
            col.minWidth = l.id.minWidth
            // Name takes whatever the window gives, so a wide window has no dead strip after the last column.
            col.maxWidth = l.id == .name ? 100_000 : 2000
            col.width = l.width
            col.resizingMask = .userResizingMask
            col.isHidden = !l.visible
            outline.addTableColumn(col)
            if l.id == .name { outline.outlineTableColumn = col }
        }
        updateSortIndicator()
    }

    func column(_ id: ColumnID) -> NSTableColumn? { outline.tableColumn(withIdentifier: .init(id.rawValue)) }

    func updateSortIndicator() {
        for c in outline.tableColumns {
            let cell = c.headerCell as? FileHeaderCell
            let id = ColumnID(rawValue: c.identifier.rawValue)
            cell?.sortAscending = id?.sortKey == pane.state.sort.key ? pane.state.sort.ascending : nil
            cell?.leadingInset = id == .name ? 8 + 16 + Theme.s(CGFloat(pane.state.listIconSize.icon)) + 6 : 8
        }
        header.needsDisplay = true
    }

    /// Fits columns to the pane: shrink toward their minimum first (dates and sizes then use shorter
    /// forms), then close columns from the right, the sorted one last. Name takes what's left.
    func fitColumns() {
        let avail = scroll.contentView.bounds.width
        guard avail > 10 else { return }
        let st = pane.state
        let nameMin: CGFloat = Theme.s(160)
        // Containing Folder only makes sense for search results.
        let wanted = st.columns.filter { $0.visible && $0.id != .name && ($0.id != .containingFolder || pane.isSearching) }
        let order = outline.tableColumns.compactMap { ColumnID(rawValue: $0.identifier.rawValue) }
        var shown = order.filter { id in wanted.contains { $0.id == id } }
        let k = scale
        let userWidth = { (id: ColumnID) -> CGFloat in CGFloat(st.columns.first { $0.id == id }?.width ?? id.defaultWidth) * k }
        if st.autoCloseColumns {
            let sortCol = shown.first { $0.sortKey == st.sort.key }
            while !shown.isEmpty, nameMin + shown.reduce(0, { $0 + CGFloat($1.minWidth) * k }) > avail {
                if let i = shown.lastIndex(where: { $0 != sortCol }) { shown.remove(at: i) } else { shown.removeLast() }
            }
        }
        var widths = shown.map(userWidth)
        let natural = nameMin + widths.reduce(0, +)
        if natural > avail {
            let slack = shown.map { max(0, userWidth($0) - CGFloat($0.minWidth) * k) }
            let total = slack.reduce(0, +)
            let f = total > 0 ? min(1, (natural - avail) / total) : 0
            for i in widths.indices { widths[i] = userWidth(shown[i]) - slack[i] * f }
        }
        fitting = true
        for c in outline.tableColumns {
            guard let id = ColumnID(rawValue: c.identifier.rawValue), id != .name else { continue }
            if let i = shown.firstIndex(of: id) { c.isHidden = false; c.width = widths[i] } else { c.isHidden = true }
        }
        column(.name)?.isHidden = false
        column(.name)?.minWidth = nameMin
        column(.name)?.width = max(nameMin, avail - widths.reduce(0, +))
        fitting = false
        hiddenForRoom = wanted.map(\.id).filter { !shown.contains($0) }
        header.hiddenColumns = hiddenForRoom.map(\.title)
        updateShortForms()
    }

    /// Widths are stored at scale 1 and drawn bigger or smaller with the window.
    private var scale: CGFloat { UIScale.last * (1 + (UIScale.textFactor - 1) * 0.8) }

    /// Dates, sizes and permissions in shorter forms when their column is narrow.
    private func updateShortForms() {
        var width: [ColumnID: CGFloat] = [:]
        for c in outline.tableColumns where !c.isHidden { if let id = ColumnID(rawValue: c.identifier.rawValue) { width[id] = c.width } }
        let font = Theme.font(12)
        func w(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width + 14 }
        let sample = Date(timeIntervalSince1970: 1_798_484_399)   // a long date: Wed Dec 30 2026, 11:59:59 PM
        var levels: [ColumnID: Int] = [:]
        for id in [ColumnID.modified, .created, .accessed, .dateAdded] {
            guard let cw = width[id] else { continue }
            var level = 0
            while level < 4, w(dates.string(sample, now: .distantFuture, shortening: level)) > cw { level += 1 }
            levels[id] = level
        }
        let newCompact = width[.size].map { w("999.99 MB") > $0 } ?? false
        let newOctal = width[.permissions].map { w("rwxr-xr-x") > $0 } ?? false
        if levels != dateLevels || newCompact != compactSizes || newOctal != octalPermissions {
            dateLevels = levels
            compactSizes = newCompact
            octalPermissions = newOctal
            let rows = outline.rows(in: outline.visibleRect)
            outline.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)),
                               columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
        }
    }

    @objc private func clipResized() { fitColumns() }

    /// Widths of the shown columns when a press on the header began, while it lasts.
    private var dragStart: [NSUserInterfaceItemIdentifier: CGFloat]?
    private var dragResized = false

    func headerPressBegan() {
        dragStart = Dictionary(outline.tableColumns.filter { !$0.isHidden }.map { ($0.identifier, $0.width) }, uniquingKeysWith: { a, _ in a })
        dragResized = false
    }

    func headerPressEnded() {
        dragStart = nil
        guard dragResized else { return }
        dragResized = false
        for c in outline.tableColumns where !c.isHidden {
            guard let id = ColumnID(rawValue: c.identifier.rawValue), id != .name,
                  let i = pane.state.columns.firstIndex(where: { $0.id == id }) else { continue }
            pane.state.columns[i].width = Double(c.width / scale)
        }
        updateShortForms()
        pane.stateChanged()
    }

    /// Dragging a divider: the column on its left follows the pointer, and the shown columns to its right give or take the
    /// difference (the next one first, down to its minimum, then the one after), so the columns keep filling the pane. At the
    /// pane's right edge Name gives or takes it. Worked out from the widths when the press began, so it can be repeated
    /// safely: the table reports the other columns' changes too, later, and those are left alone.
    func outlineViewColumnDidResize(_ n: Notification) {
        guard !fitting, let start = dragStart, let rc = outline.headerView?.resizedColumn, rc >= 0, rc < outline.tableColumns.count,
              let col = n.userInfo?["NSTableColumn"] as? NSTableColumn, col === outline.tableColumns[rc],
              let from = start[col.identifier] else { return }
        let d = col.width - from
        var right = Array(outline.tableColumns[(rc + 1)...].filter { !$0.isHidden && start[$0.identifier] != nil })
        if right.isEmpty, let name = column(.name), name !== col { right = [name] }
        var widths: [NSTableColumn: CGFloat] = [:]
        for c in right { widths[c] = start[c.identifier] }
        var mine = col.width
        if d < 0 {
            if let p = right.first { widths[p]! -= d } else { mine = from }
        } else {
            var given: CGFloat = 0
            for p in right where given < d {
                let take = min(d - given, max(0, widths[p]! - p.minWidth))
                widths[p]! -= take
                given += take
            }
            mine = from + given
        }
        fitting = true
        if abs(col.width - mine) > 0.01 { col.width = mine }
        for (c, w) in widths where abs(c.width - w) > 0.01 { c.width = w }
        fitting = false
        dragResized = true
        updateShortForms()
    }

    func outlineViewColumnDidMove(_ n: Notification) {
        let order = outline.tableColumns.compactMap { ColumnID(rawValue: $0.identifier.rawValue) }
        pane.state.columns.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        pane.stateChanged()
    }

    func columnMenu(clicked: Int) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for l in pane.state.columns where l.id != .name {
            let item = ClosureMenuItem(title: l.id.title) { [weak self] in self?.toggleColumn(l.id) }
            item.state = l.visible ? .on : .off
            m.addItem(item)
        }
        m.addItem(.separator())
        if clicked >= 0, clicked < outline.tableColumns.count, let id = ColumnID(rawValue: outline.tableColumns[clicked].identifier.rawValue), id != .name {
            m.addItem(ClosureMenuItem(title: "Size “\(id.title)” to Fit") { [weak self] in self?.sizeToFit([id]) })
        }
        m.addItem(ClosureMenuItem(title: "Size All Columns to Fit") { [weak self] in
            guard let self else { return }
            self.sizeToFit(self.pane.state.columns.filter { $0.visible && $0.id != .name }.map(\.id))
        })
        m.addItem(ClosureMenuItem(title: "Reset Column Widths") { [weak self] in self?.sizeAllToDefaults() })
        m.addItem(.separator())
        let auto = ClosureMenuItem(title: "Auto-Close Columns") { [weak self] in
            guard let self else { return }
            self.pane.state.autoCloseColumns.toggle()
            self.fitColumns()
            self.pane.stateChanged()
        }
        auto.state = pane.state.autoCloseColumns ? .on : .off
        m.addItem(auto)
        return m
    }

    /// Default widths again (the self-test, and Reset Column Widths).
    func sizeAllToDefaults() {
        for i in pane.state.columns.indices { pane.state.columns[i].width = pane.state.columns[i].id.defaultWidth }
        fitColumns()
        pane.stateChanged()
    }

    func toggleColumn(_ id: ColumnID) {
        guard let i = pane.state.columns.firstIndex(where: { $0.id == id }) else { return }
        pane.state.columns[i].visible.toggle()
        fitColumns()
        outline.reloadData()
        restoreExpansion()
        pane.stateChanged()
    }

    private func sizeToFit(_ ids: [ColumnID]) {
        for id in ids { if let i = pane.state.columns.firstIndex(where: { $0.id == id }) { pane.state.columns[i].width = fitWidth(id) } }
        fitColumns()
        pane.stateChanged()
    }

    func fitWidth(_ id: ColumnID) -> CGFloat {
        let font = Theme.font(12)
        var w = (id.title as NSString).size(withAttributes: [.font: Theme.font(11, .semibold)]).width + 34
        for row in 0..<min(outline.numberOfRows, 3000) {
            guard let n = outline.item(atRow: row) as? FileNode else { continue }
            w = max(w, (value(id, n) as NSString).size(withAttributes: [.font: font]).width + 18)
        }
        return min(max(w, CGFloat(id.minWidth)), 900)
    }

    /// Double-clicking a divider: the column fits its contents, and the others make room.
    func outlineView(_ outlineView: NSOutlineView, sizeToFitWidthOfColumn column: Int) -> CGFloat {
        let col = outline.tableColumns[column]
        guard let id = ColumnID(rawValue: col.identifier.rawValue), id != .name else { return col.width }
        DispatchQueue.main.async { self.sizeToFit([id]) }
        return fitWidth(id) * scale
    }

    func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        columnIndex != 0 && newColumnIndex != 0   // Name stays first
    }

    // MARK: FileView

    func applyLayoutSettings() {
        UIScale.last = pane.ui
        outline.rowHeight = Theme.st(CGFloat(pane.state.listIconSize.rowHeight))
        outline.indentationPerLevel = Theme.s(16)
        header.frame.size.height = Theme.st(26)
        for c in outline.tableColumns {
            if let id = ColumnID(rawValue: c.identifier.rawValue) { c.minWidth = Theme.s(CGFloat(id.minWidth)) }
        }
        outline.alternating = Settings.shared.alternatingRows
        dates = Settings.shared.dateDisplay
        units = Settings.shared.sizeUnits
        for c in outline.tableColumns {
            if let id = ColumnID(rawValue: c.identifier.rawValue), let l = pane.state.columns.first(where: { $0.id == id }) {
                c.isHidden = !l.visible
            }
        }
        updateSortIndicator()
        dateLevels = [:]
        fitColumns()
    }

    func reloadAll() {
        outline.reloadData()
        restoreExpansion()
    }

    private func restoreExpansion() {
        restoringExpansion = true
        func expand(_ nodes: [FileNode]) {
            for n in nodes where n.children != nil && pane.expanded.contains(n.url.path) {
                outline.expandItem(n)
                expand(n.children ?? [])
            }
        }
        expand(pane.rootNodes)
        restoringExpansion = false
    }

    func selectedNodes() -> [FileNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? FileNode }
    }

    func select(_ urls: Set<URL>, scroll: Bool) {
        var rows = IndexSet()
        if !urls.isEmpty {
            let paths = Set(urls.map(\.standardizedFileURL.path))
            for r in 0..<outline.numberOfRows {
                if let n = outline.item(atRow: r) as? FileNode, paths.contains(n.url.path) { rows.insert(r) }
            }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if scroll, let f = rows.first { outline.scrollRowToVisible(f) }
    }

    func selectAllItems() { outline.selectAll(nil) }

    func beginEditing(_ node: FileNode, range: NSRange) -> NSTextField? {
        let row = outline.row(forItem: node)
        guard row >= 0 else { return nil }
        outline.scrollRowToVisible(row)
        let col = outline.column(withIdentifier: .init(ColumnID.name.rawValue))
        let cell = outline.view(atColumn: col, row: row, makeIfNecessary: true) as? NameCellView
        return cell?.label
    }

    func reveal(_ node: FileNode) {
        let row = outline.row(forItem: node)
        if row >= 0 { outline.scrollRowToVisible(row) }
    }

    func setDropTarget(_ url: URL?) {}

    func refreshIcons() {
        let rows = outline.rows(in: outline.visibleRect)
        let col = outline.column(withIdentifier: .init(ColumnID.name.rawValue))
        guard rows.length > 0, col >= 0 else { return }
        for r in rows.location..<(rows.location + rows.length) {
            guard let n = outline.item(atRow: r) as? FileNode, n.pending == nil,
                  let cell = outline.view(atColumn: col, row: r, makeIfNecessary: false) as? NameCellView else { continue }
            cell.icon.image = Icons.display(for: n.item, size: Theme.s(CGFloat(pane.state.listIconSize.icon)))
        }
    }

    func isExpanded(_ node: FileNode) -> Bool { outline.isItemExpanded(node) }

    /// Every row's URL from top to bottom (folders opened in place included).
    func visibleURLs(fallback: [URL]) -> [URL] {
        guard pane.state.viewMode == .list else { return fallback }
        return (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? FileNode)?.url }
    }

    // MARK: Data

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? FileNode else { return pane.rootNodes.count }
        return n.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? FileNode else { return pane.rootNodes[index] }
        return n.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.canOpenInPlace ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        tableColumn?.identifier.rawValue == ColumnID.name.rawValue ? (item as? FileNode)?.item.name : nil
    }

    func value(_ id: ColumnID, _ n: FileNode) -> String {
        let it = n.item
        if n.pending != nil { return "" }
        switch id {
        case .name: return it.name
        case .size:
            if it.isFolder, let s = SizeCache.shared.size(for: it) { return SizeFormat.string(s, units: units, compact: compactSizes) }
            return it.size.map { SizeFormat.string($0, units: units, compact: compactSizes) } ?? "-"
        case .kind: return it.kind
        case .modified: return dates.string(it.modified, shortening: dateLevels[.modified] ?? 0)
        case .created: return dates.string(it.created, shortening: dateLevels[.created] ?? 0)
        case .accessed: return dates.string(it.accessed, shortening: dateLevels[.accessed] ?? 0)
        case .dateAdded: return dates.string(it.added, shortening: dateLevels[.dateAdded] ?? 0)
        case .owner: return it.ownerName ?? "-"
        case .group: return it.groupName ?? "-"
        case .permissions:
            guard let p = it.permissions else { return "-" }
            return octalPermissions ? PermissionsFormat.octal(p) : String(PermissionsFormat.symbolic(p, isDirectory: it.isDirectory).dropFirst())
        case .containingFolder:
            let dir = it.url.deletingLastPathComponent()
            guard let root = pane.searchRoot else { return dir.lastPathComponent }
            let rel = dir.path.hasPrefix(root.path) ? String(dir.path.dropFirst(root.path.count)) : dir.path
            return root.lastPathComponent + (rel.isEmpty ? "" : rel)
        case .availability: return it.cloud?.title ?? (CloudPlaces.isCloud(it.url) ? "Downloaded" : "-")
        case .sizeOnDisk: return it.allocatedSize.map { SizeFormat.string($0, units: units, compact: compactSizes) } ?? "-"
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let tableColumn, let n = item as? FileNode, let id = ColumnID(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let dim = n.item.isHidden && Settings.shared.dimHiddenFiles
        if id == .name {
            let cell = outlineView.makeView(withIdentifier: nameCellID, owner: nil) as? NameCellView ?? NameCellView(identifier: nameCellID)
            cell.configure(n, iconSize: Theme.s(CGFloat(pane.state.listIconSize.icon)), dimmed: dim,
                           highlight: pane.isSearching ? SearchQuery.parse(pane.state.searchText).words : [])
            return cell
        }
        let cell = outlineView.makeView(withIdentifier: textCellID, owner: nil) as? TextCellView ?? TextCellView(identifier: textCellID)
        cell.label.stringValue = value(id, n)
        cell.label.font = Theme.mono(12)
        cell.label.alignment = id == .size || id == .sizeOnDisk ? .right : .left
        cell.label.toolTip = id == .containingFolder ? n.url.deletingLastPathComponent().path : nil
        cell.alphaValue = dim ? 0.5 : 1
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let r = FileRowView()
        r.pane = pane
        return r
    }

    // MARK: Behaviour

    @objc private func doubleClicked() {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? FileNode, n.pending == nil else { return }
        pane.open(n, newTab: NSEvent.modifierFlags.contains(.command))
    }

    func outlineView(_ outlineView: NSOutlineView, didClick tableColumn: NSTableColumn) {
        guard let id = ColumnID(rawValue: tableColumn.identifier.rawValue), let key = id.sortKey else { return }
        pane.sort(by: key)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        pane.selectionDidChange()
        scroll.verticalScroller?.needsDisplay = true
    }

    /// The scroll bar's bubble while dragging: what the top row is sorted by ("M", "Sep 2026"), and where it sits.
    func railLabel() -> (String, String)? {
        let clip = scroll.contentView
        let n = outline.numberOfRows
        let r = outline.row(at: NSPoint(x: 1, y: max(0, clip.bounds.minY + clip.contentInsets.top) + 1))
        guard n > 0, r >= 0, let i = (outline.item(atRow: r) as? FileNode)?.item else { return nil }
        let key = pane.state.sort.key
        let big: String
        switch key {
        case .name: big = i.name.first.map { $0.isLetter ? String($0).uppercased() : "#" } ?? "#"
        case .kind: big = i.kind
        case .size: big = i.size.map { SizeFormat.string($0, units: Settings.shared.sizeUnits) } ?? "Folders"
        case .modified, .created, .accessed, .dateAdded:
            let d = key == .modified ? i.modified : key == .created ? i.created : key == .accessed ? i.accessed : i.added
            big = d.map { Self.month.string(from: $0) } ?? "No date"
        }
        return (big, "\(r + 1) of \(n)")
    }
    private static let month: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM yyyy")
        return f
    }()

    /// The selection for the scroll bar's marks: one stretch per run of selected rows.
    func selectionMarks() -> [ClosedRange<CGFloat>] { Self.marks(outline.selectedRowIndexes, rows: outline.numberOfRows) }

    static func marks(_ selected: IndexSet, rows: Int) -> [ClosedRange<CGFloat>] {
        let n = CGFloat(rows)
        guard n > 1 else { return [] }
        return selected.rangeView.prefix(400).map { CGFloat($0.lowerBound) / n ... CGFloat($0.upperBound) / n }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let n = item as? FileNode, n.canOpenInPlace else { return false }
        if n.children != nil { return true }
        pane.loadChildren(of: n) { [weak self] in
            guard let self, self.outline.row(forItem: n) >= 0 else { return }
            self.outline.reloadItem(n, reloadChildren: true)
            self.outline.expandItem(n)
        }
        return false
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let n = notification.userInfo?["NSObject"] as? FileNode else { return }
        pane.expanded.insert(n.url.path)
        guard !restoringExpansion else { return }
        // Folders opened inside this one come back open.
        for c in n.children ?? [] where c.canOpenInPlace && pane.expanded.contains(c.url.path) {
            DispatchQueue.main.async { self.outline.expandItem(c) }
        }
        pane.stateChanged()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let n = notification.userInfo?["NSObject"] as? FileNode else { return }
        pane.expanded.remove(n.url.path)
        pane.stateChanged()
    }

    // MARK: Drag and drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? FileNode else { return nil }
        return pane.pasteboardWriter(for: n)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        var target = item as? FileNode
        if let t = target, index == NSOutlineViewDropOnItemIndex, t.item.isFolder {
            // On a folder.
        } else if let t = target, index != NSOutlineViewDropOnItemIndex {
            // Between the rows of a folder opened in place: into that folder.
            outlineView.setDropItem(t, dropChildIndex: NSOutlineViewDropOnItemIndex)
        } else {
            target = target?.parent
            outlineView.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
        }
        let dest = target?.url ?? pane.currentURL
        if let t = target, t.item.isFolder { spring.hover(dest) { [weak self] u in self?.pane.navigate(to: u) } } else { spring.cancel() }
        return Transfers.validate(info, onto: dest)
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        spring.cancel()
        let n = item as? FileNode
        let dest = n?.url ?? pane.currentURL
        if let n, n.canOpenInPlace, outline.isItemExpanded(n) == false { /* dropped on a closed folder */ }
        return Transfers.performDrop(info, onto: dest, window: outline.window) { [weak self] results in
            self?.pane.reload(select: n == nil ? results : nil)
        }
    }
}

// MARK: - Views

final class FileOutlineView: NSOutlineView {
    weak var pane: PaneController?
    var alternating = false { didSet { needsDisplay = true } }
    var onDragExit: (() -> Void)?
    /// The row under the pointer: it glows softly and the mouse ticks.
    private(set) var hoveredRow = -1
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(hoverArea!)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        setHover(row(at: convert(event.locationInWindow, from: nil)))
    }
    override func mouseExited(with event: NSEvent) { setHover(-1) }

    private func setHover(_ r: Int) {
        guard r != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = r
        if old >= 0, old < numberOfRows { (rowView(atRow: old, makeIfNecessary: false) as? FileRowView)?.setHover(false) }
        if r >= 0 {
            (rowView(atRow: r, makeIfNecessary: false) as? FileRowView)?.setHover(true)
            if let n = item(atRow: r) as? FileNode { Haptics.shared.hover(n) }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { pane?.activate() }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        if pane?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 { if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) } }
        else { deselectAll(nil) }
        pane?.activate()
        return pane?.contextMenu()
    }

    /// Dragging from a file's icon or name drags the files; dragging anywhere else selects rows.
    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        let row = self.row(at: mouseDownPoint)
        guard row >= 0, column(at: mouseDownPoint) == column(withIdentifier: .init(ColumnID.name.rawValue)),
              let cell = view(atColumn: column(at: mouseDownPoint), row: row, makeIfNecessary: false) as? NameCellView else { return false }
        return cell.convert(mouseDownPoint, from: self).x <= cell.contentMaxX + 4
    }

    override func drawBackground(inClipRect clipRect: NSRect) {
        guard alternating, rowHeight > 0 else { return }
        let first = max(0, Int(clipRect.minY / rowHeight))
        let last = Int(clipRect.maxY / rowHeight) + 1
        Theme.current.foreground.withAlphaComponent(0.035).setFill()
        for r in first...last where r % 2 == 1 {
            NSRect(x: clipRect.minX, y: CGFloat(r) * rowHeight, width: clipRect.width, height: rowHeight).fill()
        }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragExit?()
    }

    // Services (app menu › Services) can act on the selected files.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if returnType == nil, sendType == .fileURL || sendType?.rawValue == "NSFilenamesPboardType", !(pane?.selectedURLs.isEmpty ?? true) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    @objc func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let urls = pane?.selectedURLs, !urls.isEmpty else { return false }
        pboard.clearContents()
        return pboard.writeObjects(urls as [NSURL])
    }
}

final class FileRowView: NSTableRowView {
    weak var pane: PaneController?
    private var glow: CGFloat = 0
    private lazy var tween = Tween { [weak self] v in self?.glow = v; self?.needsDisplay = true }

    func setHover(_ on: Bool) { tween.animate(to: on ? 1 : 0, speed: on ? 0.4 : 0.18) }

    override func drawBackground(in dirtyRect: NSRect) {
        guard glow > 0.01, !isSelected else { return }
        roundedFill(bounds.insetBy(dx: 5, dy: 0.5), Theme.current.foreground.withAlphaComponent(0.065 * glow), Theme.current.rowRadius)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let active = (pane?.isActive ?? true) && (window?.isKeyWindow ?? false)
        let r = bounds.insetBy(dx: 5, dy: 0.5)
        if active {
            // Selected rows: a muted wash of the accent, edged with a hairline of it.
            let t = Theme.current
            roundedFill(r, t.selectionFill, t.rowRadius)
            t.accent.withAlphaComponent(0.32).setStroke()
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: t.rowRadius, yRadius: t.rowRadius).stroke()
        } else {
            roundedFill(r, Theme.current.selectionInactive, Theme.current.rowRadius)
        }
    }

    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        gradientFill(bounds.insetBy(dx: 5, dy: 0.5), radius: Theme.current.rowRadius, alpha: 0.4)
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class NameCellView: NSTableCellView {
    let icon = NSImageView()
    let label = makeLabel()
    private var iconSize: CGFloat = 16
    private var badge: String?
    private var badgeColor: NSColor?

    private weak var node: FileNode?
    private var configured: (CGFloat, Bool, [String]) = (16, false, [])

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        NotificationCenter.default.addObserver(self, selector: #selector(syncChanged), name: .orbitCloudProgress, object: nil)
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.lineBreakMode = .byTruncatingMiddle
        label.font = Theme.font(13)
        addSubview(icon)
        addSubview(label)
        imageView = icon
        textField = label
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func syncChanged() {
        guard let n = node, n.url.isFileURL else { return }
        let now = CloudProgress.shared.state(for: n.url.path)
        if now?.percent != sync?.percent || (now == nil) != (sync == nil) { configure(n, iconSize: configured.0, dimmed: configured.1, highlight: configured.2) }
    }

    func configure(_ n: FileNode, iconSize: CGFloat, dimmed: Bool, highlight: [String] = []) {
        node = n
        configured = (iconSize, dimmed, highlight)
        self.iconSize = iconSize
        icon.image = n.pending == .folder ? Icons.placeholder(folder: true, size: iconSize)
            : (n.pending == .file ? Icons.placeholder(folder: false, size: iconSize) : Icons.display(for: n.item, size: iconSize))
        let font = Theme.font(iconSize > Theme.s(24) ? 14 : 13)
        label.font = font
        label.textColor = Theme.current.text
        if highlight.isEmpty || n.pending != nil {
            label.stringValue = n.item.name
        } else {
            // Search results: the typed words light up in the accent color.
            let s = NSMutableAttributedString(string: n.item.name, attributes: [.font: font, .foregroundColor: Theme.current.text])
            let lower = n.item.name.lowercased() as NSString
            for w in highlight where !w.isEmpty {
                var r = lower.range(of: w)
                while r.location != NSNotFound {
                    s.addAttributes([.foregroundColor: Theme.current.accent, .font: Theme.font(iconSize > Theme.s(24) ? 14 : 13, .semibold)], range: r)
                    let next = r.location + r.length
                    r = lower.range(of: w, range: NSRange(location: next, length: lower.length - next))
                }
            }
            label.attributedStringValue = s
        }
        sync = n.url.isFileURL ? CloudProgress.shared.state(for: n.url.path) : nil
        if let c = n.item.cloud, let sym = c.symbol { badge = sym; badgeColor = c == .error || c == .conflict ? .systemOrange : Theme.current.dimText }
        else if n.item.isFolder, let r = sync {
            // A folder rolls up what's happening inside it.
            badge = r.problem ? "exclamationmark.icloud" : (r.uploading ? "icloud.and.arrow.up" : "icloud.and.arrow.down")
            badgeColor = r.problem ? .systemOrange : Theme.current.accent
            toolTip = "\(r.count) item\(r.count == 1 ? "" : "s") inside \(r.uploading ? "uploading" : "downloading")" + (r.percent.map { String(format: " · %.0f%%", $0 * 100) } ?? "")
        }
        else if !n.url.isFileURL, RemoteManager.shared.isEditing(n.url) { badge = "pencil.circle.fill"; badgeColor = Theme.current.accent }
        else { badge = nil }
        alphaValue = dimmed ? 0.5 : 1
        needsLayout = true
        needsDisplay = true
    }

    /// Upload or download progress, drawn as a thin bar under the name.
    private var sync: CloudProgress.State?

    private var trailingWidth: CGFloat {
        badge == nil ? 0 : Theme.s(18)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let p = sync?.percent, p < 1 {
            let bar = NSRect(x: label.frame.minX, y: bounds.height - 4, width: max(30, min(label.frame.width, 140)), height: 2.5)
            roundedFill(bar, Theme.current.foreground.withAlphaComponent(0.12), 1.25)
            gradientFill(NSRect(x: bar.minX, y: bar.minY, width: max(2.5, bar.width * CGFloat(p)), height: bar.height), radius: 1.25)
        }
        var x = bounds.width - 6
        if let badge, let img = NSImage.symbol(badge, 11, .medium)?.tinted(badgeColor ?? Theme.current.dimText) {
            img.draw(in: NSRect(x: x - img.size.width, y: (bounds.height - img.size.height) / 2, width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x -= Theme.s(18)
        }
    }

    /// Where the name's text ends, for deciding whether a drag starts on the item.
    var contentMaxX: CGFloat {
        let textW = (label.stringValue as NSString).size(withAttributes: [.font: label.font!]).width
        return min(label.frame.maxX, label.frame.minX + textW + 4)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        icon.frame = NSRect(x: 2, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
        let f = label.font ?? Theme.font(13)
        let lh = ceil(f.ascender - f.descender + f.leading) + (label.isEditable ? 3 : 1)
        let x = iconSize + Theme.s(8)
        label.frame = NSRect(x: x, y: (h - lh) / 2, width: max(10, bounds.width - x - 4 - (label.isEditable ? 0 : trailingWidth)), height: lh)
    }
}

final class TextCellView: NSTableCellView {
    let label = makeLabel(size: 12, color: Theme.current.dimText)

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = Theme.mono(12)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let f = label.font ?? Theme.mono(12)
        let lh = ceil(f.ascender - f.descender) + 1
        label.frame = NSRect(x: 6, y: (bounds.height - lh) / 2, width: bounds.width - 14, height: lh)
    }
}

final class FileHeaderCell: NSTableHeaderCell {
    var sortAscending: Bool?
    var leadingInset: CGFloat = 8

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) { drawInterior(withFrame: cellFrame, in: controlView) }

    override func drawInterior(withFrame f: NSRect, in controlView: NSView) {
        let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .semibold),
                                                    .foregroundColor: sortAscending == nil ? Theme.current.dimText : Theme.current.text]
        let s = stringValue as NSString
        let size = s.size(withAttributes: attrs)
        let arrowW: CGFloat = sortAscending == nil ? 0 : 16
        s.draw(with: NSRect(x: f.minX + leadingInset, y: f.midY - size.height / 2, width: max(0, f.width - leadingInset - arrowW - 4), height: size.height),
               options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attrs)
        if let asc = sortAscending, let img = NSImage.symbol(asc ? "chevron.up" : "chevron.down", 9, .semibold) {
            let tinted = img.tinted(Theme.current.dimText)
            tinted.draw(in: NSRect(x: f.maxX - 16, y: f.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {}
}

final class FileHeaderView: NSTableHeaderView {
    weak var controller: FileListController?
    var hiddenColumns: [String] = [] { didSet { needsDisplay = true; updateTip() } }
    private var tipTag: NSView.ToolTipTag?

    private var plusRect: NSRect {
        let s = "+\(hiddenColumns.count)" as NSString
        let w = s.size(withAttributes: [.font: Theme.font(10, .semibold)]).width + 10
        let h = Theme.s(16)
        return NSRect(x: bounds.maxX - w - 6, y: (bounds.height - h) / 2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tv = tableView else { return }
        for (i, c) in tv.tableColumns.enumerated() where !c.isHidden {
            let r = headerRect(ofColumn: i)
            c.headerCell.draw(withFrame: r, in: self)
            if i > 0 { Theme.current.border.setFill(); NSRect(x: r.minX, y: r.minY + 6, width: 1, height: r.height - 12).fill() }
        }
        Theme.current.border.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        if !hiddenColumns.isEmpty {
            let r = plusRect
            roundedFill(r, Theme.current.card, 8)
            ("+\(hiddenColumns.count)" as NSString).draw(at: NSPoint(x: r.minX + 5, y: r.minY + 1),
                                                       withAttributes: [.font: Theme.font(10, .semibold), .foregroundColor: Theme.current.dimText])
        }
    }

    private func updateTip() {
        if let t = tipTag { removeToolTip(t); tipTag = nil }
        if !hiddenColumns.isEmpty { tipTag = addToolTip(plusRect, owner: hiddenColumns.joined(separator: ", ") as NSString, userData: nil) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !hiddenColumns.isEmpty, plusRect.contains(p), let m = controller?.columnMenu(clicked: -1) {
            NSMenu.popUpContextMenu(m, with: event, for: self)
            return
        }
        // The header tracks a divider drag or a column move until the button comes up.
        controller?.headerPressBegan()
        super.mouseDown(with: event)
        controller?.headerPressEnded()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.columnMenu(clicked: column(at: convert(event.locationInWindow, from: nil)))
    }

    override var isFlipped: Bool { true }
}

/// A scroll view where a horizontal two-finger swipe goes back or forward.
final class SwipeScrollView: NSScrollView {
    weak var pane: PaneController?

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began, NSEvent.isSwipeTrackingFromScrollEventsEnabled, let pane,
           abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.5, pane.canGoBack || pane.canGoForward {
            var fired = false
            event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount],
                                  dampenAmountThresholdMin: pane.canGoForward ? -1 : 0, max: pane.canGoBack ? 1 : 0) { amount, phase, complete, _ in
                if !fired, phase == .ended, abs(amount) >= 0.99 {
                    fired = true
                    if amount > 0 { pane.goBack() } else { pane.goForward() }
                }
            }
            return
        }
        super.scrollWheel(with: event)
    }
}

/// Opens a folder when files are held over it for a moment during a drag.
final class SpringLoader {
    private var target: URL?
    private var timer: Timer?

    func hover(_ url: URL, open: @escaping (URL) -> Void) {
        guard url != target else { return }
        cancel()
        target = url
        timer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { [weak self] _ in
            guard let self, let t = self.target else { return }
            self.target = nil
            open(t)
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        target = nil
    }
}

extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let img = NSImage(size: size, flipped: false) { r in
            self.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        return img
    }
}
