import AppKit
import OrbitCore
import UniformTypeIdentifiers

/// The system clipboard plus Orbit's cut flag (see `CutState`).
enum Clipboard {
    static var cut: CutState?
    /// The system clipboard; the self-test swaps in a private one.
    static var board = NSPasteboard.general

    static func put(_ urls: [URL], cut isCut: Bool) {
        let pb = board
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        cut = isCut ? CutState(changeCount: pb.changeCount, urls: urls) : nil
    }

    static var urls: [URL] {
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static func opForPaste(forceMove: Bool) -> TransferOp {
        CutState.pasteOp(cut: cut, clipboardChangeCount: board.changeCount, forceMove: forceMove)
    }

    /// After a move the files aren't where they were, so the clipboard is emptied.
    static func clearAfterMove() {
        board.clearContents()
        cut = nil
    }
}

/// Copies and moves run as jobs in the Job Manager; name clashes go to the conflict resolver.
enum Transfers {
    static func run(_ op: TransferOp, _ sources: [URL], to dest: URL, in window: NSWindow?, done: (([URL]) -> Void)? = nil) {
        JobManager.shared.transfer(op, sources, to: dest) { results in
            done?(results)
            if !results.isEmpty, let w = window?.delegate as? BrowserWindowController, let v = window?.contentView {
                w.halo.ripple(at: v.convert(window!.mouseLocationOutsideOfEventStream, from: nil))
            }
        }
    }

    /// Finder's drop rules: same volume moves, another volume copies; ⌥ copies, ⌘ moves.
    static func dropOperation(_ info: NSDraggingInfo, sources: [URL], dest: URL) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        if mask == .copy { return .copy }
        if mask == .generic || mask == .move { return .move }
        if mask == .link { return [] }
        let local = sources.allSatisfy { VFS.sameVolume($0, dest) }
        if local, mask.contains(.move) || mask.contains(.generic) { return .move }
        return mask.contains(.copy) ? .copy : (mask.contains(.generic) ? .generic : [])
    }

    static func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        let local = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        // Items dragged from a server pane carry their sftp://… address.
        let remote = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: .orbitRemoteURL) }.compactMap(URL.init(string:))
        return local + remote
    }

    /// Validates a file drop on a folder: nothing dropped on itself or inside itself.
    static func validate(_ info: NSDraggingInfo, onto dest: URL) -> NSDragOperation {
        let urls = fileURLs(info)
        guard !urls.isEmpty else { return [] }
        if urls.contains(where: { VFS.isSameOrInside(dest, $0) }) { return [] }
        return dropOperation(info, sources: urls, dest: dest)
    }

    static func performDrop(_ info: NSDraggingInfo, onto dest: URL, window: NSWindow?, done: (([URL]) -> Void)? = nil) -> Bool {
        let urls = fileURLs(info)
        let op = validate(info, onto: dest)
        guard !op.isEmpty else { return false }
        run(op == .copy ? .copy : .move, urls, to: dest, in: window, done: done)
        return true
    }
}

extension PaneController {
    var hostWindow: NSWindow? { view.window }

    func showError(_ error: Error, _ title: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error.localizedDescription
        a.alertStyle = .warning
        if let w = hostWindow { a.beginSheetModal(for: w) } else { a.runModal() }
    }

    // MARK: Opening

    /// Double-click / ⌘↓: folders open here, files and apps open in their app.
    func openSelection(newTab: Bool = false) {
        let nodes = selectedNodes
        guard !nodes.isEmpty else { return }
        let folders = nodes.filter { $0.item.isFolder }
        let files = nodes.filter { !$0.item.isFolder }
        for f in files { if f.url.isFileURL { NSWorkspace.shared.open(f.url) } else { RemoteManager.shared.openForEditing(f.url) } }
        if newTab {
            for f in folders { window?.openInNewTab(f.url) }
        } else if let first = folders.first {
            navigate(to: first.url)
            for f in folders.dropFirst() { window?.openInNewTab(f.url) }
        }
    }

    func open(_ node: FileNode, newTab: Bool) {
        if node.item.isFolder {
            if newTab { window?.openInNewTab(node.url) } else { navigate(to: node.url) }
        } else if !node.url.isFileURL {
            RemoteManager.shared.openForEditing(node.url)
        } else {
            NSWorkspace.shared.open(node.url)
        }
    }

    func openInTerminal(_ url: URL) {
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([url], withApplicationAt: Settings.shared.terminalApp, configuration: cfg) { _, err in
            if let err { DispatchQueue.main.async { self.showError(err, "Couldn't open Terminal") } }
        }
    }

