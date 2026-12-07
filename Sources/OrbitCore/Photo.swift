import Foundation

// Photo Desk logic with no UI: what counts as a photo, pairing RAW+JPEG into one shot, bursts and shooting days,
// culling marks, import naming templates, the record of what was already imported, XMP sidecars and a sharpness score.

public enum PhotoKind: String, Codable, Sendable { case raw, jpeg, heif, image, video }

public enum PhotoTypes {
    public static let raw: Set<String> = ["cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "dng", "srw",
                                          "3fr", "fff", "iiq", "rwl", "x3f", "erf", "mos", "mef", "gpr", "raw"]
    public static let jpeg: Set<String> = ["jpg", "jpeg", "jpe"]
    public static let heif: Set<String> = ["heic", "heif", "hif", "avif"]
    public static let image: Set<String> = ["png", "tif", "tiff", "webp", "gif", "bmp", "psd"]
    public static let video: Set<String> = ["mov", "mp4", "m4v", "mts", "m2ts", "avi", "mxf", "crm", "braw", "r3d", "insv", "3gp"]
    /// Files that travel with a shot: edits, camera thumbnails, voice memos, clip metadata, GoPro low-res proxies.
    public static let sidecar: Set<String> = ["xmp", "thm", "wav", "xml", "lrv", "pp3", "dop"]

    public static func kind(_ ext: String) -> PhotoKind? {
        let e = ext.lowercased()
        if raw.contains(e) { return .raw }
        if jpeg.contains(e) { return .jpeg }
        if heif.contains(e) { return .heif }
        if image.contains(e) { return .image }
        if video.contains(e) { return .video }
        return nil
    }

    /// Folders a camera card keeps its media in.
    public static let cardFolders = ["DCIM", "PRIVATE/M4ROOT/CLIP", "PRIVATE/AVCHD", "CLIP", "MP_ROOT", "XDROOT/Clip", "CONTENTS/CLIPS001"]
}

public struct ShotFile: Codable, Hashable, Sendable {
    public var path: String
    public var size: Int64
    public var kind: PhotoKind
    public init(path: String, size: Int64, kind: PhotoKind) { self.path = path; self.size = size; self.kind = kind }
    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { (path as NSString).lastPathComponent }
}

/// One moment: a RAW and its JPEG (and any sidecars) count as a single shot.
public struct Shot: Identifiable, Sendable {
    public let id: String
    public var name: String
    public var files: [ShotFile]
    public var sidecars: [String] = []
    /// Capture time from the photo's metadata, else the file's modification date.
    public var date: Date
    public var camera: String?
    public var lens: String?
    public var latitude: Double?
    public var longitude: Double?
    /// Shots taken within a second of each other share a burst number.
    public var burst: Int?
    public var burstSize = 1
    /// Focus score (higher is sharper), filled in after the thumbnails.
    public var sharpness: Double?

    public init(id: String, name: String, files: [ShotFile], date: Date) {
        self.id = id; self.name = name; self.files = files; self.date = date
    }

    /// The file to show: a JPEG or HEIF decodes faster than the RAW next to it.
    public var display: ShotFile {
        files.first { $0.kind == .jpeg || $0.kind == .heif } ?? files.first { $0.kind == .raw } ?? files[0]
    }
    public var raw: ShotFile? { files.first { $0.kind == .raw } }
    public var isRawPlusJpeg: Bool { files.contains { $0.kind == .raw } && files.contains { $0.kind == .jpeg || $0.kind == .heif } }
    public var isVideo: Bool { files.allSatisfy { $0.kind == .video } }
    public var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
    public var badge: String {
        if isRawPlusJpeg { return "RAW+" + (files.contains { $0.kind == .heif } ? "HEIF" : "JPG") }
        if isVideo { return "VIDEO" }
        return (display.path as NSString).pathExtension.uppercased()
    }
}

public enum ShotGrouper {
    /// Groups files by folder and base name. `files` are (path, size, modified); anything that isn't media or a sidecar is ignored.
    public static func group(_ files: [(path: String, size: Int64, modified: Date)]) -> [Shot] {
        var order: [String] = []
        var media: [String: [ShotFile]] = [:]
        var side: [String: [String]] = [:]
        var dates: [String: Date] = [:]
        for f in files {
            let ns = f.path as NSString
            let ext = ns.pathExtension.lowercased()
            let base = (ns.lastPathComponent as NSString).deletingPathExtension
            let key = ns.deletingLastPathComponent + "/" + base.lowercased()
            if let k = PhotoTypes.kind(ext) {
                if media[key] == nil { order.append(key); media[key] = [] }
                media[key]!.append(ShotFile(path: f.path, size: f.size, kind: k))
                dates[key] = min(dates[key] ?? f.modified, f.modified)
            } else if PhotoTypes.sidecar.contains(ext) {
                side[key, default: []].append(f.path)
            }
        }
        // Sony clips keep metadata as C0001M01.XML next to C0001.MP4.
        for (k, v) in side where media[k] == nil {
            if k.hasSuffix("m01"), media[String(k.dropLast(3))] != nil { side[String(k.dropLast(3)), default: []] += v }
        }
        let rank: [PhotoKind: Int] = [.raw: 0, .jpeg: 1, .heif: 2, .image: 3, .video: 4]
        return order.map { k in
            let fs = media[k]!.sorted { rank[$0.kind]! < rank[$1.kind]! }
            var s = Shot(id: k, name: ((fs[0].path as NSString).lastPathComponent as NSString).deletingPathExtension, files: fs, date: dates[k]!)
            s.sidecars = side[k] ?? []
            return s
        }
    }

