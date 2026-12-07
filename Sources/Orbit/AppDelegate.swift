import AppKit
import OrbitCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private(set) var windows: [BrowserWindowController] = []
    private var saveScheduled = false

    /// Installed before launch finishes, so a reveal request that launched Orbit isn't missed.
    func applicationWillFinishLaunching(_ notification: Notification) {
        DefaultBrowser.installRevealHandler(self, selector: #selector(handleReveal(_:withReply:)))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        ThemeStore.shared.start()
        NSApp.appearance = Theme.current.appearance
        NSApp.mainMenu = MainMenu.build()
        Volumes.startObserving()
        WorkspaceStore.shared.load()
        RemoteManager.shared.start()
        CardWatcher.shared.start()
        DialogFollower.shared.start()
        NSApp.registerServicesMenuSendTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")], returnTypes: [])
        if Settings.shared.hapticsEnabled && Settings.shared.mouseHaptics { Haptics.shared.connect() }
        if SelfTest.requested { SelfTest.start(); return }
        AppDelegate.addScreenshotsToSidebar()
        restoreOrOpen()
        NSApp.activate()
    }

    private func restoreOrOpen() {
        if Settings.shared.reopenWindows, let s = StateStore.load(SessionState.self, "session.json"), !s.windows.isEmpty {
            for w in s.windows { open(state: w) }
        } else {
            open(state: nil)
        }
    }

    @objc func newWindow(_ sender: Any?) { open(state: nil) }

    /// Opens a window with a layout, remembering which workspace it came from.
    @discardableResult
    func openWindow(state: WindowState, workspace: UUID?) -> BrowserWindowController {
        var s = state
        s.workspace = workspace
        let c = open(state: s)
        // Offset a little so the new window doesn't sit exactly on top of the one it came from.
        if windows.count > 1, let w = c.window { w.setFrameOrigin(NSPoint(x: w.frame.minX + 26, y: w.frame.minY - 26)) }
        return c
    }

    /// Window › Restore Previous Window: reopens the last closed window as it was.
    @objc func restorePreviousWindow(_ sender: Any?) {
        guard let st = WorkspaceStore.shared.popClosed() else { NSSound.beep(); return }
        open(state: st)
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.show() }
    @objc func emptyTrash(_ sender: Any?) { TrashEmptier.shared.confirm(in: NSApp.keyWindow) }

    /// Another app asked to reveal files (Orbit as the default file browser).
    @objc func handleReveal(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        let urls = DefaultBrowser.urls(from: event)
        guard !urls.isEmpty else { return }
        // Launched by this request: let the restored windows appear first.
        if windows.isEmpty { DispatchQueue.main.async { self.reveal(urls); NSApp.activate() }; return }
        reveal(urls)
        NSApp.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        SelfTest.requested || JobManager.shared.confirmQuit() ? .terminateNow : .terminateCancel
    }

    @discardableResult
    func open(state: WindowState?) -> BrowserWindowController {
        let c = BrowserWindowController(state: state)
        windows.append(c)
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        scheduleSave()
        return c
    }

    func windowClosed(_ c: BrowserWindowController) {
        windows.removeAll { $0 === c }
        scheduleSave()
    }

    /// Saves the open windows a moment after anything changes, so a crash loses little.
    func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.saveScheduled = false
            self?.saveSession()
        }
    }

    func saveSession() {
        StateStore.save(SessionState(windows: windows.map { $0.windowState() }), "session.json")
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !SelfTest.requested { saveSession() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && windows.isEmpty { open(state: nil) }
        return true
    }

    /// `open -a Orbit ~/Documents`, folders opened from other apps, or files dropped on the Dock icon:
    /// folders open in a new tab, files open their folder with the file selected.
    func application(_ application: NSApplication, open urls: [URL]) {
        var folders: [URL] = [], files: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue, !((try? u.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false) { folders.append(u) } else { files.append(u) }
        }
        let target = frontWindow()
        for f in folders { target.openInNewTab(f) }
        if !files.isEmpty { reveal(files, in: target) }
        target.window?.makeKeyAndOrderFront(nil)
    }

    /// "Show in Finder" from other apps: each item shown selected in its folder, one tab per folder.
    func reveal(_ urls: [URL], in given: BrowserWindowController? = nil) {
        let target = given ?? frontWindow()
        var order: [URL] = []
        var byFolder: [URL: [URL]] = [:]
        for u in urls.map(\.standardizedFileURL) {
            let dir = u.deletingLastPathComponent()
            if byFolder[dir] == nil { order.append(dir) }
            byFolder[dir, default: []].append(u)
        }
        for dir in order {
            let items = byFolder[dir] ?? []
            if target.activePane.currentURL.standardizedFileURL.path != dir.path { target.openInNewTab(dir) }
            target.activePane.navigate(to: dir, select: items)
        }
        target.window?.makeKeyAndOrderFront(nil)
    }

    @objc func showPhotoDesk(_ sender: Any?) { PhotoDeskWindow.show() }
    @objc func showPhotoGlobe(_ sender: Any?) {
        let cur = (NSApp.keyWindow?.windowController as? BrowserWindowController)?.activePane.currentURL
        PhotoGlobeWindow.show(folder: cur?.isFileURL == true && cur?.path != NSHomeDirectory() ? cur : nil)
    }
    /// Adds locations to the photos in the current folder (or Pictures).
    @objc func showPlacePhotos(_ sender: Any?) {
        let cur = (NSApp.keyWindow?.windowController as? BrowserWindowController)?.activePane.currentURL
        PlacePhotosWindow.show(folder: cur?.isFileURL == true && cur?.path != NSHomeDirectory() ? cur! : FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0])
    }
    @objc func showMacCare(_ sender: Any?) { MacCareWindow.show() }
    @objc func showRewind(_ sender: Any?) { RewindWindow.show() }
    @objc func showMacCareClean(_ sender: Any?) { MacCareWindow.show(.clean) }
    @objc func showMacCareDisk(_ sender: Any?) {
        let cur = (NSApp.keyWindow?.windowController as? BrowserWindowController)?.activePane.currentURL
        MacCareWindow.show(.disk, folder: cur?.isFileURL == true ? cur : nil)
    }

    func frontWindow() -> BrowserWindowController {
        (NSApp.keyWindow?.windowController as? BrowserWindowController) ?? (NSApp.mainWindow?.windowController as? BrowserWindowController)
            ?? windows.first ?? open(state: nil)
    }
}

