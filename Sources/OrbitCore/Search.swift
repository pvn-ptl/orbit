import Foundation

/// An advanced search: filter cards joined by AND or OR.
public struct SearchSpec: Codable, Equatable, Sendable {
    public enum Join: String, Codable, Sendable { case all, any }
    public var join: Join
    public var filters: [SearchFilter]
    public init(join: Join = .all, filters: [SearchFilter] = [SearchFilter()]) { self.join = join; self.filters = filters }

    public func matches(_ item: FileItem, now: Date = Date()) -> Bool {
        let active = filters.filter(\.isActive)
        guard !active.isEmpty else { return true }
        return join == .all ? active.allSatisfy { $0.matches(item, now: now) } : active.contains { $0.matches(item, now: now) }
    }
}

public struct SearchFilter: Codable, Equatable, Identifiable, Sendable {
    public enum Field: String, Codable, CaseIterable, Sendable {
        case name, kind, modified, created, accessed, size
        public var title: String {
            switch self {
            case .name: "Name"
            case .kind: "Kind"
            case .modified: "Date Modified"
            case .created: "Date Created"
            case .accessed: "Date Accessed"
            case .size: "Size"
            }
        }
    }

    public enum Op: String, Codable, Sendable {
        // name
        case contains, notContains, is_, beginsWith, endsWith, matchesRegex
        // dates
        case withinDays, olderThanDays, after, before
        // size
        case greaterThan, lessThan
        // kind
        case isKind, isNotKind
        public var title: String {
            switch self {
            case .contains: "contains"
            case .notContains: "doesn't contain"
            case .is_: "is"
            case .beginsWith: "begins with"
            case .endsWith: "ends with"
            case .matchesRegex: "matches pattern"
            case .withinDays: "within the last (days)"
            case .olderThanDays: "older than (days)"
            case .after: "after"
            case .before: "before"
            case .greaterThan: "greater than"
            case .lessThan: "less than"
            case .isKind: "is"
            case .isNotKind: "is not"
            }
        }
    }

    /// Kinds offered by the Kind filter.
    public static let kinds = ["Folder", "Image", "Movie", "Music", "PDF", "Document", "Text", "Code", "Archive", "Application", "Spreadsheet", "Presentation"]

    public var id: UUID
    public var field: Field
    public var op: Op
    public var text: String
    public var number: Double
    public var date: Date

    public init(id: UUID = UUID(), field: Field = .name, op: Op = .contains, text: String = "", number: Double = 7, date: Date = Date()) {
        self.id = id; self.field = field; self.op = op; self.text = text; self.number = number; self.date = date
    }

    public static func ops(for f: Field) -> [Op] {
        switch f {
        case .name: [.contains, .notContains, .is_, .beginsWith, .endsWith, .matchesRegex]
        case .kind: [.isKind, .isNotKind]
        case .modified, .created, .accessed: [.withinDays, .olderThanDays, .after, .before]
        case .size: [.greaterThan, .lessThan]
        }
    }

    public var isActive: Bool {
        switch field {
        case .name: !text.isEmpty
        default: true
        }
    }

    public func matches(_ item: FileItem, now: Date = Date()) -> Bool {
        switch field {
        case .name:
            let n = item.name
            switch op {
            case .contains: return n.localizedCaseInsensitiveContains(text)
            case .notContains: return !n.localizedCaseInsensitiveContains(text)
            case .is_: return n.caseInsensitiveCompare(text) == .orderedSame
            case .beginsWith: return n.lowercased().hasPrefix(text.lowercased())
            case .endsWith: return n.lowercased().hasSuffix(text.lowercased())
            case .matchesRegex: return (try? NSRegularExpression(pattern: text, options: .caseInsensitive))
                .map { $0.firstMatch(in: n, range: NSRange(n.startIndex..., in: n)) != nil } ?? false
            default: return true
            }
        case .kind:
            let hit = SearchFilter.kindMatches(item, text)
            return op == .isNotKind ? !hit : hit
        case .modified, .created, .accessed:
            let d: Date? = field == .modified ? item.modified : field == .created ? item.created : item.accessed
            guard let d else { return false }
            switch op {
            case .withinDays: return now.timeIntervalSince(d) <= number * 86400
            case .olderThanDays: return now.timeIntervalSince(d) > number * 86400
            case .after: return d > date
            case .before: return d < date
            default: return true
            }
        case .size:
            guard let s = item.size else { return false }
            return op == .greaterThan ? Double(s) > number : Double(s) < number
        }
    }

