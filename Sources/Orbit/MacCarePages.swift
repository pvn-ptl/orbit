import AppKit
import OrbitCore

// Mac Care's tools that end in a list to tick: Clean, Apps, Project Junk, Installers and Optimize. Each scans, shows what
// it found with a sensible selection already made, says what will happen, asks, and then works here in the window.

enum CareColor {
    static let green = NSColor(srgbRed: 0.30, green: 0.85, blue: 0.50, alpha: 1)
    static let orange = NSColor(srgbRed: 1.0, green: 0.66, blue: 0.25, alpha: 1)
    static var red: NSColor { Theme.current.destructive }
    static var blue: NSColor { Theme.current.accent }
    static var purple: NSColor { Theme.current.accent2 }
    static var gray: NSColor { Theme.current.foreground.withAlphaComponent(0.62) }

    static func of(_ s: CleanSafety) -> NSColor {
        switch s {
        case .safe: green
        case .rebuilds: blue
        case .permanent: orange
        }
    }
}

// MARK: Running Mole where it may need an administrator

/// `mo` in a pseudo-terminal, so it can ask for an administrator the way it does in Terminal: macOS shows Touch ID, and a
/// password prompt is answered from a field in this window (handed to sudo, never kept). Mole's own questions are answered
/// as `answers` say, each once, in order, after it has asked.
final class MoleSession {
    struct Answer {
        var when: String
        var send: String
    }
    private let args: [String]
    private var answers: [Answer]
    private let stdin = Pipe()
    private var process: Process?
    private var mark = 0
    private var prompts = 0
    /// What's been cleaned so far, up to the last finished line: bytes of raw output, its clean text, and the prompts in it.
    private var cleanBytes = 0
    private var cleanText = ""
    private var cleanPrompts = 0
    private var asking = false
    private weak var window: NSWindow?
    private let reason: String
    var onOutput: ((String) -> Void)?
    var onDone: ((Int32, String) -> Void)?

    init(_ args: [String], answers: [Answer] = [], window: NSWindow?, reason: String) {
        self.args = args
        self.answers = answers
        self.window = window
        self.reason = reason
    }

    func start() {
        guard let exe = MoleCLI.executable else { onDone?(-1, "Mole isn't installed. Install it with: brew install mole"); return }
        process = Shell.run("/usr/bin/script", ["-q", "/dev/null", exe] + args, stdin: stdin, stream: { [weak self] all in self?.saw(all) }) { [weak self] code, out in
            guard let self else { return }
            try? self.stdin.fileHandleForWriting.close()
            self.process = nil
            self.onDone?(code, MoleOutput.plain(out))
        }
    }

    func stop() { process?.terminate() }

    private func send(_ s: String) {
        let h = stdin.fileHandleForWriting
        DispatchQueue.global(qos: .userInitiated).async { try? h.write(contentsOf: Data(s.utf8)) }
    }

    private func saw(_ raw: String) {
        // Output only grows: finished lines are cleaned once, and only the line still being written is cleaned again.
        let u = raw.utf8
        let start = u.index(u.startIndex, offsetBy: min(cleanBytes, u.count))
        if let nl = u[start...].lastIndex(where: { $0 == 10 || $0 == 13 }) {
            let end = u.index(after: nl)
            let done = MoleOutput.plain(String(raw[start..<end]))
            cleanText += done
            cleanPrompts += done.components(separatedBy: "Password:").count - 1
            cleanBytes = u.distance(from: u.startIndex, to: end)
        }
        let tail = MoleOutput.plain(String(raw[u.index(u.startIndex, offsetBy: min(cleanBytes, u.count))...]))
        let text = cleanText + tail
        onOutput?(text)
        if let a = answers.first {
            let fresh = text.utf8.count > mark ? String(decoding: text.utf8.dropFirst(mark), as: UTF8.self) : ""
            if fresh.contains(a.when) {
                answers.removeFirst()
                mark = text.utf8.count
                send(a.send)
            }
        }
        // sudo's own prompt, shown once its echo is off.
        let n = cleanPrompts + tail.components(separatedBy: "Password:").count - 1
        if n > prompts, !asking {
            let retry = prompts > 0
            prompts = n
            asking = true
            PasswordSheet.ask(window, reason: reason, retry: retry) { [weak self] pw in
                guard let self else { return }
                self.asking = false
                // Control-D: no password, so sudo gives up and Mole skips what needed it.
                self.send(pw.map { $0 + "\n" } ?? "\u{04}")
            }
        }
    }
}

enum PasswordSheet {
    static func ask(_ window: NSWindow?, reason: String, retry: Bool, done: @escaping (String?) -> Void) {
        let a = NSAlert()
        a.messageText = retry ? "That password didn’t work. Try again?" : "Mole needs an administrator"
        a.informativeText = "Enter your Mac login password \(reason)\n\nOrbit hands it to macOS (sudo) for this run only and doesn’t keep it. Skip leaves out just the steps that need it."
        let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        f.placeholderString = "Password"
        a.accessoryView = f
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Skip")
        a.window.initialFirstResponder = f
        let finish: (NSApplication.ModalResponse) -> Void = { r in
            let pw = f.stringValue
            f.stringValue = ""
            done(r == .alertFirstButtonReturn && !pw.isEmpty ? pw : nil)
        }
        if let window { a.beginSheetModal(for: window, completionHandler: finish) } else { finish(a.runModal()) }
    }
}

// MARK: Clean

final class CleanPage: CarePage {
    private let status = makeLabel(size: 12.5, color: Theme.current.dimText)
    private let banner = CareBanner()
    private let presets = CareChips()
    private let list = CheckList()
    private let log = LogView()
    private let bar = CareActionBar()
    private lazy var scanButton = PillButton("Scan Again", symbol: "arrow.clockwise") { [weak self] in self?.scan() }
    private lazy var backButton = PillButton("Back to List", symbol: "list.bullet") { [weak self] in self?.showList() }
    private lazy var protectButton = PillButton("Protected Paths…", symbol: "lock.shield") { [weak self] in self?.editProtected() }
    private lazy var cleanButton = PillButton("Clean…", symbol: "trash", prominent: true) { [weak self] in self?.confirmClean() }
    private var preview: MoleCleanPreview?
    private var process: Process?
    private var scanning = false
    private var cleaning = false
    /// What you unticked, kept across scans: single paths, and whole groups.
    private var keep: Set<String> = []
    private var keepGroups: Set<String> = ["Trash"]
    private var groupBytes: [String: Int64] = [:]
    private var protectedSheet: ProtectedPathsSheet?

