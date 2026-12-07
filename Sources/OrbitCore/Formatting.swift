import Foundation

public enum SizeUnits: String, Codable, Sendable { case decimal, binary }

public enum SizeFormat {
    /// "6.09 MB" (decimal, like Finder) or "6.09 MiB" (binary). `compact` drops the decimals: "6 MB".
    public static func string(_ bytes: Int64, units: SizeUnits, compact: Bool = false) -> String {
        if bytes < 0 { return "--" }
        let base: Double = units == .decimal ? 1000 : 1024
        if Double(bytes) < base {
            if compact { return "\(bytes) B" }
            return bytes == 1 ? "1 byte" : (bytes == 0 ? "Zero bytes" : "\(bytes) bytes")
        }
        let names = units == .decimal ? ["KB", "MB", "GB", "TB", "PB", "EB"] : ["KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]
        var value = Double(bytes)
        var i = -1
        while value >= base, i < names.count - 1 { value /= base; i += 1 }
        if compact { return "\(Int(value.rounded())) \(names[i])" }
        var s = String(format: "%.2f", value)
        // 999.996 rounds up to "1000.00": move to the next unit instead.
        if s.hasPrefix("1000"), i < names.count - 1 { s = "1.00"; i += 1 }
        return "\(s) \(names[i])"
    }

    /// "6,091,234 bytes".
    public static func exactBytes(_ bytes: Int64) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return "\(f.string(from: NSNumber(value: bytes)) ?? String(bytes)) bytes"
    }

    /// Multiplier for a unit name typed in a search filter: "KB", "MiB" …
    public static func multiplier(unit: String) -> Int64? {
        let table: [String: Int64] = [
            "B": 1, "BYTES": 1,
            "KB": 1_000, "MB": 1_000_000, "GB": 1_000_000_000, "TB": 1_000_000_000_000, "PB": 1_000_000_000_000_000,
            "KIB": 1 << 10, "MIB": 1 << 20, "GIB": 1 << 30, "TIB": 1 << 40, "PIB": 1 << 50,
        ]
        return table[unit.uppercased()]
    }
}

/// A timestamp pattern made of tokens such as `M/D/YYYY, h:mm A`; `[text]` is literal.
public struct TimestampFormat: Equatable, Sendable {
    public enum Piece: Equatable, Sendable { case token(String), literal(String) }
    public let pieces: [Piece]
    public let pattern: String

    static let tokens = ["YYYY", "YY", "MMMM", "MMM", "MM", "M", "DD", "D", "dddd", "ddd",
                         "HH", "H", "hh", "h", "mm", "m", "ss", "s", "A", "a"]
    static let timeTokens: Set<String> = ["HH", "H", "hh", "h", "mm", "m", "ss", "s", "A", "a"]

    public static let `default` = try! TimestampFormat("M/D/YYYY, h:mm A")

    public enum ParseError: Error, Equatable { case unclosedBracket, noTokens }

    public init(_ pattern: String) throws {
        self.pattern = pattern
        var out: [Piece] = []
        var lit = ""
        var i = pattern.startIndex
        func flush() { if !lit.isEmpty { out.append(.literal(lit)); lit = "" } }
        outer: while i < pattern.endIndex {
            if pattern[i] == "[" {
                guard let close = pattern[i...].firstIndex(of: "]") else { throw ParseError.unclosedBracket }
                lit += pattern[pattern.index(after: i)..<close]
                i = pattern.index(after: close)
                continue
            }
            for t in Self.tokens where pattern[i...].hasPrefix(t) {
                flush()
                out.append(.token(t))
                i = pattern.index(i, offsetBy: t.count)
                continue outer
            }
            lit.append(pattern[i])
            i = pattern.index(after: i)
        }
        flush()
        guard out.contains(where: { if case .token = $0 { true } else { false } }) else { throw ParseError.noTokens }
        pieces = out
    }

    init(pieces: [Piece]) {
        self.pieces = pieces
        pattern = pieces.map { p -> String in
            switch p {
            case .token(let t): t
            case .literal(let l): l.contains(where: { $0.isLetter }) ? "[\(l)]" : l
            }
        }.joined()
    }

