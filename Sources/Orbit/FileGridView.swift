import AppKit
import OrbitCore

private let gridItemID = NSUserInterfaceItemIdentifier("grid-item")

/// Grid view: icons in strict name/sort order, never free-floating.
final class FileGridController: NSObject, FileView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    unowned let pane: PaneController
    let collection = FileCollectionView()
    let scroll = SwipeScrollView()
    private let layout = GridLayout()
    private let spring = SpringLoader()
    private var dropFolder: IndexPath?

    var scrollView: NSScrollView { scroll }
    var focusView: NSView { collection }

    init(pane: PaneController) {
        self.pane = pane
        super.init()
        collection.pane = pane
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        collection.register(GridItem.self, forItemWithIdentifier: gridItemID)
        collection.registerForDraggedTypes([.fileURL])
        collection.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        collection.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        collection.onDragExit = { [weak self] in self?.endDropFeedback() }
        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.orbitScroller()
        scroll.autohidesScrollers = true
        scroll.pane = pane
    }

    // MARK: FileView

    func applyLayoutSettings() {
        UIScale.last = pane.ui
        let s = Theme.s(CGFloat(pane.state.gridIconSize))
        let textH = ceil(Theme.font(12).boundingRectForFont.height * 2) + 4
        layout.itemSize = NSSize(width: max(s + Theme.s(40), Theme.s(100)), height: s + 14 + textH)
        let spacing = Theme.s(CGFloat(Settings.shared.gridItemSpacing))
        layout.minimumInteritemSpacing = spacing
        layout.minimumLineSpacing = spacing
        layout.sectionInset = NSEdgeInsets(top: 10, left: 12, bottom: 16, right: 12)
        layout.invalidateLayout()
    }

    func reloadAll() { collection.reloadData() }

    func selectedNodes() -> [FileNode] {
        collection.selectionIndexPaths.sorted().compactMap { $0.item < pane.rootNodes.count ? pane.rootNodes[$0.item] : nil }
    }

    func select(_ urls: Set<URL>, scroll: Bool) {
        let wanted = Set(urls.map(\.standardizedFileURL.path))
        let paths = Set(pane.rootNodes.enumerated().filter { wanted.contains($0.element.url.path) }.map { IndexPath(item: $0.offset, section: 0) })
        collection.selectionIndexPaths = paths
        if scroll, let f = paths.min() { collection.scrollToItems(at: [f], scrollPosition: .nearestHorizontalEdge) }
        pane.selectionDidChange()
    }

    func selectAllItems() { collection.selectAll(nil) }

    func beginEditing(_ node: FileNode, range: NSRange) -> NSTextField? {
        guard let i = pane.rootNodes.firstIndex(where: { $0 === node }) else { return nil }
        let ip = IndexPath(item: i, section: 0)
        collection.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
        collection.layoutSubtreeIfNeeded()
        return (collection.item(at: ip) as? GridItem)?.gridView.name
    }

    func reveal(_ node: FileNode) {
        if let i = pane.rootNodes.firstIndex(where: { $0 === node }) {
            collection.scrollToItems(at: [IndexPath(item: i, section: 0)], scrollPosition: .nearestHorizontalEdge)
        }
    }

    func setDropTarget(_ url: URL?) {}

    func refreshIcons() {
        for ip in collection.indexPathsForVisibleItems() where ip.item < pane.rootNodes.count {
            let n = pane.rootNodes[ip.item]
            guard n.pending == nil, !Icons.wantsThumbnail(n.item), let gi = collection.item(at: ip) as? GridItem else { continue }
            gi.gridView.icon.image = Icons.display(for: n.item, size: Theme.s(CGFloat(pane.state.gridIconSize)))
        }
    }

    // MARK: Data

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { pane.rootNodes.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: gridItemID, for: indexPath) as! GridItem
        let n = pane.rootNodes[indexPath.item]
        item.configure(n, iconSize: Theme.s(CGFloat(pane.state.gridIconSize)),
                       dimmed: n.item.isHidden && Settings.shared.dimHiddenFiles, scale: collectionView.window?.backingScaleFactor ?? 2)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { pane.selectionDidChange() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { pane.selectionDidChange() }

    // MARK: Drag and drop

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        indexPaths.allSatisfy { pane.rootNodes[$0.item].pending == nil }
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        pane.pasteboardWriter(for: pane.rootNodes[indexPath.item])
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath ip: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation op: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let path = ip.pointee as IndexPath
        var dest = pane.currentURL
        if op.pointee == .on, path.item < pane.rootNodes.count, pane.rootNodes[path.item].item.isFolder {
            dest = pane.rootNodes[path.item].url
            setDropFolder(path)
            spring.hover(dest) { [weak self] u in self?.pane.navigate(to: u) }
        } else {
            op.pointee = .before
            setDropFolder(nil)
            spring.cancel()
        }
        let result = Transfers.validate(info, onto: dest)
        pane.view.dropHighlight = dropFolder == nil && !result.isEmpty
        return result
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath,
                        dropOperation: NSCollectionView.DropOperation) -> Bool {
        let folder = dropOperation == .on && indexPath.item < pane.rootNodes.count && pane.rootNodes[indexPath.item].item.isFolder
        let dest = folder ? pane.rootNodes[indexPath.item].url : pane.currentURL
        endDropFeedback()
        return Transfers.performDrop(info, onto: dest, window: collection.window) { [weak self] results in
            self?.pane.reload(select: folder ? nil : results)
        }
    }

    private func setDropFolder(_ ip: IndexPath?) {
        guard ip != dropFolder else { return }
        if let old = dropFolder { (collection.item(at: old) as? GridItem)?.gridView.dropTarget = false }
        dropFolder = ip
        if let ip { (collection.item(at: ip) as? GridItem)?.gridView.dropTarget = true }
    }

    private func endDropFeedback() {
        spring.cancel()
        setDropFolder(nil)
        pane.view.dropHighlight = false
    }
}

