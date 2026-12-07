import Foundation

// What Mac Care needs to let you choose item by item: Mole's previews read into lists, how safe each kind of clean-up is,
// the keep list Mole honours, and Orbit's own finders for installers, startup items and unused apps.

// MARK: Clean

/// `~/.config/mole/clean-list.txt`, written by `mo clean --dry-run`: every path Mole would remove, by section.
public struct MoleCleanList: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var path: String
        public var bytes: Int64?
        public init(path: String, bytes: Int64?) { self.path = path; self.bytes = bytes }
    }
    public struct Section: Equatable, Sendable {
        public var name: String
        public var entries: [Entry]
        public var bytes: Int64 { entries.reduce(0) { $0 + ($1.bytes ?? 0) } }
    }
    public var sections: [Section] = []

    public static let defaultFile = NSHomeDirectory() + "/.config/mole/clean-list.txt"

    public static func parse(_ text: String) -> MoleCleanList {
        var l = MoleCleanList()
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("=== "), line.hasSuffix(" ==="), line.count > 8 {
                l.sections.append(Section(name: String(line.dropFirst(4).dropLast(4)), entries: []))
                continue
            }
            // "/Users/me/Library/Caches/Steam  # 44.6MB"; anything else (comments, a name's second line) is skipped.
            guard line.hasPrefix("/"), !l.sections.isEmpty else { continue }
            var path = line, bytes: Int64?
            if let r = line.range(of: "  # ", options: .backwards) {
                path = String(line[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                bytes = MoleOutput.bytes(String(line[r.upperBound...]))
            }
            l.sections[l.sections.count - 1].entries.append(Entry(path: path, bytes: bytes))
        }
        l.sections.removeAll { $0.entries.isEmpty }
        return l
    }
}

/// How safe a kind of clean-up is, safest first.
public enum CleanSafety: Int, Comparable, Sendable {
    case safe, rebuilds, permanent

    public static func < (a: CleanSafety, b: CleanSafety) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .safe: "Safe"
        case .rebuilds: "Rebuilds"
        case .permanent: "Permanent"
        }
    }
    public var note: String {
        switch self {
        case .safe: "Temporary files apps recreate on their own."
        case .rebuilds: "Apps rebuild these, so the first launch may be a little slower."
        case .permanent: "Can't be undone."
        }
    }

    /// Mole's section names: "Browsers", "App caches", "Developer tools", "Trash"…
    public static func of(section name: String) -> CleanSafety {
        let n = name.lowercased()
        if n == "trash" { return .permanent }
        if n.contains("browser") || n.contains("app caches") || n.contains("essentials") || n.contains("log") { return .safe }
        return .rebuilds
    }
}

/// Mole's keep list (`~/.config/mole/whitelist`): one absolute path or pattern per line. `mo clean` leaves anything it matches.
public enum MoleKeepList {
    public static var file: URL { URL(fileURLWithPath: NSHomeDirectory() + "/.config/mole/whitelist") }
    public static var optimizeFile: URL { URL(fileURLWithPath: NSHomeDirectory() + "/.config/mole/whitelist_optimize") }
    public static let finderMetadata = "FINDER_METADATA"

