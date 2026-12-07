import Foundation

// Rewind: what you worked on, from the dates Spotlight already keeps for every file (created, changed,
// last opened, added). Nothing is recorded; this turns those dates into a timeline of work sessions
// and answers plain questions about it ("the pdf I downloaded last week").

public enum WorkAction: String, Codable, Sendable, CaseIterable {
    case created, edited, opened, downloaded, added

    public var verb: String {
        switch self {
        case .created: "created"
        case .edited: "edited"
        case .opened: "opened"
        case .downloaded: "downloaded"
        case .added: "added"
        }
    }
    public var symbol: String {
        switch self {
        case .created: "plus.circle.fill"
        case .edited: "pencil.circle.fill"
        case .opened: "eye.circle.fill"
        case .downloaded: "arrow.down.circle.fill"
        case .added: "tray.and.arrow.down.fill"
        }
    }
}

public enum WorkKind: String, Codable, Sendable, CaseIterable {
    case pdf, image, raw, video, audio, document, spreadsheet, presentation, code, archive, app, other

    public var plural: String {
        switch self {
        case .pdf: "PDFs"
        case .image: "images"
        case .raw: "raw photos"
        case .video: "videos"
        case .audio: "audio"
        case .document: "documents"
        case .spreadsheet: "spreadsheets"
        case .presentation: "presentations"
        case .code: "code"
        case .archive: "archives"
        case .app: "apps"
        case .other: "files"
        }
    }

    private static let byExt: [String: WorkKind] = {
        var m: [String: WorkKind] = ["pdf": .pdf]
        for e in ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "bmp", "psd", "svg", "avif"] { m[e] = .image }
        for e in ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq"] { m[e] = .raw }
        for e in ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mts", "braw", "r3d"] { m[e] = .video }
        for e in ["mp3", "m4a", "wav", "aiff", "aif", "flac", "aac", "ogg", "caf"] { m[e] = .audio }
        for e in ["doc", "docx", "pages", "rtf", "txt", "md", "odt", "rtfd", "epub"] { m[e] = .document }
        for e in ["xls", "xlsx", "numbers", "csv", "tsv", "ods"] { m[e] = .spreadsheet }
        for e in ["ppt", "pptx", "key", "odp"] { m[e] = .presentation }
        for e in ["swift", "py", "js", "ts", "tsx", "jsx", "rb", "go", "rs", "c", "h", "m", "mm", "cpp", "hpp", "java", "kt", "sh", "zsh",
                  "json", "yml", "yaml", "toml", "html", "css", "scss", "lua", "sql", "php", "plist", "xml", "vue", "svelte"] { m[e] = .code }
        for e in ["zip", "dmg", "pkg", "tar", "gz", "tgz", "7z", "rar", "xz", "bz2", "iso"] { m[e] = .archive }
        m["app"] = .app
        return m
    }()

    public static func of(_ path: String) -> WorkKind {
        let ext = (path as NSString).pathExtension.lowercased()
        return byExt[ext] ?? .other
    }
}

/// The dates Spotlight keeps for one file.
public struct WorkFile: Sendable {
    public var path: String
    public var created: Date?
    public var modified: Date?
    public var lastUsed: Date?
    public var added: Date?
    /// Where it was downloaded from (a host name).
    public var source: String?
    /// In iCloud Drive or a cloud provider's folder, where "added" means "synced".
    public var cloud = false

    public init(path: String, created: Date? = nil, modified: Date? = nil, lastUsed: Date? = nil, added: Date? = nil, source: String? = nil, cloud: Bool = false) {
        self.path = path; self.created = created; self.modified = modified; self.lastUsed = lastUsed; self.added = added; self.source = source; self.cloud = cloud
    }
}

public struct WorkEvent: Sendable, Equatable, Hashable {
    public var path: String
    public var date: Date
    public var action: WorkAction
    public var kind: WorkKind
    public var source: String?
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, date: Date, action: WorkAction, kind: WorkKind? = nil, source: String? = nil) {
        self.path = path; self.date = date; self.action = action; self.kind = kind ?? WorkKind.of(path); self.source = source
    }
}

/// A stretch of work in one project: events no more than a gap apart.
public struct WorkSession: Sendable, Equatable {
    /// The project folder ("~/Claude/orbit", "~/Downloads").
    public var root: String
    public var name: String
    public var events: [WorkEvent]
    public var start: Date { events.map(\.date).min() ?? .distantPast }
    public var end: Date { events.map(\.date).max() ?? .distantPast }

    /// Each file once, most recently touched first.
    public var files: [WorkEvent] {
        var seen = Set<String>(), out: [WorkEvent] = []
        for e in events.sorted(by: { $0.date > $1.date }) where seen.insert(e.path).inserted { out.append(e) }
        return out
    }

