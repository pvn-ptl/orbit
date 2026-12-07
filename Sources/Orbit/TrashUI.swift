import AppKit
import OrbitCore

/// Emptying the Trash: asks once, erases in the background, and says how much came back.
final class TrashEmptier {
    static let shared = TrashEmptier()
    static let changed = Notification.Name("OrbitTrashChanged")
    private(set) var running = false
    /// The self-test answers yes without showing the question.
    static var autoConfirm = false
    private(set) var done = 0
    private(set) var total = 0
    /// The last measure of the Trash (items, bytes), from a bar showing it.
    var lastMeasure: (count: Int, bytes: Int64)?

    private static let sound = NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/empty trash.aif", byReference: true)

    /// Asks, then erases `chosen` (items selected in the Trash), or everything in the Trash.
    func confirm(in window: NSWindow?, items chosen: [URL]? = nil) {
        guard !running else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let folders = TrashCan.folders()
            let items: [URL]
            if let chosen { items = chosen } else {
                do { items = try TrashCan.items(in: folders) } catch {
                    DispatchQueue.main.async {
                        ToastCenter.shared.show("Orbit can’t open the Trash. Turn on Full Disk Access for Orbit in System Settings.", style: .attention, symbol: "lock.fill",
                                                action: ("Open Settings", Volumes.openFullDiskAccess))
                    }
                    return
                }
            }
            // Asks at once: the size is the bar's last measure when it's of the same items, never measured here.
            let drives = folders.dropFirst().filter { f in items.contains { $0.path.hasPrefix(f.path + "/") } }
                .map { $0.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent }
            DispatchQueue.main.async {
                let bytes = chosen == nil ? self.lastMeasure.flatMap { $0.count == items.count ? $0.bytes : nil } : nil
                self.ask(items, bytes: bytes, drives: drives, whole: chosen == nil, window: window)
            }
        }
    }

    private func ask(_ items: [URL], bytes: Int64?, drives: [String], whole: Bool, window: NSWindow?) {
        guard !items.isEmpty else {
            ToastCenter.shared.show("The Trash is already empty", symbol: "trash")
            return
        }
        let n = items.count
        if Self.autoConfirm { erase(items, bytes: bytes, whole: whole); return }
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = n == 1 ? "Erase “\(items[0].lastPathComponent)”?" : whole ? "Erase the \(n) items in the Trash?" : "Erase these \(n) items?"
        var text = bytes.map { "This gets back \($0.bytesText). " } ?? ""
        text += "You can’t undo this."
        if !drives.isEmpty { text += "\n\nIncludes the Trash on \(drives.map { "“\($0)”" }.joined(separator: ", "))." }
        a.informativeText = text
        a.addButton(withTitle: "Empty Trash").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        let go = { (r: NSApplication.ModalResponse) in if r == .alertFirstButtonReturn { self.erase(items, bytes: bytes, whole: whole) } }
        if let window { a.beginSheetModal(for: window, completionHandler: go) } else { go(a.runModal()) }
    }

    private func erase(_ items: [URL], bytes: Int64?, whole: Bool) {
        running = true
        done = 0
        total = items.count
        post()
        let before = Volumes.freeSpace(at: home) ?? 0
        var lastPost = Date.distantPast
        DispatchQueue.global(qos: .userInitiated).async {
            let failed = TrashCan.erase(items) { k in
                guard Date().timeIntervalSince(lastPost) > 0.1 || k == items.count else { return }
                lastPost = Date()
                DispatchQueue.main.async { self.done = k; self.post() }
            }
            DispatchQueue.main.async {
                self.running = false
                self.lastMeasure = nil
                self.post()
                // APFS frees space a moment later, so the number is what was measured when it's known.
                let freed = bytes ?? max(0, (Volumes.freeSpace(at: self.home) ?? 0) - before)
                if failed.isEmpty {
                    Self.sound?.stop()
                    Self.sound?.play()
                    Haptics.shared.completed()
                    let what = whole ? "Emptied the Trash" : "Erased " + (items.count == 1 ? "“\(items[0].lastPathComponent)”" : "\(items.count) items")
                    ToastCenter.shared.show(what + (freed > 0 ? " — \(freed.bytesText) back" : ""), style: .success, symbol: "trash")
                } else {
                    self.askAdmin(failed.map(\.0), window: NSApp.keyWindow)
                }
            }
        }
    }

    /// What the owner can't erase (installed for everyone, owned by the system): once more as an administrator.
    private func askAdmin(_ left: [URL], window: NSWindow?) {
        guard let script = TrashCan.adminEraseScript(left) else { return }
        let a = NSAlert()
        a.messageText = "\(left.count) item\(left.count == 1 ? "" : "s") in the Trash can only be erased by an administrator"
        a.informativeText = left.prefix(6).map(\.lastPathComponent).joined(separator: ", ") + (left.count > 6 ? "…" : "")
            + "\n\nUsually apps installed for everyone on this Mac. macOS asks for your password; Orbit never sees it."
        a.addButton(withTitle: "Erase as Administrator")
        a.addButton(withTitle: "Leave Them")
        let go = { (r: NSApplication.ModalResponse) in
            guard r == .alertFirstButtonReturn else { return }
            self.running = true
            self.post()
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", script]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
                let still = left.filter { (try? $0.checkResourceIsReachable()) == true || FileManager.default.fileExists(atPath: $0.path) }
                DispatchQueue.main.async {
                    self.running = false
                    self.post()
                    if still.isEmpty {
                        Self.sound?.stop()
                        Self.sound?.play()
                        ToastCenter.shared.show("Emptied the Trash", style: .success, symbol: "trash")
                    } else if still.count < left.count || p.terminationStatus == 0 {
                        // Root was refused too: macOS privacy protection, which only Full Disk Access lifts.
                        ToastCenter.shared.show("\(still.count) item\(still.count == 1 ? " is" : "s are") protected by macOS privacy settings. Turn on Full Disk Access for Orbit, then empty again.",
                                                style: .attention, symbol: "lock.fill", action: ("Open Settings", Volumes.openFullDiskAccess))
                    }
                }
            }
        }
        if let window { a.beginSheetModal(for: window, completionHandler: go) } else { go(a.runModal()) }
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }
    private var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }
}