    /// The entries in a keep-list file: no blanks, no comments.
    public static func patterns(in text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Mole's built-in list, used while there's no file: `DEFAULT_WHITELIST_PATTERNS=( … )` in its base script.
    /// `SAFETY_WHITELIST_PATTERNS` is the part Mole always adds, file or not.
    public static func defaults(fromBaseScript text: String, home: String, array: String = "DEFAULT_WHITELIST_PATTERNS") -> [String] {
        guard let start = text.range(of: array + "=(") else { return [] }
        let rest = text[start.upperBound...]
        guard let end = rest.range(of: "\n)") else { return [] }
        var out: [String] = []
        for raw in rest[..<end.lowerBound].components(separatedBy: "\n") {
            var l = raw.trimmingCharacters(in: .whitespaces)
            guard !l.hasPrefix("#"), l.count >= 2 else { continue }
            if l.hasPrefix("\""), l.hasSuffix("\"") { l = String(l.dropFirst().dropLast()) } else { continue }
            l = l.replacingOccurrences(of: "${HOME}", with: home).replacingOccurrences(of: "$HOME", with: home)
                 .replacingOccurrences(of: "$FINDER_METADATA_SENTINEL", with: finderMetadata)
            if !l.contains("$") { out.append(l) }
        }
        return out
    }

    /// Why Mole would refuse an entry, or nil when it's fine. `~` is allowed and means the home folder.
    public static func problem(_ entry: String, home: String = NSHomeDirectory()) -> String? {
        var p = entry.trimmingCharacters(in: .whitespaces)
        if p == finderMetadata { return nil }
        if p.isEmpty { return "Enter a path." }
        if p.hasPrefix("~") { p = home + p.dropFirst() }
        if !p.hasPrefix("/") { return "Use a full path, starting with / or ~." }
        if p.contains("..") { return "A path can't contain “..”." }
        if p.contains("//") { return "A path can't contain “//”." }
        if p.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "That path has invisible characters." }
        let trimmed = p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
        for sys in ["/System", "/bin", "/sbin", "/usr/bin", "/usr/sbin", "/etc", "/var/db"] where trimmed == sys || trimmed.hasPrefix(sys + "/") {
            return "Mole never cleans system folders, so there's nothing to protect there."
        }
        if trimmed == "/" { return "That's the whole disk." }
        return nil
    }

    /// The lines that keep `paths` out of one clean: the paths themselves, and the whole Trash when every item in it is kept.
    public static func lines(keeping paths: [String], keepWholeTrash: Bool, home: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        if keepWholeTrash { out.append(home + "/.Trash"); seen.insert(home + "/.Trash") }
        for p in paths {
            if keepWholeTrash, p.hasPrefix(home + "/.Trash/") { continue }
            guard problem(p, home: home) == nil, seen.insert(p).inserted else { continue }
            out.append(p)
        }
        return out
    }

    /// The keep-list file's text with `adding` merged in. With no file yet (`original` nil) Mole is using its defaults,
    /// so those are written too: creating the file must never drop them.
    public static func merged(original: String?, defaults: [String], adding: [String], note: String) -> String {
        var text = original ?? ("# Mole keep list. One path or pattern per line.\n" + defaults.joined(separator: "\n") + "\n")
        let have = Set(patterns(in: text))
        let new = adding.filter { !have.contains($0) }
        guard !new.isEmpty else { return text }
        if !text.hasSuffix("\n") { text += "\n" }
        text += "# \(note)\n" + new.joined(separator: "\n") + "\n"
        return text
    }

    /// The file's text with entries removed (comments and other lines left as they were).
    public static func removing(_ entries: Set<String>, from text: String) -> String {
        text.components(separatedBy: "\n").filter { !entries.contains($0.trimmingCharacters(in: .whitespaces)) }.joined(separator: "\n")
    }
}

// MARK: Uninstall

/// `mo uninstall --dry-run <names>` with "y" answered: each matched app and the files that would go.
public struct MoleUninstallPreview: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public var path: String
        public var bytes: Int64?
        /// Listed for you to look at; Mole leaves it (system receipts and the like).
        public var reviewOnly: Bool
    }
    public struct App: Equatable, Sendable {
        public var name: String
        public var bytes: Int64?
        public var files: [File]
    }
    public var apps: [App] = []
    /// The matched apps, from "1. Name  392.3MB  |  Last: 5m ago".
    public var matched: [String] = []

    public var removedBytes: Int64 { apps.flatMap(\.files).filter { !$0.reviewOnly }.reduce(0) { $0 + ($1.bytes ?? 0) } }

    public init(apps: [App] = [], matched: [String] = []) { self.apps = apps; self.matched = matched }

    public static func parse(_ raw: String, home: String = NSHomeDirectory()) -> MoleUninstallPreview {
        var p = MoleUninstallPreview()
        var inFiles = false
        for line in MoleOutput.plain(raw).components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !inFiles, let r = t.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                var name = String(t[r.upperBound...])
                if let bar = name.range(of: "  ") { name = String(name[..<bar.lowerBound]) }
                p.matched.append(name.trimmingCharacters(in: .whitespaces))
                continue
            }
            if t.hasPrefix("Files to be removed") { inFiles = true; continue }
            guard inFiles, !t.isEmpty else { continue }
            if t.hasPrefix("➤") || t.hasPrefix("====") { inFiles = false; continue }
            let indented = line.hasPrefix(" ") || line.hasPrefix("\t")
            // "Name , 392.3MB" or "/path , 4KB": the size follows the last " , ".
            func split(_ s: String) -> (String, Int64?) {
                guard let r = s.range(of: " , ", options: .backwards) else { return (s, nil) }
                return (String(s[..<r.lowerBound]), MoleOutput.bytes(String(s[r.upperBound...])))
            }
            var body = t
            if let sp = body.firstIndex(of: " "), !body.hasPrefix("/") { body = String(body[body.index(after: sp)...]) }
            if !indented {
                guard body.contains(" , ") else { continue }
                let (name, b) = split(body)
                p.apps.append(App(name: name, bytes: b, files: []))
            } else if !p.apps.isEmpty {
                var review = false
                if body.hasPrefix("Review only: ") { review = true; body = String(body.dropFirst("Review only: ".count)) }
                guard body.hasPrefix("/") || body.hasPrefix("~/") else { continue }
                var (path, b) = split(body)
                if path.hasPrefix("~/") { path = home + path.dropFirst() }
                p.apps[p.apps.count - 1].files.append(File(path: path, bytes: b, reviewOnly: review))
            }
        }
        return p
    }
}