    /// How many distinct files each action touched.
    public var counts: [(WorkAction, Int)] {
        WorkAction.allCases.compactMap { a in
            let n = Set(events.filter { $0.action == a }.map(\.path)).count
            return n > 0 ? (a, n) : nil
        }
    }
}

public enum Rewind {
    /// Folders that are machinery, not work: build output, dependencies, caches, app data.
    private static let noise: Set<String> = ["node_modules", "DerivedData", "build", "dist", "Pods", "__pycache__", "venv", "Caches", "coverage", "out"]
    private static let packages: Set<String> = ["app", "photoslibrary", "lrlibrary", "lrdata", "lrcat-data", "tvlibrary", "musiclibrary", "framework",
                                                "bundle", "xcodeproj", "xcworkspace", "imovielibrary", "fcpbundle", "logicx", "band", "plugin", "kext"]

    /// Whether a path is noise rather than something a person worked on.
    public static func skip(_ path: String, home: String) -> Bool {
        let rel = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : path
        let comps = rel.split(separator: "/")
        guard let file = comps.last else { return true }
        if file.hasPrefix(".") || file.hasPrefix("~$") || file == "Icon\r" { return true }
        let ext = (String(file) as NSString).pathExtension.lowercased()
        // Launching an app isn't working on a file.
        if ["tmp", "lock", "log", "crdownload", "download", "part", "swp", "ds_store", "app"].contains(ext) { return true }
        if comps.first == "Applications" { return true }
        if comps.first == "Library" {
            // Only the cloud folders in Library hold a person's files.
            let cloud = rel.hasPrefix("Library/Mobile Documents/com~apple~CloudDocs/") || rel.hasPrefix("Library/CloudStorage/")
            if !cloud { return true }
        }
        for c in comps.dropLast() {
            if c.hasPrefix(".") || noise.contains(String(c)) { return true }
            let e = (String(c) as NSString).pathExtension.lowercased()
            if !e.isEmpty, packages.contains(e) { return true }
        }
        return false
    }

    /// What happened to a file since a date, from its dates. Close dates count once (a download is also "created").
    public static func events(for f: WorkFile, home: String, since: Date) -> [WorkEvent] {
        func near(_ a: Date?, _ b: Date?) -> Bool { guard let a, let b else { return false }; return abs(a.timeIntervalSince(b)) < 120 }
        func recent(_ d: Date?) -> Bool { (d ?? .distantPast) >= since }
        var out: [WorkEvent] = []
        let inDownloads = f.path.hasPrefix(home + "/Downloads/")
        var downloaded: Date?
        if !f.cloud, recent(f.added), inDownloads || f.source != nil {
            downloaded = f.added
            out.append(WorkEvent(path: f.path, date: f.added!, action: .downloaded, source: f.source))
        }
        var created: Date?
        if recent(f.created), !near(f.created, downloaded) {
            created = f.created
            out.append(WorkEvent(path: f.path, date: f.created!, action: .created))
        }
        if recent(f.modified), !near(f.modified, created), !near(f.modified, downloaded), !near(f.modified, f.created) {
            out.append(WorkEvent(path: f.path, date: f.modified!, action: .edited))
        }
        if recent(f.lastUsed), !near(f.lastUsed, f.modified), !near(f.lastUsed, downloaded), !near(f.lastUsed, created) {
            out.append(WorkEvent(path: f.path, date: f.lastUsed!, action: .opened))
        }
        // Copied or moved in from elsewhere: arrived lately, but made and changed long before.
        if out.isEmpty, !f.cloud, recent(f.added), !near(f.added, f.modified) {
            out.append(WorkEvent(path: f.path, date: f.added!, action: .added))
        }
        return out
    }

    /// The project a file belongs to: two folders deep from home ("~/Claude/orbit"), or the folder itself for
    /// Downloads and Desktop; the same inside iCloud Drive and cloud folders.
    public static func project(for path: String, home: String) -> String {
        var base = home
        var rel: [Substring]
        if path.hasPrefix(home + "/") {
            rel = path.dropFirst(home.count + 1).split(separator: "/")
        } else {
            let comps = path.split(separator: "/")
            let n = comps.first == "Volumes" ? 2 : 1
            base = "/" + comps.prefix(n).joined(separator: "/")
            rel = Array(comps.dropFirst(n))
        }
        if rel.count > 3, rel[0] == "Library", rel[1] == "Mobile Documents" {
            base += "/Library/Mobile Documents/" + rel[2]
            rel = Array(rel.dropFirst(3))
        } else if rel.count > 3, rel[0] == "Library", rel[1] == "CloudStorage" {
            base += "/Library/CloudStorage/" + rel[2]
            rel = Array(rel.dropFirst(3))
        }
        let dirs = rel.dropLast()
        guard let first = dirs.first else { return base }
        if base == home, ["Downloads", "Desktop"].contains(first) { return base + "/" + first }
        return base + "/" + dirs.prefix(2).joined(separator: "/")
    }