    init() {
        super.init(title: "Clean", blurb: "Caches, logs and leftovers in ten kinds, safest first. Untick anything you want to keep — nothing is deleted until you press Clean.", body: .comet)
        status.lineBreakMode = .byTruncatingTail
        presets.chips = [.init(id: "recommended", title: "Recommended", help: "Everything except the Trash"),
                         .init(id: "all", title: "Everything", help: "Everything Mole found, the Trash too"),
                         .init(id: "safe", title: "Safe only", help: "Only temporary files apps recreate on their own"),
                         .init(id: "none", title: "None")]
        presets.selected = "recommended"
        presets.onSelect = { [weak self] id in self?.applyPreset(id) }
        list.emptyText = "Scanning for caches, logs and leftovers…"
        list.onChange = { [weak self] in
            self?.presets.selected = ""
            self?.noteTicks()
            self?.updateBar()
            self?.updateBanner()
        }
        list.menuFor = { [weak self] g, r in self?.menu(g, r) }
        list.onOpen = { [weak self] g, r in
            if let id = self?.list.groups[g].rows[r].id { AppDelegate.shared?.reveal([URL(fileURLWithPath: id)]) }
        }
        log.isHidden = true
        banner.isHidden = true
        backButton.isHidden = true
        bar.buttons = [protectButton, cleanButton]
        [status, presets, banner, list, log, bar, scanButton, backButton].forEach(addSubview)
        updateBar()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func appear() { if preview == nil && !scanning && !cleaning && MoleCLI.installed { scan() } }

    override func prefetch() {
        guard let last = MoleCLI.Memory.get(["clean", "--dry-run"]) else { return }
        let p = MoleCleanPreview.parse(last.out)
        railDetail = "\((p.totalBytes ?? p.sections.reduce(0) { $0 + $1.bytes }).bytesText) · \(MoleCLI.ago(last.at))"
    }

    private func readList(_ p: MoleCleanPreview) -> MoleCleanList? {
        (try? String(contentsOfFile: p.listFile ?? MoleCleanList.defaultFile, encoding: .utf8)).map(MoleCleanList.parse)
    }

    private func scan() {
        guard !cleaning else { return }
        process?.terminate()
        scanning = true
        working = true
        showList()
        banner.isHidden = true
        status.stringValue = "Scanning…"
        var lastScan = ""
        if let last = MoleCLI.Memory.get(["clean", "--dry-run"]) {
            let p = MoleCleanPreview.parse(last.out)
            show(p, files: readList(p))
            lastScan = "Last scan \(MoleCLI.ago(last.at)) · "
            status.stringValue = lastScan + "scanning again…"
        }
        updateBar()
        process = MoleCLI.fetch(["clean", "--dry-run"], stream: { [weak self] all in
            guard let self else { return }
            let p = MoleCleanPreview.parse(all)
            if lastScan.isEmpty { self.show(p, files: nil) }
            self.status.stringValue = lastScan + "Scanning… \(p.sections.last?.name ?? "")"
        }, done: { [weak self] code, out in
            guard let self else { return }
            self.process = nil
            self.scanning = false
            self.working = false
            let p = MoleCleanPreview.parse(out)
            self.preview = p
            self.show(p, files: self.readList(p))
            let total = p.totalBytes ?? p.sections.reduce(0) { $0 + $1.bytes }
            self.status.stringValue = code == 0 ? "Found \(total.bytesText) in \(p.itemCount ?? 0) items · just now" + (p.notes.first(where: { $0.contains("sudo") }).map { _ in " · system-wide caches need an administrator and aren’t included" } ?? "")
                                                : "Mole stopped: \(MoleOutput.plain(out).suffix(160))"
            self.railDetail = code == 0 ? "\(total.bytesText) to clean" : nil
            self.updateBar()
        })
    }

    private static func symbol(_ section: String) -> String {
        let s = section.lowercased()
        if s == "trash" { return "trash.fill" }
        if s.contains("browser") { return "globe" }
        if s.contains("developer") { return "hammer.fill" }
        if s.contains("essentials") { return "person.fill" }
        if s.contains("cloud") { return "icloud.fill" }
        if s.contains("app caches") { return "square.stack.3d.up.fill" }
        if s.contains("support") { return "folder.fill" }
        if s.contains("apps") { return "app.badge" }
        return "folder"
    }

    private static func summary(_ items: [MoleCleanPreview.Item], files: Int, safety: CleanSafety) -> String {
        if safety == .permanent { return "Emptying the Trash can’t be undone · \(files) item\(files == 1 ? "" : "s")" }
        let sized = items.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        var parts = sized.prefix(3).map { i in i.reviewOnly ? "\(i.name) (look only)" : i.bytes.map { "\(i.name) \($0.bytesText)" } ?? i.name }
        if sized.count > 3 { parts.append("+\(sized.count - 3) more") }
        return parts.isEmpty ? "\(files) items" : parts.joined(separator: " · ")
    }

    private func show(_ p: MoleCleanPreview, files: MoleCleanList?) {
        let home = NSHomeDirectory()
        var entries: [String: [MoleCleanList.Entry]] = [:]
        for s in files?.sections ?? [] { entries[s.name, default: []] += s.entries }
        struct G { var name: String; var items: [MoleCleanPreview.Item]; var files: [MoleCleanList.Entry] }
        var gs: [G] = []
        var trash = G(name: "Trash", items: [], files: [])
        let inTrash = { (e: MoleCleanList.Entry) in e.path.hasPrefix(home + "/.Trash/") }
        for s in p.sections {
            var f = entries.removeValue(forKey: s.name) ?? []
            trash.files += f.filter(inTrash)
            f.removeAll(where: inTrash)
            var items = s.items
            if let i = items.firstIndex(where: { $0.name == "Trash" }) { trash.items.append(items.remove(at: i)) }
            if !items.isEmpty || !f.isEmpty { gs.append(G(name: s.name, items: items, files: f)) }
        }
        if !trash.items.isEmpty || !trash.files.isEmpty { gs.append(trash) }
        let expanded = Dictionary(list.groups.map { ($0.id, $0.expanded) }, uniquingKeysWith: { a, _ in a })
        groupBytes = [:]
        var groups = gs.map { g -> CheckList.Group in
            let sf = CleanSafety.of(section: g.name)
            let total = max(g.items.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }, g.files.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) })
            groupBytes[g.name] = total
            let kept = keepGroups.contains(g.name)
            let rows = g.files.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }.map { e in
                CheckList.Row(id: e.path, title: (e.path as NSString).lastPathComponent, subtitle: tildePath((e.path as NSString).deletingLastPathComponent),
                              trailing: e.bytes.map(\.bytesText) ?? "", iconPath: e.path, checked: !kept && !keep.contains(e.path), bytes: e.bytes ?? 0)
            }
            // Without Mole's file list a kind can't be kept item by item, so it's removed as a whole or not offered.
            let lookOnly = rows.isEmpty && !g.items.isEmpty && g.items.allSatisfy(\.reviewOnly)
            return CheckList.Group(id: g.name, title: g.name, subtitle: Self.summary(g.items, files: max(g.files.count, g.items.count), safety: sf),
                                   trailing: total > 0 ? total.bytesText : "",
                                   badge: lookOnly ? .init(text: "Look only", color: CareColor.gray) : .init(text: sf.label, color: CareColor.of(sf)), symbol: Self.symbol(g.name),
                                   rows: rows, expanded: expanded[g.name] ?? false, checked: rows.isEmpty || !kept, checkable: !rows.isEmpty)
        }
        groups.sort { a, b in
            let sa = CleanSafety.of(section: a.id), sb = CleanSafety.of(section: b.id)
            return sa != sb ? sa < sb : (groupBytes[a.id] ?? 0) > (groupBytes[b.id] ?? 0)
        }
        list.groups = groups
        list.emptyText = scanning ? "Scanning for caches, logs and leftovers…" : "Nothing to clean — your Mac is tidy."
        updateBar()
        updateBanner()
    }

    /// Remembers what's unticked, so a fresh scan keeps your choices.
    private func noteTicks() {
        for (gi, g) in list.groups.enumerated() where g.checkable {
            for r in g.rows { if r.checked { keep.remove(r.id) } else { keep.insert(r.id) } }
            if list.state(gi) == .off { keepGroups.insert(g.id) } else { keepGroups.remove(g.id) }
        }
    }

    private func applyPreset(_ id: String) {
        list.tick { g, _ in
            switch id {
            case "all": return true
            case "none": return false
            case "safe": return CleanSafety.of(section: g.id) == .safe
            default: return CleanSafety.of(section: g.id) != .permanent
            }
        }
        noteTicks()
        updateBar()
        updateBanner()
    }

    private func totals() -> (remove: Int64, items: Int, keepBytes: Int64, keepCount: Int) {
        var t: (remove: Int64, items: Int, keepBytes: Int64, keepCount: Int) = (0, 0, 0, 0)
        for g in list.groups {
            if g.rows.isEmpty {
                if g.checked { t.remove += groupBytes[g.id] ?? 0; t.items += 1 }
            } else {
                for r in g.rows { if r.checked { t.remove += r.bytes; t.items += 1 } else { t.keepBytes += r.bytes; t.keepCount += 1 } }
            }
        }
        return t
    }

    private var trashIndex: Int? { list.groups.firstIndex { $0.id == "Trash" } }

    private func updateBar() {
        guard !cleaning else { return }
        let t = totals()
        if list.groups.isEmpty {
            bar.set(scanning ? "Scanning…" : "Nothing to clean", "")
        } else {
            let trashKept = trashIndex.map { list.state($0) == .off } ?? false
            var kept: [String] = []
            if t.keepCount > 0 { kept.append("Keeping \(t.keepCount) item\(t.keepCount == 1 ? "" : "s") (\(t.keepBytes.bytesText))") }
            if trashKept { kept.append("the Trash is left alone") }
            bar.set(t.items > 0 ? "Remove \(t.remove.bytesText) · \(t.items) item\(t.items == 1 ? "" : "s")" : "Nothing ticked",
                    kept.isEmpty ? "Everything found will be removed" : kept.joined(separator: " · "))
        }
        cleanButton.title = t.remove > 0 ? "Clean \(t.remove.bytesText)…" : "Clean…"
        cleanButton.isEnabled = !scanning && preview != nil && t.items > 0
        protectButton.isEnabled = !cleaning
        bar.needsLayout = true
        needsLayout = true
    }

    private func updateBanner() {
        guard !cleaning else { return }
        if let ti = trashIndex, list.state(ti) == .off, let b = groupBytes["Trash"], b > 0 {
            banner.set("Your Trash holds \(b.bytesText). It’s left alone unless you tick it.", style: .info, symbol: "trash", action: ("Include Trash", { [weak self] in
                guard let self, let ti = self.trashIndex else { return }
                self.list.tick { g, _ in g.id == "Trash" ? true : nil }
                _ = ti
                self.presets.selected = ""
                self.noteTicks()
                self.updateBar()
                self.updateBanner()
            }))
        } else if let big = list.groups.flatMap(\.rows).max(by: { $0.bytes < $1.bytes }), big.bytes > 1_000_000_000 {
            banner.set("Biggest single item: \(big.title) in \(big.subtitle), \(big.bytes.bytesText).", style: .info, symbol: "chart.bar.fill", action: ("Show", { [weak self] in
                self?.list.selectRow(id: big.id)
            }))
        } else {
            banner.set("")
        }
        needsLayout = true
    }

    private func menu(_ g: Int, _ r: Int?) -> NSMenu? {
        let m = NSMenu()
        if let r {
            let row = list.groups[g].rows[r]
            m.addItem(ClosureMenuItem(title: row.checked ? "Keep This Time" : "Remove This Time") { [weak self] in
                guard let self else { return }
                self.list.tick { _, x in x?.id == row.id ? !row.checked : nil }
                self.presets.selected = ""
                self.noteTicks(); self.updateBar(); self.updateBanner()
            })
            m.addItem(ClosureMenuItem(title: "Always Protect") { [weak self] in self?.protect([row.id]) })
            m.addItem(.separator())
            m.addItem(ClosureMenuItem(title: "Show in Orbit") { AppDelegate.shared?.reveal([URL(fileURLWithPath: row.id)]) })
            m.addItem(ClosureMenuItem(title: "Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.id, forType: .string)
            })
        } else {
            let id = list.groups[g].id
            m.addItem(ClosureMenuItem(title: "Tick All in \(id)") { [weak self] in self?.tickGroup(id, true) })
            m.addItem(ClosureMenuItem(title: "Untick All in \(id)") { [weak self] in self?.tickGroup(id, false) })
        }
        return m
    }

    private func tickGroup(_ id: String, _ on: Bool) {
        list.tick { g, _ in g.id == id ? on : nil }
        presets.selected = ""
        noteTicks(); updateBar(); updateBanner()
    }

    private func protect(_ paths: [String]) {
        let sheet = ProtectedPathsSheet()
        if let e = sheet.add(paths) { banner.set(e, style: .attention, symbol: "exclamationmark.triangle.fill"); return }
        list.tick { _, r in r.map { paths.contains($0.id) } == true ? false : nil }
        noteTicks(); updateBar()
        banner.set("Protected — Mole won’t clean \(paths.count == 1 ? tildePath(paths[0]) : "\(paths.count) paths") again.", style: .good, symbol: "lock.shield.fill",
                   action: ("Protected Paths…", { [weak self] in self?.editProtected() }))
        needsLayout = true
    }

    private func editProtected() {
        guard let w = window, !cleaning else { return }
        let s = ProtectedPathsSheet()
        protectedSheet = s
        s.onClose = { [weak self] in self?.protectedSheet = nil }
        s.present(on: w)
    }

    private func confirmClean() {
        guard !scanning, !cleaning, preview != nil else { return }
        let t = totals()
        guard t.items > 0 else { return }
        let trashOn = trashIndex.map { list.state($0) != .off } ?? false
        var lines: [String] = []
        for (gi, g) in list.groups.enumerated() where list.state(gi) != .off {
            let b = g.rows.isEmpty ? (groupBytes[g.id] ?? 0) : g.rows.filter(\.checked).reduce(Int64(0)) { $0 + $1.bytes }
            let n = g.rows.filter(\.checked).count
            lines.append("\(g.title) — \(b.bytesText)" + (g.rows.isEmpty ? "" : ", \(n) item\(n == 1 ? "" : "s")"))
        }
        if t.keepCount > 0 { lines.append("Kept: \(t.keepCount) item\(t.keepCount == 1 ? "" : "s"), \(t.keepBytes.bytesText)") }
        CareSheet.confirm(window, title: "Clean \(t.remove.bytesText)?",
                          text: "Mole permanently deletes the ticked items. Apps rebuild their caches when they need them; quit busy apps first for the best result."
                              + (trashOn ? " The Trash is emptied too, which can’t be undone." : ""),
                          lines: lines, button: "Clean") { [weak self] in self?.clean() }
    }

    private func clean() {
        let home = NSHomeDirectory()
        let keepPaths = list.uncheckedRows.map(\.id)
        let keepTrash = trashIndex.map { list.state($0) == .off } ?? false
        let lines = MoleKeepList.lines(keeping: keepPaths, keepWholeTrash: keepTrash, home: home)
        var lease: MoleLease?
        if !lines.isEmpty {
            // Mole leaves whatever its keep list names, so the unticked items go on it for this one clean.
            let original = try? String(contentsOf: MoleKeepList.file, encoding: .utf8)
            var defaults = MoleKeepList.defaults(fromBaseScript: MoleCLI.script("lib/core/base.sh") ?? "", home: home)
            if original == nil, defaults.isEmpty { defaults = preview?.keeping ?? [] }
            guard original != nil || !defaults.isEmpty, let l = MoleLease(MoleKeepList.file, text: MoleKeepList.merged(
                original: original, defaults: defaults, adding: lines, note: "Kept by Orbit for one clean; put back when it ends")) else {
                banner.set("Orbit couldn’t set aside the items you unticked, so nothing was cleaned.", style: .attention, symbol: "exclamationmark.triangle.fill")
                needsLayout = true
                return
            }
            lease = l
        }
        cleaning = true
        working = true
        presets.isHidden = true
        list.isHidden = true
        log.isHidden = false
        log.set("")
        banner.set("")
        cleanButton.isEnabled = false
        protectButton.isEnabled = false
        scanButton.isEnabled = false
        bar.set("Cleaning…", lines.isEmpty ? "Mole is removing everything found" : "Keeping \(keepPaths.count) item\(keepPaths.count == 1 ? "" : "s") you unticked")
        needsLayout = true
        let before = MoleCLI.freeSpace()
        process = MoleCLI.run(["clean"], stream: { [weak self] all in
            guard let self else { return }
            let plain = MoleOutput.plain(all)
            self.log.set(plain)
            if let sec = plain.components(separatedBy: "\n").last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("➤ ") }) {
                self.status.stringValue = "Cleaning " + sec.trimmingCharacters(in: .whitespaces).dropFirst(2) + "…"
            }
        }, done: { [weak self] code, out in
            lease?.giveBack()
            guard let self else { return }
            self.process = nil
            self.cleaning = false
            self.working = false
            self.log.set(MoleOutput.plain(out))
            let freed = max(0, MoleCLI.freeSpace() - before)
            self.scanButton.isEnabled = true
            self.backButton.isHidden = true
            if code == 0 {
                Haptics.shared.completed()
                self.status.stringValue = "Cleaned just now"
                self.banner.set("Done — about \(freed.bytesText) freed.", style: .good, symbol: "checkmark.circle.fill", action: ("Scan Again", { [weak self] in self?.scan() }))
                self.railDetail = "Freed \(freed.bytesText)"
                MoleCLI.Memory.forget(["clean", "--dry-run"])
                self.preview = nil
                self.list.groups = []
                self.bar.set("Cleaned", "Scan again to see what’s left")
            } else {
                self.status.stringValue = "Mole stopped with an error"
                self.banner.set("Mole stopped before it finished — the log shows where.", style: .attention, symbol: "exclamationmark.triangle.fill",
                                action: ("Scan Again", { [weak self] in self?.scan() }))
                self.bar.set("Stopped", "")
            }
            self.protectButton.isEnabled = true
            self.cleanButton.isEnabled = false
            self.needsLayout = true
        })
    }

    private func showList() {
        guard !cleaning else { return }
        log.isHidden = true
        list.isHidden = false
        presets.isHidden = false
        backButton.isHidden = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layoutButtons([backButton, scanButton])
        let b = bodyAboveBar
        status.frame = NSRect(x: b.minX, y: b.minY, width: b.width, height: 18)
        var y = b.minY + 26
        if !presets.isHidden { presets.frame = NSRect(x: b.minX, y: y, width: b.width, height: 26); y += 36 }
        if !banner.isHidden { banner.frame = NSRect(x: b.minX, y: y, width: b.width, height: 40); y += 50 }
        list.frame = NSRect(x: b.minX - 4, y: y, width: b.width + 8, height: max(40, b.maxY - y))
        log.frame = NSRect(x: b.minX, y: y, width: b.width, height: max(40, b.maxY - y))
        bar.frame = barFrame
    }
}