/// Facts about an installed app that say whether it's worth removing.
public enum AppAdvice {
    public static let unusedDays = 90

    /// Days since the app was last opened, or since it was added when it never was.
    public static func idleDays(lastUsed: Date?, added: Date?, now: Date = Date()) -> Int? {
        guard let d = lastUsed ?? added else { return nil }
        return max(0, Int(now.timeIntervalSince(d) / 86400))
    }

    public static func isUnused(lastUsed: Date?, added: Date?, running: Bool, now: Date = Date()) -> Bool {
        guard !running, let days = idleDays(lastUsed: lastUsed, added: added, now: now) else { return false }
        return days >= unusedDays
    }

    /// "Not opened in 7 months", "Never opened (added 5 months ago)", "Opened today".
    public static func usage(lastUsed: Date?, added: Date?, running: Bool, now: Date = Date()) -> String {
        if running { return "Open now" }
        if let d = lastUsed {
            let days = max(0, Int(now.timeIntervalSince(d) / 86400))
            if days >= unusedDays { return "Not opened in \(span(days))" }
            if days == 0 { return "Opened today" }
            if days == 1 { return "Opened yesterday" }
            return "Opened \(span(days)) ago"
        }
        if let a = added {
            let days = max(0, Int(now.timeIntervalSince(a) / 86400))
            return days < 2 ? "Just added" : "Never opened · added \(span(days)) ago"
        }
        return "Never opened"
    }

    /// "5 days", "3 weeks", "7 months", "2 years".
    public static func span(_ days: Int) -> String {
        if days < 14 { return "\(days) day\(days == 1 ? "" : "s")" }
        if days < 60 { return "\(days / 7) weeks" }
        if days < 730 { return "\(days / 30) months" }
        return "\(days / 365) years"
    }

    /// Bigger and longer-idle apps first; running apps last.
    public static func score(lastUsed: Date?, added: Date?, bytes: Int64?, running: Bool, intel: Bool, now: Date = Date()) -> Double {
        if running { return -1 }
        let idle = Double(idleDays(lastUsed: lastUsed, added: added, now: now) ?? 0)
        let gb = Double(bytes ?? 0) / 1e9
        return idle / 30 * (1 + log2(1 + gb * 4)) + (intel ? 6 : 0)
    }
}

// MARK: Project junk