    /// A project's name: its folder, or "iCloud Drive" and the like for the cloud roots.
    public static func name(of root: String, home: String) -> String {
        if root == home { return "Home" }
        if root.hasSuffix("/com~apple~CloudDocs") { return "iCloud Drive" }
        if root.hasPrefix(home + "/Library/CloudStorage/"), root.split(separator: "/").count == home.split(separator: "/").count + 3 {
            return String((root as NSString).lastPathComponent.split(separator: "-").first ?? "Cloud")
        }
        return (root as NSString).lastPathComponent
    }

    /// Events grouped into sessions: by project, split where nothing happened for `gap`.
    public static func sessions(_ events: [WorkEvent], home: String, gap: TimeInterval = 45 * 60) -> [WorkSession] {
        var byRoot: [String: [WorkEvent]] = [:]
        for e in events { byRoot[project(for: e.path, home: home), default: []].append(e) }
        var out: [WorkSession] = []
        for (root, evs) in byRoot {
            var cur: [WorkEvent] = []
            for e in evs.sorted(by: { $0.date < $1.date }) {
                if let last = cur.last, e.date.timeIntervalSince(last.date) > gap {
                    out.append(WorkSession(root: root, name: name(of: root, home: home), events: cur))
                    cur = []
                }
                cur.append(e)
            }
            if !cur.isEmpty { out.append(WorkSession(root: root, name: name(of: root, home: home), events: cur)) }
        }
        return out.sorted { $0.end > $1.end }
    }

    /// The site a download came from, from Spotlight's "where from" list (the page, else the file's own address).
    public static func host(_ whereFroms: [String]) -> String? {
        for s in whereFroms.reversed() + whereFroms {
            if let h = URL(string: s)?.host, !h.isEmpty {
                return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
            }
        }
        return nil
    }
}

// MARK: - Asking

/// A plain question about past work, understood without a network or a model:
/// "the invoice pdf I downloaded from comcast last week", "photos from saturday", "what I edited yesterday afternoon".
public struct RewindQuery: Equatable, Sendable {
    public var from: Date?
    public var to: Date?
    /// Hours of the day (0…23), for "morning", "afternoon"…
    public var hours: ClosedRange<Int>?
    public var kinds: Set<WorkKind> = []
    public var actions: Set<WorkAction> = []
    /// Words to find in the name, folder or download site.
    public var words: [String] = []
    /// How the time was said, for the summary ("last week").
    public var when: String?

    public init() {}
    public var isEmpty: Bool { from == nil && to == nil && hours == nil && kinds.isEmpty && actions.isEmpty && words.isEmpty }