/// Mole's keep list, edited here: what `mo clean` must never touch.
final class ProtectedPathsSheet: NSWindowController, NSTextFieldDelegate {
    private let rows = RowList()
    private let field = NSTextField()
    private let message = makeLabel(size: 11.5, color: Theme.current.dimText)
    private var entries: [String] = []
    private var defaults: [String] = []
    private var safety: Set<String> = []
    private var fileExists = false
    var onClose: (() -> Void)?
    private lazy var addButton = PillButton("Add", symbol: "plus", prominent: true) { [weak self] in self?.addTyped() }
    private lazy var chooseButton = PillButton("Choose Folder…", symbol: "folder") { [weak self] in self?.choose() }
    private lazy var removeButton = PillButton("Remove", symbol: "minus") { [weak self] in self?.removeSelected() }
    private lazy var doneButton = PillButton("Done", prominent: true) { [weak self] in self?.close() }

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = Theme.current.appearance
        super.init(window: w)
        let home = NSHomeDirectory()
        let base = MoleCLI.script("lib/core/base.sh") ?? ""
        defaults = MoleKeepList.defaults(fromBaseScript: base, home: home)
        safety = Set(MoleKeepList.defaults(fromBaseScript: base, home: home, array: "SAFETY_WHITELIST_PATTERNS"))
        reload()
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: 640, height: 540))
        let title = makeLabel("Protected Paths", size: 18, weight: .semibold)
        let info = makeLabel("Mole never cleans these. Add a folder, a file, or a pattern where * matches anything.", size: 12, color: Theme.current.dimText)
        title.frame = NSRect(x: 24, y: 20, width: 592, height: 24)
        info.frame = NSRect(x: 24, y: 48, width: 592, height: 18)
        rows.frame = NSRect(x: 20, y: 76, width: 600, height: 330)
        rows.rowHeight = 44
        field.frame = NSRect(x: 24, y: 418, width: 400, height: 26)
        field.placeholderString = "~/Library/Caches/com.example.app"
        field.delegate = self
        field.target = self
        field.action = #selector(enterPressed)
        addButton.frame = NSRect(x: 432, y: 416, width: addButton.preferredWidth, height: 30)
        chooseButton.frame = NSRect(x: 432 + addButton.preferredWidth + 8, y: 416, width: chooseButton.preferredWidth, height: 30)
        message.frame = NSRect(x: 24, y: 452, width: 592, height: 18)
        removeButton.frame = NSRect(x: 24, y: 488, width: removeButton.preferredWidth, height: 30)
        doneButton.frame = NSRect(x: 616 - doneButton.preferredWidth, y: 488, width: doneButton.preferredWidth, height: 30)
        [title, info, rows, field, addButton, chooseButton, message, removeButton, doneButton].forEach(v.addSubview)
        w.contentView = v
        rows.onSelect = { [weak self] _ in self?.updateButtons() }
        updateButtons()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func reload() {
        let text = try? String(contentsOf: MoleKeepList.file, encoding: .utf8)
        fileExists = text != nil
        entries = text.map(MoleKeepList.patterns) ?? defaults
        let shown = entries + safety.sorted().filter { !entries.contains($0) }
        rows.rows = shown.map { e in
            let isSafety = safety.contains(e)
            let sub = isSafety ? "Always protected by Mole" : (!fileExists || defaults.contains(e)) ? "Mole’s default" : "Added by you"
            let title = e == MoleKeepList.finderMetadata ? "Finder’s folder settings (.DS_Store files)" : tildePath(e)
            let exists = e.contains("*") ? nil : FileManager.default.fileExists(atPath: e) ? NSWorkspace.shared.icon(forFile: e) : nil
            return RowList.Row(icon: exists ?? NSImage.symbol(isSafety ? "lock.fill" : "lock.shield", 16)?.tinted(Theme.current.dimText), title: title, subtitle: sub, trailing: "")
        }
        shownEntries = shown
    }
    private var shownEntries: [String] = []

    private func updateButtons() {
        let e = shownEntries[safe: rows.selected]
        removeButton.isEnabled = e.map { !safety.contains($0) } ?? false
    }

    func present(on parent: NSWindow) {
        guard let w = window else { return }
        parent.beginSheet(w) { [weak self] _ in self?.onClose?() }
    }

    override func close() {
        if let w = window, let p = w.sheetParent { p.endSheet(w) } else { super.close() }
    }

    @objc private func enterPressed() { addTyped() }

    private func addTyped() {
        let t = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        if let e = add([t]) { message.stringValue = e; message.textColor = CareColor.orange; return }
        field.stringValue = ""
    }

    private func choose() {
        guard let w = window else { return }
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = true
        o.allowsMultipleSelection = true
        o.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches")
        o.beginSheetModal(for: w) { [weak self] r in
            guard r == .OK else { return }
            if let e = self?.add(o.urls.map(\.path)) { self?.message.stringValue = e }
        }
    }

    /// Adds entries to the keep list file, creating it with Mole's defaults if needed. Returns a problem, or nil.
    @discardableResult
    func add(_ list: [String]) -> String? {
        let home = NSHomeDirectory()
        var clean: [String] = []
        for raw in list {
            var p = raw.trimmingCharacters(in: .whitespaces)
            if let problem = MoleKeepList.problem(p, home: home) { return problem }
            if p.hasPrefix("~") { p = home + p.dropFirst() }
            if p.count > 1, p.hasSuffix("/") { p.removeLast() }
            clean.append(p)
        }
        let original = try? String(contentsOf: MoleKeepList.file, encoding: .utf8)
        if original == nil, defaults.isEmpty { return "Orbit couldn’t read Mole’s built-in list, so it won’t create a new one that leaves it out." }
        let text = MoleKeepList.merged(original: original, defaults: defaults, adding: clean, note: "Added in Orbit")
        return write(text, done: "Protected \(clean.count == 1 ? tildePath(clean[0]) : "\(clean.count) paths").")
    }

    private func removeSelected() {
        guard let e = shownEntries[safe: rows.selected], !safety.contains(e) else { return }
        let original = (try? String(contentsOf: MoleKeepList.file, encoding: .utf8))
            ?? MoleKeepList.merged(original: nil, defaults: defaults, adding: [], note: "")
        _ = write(MoleKeepList.removing([e], from: original), done: "Removed \(tildePath(e)). Mole may clean it now.")
    }

    private func write(_ text: String, done: String) -> String? {
        do {
            try FileManager.default.createDirectory(at: MoleKeepList.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: MoleKeepList.file, atomically: true, encoding: .utf8)
        } catch { return error.localizedDescription }
        reload()
        message.stringValue = done
        message.textColor = Theme.current.dimText
        updateButtons()
        return nil
    }
}


// MARK: Apps

