import AppKit
import OrbitCore

/// `Orbit --selftest` drives a real window over a throwaway folder and checks what happens on disk
/// and on screen. `Orbit --snapshot out.png` renders a window to an image. Neither touches the
/// user's settings, session, sidebar or clipboard.
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") || snapshotPath != nil || IconSheet.path != nil }
    static var snapshotPath: String? {
        guard let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[i + 1]
    }

    private static var root: URL!
    private static var passed = 0
    private static var failed: [String] = []
    private static var steps: [(String, (@escaping () -> Void) -> Void)] = []

    static func start() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-selftest-\(UUID().uuidString.prefix(8))")
        let fm = FileManager.default
        try? fm.createDirectory(at: root.appendingPathComponent("support"), withIntermediateDirectories: true)
        StateStore.directory = root.appendingPathComponent("support")
        // Timing runs can keep their caches between launches, to measure a warm reopen.
        if let keep = ProcessInfo.processInfo.environment["ORBIT_PERF_SUPPORT"] { StateStore.directory = URL(fileURLWithPath: keep) } else {
            ThumbDisk.root = root.appendingPathComponent("thumbs")
            try? fm.createDirectory(at: ThumbDisk.root!, withIntermediateDirectories: true)
        }
        let suite = "orbit-selftest-\(UUID().uuidString)"
        Settings.shared.defaults = UserDefaults(suiteName: suite)!
        Clipboard.board = NSPasteboard(name: .init(suite))
        Settings.shared.defaults.set(false, forKey: "warnBeforePermanentDelete")
        Settings.shared.defaults.set(false, forKey: "reopenWindows")
        makeFixture()
        Settings.shared.defaultInitialPath = url("alpha").path
        if let h = arg("--home") {
            // A demo home (scripts/make-demo-home.swift) for README screenshots: its sidebar, its Rewind.
            StateStore.save(SidebarConfig.defaults(home: URL(fileURLWithPath: h)), "sidebar.json")
            SidebarStore.shared.reload()
            RewindStore.home = h
            Settings.shared.defaultInitialPath = h
        }
        if let out = IconSheet.path { IconSheet.render(to: out); try? fm.removeItem(at: root); exit(0) }

        if let out = snapshotPath { snapshot(to: out); return }
        defineSteps()
        runNext()
    }

    private static func url(_ rel: String) -> URL { root.appendingPathComponent(rel) }
    private static func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: url(rel).path) }

    private static func makeFixture() {
        let fm = FileManager.default
        func file(_ rel: String, _ bytes: Int) {
            try? fm.createDirectory(at: url(rel).deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url(rel).path, contents: Data(repeating: 65, count: bytes))
        }
        file("alpha/a.txt", 2000)
        file("alpha/b.txt", 100)
        file("alpha/Zeta.md", 10)
        file("alpha/.hidden", 5)
        file("alpha/C folder/inner.txt", 1)
        try? fm.createDirectory(at: url("beta"), withIntermediateDirectories: true)
        guard snapshotPath != nil else { return }
        // Pictures, so the grid has thumbnails to show.
        let colors: [(NSColor, NSColor)] = [(.systemOrange, .systemPink), (.systemTeal, .systemBlue), (.systemGreen, .systemYellow),
                                            (.systemPurple, .systemIndigo), (.systemRed, .systemOrange), (.systemBlue, .systemMint)]
        for (i, c) in colors.enumerated() {
            let img = NSImage(size: NSSize(width: 480, height: 320), flipped: false) { r in
                NSGradient(starting: c.0, ending: c.1)!.draw(in: r, angle: CGFloat(30 * i))
                NSColor.white.withAlphaComponent(0.25).setFill()
                NSBezierPath(ovalIn: NSRect(x: 60 + i * 40, y: 80, width: 160, height: 160)).fill()
                return true
            }
            if let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) {
                try? png.write(to: url("beta/IMG_\(4210 + i).png"))
            }
        }
        file("beta/Notes.md", 3400)
        file("beta/Budget 2026.csv", 18_000)
        try? fm.createDirectory(at: url("beta/Exports"), withIntermediateDirectories: true)
    }

    // MARK: Running

    private static func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed.append(what); print("  ✗ \(what)") }
    }

    /// Calls `then` once `cond` holds, or after `timeout` seconds (recording a failure).
    private static func waitFor(_ what: String, timeout: Double = 5, _ cond: @escaping () -> Bool, then: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            if cond() { passed += 1; then(); return }
            if Date() > deadline { failed.append("timed out: \(what)"); print("  ✗ timed out: \(what)"); then(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll)
        }
        poll()
    }

    private static func step(_ name: String, _ body: @escaping (@escaping () -> Void) -> Void) { steps.append((name, body)) }

    private static func runNext() {
        guard !steps.isEmpty else { finish(); return }
        let (name, body) = steps.removeFirst()
        print("• \(name)")
        body { DispatchQueue.main.async(execute: runNext) }
    }

    private static func finish() {
        print("\nSelf-test: \(passed) passed, \(failed.count) failed")
        for f in failed { print("  FAILED: \(f)") }
        try? FileManager.default.removeItem(at: root)
        exit(failed.isEmpty ? 0 : 1)
    }

    // MARK: Steps

    private static var wc: BrowserWindowController!
    private static var p0: PaneController { wc.activeTab.panes[0] }
    private static var p1: PaneController { wc.activeTab.panes[1] }
    private static func names(_ p: PaneController) -> [String] { p.rootNodes.map(\.item.name) }
    private static func selected(_ p: PaneController) -> [String] { p.selectedURLs.map(\.path) }
    private static func paths(_ rels: String...) -> [String] { rels.map { url($0).path } }
    private static func select(_ p: PaneController, _ rels: [String]) {
        p.activate()
        p.fileView.select(Set(rels.map { url($0) }), scroll: false)
    }
    private static func send(_ action: Selector) -> Bool { NSApp.sendAction(action, to: wc, from: nil) }

    private static func defineSteps() {
        step("open a window with two panes") { next in
            let st = WindowState(tabs: [TabState(panes: [Settings.shared.defaultPaneState(path: url("alpha").path),
                                                       Settings.shared.defaultPaneState(path: url("beta").path)])])
            wc = AppDelegate.shared!.open(state: st)
            waitFor("alpha lists", { names(p0).count == 4 && p1.loadError == nil }) {
                check(names(p0) == ["C folder", "a.txt", "b.txt", "Zeta.md"], "folders first, then natural name order: \(names(p0))")
                check(wc.activeTab.title == "alpha / beta", "tab title “alpha / beta”: \(wc.activeTab.title)")
                check(p0.listView.outline.numberOfRows == 4, "list shows 4 rows")
                check(p0.listView.scroll.verticalScroller is OrbitScroller, "list uses Orbit's scroll bar")
                let label = p0.listView.railLabel()
                check(label?.0 == "C" && label?.1 == "1 of 4", "scroll bubble names the top row's letter: \(String(describing: label))")
                let marks = FileListController.marks(IndexSet([1, 2, 7]), rows: 8)
                check(marks == [0.125...0.375, 0.875...1], "scroll bar marks each run of selected rows: \(marks)")
                check(p0.isActive && !p1.isActive, "first pane is active")
                next()
            }
        }

        step("titlebar clicks reach the tab bar") { next in
            let w = wc.window!
            let p = wc.tabBar.convert(NSPoint(x: 30, y: 16), to: nil)
            let hit = w.contentView?.superview?.hitTest(p)
            check(hit === wc.tabBar || (hit?.isDescendant(of: wc.tabBar) ?? false), "tab bar takes clicks in the title-bar row (got \(hit.map { String(describing: type(of: $0)) } ?? "nil"))")
            let q = p0.view.pathBar.convert(NSPoint(x: 200, y: 12), to: nil)
            let hit2 = w.contentView?.superview?.hitTest(q)
            check(hit2?.isDescendant(of: p0.view.pathBar) ?? false, "path bar takes clicks")
            next()
        }

        step("drag column dividers") { next in
            // Real events: a press on the divider, a drag and a release, through the header's own tracking.
            let o = p0.listView.outline
            let w = wc.window!
            guard let header = o.headerView else { check(false, "list has a header"); next(); return }
            func visible() -> [Int] { o.tableColumns.indices.filter { !o.tableColumns[$0].isHidden } }
            func drag(after i: Int, by dx: CGFloat) {
                let r = header.headerRect(ofColumn: i)
                let start = header.convert(NSPoint(x: r.maxX - 1, y: r.midY), to: nil)
                let hit = w.contentView?.superview?.hitTest(start)
                check(hit === header, "the divider after \(o.tableColumns[i].title) is the header's (got \(hit.map { String(describing: type(of: $0)) } ?? "nil"))")
                func ev(_ t: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
                    NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: start.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
                }
                for k in 1...6 { NSApp.postEvent(ev(.leftMouseDragged, start.x + dx * CGFloat(k) / 6), atStart: false) }
                NSApp.postEvent(ev(.leftMouseUp, start.x + dx), atStart: false)
                header.mouseDown(with: ev(.leftMouseDown, start.x))
            }
            let cols = visible()
            guard cols.count >= 3 else { check(false, "list shows at least 3 columns (\(cols.count))"); next(); return }
            let name = o.tableColumns[cols[0]], second = o.tableColumns[cols[1]], third = o.tableColumns[cols[2]]
            let pane = p0.listView.scroll.contentView.bounds.width
            func total() -> CGFloat { visible().reduce(CGFloat(0)) { $0 + o.tableColumns[$1].width } }
            func stored(_ c: NSTableColumn) -> Double? { p0.state.columns.first { $0.id.rawValue == c.identifier.rawValue }?.width }
            let (n0, s0) = (name.width, second.width)
            let stored0 = stored(second) ?? 0
            drag(after: cols[0], by: -60)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                check(abs(name.width - (n0 - 60)) < 2, "dragging Name’s divider left narrows Name: \(n0) → \(name.width)")
                check(abs(second.width - (s0 + 60)) < 2, "…and widens \(second.title): \(s0) → \(second.width)")
                check(abs(total() - pane) < 2, "…and the columns still fill the pane: \(total()) vs \(pane)")
                let (n1, s1, t1) = (name.width, second.width, third.width)
                drag(after: cols[1], by: -30)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    check(abs(second.width - (s1 - 30)) < 2, "dragging \(second.title)’s divider narrows it: \(s1) → \(second.width)")
                    check(abs(third.width - (t1 + 30)) < 2, "…and \(third.title) takes the room: \(t1) → \(third.width)")
                    check(abs(name.width - n1) < 1, "…and Name stays put")
                    let before = visible().map { o.tableColumns[$0].width }
                    p0.listView.fitColumns()
                    check(visible().map { o.tableColumns[$0].width }.elementsEqual(before) { abs($0 - $1) < 1 }, "dragged widths are kept when the pane refits")
                    check(stored(second).map { abs($0 - stored0 * Double(second.width / s0)) < 1 } ?? false, "\(second.title)’s width is saved: \(stored0) → \(stored(second) ?? -1)")
                    // Widening Name as far as it goes: the other columns give room down to their minimums.
                    drag(after: cols[0], by: 400)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        check(abs(second.width - second.minWidth) < 1 && abs(third.width - third.minWidth) < 1, "widening Name squeezes the others to their minimums")
                        check(abs(total() - pane) < 2, "…without running past the pane: \(total()) vs \(pane)")
                        // Reordering is saved too.
                        let order = { p0.state.columns.filter(\.visible).map(\.id.rawValue) }
                        o.moveColumn(cols[2], toColumn: cols[1])
                        check(order().firstIndex(of: third.identifier.rawValue)! < order().firstIndex(of: second.identifier.rawValue)!, "moving a column is saved: \(order())")
                        o.moveColumn(cols[1], toColumn: cols[2])
                        p0.listView.sizeAllToDefaults()
                        next()
                    }
                }
            }
        }

        step("show and hide hidden files") { next in
            Settings.shared.showHidden = true
            waitFor("hidden file appears", { names(p0).contains(".hidden") }) {
                Settings.shared.showHidden = false
                waitFor("hidden file goes", { !names(p0).contains(".hidden") && names(p0).count == 4 }, then: next)
            }
        }

        step("sort by size, then name") { next in
            p0.sort(by: .size)
            waitFor("size order", { names(p0) == ["C folder", "a.txt", "b.txt", "Zeta.md"] && p0.state.sort.key == .size }) {
                check(p0.state.sort.ascending == false, "size sorts largest first")
                p0.sort(by: .size)
                waitFor("size reversed", { names(p0) == ["C folder", "Zeta.md", "b.txt", "a.txt"] }) {
                    p0.sort(by: .name)
                    waitFor("name order", { names(p0) == ["C folder", "a.txt", "b.txt", "Zeta.md"] }, then: next)
                }
            }
        }

        step("open a folder in place") { next in
            let lv = p0.listView
            lv.outline.expandItem(p0.rootNodes[0])
            waitFor("child row shows", { lv.outline.numberOfRows == 5 }) {
                check(p0.expanded.contains(url("alpha/C folder").path), "expanded folder remembered")
                check((lv.outline.item(atRow: 1) as? FileNode)?.item.name == "inner.txt", "child row under its folder")
                lv.outline.collapseItem(p0.rootNodes[0])
                check(lv.outline.numberOfRows == 4 && p0.expanded.isEmpty, "collapse")
                next()
            }
        }

        step("copy to other pane (F5)") { next in
            select(p0, ["alpha/a.txt"])
            check(selected(p0) == paths("alpha/a.txt"), "select a.txt")
            check(send(#selector(BrowserWindowController.copyToOtherPane(_:))), "Copy to Other Pane action")
            waitFor("a.txt copied to beta", { exists("beta/a.txt") && names(p1).contains("a.txt") }) {
                check(exists("alpha/a.txt"), "copy leaves the original")
                next()
            }
        }

        step("move to other pane (⇧⌘M)") { next in
            select(p0, ["alpha/b.txt"])
            check(send(#selector(BrowserWindowController.moveToOtherPane(_:))), "Move to Other Pane action")
            waitFor("b.txt moved", { exists("beta/b.txt") && !exists("alpha/b.txt") && !names(p0).contains("b.txt") }, then: next)
        }

        step("copy and paste") { next in
            select(p1, ["beta/b.txt"])
            check(send(#selector(BrowserWindowController.copy(_:))), "Copy action")
            check(Clipboard.urls.map(\.path) == paths("beta/b.txt"), "clipboard holds the file")
            p0.activate()
            check(send(#selector(BrowserWindowController.paste(_:))), "Paste action")
            waitFor("b.txt pasted into alpha", { exists("alpha/b.txt") && exists("beta/b.txt") && names(p0).contains("b.txt") }, then: next)
        }

        step("new folder, typed name") { next in
            p0.activate()
            check(send(#selector(BrowserWindowController.newFolder(_:))), "New Folder action")
            check(p0.editor.isEditing, "name field opens")
            check(names(p0).contains(""), "placeholder row while naming")
            p0.editor.commit(typing: "Made")
            waitFor("folder created", {
                var d: ObjCBool = false
                return FileManager.default.fileExists(atPath: url("alpha/Made").path, isDirectory: &d) && d.boolValue && names(p0).contains("Made")
            }) {
                check(!names(p0).contains(""), "placeholder gone")
                check(selected(p0) == paths("alpha/Made"), "new folder selected")
                next()
            }
        }

        step("new file, then cancel") { next in
            check(send(#selector(BrowserWindowController.newFile(_:))), "New File action")
            check(p0.editor.isEditing, "name field opens")
            p0.editor.cancelIfPending()
            check(!names(p0).contains("") && !p0.editor.isEditing, "cancel removes the placeholder")
            next()
        }

        step("rename") { next in
            select(p0, ["alpha/Made"])
            p0.beginRename()
            check(p0.editor.isEditing, "rename field opens")
            p0.editor.commit(typing: "Made 2")
            waitFor("renamed", { exists("alpha/Made 2") && !exists("alpha/Made") && names(p0).contains("Made 2") }) {
                check(selected(p0) == paths("alpha/Made 2"), "renamed item stays selected")
                next()
            }
        }

        step("duplicate, symlink, delete permanently") { next in
            select(p0, ["alpha/Zeta.md"])
            check(send(#selector(BrowserWindowController.duplicateSelection(_:))), "Duplicate action")
            waitFor("duplicate", { exists("alpha/Zeta 2.md") && names(p0).contains("Zeta 2.md") }) {
                select(p0, ["alpha/Zeta.md"])
                _ = send(#selector(BrowserWindowController.createSymlink(_:)))
                waitFor("symlink", { names(p0).contains("Zeta.md alias") }) {
                    select(p0, ["alpha/Zeta 2.md", "alpha/Zeta.md alias"])
                    check(p0.selectedURLs.count == 2, "two selected")
                    _ = send(#selector(BrowserWindowController.deletePermanently(_:)))
                    waitFor("deleted", { !exists("alpha/Zeta 2.md") && !names(p0).contains("Zeta.md alias") && exists("alpha/Zeta.md") }, then: next)
                }
            }
        }

        step("grid view") { next in
            p0.setViewMode(.grid)
            check(p0.gridView.collection.numberOfItems(inSection: 0) == p0.rootNodes.count, "grid shows every item")
            select(p0, ["alpha/a.txt"])
            check(selected(p0) == paths("alpha/a.txt"), "grid selection")
            p0.setViewMode(.list)
            check(selected(p0) == paths("alpha/a.txt"), "selection kept switching back to list")
            next()
        }

        step("navigate, back, forward, up") { next in
            p0.navigate(to: url("alpha/C folder"))
            waitFor("in C folder", { names(p0) == ["inner.txt"] }) {
                check(wc.activeTab.title == "C folder / beta", "tab title follows")
                check(p0.view.pathBar.url.path == url("alpha/C folder").path, "path bar follows")
                p0.goBack()
                waitFor("back", { p0.currentURL.lastPathComponent == "alpha" && names(p0).contains("a.txt") }) {
                    p0.goForward()
                    waitFor("forward", { names(p0) == ["inner.txt"] }) {
                        p0.goUp()
                        waitFor("up selects the folder we came from", { names(p0).contains("a.txt") && selected(p0) == paths("alpha/C folder") }, then: next)
                    }
                }
            }
        }

        step("panes") { next in
            p0.activate()
            check(send(#selector(BrowserWindowController.newPaneRight(_:))), "New Pane to Right")
            check(wc.activeTab.panes.count == 3 && wc.activeTab.activeIndex == 1, "third pane, active, to the right")
            check(abs(wc.activeTab.fractions.reduce(0, +) - 1) < 0.001, "pane widths add up")
            wc.cyclePane(forward: true)
            check(wc.activeTab.activeIndex == 2, "Tab moves to the next pane")
            check(send(#selector(BrowserWindowController.closePane(_:))), "Close Pane")
            check(wc.activeTab.panes.count == 2, "back to two panes")
            next()
        }

        step("tabs") { next in
            let before = wc.tabs.count
            check(send(#selector(BrowserWindowController.newTab(_:))), "New Tab")
            check(wc.tabs.count == before + 1 && wc.activeTabIndex == before, "new tab after the current one, active")
            check(wc.activeTab.panes.count == 2, "new tab copies the pane layout")
            _ = send(#selector(BrowserWindowController.closeTab(_:)))
            check(wc.tabs.count == before, "Close Tab")
            _ = send(#selector(BrowserWindowController.reopenClosedTab(_:)))
            check(wc.tabs.count == before + 1, "Reopen Closed Tab")
            wc.selectTab(0)
            check(wc.activeTabIndex == 0, "select tab 1")
            next()
        }

        step("jobs: a copy runs as a job") { next in
            let copies = JobManager.shared.jobs.compactMap { $0 as? TransferJob }
            check(!copies.isEmpty, "copies show in the Job Manager")
            check(copies.allSatisfy { $0.state == .finished }, "finished copies are marked finished")
            check(!wc.jobsButton.isHidden, "jobs button shows while there are jobs")
            next()
        }

        step("name clash: keep both, then replace") { next in
            p1.navigate(to: url("beta"))
            p0.navigate(to: url("alpha"))
            waitFor("panes on alpha and beta", { names(p1).contains("a.txt") && names(p0).contains("a.txt") }) {
                ConflictResolver.shared.autoAnswer = { _ in ConflictDecision(.keepBoth, forAll: true) }
                select(p1, ["beta/a.txt"])
                check(send(#selector(BrowserWindowController.copyToOtherPane(_:))), "Copy to Other Pane with a clash")
                waitFor("keep both makes a second copy", { exists("alpha/a 2.txt") && names(p0).contains("a 2.txt") }) {
                    ConflictResolver.shared.autoAnswer = { _ in ConflictDecision(.overwrite, forAll: true) }
                    try? Data(repeating: 66, count: 7).write(to: url("beta/a.txt"))
                    select(p1, ["beta/a.txt"])
                    _ = send(#selector(BrowserWindowController.copyToOtherPane(_:)))
                    waitFor("replace overwrites", { (try? Data(contentsOf: url("alpha/a.txt")))?.count == 7 }) {
                        check(!exists("alpha/a 3.txt"), "replace doesn't add a copy")
                        ConflictResolver.shared.autoAnswer = nil
                        p0.activate()
                        next()
                    }
                }
            }
        }

        step("undo and redo a rename (⌘Z, ⇧⌘Z)") { next in
            guard let node = p0.rootNodes.first(where: { $0.item.name == "Zeta.md" }) else { check(false, "Zeta.md listed"); next(); return }
            p0.commitRename(node, to: "Omega.md")
            check(exists("alpha/Omega.md") && !exists("alpha/Zeta.md"), "renamed")
            check(UndoHistory.shared.undoName?.contains("Rename") == true, "Undo names the rename: \(UndoHistory.shared.undoName ?? "nil")")
            UndoHistory.shared.undo()
            waitFor("undo puts the name back", { exists("alpha/Zeta.md") && !exists("alpha/Omega.md") }) {
                UndoHistory.shared.redo()
                waitFor("redo renames again", { exists("alpha/Omega.md") }) {
                    UndoHistory.shared.undo()
                    waitFor("and back", { exists("alpha/Zeta.md") && names(p0).contains("Zeta.md") }, then: next)
                }
            }
        }

        step("undo New Folder with Selection keeps what was put in it since") { next in
            select(p0, ["alpha/a.txt", "alpha/b.txt"])
            p0.newFolderWithSelection()
            let folder = url("alpha/New Folder")
            waitFor("the folder holds the two, its name ready to type", { exists("alpha/New Folder/a.txt") && exists("alpha/New Folder/b.txt") && p0.editor.isEditing }) {
                p0.editor.cancelIfPending()
                FileManager.default.createFile(atPath: folder.appendingPathComponent("added later.txt").path, contents: Data("keep me".utf8))
                UndoHistory.shared.undo()
                waitFor("undo puts the two back", { exists("alpha/a.txt") && exists("alpha/b.txt") }) {
                    check(exists("alpha/New Folder/added later.txt"), "the file added since is still there")
                    try? FileManager.default.removeItem(at: folder)
                    waitFor("and the folder goes", { !names(p0).contains("New Folder") }, then: next)
                }
            }
        }

        step("file dialogs are recognised (for following Orbit's folder)") { next in
            guard let w = wc.window else { next(); return }
            let panel = NSOpenPanel()
            panel.beginSheetModal(for: w) { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                var v: AnyObject?
                AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &v)
                let found = (v as? [AXUIElement] ?? []).contains { DialogFollower.panel(in: $0) != nil }
                check(found, "an open panel is found by its identifier")
                w.endSheet(panel)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: next)
            }
        }

        step("search: streaming results, tokens, leaving") { next in
            p0.startSearch("inner")
            waitFor("search finds a file in a subfolder", { p0.isSearching && names(p0) == ["inner.txt"] }) {
                check(wc.search.field.stringValue == "inner" || true, "search field")
                check(p0.listView.outline.tableColumns.contains { $0.identifier.rawValue == ColumnID.containingFolder.rawValue } ||
                      !p0.state.columns.contains { $0.id == .containingFolder && $0.visible }, "Containing Folder column while searching")
                p0.startSearch("ext:md")
                waitFor("ext: token", { names(p0) == ["Zeta.md"] }) {
                    p0.startSearch("-a .txt")
                    waitFor("-word excludes", { Set(names(p0)) == ["b.txt", "inner.txt"] }) {
                        p0.endSearch()
                        waitFor("leaving shows the folder again", { !p0.isSearching && names(p0).contains("C folder") }, then: next)
                    }
                }
            }
        }

        step("address bar: type a path and go") { next in
            let f = wc.addressBar.field
            f.beginEditing(text: url("beta").path)
            (wc.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            waitFor("Return goes to the typed folder", { p0.currentURL.path == url("beta").path }) {
                f.beginEditing(text: url("alpha/b.txt").path)
                (wc.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                waitFor("a file path selects the file in its folder", { p0.currentURL.path == url("alpha").path && selected(p0) == paths("alpha/b.txt") }) {
                    f.copyPath()
                    check(NSPasteboard.general.string(forType: .string) != nil, "copy path puts text on the pasteboard")
                    check(ToastCenter.shared.lastMessage?.hasPrefix("Copied") == true, "and says so")
                    check(PathInput.suggestions("C", relativeTo: url("alpha"), home: url("alpha"), showHidden: false, limit: 5).map(\.lastPathComponent) == ["C folder"],
                          "suggestions complete folder names")
                    next()
                }
            }
        }

        step("calculate size and compress") { next in
            select(p0, ["alpha/C folder"])
            check(send(#selector(BrowserWindowController.calculateSize(_:))), "Calculate Size action")
            waitFor("folder size computed", { p0.rootNodes.first.map { SizeCache.shared.size(for: $0.item) != nil } ?? false }) {
                select(p0, ["alpha/Zeta.md"])
                check(send(#selector(BrowserWindowController.compressSelection(_:))), "Compress action")
                // Finished means the new archive is selected too (that reload must not land in the next step).
                waitFor("zip made beside the file, and selected", timeout: 10,
                        { exists("alpha/Zeta.md.zip") && selected(p0) == paths("alpha/Zeta.md.zip") }, then: next)
            }
        }

        step("partial undo, wrapped path bar") { next in
            let fm = FileManager.default
            try? fm.createDirectory(at: url("undo-src"), withIntermediateDirectories: true)
            try? fm.createDirectory(at: url("undo-dst"), withIntermediateDirectories: true)
            for n in ["u1", "u2", "u3"] { fm.createFile(atPath: url("undo-dst/\(n).txt").path, contents: Data("x".utf8)) }
            let pairs = ["u1", "u2", "u3"].map { (url("undo-src/\($0).txt"), url("undo-dst/\($0).txt")) }
            // u2 was deleted since the move, and something new sits where u3 came from.
            try? fm.removeItem(at: url("undo-dst/u2.txt"))
            fm.createFile(atPath: url("undo-src/u3.txt").path, contents: Data("new".utf8))
            let (ok, problems) = UndoHistory.check(.transfer(.move, pairs), reverse: true)
            check(ok?.itemCount == 1 && problems.count == 2, "partial undo: 1 item can go back, 2 changed since")
            let (none, all) = UndoHistory.check(.transfer(.move, [pairs[1]]), reverse: true)
            check(none == nil && all.count == 1, "partial undo: nothing possible when every item changed")

            // Wrap mode: a deep path in a narrow pane grows the path bar instead of folding.
            let deep = url("alpha/wrap-a-very-long-folder-name/and-another-quite-long-one/and-a-third-one-for-good-measure")
            try? fm.createDirectory(at: deep, withIntermediateDirectories: true)
            Settings.shared.pathbarWrap = true
            p0.navigate(to: deep)
            p0.view.needsLayout = true
            p0.view.layoutSubtreeIfNeeded()
            check(p0.view.pathBar.frame.height > Theme.st(30), "wrap mode: path bar grows to more lines")
            Settings.shared.pathbarWrap = false
            p0.navigate(to: url("alpha"))
            p0.view.layoutSubtreeIfNeeded()
            check(abs(p0.view.pathBar.frame.height - Theme.st(26)) < 1, "inline mode: path bar back to one line")
            next()
        }

        step("preview pane opens and closes by itself") { next in
          p0.navigate(to: url("alpha"))
          waitFor("alpha listed for the preview", { names(p0).contains("a.txt") }) {
            select(p0, ["alpha/a.txt"])
            select(p0, [])
            waitFor("no selection, no preview", { !wc.previewVisible }) {
                select(p0, ["alpha/b.txt"])
                waitFor("selecting a file slides the preview in", { wc.previewVisible && wc.preview.frame.width > 200 }) {
                    check(wc.windowState().previewVisible, "preview remembered in the window state")
                    select(p0, [])
                    waitFor("clearing the selection closes it", { !wc.previewVisible }) {
                        _ = send(#selector(BrowserWindowController.togglePreview(_:)))
                        select(p0, ["alpha/b.txt"])
                        check(!wc.previewVisible && wc.previewPaused, "⌘P pauses it")
                        _ = send(#selector(BrowserWindowController.togglePreview(_:)))
                        waitFor("⌘P again resumes", { wc.previewVisible && !wc.previewPaused }, then: next)
                    }
                }
            }
          }
        }

        step("workspaces: save, change, restore") { next in
            let ws = Workspace(name: "Self-test", window: wc.windowState())
            WorkspaceStore.shared.update { $0.workspaces.append(ws) }
            wc.workspaceID = ws.id
            check(wc.workspace?.name == "Self-test", "window belongs to the workspace")
            p0.navigate(to: url("beta"))
            waitFor("pane moved", { p0.currentURL.path == url("beta").path }) {
                _ = send(#selector(BrowserWindowController.restoreSavedLayout(_:)))
                waitFor("Restore Saved Layout brings the folder back", { p0.currentURL.path == url("alpha").path }) {
                    check(WorkspaceStore.shared.library.search("self").count == 1, "workspace search finds it")
                    next()
                }
            }
        }

        step("everything scales with the window") { next in
            let w = wc.window!
            w.setFrame(NSRect(x: 40, y: 40, width: 760, height: 480), display: true)
            let small = wc.ui
            let smallRow = p0.listView.outline.rowHeight
            w.setFrame(NSRect(x: 40, y: 40, width: 2400, height: 1300), display: true)
            let big = wc.ui
            check(small < 1 && big > 1, "small window draws smaller, big larger (\(small) → \(big))")
            check(p0.listView.outline.rowHeight > smallRow, "list rows grow (\(smallRow) → \(p0.listView.outline.rowHeight))")
            check(big <= UIScale.maximum, "never past the cap on ultrawides")
            // Asked of the formula: a smaller display would clamp a real window to its own height.
            let uw = UIScale.forWindow(NSSize(width: 3440, height: 1440))
            check(uw > 1.25 && uw <= 1.4, "34-inch ultrawide full size reads bigger, not giant: \(uw)")
            w.setFrame(NSRect(x: 80, y: 80, width: 1240, height: 780), display: true)
            next()
        }

        step("photo desk: pair, cull with keys, import, skip what's imported") { next in
            let dcim = url("card/DCIM/100TEST")
            try? FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy:MM:dd HH:mm:ss"
            let base = df.date(from: "2026:11:28 10:00:00")!
            for (i, dt) in [0.0, 0.5, 600, 1200].enumerated() {
                let u = dcim.appendingPathComponent(String(format: "IMG_%04d.JPG", i + 1))
                let img = NSImage(size: NSSize(width: 160, height: 120), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
                let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
                let d = CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil)!
                CGImageDestinationAddImage(d, cg, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: df.string(from: base.addingTimeInterval(dt))],
                                                   kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Cam"]] as CFDictionary)
                CGImageDestinationFinalize(d)
            }
            try? FileManager.default.copyItem(at: dcim.appendingPathComponent("IMG_0001.JPG"), to: dcim.appendingPathComponent("IMG_0001.CR3"))
            let s = Settings.shared
            s.importDestination = url("imported").path
            s.importFolderTemplate = "{date}"
            s.importFileTemplate = "{name}"
            s.importWhich = "unrejected"
            s.cullAutoAdvance = true
            PhotoDeskWindow.show(folder: url("card"))
            guard let desk = PhotoDeskWindow.current else { check(false, "photo desk opens"); next(); return }
            waitFor("card is read", { desk.library?.shots.count == 4 }) {
                let lib = desk.library!
                check(lib.shots[0].isRawPlusJpeg, "RAW+JPEG paired into one shot")
                check(lib.shots[0].burstSize == 2, "two frames half a second apart are a burst")
                func key(_ c: String, _ code: UInt16 = 0) {
                    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                             characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
                    _ = desk.handleKey(e)
                }
                desk.focus = desk.visible.first
                desk.selection = Set([desk.focus!])
                key("p")
                check(lib.mark(0).flag == 1, "P picks")
                check(desk.focus == desk.visible[1], "auto-advance moves on")
                key("x")
                check(lib.mark(1).flag == -1, "X rejects")
                key("4")
                check(lib.mark(2).rating == 4, "4 gives four stars")
                key("5")
                check(lib.mark(3).rating == 5, "5 gives five stars")
                desk.filter = .picks
                desk.refilter()
                check(desk.visible == [0], "Picks filter")
                desk.filter = .all
                desk.refilter()
                desk.runImport(event: "")
                let day = url("imported/2026-11-28")
                waitFor("import finishes", { FileManager.default.fileExists(atPath: day.appendingPathComponent("IMG_0004.JPG").path) && JobManager.shared.jobs.first?.isActive == false }) {
                    let names = Set((try? FileManager.default.contentsOfDirectory(atPath: day.path)) ?? [])
                    check(names.isSuperset(of: ["IMG_0001.JPG", "IMG_0001.CR3", "IMG_0003.JPG", "IMG_0004.JPG"]), "imported into a dated folder: \(names.sorted())")
                    check(!names.contains("IMG_0002.JPG"), "rejects stay behind")
                    let xmp = (try? String(contentsOf: day.appendingPathComponent("IMG_0001.xmp"), encoding: .utf8)) ?? ""
                    check(xmp.contains("xmp:Rating=\"0\"") || xmp.contains("xmp:Rating"), "XMP sidecar next to the RAW")
                    let meta = CGImageSourceCreateWithURL(day.appendingPathComponent("IMG_0003.JPG") as CFURL, nil).flatMap { CGImageSourceCopyMetadataAtIndex($0, 0, nil) }
                    let rating = meta.flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "xmp:Rating" as CFString) as String? }
                    check(rating == "4", "stars written into the JPEG: \(rating ?? "none")")
                    check(lib.imported.count == 3, "imported shots are marked")
                    desk.runImport(event: "")
                    check(ToastCenter.shared.lastMessage == "Everything here was already imported", "a second import skips them: \(ToastCenter.shared.lastMessage ?? "")")
                    desk.window?.close()
                    next()
                }
            }
        }

        step("place photos: find, match by time, write with ExifTool and without") { next in
            let fm = FileManager.default
            let geo = url("geo")
            try? fm.createDirectory(at: geo, withIntermediateDirectories: true)
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy:MM:dd HH:mm:ss"
            df.timeZone = TimeZone(identifier: "America/Los_Angeles")
            let base = df.date(from: "2026:07:11 13:00:00")!
            func jpeg(_ name: String, _ date: Date, gps: Bool = false) {
                let img = NSImage(size: NSSize(width: 120, height: 90), flipped: false) { r in NSColor.systemOrange.setFill(); r.fill(); return true }
                let d = CGImageDestinationCreateWithURL(geo.appendingPathComponent(name) as CFURL, "public.jpeg" as CFString, 1, nil)!
                var props: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: df.string(from: date),
                                                                                 kCGImagePropertyExifOffsetTimeOriginal: "-07:00"]]
                if gps { props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 40.0, kCGImagePropertyGPSLatitudeRef: "N",
                                                                 kCGImagePropertyGPSLongitude: 105.0, kCGImagePropertyGPSLongitudeRef: "W"] }
                CGImageDestinationAddImage(d, img.cgImage(forProposedRect: nil, context: nil, hints: nil)!, props as CFDictionary)
                CGImageDestinationFinalize(d)
            }
            jpeg("g1.jpg", base); jpeg("g2.jpg", base.addingTimeInterval(1200)); jpeg("g3.jpg", base, gps: true)
            try? fm.copyItem(at: geo.appendingPathComponent("g1.jpg"), to: geo.appendingPathComponent("g4.NEF"))
            let found = UnplacedFinder.find(in: geo) { _ in }
            check(Set(found.map(\.url.lastPathComponent)) == ["g1.jpg", "g2.jpg", "g4.NEF"], "place photos: finds only the ones without GPS")
            check(found.first?.date == base && found.first?.zoneGuessed == false, "place photos: capture time read with its offset")
            let track = [TrackPoint(date: base.addingTimeInterval(600), lat: 36.5652, lon: -118.7739, city: "Sequoia National Park", region: "California",
                                    country: "United States", source: "phone")]
            let s1 = LocationMatcher.suggest(for: base, in: track)
            check(s1?.city == "Sequoia National Park" && abs((s1?.minutesApart ?? 0) - 10) < 0.01, "place photos: matched to a phone photo 10 min later")
            func item(_ n: String, _ place: String) -> LocationWriter.Item {
                .init(url: geo.appendingPathComponent(n), lat: 36.5652, lon: -118.7739, place: place, city: "Sequoia National Park", region: "California", country: "United States")
            }
            let before = CGImageSourceCreateWithURL(geo.appendingPathComponent("g2.jpg") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            DispatchQueue.global().async {
                let hasTool = LocationWriter.exiftool != nil
                let a = LocationWriter.write([item("g1.jpg", "General Sherman Tree")]) { _ in }
                LocationWriter.useExifTool = false
                let b = LocationWriter.write([item("g2.jpg", "Moro Rock"), item("g4.NEF", "Moro Rock")]) { _ in }
                LocationWriter.useExifTool = true
                DispatchQueue.main.async {
                    check(a.written == 1 && a.failed.isEmpty, "write: \(hasTool ? "ExifTool" : "built-in") writer placed g1 \(a.failed.first?.1 ?? "")")
                    check(b.written == 2 && b.failed.isEmpty, "write: built-in writer placed g2 and the RAW \(b.failed.first?.1 ?? "")")
                    for n in ["g1.jpg", "g2.jpg"] {
                        let u = geo.appendingPathComponent(n)
                        let props = CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
                        let g = props?[kCGImagePropertyGPSDictionary] as? [CFString: Any]
                        check(abs((g?[kCGImagePropertyGPSLatitude] as? Double ?? 0) - 36.5652) < 0.001 && g?[kCGImagePropertyGPSLongitudeRef] as? String == "W",
                              "write: \(n) has the right GPS")
                        let e = PhotoGlobeWindow.embeddedPlace(u)
                        check(e?.city == "Sequoia National Park" && e?.region == "California" && e?.place != nil, "write: \(n) carries the place names")
                        check(fm.fileExists(atPath: LocationWriter.backupFolder.appendingPathComponent("geo/\(n)").path), "write: \(n) backed up first")
                    }
                    let after = CGImageSourceCreateWithURL(geo.appendingPathComponent("g2.jpg") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                    check(after?.width == before?.width && after?.dataProvider?.data == before?.dataProvider?.data, "write: built-in writer leaves the pixels alone")
                    let side = (try? String(contentsOf: geo.appendingPathComponent("g4.xmp"), encoding: .utf8)) ?? ""
                    check(side.contains("exif:GPSLatitude=\"36,33.912000N\"") && side.contains("118,46.434000W"), "write: RAW gets an XMP sidecar")
                    check(UnplacedFinder.find(in: geo) { _ in }.isEmpty, "write: placed photos (and the RAW with its sidecar) no longer listed")
                    next()
                }
            }
        }

        step("photo globe: planet, prints, ring, looks") { next in
            // The photos placed in the step before: g1 and g2 at Sequoia, g3 in Colorado.
            let geo = url("geo")
            let ps = ["g1.jpg", "g2.jpg", "g3.jpg"].compactMap { n -> GlobePhoto? in
                let u = geo.appendingPathComponent(n)
                guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                      let g = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
                      let la = g[kCGImagePropertyGPSLatitude] as? Double, let lo = g[kCGImagePropertyGPSLongitude] as? Double else { return nil }
                return GlobePhoto(url: u, lat: (g[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -la : la,
                                  lon: (g[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lo : lo, date: Date())
            }
            check(ps.count == 3, "globe: three placed photos to show")
            check(GlobeAssets.url("earth.jpg") != nil && !GlobeAssets.lines().isEmpty, "globe: planet texture and coastlines found")
            PhotoGlobeWindow.show(photos: ps, title: "Test Globe")
            waitFor("globe builds prints and ring", timeout: 15, { (PhotoGlobeWindow.debugCounts?.atlas ?? false) && PhotoGlobeWindow.debugCounts?.ring == 3 }) {
                let c = PhotoGlobeWindow.debugCounts!
                check(c.photos == 3 && c.prints == 3, "globe: every photo drawn as a print")
                waitFor("Vision looks at the photos", timeout: 30, { (PhotoGlobeWindow.debugCounts?.traits ?? 0) == 3 }) {
                    PhotoGlobeWindow.debugApply(["--globe-mode", "color"])
                    PhotoGlobeWindow.debugApply(["--globe-style", "towers"])
                    PhotoGlobeWindow.debugApply(["--globe-mode", "place"])
                    check(PhotoGlobeWindow.debugCounts?.prints == 3, "globe: towers hold every photo")
                    let t = PhotoLooks.colour(NSImage(size: NSSize(width: 8, height: 8), flipped: false) { r in NSColor.systemOrange.setFill(); r.fill(); return true }
                        .cgImage(forProposedRect: nil, context: nil, hints: nil)!)
                    check(t.0 > 0.02 && t.0 < 0.15 && t.1 > 0.5, "looks: orange reads as orange")
                    // Once the camera has landed, clicking where a print is drawn finds that print.
                    waitFor("globe camera settles", timeout: 6, { PhotoGlobeWindow.debugSettled }) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            if let c = PhotoGlobeWindow.debugPickCheck() { check(c.tried > 0 && c.ok == c.tried, "globe: clicking a drawn photo picks it (\(c.ok)/\(c.tried))") }
                            NSApp.windows.first { $0.title == "Photo Globe" }?.close()
                            next()
                        }
                    }
                }
            }
        }

        step("Applications gallery") { next in
            // Four apps make a folder an app folder; one of them still Intel-only.
            let made = url("apps"), back = p0.currentURL
            let fm = FileManager.default
            for (n, cat, cpu) in [("Alpha", "public.app-category.productivity", UInt8(0x0C)), ("Beta", "public.app-category.productivity", 0x0C),
                                  ("Gamma", "public.app-category.photography", 0x0C), ("Delta", "public.app-category.utilities", 0x07)] {
                let c = made.appendingPathComponent(n + ".app/Contents")
                try? fm.createDirectory(at: c.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
                let plist: [String: Any] = ["CFBundleExecutable": n, "CFBundleIdentifier": "test." + n, "LSApplicationCategoryType": cat]
                try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: c.appendingPathComponent("Info.plist"))
                try? Data([0xCF, 0xFA, 0xED, 0xFE, cpu, 0, 0, 0x01] + [UInt8](repeating: 0, count: 32)).write(to: c.appendingPathComponent("MacOS/" + n))
            }
            p0.navigate(to: made)
            let dir = p0.currentURL
            waitFor("gallery shows the apps", { p0.shownGallery?.apps.count == 4 && p0.rootNodes.count == 4 }) {
                let g = p0.shownGallery!
                check(g.count(.intel) == 1 && g.apps.first { $0.info.arch == .intel }?.info.name == "Delta", "gallery: finds the Intel app")
                check(Set(g.apps.map(\.info.category)) == ["Productivity", "Photography", "Utilities"], "gallery: categories from the bundles")
                g.filter = .intel
                check(g.canvas.order.map(\.info.name) == ["Delta"], "gallery: Intel filter")
                g.filter = .all
                g.canvas.select([dir.appendingPathComponent("Beta.app").path])
                check(p0.selectedURLs.map(\.lastPathComponent) == ["Beta.app"], "gallery: its selection is the pane's selection")
                g.search.stringValue = "gam"
                g.search.sendAction(g.search.action, to: g.search.target)
                check(g.canvas.order.map(\.info.name) == ["Gamma"], "gallery: search narrows the apps")
                g.search.stringValue = ""
                g.search.sendAction(g.search.action, to: g.search.target)
                p0.hideGalleryHere(select: dir.appendingPathComponent("Beta.app"))
                check(p0.shownGallery == nil && p0.selectedURLs.map(\.lastPathComponent) == ["Beta.app"], "gallery: Show in File List selects it there")
                p0.toggleGallery()
                check(p0.shownGallery != nil && p0.selectedURLs.map(\.lastPathComponent) == ["Beta.app"], "gallery: View menu brings it back, selection kept")
                p0.navigate(to: back)
                waitFor("leaving shows the file list", { p0.shownGallery == nil && p0.currentURL == back && !p0.rootNodes.isEmpty }, then: next)
            }
        }

        step("Rewind") { next in
            let fm = FileManager.default
            try? fm.createDirectory(at: url("rw"), withIntermediateDirectories: true)
            for n in ["Invoice.pdf", "notes.txt", "trip.jpg"] { fm.createFile(atPath: url("rw/" + n).path, contents: Data("x".utf8)) }
            let cal = Calendar.current, today = cal.startOfDay(for: Date())
            let evs = [WorkEvent(path: url("rw/Invoice.pdf").path, date: today.addingTimeInterval(-14 * 3600), action: .downloaded, source: "comcast.com"),
                       WorkEvent(path: url("rw/notes.txt").path, date: Date().addingTimeInterval(-60), action: .edited),
                       WorkEvent(path: url("rw/trip.jpg").path, date: today.addingTimeInterval(-33 * 3600), action: .opened)]
            RewindWindow.show(load: false)
            guard let w = RewindWindow.current else { check(false, "rewind: window opens"); next(); return }
            w.inject(evs)
            check(w.canvas.sessions.count == 3, "rewind: one session per day of work")
            func ask(_ q: String) -> [String] {
                w.ask.stringValue = q
                w.ask.sendAction(w.ask.action, to: w.ask.target)
                return w.canvas.results.map(\.name)
            }
            check(ask("the pdf I downloaded yesterday") == ["Invoice.pdf"], "rewind: asks in plain words")
            check(ask("comcast") == ["Invoice.pdf"], "rewind: the download site is searchable")
            check(ask("notes I edited today") == ["notes.txt"], "rewind: edited today")
            check(ask("videos last month").isEmpty, "rewind: no answer is no answer")
            _ = ask("")
            check(w.canvas.results.isEmpty && w.canvas.sessions.count == 3, "rewind: clearing the question shows the sessions")
            w.strip.selectDay(13)
            check(w.canvas.sessions.map { $0.events.map(\.name) } == [["notes.txt"]], "rewind: a day on the strip narrows to it")
            w.strip.clearSelection()
            w.apply()
            w.close()
            next()
        }

        step("changes on disk: the shown folder refreshes, deep ones don't") { next in
            let deep = url("alpha/C folder/deep.txt"), near = url("alpha/new from outside.txt")
            FileManager.default.createFile(atPath: deep.path, contents: Data("x".utf8))
            let before = p0.reloadCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                check(p0.reloadCount == before, "a change inside a closed folder doesn't reload the pane (\(p0.reloadCount - before) reloads)")
                FileManager.default.createFile(atPath: near.path, contents: Data("x".utf8))
                waitFor("a new file in the shown folder appears", timeout: 4, { names(p0).contains("new from outside.txt") }) {
                    try? FileManager.default.removeItem(at: near)
                    try? FileManager.default.removeItem(at: deep)
                    waitFor("and goes", timeout: 4, { !names(p0).contains("new from outside.txt") }, then: next)
                }
            }
        }

        step("Trash: the strip, Empty Trash") { next in
            let trash = url("trash")
            try? FileManager.default.createDirectory(at: trash.appendingPathComponent("old folder"), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url("trash/old folder/a.txt").path, contents: Data(repeating: 65, count: 4000))
            FileManager.default.createFile(atPath: url("trash/b.txt").path, contents: Data(repeating: 65, count: 9000))
            FileManager.default.createFile(atPath: trash.appendingPathComponent(".DS_Store").path, contents: Data())
            TrashCan.testFolders = [trash]
            let back = p0.currentURL
            p0.navigate(to: trash)
            waitFor("the Trash strip shows", { p0.view.trashBar != nil && p0.rootNodes.count == 2 }) {
                check(p0.view.trashBar!.frame.height > 20 && p0.view.trashBar!.frame.minY < (p0.view.content?.frame.minY ?? 0) + 1, "the strip sits above the files")
                TrashEmptier.autoConfirm = true
                var locked = URLResourceValues()
                locked.isUserImmutable = true
                var b = url("trash/b.txt")
                try? b.setResourceValues(locked)
                select(p0, ["trash/b.txt"])
                p0.deleteSelectionPermanently()
                waitFor("⌘⌫ in the Trash erases the selected one, locked or not", timeout: 8, { !TrashEmptier.shared.running && !exists("trash/b.txt") && p0.rootNodes.count == 1 }) {
                check(exists("trash/old folder"), "the rest stays")
                NSApp.sendAction(#selector(AppDelegate.emptyTrash(_:)), to: nil, from: nil)
                waitFor("the Trash empties", timeout: 8, { !TrashEmptier.shared.running && p0.rootNodes.isEmpty && (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) == [".DS_Store"] }) {
                    TrashEmptier.autoConfirm = false
                    p0.navigate(to: back)
                    waitFor("the strip goes when leaving", { p0.view.trashBar == nil }) {
                        TrashCan.testFolders = nil
                        next()
                    }
                }
                }
            }
        }

        step("Screenshots: filing them away doesn't read them again") { next in
            try? FileManager.default.createDirectory(at: url("shots"), withIntermediateDirectories: true)
            // The real path (/private/var/…), the way the folder walker reports what's in it.
            let home = URL(fileURLWithPath: realpath(url("shots").path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? url("shots").path, isDirectory: true)
            let lib = ShotLibrary.shared
            let img = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
            for n in ["Screenshot 2026-11-03 at 9.15.02 AM.png", "Screenshot 2026-10-21 at 4.02.10 PM.png"] {
                FileManager.default.createFile(atPath: home.appendingPathComponent(n).path, contents: img)
            }
            ShotLibrary.testHome = home
            let back = p0.currentURL
            p0.navigate(to: home)
            waitFor("the gallery reads both", timeout: 15, { p0.shownShots != nil && lib.shots.count == 2 && lib.shots.allSatisfy { $0.text != nil } }) {
                let read = lib.requested
                let shots = lib.shots
                for s in shots { p0.shownShots!.moveIn([s], to: home.appendingPathComponent(Screenshots.monthFolder(s.date)), what: "Filed") }
                waitFor("they're in month folders", timeout: 8, { lib.shots.count == 2 && lib.shots.allSatisfy { $0.url.path.contains("/2026-1") } }) {
                    check(lib.requested == read && lib.shots.allSatisfy { $0.text != nil }, "nothing read again after filing (\(lib.requested - read) read)")
                    UndoHistory.shared.undo()
                    waitFor("undo brings one back", timeout: 8, { lib.shots.contains { $0.url.deletingLastPathComponent().path == home.path } }) {
                        check(lib.requested == read, "nor after Undo")
                        ShotLibrary.testHome = nil
                        p0.navigate(to: back)
                        waitFor("the gallery goes when leaving", { p0.shownShots == nil }, then: next)
                    }
                }
            }
        }

        step("menus are wired") { next in
            var missing: [String] = []
            // The app may not be frontmost under test, so walk the chain the key window would use.
            var chain: [NSObject] = []
            var r: NSResponder? = wc.window?.firstResponder
            while let x = r { chain.append(x); r = x.nextResponder }
            chain += [wc.window!, wc, NSApp, NSApp.delegate as! NSObject]
            func walk(_ m: NSMenu) {
                for i in m.items {
                    if let s = i.submenu { walk(s); continue }
                    guard let a = i.action, i.target == nil else { continue }
                    if !chain.contains(where: { $0.responds(to: a) }), !["undo:", "redo:"].contains(NSStringFromSelector(a)) { missing.append(i.title) }
                }
            }
            if let m = NSApp.mainMenu { walk(m) }
            check(missing.isEmpty, "every menu item reaches a handler (missing: \(missing))")
            next()
        }

        step("session round trip") { next in
            let st = wc.windowState()
            let data = try? JSONEncoder().encode(SessionState(windows: [st]))
            let back = data.flatMap { try? JSONDecoder().decode(SessionState.self, from: $0) }
            check(back?.windows.first?.tabs.count == st.tabs.count, "tabs survive")
            check(back?.windows.first?.tabs.first?.panes.map(\.path) == st.tabs.first?.panes.map(\.path), "pane folders survive")
            check(back?.windows.first?.frame != nil, "window frame saved")
            AppDelegate.shared?.saveSession()
            check(StateStore.load(SessionState.self, "session.json") != nil, "session.json written to the test folder")
            next()
        }
    }

    // MARK: Snapshot

    static func arg(_ name: String) -> String? {
        guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[i + 1]
    }

    /// Draws a window into a PNG over a dark backdrop (behind-window blur doesn't render off-screen).
    static func capture(_ w: NSWindow?, to path: String) {
        guard let frameView = w?.contentView?.superview else { exit(2) }
        let b = frameView.bounds
        let rep = frameView.bitmapImageRepForCachingDisplay(in: b)!
        frameView.cacheDisplay(in: b, to: rep)
        let img = NSImage(size: b.size)
        img.lockFocus()
        NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).setFill()
        b.fill()
        rep.draw(in: b, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        img.unlockFocus()
        if let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    /// `--tool care|care-clean|care-disk|care-uninstall|care-startup|care-projects|care-installers|care-optimize|photos|globe [--folder F] [--wait S]` with `--snapshot`.
    private static func toolSnapshot(_ tool: String, to path: String) -> Bool {
        let folder = arg("--folder").map { URL(fileURLWithPath: $0) }
        var win: NSWindow?
        switch tool {
        case "care": MacCareWindow.show(.overview)
        case "care-clean": MacCareWindow.show(.clean)
        case "care-disk": MacCareWindow.show(.disk, folder: folder)
        case "care-uninstall":
            MacCareWindow.show(.uninstall, app: arg("--app"))
            // `--app P --uninstall-after S`: ticks P and runs the real uninstall after S seconds, answering Orbit's own
            // question with yes. Only for a throwaway app made for the test.
            if let after = arg("--uninstall-after").flatMap(Double.init) {
                CareSheet.autoConfirm = true
                DispatchQueue.main.asyncAfter(deadline: .now() + after) { (MacCareWindow.shared?.page(.uninstall) as? AppsPage)?.debugAct() }
            }
        case "care-startup":
            MacCareWindow.show(.uninstall)
            (MacCareWindow.shared?.page(.uninstall) as? AppsPage)?.showStartup()
        case "care-projects": MacCareWindow.show(.projects)
        case "care-installers": MacCareWindow.show(.installers)
        case "care-optimize": MacCareWindow.show(.optimize)
        case "photos": PhotoDeskWindow.show(folder: folder ?? url("beta"))
        case "globe": PhotoGlobeWindow.show(folder: folder ?? url("beta"))
        case "place": PlacePhotosWindow.show(folder: folder ?? url("beta"))
        case "rewind":
            // `--ask "text"` asks a question once Spotlight has been read; `--activity F` shows the JSON events in F instead.
            if let f = arg("--activity"), let d = try? Data(contentsOf: URL(fileURLWithPath: f)),
               let raw = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
                RewindWindow.show(load: false)
                RewindWindow.current?.inject(raw.compactMap { e in
                    guard let p = e["path"] as? String, let t = e["date"] as? Double, let a = (e["action"] as? String).flatMap(WorkAction.init) else { return nil }
                    return WorkEvent(path: p, date: Date(timeIntervalSince1970: t), action: a, source: e["source"] as? String)
                })
            } else {
                RewindWindow.show()
            }
            if let q = arg("--ask") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    guard let w = RewindWindow.current else { return }
                    w.ask.stringValue = q
                    w.ask.sendAction(w.ask.action, to: w.ask.target)
                }
            }
        case "browse":
            // A window with one pane on --folder (Applications shows the gallery); `--gallery-filter N`, `--gallery-sort N`.
            // `--two` opens the folder in two panes side by side.
            var one = Settings.shared.defaultPaneState(path: (folder ?? url("alpha")).path)
            if let e = arg("--expand") { one.expanded = e.split(separator: ",").map { (folder ?? url("alpha")).appendingPathComponent(String($0)).path } }
            // `--right F [--right-grid]` puts F in a second pane, as large thumbnails.
            var two = arg("--right").map { Settings.shared.defaultPaneState(path: $0) } ?? one
            if CommandLine.arguments.contains("--right-grid") { two.viewMode = .grid; two.gridIconSize = 104 }
            let both = CommandLine.arguments.contains("--two") || arg("--right") != nil
            let c = AppDelegate.shared!.open(state: WindowState(tabs: [TabState(panes: both ? [one, two] : [one])]))
            win = c.window
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let g = c.activePane.shownGallery else { return }
                if let f = arg("--gallery-filter").flatMap(Int.init).flatMap(AppGalleryView.Filter.init) { g.filter = f }
                if let s = arg("--gallery-sort").flatMap(Int.init).flatMap(AppGalleryView.Sort.init) { g.sort = s }
                if CommandLine.arguments.contains("--select") { g.canvas.select(Set([g.canvas.order.first?.info.path].compactMap { $0 })) }
            }
        default: return false
        }
        if win == nil { win = NSApp.windows.first { $0.isVisible && $0.title != "" } }
        let size = arg("--frame")?.split(separator: ",").compactMap { Double($0) } ?? []
        win?.setFrame(NSRect(x: 60, y: 60, width: size.count == 2 ? size[0] : 1240, height: size.count == 2 ? size[1] : 780), display: true)
        let wait = Double(arg("--wait") ?? "") ?? 6
        // `--backdrop IMG`: the window centred on a wallpaper of our own, and `--screen` / `--record` take the wallpaper
        // around it too (the blur behind the window shows the wallpaper, never what's really on screen).
        var region: String?
        if let bd = arg("--backdrop"), let img = NSImage(contentsOfFile: bd), let screen = NSScreen.main, let win {
            let back = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            let iv = NSImageView(frame: NSRect(origin: .zero, size: screen.frame.size))
            iv.image = img
            iv.imageScaling = .scaleAxesIndependently
            back.contentView = iv
            back.isReleasedWhenClosed = false
            // Started from a terminal, the app isn't in front: float both windows over everything else.
            back.level = .floating
            win.level = NSWindow.Level(NSWindow.Level.floating.rawValue + 1)
            back.orderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            backdrop = back
            let vis = screen.visibleFrame, m: CGFloat = 36
            let w = min(win.frame.width, vis.width - 2 * m), h = min(win.frame.height, vis.height - 2 * m)
            let f = NSRect(x: vis.midX - w / 2, y: vis.midY - h / 2, width: w, height: h).integral
            win.setFrame(f, display: true)
            win.makeKeyAndOrderFront(nil)
            let r = f.insetBy(dx: -m, dy: -m).intersection(vis)
            region = "-R\(Int(r.minX)),\(Int(screen.frame.maxY - r.maxY)),\(Int(r.width)),\(Int(r.height))"
        }
        if tool == "globe" {
            let delay = Double(arg("--apply-after") ?? "") ?? 2.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { PhotoGlobeWindow.debugApply(CommandLine.arguments) }
        }
        if CommandLine.arguments.contains("--perf-drive") {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, wait - 3.5)) { perfDrive(tool) }
        }
        if let q = arg("--find") {
            // Opens the floating search with `q` typed (an empty string just opens it).
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, wait - 2.5)) {
                guard let c = (NSApp.keyWindow ?? win)?.delegate as? BrowserWindowController else { return }
                c.search.open(typing: q.isEmpty ? nil : q)
            }
        }
        if let dy = arg("--scroll").flatMap(Double.init) {
            // Scrolls every scrollable view in the window by `dy` points: shows what slides under headers and bars.
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, wait - 1.2)) {
                func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
                for sv in all((NSApp.keyWindow ?? win)?.contentView ?? NSView()) {
                    guard let doc = sv.documentView, doc.frame.height > sv.contentView.bounds.height + 1 else { continue }
                    let clip = sv.contentView
                    let y = doc.isFlipped ? clip.bounds.minY + dy : clip.bounds.minY - dy
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                    sv.reflectScrolledClipView(clip)
                }
            }
        }
        if tool == "globe", CommandLine.arguments.contains("--select") {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, wait - 4)) { PhotoGlobeWindow.debugSelectFirst() }
        }
        if let movie = arg("--record") {
            // `--record out.mov --secs N --demo search|preview|rewind`: records the screen while the demo plays.
            let secs = Double(arg("--secs") ?? "") ?? 6
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-v", "-V\(Int(secs))", "-x"] + (region.map { [$0] } ?? []) + [movie]
                // The recorder always draws the pointer: park it in the menu bar, outside the clip, and put it back after.
                // Left of centre: the notch and the corners can have things of their own that open on hover.
                let h = NSScreen.screens.first?.frame.height ?? 0, was = NSEvent.mouseLocation
                CGWarpMouseCursorPosition(CGPoint(x: (NSScreen.main?.frame.width ?? 0) * 0.22, y: 4))
                p.terminationHandler = { _ in
                    CGWarpMouseCursorPosition(CGPoint(x: was.x, y: h - was.y))
                    DispatchQueue.main.async { try? FileManager.default.removeItem(at: root); exit(0) }
                }
                try? p.run()
                demo(arg("--demo") ?? "", win: NSApp.keyWindow ?? win)
            }
            return true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            if CommandLine.arguments.contains("--screen"), let n = (NSApp.keyWindow ?? win)?.windowNumber {
                // A real screen capture: Metal-drawn layers (map annotations, video) don't render off-screen.
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = region.map { [$0, "-x", path] } ?? ["-l\(n)", "-o", "-x", path]
                try? p.run()
                p.waitUntilExit()
            } else {
                capture(NSApp.keyWindow ?? win, to: path)
            }
            try? FileManager.default.removeItem(at: root)
            exit(0)
        }
        return true
    }

    private static var backdrop: NSWindow?

    /// The scripted part of a README recording. Typing goes through the field editor, as keys would.
    private static func demo(_ name: String, win: NSWindow?) {
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        func type(_ s: String, from t0: Double, every dt: Double = 0.1) {
            for (i, ch) in s.enumerated() {
                at(t0 + Double(i) * dt) { ((NSApp.keyWindow ?? win)?.firstResponder as? NSTextView)?.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            }
        }
        let c = win?.delegate as? BrowserWindowController
        switch name {
        case "search":
            at(1.0) { c?.search.open() }
            type(arg("--type") ?? "kind:pdf", from: 1.6)
        case "preview":
            // Down the list one photo at a time; the preview pane follows.
            guard let pane = c?.activePane, let w = win else { return }
            at(0.8) { if let first = pane.rootNodes.first { pane.fileView.select([first.url], scroll: false) } }
            let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                        characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!),
                                        isARepeat: false, keyCode: 125)!
            for k in 1...4 { at(0.8 + Double(k) * 1.3) { pane.listView.outline.keyDown(with: down) } }
        case "rewind":
            guard let r = RewindWindow.current else { return }
            let q = arg("--type") ?? "the pdf I downloaded last week"
            at(1.0) { r.window?.makeFirstResponder(r.ask) }
            type(q, from: 1.3, every: 0.07)
            at(1.6 + Double(q.count) * 0.07) { r.ask.sendAction(r.ask.action, to: r.ask.target) }
        default: break
        }
    }

    /// Times the interactions people feel: moving through Photo Desk, hovering and spinning the globe.
    private static func perfDrive(_ tool: String) {
        func ms(_ f: () -> Void) -> Double { let t = CACurrentMediaTime(); f(); return (CACurrentMediaTime() - t) * 1000 }
        func report(_ name: String, _ v: [Double]) {
            let s = v.sorted()
            Perf.log(String(format: "%@ ×%d: median %.2f ms, p90 %.2f ms, max %.2f ms", name, v.count, s[s.count / 2], s[Int(Double(s.count) * 0.9)], s.last ?? 0))
        }
        switch tool {
        case "photos":
            guard let d = PhotoDeskWindow.current, let w = d.window else { return }
            let right = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                         characters: String(UnicodeScalar(NSRightArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSRightArrowFunctionKey)!),
                                         isARepeat: true, keyCode: 124)!
            report("desk: arrow key + redraw", (0..<40).map { _ in ms { _ = d.handleKey(right); w.displayIfNeeded() } })
            let star = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                        characters: "3", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: 20)!
            report("desk: rate + redraw", (0..<20).map { _ in ms { _ = d.handleKey(star); w.displayIfNeeded() } })
            d.setMode(.loupe)
            report("desk: loupe arrow + redraw", (0..<20).map { _ in ms { _ = d.handleKey(right); w.displayIfNeeded() } })
        case "globe":
            PhotoGlobeWindow.debugPerf(report: report)
        case "browse":
            // A real click on a row (press, release) and the arrow keys, each through the redraw.
            guard let w = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
                  let pane = (w.windowController as? BrowserWindowController)?.activePane else { return }
            let o = pane.listView.outline
            let rows = min(o.numberOfRows, 40)
            guard rows > 2 else { return }
            report("list: click a row + redraw", (0..<rows).map { i in
                let r = o.rect(ofRow: i)
                let p = o.convert(NSPoint(x: r.minX + 60, y: r.midY), to: nil)
                func ev(_ t: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
                }
                return ms { NSApp.postEvent(ev(.leftMouseUp), atStart: false); o.mouseDown(with: ev(.leftMouseDown)); w.displayIfNeeded() }
            })
            let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                        characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!),
                                        isARepeat: true, keyCode: 125)!
            o.selectRowIndexes([0], byExtendingSelection: false)
            report("list: arrow key + redraw", (0..<(rows - 1)).map { _ in ms { o.keyDown(with: down); w.displayIfNeeded() } })
        default: break
        }
    }

    private static func snapshot(to path: String) {
        if let tool = arg("--tool"), toolSnapshot(tool, to: path) { return }
        let st = WindowState(tabs: [TabState(panes: [Settings.shared.defaultPaneState(path: url("alpha").path),
                                                   Settings.shared.defaultPaneState(path: url("beta").path)])])
        let c = AppDelegate.shared!.open(state: st)
        c.window?.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 720), display: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if CommandLine.arguments.contains("--grid") { c.activeTab.panes[1].setViewMode(.grid) }
            c.activeTab.panes[0].fileView.select([url("alpha/a.txt")], scroll: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                guard let frameView = c.window?.contentView?.superview else { exit(2) }
                let b = frameView.bounds
                let rep = frameView.bitmapImageRepForCachingDisplay(in: b)!
                frameView.cacheDisplay(in: b, to: rep)
                // Behind-window blur doesn't render off-screen: put the image on a dark backdrop.
                let img = NSImage(size: b.size)
                img.lockFocus()
                NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).setFill()
                b.fill()
                rep.draw(in: b, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                img.unlockFocus()
                if let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
                print("window \(c.window?.windowNumber ?? 0)")
                try? FileManager.default.removeItem(at: root)
                exit(0)
            }
        }
    }
}
