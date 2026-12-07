import AppKit
import OrbitCore

/// A row in a pane: a file or folder, with its children once a folder is opened in place.
final class FileNode {
    enum Pending { case file, folder }
    var item: FileItem
    weak var parent: FileNode?
    var children: [FileNode]?
    var isLoadingChildren = false
    /// An item that doesn't exist yet: its name is being typed.
    var pending: Pending?

    init(_ item: FileItem, parent: FileNode?) { self.item = item; self.parent = parent }
    var url: URL { item.url }
    var canOpenInPlace: Bool { item.isDirectory && !item.isPackage && !item.isSymlink && pending == nil }

    static func placeholder(in dir: URL, _ kind: Pending, parent: FileNode?) -> FileNode {
        let u = dir.appendingPathComponent(".orbit-new-\(UUID().uuidString)")
        let item = FileItem(url: u, name: "", isDirectory: kind == .folder, isPackage: false, isSymlink: false, isSymlinkToFolder: false,
                            isHidden: false, size: nil, modified: nil, created: nil, accessed: nil, added: nil,
                            kind: kind == .folder ? "Folder" : "Document", ownerName: nil, groupName: nil, permissions: nil)
        let n = FileNode(item, parent: parent)
        n.pending = kind
        return n
    }
}

/// What the list and grid views both offer the pane.
protocol FileView: AnyObject {
    var scrollView: NSScrollView { get }
    /// The view that takes the keyboard.
    var focusView: NSView { get }
    func reloadAll()
    func selectedNodes() -> [FileNode]
    func select(_ urls: Set<URL>, scroll: Bool)
    func selectAllItems()
    func beginEditing(_ node: FileNode, range: NSRange) -> NSTextField?
    func applyLayoutSettings()
    func reveal(_ node: FileNode)
    func setDropTarget(_ url: URL?)
    /// Re-reads the icons of what's on screen.
    func refreshIcons()
}

/// One pane: a folder, its history, and how it's shown.
final class PaneController: NSObject {
    weak var tab: TabController?
    var window: BrowserWindowController? { tab?.window }
    let view = PaneView()
    var state: PaneState
    private(set) var currentURL: URL
    private var history: [URL] = []
    private var historyIndex = -1
    var rootNodes: [FileNode] = []
    /// Paths of folders opened in place (list view), kept while their parent is closed.
    var expanded = Set<String>()
    private(set) var loadError: Error?
    private var generation = 0
    private var pendingSelection: [URL]?
    private var pendingScroll = false
    private var reloadScheduled = false
    /// Reloads so far (the self-test counts them).
    private(set) var reloadCount = 0
    private var watcher: DirectoryWatcher!
    // Search (⌘F): results replace the folder's items until the search is left.
    private(set) var isSearching = false
    private var folderSearch: FolderSearch?
    private(set) var searchJob: SearchJob?
    private(set) var searchRoot: URL?
    /// Results ranked by how well they match, until a column is clicked.
    var searchByRelevance = true
    private var searchQuery = SearchQuery()
    private(set) lazy var listView = FileListController(pane: self)
    private(set) lazy var gridView = FileGridController(pane: self)
    /// The Applications gallery, shown instead of the file view in app folders.
    var appGallery: AppGalleryView?
    var shotGallery: ShotGalleryView?
    /// The folder where "Show as Files" turned the gallery off, until the pane goes elsewhere.
    var galleryHiddenAt: String?
    let editor = InlineEditor()

    var fileView: FileView { state.viewMode == .list ? listView : gridView }