final class AppsPage: CarePage, NSSearchFieldDelegate {
    private enum Mode { case apps, startup }
    private var mode = Mode.apps
    private let modeSwitch = NSSegmentedControl(labels: ["Applications", "Startup Items"], trackingMode: .selectOne, target: nil, action: nil)
    private let chips = CareChips()
    private let search = NSSearchField().capsule()
    private let sortMenu = NSPopUpButton()
    private let banner = CareBanner()
    private let list = CheckList()
    private let bar = CareActionBar()
    private let log = LogView()
    private let detail = CardView()
    private let dIcon = NSImageView()
    private let dName = makeLabel(size: 17, weight: .semibold)
    private let dFacts = makeLabel(size: 12, color: Theme.current.dimText)
    private let dFilesTitle = makeLabel(size: 10.5, weight: .semibold, color: Theme.current.dimText)
    private let dFiles = RowList()
    private lazy var revealButton = PillButton("Show in Orbit", symbol: "folder") { [weak self] in
        if let p = self?.list.selectedRow?.id { AppDelegate.shared?.reveal([URL(fileURLWithPath: p)]) }
    }
    private lazy var refreshButton = PillButton("Refresh", symbol: "arrow.clockwise") { [weak self] in self?.reload() }
    private lazy var settingsButton = PillButton("Login Items Settings…", symbol: "gearshape") {
        if let u = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(u) }
    }
    private lazy var actionButton: PillButton = {
        let b = PillButton("Uninstall…", symbol: "trash", prominent: true) { [weak self] in self?.act() }
        b.destructive = true
        return b
    }()

    final class Entry {
        let mole: MoleApp
        var info: AppInfo?
        var lastUsed: Date?
        var added: Date?
        var running = false
        var bytes: Int64
        init(_ m: MoleApp) { mole = m; bytes = m.bytes ?? 0 }
        var path: String { mole.path }
        var unused: Bool { AppAdvice.isUnused(lastUsed: lastUsed, added: added, running: running) }
        var intel: Bool { info?.arch == .intel }
        var score: Double { AppAdvice.score(lastUsed: lastUsed, added: added, bytes: bytes, running: running, intel: intel) }
    }
    private var apps: [Entry] = []
    private var ticked = Set<String>()
    private var previews: [String: MoleUninstallPreview] = [:]
    private var previewQueue: [Entry] = []
    private var previewing: String?
    private var filter = "all"
    private var sortKey = UserDefaults.standard.string(forKey: "careAppsSort") ?? "suggested"
    private var pendingFocus: String?
    private var startup: [StartupItem] = []
    private var tickedItems = Set<String>()
    private var startupLoaded = false
    private var busy = false
    private var session: MoleSession?
    private var loadToken = 0

    init() {
        super.init(title: "Apps", blurb: "Every app you installed, with what it costs and when you last opened it. Tick apps to remove them with everything they left around the Mac.", body: .saturn)
        modeSwitch.selectedSegment = 0
        modeSwitch.target = self
        modeSwitch.action = #selector(modeChanged)
        modeSwitch.segmentStyle = .rounded
        chips.onSelect = { [weak self] id in self?.filter = id; self?.refresh() }
        search.placeholderString = "Search apps"
        search.delegate = self
        sortMenu.addItems(withTitles: ["Suggested", "Name", "Size", "Last Opened"])
        sortMenu.selectItem(at: ["suggested", "name", "size", "used"].firstIndex(of: sortKey) ?? 0)
        sortMenu.target = self
        sortMenu.action = #selector(sortChanged)
        list.emptyText = "Reading your apps…"
        list.onChange = { [weak self] in self?.noteTicks() }
        list.onSelect = { [weak self] _, _ in self?.updateDetail() }
        list.onOpen = { [weak self] g, r in
            guard let self, let id = self.list.groups[g].rows[safe: r]?.id else { return }
            AppDelegate.shared?.reveal([URL(fileURLWithPath: self.mode == .apps ? id : (id as NSString).deletingLastPathComponent)])
        }
        list.menuFor = { [weak self] g, r in self?.menu(g, r) }
        dIcon.imageScaling = .scaleProportionallyUpOrDown
        dFacts.maximumNumberOfLines = 0
        dFacts.lineBreakMode = .byWordWrapping
        dFacts.cell?.wraps = true
        dFiles.rowHeight = 40
        [dIcon, dName, dFacts, dFilesTitle, dFiles, revealButton].forEach(detail.addSubview)
        log.isHidden = true
        banner.isHidden = true
        bar.buttons = [actionButton]
        [modeSwitch, chips, search, sortMenu, banner, list, detail, log, bar, refreshButton, settingsButton].forEach(addSubview)
        settingsButton.isHidden = true
        updateBar()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func appear() {
        if apps.isEmpty { load() }
        if mode == .startup, !startupLoaded { scanStartup() }
    }
    override func prefetch() { load() }

    // Loading.

    private func load() {
        working = true
        if apps.isEmpty, let last = MoleCLI.Memory.get(["uninstall", "--list"]) { ingest(last.out) }
        MoleCLI.fetch(["uninstall", "--list"]) { [weak self] code, out in
            guard let self else { return }
            self.working = self.busy
            if code == 0 || self.apps.isEmpty { self.ingest(out) }
        }
    }

    private func reload() {
        if mode == .startup { scanStartup(); return }
        MoleCLI.Memory.forget(["uninstall", "--list"])
        load()
    }

    private func ingest(_ out: String) {
        let json = out.firstIndex(of: "[").map { String(out[$0...]) } ?? out
        let found = MoleApp.parseList(Data(json.utf8))
        guard !found.isEmpty else { return }
        loadToken += 1
        let token = loadToken
        // Bundle facts and last-opened dates off the main thread: a tenth of a second for fifty apps.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var facts = [(AppInfo?, Date?, Date?)](repeating: (nil, nil, nil), count: found.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: found.count) { i in
                let u = URL(fileURLWithPath: found[i].path)
                let info = AppCatalog.info(at: u)
                let used = AppFacts.lastUsed(found[i].path)
                let v = try? u.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
                lock.lock(); facts[i] = (info, used, v?.addedToDirectoryDate ?? v?.creationDate); lock.unlock()
            }
            DispatchQueue.main.async {
                guard let self, token == self.loadToken else { return }
                let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
                self.apps = found.enumerated().map { i, m in
                    let e = Entry(m)
                    (e.info, e.lastUsed, e.added) = facts[i]
                    e.running = running.contains(URL(fileURLWithPath: m.path).standardizedFileURL.path)
                    if e.bytes == 0, let info = e.info { e.bytes = AppFacts.cachedSize(info.path, stamp: AppFacts.stamp(info.path)) ?? 0 }
                    return e
                }
                let paths = Set(self.apps.map(\.path))
                self.ticked.formIntersection(paths)
                Perf.log("care: \(self.apps.count) apps with facts")
                self.refresh()
                if let p = self.pendingFocus { self.focus(appPath: p) }
            }
        }
    }

    func focus(appPath: String) {
        pendingFocus = appPath
        if mode != .apps { modeSwitch.selectedSegment = 0; modeChanged() }
        guard apps.contains(where: { $0.path == appPath }) else { return }
        pendingFocus = nil
        filter = "all"
        search.stringValue = ""
        ticked.insert(appPath)
        refresh()
        list.selectRow(id: appPath)
        updateBar()
    }

    func showStartup() {
        modeSwitch.selectedSegment = 1
        modeChanged()
    }

    @objc private func modeChanged() {
        mode = modeSwitch.selectedSegment == 1 ? .startup : .apps
        let apps = mode == .apps
        chips.isHidden = !apps
        search.isHidden = !apps
        sortMenu.isHidden = !apps
        detail.isHidden = !apps
        refreshButton.isHidden = false
        settingsButton.isHidden = apps
        heading.stringValue = apps ? "Apps" : "Startup Items"
        blurb.stringValue = apps ? "Every app you installed, with what it costs and when you last opened it. Tick apps to remove them with everything they left around the Mac."
                                 : "What starts by itself when you log in or in the background. Yours can be removed here; the ones installed for everyone are managed in System Settings."
        if apps { refresh() } else if startupLoaded { refreshStartup() } else { scanStartup() }
        needsLayout = true
    }

    @objc private func sortChanged() {
        sortKey = ["suggested", "name", "size", "used"][max(0, sortMenu.indexOfSelectedItem)]
        UserDefaults.standard.set(sortKey, forKey: "careAppsSort")
        refresh()
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    // Applications.

    private func matches(_ e: Entry, _ f: String) -> Bool {
        switch f {
        case "unused": e.unused
        case "large": e.bytes >= 1_000_000_000
        case "intel": e.intel
        case "homebrew": e.mole.source == "Homebrew"
        case "store": e.info?.appStore == true
        default: true
        }
    }

    private func row(_ e: Entry) -> CheckList.Row {
        var b: [CheckList.Badge] = []
        if e.running { b.append(.init(text: "Open", color: CareColor.green)) }
        if e.unused { b.append(.init(text: "Unused", color: CareColor.orange)) }
        if e.intel { b.append(.init(text: "Intel", color: CareColor.purple)) }
        if e.mole.source == "Homebrew" { b.append(.init(text: "Homebrew", color: CareColor.gray)) } else if e.info?.appStore == true { b.append(.init(text: "App Store", color: CareColor.blue)) }
        let sub = [AppAdvice.usage(lastUsed: e.lastUsed, added: e.added, running: e.running), e.info?.version.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "Version \($0)" }].compactMap { $0 }.joined(separator: " · ")
        return .init(id: e.path, title: e.mole.name, subtitle: sub, trailing: e.bytes > 0 ? e.bytes.bytesText : "", iconPath: e.path, badges: b,
                     checked: ticked.contains(e.path), bytes: e.bytes)
    }

    private func refresh() {
        guard mode == .apps else { return }
        let q = search.stringValue.lowercased()
        let counts = ["all", "unused", "large", "intel", "homebrew", "store"].map { f in (f, apps.filter { matches($0, f) }.count) }
        let titles = ["all": "All", "unused": "Unused", "large": "Large", "intel": "Intel", "homebrew": "Homebrew", "store": "App Store"]
        let helps = ["unused": "Not opened in 3 months", "large": "1 GB or more", "intel": "Made for Intel; runs through Rosetta", "homebrew": "Installed with Homebrew", "store": "From the App Store"]
        chips.chips = counts.filter { $0.0 == "all" || $0.1 > 0 }.map { .init(id: $0.0, title: titles[$0.0]!, count: $0.1, help: helps[$0.0]) }
        if !chips.chips.contains(where: { $0.id == filter }) { filter = "all" }
        chips.selected = filter
        var shown = apps.filter { matches($0, filter) && (q.isEmpty || $0.mole.name.lowercased().contains(q) || ($0.mole.bundle_id ?? "").lowercased().contains(q)) }
        switch sortKey {
        case "name": shown.sort { $0.mole.name.localizedStandardCompare($1.mole.name) == .orderedAscending }
        case "size": shown.sort { $0.bytes > $1.bytes }
        case "used": shown.sort { ($0.lastUsed ?? $0.added ?? .distantPast) < ($1.lastUsed ?? $1.added ?? .distantPast) }
        default: shown.sort { $0.score > $1.score }
        }
        let grouped = sortKey == "suggested" && filter == "all" && q.isEmpty
        list.showHeaders = grouped
        let expanded = Dictionary(list.groups.map { ($0.id, $0.expanded) }, uniquingKeysWith: { a, _ in a })
        if grouped {
            let unused = shown.filter(\.unused), intel = shown.filter { !$0.unused && $0.intel }, rest = shown.filter { !$0.unused && !$0.intel }
            func size(_ l: [Entry]) -> String { l.reduce(Int64(0)) { $0 + $1.bytes }.bytesText }
            var gs: [CheckList.Group] = []
            if !unused.isEmpty {
                gs.append(.init(id: "unused", title: "Not opened in 3 months", subtitle: "\(unused.count) app\(unused.count == 1 ? "" : "s") you may not need any more, longest-idle and biggest first",
                                trailing: size(unused), badge: .init(text: "Suggested", color: CareColor.orange), symbol: "moon.zzz.fill", rows: unused.map(row), expanded: expanded["unused"] ?? true))
            }
            if !intel.isEmpty {
                gs.append(.init(id: "intel", title: "Made for Intel", subtitle: "These run through Rosetta; a newer version may be native", trailing: size(intel),
                                badge: .init(text: "Intel", color: CareColor.purple), symbol: "cpu", rows: intel.map(row), expanded: expanded["intel"] ?? true))
            }
            gs.append(.init(id: "rest", title: unused.isEmpty && intel.isEmpty ? "All apps" : "Everything else", subtitle: "\(rest.count) apps you use", trailing: size(rest),
                            symbol: "square.grid.2x2.fill", rows: rest.map(row), expanded: expanded["rest"] ?? true))
            list.groups = gs
        } else {
            list.groups = [.init(id: "all", title: "", rows: shown.map(row))]
        }
        list.emptyText = apps.isEmpty ? "Reading your apps…" : "No apps match."
        let unused = apps.filter(\.unused)
        railDetail = apps.isEmpty ? nil : unused.isEmpty ? "\(apps.count) apps" : "\(unused.count) unused"
        updateBanner()
        updateBar()
        updateDetail()
        needsLayout = true
    }

    private func noteTicks() {
        if mode == .apps {
            for r in list.groups.flatMap(\.rows) { if r.checked { ticked.insert(r.id) } else { ticked.remove(r.id) } }
        } else {
            for r in list.groups.flatMap(\.rows) where r.checkable { if r.checked { tickedItems.insert(r.id) } else { tickedItems.remove(r.id) } }
        }
        updateBar()
    }

    private func updateBanner() {
        guard !busy else { return }
        if mode == .startup {
            let broken = startup.filter(\.broken)
            if !broken.isEmpty {
                banner.set("\(broken.count) startup item\(broken.count == 1 ? " was" : "s were") left behind by apps you removed. Yours are ticked.", style: .attention, symbol: "exclamationmark.triangle.fill")
            } else { banner.set("") }
            needsLayout = true
            return
        }
        let unused = apps.filter(\.unused)
        let fresh = unused.filter { !ticked.contains($0.path) }
        if !fresh.isEmpty {
            let b = unused.reduce(Int64(0)) { $0 + $1.bytes }
            banner.set("You haven’t opened \(unused.count) app\(unused.count == 1 ? "" : "s") in 3 months. Together they take \(b.bytesText).", style: .info, symbol: "moon.zzz.fill",
                       action: ("Tick Them", { [weak self] in
                           guard let self else { return }
                           unused.forEach { self.ticked.insert($0.path) }
                           self.refresh()
                       }))
        } else if let big = apps.filter({ !$0.running && !ticked.contains($0.path) }).max(by: { $0.bytes < $1.bytes }), big.bytes > 2_000_000_000 {
            banner.set("\(big.mole.name) is your biggest app at \(big.bytes.bytesText) — \(AppAdvice.usage(lastUsed: big.lastUsed, added: big.added, running: big.running).lowercased()).",
                       style: .info, symbol: "externaldrive.fill", action: ("Show", { [weak self] in self?.list.selectRow(id: big.path) }))
        } else {
            banner.set("")
        }
        needsLayout = true
    }

    private func updateBar() {
        guard !busy else { return }
        if mode == .apps {
            let chosen = apps.filter { ticked.contains($0.path) }
            let b = chosen.reduce(Int64(0)) { $0 + $1.bytes }
            if chosen.isEmpty {
                bar.set("Tick apps to remove", "They go to the Trash with their settings, caches and helpers")
            } else {
                let open = chosen.filter(\.running)
                bar.set("\(chosen.count) app\(chosen.count == 1 ? "" : "s") ticked · \(b.bytesText) plus leftovers",
                        open.isEmpty ? chosen.map(\.mole.name).prefix(4).joined(separator: ", ") + (chosen.count > 4 ? "…" : "")
                                     : "\(open.map(\.mole.name).joined(separator: ", ")) \(open.count == 1 ? "is" : "are") open and will be quit first")
            }
            actionButton.title = chosen.isEmpty ? "Uninstall…" : "Uninstall \(chosen.count)…"
            actionButton.isEnabled = !chosen.isEmpty
        } else {
            let n = tickedItems.count
            bar.set(n == 0 ? "Tick startup items to remove" : "\(n) startup item\(n == 1 ? "" : "s") ticked", "They’re stopped, then moved to the Trash")
            actionButton.title = n == 0 ? "Remove…" : "Remove \(n)…"
            actionButton.isEnabled = n > 0
        }
        bar.needsLayout = true
    }

    private func entry(_ path: String?) -> Entry? { path.flatMap { p in apps.first { $0.path == p } } }

    private func updateDetail() {
        guard mode == .apps else { return }
        guard let e = entry(list.selectedRow?.id) else {
            dIcon.image = nil
            dName.stringValue = ""
            dFacts.stringValue = apps.isEmpty ? "" : "Select an app to see what it costs, when you last used it, and every file that goes with it."
            dFilesTitle.stringValue = ""
            dFiles.rows = []
            revealButton.isHidden = true
            return
        }
        revealButton.isHidden = false
        dIcon.image = NSWorkspace.shared.icon(forFile: e.path)
        dName.stringValue = e.mole.name
        var facts = [AppAdvice.usage(lastUsed: e.lastUsed, added: e.added, running: e.running)]
        if let a = e.added { facts.append("Added \(DateFormatter.localizedString(from: a, dateStyle: .medium, timeStyle: .none))") }
        if e.bytes > 0 { facts.append("App \(e.bytes.bytesText)") }
        if let i = e.info { facts.append([i.arch.label, i.appStore ? "App Store" : e.mole.source == "Homebrew" ? "Homebrew" : nil, i.version.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · ")) }
        if let b = e.mole.bundle_id { facts.append(b) }
        dFacts.stringValue = facts.joined(separator: "\n")
        if let p = previews[e.path] {
            let files = p.apps.flatMap(\.files)
            let gone = files.filter { !$0.reviewOnly }
            dFilesTitle.stringValue = "WHAT GOES TO THE TRASH · \(p.removedBytes.bytesText) · \(gone.count) ITEM\(gone.count == 1 ? "" : "S")"
            dFiles.rows = files.map { f in
                RowList.Row(icon: NSWorkspace.shared.icon(forFile: f.path), title: (f.path as NSString).lastPathComponent,
                            subtitle: tildePath((f.path as NSString).deletingLastPathComponent) + (f.reviewOnly ? " · stays (system record)" : ""), trailing: f.bytes?.bytesText ?? "")
            }
        } else {
            dFilesTitle.stringValue = "LOOKING FOR ITS FILES…"
            dFiles.rows = []
            queuePreview(e)
        }
        detail.needsLayout = true
        needsLayout = true
    }

    /// Mole's dry run for one app, one at a time: every file it would move to the Trash.
    private func queuePreview(_ e: Entry) {
        guard previews[e.path] == nil, previewing != e.path else { return }
        previewQueue.removeAll { $0.path == e.path }
        previewQueue.insert(e, at: 0)
        nextPreview()
    }
    private func nextPreview() {
        guard previewing == nil, !busy, let e = previewQueue.first else { return }
        previewQueue.removeFirst()
        previewing = e.path
        MoleCLI.run(["uninstall", "--dry-run", e.mole.uninstall_name], input: "y\n\n") { [weak self] _, out in
            guard let self else { return }
            self.previewing = nil
            let p = MoleUninstallPreview.parse(out)
            if !p.apps.isEmpty { self.previews[e.path] = p }
            if self.list.selectedRow?.id == e.path { self.updateDetail() }
            self.nextPreview()
        }
    }

    private func menu(_ g: Int, _ r: Int?) -> NSMenu? {
        guard let r, let row = list.groups[g].rows[safe: r] else { return nil }
        let m = NSMenu()
        if mode == .apps {
            m.addItem(ClosureMenuItem(title: row.checked ? "Untick" : "Tick to Uninstall") { [weak self] in
                guard let self else { return }
                if row.checked { self.ticked.remove(row.id) } else { self.ticked.insert(row.id) }
                self.refresh()
            })
            m.addItem(.separator())
            if entry(row.id)?.running == true {
                m.addItem(ClosureMenuItem(title: "Quit") {
                    NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == row.id }?.terminate()
                })
            } else {
                m.addItem(ClosureMenuItem(title: "Open") { NSWorkspace.shared.open(URL(fileURLWithPath: row.id)) })
            }
            m.addItem(ClosureMenuItem(title: "Show in Orbit") { AppDelegate.shared?.reveal([URL(fileURLWithPath: row.id)]) })
        } else {
            m.addItem(ClosureMenuItem(title: "Show Its File in Orbit") { AppDelegate.shared?.reveal([URL(fileURLWithPath: row.id)]) })
            if let item = startup.first(where: { $0.plist == row.id }), let app = item.appPath, FileManager.default.fileExists(atPath: app) {
                m.addItem(ClosureMenuItem(title: "Show Its App in Orbit") { AppDelegate.shared?.reveal([URL(fileURLWithPath: app)]) })
            }
        }
        m.addItem(ClosureMenuItem(title: "Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.id, forType: .string)
        })
        return m
    }

    private func act() { if mode == .apps { checkUninstall() } else { confirmRemoveItems() } }
    func debugAct() { print("care: ticked \(ticked.sorted())"); act() }

    private func setBusy(_ on: Bool, _ text: String = "", _ detailText: String = "") {
        busy = on
        working = on
        actionButton.isEnabled = !on
        refreshButton.isEnabled = !on
        modeSwitch.isEnabled = !on
        if on { bar.set(text, detailText) }
    }

    /// Asks Mole what it would remove for exactly the ticked apps, then asks you.
    private func checkUninstall() {
        let chosen = apps.filter { ticked.contains($0.path) }
        guard !chosen.isEmpty, !busy else { return }
        setBusy(true, "Checking what goes…", chosen.map(\.mole.name).joined(separator: ", "))
        MoleCLI.run(["uninstall", "--dry-run"] + chosen.map(\.mole.uninstall_name), input: "y\n\n") { [weak self] _, out in
            guard let self else { return }
            self.setBusy(false)
            let p = MoleUninstallPreview.parse(out)
            // Mole must have matched exactly the apps you ticked, no more and no fewer.
            let listed = Set(p.apps.flatMap(\.files).map(\.path))
            guard p.apps.count == chosen.count, chosen.allSatisfy({ listed.contains($0.path) }) else {
                self.banner.set("Mole matched different apps from the ones ticked, so nothing was removed. Try them one at a time.", style: .attention, symbol: "exclamationmark.triangle.fill")
                self.updateBar()
                self.needsLayout = true
                return
            }
            for (e, a) in zip(chosen, p.apps) where self.previews[e.path] == nil { self.previews[e.path] = MoleUninstallPreview(apps: [a], matched: [a.name]) }
            var lines: [String] = []
            for a in p.apps {
                lines.append("\(a.name) — \(a.files.filter { !$0.reviewOnly }.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }.bytesText)")
                for f in a.files where !f.reviewOnly { lines.append("    " + tildePath(f.path) + (f.bytes.map { "  (\($0.bytesText))" } ?? "")) }
            }
            let files = p.apps.flatMap(\.files).filter { !$0.reviewOnly }.count
            let open = chosen.filter(\.running).map(\.mole.name)
            CareSheet.confirm(self.window, title: "Uninstall \(chosen.count == 1 ? chosen[0].mole.name : "\(chosen.count) apps")?",
                              text: "\(chosen.count == 1 ? "The app" : "The apps") and \(files) file\(files == 1 ? "" : "s") that belong to \(chosen.count == 1 ? "it" : "them") move to the Trash (\(p.removedBytes.bytesText))."
                                  + (open.isEmpty ? "" : " \(open.joined(separator: ", ")) will be quit first.")
                                  + " If an app was installed for everyone on this Mac, macOS asks for Touch ID or your password.",
                              lines: lines, button: "Uninstall") { [weak self] in self?.uninstall(chosen) }
        }
    }

    private func uninstall(_ chosen: [Entry]) {
        setBusy(true, "Uninstalling \(chosen.count == 1 ? chosen[0].mole.name : "\(chosen.count) apps")…", "Mole is quitting them and moving their files to the Trash")
        detail.isHidden = true
        log.isHidden = false
        log.set("")
        banner.set("")
        needsLayout = true
        let s = MoleSession(["uninstall"] + chosen.map(\.mole.uninstall_name),
                            answers: [.init(when: "[y/N]", send: "y\n"), .init(when: "Enter confirm", send: "\r")],
                            window: window, reason: "to remove apps that were installed for everyone on this Mac.")
        s.onOutput = { [weak self] text in self?.log.set(text) }
        s.onDone = { [weak self] code, out in
            guard let self else { return }
            if CareSheet.autoConfirm { print("care: mole uninstall exited \(code)\n" + out) }
            self.session = nil
            self.setBusy(false)
            self.log.set(out)
            let gone = chosen.filter { !FileManager.default.fileExists(atPath: $0.path) }
            gone.forEach { self.ticked.remove($0.path); self.previews[$0.path] = nil }
            let freed = gone.reduce(Int64(0)) { $0 + $1.bytes }
            if gone.count == chosen.count {
                Haptics.shared.completed()
                self.banner.set("Removed \(gone.count == 1 ? gone[0].mole.name : "\(gone.count) apps") — \(freed.bytesText) moved to the Trash with their leftovers.", style: .good, symbol: "checkmark.circle.fill",
                                action: ("Back to Apps", { [weak self] in self?.closeLog() }))
            } else {
                let left = chosen.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.mole.name)
                self.banner.set(gone.isEmpty ? "Nothing was removed — the log shows why." : "Removed \(gone.count) of \(chosen.count). Still here: \(left.joined(separator: ", ")).",
                                style: .attention, symbol: "exclamationmark.triangle.fill", action: ("Back to Apps", { [weak self] in self?.closeLog() }))
            }
            self.apps.removeAll { a in gone.contains { $0 === a } }
            self.refresh()
            MoleCLI.Memory.forget(["uninstall", "--list"])
            self.load()
        }
        session = s
        s.start()
    }

    private func closeLog() {
        log.isHidden = true
        detail.isHidden = mode != .apps
        banner.set("")
        updateBanner()
        needsLayout = true
    }

    // Startup items.

    private func scanStartup() {
        working = true
        list.groups = []
        list.emptyText = "Looking for startup items…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let items = StartupItem.scan(home: NSHomeDirectory())
            DispatchQueue.main.async {
                guard let self else { return }
                self.working = self.busy
                let first = !self.startupLoaded
                self.startupLoaded = true
                self.startup = items
                let plists = Set(items.map(\.plist))
                self.tickedItems.formIntersection(plists)
                if first { items.filter { $0.broken && $0.domain == .user }.forEach { self.tickedItems.insert($0.plist) } }
                self.refreshStartup()
            }
        }
    }

    private func refreshStartup() {
        guard mode == .startup else { return }
        func row(_ s: StartupItem) -> CheckList.Row {
            let appName = s.appPath.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") }
            var b: [CheckList.Badge] = []
            if s.broken { b.append(.init(text: "Broken", color: CareColor.red)) }
            if s.runAtLoad { b.append(.init(text: "At login", color: CareColor.blue)) }
            if s.keepAlive { b.append(.init(text: "Always on", color: CareColor.purple)) }
            if s.scheduled { b.append(.init(text: "Scheduled", color: CareColor.gray)) }
            if s.disabled { b.append(.init(text: "Off", color: CareColor.gray)) }
            let appExists = s.appPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
            return .init(id: s.plist, title: appName ?? s.label, subtitle: s.label + (s.program.map { " · " + tildePath($0) } ?? ""),
                         iconPath: appExists ? s.appPath : nil, symbol: appExists ? nil : "gearshape.fill", badges: b,
                         checkable: s.domain == .user, checked: tickedItems.contains(s.plist))
        }
        let broken = startup.filter(\.broken), yours = startup.filter { $0.domain == .user && !$0.broken }, everyone = startup.filter { $0.domain != .user && !$0.broken }
        var gs: [CheckList.Group] = []
        if !broken.isEmpty {
            gs.append(.init(id: "broken", title: "Left behind", subtitle: "Their program is gone, so they only fail in the background", badge: .init(text: "Broken", color: CareColor.red),
                            symbol: "exclamationmark.triangle.fill", rows: broken.map(row)))
        }
        gs.append(.init(id: "yours", title: "Yours", subtitle: "In your Library — Orbit can stop and remove these", symbol: "person.fill", rows: yours.map(row)))
        if !everyone.isEmpty {
            gs.append(.init(id: "everyone", title: "For everyone on this Mac", subtitle: "Installed with an administrator; turn them off in System Settings › Login Items or in the app",
                            symbol: "lock.fill", rows: everyone.map(row), checkable: false))
        }
        list.showHeaders = true
        list.groups = gs
        list.emptyText = "Nothing starts by itself."
        railDetail = broken.isEmpty ? "\(startup.count) startup items" : "\(broken.count) broken startup item\(broken.count == 1 ? "" : "s")"
        updateBanner()
        updateBar()
        needsLayout = true
    }

    private func confirmRemoveItems() {
        let chosen = startup.filter { tickedItems.contains($0.plist) && $0.domain == .user }
        guard !chosen.isEmpty else { return }
        CareSheet.confirm(window, title: "Remove \(chosen.count) startup item\(chosen.count == 1 ? "" : "s")?",
                          text: "Each one is stopped, and its file moves to the Trash. Apps that still need it may add it back the next time they open.",
                          lines: chosen.map { "\($0.label)  —  \(tildePath($0.plist))" },
                          button: "Remove") { [weak self] in self?.removeItems(chosen) }
    }

    private func removeItems(_ chosen: [StartupItem]) {
        setBusy(true, "Removing startup items…", "")
        let uid = getuid()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failed: [String] = []
            for s in chosen {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                p.arguments = ["bootout", "gui/\(uid)", s.plist]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
                do { try FileManager.default.trashItem(at: URL(fileURLWithPath: s.plist), resultingItemURL: nil) } catch { failed.append(s.label) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.setBusy(false)
                chosen.forEach { self.tickedItems.remove($0.plist) }
                self.banner.set(failed.isEmpty ? "Removed \(chosen.count) startup item\(chosen.count == 1 ? "" : "s"). They’re in the Trash if you need them back."
                                               : "Couldn’t remove: \(failed.joined(separator: ", ")).", style: failed.isEmpty ? .good : .attention,
                                symbol: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                self.needsLayout = true
                self.scanStartup()
            }
        }
    }

    override func layout() {
        super.layout()
        layoutButtons([settingsButton, refreshButton])
        let b = bodyAboveBar
        modeSwitch.sizeToFit()
        modeSwitch.frame = NSRect(x: b.minX, y: b.minY, width: modeSwitch.frame.width, height: 26)
        let sw: CGFloat = 130, fw: CGFloat = 200
        sortMenu.frame = NSRect(x: b.maxX - sw, y: b.minY - 1, width: sw, height: 28)
        search.frame = NSRect(x: sortMenu.frame.minX - 10 - fw, y: b.minY, width: fw, height: 26)
        var y = b.minY + 38
        if !chips.isHidden { chips.frame = NSRect(x: b.minX, y: y, width: b.width, height: 26); y += 36 }
        if !banner.isHidden { banner.frame = NSRect(x: b.minX, y: y, width: b.width, height: 40); y += 50 }
        let showSide = mode == .apps
        let dw: CGFloat = showSide ? min(340, b.width * 0.38) : 0
        let lw = b.width - (showSide ? dw + 14 : 0)
        list.frame = NSRect(x: b.minX - 4, y: y, width: lw + 8, height: max(40, b.maxY - y))
        let side = NSRect(x: b.maxX - dw, y: y, width: dw, height: max(40, b.maxY - y))
        detail.frame = side
        log.frame = showSide ? side : list.frame
        if !log.isHidden, !showSide { list.isHidden = true } else { list.isHidden = false }
        let iw = side.width - 32
        dIcon.frame = NSRect(x: 16, y: 18, width: 56, height: 56)
        dName.frame = NSRect(x: 82, y: 22, width: iw - 66, height: 22)
        revealButton.frame = NSRect(x: 82, y: 48, width: revealButton.preferredWidth, height: 26)
        let factsH = min(110, dFacts.attributedStringValue.boundingRect(with: NSSize(width: iw, height: 400), options: [.usesLineFragmentOrigin]).height + 6)
        dFacts.frame = NSRect(x: 16, y: 86, width: iw, height: factsH)
        dFilesTitle.frame = NSRect(x: 16, y: 86 + factsH + 12, width: iw, height: 14)
        dFiles.frame = NSRect(x: 8, y: dFilesTitle.frame.maxY + 6, width: side.width - 16, height: max(30, side.height - dFilesTitle.frame.maxY - 14))
        bar.frame = barFrame
    }
}

