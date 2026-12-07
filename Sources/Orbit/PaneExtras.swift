import AppKit
import OrbitCore
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// A server item's address (sftp://…), for drags between Orbit panes.
    static let orbitRemoteURL = NSPasteboard.PasteboardType("io.github.pvn-ptl.orbit.remote-url")
    /// Set alongside it when the server item is a folder, so it can be added to the sidebar.
    static let orbitRemoteFolder = NSPasteboard.PasteboardType("io.github.pvn-ptl.orbit.remote-folder")
}

/// Drags remote items: Finder gets a file promise (downloaded on drop); Orbit panes get the address.
final class RemotePromiseProvider: NSFilePromiseProvider {
    var remoteURL: URL?
    var isFolder = false
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.orbitRemoteURL] + (isFolder ? [.orbitRemoteFolder] : [])
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .orbitRemoteURL || type == .orbitRemoteFolder { return remoteURL?.absoluteString }
        return super.pasteboardPropertyList(forType: type)
    }
}

extension PaneController {
    /// What a list or grid row writes to the pasteboard when dragged.
    func pasteboardWriter(for node: FileNode) -> NSPasteboardWriting? {
        guard node.pending == nil else { return nil }
        if node.url.isFileURL { return node.url as NSURL }
        let promise = RemoteFilePromise(url: node.url)
        let p = RemotePromiseProvider(fileType: UTType.data.identifier, delegate: promise)
        p.remoteURL = node.url
        p.isFolder = node.item.isFolder
        p.userInfo = promise   // keeps the delegate alive for the drag
        return p
    }

    /// The window grew or shrank enough to change the scale: re-measure everything.
    func applyScale() {
        let keep = Set(selectedURLs)
        fileView.applyLayoutSettings()
        fileView.reloadAll()
        fileView.select(keep, scroll: false)
        view.pathBar.url = currentURL
        view.pathBar.rescale()
        view.needsLayout = true
        view.searchPanel?.needsLayout = true
        view.statusBar.needsLayout = true
    }

    // MARK: Calculate Size and Compress

    /// ⇧⌘S: adds up the selected folders (or this folder) and shows the totals in the Size column.
    func calculateSize() {
        let folders = selectedItems.filter(\.isFolder).map(\.url)
        let targets = folders.isEmpty ? [currentURL] : folders
        guard targets.allSatisfy(\.isFileURL) else { NSSound.beep(); return }
        let job = SizeJob(folders: targets)
        job.onFinish = { [weak self] _ in
            guard let self else { return }
            let keep = Set(self.selectedURLs)
            self.fileView.reloadAll()
            self.fileView.select(keep, scroll: false)
            self.updateStatusBar()
            if targets.count == 1, let s = SizeCache.shared.size(for: DirectoryLoader.item(at: targets[0]) ?? self.rootNodes[0].item) {
                ToastCenter.shared.show("“\(targets[0].lastPathComponent)” is \(SizeFormat.string(s, units: Settings.shared.sizeUnits))", style: .success, symbol: "scalemass.fill")
            }
        }
        JobManager.shared.add(job)
        job.start()
    }

    /// Compress: one item → “name.zip”, several → “Archive.zip”, beside them.
    func compressSelection() {
        let urls = selectedURLs.filter(\.isFileURL)
        guard !urls.isEmpty else { NSSound.beep(); return }
        let dir = urls[0].deletingLastPathComponent()
        let name = ArchiveNaming.name(for: urls) { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
        // Several items: name the archive first (one item keeps its own name, as Finder does).
        guard urls.count > 1, !SelfTest.requested, let w = view.window else { compress(urls, to: dir.appendingPathComponent(name)); return }
        let alert = NSAlert()
        alert.messageText = "Compress \(urls.count) items"
        alert.informativeText = "Name the archive:"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = (name as NSString).deletingPathExtension
        alert.accessoryView = field
        alert.addButton(withTitle: "Compress")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: w) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            var base = field.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
            if base.isEmpty { base = (name as NSString).deletingPathExtension }
            if base.lowercased().hasSuffix(".zip") { base = String(base.dropLast(4)) }
            var out = dir.appendingPathComponent(base + ".zip"), n = 2
            while FileManager.default.fileExists(atPath: out.path) { out = dir.appendingPathComponent("\(base) \(n).zip"); n += 1 }
            self?.compress(urls, to: out)
        }
    }

    private func compress(_ urls: [URL], to out: URL) {
        let job = CompressJob(items: urls, output: out)
        job.onFinish = { [weak self] made in
            self?.reload(select: made, scrollToSelection: true)
            Haptics.shared.completed()
            ToastCenter.shared.show("Made “\(out.lastPathComponent)”", style: .success, symbol: "archivebox.fill")
        }
        JobManager.shared.add(job)
        job.start()
    }

    // MARK: Servers

    func remoteCreate(_ kind: FileNode.Pending, named name: String, in dir: URL) {
        let target = dir.appendingPathComponent(name)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                if kind == .folder { try VFS.makeDirectory(target) } else {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-empty-\(UUID().uuidString)")
                    FileManager.default.createFile(atPath: tmp.path, contents: Data())
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    try VFS.copyData(tmp, to: target, offset: 0, control: TransferControl()) { _ in }
                }
                DispatchQueue.main.async { self.reload(select: [target], scrollToSelection: true) }
            } catch {
                DispatchQueue.main.async { self.showError(error, "Couldn't create “\(name)”") }
            }
        }
    }

    func remoteRename(_ node: FileNode, to name: String) {
        let target = node.url.deletingLastPathComponent().appendingPathComponent(name)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try VFS.rename(node.url, to: target, replacing: false)
                DispatchQueue.main.async { self.reload(select: [target], scrollToSelection: true) }
            } catch {
                DispatchQueue.main.async { self.showError(error, "Couldn't rename “\(node.item.name)”"); self.reload() }
            }
        }
    }
}