    /// Marks bursts: consecutive shots (by time) no more than `gap` seconds apart, from the same camera.
    public static func markBursts(_ shots: inout [Shot], gap: TimeInterval = 1.0) {
        let idx = shots.indices.filter { !shots[$0].isVideo }.sorted { shots[$0].date < shots[$1].date }
        var groups: [[Int]] = []
        for i in idx {
            if let last = groups.last?.last, shots[i].date.timeIntervalSince(shots[last].date) <= gap, shots[i].camera == shots[last].camera {
                groups[groups.count - 1].append(i)
            } else { groups.append([i]) }
        }
        for i in shots.indices { shots[i].burst = nil; shots[i].burstSize = 1 }
        var n = 0
        for g in groups where g.count > 1 {
            n += 1
            for i in g { shots[i].burst = n; shots[i].burstSize = g.count }
        }
    }

    /// Shooting days, newest first, each with its shots' indices in time order.
    public static func days(_ shots: [Shot], calendar: Calendar = .current) -> [(day: Date, indices: [Int])] {
        var map: [Date: [Int]] = [:]
        for (i, s) in shots.enumerated() { map[calendar.startOfDay(for: s.date), default: []].append(i) }
        return map.keys.sorted(by: >).map { d in (d, map[d]!.sorted { shots[$0].date < shots[$1].date }) }
    }
}

// MARK: Culling

/// Rating 0…5, flag (1 pick, −1 reject, 0 none) and color label (0 none, 1 red, 2 yellow, 3 green, 4 blue, 5 purple).
public struct CullMark: Codable, Equatable, Sendable {
    public var rating = 0
    public var flag = 0
    public var label = 0
    public init(rating: Int = 0, flag: Int = 0, label: Int = 0) { self.rating = rating; self.flag = flag; self.label = label }
    public var isEmpty: Bool { rating == 0 && flag == 0 && label == 0 }
    public static let labelNames = ["", "Red", "Yellow", "Green", "Blue", "Purple"]
}

/// Culling marks for one card or folder, kept beside Orbit's other state (never written to the card).
public final class CullStore {
    public let file: URL
    public private(set) var marks: [String: CullMark] = [:]

    public init(file: URL) {
        self.file = file
        if let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: CullMark].self, from: d) { marks = m }
    }

    /// The store for a source: keyed by the volume's UUID when there is one, so a card is recognised again next time.
    public static func forSource(id: String, in dir: URL) -> CullStore {
        let safe = id.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return CullStore(file: dir.appendingPathComponent(safe + ".json"))
    }

    /// A shot's key: its name and size, so marks survive the card mounting at another path.
    public static func key(_ s: Shot) -> String { "\(s.display.name.lowercased())|\(s.display.size)" }

    public subscript(_ s: Shot) -> CullMark {
        get { self[key: Self.key(s)] }
        set { self[key: Self.key(s)] = newValue }
    }

    /// By a key made once with `key(_:)`, for callers that look marks up many times a second.
    public subscript(key k: String) -> CullMark {
        get { marks[k] ?? CullMark() }
        set { if newValue.isEmpty { marks[k] = nil } else { marks[k] = newValue } }
    }

    public func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(marks) { try? d.write(to: file, options: .atomic) }
    }
}

// MARK: Import

/// Folder and file name templates: {yyyy} {yy} {MM} {MMM} {dd} {HH} {mm} {ss} {date} {time} {camera} {lens} {name} {seq} {event}.
public enum ImportNaming {
    public static let tokens = ["{yyyy}", "{yy}", "{MM}", "{MMM}", "{dd}", "{HH}", "{mm}", "{ss}", "{date}", "{time}", "{camera}", "{lens}", "{name}", "{seq}", "{event}"]

