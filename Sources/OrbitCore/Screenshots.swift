import Foundation

/// Where a screenshot came from, as its name tells.
public enum ScreenshotOrigin: String, Codable, Sendable { case mac, recording, phone, windows, cleanshot, other }

/// What a screenshot's file name says: who made it, when, and on a phone which app it shows.
public struct ScreenshotName: Equatable, Sendable {
    public var origin: ScreenshotOrigin
    public var date: Date?
    /// Phones that name the app: Screenshot_20261130_095049_Brave.jpg, Screenshot_2021-09-19-03-53-59-123_com.whatsapp.png.
    public var app: String?

    public init(origin: ScreenshotOrigin, date: Date?, app: String? = nil) { self.origin = origin; self.date = date; self.app = app }

    private static let mac = try! NSRegularExpression(
        pattern: #"^(Screenshot|Screen Shot|Screen Recording|CleanShot) (\d{4})-(\d{2})-(\d{2}) at (\d{1,2})\.(\d{2})\.(\d{2})(?:[ \x{202F}\x{00A0}]?([AP]M))?"#, options: [.caseInsensitive])
    private static let windows = try! NSRegularExpression(pattern: #"^Screenshot (\d{4})-(\d{2})-(\d{2}) (\d{2})(\d{2})(\d{2})"#)
    private static let phone = try! NSRegularExpression(pattern: #"^Screenshot_(\d{4})(\d{2})(\d{2})[-_](\d{2})(\d{2})(\d{2})(?:_(.+))?$"#)
    private static let phoneDashed = try! NSRegularExpression(pattern: #"^Screenshot_(\d{4})-(\d{2})-(\d{2})-(\d{2})-(\d{2})-(\d{2})(?:-\d+)?(?:_(.+))?$"#)

    public static func parse(_ fileName: String, calendar: Calendar = .current) -> ScreenshotName? {
        let base = (fileName as NSString).deletingPathExtension
        func groups(_ re: NSRegularExpression, _ s: String) -> [String?]? {
            guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
        }
        func date(_ g: [String?], from i: Int, ampm: String? = nil) -> Date? {
            let n = g[i..<(i + 6)].map { $0.flatMap { Int($0) } }
            guard n.allSatisfy({ $0 != nil }) else { return nil }
            var hour = n[3]!
            if let ap = ampm?.uppercased() { if ap == "PM", hour < 12 { hour += 12 } else if ap == "AM", hour == 12 { hour = 0 } }
            return calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: hour, minute: n[4], second: n[5]))
        }
        func app(_ raw: String?) -> String? {
            guard var a = raw?.trimmingCharacters(in: .whitespaces), !a.isEmpty else { return nil }
            // Package ids name the app last: com.whatsapp → Whatsapp.
            if a.contains("."), !a.contains(" "), let last = a.split(separator: ".").last { a = String(last).prefix(1).uppercased() + last.dropFirst() }
            return a
        }
        if let g = groups(mac, fileName) {
            let kind = g[0]!.lowercased()
            let origin: ScreenshotOrigin = kind == "screen recording" ? .recording : kind == "cleanshot" ? .cleanshot : .mac
            return ScreenshotName(origin: origin, date: date(g, from: 1, ampm: g[7]))
        }
        if let g = groups(windows, base) { return ScreenshotName(origin: .windows, date: date(g, from: 0)) }
        if let g = groups(phone, base) ?? groups(phoneDashed, base) { return ScreenshotName(origin: .phone, date: date(g, from: 0), app: app(g[6])) }
        return nil
    }
}

public enum Screenshots {
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "webp"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
    public static func isMedia(_ path: String) -> Bool {
        let e = (path as NSString).pathExtension.lowercased()
        return imageExtensions.contains(e) || videoExtensions.contains(e) || e == "pdf"
    }
    public static func isVideo(_ path: String) -> Bool { videoExtensions.contains((path as NSString).pathExtension.lowercased()) }

    /// The Screenshots folder: Pictures › Screenshots.
    public static func defaultHome(home: String) -> String { home + "/Pictures/Screenshots" }

    /// Where macOS saves new screenshots: its custom location, or the Desktop.
    public static func saveLocation(setting: String?, home: String) -> String {
        guard var s = setting?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return home + "/Desktop" }
        if s.hasPrefix("~") { s = home + s.dropFirst() }
        if s.count > 1, s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// The folder a screenshot sits in, said simply, and whether it's lying around (somewhere screenshots land and pile
    /// up: the Desktop, Downloads, Documents, iCloud Drive's top level) rather than filed away by you or an app.
    public static func place(of path: String, home: String) -> (name: String, loose: Bool) {
        let dir = (path as NSString).deletingLastPathComponent
        let icloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
        switch dir {
        case home + "/Desktop": return ("Desktop", true)
        case home + "/Downloads": return ("Downloads", true)
        case home + "/Documents": return ("Documents", true)
        case home + "/Pictures": return ("Pictures", true)
        case icloud: return ("iCloud Drive", true)
        case icloud + "/Desktop": return ("iCloud Drive › Desktop", true)
        case icloud + "/Documents": return ("iCloud Drive › Documents", true)
        case icloud + "/Downloads": return ("iCloud Drive › Downloads", true)
        default: break
        }
        if dir.hasPrefix(home + "/Library/CloudStorage/") {
            let parts = dir.dropFirst((home + "/Library/CloudStorage/").count).split(separator: "/")
            let service = parts.first.map { $0.split(separator: "-").first.map(String.init) ?? String($0) } ?? "Cloud"
            return (parts.count > 1 ? "\(service) › \(parts.last!)" : service, false)
        }
        if dir.hasPrefix(icloud + "/") { return ("iCloud Drive › " + (dir as NSString).lastPathComponent, false) }
        return ((dir as NSString).lastPathComponent, false)
    }

    /// Which part of the timeline a screenshot falls in: an order to sort by, and a title.
    public static func section(for d: Date, now: Date = Date(), calendar: Calendar = .current) -> (order: Int, title: String) {
        if calendar.isDate(d, inSameDayAs: now) { return (0, "Today") }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return (1, "Yesterday") }
        if calendar.isDate(d, equalTo: now, toGranularity: .weekOfYear) && d < now { return (2, "Earlier this week") }
        if calendar.isDate(d, equalTo: now, toGranularity: .month) && d < now { return (3, "Earlier this month") }
        let a = calendar.dateComponents([.year, .month], from: d), b = calendar.dateComponents([.year, .month], from: now)
        let monthsAgo = ((b.year ?? 0) - (a.year ?? 0)) * 12 + (b.month ?? 0) - (a.month ?? 0)
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = a.year == b.year ? "MMMM" : "MMMM yyyy"
        return (10 + max(0, monthsAgo), f.string(from: d))
    }

    /// A month folder's name: 2026-12.
    public static func monthFolder(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }
}

/// Finding screenshots by what they're called, where they are, and the words in them.
public enum ShotSearch {
    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }

