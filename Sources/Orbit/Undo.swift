import AppKit
import OrbitCore

/// App-wide Undo for file operations: the last 100 actions, across windows and panes.
final class UndoHistory {
    static let shared = UndoHistory()

    enum Action {
        /// Copied or moved; pairs of (where it came from, where it went).
        case transfer(TransferOp, [(URL, URL)])
        case rename(from: URL, to: URL)
        case trash([(original: URL, trashed: URL)])
        /// New folder, new file, duplicate, link, compress: undo moves them to the Trash.
        case created(name: String, urls: [URL])
        /// New Folder with Selection: the folder, and each item's (old, new) place.
        case grouped(folder: URL, moved: [(URL, URL)])

        var name: String {
            switch self {
            case .transfer(let op, _): op == .copy ? "Copy" : "Move"
            case .rename: "Rename"
            case .trash: "Move to Trash"
            case .created(let n, _): n
            case .grouped: "New Folder with Selection"
            }
        }
    }

    private(set) var undoStack: [Action] = []
    private(set) var redoStack: [Action] = []
    private let limit = 100
    private var busy = false

    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }

    func record(_ a: Action) {
        undoStack.append(a)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }

    func recordTransfer(_ op: TransferOp, _ placed: [(source: URL, dest: URL)], job: Job?) {
        guard placed.allSatisfy({ $0.source.isFileURL && $0.dest.isFileURL }) else { return }
        record(.transfer(op, placed.map { ($0.source, $0.dest) }))
    }

    func clear() { undoStack.removeAll(); redoStack.removeAll() }

    func undo() {
        guard !busy, let a = undoStack.popLast() else { NSSound.beep(); return }
        // Some items may have been moved, renamed or deleted since: offer to undo the rest.
        let (ok, problems) = Self.check(a, reverse: true)
        let back = { (done: Action?) in
            guard let done else { self.undoStack.append(a); return }
            if case .created = done { return }   // what was made can be taken back, not made again
            self.redoStack.append(done)
        }
        guard !problems.isEmpty else {
            perform(a, reverse: true, done: back)
            return
        }
        guard let ok else {
            undoStack.append(a)
            Haptics.shared.alert()
            ToastCenter.shared.show("Can't undo \(a.name): \(problems.first!.1)", style: .attention)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Only part of “\(a.name)” can be undone"
        alert.informativeText = "\(problems.count) item\(problems.count == 1 ? "" : "s") changed since:\n"
            + problems.prefix(8).map { "• \($0.0.lastPathComponent) — \($0.1)" }.joined(separator: "\n")
            + (problems.count > 8 ? "\n…and \(problems.count - 8) more" : "")
        alert.addButton(withTitle: "Undo the Other \(ok.itemCount)")
        alert.addButton(withTitle: "Cancel")
        let run = { (r: NSApplication.ModalResponse) in
            guard r == .alertFirstButtonReturn else { self.undoStack.append(a); return }
            self.perform(ok, reverse: true, done: back)
        }
        if let w = NSApp.keyWindow { alert.beginSheetModal(for: w, completionHandler: run) } else { run(alert.runModal()) }
    }

    /// Splits an action into the part that can still be undone (or redone) and the items that can't, with why.
    static func check(_ a: Action, reverse: Bool) -> (ok: Action?, problems: [(URL, String)]) {
        let fm = FileManager.default
        func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
        var bad: [(URL, String)] = []
        switch a {
        case .transfer(let op, let pairs):
            let good = pairs.filter { s, d in
                let (from, to) = reverse ? (d, s) : (s, d)
                if !exists(from) { bad.append((from, op == .copy && reverse ? "the copy is gone" : "it's no longer there")); return false }
                if op == .move || !reverse, exists(to) { bad.append((to, "something else is there now")); return false }
                return true
            }
            return (good.isEmpty ? nil : .transfer(op, good), bad)
        case .trash(let pairs) where reverse:
            let good = pairs.filter { p in
                if !exists(p.trashed) { bad.append((p.original, "it was deleted from the Trash")); return false }
                if exists(p.original) { bad.append((p.original, "something else is there now")); return false }
                return true
            }
            return (good.isEmpty ? nil : .trash(good), bad)
        case .created(let name, let urls) where reverse:
            let good = urls.filter { u in if !exists(u) { bad.append((u, "it's no longer there")); return false }; return true }
            return (good.isEmpty ? nil : .created(name: name, urls: good), bad)
        default:
            return (a, [])
        }
    }

    func redo() {
        guard !busy, let a = redoStack.popLast() else { NSSound.beep(); return }
        perform(a, reverse: false) { done in
            if let done { self.undoStack.append(done) } else { self.redoStack.append(a) }
        }
    }

    /// Runs off the main thread (moves can be big), then reloads the panes and selects what came back.
    /// `done` gets the action as it now stands (a redone trash has new places in the Trash), or nil if it failed.
    private func perform(_ a: Action, reverse: Bool, done: @escaping (Action?) -> Void) {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            var result: Result<(urls: [URL], action: Action), Error>
            do { result = .success(try Self.apply(a, reverse: reverse)) } catch { result = .failure(error) }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let (urls, now)):
                    done(now)
                    ToastCenter.shared.show("\(reverse ? "Undid" : "Redid") \(a.name)", symbol: reverse ? "arrow.uturn.backward.circle.fill" : "arrow.uturn.forward.circle.fill")
                    Self.revealInActivePane(urls)
                case .failure(let e):
                    done(nil)
                    Haptics.shared.alert()
                    ToastCenter.shared.show("Couldn't \(reverse ? "undo" : "redo") \(a.name): \(e.localizedDescription)", style: .attention)
                }
            }
        }
    }

    static func apply(_ a: Action, reverse: Bool) throws -> (urls: [URL], action: Action) {
        if case .trash(let pairs) = a, !reverse {
            // Trashing again puts the items somewhere new in the Trash: remember where, for the next undo.
            var again: [(original: URL, trashed: URL)] = []
            for p in pairs {
                var out: NSURL?
                try FileManager.default.trashItem(at: p.original, resultingItemURL: &out)
                again.append((p.original, (out as URL?) ?? p.trashed))
            }
            return ([], .trash(again))
        }
        return (try applySimple(a, reverse: reverse), a)
    }

    private static func applySimple(_ a: Action, reverse: Bool) throws -> [URL] {
        let fm = FileManager.default
        switch a {
        case .transfer(let op, let pairs):
            if op == .copy {
                if reverse { for (_, d) in pairs { try fm.trashItem(at: d, resultingItemURL: nil) }; return pairs.map(\.0) }
                for (s, d) in pairs { try fm.copyItem(at: s, to: d) }
                return pairs.map(\.1)
            }
            for (s, d) in pairs {
                let (from, to) = reverse ? (d, s) : (s, d)
                if fm.fileExists(atPath: to.path) { throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: to.path]) }
                try fm.moveItem(at: from, to: to)
            }
            return pairs.map { reverse ? $0.0 : $0.1 }
        case .rename(let from, let to):
            let (a, b) = reverse ? (to, from) : (from, to)
            if fm.fileExists(atPath: b.path), a.path.lowercased() != b.path.lowercased() { throw CocoaError(.fileWriteFileExists) }
            try fm.moveItem(at: a, to: b)
            return [b]
        case .trash(let pairs):
            if reverse {
                for p in pairs { try fm.moveItem(at: p.trashed, to: p.original) }
                return pairs.map(\.original)
            }
            for p in pairs { try fm.trashItem(at: p.original, resultingItemURL: nil) }
            return []
        case .created(_, let urls):
            if reverse { for u in urls { try fm.trashItem(at: u, resultingItemURL: nil) }; return [] }
            throw CocoaError(.featureUnsupported)
        case .grouped(let folder, let moved):
            if reverse {
                for (old, new) in moved { try fm.moveItem(at: new, to: old) }
                rmdir(folder.path)   // only when nothing else was put in it since
                return moved.map(\.0)
            }
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            for (old, new) in moved { try fm.moveItem(at: old, to: new) }
            return [folder]
        }
    }

    private static func revealInActivePane(_ urls: [URL]) {
        guard let w = NSApp.keyWindow?.delegate as? BrowserWindowController else { return }
        let pane = w.activePane
        let here = urls.filter { $0.deletingLastPathComponent().standardizedFileURL.path == pane.currentURL.path }
        pane.reload(select: here.isEmpty ? nil : here, scrollToSelection: true)
    }
}