    public var hasTime: Bool { pieces.contains { if case .token(let t) = $0 { Self.timeTokens.contains(t) } else { false } } }

    public func string(from date: Date, calendar: Calendar = .current, locale: Locale = Locale(identifier: "en_US_POSIX")) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date)
        let monthNames = DateFormatter().then { $0.locale = locale }
        func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        var s = ""
        for p in pieces {
            switch p {
            case .literal(let l): s += l
            case .token(let t):
                let y = c.year ?? 0, mo = c.month ?? 1, d = c.day ?? 1, h = c.hour ?? 0, mi = c.minute ?? 0, se = c.second ?? 0
                let h12 = h % 12 == 0 ? 12 : h % 12
                switch t {
                case "YYYY": s += String(y)
                case "YY": s += pad(y % 100)
                case "MMMM": s += monthNames.monthSymbols[mo - 1]
                case "MMM": s += monthNames.shortMonthSymbols[mo - 1]
                case "MM": s += pad(mo)
                case "M": s += String(mo)
                case "DD": s += pad(d)
                case "D": s += String(d)
                case "dddd": s += monthNames.weekdaySymbols[(c.weekday ?? 1) - 1]
                case "ddd": s += monthNames.shortWeekdaySymbols[(c.weekday ?? 1) - 1]
                case "HH": s += pad(h)
                case "H": s += String(h)
                case "hh": s += pad(h12)
                case "h": s += String(h12)
                case "mm": s += pad(mi)
                case "m": s += String(mi)
                case "ss": s += pad(se)
                case "s": s += String(se)
                case "A": s += h < 12 ? "AM" : "PM"
                case "a": s += h < 12 ? "am" : "pm"
                default: break
                }
            }
        }
        return s
    }

    /// Shorter forms for narrow columns, one step at a time: drop seconds and weekday, shorten the month name,
    /// drop the time, then write the year with two digits. Returns nil when there's no shorter form.
    public func shortened(_ steps: Int) -> TimestampFormat? {
        var p = pieces
        var changed = false
        for step in 1...max(1, steps) {
            let before = p
            switch step {
            case 1: p = Self.removing(["ss", "s"], from: p, separatorBefore: true)
                    p = Self.removing(["dddd", "ddd"], from: p, separatorBefore: false)
            case 2: p = p.map { $0 == .token("MMMM") ? .token("MMM") : $0 }
            case 3: p = Self.removingTime(p)
            case 4: p = p.map { $0 == .token("YYYY") ? .token("YY") : $0 }
            default: return changed ? TimestampFormat(pieces: p) : nil
            }
            if p != before { changed = true }
        }
        return changed ? TimestampFormat(pieces: Self.trimmed(p)) : nil
    }

    static func removing(_ toks: Set<String>, from p: [Piece], separatorBefore: Bool) -> [Piece] {
        var out = p
        var i = 0
        while i < out.count {
            if case .token(let t) = out[i], toks.contains(t) {
                out.remove(at: i)
                if separatorBefore, i > 0, case .literal = out[i - 1] { out.remove(at: i - 1); i -= 1 }
                else if !separatorBefore, i < out.count, case .literal = out[i] { out.remove(at: i) }
                continue
            }
            i += 1
        }
        return trimmed(out)
    }

    static func removingTime(_ p: [Piece]) -> [Piece] {
        let idx = p.indices.filter { if case .token(let t) = p[$0] { timeTokens.contains(t) } else { false } }
        guard let first = idx.first, let last = idx.last else { return p }
        var start = first
        // Take the separator before the time with it (", " or " at ").
        if start > 0, case .literal = p[start - 1] { start -= 1 }
        var out = p
        out.removeSubrange(start...last)
        return trimmed(out)
    }

    /// Drops separator-only literals left dangling at either end.
    static func trimmed(_ p: [Piece]) -> [Piece] {
        var out = p
        func isSep(_ x: Piece) -> Bool {
            if case .literal(let l) = x { return l.allSatisfy { !$0.isLetter && !$0.isNumber } }
            return false
        }
        while let f = out.first, isSep(f) { out.removeFirst() }
        while let l = out.last, isSep(l) { out.removeLast() }
        return out
    }

    /// Just the time part ("h:mm A"), for "Today, 3:04 PM".
    public var timeOnly: TimestampFormat? {
        let idx = pieces.indices.filter { if case .token(let t) = pieces[$0] { Self.timeTokens.contains(t) } else { false } }
        guard let f = idx.first, let l = idx.last else { return nil }
        return TimestampFormat(pieces: Array(pieces[f...l]))
    }
}

