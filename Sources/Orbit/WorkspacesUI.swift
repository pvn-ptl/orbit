import AppKit
import OrbitCore

extension Notification.Name {
    static let orbitWorkspacesChanged = Notification.Name("OrbitWorkspacesChanged")
}

/// Saved window layouts, shared by every window (workspaces.json).
final class WorkspaceStore {
    static let shared = WorkspaceStore()
    private(set) var library = WorkspaceLibrary()
    /// Windows closed recently, newest first (Restore Previous Window).
    private(set) var closedWindows: [WindowState] = []

    func load() {
        library = StateStore.load(WorkspaceLibrary.self, "workspaces.json") ?? WorkspaceLibrary()
        closedWindows = StateStore.load([WindowState].self, "closed-windows.json") ?? []
    }

    func update(_ change: (inout WorkspaceLibrary) -> Void) {
        change(&library)
        StateStore.save(library, "workspaces.json")
        NotificationCenter.default.post(name: .orbitWorkspacesChanged, object: nil)
    }

    func workspace(_ id: UUID?) -> Workspace? { library.workspaces.first { $0.id == id } }

    func noteClosed(_ w: WindowState) {
        closedWindows.insert(w, at: 0)
        if closedWindows.count > 10 { closedWindows.removeLast(closedWindows.count - 10) }
        StateStore.save(closedWindows, "closed-windows.json")
    }

    func popClosed() -> WindowState? {
        guard !closedWindows.isEmpty else { return nil }
        let w = closedWindows.removeFirst()
        StateStore.save(closedWindows, "closed-windows.json")
        return w
    }
}

extension BrowserWindowController {
    var workspace: Workspace? { WorkspaceStore.shared.workspace(workspaceID) }

    /// ⌘S: saves this window's layout to its workspace, or asks for a name the first time.
    @objc func saveWorkspace(_ sender: Any?) {
        if let ws = workspace {
            WorkspaceStore.shared.update { lib in
                if let i = lib.workspaces.firstIndex(where: { $0.id == ws.id }) { lib.workspaces[i].update(self.windowState()) }
            }
            Haptics.shared.completed()
            ToastCenter.shared.show("Saved “\(ws.name)”", style: .success, symbol: "square.stack.3d.up.fill", in: self)
            return
        }
        saveWorkspaceAs(sender)
    }

    /// ⌥⇧⌘S: saves this layout as a new workspace.
    @objc func saveWorkspaceAs(_ sender: Any?) {
        let suggested = WorkspaceStore.shared.library.uniqueName(activePane.displayName)
        askName(title: "Save Workspace", message: "Saves this window's tabs, panes and folders so you can come back to them.",
                initial: suggested, button: "Save") { name in
            let ws = Workspace(name: WorkspaceStore.shared.library.uniqueName(name), window: self.windowState())
            WorkspaceStore.shared.update { $0.workspaces.append(ws) }
            self.workspaceID = ws.id
            self.stateChanged()
            self.layoutTitleRow()
            Haptics.shared.completed()
            ToastCenter.shared.show("Saved workspace “\(ws.name)”", style: .success, symbol: "square.stack.3d.up.fill", in: self)
        }
    }

    /// ⌘K: the workspace picker.
    @objc func showWorkspacePicker(_ sender: Any?) {
        WorkspacePicker.show(for: self)
    }

    /// Restore Saved Layout: puts this window back the way its workspace was saved.
    @objc func restoreSavedLayout(_ sender: Any?) {
        guard let ws = workspace else { NSSound.beep(); return }
        apply(ws.window, keepFrame: true)
        ToastCenter.shared.show("Restored “\(ws.name)”", symbol: "arrow.counterclockwise.circle.fill", in: self)
    }

    /// Opens a workspace here (replacing this window's tabs) or in a new window.
    func open(_ ws: Workspace, newWindow: Bool) {
        if newWindow {
            AppDelegate.shared?.openWindow(state: ws.window, workspace: ws.id)
        } else {
            workspaceID = ws.id
            apply(ws.window, keepFrame: true)
        }
    }

    func askName(title: String, message: String, initial: String, button: String, done: @escaping (String) -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        f.stringValue = initial
        a.accessoryView = f
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard let w = window else { return }
        a.beginSheetModal(for: w) { r in
            let n = f.stringValue.trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, !n.isEmpty { done(n) }
        }
    }
}

/// The ⌘K picker: type to find a workspace by name or folder; Return opens here, ⇧Return in a new window.
final class WorkspacePicker: NSPanel, NSTextFieldDelegate {
    private static var current: WorkspacePicker?
    private weak var browser: BrowserWindowController?
    private let field = NSTextField()
    private let list = PickerList()
    private var results: [Workspace] = []