// MARK: Project junk

final class ProjectsPage: CarePage {
    private let status = makeLabel(size: 12.5, color: Theme.current.dimText)
    private let banner = CareBanner()
    private let list = CheckList()
    private let bar = CareActionBar()
    private lazy var scanButton = PillButton("Scan Again", symbol: "arrow.clockwise") { [weak self] in self?.scan() }
    private lazy var trashButton = PillButton("Move to Trash…", symbol: "trash", prominent: true) { [weak self] in self?.confirm() }
    private var listing: MolePurgeList?
    private var process: Process?
    private var keep = Set<String>()
    private var moving = false

    init() {
        super.init(title: "Project Junk", blurb: "Build output in your code projects — node_modules, target, .build, dist and the like — that comes back the next time you build. Projects touched in the last 7 days are left alone.", body: .mars)
        list.emptyText = "Looking through your projects…"
        list.onChange = { [weak self] in self?.noteTicks() }
        list.onOpen = { [weak self] g, r in if let id = self?.list.groups[g].rows[safe: r]?.id { AppDelegate.shared?.reveal([URL(fileURLWithPath: id)]) } }
        list.menuFor = { [weak self] g, r in
            guard let self else { return nil }
            let m = NSMenu()
            let path = r.flatMap { self.list.groups[g].rows[safe: $0]?.id } ?? self.list.groups[g].id
            m.addItem(ClosureMenuItem(title: "Show in Orbit") { AppDelegate.shared?.reveal([URL(fileURLWithPath: path)]) })
            return m
        }
        banner.isHidden = true
        bar.buttons = [trashButton]
        [status, banner, list, bar, scanButton].forEach(addSubview)
        updateBar()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func appear() { if listing == nil, process == nil, MoleCLI.installed { scan() } }
    override func prefetch() {
        guard let last = MoleCLI.Memory.get(["purge", "--dry-run"]) else { return }
        let l = MolePurgeList.parse(last.out, home: NSHomeDirectory())
        railDetail = l.entries.isEmpty ? "Nothing to clear" : l.entries.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }.bytesText
    }