/// The strip along the top of a pane showing the Trash: what's in it, and Empty.
final class TrashBar: NSView {
    weak var pane: PaneController?
    private let icon = NSImageView()
    private let title = makeLabel("Trash", size: 13, weight: .semibold)
    private let detail = makeLabel("", size: 11.5, color: Theme.current.dimText)
    private lazy var emptyButton: PillButton = {
        let b = PillButton("Empty Trash…", symbol: "trash", prominent: true) { [weak self] in TrashEmptier.shared.confirm(in: self?.window) }
        b.destructive = true
        return b
    }()
    private var measureToken = 0
    private var count = 0
    private var bytes: Int64?
    private var wasRunning = false

    var preferredHeight: CGFloat { Theme.st(44) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.image = NSImage.symbol("trash.fill", 15)?.tinted(Theme.current.dimText)
        icon.imageScaling = .scaleNone
        detail.lineBreakMode = .byTruncatingTail
        [icon, title, detail, emptyButton].forEach(addSubview)
        NotificationCenter.default.addObserver(self, selector: #selector(emptierChanged), name: TrashEmptier.changed, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    override var isFlipped: Bool { true }

    private var measured: [URL] = []

    /// Counts what's in this Trash folder, and measures it in the background only when what's in it changed.
    func refresh(folder: URL) {
        guard !TrashEmptier.shared.running else { return }
        measureToken += 1
        let token = measureToken
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let items = (try? TrashCan.items(in: [folder])) ?? []
            DispatchQueue.main.async {
                guard let self, token == self.measureToken else { return }
                self.count = items.count
                if items != self.measured { self.bytes = nil }
                self.show()
                guard !items.isEmpty, self.bytes == nil else { return }
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    // A newer refresh changes the token; reading it here without a lock only risks one extra file.
                    let b = TrashCan.bytes(items) { self?.measureToken != token }
                    guard let self else { return }
                    DispatchQueue.main.async {
                        guard token == self.measureToken else { return }
                        self.bytes = b
                        self.measured = items
                        if folder.path == NSHomeDirectory() + "/.Trash" { TrashEmptier.shared.lastMeasure = (items.count, b) }
                        self.show()
                    }
                }
            }
        }
    }

    private func show() {
        let e = TrashEmptier.shared
        if e.running {
            detail.stringValue = "Erasing… \(e.done) of \(e.total)"
            emptyButton.isEnabled = false
            needsLayout = true
            return
        }
        var parts: [String] = []
        if count == 0 { parts.append("Empty") } else {
            parts.append("\(count) item\(count == 1 ? "" : "s")" + (bytes.map { " · \($0.bytesText)" } ?? " · measuring…"))
        }
        if Self.erasesOldItems { parts.append("items are erased after 30 days") }
        detail.stringValue = parts.joined(separator: " · ")
        emptyButton.isEnabled = count > 0
        needsLayout = true
    }

    /// Finder's “Remove items from the Trash after 30 days”.
    static var erasesOldItems: Bool {
        (CFPreferencesCopyAppValue("FXRemoveOldTrashItems" as CFString, "com.apple.finder" as CFString) as? Bool) ?? false
    }

    @objc private func emptierChanged() {
        let running = TrashEmptier.shared.running
        if wasRunning, !running { pane?.reload() }
        wasRunning = running
        show()
    }

    override func layout() {
        super.layout()
        let h = bounds.height, pad = Theme.s(12)
        let bw = emptyButton.preferredWidth
        emptyButton.frame = NSRect(x: bounds.width - pad - bw, y: (h - Theme.s(26)) / 2, width: bw, height: Theme.s(26))
        icon.frame = NSRect(x: pad, y: (h - 20) / 2, width: 20, height: 20)
        let tw = title.intrinsicContentSize.width
        title.frame = NSRect(x: pad + 26, y: (h - 17) / 2, width: tw, height: 17)
        detail.frame = NSRect(x: title.frame.maxX + 8, y: (h - 16) / 2 + 1, width: max(0, emptyButton.frame.minX - title.frame.maxX - 16), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.current.border.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

extension PaneController {
    /// The Trash strip shows in the Trash folders themselves.
    func updateTrashBar() {
        let show = currentURL.isFileURL && !isSearching && loadError == nil && TrashCan.isTrash(currentURL.path)
        if show {
            let bar = view.trashBar ?? {
                let b = TrashBar()
                b.pane = self
                view.addSubview(b)
                view.trashBar = b
                view.needsLayout = true
                return b
            }()
            bar.refresh(folder: currentURL)
        } else if let b = view.trashBar {
            b.removeFromSuperview()
            view.trashBar = nil
            view.needsLayout = true
        }
    }
}