    func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, err in
            if let err { DispatchQueue.main.async { self.showError(err, "Couldn't open with that app") } }
        }
    }

    // MARK: Creating

    func beginCreate(_ kind: FileNode.Pending) {
        guard loadError == nil else { NSSound.beep(); return }
        editor.cancelIfPending()
        let (dir, parentNode) = targetFolder()
        let node = FileNode.placeholder(in: dir, kind, parent: parentNode)
        if let parentNode {
            var c = parentNode.children ?? []
            c.insert(node, at: kind == .folder ? 0 : c.firstIndex(where: { !$0.item.isFolder }) ?? c.count)
            parentNode.children = c
        } else {
            rootNodes.insert(node, at: kind == .folder || !Settings.shared.separateFoldersFirst ? 0
                             : rootNodes.firstIndex(where: { !$0.item.isFolder }) ?? rootNodes.count)
        }
        fileView.reloadAll()
        fileView.reveal(node)
        if let field = fileView.beginEditing(node, range: NSRange(location: 0, length: 0)) {
            editor.begin(.create(node, in: dir), field: field, text: "", range: NSRange(location: 0, length: 0))
        }
    }

    func removePlaceholder(_ node: FileNode) {
        if let p = node.parent { p.children?.removeAll { $0 === node } } else { rootNodes.removeAll { $0 === node } }
        fileView.reloadAll()
    }

    func commitCreate(_ kind: FileNode.Pending, named name: String, in dir: URL) {
        if !dir.isFileURL { remoteCreate(kind, named: name, in: dir); return }
        do {
            let u = kind == .folder ? try FileOps.createFolder(named: name, in: dir) : try FileOps.createFile(named: name, in: dir)
            UndoHistory.shared.record(.created(name: kind == .folder ? "New Folder" : "New File", urls: [u]))
            if dir != currentURL { expanded.insert(dir.path) }
            reload(select: [u], scrollToSelection: true)
        } catch {
            showError(error, kind == .folder ? "Couldn't create the folder" : "Couldn't create the file")
        }
    }

    func newFolderWithSelection() {
        let items = selectedURLs
        guard !items.isEmpty else { NSSound.beep(); return }
        let dir = items[0].deletingLastPathComponent()
        let name = NameRules.unique("New Folder", hasExtension: false, exists: NameRules.existsIn(dir))
        guard dir.isFileURL else { NSSound.beep(); return }
        do {
            let inside = items.filter { $0.deletingLastPathComponent() == dir }
            let folder = try FileOps.newFolder(named: name, in: dir, containing: inside)
            UndoHistory.shared.record(.grouped(folder: folder, moved: inside.map { ($0, folder.appendingPathComponent($0.lastPathComponent)) }))
            reload(select: [folder], scrollToSelection: true) { [weak self] in
                guard let self, let n = self.node(for: folder) else { return }
                self.beginRename(n)
            }
        } catch { showError(error, "Couldn't make the folder") }
    }

    // MARK: Renaming, duplicating, linking

    func beginRename(_ node: FileNode? = nil) {
        guard let node = node ?? selectedNodes.first else { NSSound.beep(); return }
        editor.cancelIfPending()
        fileView.select([node.url], scroll: true)
        let range = NameRules.renameSelection(node.item.name, hasExtension: !node.item.isFolder)
        if let field = fileView.beginEditing(node, range: range) {
            editor.begin(.rename(node), field: field, text: node.item.name, range: range)
        }
    }

    func commitRename(_ node: FileNode, to name: String) {
        if !node.url.isFileURL { remoteRename(node, to: name); return }
        do {
            let u = try FileOps.rename(node.url, to: name)
            UndoHistory.shared.record(.rename(from: node.url, to: u))
            // Folders open in place stay open under their new name.
            let old = node.url.path
            expanded = Set(expanded.map { $0 == old || $0.hasPrefix(old + "/") ? u.path + $0.dropFirst(old.count) : $0 })
            reload(select: [u], scrollToSelection: true)
        } catch {
            showError(error, "Couldn't rename “\(node.item.name)”")
            reload()
        }
    }

    func duplicateSelection() {
        let urls = selectedURLs
        guard !urls.isEmpty else { NSSound.beep(); return }
        DispatchQueue.global(qos: .userInitiated).async {
            var made: [URL] = []
            var failure: Error?
            for u in urls { do { made.append(try FileOps.duplicate(u)) } catch { failure = error } }
            DispatchQueue.main.async {
                if !made.isEmpty { UndoHistory.shared.record(.created(name: "Duplicate", urls: made)) }
                if let failure { self.showError(failure, "Couldn't duplicate everything") }
                self.reload(select: made, scrollToSelection: true)
            }
        }
    }

    func createSymlinks() {
        let urls = selectedURLs
        guard !urls.isEmpty else { NSSound.beep(); return }
        var made: [URL] = []
        for u in urls {
            do { made.append(try FileOps.createSymlink(to: u)) } catch { showError(error, "Couldn't create the link"); break }
        }
        if !made.isEmpty { UndoHistory.shared.record(.created(name: "Create Symlink", urls: made)) }
        reload(select: made, scrollToSelection: true)
    }

    // MARK: Deleting

    func moveSelectionToTrash() {
        let urls = selectedURLs
        guard !urls.isEmpty else { NSSound.beep(); return }
        // Servers have no Trash: deleting there is immediate.
        if urls.contains(where: { !$0.isFileURL }) { deleteSelectionPermanently(); return }
        // Already in the Trash: the only way on is erasing, which asks first.
        if urls.allSatisfy({ TrashCan.contains($0.path) }) { deleteSelectionPermanently(); return }
        let next = neighbourAfterRemoving(urls)
        let r = FileOps.trash(urls)
        let undoable = r.moved.compactMap { p in p.trashed.map { (original: p.original, trashed: $0) } }
        if !undoable.isEmpty { UndoHistory.shared.record(.trash(undoable)) }
        if !r.moved.isEmpty {
            ToastCenter.shared.show(r.moved.count == 1 ? "Moved “\(r.moved[0].original.lastPathComponent)” to the Trash" : "Moved \(r.moved.count) items to the Trash",
                                    symbol: "trash.fill", action: ("Undo", { UndoHistory.shared.undo() }))
        }
        if let f = r.failed.first {
            showError(f.error, r.failed.count == 1 ? "Couldn't move “\(f.url.lastPathComponent)” to the Trash" : "Couldn't move \(r.failed.count) items to the Trash")
        }
        reload(select: next.map { [$0] } ?? [])
    }

    func deleteSelectionPermanently() {
        let urls = selectedURLs
        guard !urls.isEmpty else { NSSound.beep(); return }
        // In the Trash: erased the way Empty Trash erases (in the background, unlocking what's locked, as an administrator if need be).
        if urls.allSatisfy({ $0.isFileURL && TrashCan.contains($0.path) }) { TrashEmptier.shared.confirm(in: hostWindow, items: urls); return }
        let go = {
            let next = self.neighbourAfterRemoving(urls)
            do {
                let local = urls.filter(\.isFileURL)
                if !local.isEmpty { try FileOps.deletePermanently(local) }
                for u in urls where !u.isFileURL { try VFS.removeTree(u) }
            } catch { self.showError(error, "Couldn't delete everything") }
            self.reload(select: next.map { [$0] } ?? [])
        }
        guard Settings.shared.warnBeforePermanentDelete || urls.contains(where: { !$0.isFileURL }) else { go(); return }
        let a = NSAlert()
        a.messageText = urls.count == 1 ? "Delete “\(urls[0].lastPathComponent)” immediately?" : "Delete \(urls.count) items immediately?"
        a.informativeText = urls.contains(where: { !$0.isFileURL }) ? "Servers don't have a Trash, so this can't be undone." : "They won't go to the Trash. You can't undo this."
        a.alertStyle = .critical
        a.addButton(withTitle: "Delete").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        guard let w = hostWindow else { if a.runModal() == .alertFirstButtonReturn { go() }; return }
        a.beginSheetModal(for: w) { if $0 == .alertFirstButtonReturn { go() } }
    }

    /// The row to select after the selection goes away.
    private func neighbourAfterRemoving(_ urls: [URL]) -> URL? {
        let gone = Set(urls)
        let flat = listView.visibleURLs(fallback: rootNodes.map(\.url))
        guard let lastIdx = flat.lastIndex(where: { gone.contains($0) }) else { return nil }
        return flat[(lastIdx + 1)...].first { !gone.contains($0) } ?? flat[..<lastIdx].last { !gone.contains($0) }
    }

    // MARK: Clipboard

    func copySelection(cut: Bool) {
        let urls = selectedURLs
        guard !urls.isEmpty else { NSSound.beep(); return }
        if cut && Settings.shared.moveBehavior == .copyMove { Clipboard.put(urls, cut: false); return }
        Clipboard.put(urls, cut: cut)
    }

    func paste(forceMove: Bool, into folder: URL? = nil) {
        let urls = Clipboard.urls
        guard !urls.isEmpty else { NSSound.beep(); return }
        let dest = folder ?? targetFolder().url
        let op = Clipboard.opForPaste(forceMove: forceMove)
        if dest != currentURL { expanded.insert(dest.path) }
        Transfers.run(op, urls, to: dest, in: hostWindow) { [weak self] results in
            if op == .move { Clipboard.clearAfterMove() }
            self?.reload(select: results, scrollToSelection: true)
        }
    }

    func sendSelectionToOtherPane(move: Bool) {
        let urls = selectedURLs
        guard !urls.isEmpty, let other = tab?.otherPane(than: self) else { NSSound.beep(); return }
        Transfers.run(move ? .move : .copy, urls, to: other.currentURL, in: hostWindow) { results in
            other.reload(select: results, scrollToSelection: true)
        }
    }

    func copyPaths() {
        let paths = selectedURLs.map(PathInput.display)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
        ToastCenter.shared.show(paths.count == 1 ? "Copied “\(paths[0])”" : "Copied \(paths.count) paths", style: .success, symbol: "doc.on.clipboard.fill")
    }

    func invertSelection() {
        let all = Set(fileView === listView ? listView.visibleURLs(fallback: []) : rootNodes.map(\.url))
        fileView.select(all.subtracting(selectedURLs), scroll: false)
    }

    // MARK: Icon size

    func zoomIcons(_ step: Int) {
        if state.viewMode == .list {
            let all = ListIconSize.allCases
            if step == 0 { state.listIconSize = Settings.shared.defaultListIconSize }
            else { state.listIconSize = all[min(max(0, state.listIconSize.rawValue + step), all.count - 1)] }
        } else {
            let steps: [Double] = [32, 48, 64, 80, 96, 128, 160, 200, 256]
            if step == 0 { state.gridIconSize = Settings.shared.defaultGridIconSize }
            else {
                let i = steps.firstIndex { $0 >= state.gridIconSize } ?? steps.count - 1
                state.gridIconSize = steps[min(max(0, i + step), steps.count - 1)]
            }
        }
        let keep = Set(selectedURLs)
        fileView.applyLayoutSettings()
        fileView.reloadAll()
        fileView.select(keep, scroll: true)
        stateChanged()
    }

    // MARK: Context menus

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let nodes = selectedNodes
        func add(_ title: String, _ action: @escaping () -> Void, enabled: Bool = true) {
            let i = ClosureMenuItem(title: title, run: action)
            i.isEnabled = enabled
            m.addItem(i)
        }
        let behavior = Settings.shared.moveBehavior
        if nodes.isEmpty {
            add("New File") { self.beginCreate(.file) }
            add("New Folder") { self.beginCreate(.folder) }
            m.addItem(.separator())
            add("Paste", { self.paste(forceMove: false, into: self.currentURL) }, enabled: !Clipboard.urls.isEmpty)
            if behavior != .cutPaste { add("Move Here", { self.paste(forceMove: true, into: self.currentURL) }, enabled: !Clipboard.urls.isEmpty) }
            m.addItem(.separator())
            if currentURL.isFileURL { add("Open in Terminal") { self.openInTerminal(self.currentURL) } }
            add("Copy Path") { self.window?.addressBar.field.copyPath() }
            if currentURL.isFileURL { add("Calculate Size") { self.calculateSize() } }
            m.addItem(.separator())
            add("Advanced Search…") { self.showAdvancedSearch() }
            m.addItem(.separator())
            add(Settings.shared.showHidden ? "Hide Hidden Files" : "Show Hidden Files") { Settings.shared.showHidden.toggle() }
            return m
        }
        let urls = nodes.map(\.url)
        let folders = nodes.filter { $0.item.isFolder }
        add("Open") { self.openSelection() }
        m.addItem(openWithItem(urls))
        if !folders.isEmpty {
            add(folders.count > 1 ? "Open in New Tabs" : "Open in New Tab") { folders.forEach { self.window?.openInNewTab($0.url) } }
            add("Open in New Pane") { folders.forEach { self.tab?.addPane(after: self, at: $0.url) } }
        }
        if folders.count == 1 && nodes.count == 1 && urls[0].isFileURL { add("Open in Terminal") { self.openInTerminal(folders[0].url) } }
        if isSearching, nodes.count == 1 {
            add("Show in Enclosing Folder") { self.endSearch(); self.navigate(to: urls[0].deletingLastPathComponent(), select: urls) }
        }
        if let n = nodes.first, !n.url.isFileURL, RemoteManager.shared.isEditing(n.url) { add("Stop Editing") { RemoteManager.shared.stopEditing(n.url) } }
        m.addItem(.separator())
        if nodes.count == 1 { add("Rename") { self.beginRename(nodes[0]) } }
        add("Duplicate") { self.duplicateSelection() }
        add("Create Symlink") { self.createSymlinks() }
        m.addItem(.separator())
        if behavior != .copyMove { add("Cut") { self.copySelection(cut: true) } }
        add("Copy") { self.copySelection(cut: false) }
        if folders.count == 1 && nodes.count == 1 {
            add("Paste Into", { self.paste(forceMove: false, into: folders[0].url) }, enabled: !Clipboard.urls.isEmpty)
            if behavior != .cutPaste { add("Move Into", { self.paste(forceMove: true, into: folders[0].url) }, enabled: !Clipboard.urls.isEmpty) }
        }
        if nodes.count == 1 { add("Copy Path") { self.copyPaths() } }
        if urls.allSatisfy(\.isFileURL) {
            let share = ClosureMenuItem(title: "Share…") { self.share(urls) }
            m.addItem(share)
            add("Compress") { self.compressSelection() }
            if !folders.isEmpty { add("Calculate Size") { self.calculateSize() } }
            // Photo Desk, the globe and Mole.
            if folders.count == 1, nodes.count == 1 {
                let f = folders[0].url
                if !f.pathExtension.lowercased().hasSuffix("app") {
                    add("Cull in Photo Desk") { PhotoDeskWindow.show(folder: f) }
                    add("Show Photos on Globe") { PhotoGlobeWindow.show(folder: f) }
                    add("Analyze Disk Space") { MacCareWindow.show(.disk, folder: f) }
                }
            }
            if nodes.count == 1, urls[0].pathExtension.lowercased() == "app", MoleCLI.installed {
                add("Uninstall with Mole…") { MacCareWindow.show(.uninstall, app: urls[0].path) }
            }
            let cloud = nodes.compactMap(\.item.cloud)
            if !cloud.isEmpty || urls.contains(where: CloudPlaces.isCloud) {
                m.addItem(.separator())
                add("Download Now", { self.downloadNow(urls) }, enabled: cloud.contains { $0 == .onlineOnly } || !folders.isEmpty)
                add("Remove Download", { self.removeDownload(urls) }, enabled: cloud.contains { $0 == .downloaded } || !folders.isEmpty)
            }
        }
        m.addItem(.separator())
        if urls.allSatisfy(\.isFileURL) { add("Move to Trash") { self.moveSelectionToTrash() } }
        add("Delete Immediately…") { self.deleteSelectionPermanently() }
        return m
    }

    private func openWithItem(_ urls: [URL]) -> NSMenuItem {
        let item = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let first = urls[0]
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: first)
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: first)
        // Folders: any app that opens folders (editors, terminals), not just Finder.
        if apps.isEmpty || (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            apps += NSWorkspace.shared.urlsForApplications(toOpen: .folder)
        }
        var seen = Set<String>()
        apps = apps.filter { seen.insert($0.path).inserted && $0.lastPathComponent != "Orbit.app" }
        if let d = defaultApp, let i = apps.firstIndex(of: d) { apps.insert(apps.remove(at: i), at: 0) }
        for (i, app) in apps.prefix(30).enumerated() {
            var name = FileManager.default.displayName(atPath: app.path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
            let mi = ClosureMenuItem(title: i == 0 && app == defaultApp ? "\(name) (default)" : name) { self.open(urls, with: app) }
            let icon = Icons.icon(forPath: app.path)
            icon.size = NSSize(width: 16, height: 16)
            mi.image = icon
            sub.addItem(mi)
            if i == 0 && app == defaultApp && apps.count > 1 { sub.addItem(.separator()) }
        }
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "Other…") {
            let p = NSOpenPanel()
            p.directoryURL = URL(fileURLWithPath: "/Applications")
            p.allowedContentTypes = [.application]
            p.prompt = "Open"
            if p.runModal() == .OK, let app = p.url { self.open(urls, with: app) }
        })
        item.submenu = sub
        return item
    }

    func share(_ urls: [URL]) {
        let picker = NSSharingServicePicker(items: urls)
        let v = fileView.focusView
        let point = v.window.map { v.convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? .zero
        picker.show(relativeTo: NSRect(origin: point, size: NSSize(width: 1, height: 1)), of: v, preferredEdge: .maxY)
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