    private static let stop: Set<String> = ["the", "a", "an", "i", "my", "me", "that", "which", "from", "in", "on", "at", "of", "for", "with", "was", "were",
                                            "what", "did", "do", "does", "files", "file", "stuff", "things", "show", "find", "where", "is", "it", "and", "or",
                                            "to", "some", "any", "all", "ive", "had", "have", "been", "get", "got", "about", "around", "during", "this",
                                            "last", "past", "ago", "there", "those", "these", "one", "ones", "when", "by", "us", "we", "you", "be", "go",
                                            "back", "earlier", "sometime", "time", "pm", "am"]
    private static let kindWords: [String: [WorkKind]] = [
        "pdf": [.pdf], "pdfs": [.pdf],
        "photo": [.image, .raw], "photos": [.image, .raw], "image": [.image], "images": [.image], "picture": [.image, .raw], "pictures": [.image, .raw],
        "pic": [.image], "pics": [.image], "screenshot": [.image], "screenshots": [.image], "jpg": [.image], "jpeg": [.image], "png": [.image],
        "raw": [.raw], "raws": [.raw],
        "video": [.video], "videos": [.video], "movie": [.video], "movies": [.video], "clip": [.video], "clips": [.video], "footage": [.video],
        "audio": [.audio], "song": [.audio], "songs": [.audio], "music": [.audio], "recording": [.audio], "recordings": [.audio],
        "doc": [.document], "docs": [.document], "document": [.document, .pdf], "documents": [.document, .pdf], "word": [.document], "notes": [.document],
        "spreadsheet": [.spreadsheet], "spreadsheets": [.spreadsheet], "sheet": [.spreadsheet], "sheets": [.spreadsheet], "excel": [.spreadsheet],
        "csv": [.spreadsheet], "numbers": [.spreadsheet],
        "presentation": [.presentation], "presentations": [.presentation], "slides": [.presentation], "deck": [.presentation],
        "keynote": [.presentation], "powerpoint": [.presentation],
        "code": [.code], "source": [.code], "script": [.code], "scripts": [.code],
        "zip": [.archive], "zips": [.archive], "archive": [.archive], "archives": [.archive], "dmg": [.archive], "installer": [.archive], "installers": [.archive],
        "app": [.app], "apps": [.app],
    ]
    /// Kind words that also name files ("Screenshot 2026-…").
    private static let keepAsWord: Set<String> = ["screenshot", "screenshots", "notes"]
    private static let actionWords: [String: WorkAction] = [
        "downloaded": .downloaded, "download": .downloaded, "downloads": .downloaded,
        "edited": .edited, "edit": .edited, "changed": .edited, "modified": .edited, "wrote": .edited, "written": .edited, "updated": .edited,
        "working": .edited, "worked": .edited, "work": .edited,
        "opened": .opened, "open": .opened, "viewed": .opened, "read": .opened, "watched": .opened, "looked": .opened, "used": .opened,
        "created": .created, "made": .created, "new": .created, "started": .created, "exported": .created, "saved": .created,
        "added": .added, "copied": .added, "moved": .added, "imported": .added,
    ]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let parts: [String: ClosedRange<Int>] = ["morning": 5...11, "afternoon": 12...16, "evening": 17...21, "night": 20...23, "tonight": 20...23, "lunch": 11...13]

    /// 1…12 for a month's name or its short form ("nov", "sept"). "May" counts only after "in".
    private static func month(_ t: String, after prev: String) -> Int? {
        if t == "may" { return prev == "in" ? 5 : nil }
        if let i = months.firstIndex(of: t) { return i + 1 }
        let short = ["jan": 1, "feb": 2, "apr": 4, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12]
        return short[t]
    }

    public static func parse(_ text: String, now: Date = Date(), calendar cal: Calendar = .current) -> RewindQuery {
        var q = RewindQuery()
        let tokens = text.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let today = cal.startOfDay(for: now)
        func day(_ offset: Int) -> Date { cal.date(byAdding: .day, value: offset, to: today)! }
        func setDays(_ a: Date, _ b: Date, _ label: String) { q.from = a; q.to = b; q.when = label }
        func number(_ s: String) -> Int? {
            if let n = Int(s) { return n }
            return ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "few": 3, "couple": 2, "several": 4][s]
        }
        func unitDays(_ s: String) -> Int? {
            switch s {
            case "day", "days": 1
            case "week", "weeks": 7
            case "month", "months": 30
            case "year", "years": 365
            default: nil
            }
        }
        func weekStart(_ d: Date) -> Date { cal.dateInterval(of: .weekOfYear, for: d)!.start }
        func pastWeekday(_ w: Int, strictlyBefore: Bool) -> Date {
            var d = today
            while cal.component(.weekday, from: d) != w + 1 || (strictlyBefore && d == today) { d = cal.date(byAdding: .day, value: -1, to: d)! }
            return d
        }