/// Browser windows send Undo and Redo to the file history, except while text is being typed.
final class OrbitWindow: NSWindow {
    private var typing: Bool { firstResponder is NSText }
    private var swipeConsumed = false

    /// Mouse side buttons (MX Master's Back / Forward send buttons 4 and 5) and swipes go back and forward.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .otherMouseDown, let c = delegate as? BrowserWindowController {
            switch event.buttonNumber {
            case 3: c.goBack(nil); return
            case 4: c.goForward(nil); return
            default: break
            }
        }
        if event.type == .otherMouseUp, event.buttonNumber == 3 || event.buttonNumber == 4 { return }
        super.sendEvent(event)
    }

    override func swipe(with event: NSEvent) {
        guard let c = delegate as? BrowserWindowController else { super.swipe(with: event); return }
        if event.deltaX > 0 { c.goBack(nil) } else if event.deltaX < 0 { c.goForward(nil) } else { super.swipe(with: event) }
    }

    @objc func undo(_ sender: Any?) {
        if typing { undoManager?.undo(); return }
        UndoHistory.shared.undo()
    }

    @objc func redo(_ sender: Any?) {
        if typing { undoManager?.redo(); return }
        UndoHistory.shared.redo()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) {
            let name = typing ? undoManager?.undoActionName : UndoHistory.shared.undoName
            let can = typing ? (undoManager?.canUndo ?? false) : UndoHistory.shared.undoName != nil
            (item as? NSMenuItem)?.title = can ? "Undo \(name ?? "")".trimmingCharacters(in: .whitespaces) : "Undo"
            return can
        }
        if item.action == #selector(redo(_:)) {
            let name = typing ? undoManager?.redoActionName : UndoHistory.shared.redoName
            let can = typing ? (undoManager?.canRedo ?? false) : UndoHistory.shared.redoName != nil
            (item as? NSMenuItem)?.title = can ? "Redo \(name ?? "")".trimmingCharacters(in: .whitespaces) : "Redo"
            return can
        }
        return super.validateUserInterfaceItem(item)
    }
}

extension UndoHistory.Action {
    var itemCount: Int {
        switch self {
        case .transfer(_, let p): p.count
        case .trash(let p): p.count
        case .created(_, let u): u.count
        case .grouped(_, let m): m.count
        case .rename: 1
        }
    }
}