/// Flow layout without the insertion gap: dropping between items means "into this folder".
final class GridLayout: NSCollectionViewFlowLayout {
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? { nil }
}

final class FileCollectionView: NSCollectionView {
    weak var pane: PaneController?
    var onDragExit: (() -> Void)?
    private var pinch: CGFloat = 0
    private var hovered: IndexPath?
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(hoverArea!)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        setHover(indexPathForItem(at: convert(event.locationInWindow, from: nil)))
    }
    override func mouseExited(with event: NSEvent) { setHover(nil) }

    private func setHover(_ ip: IndexPath?) {
        guard ip != hovered else { return }
        if let old = hovered { (item(at: old) as? GridItem)?.gridView.setHover(false) }
        hovered = ip
        if let ip, let gi = item(at: ip) as? GridItem {
            gi.gridView.setHover(true)
            if let pane, ip.item < pane.rootNodes.count { Haptics.shared.hover(pane.rootNodes[ip.item]) }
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

    override func mouseDown(with event: NSEvent) {
        pane?.activate()
        super.mouseDown(with: event)
        if event.clickCount == 2, let pane, let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)),
           ip.item < pane.rootNodes.count {
            pane.open(pane.rootNodes[ip.item], newTab: event.modifierFlags.contains(.command))
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: p) {
            if !selectionIndexPaths.contains(ip) { selectionIndexPaths = [ip]; pane?.selectionDidChange() }
        } else {
            selectionIndexPaths = []
            pane?.selectionDidChange()
        }
        pane?.activate()
        return pane?.contextMenu()
    }

    override func magnify(with event: NSEvent) {
        pinch += event.magnification
        if pinch > 0.18 { pinch = 0; pane?.zoomIcons(1) }
        else if pinch < -0.18 { pinch = 0; pane?.zoomIcons(-1) }
        if event.phase == .ended || event.phase == .cancelled { pinch = 0 }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragExit?()
    }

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

final class GridItem: NSCollectionViewItem {
    let gridView = GridItemView()
    private var representedURL: URL?

    override func loadView() { view = gridView }