    static func kindMatches(_ item: FileItem, _ kind: String) -> Bool {
        let ext = item.url.pathExtension.lowercased()
        switch kind {
        case "Folder": return item.isFolder
        case "Application": return ext == "app"
        case "Image": return ["jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "raw", "cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "svg", "psd"].contains(ext)
        case "Movie": return ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mts", "m2ts", "3gp"].contains(ext)
        case "Music": return ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "alac", "ogg", "opus"].contains(ext)
        case "PDF": return ext == "pdf"
        case "Document": return ["doc", "docx", "pages", "rtf", "odt", "epub", "pdf"].contains(ext)
        case "Text": return ["txt", "md", "markdown", "rtf", "log", "csv"].contains(ext)
        case "Code": return ["swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "cpp", "m", "go", "rs", "rb", "java", "kt", "sh", "json", "yaml", "yml", "html", "css"].contains(ext)
        case "Archive": return ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg"].contains(ext)
        case "Spreadsheet": return ["xls", "xlsx", "numbers", "csv", "ods"].contains(ext)
        case "Presentation": return ["ppt", "pptx", "key", "odp"].contains(ext)
        default: return item.kind.localizedCaseInsensitiveContains(kind)
        }
    }
}

/// Walks a folder tree on a background thread and reports matches in batches.
public final class FolderSearch: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public private(set) var scanned = 0
    public private(set) var found = 0

    public init() {}

    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// Plain search: names containing `text` (case-insensitive) or, with `spec`, the advanced filters.
    /// Calls `batch` every ~0.12 s with new results, then `done`.
    public func run(in root: URL, text: String, spec: SearchSpec?, options: ListingOptions,
                    list: ((URL) throws -> [FileItem])? = nil,
                    batch: @escaping ([FileItem], Int) -> Void, done: @escaping (Int) -> Void) {
        let query = SearchQuery.parse(text)
        var pending: [FileItem] = []
        var lastFlush = Date()
        var queue: [URL] = [root]
        let now = Date()
        while let dir = queue.popLast() {
            if isCancelled { break }
            guard let items = try? (list?(dir) ?? DirectoryLoader.list(dir, options: options)) else { continue }
            for it in items {
                scanned += 1
                if it.isDirectory && !it.isPackage && !it.isSymlink { queue.insert(it.url, at: 0) }
                var hit: Bool
                if let spec {
                    hit = spec.matches(it, now: now)
                    if hit, !query.isEmpty { hit = query.spec != nil || !query.words.isEmpty ? query.matches(it, now: now) : true }
                } else {
                    hit = query.matches(it, now: now)
                }
                if hit { pending.append(it); found += 1 }
            }
            if Date().timeIntervalSince(lastFlush) > 0.12, !pending.isEmpty || scanned % 500 == 0 {
                batch(pending, scanned)
                pending = []
                lastFlush = Date()
            }
        }
        if !pending.isEmpty { batch(pending, scanned) }
        done(found)
    }
}

/// The search field's little language: plain words match names; tokens add filters.
///
///     invoice kind:pdf size:>2mb modified:<7d ext:png "exact phrase"
///
/// Tokens: kind: (or k:), ext:, size:>N / size:<N (kb, mb, gb), modified:/created: <Nd (within) or >Nd (older),
/// with h, d, w, m, y units. `-word` excludes names containing word.
public struct SearchQuery: Equatable, Sendable {
    public var words: [String] = []
    public var excluded: [String] = []
    public var spec: SearchSpec?

    public init() {}

    public var isEmpty: Bool { words.isEmpty && excluded.isEmpty && spec == nil }