    init(state: PaneState) {
        self.state = state
        currentURL = PaneController.url(forPath: state.path)
        expanded = Set(state.expanded)
        super.init()
        watcher = DirectoryWatcher { [weak self] paths in self?.filesChanged(paths) }
        view.pane = self
        editor.pane = self
        history = [currentURL]
        historyIndex = 0
        installFileView()
        view.pathBar.pane = self
        view.pathBar.url = currentURL
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)), name: .orbitSettingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconsRefreshed), name: .orbitIconsRefreshed, object: nil)
    }

    deinit { watcher?.stop(); let u = currentURL; DispatchQueue.main.async { CloudProgress.shared.unwatch(u) } }

    var isActive: Bool { tab?.activePane === self }
    var isInActiveTab: Bool { tab != nil && window?.activeTab === tab }

    func activate() {
        guard let tab, tab.activePane !== self else { return }
        tab.setActivePane(self)
    }

    /// A pane's saved path: a folder on this Mac, or a server address (sftp://…).
    static func url(forPath path: String) -> URL {
        if path.contains("://"), let u = URL(string: path) { return u }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    /// The window's scale (see `UIScale`).
    var ui: CGFloat { window?.ui ?? UIScale.last }

    var isRemote: Bool { !currentURL.isFileURL }

    /// The name a tab shows for this pane.
    var displayName: String {
        if isSearching { return "Search Results" }
        if !currentURL.isFileURL {
            if currentURL.path.isEmpty || currentURL.path == "/" { return RemoteManager.shared.location(for: currentURL)?.displayName ?? currentURL.host ?? "Server" }
            return currentURL.lastPathComponent
        }
        if currentURL.path == "/" { return "This Mac" }
        return PathInput.title(FileManager.default.displayName(atPath: currentURL.path))
    }

    var searchTitle: String {
        let what = state.advancedSearch != nil && state.searchText.isEmpty ? "Advanced Search" : "“\(state.searchText)”"
        return "\(what) in \(searchRoot.map { $0.isFileURL ? FileManager.default.displayName(atPath: $0.path) : $0.lastPathComponent } ?? "")"
    }

    func snapshot() -> PaneState {
        var s = state
        s.path = currentURL.isFileURL ? currentURL.path : currentURL.absoluteString
        s.expanded = expanded.filter { $0.hasPrefix(currentURL.path == "/" ? "/" : currentURL.path + "/") }.sorted()
        return s
    }

    // MARK: Views

    func installFileView() {
        let fv = fileView
        view.setContent(fv.scrollView)
        fv.applyLayoutSettings()
    }

    func setViewMode(_ mode: ViewMode) {
        guard mode != state.viewMode else { return }
        let selection = Set(selectedURLs)
        state.viewMode = mode
        installFileView()
        fileView.reloadAll()
        fileView.select(selection, scroll: true)
        if isActive { focus() }
        stateChanged()
    }

    func focus() { view.window?.makeFirstResponder((shownGallery?.canvas as NSView?) ?? (shownShots?.canvas as NSView?) ?? fileView.focusView) }

    // MARK: Navigation

    func navigate(to url: URL, select: [URL] = [], record: Bool = true, animate: Bool? = nil) {
        var target = url.isFileURL ? url.standardizedFileURL : url
        // A link to a folder opens the folder itself.
        if target.isFileURL, (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            target = target.resolvingSymlinksInPath()
        }
        if isSearching { stopSearch(keepResults: false) }
        if !target.isFileURL { RemoteManager.shared.ensureConnected(target, from: self) }
        // Into a folder slides in from the right; up or back from the left.
        let deeper = animate ?? (target.path.hasPrefix(currentURL.path == "/" ? "/" : currentURL.path + "/"))
        if target != currentURL, Settings.shared.animateFolders { Anim.push(fileView.scrollView, fromRight: deeper) }
        Settings.shared.noteRecent(PathInput.display(target))
        if record, target != currentURL {
            history.removeSubrange((historyIndex + 1)...)
            history.append(target)
            historyIndex = history.count - 1
        }
        let changed = target != currentURL
        if changed { CloudProgress.shared.unwatch(currentURL); CloudProgress.shared.watch(target) }
        currentURL = target
        view.pathBar.url = target
        if changed { rootNodes = []; fileView.reloadAll() }
        if galleryHiddenAt != target.path { galleryHiddenAt = nil }
        updateGallery()
        reload(select: select, scrollToSelection: true)
        tab?.paneChangedFolder(self)
        window?.addressBar.update()
        stateChanged()
    }

    @objc private func iconsRefreshed() { fileView.refreshIcons() }


    var canGoBack: Bool { isSearching || historyIndex > 0 }
    var canGoForward: Bool { historyIndex < history.count - 1 }

    func goBack() {
        if isSearching { endSearch(); return }   // ⌘← leaves the search
        guard canGoBack else { return }
        let from = currentURL
        historyIndex -= 1
        navigate(to: history[historyIndex], select: [from], record: false, animate: false)
    }

    func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        navigate(to: history[historyIndex], record: false, animate: true)
    }

    func goUp() {
        if isSearching { endSearch(); return }
        guard currentURL.path != "/", !currentURL.path.isEmpty else { return }
        navigate(to: currentURL.deletingLastPathComponent(), select: [currentURL], animate: false)
    }

    // MARK: Loading

    /// Re-reads the folder and every folder opened in place inside it, keeping the selection.
    func reload(select: [URL]? = nil, scrollToSelection: Bool = false, completion: (() -> Void)? = nil) {
        if isSearching {
            // Refresh reruns the search (⌘R); changes on disk don't pull results away.
            rerunSearch()
            completion?()
            return
        }
        generation += 1
        reloadCount += 1
        let gen = generation
        let url = currentURL
        let opts = Settings.shared.listingOptions
        let sort = state.sort
        let foldersFirst = Settings.shared.separateFoldersFirst
        let open = expanded
        // A selection asked for (after a rename, say) survives a newer reload taking over this one.
        if let select { pendingSelection = select; pendingScroll = scrollToSelection }
        let asked = pendingSelection != nil
        let scrollToSelection = scrollToSelection || pendingScroll
        view.setLoading(rootNodes.isEmpty)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () throws -> [FileNode] in
                try PaneController.buildTree(url, opts, sort, foldersFirst, open)
            }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                // What's selected now, not when the listing started: the user may have changed it meanwhile.
                let keepSelection = asked ? Set(self.pendingSelection ?? []) : Set(self.selectedURLs)
                self.pendingSelection = nil
                self.pendingScroll = false
                self.view.setLoading(false)
                switch result {
                case .success(let nodes):
                    self.loadError = nil
                    self.rootNodes = nodes
                    self.view.showMessage(nil)
                case .failure(let e):
                    self.loadError = e
                    self.rootNodes = []
                    self.view.showMessage(PaneMessage.forError(e, url: url))
                }
                self.editor.cancelIfPending()
                self.fileView.reloadAll()
                self.fileView.select(keepSelection, scroll: scrollToSelection)
                if url.isFileURL { self.watcher.watch([url.path]) } else { self.watcher.watch([]) }
                self.view.statusBar.needsDisplay = true
                self.updateGallery()
                self.selectionDidChange()
                completion?()
            }
        }
    }

    static func buildTree(_ url: URL, _ opts: ListingOptions, _ sort: SortOrder, _ foldersFirst: Bool, _ open: Set<String>) throws -> [FileNode] {
        func build(_ dir: URL, _ parent: FileNode?) throws -> [FileNode] {
            let raw = dir.isFileURL ? try DirectoryLoader.list(dir, options: opts) : try RemoteManager.shared.list(dir, options: opts)
            let items = Sorter.sort(raw, by: sort, foldersFirst: foldersFirst)
            return items.map { it in
                let n = FileNode(it, parent: parent)
                if n.canOpenInPlace, open.contains(it.url.path) { n.children = (try? build(it.url, n)) ?? [] }
                return n
            }
        }
        return try build(url, nil)
    }

    /// Loads a folder's children for opening it in place.
    func loadChildren(of node: FileNode, then done: @escaping () -> Void) {
        guard !node.isLoadingChildren else { return }
        node.isLoadingChildren = true
        let url = node.url, opts = Settings.shared.listingOptions, sort = state.sort
        let foldersFirst = Settings.shared.separateFoldersFirst, open = expanded
        DispatchQueue.global(qos: .userInitiated).async {
            let raw = url.isFileURL ? try? DirectoryLoader.list(url, options: opts) : try? RemoteManager.shared.list(url, options: opts)
            let items = raw.map { Sorter.sort($0, by: sort, foldersFirst: foldersFirst) } ?? []
            DispatchQueue.main.async {
                node.children = items.map { it in
                    let c = FileNode(it, parent: node)
                    if c.canOpenInPlace, open.contains(it.url.path) {
                        c.children = (try? PaneController.buildTree(it.url, opts, sort, foldersFirst, open)) ?? []
                        c.children?.forEach { $0.parent = c }
                    }
                    return c
                }
                node.isLoadingChildren = false
                done()
            }
        }
    }

    private func filesChanged(_ paths: [String]) {
        // Only a change in a folder on screen (this one, or one open in place) reloads: the watch covers everything below,
        // and a deep change — an app's caches under ~/Library, a bundle being erased in the Trash — would reload nonstop.
        let shown = Set(([currentURL.path] + expanded).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        guard paths.contains(where: { shown.contains(URL(fileURLWithPath: $0).resolvingSymlinksInPath().path) }) else { return }
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            if self.editor.isEditing { return }   // don't pull the row out from under a name being typed
            self.reload()
        }
    }

    @objc private func settingsChanged(_ n: Notification) {
        switch n.object as? String {
        case "showHiddenFiles", "separateFilesAndFolders", "showDSStore", "showAppleDouble", "showSystemFiles": reload()
        case "showPanePathBars", "pathbarWrap", "showAddressBar":
            view.needsLayout = true
        case "showStatusBar", "showPaneButtons", "dimNonFocusedPanes":
            view.needsLayout = true
            view.needsDisplay = true
            view.topBar.needsDisplay = true
            activeStateChanged()
            updateStatusBar()
        default:
            let keep = Set(selectedURLs)
            fileView.applyLayoutSettings()
            fileView.reloadAll()
            fileView.select(keep, scroll: false)
        }
    }

    // MARK: Selection

    var selectedNodes: [FileNode] { shownGallery?.selectedNodes() ?? shownShots?.selectedNodes() ?? fileView.selectedNodes().filter { $0.pending == nil } }
    var selectedItems: [FileItem] { selectedNodes.map(\.item) }
    var selectedURLs: [URL] { selectedNodes.map(\.url) }

    func selectionDidChange() {
        updateStatusBar()
        if isActive { window?.activeSelectionChanged() }
    }

    func updateStatusBar() {
        guard Settings.shared.showStatusBar else { return }
        let total = rootNodes.count
        let sel = selectedItems
        var parts = ["\(total) item\(total == 1 ? "" : "s")"]
        if !sel.isEmpty {
            let bytes = sel.compactMap(\.size).reduce(0, +)
            parts.append("\(sel.count) selected" + (bytes > 0 ? " (\(SizeFormat.string(bytes, units: Settings.shared.sizeUnits)))" : ""))
        }
        if let free = Volumes.freeSpace(at: currentURL) {
            parts.append("\(SizeFormat.string(free, units: Settings.shared.sizeUnits)) available")
        }
        view.statusBar.text = parts.joined(separator: "  ·  ")
    }

    func node(for url: URL) -> FileNode? {
        func find(_ nodes: [FileNode]) -> FileNode? {
            for n in nodes {
                if n.url == url { return n }
                if let c = n.children, url.path.hasPrefix(n.url.path + "/"), let f = find(c) { return f }
            }
            return nil
        }
        return find(rootNodes)
    }

    /// Where new items and pastes go: in list view, into a selected folder that's open in place (or the
    /// open folder holding the selection); otherwise the pane's folder.
    func targetFolder() -> (url: URL, node: FileNode?) {
        guard state.viewMode == .list, let first = fileView.selectedNodes().first else { return (currentURL, nil) }
        if first.canOpenInPlace, listView.isExpanded(first) { return (first.url, first) }
        if let p = first.parent { return (p.url, p) }
        return (currentURL, nil)
    }

    // MARK: State

    func sort(by key: SortKey) {
        state.sort = state.sort.choosing(key)
        if isSearching {
            searchByRelevance = false
            sortSearchResults()
            stateChanged()
            listView.updateSortIndicator()
            return
        }
        reload()
        stateChanged()
        listView.updateSortIndicator()
    }

    func stateChanged() {
        tab?.window?.stateChanged()
    }

    // MARK: Search

    /// Searches this folder and everything in it. Results stream in.
    func startSearch(_ text: String, spec: SearchSpec? = nil) {
        let root = isSearching ? (searchRoot ?? currentURL) : currentURL
        stopSearch(keepResults: false)
        state.searchText = text
        state.advancedSearch = spec ?? state.advancedSearch
        searchQuery = SearchQuery.parse(text)
        searchRoot = root
        isSearching = true
        updateGallery()
        searchByRelevance = true
        rootNodes = []
        loadError = nil
        view.showMessage(nil)
        fileView.reloadAll()
        listView.applyLayoutSettings()
        let s = FolderSearch()
        folderSearch = s
        let job = SearchJob(search: s, in: root, text: text, pane: self)
        searchJob = job
        JobManager.shared.add(job)
        var opts = Settings.shared.listingOptions
        if Settings.shared.searchIncludesHidden { opts.showHidden = true }
        let advanced = state.advancedSearch
        let lister: ((URL) throws -> [FileItem])? = root.isFileURL ? nil : { try RemoteManager.shared.list($0, options: opts) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            s.run(in: root, text: text, spec: advanced, options: opts, list: lister, batch: { items, _ in
                DispatchQueue.main.async { self?.addSearchResults(items, from: s) }
            }, done: { _ in
                DispatchQueue.main.async {
                    guard let self, self.folderSearch === s else { return }
                    job.state = .finished
                    job.finishedAt = Date()
                    self.updateStatusBar()
                    if self.rootNodes.isEmpty { self.view.showMessage(PaneMessage(title: "No results", detail: "Nothing in “\(root.lastPathComponent)” matches “\(text)”.", actions: [])) }
                }
            })
        }
        tab?.paneChangedFolder(self)
        window?.addressBar.update()
        updateStatusBar()
    }

    private func addSearchResults(_ items: [FileItem], from s: FolderSearch) {
        guard folderSearch === s, isSearching else { return }
        let keep = Set(selectedURLs)
        rootNodes += items.map { FileNode($0, parent: nil) }
        sortSearchResults()
        fileView.select(keep, scroll: false)
        searchJob?.changed(force: false)
        updateStatusBar()
    }

    func sortSearchResults() {
        guard isSearching else { return }
        let keep = Set(selectedURLs)
        if searchByRelevance, !searchQuery.words.isEmpty, let root = searchRoot {
            let base = root.pathComponents.count
            let q = searchQuery
            rootNodes.sort { a, b in
                q.score(a.item, depth: a.url.pathComponents.count - base) > q.score(b.item, depth: b.url.pathComponents.count - base)
            }
        } else {
            let sorted = Sorter.sort(rootNodes.map(\.item), by: state.sort, foldersFirst: Settings.shared.separateFoldersFirst)
            let byURL = Dictionary(rootNodes.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
            rootNodes = sorted.compactMap { byURL[$0.url] }
        }
        fileView.reloadAll()
        fileView.select(keep, scroll: false)
    }

    func rerunSearch() {
        guard isSearching else { return }
        let text = state.searchText
        let root = searchRoot
        isSearching = false
        if let root { currentURL = root }
        startSearch(text, spec: state.advancedSearch)
    }

    /// Stops the search; results stay until the search is left.
    func searchStopped() {
        folderSearch?.cancel()
        searchJob?.state = .finished
    }

    private func stopSearch(keepResults: Bool) {
        folderSearch?.cancel()
        folderSearch = nil
        if let j = searchJob { JobManager.shared.remove(j) }
        searchJob = nil
        if !keepResults { isSearching = false }
    }

    /// Leaves search mode and shows the folder again.
    func endSearch() {
        guard isSearching else { return }
        stopSearch(keepResults: false)
        state.searchText = ""
        state.advancedSearch = nil
        view.searchPanel?.removeFromSuperview()
        view.searchPanel = nil
        listView.applyLayoutSettings()
        rootNodes = []
        fileView.reloadAll()
        reload(select: [], scrollToSelection: false)
        tab?.paneChangedFolder(self)
        window?.addressBar.update()
        view.needsLayout = true
    }
}