    static func show(for b: BrowserWindowController) {
        current?.close()
        let p = WorkspacePicker(browser: b)
        current = p
        if let w = b.window {
            p.setFrameOrigin(NSPoint(x: w.frame.midX - p.frame.width / 2, y: w.frame.maxY - 140 - p.frame.height))
        }
        p.makeKeyAndOrderFront(nil)
        p.refresh()
        Anim.pulse(p.contentView!)
    }

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360), styleMask: [.titled, .fullSizeContentView, .closable],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        appearance = Theme.current.appearance
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 520, height: 360))
        let bg = NSVisualEffectView(frame: root.bounds)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.autoresizingMask = [.width, .height]
        root.addSubview(bg)
        let icon = NSImageView(image: NSImage.symbol("square.stack.3d.up.fill", 16, .semibold) ?? NSImage())
        icon.contentTintColor = Theme.current.accent
        icon.frame = NSRect(x: 20, y: 30, width: 22, height: 22)
        root.addSubview(icon)
        field.frame = NSRect(x: 50, y: 28, width: 450, height: 26)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17, weight: .medium)
        field.placeholderString = "Open a workspace…"
        field.delegate = self
        root.addSubview(field)
        list.frame = NSRect(x: 10, y: 66, width: 500, height: 254)
        list.onPick = { [weak self] i, newWindow in self?.pick(i, newWindow: newWindow) }
        root.addSubview(list)
        let hint = makeLabel("↩ open here    ⇧↩ new window    ⌘S save current", size: 11, color: Theme.current.faintText)
        hint.frame = NSRect(x: 20, y: 330, width: 480, height: 16)
        root.addSubview(hint)
        contentView = root
        initialFirstResponder = field
    }

    override var canBecomeKey: Bool { true }

    func refresh() {
        results = WorkspaceStore.shared.library.search(field.stringValue)
        list.items = results.map { ws in
            let folders = ws.folders.map { ($0 as NSString).abbreviatingWithTildeInPath }
            return (ws.name, "\(ws.window.tabs.count) tab\(ws.window.tabs.count == 1 ? "" : "s") · " + folders.prefix(3).joined(separator: ", "),
                    ws.id == browser?.workspaceID)
        }
        if list.items.isEmpty { list.items = [("No workspaces yet", "Press ⌘S in a window to save its layout", false)]; list.empty = true } else { list.empty = false }
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(moveDown(_:)): list.move(1); return true
        case #selector(moveUp(_:)): list.move(-1); return true
        case #selector(insertNewline(_:)):
            pick(list.index, newWindow: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false); return true
        case #selector(cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    private func pick(_ i: Int, newWindow: Bool) {
        guard !list.empty, results.indices.contains(i) else { NSSound.beep(); return }
        let ws = results[i]
        close()
        browser?.open(ws, newWindow: newWindow)
        Haptics.shared.completed()
    }

    override func close() {
        super.close()
        WorkspacePicker.current = nil
    }
}

/// Rows with a title and a subtitle; one highlighted.
final class PickerList: NSView {
    var items: [(String, String, Bool)] = [] { didSet { index = 0; needsDisplay = true } }
    var empty = false
    private(set) var index = 0
    var onPick: ((Int, Bool) -> Void)?
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }

    func move(_ d: Int) {
        guard !items.isEmpty else { return }
        index = (index + d + items.count) % items.count
        Haptics.shared.hover(NSNumber(value: index))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = Theme.current
        for (i, it) in items.enumerated() {
            let r = NSRect(x: 0, y: CGFloat(i) * 46, width: bounds.width, height: 44)
            if r.minY > bounds.height { break }
            if i == index && !empty { gradientFill(r, radius: t.rowRadius + 2, alpha: 0.42) }
            NSAttributedString(string: it.0 + (it.2 ? "  · this window" : ""), attributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: .semibold), .foregroundColor: empty ? t.dimText : t.text])
                .draw(with: NSRect(x: 14, y: r.minY + 5, width: r.width - 28, height: 18), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            NSAttributedString(string: it.1, attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: t.dimText])
                .draw(with: NSRect(x: 14, y: r.minY + 24, width: r.width - 28, height: 16), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseMoved(with event: NSEvent) {
        let i = Int(convert(event.locationInWindow, from: nil).y / 46)
        if items.indices.contains(i), i != index { index = i; needsDisplay = true; Haptics.shared.hover(NSNumber(value: i)) }
    }
    override func mouseDown(with event: NSEvent) {
        let i = Int(convert(event.locationInWindow, from: nil).y / 46)
        if items.indices.contains(i) { onPick?(i, event.modifierFlags.contains(.shift)) }
    }
}