        var i = 0
        while i < tokens.count {
            let t = tokens[i], next = i + 1 < tokens.count ? tokens[i + 1] : ""
            let afterNext = i + 2 < tokens.count ? tokens[i + 2] : ""
            switch t {
            case "today":
                setDays(today, day(1), "today")
            case "yesterday":
                setDays(day(-1), today, "yesterday")
            case "tonight":
                setDays(today, day(1), "tonight"); q.hours = parts["tonight"]
            case "recently", "lately", "recent":
                setDays(day(-6), day(1), "in the last week")
            case "this" where next == "week":
                setDays(weekStart(today), day(1), "this week"); i += 1
            case "this" where next == "month":
                setDays(cal.dateInterval(of: .month, for: today)!.start, day(1), "this month"); i += 1
            case "this" where parts[next] != nil:
                setDays(today, day(1), "this " + next); q.hours = parts[next]; i += 1
            case "last" where next == "night":
                setDays(day(-1), today, "last night"); q.hours = parts["night"]; i += 1
            case "last" where next == "week":
                let s = cal.date(byAdding: .day, value: -7, to: weekStart(today))!
                setDays(s, weekStart(today), "last week"); i += 1
            case "last" where next == "month":
                let thisMonth = cal.dateInterval(of: .month, for: today)!.start
                setDays(cal.date(byAdding: .month, value: -1, to: thisMonth)!, thisMonth, "last month"); i += 1
            case "last" where weekdays.contains(next), "past" where weekdays.contains(next):
                let d = pastWeekday(weekdays.firstIndex(of: next)!, strictlyBefore: true)
                setDays(d, cal.date(byAdding: .day, value: 1, to: d)!, "last " + next.capitalized); i += 1
            case "last" where number(next) != nil && unitDays(afterNext) != nil, "past" where number(next) != nil && unitDays(afterNext) != nil:
                let n = number(next)! * unitDays(afterNext)!
                setDays(day(-(n - 1)), day(1), "in the last \(next) \(afterNext)"); i += 2
            case "last" where unitDays(next) != nil, "past" where unitDays(next) != nil:
                let n = unitDays(next)!
                setDays(day(-(n - 1)), day(1), "in the last " + next); i += 1
            case _ where number(t) != nil && unitDays(next) != nil && afterNext == "ago":
                let n = number(t)!, u = unitDays(next)!
                if u == 1 { let d = day(-n); setDays(d, day(-n + 1), "\(t) \(next) ago") }
                else { setDays(day(-n * u - 3), day(-n * u + 4), "about \(t) \(next) ago") }
                i += 2
            case _ where weekdays.contains(t):
                let d = pastWeekday(weekdays.firstIndex(of: t)!, strictlyBefore: false)
                setDays(d, cal.date(byAdding: .day, value: 1, to: d)!, t.capitalized)
            case _ where month(t, after: i > 0 ? tokens[i - 1] : "") != nil:
                let m = month(t, after: i > 0 ? tokens[i - 1] : "")!
                var comps = cal.dateComponents([.year], from: today)
                comps.month = m; comps.day = 1
                var start = cal.date(from: comps)!
                if start > today { start = cal.date(byAdding: .year, value: -1, to: start)! }
                setDays(start, cal.date(byAdding: .month, value: 1, to: start)!, "in " + months[m - 1].capitalized)
            case _ where parts[t] != nil:
                // A time of day on its own means that part of any day.
                q.hours = parts[t]
            case "worked" where next == "on", "work" where next == "on", "working" where next == "on":
                q.actions.insert(.edited); i += 1
            case "looked" where next == "at":
                q.actions.insert(.opened); i += 1
            default:
                if let k = kindWords[t] {
                    q.kinds.formUnion(k)
                    if keepAsWord.contains(t) { q.words.append(t.hasSuffix("s") ? String(t.dropLast()) : t) }
                } else if let a = actionWords[t] {
                    q.actions.insert(a)
                } else if !stop.contains(t), t.count > 1 || Int(t) != nil {
                    q.words.append(t)
                }
            }
            i += 1
        }
        return q
    }

    /// Whether an event answers the question. `folder` is where the file sits, for words like "orbit".
    public func matches(_ e: WorkEvent, calendar cal: Calendar = .current) -> Bool {
        if let from, e.date < from { return false }
        if let to, e.date >= to { return false }
        if let hours, !hours.contains(cal.component(.hour, from: e.date)) { return false }
        if !kinds.isEmpty, !kinds.contains(e.kind) { return false }
        if !actions.isEmpty, !actions.contains(e.action) { return false }
        guard !words.isEmpty else { return true }
        let hay = (e.path + " " + (e.source ?? "")).lowercased()
        return words.allSatisfy { w in hay.contains(w) || (w.count > 3 && w.hasSuffix("s") && hay.contains(String(w.dropLast()))) }
    }

    /// "PDFs downloaded last week, with “invoice”".
    public var summary: String {
        var s = kinds.isEmpty ? "Files" : WorkKind.allCases.filter { kinds.contains($0) && !($0 == .raw && kinds.contains(.image)) }
            .map(\.plural).joined(separator: " and ").capitalizedFirst
        if !actions.isEmpty { s += " you " + WorkAction.allCases.filter { actions.contains($0) }.map(\.verb).joined(separator: " or ") }
        if let when { s += " " + when }
        // "this afternoon", "tonight" and "last night" already say the time of day.
        let saysPart = ["morning", "afternoon", "evening", "night"].contains { (when ?? "").contains($0) }
        if let hours, !saysPart {
            let part = ["morning", "afternoon", "evening", "night"].first { RewindQuery.parts[$0] == hours } ?? "\(hours.lowerBound):00–\(hours.upperBound + 1):00"
            s += (part.first?.isNumber == true ? " between " : " in the ") + part
        }
        if !words.isEmpty { s += " matching " + words.map { "“\($0)”" }.joined(separator: ", ") }
        return s
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