// MARK: - Inline naming

/// Typing a name for a new item, or renaming one, right in the list or grid.
final class InlineEditor: NSObject, NSTextFieldDelegate {
    enum Mode { case rename(FileNode), create(FileNode, in: URL) }
    weak var pane: PaneController?
    private(set) var mode: Mode?
    private weak var field: NSTextField?
    private var original = ""
    private var cancelled = false
    private var finishing = false

    var isEditing: Bool { mode != nil }

    func begin(_ mode: Mode, field: NSTextField, text: String, range: NSRange) {
        self.mode = mode
        self.field = field
        original = text
        cancelled = false
        finishing = false
        field.stringValue = text
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.drawsBackground = true
        field.backgroundColor = Theme.current.background.withAlphaComponent(0.9)
        field.focusRingType = .none
        field.delegate = self
        field.window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = range
    }

    func cancelIfPending() {
        if isEditing { finish(commit: false) }
    }

    /// For the self-test: types a name and presses Return.
    func commit(typing text: String) {
        if let ed = field?.currentEditor() as? NSTextView { ed.string = text } else { field?.stringValue = text }
        finish(commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { finish(commit: false); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) { finish(commit: true); return true }
        if sel == #selector(NSResponder.insertTab(_:)) || sel == #selector(NSResponder.insertBacktab(_:)) { finish(commit: true); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // Clicking elsewhere keeps what was typed, as in Finder.
        if !finishing { finish(commit: true) }
    }

    private func finish(commit: Bool) {
        guard let mode, !finishing else { return }
        finishing = true
        let f = field
        let text = f?.stringValue ?? ""
        if let f {
            f.delegate = nil
            if f.currentEditor() != nil { f.abortEditing() }
            f.isEditable = false
            f.isSelectable = false
            f.drawsBackground = false
        }
        self.mode = nil
        self.field = nil
        guard let pane else { return }
        switch mode {
        case .rename(let node):
            if commit, text != node.item.name, !text.isEmpty { pane.commitRename(node, to: text) }
            else { f?.stringValue = node.item.name }
        case .create(let node, let dir):
            pane.removePlaceholder(node)
            if commit, !text.trimmingCharacters(in: .whitespaces).isEmpty { pane.commitCreate(node.pending ?? .file, named: text, in: dir) }
        }
        pane.focus()
    }
}