/// How dates read in lists and details.
public struct DateDisplay: Sendable {
    public var format: TimestampFormat
    /// Dates newer than this read as "5m ago". 0 turns relative times off.
    public var relativeWithin: TimeInterval
    public var useTodayYesterday: Bool

    public init(format: TimestampFormat = .default, relativeWithin: TimeInterval = 3600, useTodayYesterday: Bool = false) {
        self.format = format; self.relativeWithin = relativeWithin; self.useTodayYesterday = useTodayYesterday
    }

    /// `shortening` 0 is the full form; higher values use `TimestampFormat.shortened`.
    public func string(_ date: Date?, now: Date = Date(), shortening: Int = 0, calendar: Calendar = .current) -> String {
        guard let date else { return "--" }
        let age = now.timeIntervalSince(date)
        if relativeWithin > 0, age >= 0, age < relativeWithin { return Self.relative(age) }
        let f = shortening > 0 ? (format.shortened(shortening) ?? format) : format
        if useTodayYesterday {
            let word = calendar.isDate(date, inSameDayAs: now) ? "Today"
                : (calendar.isDate(date, inSameDayAs: now.addingTimeInterval(-86400)) ? "Yesterday" : nil)
            if let word {
                guard shortening < 3, let t = format.timeOnly else { return word }
                return "\(word), \(t.string(from: date, calendar: calendar))"
            }
        }
        return f.string(from: date, calendar: calendar)
    }

    /// "Just now", "45m ago", "3h ago", "5d ago", "2w ago", "4mo ago", "2y ago".
    public static func relative(_ age: TimeInterval) -> String {
        let s = Int(age)
        if s < 60 { return "Just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        if s < 86400 * 7 { return "\(s / 86400)d ago" }
        if s < 86400 * 30 { return "\(s / (86400 * 7))w ago" }
        if s < 86400 * 365 { return "\(s / (86400 * 30))mo ago" }
        return "\(s / (86400 * 365))y ago"
    }
}

/// "rwxr-xr-x" / "755".
public enum PermissionsFormat {
    public static func symbolic(_ mode: Int, isDirectory: Bool) -> String {
        var s = isDirectory ? "d" : "-"
        for shift in [6, 3, 0] {
            let b = (mode >> shift) & 7
            s += (b & 4 != 0 ? "r" : "-") + (b & 2 != 0 ? "w" : "-") + (b & 1 != 0 ? "x" : "-")
        }
        return s
    }

    public static func octal(_ mode: Int) -> String { String(mode & 0o777, radix: 8) }
}

extension NSObjectProtocol {
    @discardableResult func then(_ f: (Self) -> Void) -> Self { f(self); return self }
}

/// How full a drive is, for the sidebar. The startup disk also needs room in absolute terms: macOS wants
/// tens of gigabytes free to update and to keep swap and caches quick.
public enum DiskSpace {
    public enum Level: Equatable, Sendable { case fine, low, critical }

    public static func level(free: Int64, total: Int64, system: Bool) -> Level {
        guard total > 0 else { return .fine }
        let f = Double(free) / Double(total)
        if f < 0.05 || (system && free < 10_000_000_000) { return .critical }
        if f < 0.15 || (system && free < 25_000_000_000) { return .low }
        return .fine
    }

    /// "63%": whole percents, never "0%" while space is left nor "100%" while some is used.
    public static func percentFree(free: Int64, total: Int64) -> String {
        guard total > 0 else { return "" }
        let f = Double(max(0, min(free, total))) / Double(total) * 100
        if f > 0 && f < 1 { return "<1%" }
        if f > 99 && f < 100 { return "99%" }
        return "\(Int(f.rounded()))%"
    }
}