    override var isSelected: Bool { didSet { gridView.selected = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { gridView.highlighted = highlightState == .forSelection }
    }

    func configure(_ n: FileNode, iconSize: CGFloat, dimmed: Bool, scale: CGFloat) {
        representedURL = n.url
        gridView.iconSize = iconSize
        gridView.name.font = Theme.font(12)
        gridView.name.stringValue = n.item.name
        gridView.cloudBadge = n.item.cloud?.symbol
        gridView.alphaValue = dimmed ? 0.5 : 1
        gridView.dropTarget = false
        gridView.icon.image = n.pending == .folder ? Icons.placeholder(folder: true, size: iconSize)
            : (n.pending == .file ? Icons.placeholder(folder: false, size: iconSize) : Icons.display(for: n.item, size: iconSize))
        if n.pending == nil, n.url.isFileURL, Icons.wantsThumbnail(n.item) {
            let url = n.url
            Thumbnails.load(n.item, size: iconSize, scale: scale) { [weak self] img in
                guard let self, self.representedURL == url else { return }
                self.gridView.icon.image = img
            }
        }
        gridView.needsLayout = true
    }
}

final class GridItemView: NSView {
    let icon = NSImageView()
    let name = NSTextField(wrappingLabelWithString: "")
    var iconSize: CGFloat = 64 { didSet { needsLayout = true } }
    var selected = false { didSet { needsDisplay = true; updateText() } }
    var highlighted = false { didSet { needsDisplay = true } }
    var dropTarget = false { didSet { needsDisplay = true } }
    var cloudBadge: String? { didSet { needsDisplay = true } }
    private var glow: CGFloat = 0
    private lazy var tween = Tween { [weak self] v in self?.glow = v; self?.needsDisplay = true }

    /// Pointer over the item: a soft lift.
    func setHover(_ on: Bool) {
        tween.animate(to: on ? 1 : 0, speed: on ? 0.35 : 0.18)
        guard Anim.enabled else { return }
        icon.wantsLayer = true
        let a = CABasicAnimation(keyPath: "transform.translation.y")
        a.fromValue = on ? 0 : -2
        a.toValue = on ? -2 : 0
        a.duration = 0.16
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        icon.layer?.add(a, forKey: "lift")
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.alignment = .center
        name.font = Theme.font(12)
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byWordWrapping
        name.cell?.truncatesLastVisibleLine = true
        name.drawsBackground = false
        name.isBordered = false
        name.isEditable = false
        name.isSelectable = false
        addSubview(icon)
        addSubview(name)
        updateText()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func updateText() { name.textColor = Theme.current.text }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: (bounds.width - iconSize) / 2, y: 6, width: iconSize, height: iconSize)
        let textW = bounds.width - 8
        let maxH = ceil((name.font ?? Theme.font(12)).boundingRectForFont.height * 2) + 2
        let fitted = name.isEditable ? NSSize(width: textW, height: maxH / 2 + 4)
            : name.sizeThatFits(NSSize(width: textW, height: maxH))
        let w = min(textW, max(30, fitted.width + 10))
        name.frame = NSRect(x: (bounds.width - w) / 2, y: iconSize + 12, width: w, height: min(maxH, max(maxH / 2, fitted.height)))
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        let iconBox = icon.frame.insetBy(dx: -5, dy: -5)
        let r = t.rowRadius + 2
        if dropTarget { gradientFill(iconBox, radius: r, alpha: 0.4) }
        if glow > 0.01, !(selected || highlighted) { roundedFill(iconBox, t.foreground.withAlphaComponent(0.07 * glow), r) }
        if selected || highlighted {
            roundedFill(iconBox, t.foreground.withAlphaComponent(0.1), r)
            gradientStroke(iconBox, radius: r, width: 1.6)
            roundedFill(name.frame.insetBy(dx: -2, dy: -1), t.selectionFill, 5)
            gradientFill(name.frame.insetBy(dx: -2, dy: -1), radius: 5, alpha: 0.3)
        }
        if let cloudBadge, let img = NSImage.symbol(cloudBadge, 10, .semibold)?.tinted(t.dimText) {
            img.draw(in: NSRect(x: icon.frame.minX - 2, y: icon.frame.maxY - img.size.height, width: img.size.width, height: img.size.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