    /// Every word typed appears in one of the fields.
    public static func matches(_ query: String, in fields: [String]) -> Bool {
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let hay = fields.map(fold)
        return words.allSatisfy { w in hay.contains { $0.contains(w) } }
    }

    /// The line of text where the first word typed appears, trimmed around it.
    public static func snippet(_ query: String, text: String, width: Int = 70) -> String? {
        guard let first = fold(query).split(whereSeparator: \.isWhitespace).first else { return nil }
        for line in text.split(separator: "\n") {
            let l = String(line)
            guard let r = fold(l).range(of: first) else { continue }
            let at = fold(l).distance(from: fold(l).startIndex, to: r.lowerBound)
            if l.count <= width { return l.trimmingCharacters(in: .whitespaces) }
            let start = max(0, min(at - width / 3, l.count - width))
            let s = l.index(l.startIndex, offsetBy: start), e = l.index(s, offsetBy: width)
            return (start > 0 ? "…" : "") + l[s..<e].trimmingCharacters(in: .whitespaces) + (e < l.endIndex ? "…" : "")
        }
        return nil
    }
}

/// Names from what a screenshot shows.
public enum ShotNaming {
    /// The line that reads like a title: the biggest text with at least two words, not a web address or a jumble.
    public static func title(lines: [(text: String, height: Double)]) -> String? {
        var best: (String, Double)?
        for (raw, h) in lines {
            let t = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let words = t.split(separator: " ").filter { $0.contains { $0.isLetter } }
            let letters = t.filter(\.isLetter).count
            guard words.count >= 2, letters >= 5, t.count <= 80, Double(letters) / Double(max(1, t.count)) >= 0.6,
                  !t.lowercased().contains("http"), !t.lowercased().contains("www.") else { continue }
            if best == nil || h > best!.1 * 1.05 { best = (t, h) }
        }
        return best?.0
    }

    /// 2026-12-06 Mac Care - Clean.png: the date first, so names still sort in time order.
    public static func fileName(title: String, date: Date?, ext: String, calendar: Calendar = .current) -> String {
        var t = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "\\", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: " .-–—·•|"))
        if t.count > 60 {
            let cut = t.prefix(60)
            t = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)
        }
        var prefix = ""
        if let date {
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            prefix = String(format: "%04d-%02d-%02d ", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }
        return prefix + t + (ext.isEmpty ? "" : "." + ext)
    }
}