    private func scan() {
        guard !moving else { return }
        process?.terminate()
        working = true
        status.stringValue = "Looking through your projects…"
        var lastScan = ""
        if let last = MoleCLI.Memory.get(["purge", "--dry-run"]) {
            show(MolePurgeList.parse(last.out, home: NSHomeDirectory()))
            lastScan = "Last looked \(MoleCLI.ago(last.at)) · "
            status.stringValue = lastScan + "looking again…"
        }
        process = MoleCLI.fetch(["purge", "--dry-run"]) { [weak self] code, out in
            guard let self else { return }
            self.process = nil
            self.working = false
            let l = MolePurgeList.parse(out, home: NSHomeDirectory())
            self.show(l)
            let total = l.entries.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
            self.status.stringValue = code == 0 || !l.entries.isEmpty
                ? (l.entries.isEmpty ? "No build output to clear" : "Found \(total.bytesText) in \(Set(l.entries.map(\.project)).count) projects · just now")
                : "Mole stopped: \(MoleOutput.plain(out).suffix(160))"
            self.railDetail = l.entries.isEmpty ? "Nothing to clear" : total.bytesText
        }
    }

    private func show(_ l: MolePurgeList) {
        listing = l
        let fm = FileManager.default
        let byProject = Dictionary(grouping: l.entries, by: \.project)
        var gs: [CheckList.Group] = byProject.map { project, items in
            let total = items.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
            let changed = (try? fm.attributesOfItem(atPath: project))?[.modificationDate] as? Date
            let rows = items.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }.map { e in
                CheckList.Row(id: e.path, title: e.path.hasPrefix(project + "/") ? String(e.path.dropFirst(project.count + 1)) : (e.path as NSString).lastPathComponent,
                              subtitle: MolePurgeList.rebuildHint((e.path as NSString).lastPathComponent),
                              trailing: e.bytes?.bytesText ?? "", iconPath: e.path, checked: !keep.contains(e.path), bytes: e.bytes ?? 0)
            }
            let when = changed.map { " · changed " + AppAdvice.span(max(0, Int(Date().timeIntervalSince($0) / 86400))) + " ago" } ?? ""
            return .init(id: project, title: (project as NSString).lastPathComponent, subtitle: tildePath(project) + when, trailing: total.bytesText,
                         icon: NSWorkspace.shared.icon(forFile: project), rows: rows, expanded: true)
        }
        gs.sort { a, b in a.rows.reduce(0) { $0 + $1.bytes } > b.rows.reduce(0) { $0 + $1.bytes } }
        list.groups = gs
        list.emptyText = "No build output to clear."
        if let n = l.notes.first {
            banner.set(n.replacingOccurrences(of: "; kept", with: " — left alone"), style: .info, symbol: "info.circle")
        } else { banner.set("") }
        updateBar()
        needsLayout = true
    }

    private func noteTicks() {
        for r in list.groups.flatMap(\.rows) { if r.checked { keep.remove(r.id) } else { keep.insert(r.id) } }
        updateBar()
    }

    private func updateBar() {
        guard !moving else { return }
        let n = list.checkedRows.count, b = list.checkedBytes
        bar.set(n == 0 ? (list.groups.isEmpty ? "Nothing to clear" : "Nothing ticked") : "Clear \(b.bytesText) · \(n) folder\(n == 1 ? "" : "s")",
                "They go to the Trash; empty it to get the space back")
        trashButton.title = n == 0 ? "Move to Trash…" : "Move \(b.bytesText) to Trash…"
        trashButton.isEnabled = n > 0
        bar.needsLayout = true
    }

    private func confirm() {
        let rows = list.checkedRows
        guard !rows.isEmpty else { return }
        CareSheet.confirm(window, title: "Move \(list.checkedBytes.bytesText) of build output to the Trash?",
                          text: "Each project gets these back the next time you install or build it.",
                          lines: rows.map { tildePath($0.id) + "  (\($0.trailing))" }, button: "Move to Trash") { [weak self] in self?.move(rows) }
    }

    private func move(_ rows: [CheckList.Row]) {
        moving = true
        working = true
        trashButton.isEnabled = false
        scanButton.isEnabled = false
        let total = rows.reduce(Int64(0)) { $0 + $1.bytes }
        CareTrash.move(rows.map(\.id), progress: { [weak self] n in self?.bar.set("Moving to the Trash… \(n) of \(rows.count)", "") }) { [weak self] moved, failed in
            guard let self else { return }
            self.moving = false
            self.working = false
            self.scanButton.isEnabled = true
            Haptics.shared.completed()
            self.banner.set(failed.isEmpty ? "Moved \(total.bytesText) of build output to the Trash. Empty the Trash to get the space back."
                                           : "Moved \(moved.count) of \(rows.count). Couldn’t move: \(failed.map { tildePath($0.0) }.joined(separator: ", ")).",
                            style: failed.isEmpty ? .good : .attention, symbol: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            MoleCLI.Memory.forget(["purge", "--dry-run"])
            self.scan()
        }
    }

    override func layout() {
        super.layout()
        layoutButtons([scanButton])
        let b = bodyAboveBar
        status.frame = NSRect(x: b.minX, y: b.minY, width: b.width, height: 18)
        var y = b.minY + 28
        if !banner.isHidden { banner.frame = NSRect(x: b.minX, y: y, width: b.width, height: 40); y += 50 }
        list.frame = NSRect(x: b.minX - 4, y: y, width: b.width + 8, height: max(40, b.maxY - y))
        bar.frame = barFrame
    }
}