    public static func render(_ template: String, date: Date, name: String, camera: String?, lens: String? = nil, seq: Int, event: String,
                              calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func p2(_ v: Int?) -> String { String(format: "%02d", v ?? 0) }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let clean = { (s: String) -> String in
            s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        }
        let values: [String: String] = [
            "{yyyy}": String(format: "%04d", c.year ?? 0), "{yy}": p2((c.year ?? 0) % 100), "{MM}": p2(c.month),
            "{MMM}": months[max(0, min(11, (c.month ?? 1) - 1))], "{dd}": p2(c.day), "{HH}": p2(c.hour), "{mm}": p2(c.minute), "{ss}": p2(c.second),
            "{date}": String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0),
            "{time}": p2(c.hour) + p2(c.minute) + p2(c.second),
            "{camera}": clean(camera ?? ""), "{lens}": clean(lens ?? ""), "{name}": clean(name), "{seq}": String(format: "%04d", seq),
            "{event}": clean(event),
        ]
        var out = template
        for t in tokens { out = out.replacingOccurrences(of: t, with: values[t]!) }
        // Tidy what an empty token leaves behind: doubled separators, separators at either end of a part, empty parts.
        let parts = out.split(separator: "/", omittingEmptySubsequences: false).map { part -> String in
            var s = String(part)
            for (a, b) in [("  ", " "), ("__", "_"), ("--", "-"), (" _", " "), ("_ ", " "), (" -", " "), ("- ", " ")] {
                while s.contains(a) { s = s.replacingOccurrences(of: a, with: b) }
            }
            return s.trimmingCharacters(in: CharacterSet(charactersIn: " _-."))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "/")
    }
}

/// Which shots were imported before, by original name and size, so a card isn't imported twice.
public final class ImportLedger {
    public let file: URL
    private var seen: [String: String] = [:]

    public init(file: URL) {
        self.file = file
        if let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: String].self, from: d) { seen = m }
    }

    public static func key(name: String, size: Int64) -> String { "\(name.lowercased())|\(size)" }

    /// Where it went last time, if it was imported and that copy still exists.
    public func destination(name: String, size: Int64) -> String? {
        guard let p = seen[Self.key(name: name, size: size)], FileManager.default.fileExists(atPath: p) else { return nil }
        return p
    }
    public func wasImported(_ s: Shot) -> Bool { destination(name: s.display.name, size: s.display.size) != nil }

    public func record(name: String, size: Int64, at path: String) { seen[Self.key(name: name, size: size)] = path }
    public var count: Int { seen.count }

    public func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(seen) { try? d.write(to: file, options: .atomic) }
    }
}

public enum XMPSidecar {
    /// An XMP sidecar with the rating (−1 for a reject) and color label, as Lightroom and Bridge read them.
    public static func make(_ m: CullMark) -> String {
        let rating = m.flag < 0 ? -1 : m.rating
        let label = m.label > 0 && m.label < CullMark.labelNames.count ? CullMark.labelNames[m.label] : ""
        return """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Orbit">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmp:Rating="\(rating)"\(label.isEmpty ? "" : "\n    xmp:Label=\"\(label)\"")/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }
}

// MARK: Focus

public enum Sharpness {
    /// How sharp the sharpest part of an 8-bit grayscale image is: the variance of the Laplacian in each tile of a 4×4 grid,
    /// taking the best tile, so a sharp subject against a soft background still scores high.
    public static func score(_ px: [UInt8], width w: Int, height h: Int, tiles: Int = 4) -> Double {
        guard w >= 8, h >= 8, px.count >= w * h else { return 0 }
        var best = 0.0
        let tw = w / tiles, th = h / tiles
        for ty in 0..<tiles {
            for tx in 0..<tiles {
                var sum = 0.0, sq = 0.0, n = 0.0
                let x0 = max(1, tx * tw), x1 = min(w - 1, (tx + 1) * tw)
                let y0 = max(1, ty * th), y1 = min(h - 1, (ty + 1) * th)
                guard x1 > x0, y1 > y0 else { continue }
                for y in y0..<y1 {
                    let r = y * w
                    for x in x0..<x1 {
                        let c = Int(px[r + x])
                        let l = Int(px[r + x - 1]) + Int(px[r + x + 1]) + Int(px[r - w + x]) + Int(px[r + w + x]) - 4 * c
                        let d = Double(l)
                        sum += d; sq += d * d; n += 1
                    }
                }
                guard n > 0 else { continue }
                let mean = sum / n
                best = max(best, sq / n - mean * mean)
            }
        }
        return best
    }

    /// Marks the shots that are much softer than the rest of their day: below `fraction` of the median score.
    public static func soft(_ scores: [Double?], fraction: Double = 0.35) -> [Bool] {
        let known = scores.compactMap { $0 }.sorted()
        guard known.count >= 3 else { return scores.map { _ in false } }
        let median = known[known.count / 2]
        return scores.map { s in s.map { $0 < median * fraction } ?? false }
    }
}