    public static func parse(_ text: String) -> SearchQuery {
        var q = SearchQuery()
        var filters: [SearchFilter] = []
        for raw in tokenize(text) {
            let lower = raw.lowercased()
            if lower.hasPrefix("-"), lower.count > 1, !lower.contains(":") { q.excluded.append(String(lower.dropFirst())); continue }
            guard let colon = lower.firstIndex(of: ":"), colon != lower.startIndex else { q.words.append(lower); continue }
            let key = String(lower[..<colon]), value = String(raw[raw.index(after: colon)...])
            guard !value.isEmpty else { q.words.append(lower); continue }
            switch key {
            case "kind", "k", "type":
                let k = SearchFilter.kinds.first { $0.lowercased().hasPrefix(value.lowercased()) } ?? value.capitalized
                filters.append(SearchFilter(field: .kind, op: .isKind, text: k))
            case "ext", "e":
                filters.append(SearchFilter(field: .name, op: .endsWith, text: "." + value.trimmingCharacters(in: CharacterSet(charactersIn: "."))))
            case "size", "s":
                if let (op, n) = comparison(value), let bytes = bytes(n) {
                    filters.append(SearchFilter(field: .size, op: op == ">" ? .greaterThan : .lessThan, number: bytes))
                } else { q.words.append(lower) }
            case "modified", "mod", "m", "created", "c", "accessed", "opened":
                let field: SearchFilter.Field = key.hasPrefix("c") ? .created : key.hasPrefix("a") || key == "opened" ? .accessed : .modified
                if let (op, n) = comparison(value), let days = days(n) {
                    filters.append(SearchFilter(field: field, op: op == "<" ? .withinDays : .olderThanDays, number: days))
                } else if let d = days(value) {
                    filters.append(SearchFilter(field: field, op: .withinDays, number: d))
                } else { q.words.append(lower) }
            default:
                q.words.append(lower)
            }
        }
        if !filters.isEmpty { q.spec = SearchSpec(join: .all, filters: filters) }
        return q
    }

    public func matches(_ item: FileItem, now: Date = Date()) -> Bool {
        let n = item.name.lowercased()
        guard words.allSatisfy({ n.contains($0) }), !excluded.contains(where: { n.contains($0) }) else { return false }
        if let spec { return spec.matches(item, now: now) }
        return !words.isEmpty
    }

    /// Splits on spaces, keeping "quoted phrases" together.
    static func tokenize(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        for ch in s {
            if ch == "\"" { quoted.toggle(); continue }
            if ch == " " && !quoted { if !cur.isEmpty { out.append(cur) }; cur = ""; continue }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func comparison(_ v: String) -> (Character, String)? {
        guard let f = v.first, f == ">" || f == "<" else { return nil }
        return (f, String(v.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "=")))
    }

    static func bytes(_ v: String) -> Double? {
        let s = v.lowercased()
        let units: [(String, Double)] = [("tb", 1e12), ("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("t", 1e12), ("g", 1e9), ("m", 1e6), ("k", 1e3), ("b", 1)]
        for (u, m) in units where s.hasSuffix(u) { return Double(s.dropLast(u.count)).map { $0 * m } }
        return Double(s)
    }

    static func days(_ v: String) -> Double? {
        let s = v.lowercased()
        let units: [(String, Double)] = [("h", 1.0 / 24), ("d", 1), ("w", 7), ("m", 30), ("y", 365)]
        for (u, m) in units where s.hasSuffix(u) { return Double(s.dropLast(u.count)).map { $0 * m } }
        if s == "today" { return 1 }
        if s == "week" { return 7 }
        return Double(s)
    }

    /// Ranks a hit: exact name, then prefix, then word start, then anywhere; shallower and newer first.
    public func score(_ item: FileItem, depth: Int) -> Double {
        let n = item.name.lowercased()
        var s = 0.0
        for w in words {
            if n == w || (n as NSString).deletingPathExtension == w { s += 100 }
            else if n.hasPrefix(w) { s += 60 }
            else if n.range(of: w).map({ r in r.lowerBound == n.startIndex || !n[n.index(before: r.lowerBound)].isLetter }) == true { s += 40 }
            else { s += 10 }
        }
        s -= Double(depth) * 3
        if let m = item.modified { s += max(0, 10 - Date().timeIntervalSince(m) / 86400 / 30) }
        if item.isFolder { s += 2 }
        return s
    }
}