/// The menu bar. Shortcuts follow Finder's, and common file-manager practice where Finder has none.
enum MainMenu {
    static func key(_ code: Int) -> String { String(Character(UnicodeScalar(UInt16(code))!)) }

    static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        i.tag = tag
        return i
    }

    static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu(title: title)
        items.forEach { m.addItem($0) }
        top.submenu = m
        return top
    }

    static func build() -> NSMenu {
        let main = NSMenu()
        let W = BrowserWindowController.self
        let left = key(NSLeftArrowFunctionKey), right = key(NSRightArrowFunctionKey)
        let up = key(NSUpArrowFunctionKey), down = key(NSDownArrowFunctionKey)
        let backspace = "\u{8}"

        let services = NSMenu(title: "Services")
        NSApp.servicesMenu = services
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        main.addItem(menu("Orbit", [
            item("About Orbit", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
            .separator(),
            item("Empty Trash…", #selector(AppDelegate.emptyTrash(_:)), backspace, [.command, .shift, .option]),
            .separator(),
            servicesItem,
            .separator(),
            item("Hide Orbit", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Orbit", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        main.addItem(menu("File", [
            item("New Window", #selector(AppDelegate.newWindow(_:)), "n", [.command, .shift]),
            item("New Tab", #selector(W.newTab(_:)), "t"),
            item("New File", #selector(W.newFile(_:)), "n"),
            item("New Folder", #selector(W.newFolder(_:)), "n", [.command, .option]),
            item("New Folder with Selection", #selector(W.newFolderWithSelection(_:)), "n", [.command, .option, .control]),
            .separator(),
            item("Open", #selector(W.openSelection(_:)), down),
            .separator(),
            item("Rename", #selector(W.renameSelection(_:))),
            item("Duplicate", #selector(W.duplicateSelection(_:)), "d"),
            item("Create Symlink", #selector(W.createSymlink(_:)), "a", [.command, .control]),
            .separator(),
            item("Move to Trash", #selector(W.moveToTrash(_:)), backspace),
            item("Delete Permanently…", #selector(W.deletePermanently(_:)), backspace, [.command, .shift]),
            .separator(),
            item("Compress", #selector(W.compressSelection(_:))),
            item("Calculate Size", #selector(W.calculateSize(_:)), "s", [.command, .shift]),
            .separator(),
            item("Connect to Server…", #selector(W.connectToServer(_:)), "k", [.command, .shift]),
            .separator(),
            item("Reopen Closed Tab", #selector(W.reopenClosedTab(_:)), "t", [.command, .shift]),
            item("Close Tab", #selector(W.closeTab(_:)), "w"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
        ]))

        main.addItem(menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Move", #selector(W.moveFromClipboard(_:)), "v", [.command, .option]),
            .separator(),
            item("Copy to Other Pane", #selector(W.copyToOtherPane(_:)), "c", [.command, .shift]),
            item("Move to Other Pane", #selector(W.moveToOtherPane(_:)), "m", [.command, .shift]),
            .separator(),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            item("Invert Selection", #selector(W.invertSelection(_:))),
            item("Copy Path", #selector(W.copyPath(_:)), "c", [.command, .option]),
            item("Copy Folder Path", #selector(W.copyFolderPath(_:))),
            .separator(),
            item("Find", #selector(W.findInFolder(_:)), "f"),
            item("Advanced Search…", #selector(W.advancedSearch(_:)), "f", [.command, .shift]),
        ]))

        let sortItems = SortKey.allCases.enumerated().map { i, k in
            item(k.title, #selector(W.sortByKey(_:)), String(i + 1), [.command, .option], tag: i)
        }
        main.addItem(menu("View", [
            item("List View", #selector(W.showListView(_:)), "l"),
            item("Grid View", #selector(W.showGridView(_:)), "g"),
            menu("Sort By", sortItems),
            .separator(),
            item("Zoom In File Icons", #selector(W.zoomInIcons(_:)), "="),
            item("Zoom Out File Icons", #selector(W.zoomOutIcons(_:)), "-"),
            item("Reset File Icon Size", #selector(W.resetIconSize(_:)), "0"),
            .separator(),
            item("Show Hidden Files", #selector(W.toggleHiddenFiles(_:)), ".", [.command, .shift]),
            .separator(),
            item("New Pane to Left", #selector(W.newPaneLeft(_:)), "["),
            item("New Pane to Right", #selector(W.newPaneRight(_:)), "]"),
            item("Close Pane", #selector(W.closePane(_:)), "w", [.command, .option]),
            .separator(),
            item("Hide Sidebar", #selector(W.toggleOrbitSidebar(_:)), "s", [.command, .control]),
            item("Show Preview", #selector(W.togglePreview(_:)), "p"),
            item("Address Bar", #selector(W.toggleAddressBar(_:))),
            item("Show Apps as Gallery", #selector(W.toggleAppGallery(_:))),
            item("Show Status Bar", #selector(W.toggleStatusBar(_:))),
            item("Alternating Row Backgrounds", #selector(W.toggleAlternatingRows(_:))),
            item("Dim Non-focused Panes", #selector(W.toggleDimPanes(_:))),
            .separator(),
            item("Refresh", #selector(W.refresh(_:)), "r"),
            // AppKit adds Enter Full Screen here itself.
        ]))

        let home = NSHomeDirectory()
        func place(_ title: String, _ path: String, _ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem {
            let i = item(title, #selector(W.goToFolder(_:)), key, mods)
            i.representedObject = path
            return i
        }
        main.addItem(menu("Go", [
            item("Back", #selector(W.goBack(_:)), left),
            item("Forward", #selector(W.goForward(_:)), right),
            item("Parent Folder", #selector(W.goToParent(_:)), up),
            .separator(),
            place("Home", home, "h", [.command, .shift]),
            place("Desktop", home + "/Desktop", "d", [.command, .shift]),
            place("Documents", home + "/Documents", "o", [.command, .shift]),
            place("Downloads", home + "/Downloads", "l", [.command, .option]),
            place("Applications", "/Applications", "a", [.command, .shift]),
            place("Utilities", "/Applications/Utilities", "u", [.command, .shift]),
            .separator(),
            item("Go to Folder…", #selector(W.goToTypedFolder(_:)), "g", [.command, .shift]),
            item("Connect to Server…", #selector(W.connectToServer(_:))),
        ]))

        main.addItem(menu("Workspaces", [
            item("Open Workspace…", #selector(W.showWorkspacePicker(_:)), "k"),
            .separator(),
            item("Save Workspace", #selector(W.saveWorkspace(_:)), "s"),
            item("Save Workspace As…", #selector(W.saveWorkspaceAs(_:)), "s", [.command, .option, .shift]),
            item("Restore Saved Layout", #selector(W.restoreSavedLayout(_:))),
        ]))

        main.addItem(menu("Tools", [
            item("Photo Desk", #selector(AppDelegate.showPhotoDesk(_:)), "i", [.command, .option]),
            item("Photo Globe", #selector(AppDelegate.showPhotoGlobe(_:)), "g", [.command, .option]),
            item("Place Photos…", #selector(AppDelegate.showPlacePhotos(_:))),
            .separator(),
            item("Rewind", #selector(AppDelegate.showRewind(_:)), "y", [.command, .option]),
            .separator(),
            item("Mac Care", #selector(AppDelegate.showMacCare(_:)), "m", [.command, .control]),
            item("Clean Up Caches…", #selector(AppDelegate.showMacCareClean(_:))),
            item("Analyze Disk Space", #selector(AppDelegate.showMacCareDisk(_:))),
        ]))

        let tabNumbers = (1...9).map { n in
            item(n == 9 ? "Last Tab" : "Tab \(n)", #selector(W.selectTabNumber(_:)), String(n), .command, tag: n)
        }
        let windowMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Show Next Tab", #selector(W.nextTab(_:)), "\t", .control),
            item("Show Previous Tab", #selector(W.previousTab(_:)), "\t", [.control, .shift]),
            menu("Select Tab", tabNumbers),
            .separator(),
            item("Restore Previous Window", #selector(AppDelegate.restorePreviousWindow(_:)), "t", [.command, .option, .shift]),
            item("Jobs", #selector(W.showJobsList(_:)), "j", [.command, .option]),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        main.addItem(windowMenu)
        NSApp.windowsMenu = windowMenu.submenu
        return main
    }
}