/// `mo purge --dry-run`: build output Mole would delete, "✓ [DRY RUN] ~/proj/node_modules, 278.5MB".
public struct MolePurgeList: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var path: String
        public var bytes: Int64?
        /// The folder the artifact belongs to: its parent, or the one above a hidden parent (".impeccable/build").
        public var project: String {
            var p = (path as NSString).deletingLastPathComponent
            while (p as NSString).lastPathComponent.hasPrefix("."), p.count > 1 { p = (p as NSString).deletingLastPathComponent }
            return p
        }
    }
    public var entries: [Entry] = []
    public var notes: [String] = []

    public static func parse(_ raw: String, home: String) -> MolePurgeList {
        var l = MolePurgeList()
        for line in MoleOutput.plain(raw).components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let r = t.range(of: "[DRY RUN] ") {
                var body = String(t[r.upperBound...])
                var bytes: Int64?
                if let c = body.range(of: ", ", options: .backwards), let b = MoleOutput.bytes(String(body[c.upperBound...])) {
                    bytes = b
                    body = String(body[..<c.lowerBound])
                }
                if body.hasPrefix("~/") { body = home + body.dropFirst() }
                guard body.hasPrefix("/") else { continue }
                l.entries.append(Entry(path: body, bytes: bytes))
            } else if t.hasPrefix("◎ ") {
                l.notes.append(String(t.dropFirst(2)))
            }
        }
        return l
    }

    /// How to get an artifact back: "npm install" for node_modules.
    public static func rebuildHint(_ name: String) -> String {
        switch name.lowercased() {
        case "node_modules": "Comes back with npm install"
        case "target": "Comes back with cargo build"
        case ".build": "Comes back with swift build"
        case "venv", ".venv", "env": "Recreate the virtual environment"
        case "pods": "Comes back with pod install"
        case ".gradle", "build": "Comes back on the next build"
        case ".next", ".nuxt", ".astro", ".svelte-kit", ".turbo", ".parcel-cache", ".angular": "The dev server recreates it"
        case "dist", "out": "Comes back on the next build"
        case "deriveddata": "Xcode recreates it"
        case "__pycache__", ".pytest_cache", ".mypy_cache": "Python recreates it"
        default: "Rebuildable"
        }
    }
}

// MARK: Optimize

/// `mo optimize` (or `--dry-run`): what each maintenance task found or did.
public struct MoleOptimizeReport: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var text: String
        /// ◎: something for you to look at.
        public var attention: Bool
    }
    public struct Task: Equatable, Sendable {
        public var name: String
        public var lines: [Line]
        /// It did (or would do) something, rather than finding all was well.
        public var acts: Bool {
            lines.contains { l in
                guard !l.attention else { return false }
                let s = l.text.lowercased()
                let calm = ["already", "no ", "healthy", "valid", "verified", "skipped", "clean", "optimal", "not available", "unchanged", "nothing"]
                return !calm.contains { s.contains($0) }
            }
        }
    }
    public var diagnosis: [String] = []
    public var tasks: [Task] = []
    public var summary: [String] = []

    public static func parse(_ raw: String) -> MoleOptimizeReport {
        var r = MoleOptimizeReport()
        var inDiagnosis = false, inSummary = false
        for line in MoleOutput.plain(raw).components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            if t.hasPrefix("====") { inSummary = !r.tasks.isEmpty; inDiagnosis = false; continue }
            if inSummary { r.summary.append(t); continue }
            if t.uppercased() == t, t.contains("DIAGNOSIS") { inDiagnosis = true; continue }
            if t.hasPrefix("➤ ") {
                inDiagnosis = false
                r.tasks.append(Task(name: String(t.dropFirst(2)), lines: []))
                continue
            }
            if inDiagnosis { r.diagnosis.append(t); continue }
            guard !r.tasks.isEmpty else { continue }
            let marks: [Character] = ["→", "◎", "✓", "✗", "⚠", "•"]
            guard let f = t.first, marks.contains(f) else { continue }
            let text = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
            r.tasks[r.tasks.count - 1].lines.append(Line(text: text, attention: f == "◎" || f == "✗" || f == "⚠"))
        }
        return r
    }

    /// "Would apply 4 optimizations" → 4.
    public var wouldApply: Int? {
        for s in summary { if let m = s.range(of: #"\d+(?= optimi)"#, options: .regularExpression) { return Int(s[m]) } }
        return nil
    }
}

/// Mole's list of optimize tasks: `_optimize_catalog_register id handler "Name" "Name" "What it does" true`.
public struct MoleOptimizeTask: Equatable, Sendable {
    public var id: String
    public var name: String
    public var detail: String

    /// Tasks that run admin commands, so macOS asks for a password.
    public static let needsPassword: Set<String> = [
        "system_maintenance", "network_optimization", "network_stack_optimize", "disk_permissions_repair",
        "spotlight_index_optimize", "periodic_maintenance", "disk_verify",
    ]

    public static func catalog(fromScript text: String) -> [MoleOptimizeTask] {
        let pattern = #"_optimize_catalog_register\s+([a-z0-9_]+)\s+\S+\s*\\\s*"([^"]*)"\s+"[^"]*"\s*\\\s*(?:"([^"]*)"|'([^']*)')"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            return MoleOptimizeTask(id: g(1) ?? "", name: g(2) ?? "", detail: g(3) ?? g(4) ?? "")
        }
    }
}