// MARK: Installers

final class InstallersPage: CarePage {
    struct Found {
        var path: String
        var name: String
        var source: String
        var bytes: Int64
        var date: Date?
        var app: String?
    }
    private let status = makeLabel(size: 12.5, color: Theme.current.dimText)
    private let banner = CareBanner()
    private let list = CheckList()
    private let bar = CareActionBar()
    private lazy var scanButton = PillButton("Scan Again", symbol: "arrow.clockwise") { [weak self] in self?.scan() }
    private lazy var trashButton = PillButton("Move to Trash…", symbol: "trash", prominent: true) { [weak self] in self?.confirm() }
    private var found: [Found]?
    private var scanning = false
    private var ticks: [String: Bool] = [:]

    init() {
        super.init(title: "Installers", blurb: "Disk images, packages and installer ZIPs in Downloads, the Desktop, Homebrew’s cache, Mail and messaging apps. The ones for apps you’ve already installed are ticked.", body: .moon)
        list.emptyText = "Looking for installers…"
        list.onChange = { [weak self] in
            guard let self else { return }
            for r in self.list.groups.flatMap(\.rows) { self.ticks[r.id] = r.checked }
            self.updateBar()
        }
        list.onOpen = { [weak self] g, r in if let id = self?.list.groups[g].rows[safe: r]?.id { AppDelegate.shared?.reveal([URL(fileURLWithPath: id)]) } }
        list.menuFor = { [weak self] g, r in
            guard let self, let r, let row = self.list.groups[g].rows[safe: r] else { return nil }
            let m = NSMenu()
            m.addItem(ClosureMenuItem(title: "Show in Orbit") { AppDelegate.shared?.reveal([URL(fileURLWithPath: row.id)]) })
            m.addItem(ClosureMenuItem(title: "Open") { NSWorkspace.shared.open(URL(fileURLWithPath: row.id)) })
            return m
        }
        banner.isHidden = true
        bar.buttons = [trashButton]
        [status, banner, list, bar, scanButton].forEach(addSubview)
        updateBar()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func appear() { if found == nil, !scanning { scan() } }
    override func prefetch() { if found == nil, !scanning { scan() } }

    private static func zipEntries(_ path: String) -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        p.arguments = ["-1", path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        var data = Data()
        let h = pipe.fileHandleForReading
        while data.count < 16_000 {
            let d = h.availableData
            if d.isEmpty { break }
            data.append(d)
        }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n").prefix(50).map { String($0) }
    }

    private func scan() {
        scanning = true
        working = true
        status.stringValue = "Looking for installers…"
        let home = NSHomeDirectory()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let paths = InstallerFinder.scan(home: home, zipEntries: Self.zipEntries)
            let appNames = (AppCatalog.apps(in: URL(fileURLWithPath: "/Applications")) + AppCatalog.apps(in: URL(fileURLWithPath: home + "/Applications")))
                .map { $0.deletingPathExtension().lastPathComponent }
            let items: [Found] = paths.map { p in
                let u = URL(fileURLWithPath: p)
                let v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey])
                let name = InstallerFinder.displayName(p)
                return Found(path: p, name: name, source: InstallerFinder.source(of: p, home: home), bytes: Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0),
                             date: v?.addedToDirectoryDate ?? v?.creationDate, app: InstallerFinder.installedApp(for: name, appNames: appNames))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                self.working = false
                self.found = items
                self.show()
            }
        }
    }

    private func show() {
        let items = found ?? []
        let monthAgo = Date().addingTimeInterval(-30 * 86400)
        func row(_ f: Found, _ defaultOn: Bool) -> CheckList.Row {
            let age = f.date.map { "added " + AppAdvice.span(max(0, Int(Date().timeIntervalSince($0) / 86400))) + " ago" } ?? ""
            let sub = [f.source, age, f.app.map { "\($0) is installed" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return .init(id: f.path, title: f.name, subtitle: sub, trailing: f.bytes.bytesText, iconPath: f.path,
                         badges: f.app == nil ? [] : [.init(text: "Installed", color: CareColor.green)], checked: ticks[f.path] ?? defaultOn, bytes: f.bytes)
        }
        let installed = items.filter { $0.app != nil }.sorted { $0.bytes > $1.bytes }
        let old = items.filter { $0.app == nil && ($0.date ?? .distantPast) < monthAgo }.sorted { $0.bytes > $1.bytes }
        let recent = items.filter { $0.app == nil && ($0.date ?? .distantPast) >= monthAgo }.sorted { $0.bytes > $1.bytes }
        func size(_ l: [Found]) -> String { l.reduce(Int64(0)) { $0 + $1.bytes }.bytesText }
        var gs: [CheckList.Group] = []
        if !installed.isEmpty {
            gs.append(.init(id: "installed", title: "For apps you’ve installed", subtitle: "The app is already in Applications, so the installer has done its job", trailing: size(installed),
                            badge: .init(text: "Suggested", color: CareColor.green), symbol: "checkmark.seal.fill", rows: installed.map { row($0, true) }))
        }
        if !old.isEmpty {
            gs.append(.init(id: "old", title: "Older than a month", subtitle: "Downloaded a while ago", trailing: size(old), symbol: "clock.fill", rows: old.map { row($0, true) }))
        }
        if !recent.isEmpty {
            gs.append(.init(id: "recent", title: "Recent", subtitle: "Downloaded in the last month — maybe not installed yet", trailing: size(recent), symbol: "arrow.down.circle.fill", rows: recent.map { row($0, false) }))
        }
        list.groups = gs
        list.emptyText = "No installers lying around."
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        status.stringValue = items.isEmpty ? "No installers found" : "\(items.count) installer\(items.count == 1 ? "" : "s") · \(total.bytesText)"
        railDetail = items.isEmpty ? "None" : "\(items.count) · \(total.bytesText)"
        updateBar()
        needsLayout = true
    }

    private func updateBar() {
        let n = list.checkedRows.count, b = list.checkedBytes
        bar.set(n == 0 ? (list.groups.isEmpty ? "Nothing to clear" : "Nothing ticked") : "\(n) installer\(n == 1 ? "" : "s") · \(b.bytesText)", "They go to the Trash")
        trashButton.title = n == 0 ? "Move to Trash…" : "Move \(b.bytesText) to Trash…"
        trashButton.isEnabled = n > 0
        bar.needsLayout = true
    }

    private func confirm() {
        let rows = list.checkedRows
        guard !rows.isEmpty else { return }
        CareSheet.confirm(window, title: "Move \(rows.count) installer\(rows.count == 1 ? "" : "s") to the Trash?", text: "\(list.checkedBytes.bytesText) in all. You can take them back out of the Trash.",
                          lines: rows.map { "\($0.title)  (\($0.trailing))" }, button: "Move to Trash") { [weak self] in
            guard let self else { return }
            self.working = true
            self.trashButton.isEnabled = false
            CareTrash.move(rows.map(\.id), progress: { _ in }) { [weak self] moved, failed in
                guard let self else { return }
                self.working = false
                Haptics.shared.completed()
                let b = rows.filter { moved.contains($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
                self.banner.set(failed.isEmpty ? "Moved \(moved.count) installer\(moved.count == 1 ? "" : "s") (\(b.bytesText)) to the Trash." : "Couldn’t move: \(failed.map { ($0.0 as NSString).lastPathComponent }.joined(separator: ", ")).",
                                style: failed.isEmpty ? .good : .attention, symbol: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                self.scan()
            }
        }
    }

    override func layout() {
        super.layout()
        layoutButtons([scanButton])
        let b = bodyAboveBar
        status.frame = NSRect(x: b.minX, y: b.minY, width: b.width, height: 18)
        var y = b.minY + 28
        if !banner.isHidden { banner.frame = NSRect(x: b.minX, y: y, width: b.width, height: 40); y += 50 }
        list.frame = NSRect(x: b.minX - 4, y: y, width: b.width + 8, height: max(40, b.maxY - y))
        bar.frame = barFrame
    }
}

// MARK: Optimize

final class OptimizePage: CarePage {
    private let status = makeLabel(size: 12.5, color: Theme.current.dimText)
    private let banner = CareBanner()
    private let list = CheckList()
    private let log = LogView()
    private let bar = CareActionBar()
    private lazy var checkButton = PillButton("Check Again", symbol: "arrow.clockwise") { [weak self] in self?.check() }
    private lazy var backButton = PillButton("Back to Tasks", symbol: "list.bullet") { [weak self] in self?.showList() }
    private lazy var runButton = PillButton("Run Optimize…", symbol: "bolt.fill", prominent: true) { [weak self] in self?.confirm() }
    private var catalog: [MoleOptimizeTask] = []
    private var report: MoleOptimizeReport?
    private var alwaysSkipped = Set<String>()
    private var unticked = Set<String>()
    private var process: Process?
    private var session: MoleSession?
    private var running = false
    private var loaded = false

    init() {
        super.init(title: "Optimize", blurb: "Maintenance macOS doesn’t always get to: refreshes DNS, Quick Look and icon caches, repairs file associations and preferences, tidies Spotlight. Untick what you’d rather skip.", body: .sun)
        list.showHeaders = false
        list.emptyText = "Checking what needs doing…"
        list.onChange = { [weak self] in
            guard let self else { return }
            for r in self.list.groups.flatMap(\.rows) where r.checkable { if r.checked { self.unticked.remove(r.id) } else { self.unticked.insert(r.id) } }
            self.updateBar()
        }
        log.isHidden = true
        banner.isHidden = true
        backButton.isHidden = true
        bar.buttons = [runButton]
        [status, banner, list, log, bar, checkButton, backButton].forEach(addSubview)
        updateBar()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func loadCatalog() {
        guard !loaded else { return }
        loaded = true
        catalog = MoleOptimizeTask.catalog(fromScript: MoleCLI.script("lib/optimize/catalog.sh") ?? "")
        alwaysSkipped = Set((try? String(contentsOf: MoleKeepList.optimizeFile, encoding: .utf8)).map(MoleKeepList.patterns) ?? [])
        unticked = alwaysSkipped
    }

    override func appear() {
        loadCatalog()
        if report == nil, process == nil, !running, MoleCLI.installed { check() }
    }
    override func prefetch() {
        loadCatalog()
        if let last = MoleCLI.Memory.get(["optimize", "--dry-run"]) {
            let r = MoleOptimizeReport.parse(last.out)
            railDetail = r.wouldApply.map { "\($0) to do" }
        }
    }

    private func check() {
        guard !running else { return }
        loadCatalog()
        process?.terminate()
        working = true
        showList()
        status.stringValue = "Checking what needs doing…"
        var lastCheck = ""
        if let last = MoleCLI.Memory.get(["optimize", "--dry-run"]) {
            show(MoleOptimizeReport.parse(last.out))
            lastCheck = "Last checked \(MoleCLI.ago(last.at)) · "
            status.stringValue = lastCheck + "checking again…"
        }
        process = MoleCLI.fetch(["optimize", "--dry-run"]) { [weak self] code, out in
            guard let self else { return }
            self.process = nil
            self.working = false
            let r = MoleOptimizeReport.parse(out)
            self.show(r)
            self.status.stringValue = code == 0 || !r.tasks.isEmpty
                ? (r.wouldApply.map { "\($0) task\($0 == 1 ? "" : "s") would change something · checked just now" } ?? "Checked just now")
                : "Mole stopped: \(MoleOutput.plain(out).suffix(160))"
            self.railDetail = r.wouldApply.map { "\($0) to do" }
        }
    }

    private func show(_ r: MoleOptimizeReport) {
        report = r
        let byName = Dictionary(r.tasks.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        func row(id: String, name: String, detail: String, task: MoleOptimizeReport.Task?, checkable: Bool) -> CheckList.Row {
            var b: [CheckList.Badge] = []
            if let t = task, t.acts { b.append(.init(text: "Will change", color: CareColor.blue)) }
            if task?.lines.contains(where: \.attention) == true { b.append(.init(text: "Look at this", color: CareColor.orange)) }
            if MoleOptimizeTask.needsPassword.contains(id) { b.append(.init(text: "Password", color: CareColor.gray)) }
            if alwaysSkipped.contains(id) { b.append(.init(text: "Always skipped", color: CareColor.gray)) }
            let found = task?.lines.map(\.text).joined(separator: " · ") ?? ""
            return .init(id: id, title: name, subtitle: found.isEmpty ? detail : found, symbol: Self.symbol(id), badges: b, checkable: checkable,
                         checked: !unticked.contains(id), dim: task.map { !$0.acts && !$0.lines.contains(where: \.attention) } ?? false)
        }
        let rows: [CheckList.Row] = catalog.isEmpty
            ? r.tasks.map { row(id: $0.name, name: $0.name, detail: "", task: $0, checkable: false) }
            : catalog.map { row(id: $0.id, name: $0.name, detail: $0.detail, task: byName[$0.name], checkable: true) }
        list.groups = [.init(id: "tasks", title: "", rows: rows)]
        list.emptyText = "Checking what needs doing…"
        // The most useful finding first: broken login items, then memory pressure.
        let broken = r.tasks.flatMap(\.lines).filter { $0.text.hasPrefix("Broken login item") }
        if !broken.isEmpty {
            banner.set("\(broken.count) login item\(broken.count == 1 ? " points" : "s point") to apps that are gone. Remove \(broken.count == 1 ? "it" : "them") in System Settings.", style: .attention,
                       symbol: "exclamationmark.triangle.fill", action: ("Open Login Items", {
                           if let u = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(u) }
                       }))
        } else if let m = r.diagnosis.first(where: { $0.contains("pressure") || $0.contains("swap") }) {
            banner.set(m.hasPrefix("◎") ? String(m.dropFirst(2)) : m, style: .info, symbol: "memorychip")
        } else { banner.set("") }
        updateBar()
        needsLayout = true
    }

    private static func symbol(_ id: String) -> String {
        if id.contains("dns") || id.contains("network") { return "network" }
        if id.contains("spotlight") { return "magnifyingglass" }
        if id.contains("cache") || id.contains("finder") { return "photo.on.rectangle" }
        if id.contains("launch") || id.contains("login") { return "power" }
        if id.contains("sqlite") || id.contains("database") { return "cylinder.split.1x2.fill" }
        if id.contains("permission") { return "lock.fill" }
        if id.contains("notification") { return "bell.fill" }
        if id.contains("disk") { return "internaldrive.fill" }
        if id.contains("state") { return "rectangle.stack.fill" }
        if id.contains("quarantine") { return "checkmark.shield.fill" }
        if id.contains("dsstore") { return "folder.fill" }
        return "wrench.and.screwdriver.fill"
    }

    private var tickedTasks: [CheckList.Row] { list.checkedRows }

    private func updateBar() {
        guard !running else { return }
        let rows = list.groups.flatMap(\.rows)
        let on = rows.filter { $0.checked || !$0.checkable }
        let pw = on.filter { MoleOptimizeTask.needsPassword.contains($0.id) }.count
        bar.set(rows.isEmpty ? "Checking…" : "\(on.count) of \(rows.count) tasks", pw > 0 ? "\(pw) ask\(pw == 1 ? "s" : "") for Touch ID or your password; skip it there to leave just those out" : "None need your password")
        runButton.isEnabled = !on.isEmpty && process == nil
        bar.needsLayout = true
    }

    private func confirm() {
        let rows = list.groups.flatMap(\.rows).filter { $0.checked || !$0.checkable }
        guard !rows.isEmpty else { return }
        CareSheet.confirm(window, title: "Run \(rows.count) maintenance task\(rows.count == 1 ? "" : "s")?",
                          text: "Mole refreshes caches and repairs settings; nothing personal is deleted. Some steps restart small system services, so the network may blink for a moment.",
                          lines: rows.map(\.title), button: "Run", destructive: false) { [weak self] in self?.run() }
    }

    private func run() {
        // Mole skips the tasks its optimize list names: for this run, exactly the unticked ones.
        let skip = list.groups.flatMap(\.rows).filter { $0.checkable && !$0.checked }.map(\.id).sorted()
        var lease: MoleLease?
        let fileExists = FileManager.default.fileExists(atPath: MoleKeepList.optimizeFile.path)
        if !skip.isEmpty || fileExists {
            let text = "# Skipped by Orbit for one run; put back when it ends\n" + skip.joined(separator: "\n") + "\n"
            guard let l = MoleLease(MoleKeepList.optimizeFile, text: text) else {
                banner.set("Orbit couldn’t set aside the tasks you unticked, so nothing was run.", style: .attention, symbol: "exclamationmark.triangle.fill")
                return
            }
            lease = l
        }
        running = true
        working = true
        list.isHidden = true
        log.isHidden = false
        log.set("")
        banner.set("")
        runButton.isEnabled = false
        checkButton.isEnabled = false
        bar.set("Optimizing…", "Mole is working through the ticked tasks")
        needsLayout = true
        let s = MoleSession(["optimize"], window: window, reason: "for maintenance steps that need an administrator (DNS, network, Spotlight, permissions).")
        s.onOutput = { [weak self] text in
            guard let self else { return }
            self.log.set(text)
            if let last = MoleOptimizeReport.parse(text).tasks.last { self.status.stringValue = "Working on \(last.name)…" }
        }
        s.onDone = { [weak self] code, out in
            lease?.giveBack()
            guard let self else { return }
            self.session = nil
            self.running = false
            self.working = false
            self.checkButton.isEnabled = true
            self.backButton.isHidden = true
            self.log.set(out)
            let r = MoleOptimizeReport.parse(out)
            let summary = r.summary.filter { !$0.lowercased().contains("run without") }.prefix(2).joined(separator: " · ")
            if code == 0 {
                Haptics.shared.completed()
                self.banner.set("Done. " + (summary.isEmpty ? "Your Mac is tuned up." : summary), style: .good, symbol: "checkmark.circle.fill",
                                action: ("Back to Tasks", { [weak self] in self?.check() }))
                self.railDetail = "Done just now"
            } else {
                self.banner.set("Mole stopped before it finished — the log shows where.", style: .attention, symbol: "exclamationmark.triangle.fill",
                                action: ("Back to Tasks", { [weak self] in self?.check() }))
            }
            self.status.stringValue = code == 0 ? "Optimized just now" : "Stopped"
            MoleCLI.Memory.forget(["optimize", "--dry-run"])
            self.report = nil
            self.bar.set(code == 0 ? "Optimized" : "Stopped", "")
            self.needsLayout = true
        }
        session = s
        s.start()
    }

    private func showList() {
        guard !running else { return }
        log.isHidden = true
        list.isHidden = false
        backButton.isHidden = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layoutButtons([backButton, checkButton])
        let b = bodyAboveBar
        status.frame = NSRect(x: b.minX, y: b.minY, width: b.width, height: 18)
        var y = b.minY + 28
        if !banner.isHidden { banner.frame = NSRect(x: b.minX, y: y, width: b.width, height: 40); y += 50 }
        list.frame = NSRect(x: b.minX - 4, y: y, width: b.width + 8, height: max(40, b.maxY - y))
        log.frame = NSRect(x: b.minX, y: y, width: b.width, height: max(40, b.maxY - y))
        bar.frame = barFrame
    }
}