// MARK: Installers

/// Disk images and installer packages you've already used: Orbit's own search of the places installers collect.
public enum InstallerFinder {
    public static let extensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]

    public static func locations(home: String) -> [String] {
        [home + "/Downloads", home + "/Desktop", home + "/Documents", home + "/Public", home + "/Library/Downloads",
         "/Users/Shared", "/Users/Shared/Downloads", home + "/Library/Caches/Homebrew",
         home + "/Library/Mobile Documents/com~apple~CloudDocs/Downloads",
         home + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
         home + "/Library/Application Support/Telegram Desktop", home + "/Downloads/Telegram Desktop"]
    }

    /// "Downloads", "Desktop", "Homebrew", "iCloud", "Mail"…
    public static func source(of path: String, home: String) -> String {
        let table: [(String, String)] = [
            (home + "/Downloads/Telegram Desktop", "Telegram"), (home + "/Library/Application Support/Telegram Desktop", "Telegram"),
            (home + "/Downloads", "Downloads"), (home + "/Desktop", "Desktop"), (home + "/Documents", "Documents"),
            (home + "/Public", "Public"), (home + "/Library/Downloads", "Library"), (home + "/Library/Caches/Homebrew", "Homebrew"),
            (home + "/Library/Mobile Documents/com~apple~CloudDocs/Downloads", "iCloud"), (home + "/Library/Containers/com.apple.mail", "Mail"),
            ("/Users/Shared", "Shared"),
        ]
        return table.first { path == $0.0 || path.hasPrefix($0.0 + "/") }?.1 ?? "Other"
    }

    /// A ZIP is an installer when one of its first entries is an app, package or image.
    public static func isInstallerZip(entries: [String]) -> Bool {
        entries.prefix(50).contains { $0.range(of: #"\.(app|pkg|dmg|xip)(/|$)"#, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// Homebrew keeps downloads as "sha256--name--1.2.dmg": the readable part.
    public static func displayName(_ path: String) -> String {
        let n = (path as NSString).lastPathComponent
        if let r = n.range(of: #"^[0-9a-f]{64}--"#, options: .regularExpression) { return String(n[r.upperBound...]) }
        return n
    }

    private static let noise: Set<String> = ["mac", "macos", "osx", "universal", "arm64", "arm", "aarch64", "x64", "x86", "64", "amd64",
                                             "intel", "installer", "install", "setup", "latest", "release", "stable", "beta",
                                             "darwin", "apple", "silicon", "dmg", "pkg", "zip", "signed", "notarized", "full", "app"]

    /// "Google_Chrome-1.2.3-arm64.dmg" → "googlechrome": the name with versions and platform words taken out.
    public static func coreName(_ fileName: String) -> String {
        var n = (displayName(fileName) as NSString).deletingPathExtension
        if n.lowercased().hasSuffix(".tar") { n = String(n.dropLast(4)) }
        var tokens: [String] = []
        var cur = ""
        for ch in n.lowercased() {
            if ch.isLetter { cur.append(ch) } else {
                if !cur.isEmpty { tokens.append(cur) }
                cur = ""
                if ch.isNumber { tokens.append("#") }
            }
        }
        if !cur.isEmpty { tokens.append(cur) }
        // Stop at the first version number; drop platform words.
        var keep: [String] = []
        for t in tokens {
            if t == "#" { if !keep.isEmpty { break } else { continue } }
            if t.count == 1, t == "v" { continue }
            if noise.contains(t) { continue }
            keep.append(t)
        }
        return keep.joined()
    }

    /// The installed app an installer is for, when one matches by name.
    public static func installedApp(for fileName: String, appNames: [String]) -> String? {
        let core = coreName(fileName)
        guard core.count >= 3 else { return nil }
        for a in appNames {
            let compact = a.lowercased().filter { $0.isLetter || $0.isNumber }
            let letters = a.lowercased().filter(\.isLetter)
            if compact == core || letters == core { return a }
        }
        return nil
    }

    /// Every installer under the locations, at most `maxDepth` folders down. `zipEntries` lists a ZIP's contents.
    public static func scan(home: String, maxDepth: Int = 2, zipEntries: (String) -> [String]) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        var seen = Set<String>()
        func walk(_ dir: String, _ depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for n in names where !n.hasPrefix(".") {
                let p = dir + "/" + n
                guard let a = try? fm.attributesOfItem(atPath: p), let type = a[.type] as? FileAttributeType else { continue }
                if type == .typeDirectory {
                    let ext = (n as NSString).pathExtension.lowercased()
                    if depth < maxDepth, ext != "app", ext != "pkg", ext != "bundle", ext != "photoslibrary" { walk(p, depth + 1) }
                    continue
                }
                guard type == .typeRegular else { continue }
                let ext = (n as NSString).pathExtension.lowercased()
                let hit = extensions.contains(ext) || (ext == "zip" && isInstallerZip(entries: zipEntries(p)))
                if hit, seen.insert(p).inserted { out.append(p) }
            }
        }
        for l in locations(home: home) { walk(l, 1) }
        return out
    }
}

// MARK: Startup items

/// A launchd job: what starts by itself at login or in the background.
public struct StartupItem: Equatable, Sendable {
    public enum Domain: String, Sendable {
        /// ~/Library/LaunchAgents: yours to turn off.
        case user
        /// /Library/LaunchAgents: runs for everyone who logs in.
        case agent
        /// /Library/LaunchDaemons: runs as the system.
        case daemon
    }
    public var plist: String
    public var label: String
    public var program: String?
    public var domain: Domain
    public var runAtLoad: Bool
    public var keepAlive: Bool
    public var scheduled: Bool
    public var disabled: Bool
    /// The app the program sits inside, when there is one.
    public var appPath: String? {
        guard let p = program, let r = p.range(of: ".app/") else { return nil }
        return String(p[..<r.lowerBound]) + ".app"
    }
    /// Its program is gone: the app was removed and left this behind.
    public var broken: Bool

    public static func parse(_ dict: [String: Any], plist: String, domain: Domain, exists: (String) -> Bool) -> StartupItem? {
        guard let label = dict["Label"] as? String else { return nil }
        let program = (dict["Program"] as? String) ?? (dict["ProgramArguments"] as? [String])?.first
        let keep: Bool = {
            if let b = dict["KeepAlive"] as? Bool { return b }
            return dict["KeepAlive"] is [String: Any]
        }()
        let scheduled = dict["StartInterval"] != nil || dict["StartCalendarInterval"] != nil
        // Only an absolute program can be checked; a bare command name is found on PATH by launchd.
        let broken = program.map { $0.hasPrefix("/") && !exists($0) } ?? false
        return StartupItem(plist: plist, label: label, program: program, domain: domain, runAtLoad: dict["RunAtLoad"] as? Bool ?? false,
                           keepAlive: keep, scheduled: scheduled, disabled: dict["Disabled"] as? Bool ?? false, broken: broken)
    }

    public static func scan(home: String) -> [StartupItem] {
        let fm = FileManager.default
        var out: [StartupItem] = []
        for (dir, domain) in [(home + "/Library/LaunchAgents", Domain.user), ("/Library/LaunchAgents", .agent), ("/Library/LaunchDaemons", .daemon)] {
            for n in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where n.hasSuffix(".plist") {
                let p = dir + "/" + n
                guard let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
                      let dict = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
                      let item = parse(dict, plist: p, domain: domain, exists: { fm.fileExists(atPath: $0) }) else { continue }
                // Apple's own jobs aren't startup items you manage.
                if item.label.hasPrefix("com.apple.") { continue }
                out.append(item)
            }
        }
        return out
    }
}
