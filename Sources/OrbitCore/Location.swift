import Foundation

// Placing photos that have no location: a "track" of known positions over time (from phone photos and
// other geotagged pictures), matched against each photo's capture time.

/// A known position at a moment, with whatever names came with it.
public struct TrackPoint: Equatable, Sendable {
    public var date: Date
    public var lat: Double
    public var lon: Double
    public var city: String?
    public var region: String?
    public var country: String?
    public var source: String
    public init(date: Date, lat: Double, lon: Double, city: String? = nil, region: String? = nil, country: String? = nil, source: String) {
        self.date = date; self.lat = lat; self.lon = lon; self.city = city; self.region = region; self.country = country; self.source = source
    }
}

/// Where a photo probably was, and why.
public struct PlaceSuggestion: Equatable, Sendable {
    public var lat: Double
    public var lon: Double
    public var city: String?
    public var region: String?
    public var country: String?
    /// Minutes between the photo and the nearest known position (negative: the position came first).
    public var minutesApart: Double
    /// Between two positions rather than at one.
    public var between: Bool
    public var source: String
    public var summary: String {
        let name = [city, region].compactMap { $0 }.joined(separator: ", ")
        let gap = abs(minutesApart) < 1 ? "same minute" : "\(Int(abs(minutesApart).rounded())) min apart"
        return (name.isEmpty ? String(format: "%.3f, %.3f", lat, lon) : name) + " · " + (between ? "between two \(source) photos" : "\(source) photo \(gap)")
    }
}

public enum LocationMatcher {
    /// The nearest position within `window` minutes; failing that, a point between two positions
    /// that bracket the photo within `bracket` minutes and lie close together (a drive or a hike).
    public static func suggest(for date: Date, in track: [TrackPoint], window: Double = 90, bracket: Double = 240, maxSpreadKm: Double = 60) -> PlaceSuggestion? {
        guard !track.isEmpty else { return nil }
        // track is sorted by date
        var lo = 0, hi = track.count
        while lo < hi { let mid = (lo + hi) / 2; if track[mid].date < date { lo = mid + 1 } else { hi = mid } }
        let after = lo < track.count ? track[lo] : nil
        let before = lo > 0 ? track[lo - 1] : nil
        let candidates = [before, after].compactMap { $0 }
        if let best = candidates.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }) {
            let gap = best.date.timeIntervalSince(date) / 60
            if abs(gap) <= window {
                return PlaceSuggestion(lat: best.lat, lon: best.lon, city: best.city, region: best.region, country: best.country,
                                       minutesApart: gap, between: false, source: best.source)
            }
        }
        if let b = before, let a = after, date.timeIntervalSince(b.date) / 60 <= bracket, a.date.timeIntervalSince(date) / 60 <= bracket,
           distanceKm(b.lat, b.lon, a.lat, a.lon) <= maxSpreadKm {
            let f = date.timeIntervalSince(b.date) / a.date.timeIntervalSince(b.date)
            let near = f < 0.5 ? b : a
            return PlaceSuggestion(lat: b.lat + (a.lat - b.lat) * f, lon: b.lon + (a.lon - b.lon) * f, city: near.city, region: near.region,
                                   country: near.country, minutesApart: near.date.timeIntervalSince(date) / 60, between: true, source: near.source)
        }
        return nil
    }

    public static func distanceKm(_ la1: Double, _ lo1: Double, _ la2: Double, _ lo2: Double) -> Double {
        let r = 6371.0, p1 = la1 * .pi / 180, p2 = la2 * .pi / 180
        let dp = (la2 - la1) * .pi / 180, dl = (lo2 - lo1) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }

    /// A time zone for a place, for timestamps recorded without one. US zones by region, else by longitude.
    public static func zoneGuess(lat: Double, lon: Double) -> TimeZone {
        func z(_ id: String) -> TimeZone { TimeZone(identifier: id) ?? .current }
        if lat > 18, lat < 72, lon < -50 {
            if lon < -140 { return z("America/Anchorage") }
            if lon < -114.6 { return z("America/Los_Angeles") }
            if lat > 31, lat < 37, lon > -114.8, lon < -109 { return z("America/Phoenix") }
            if lon < -102 { return z("America/Denver") }
            if lon < -87 { return z("America/Chicago") }
            return z("America/New_York")
        }
        if lon > 68, lon < 97, lat > 6, lat < 36 { return z("Asia/Kolkata") }
        return TimeZone(secondsFromGMT: Int((lon / 15).rounded()) * 3600) ?? .current
    }

    /// Parses ISO-8601 capture dates as Lightroom writes them: with or without fractional seconds,
    /// with `Z`, `±hh:mm`, `±hhmm` or no zone at all (then `zone` decides).
    public static func parseDate(_ s: String, zone: () -> TimeZone) -> Date? {
        var str = s.trimmingCharacters(in: .whitespaces)
        var tz: TimeZone?
        if str.hasSuffix("Z") { tz = TimeZone(secondsFromGMT: 0); str.removeLast() }
        else if let t = str.firstIndex(of: "T"), let i = str[t...].lastIndex(where: { $0 == "+" || $0 == "-" }) {
            let off = str[str.index(after: i)...].replacingOccurrences(of: ":", with: "")
            if off.count == 4, let h = Int(off.prefix(2)), let m = Int(off.suffix(2)) {
                tz = TimeZone(secondsFromGMT: (str[i] == "-" ? -1 : 1) * (h * 3600 + m * 60))
                str = String(str[..<i])
            }
        }
        if let dot = str.firstIndex(of: ".") { str = String(str[..<dot]) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        f.timeZone = tz ?? zone()
        return f.date(from: str)
    }
}

/// Just enough MessagePack to read Lightroom (cloud) catalog records.
public enum MessagePack {
    public indirect enum Value: Equatable {
        case null, bool(Bool), int(Int64), double(Double), string(String), data(Data), array([Value]), map([String: Value])
        public subscript(_ k: String) -> Value? { if case .map(let m) = self { return m[k] } else { return nil } }
        public var string: String? { if case .string(let s) = self { return s } else { return nil } }
        public var number: Double? {
            switch self { case .int(let i): return Double(i); case .double(let d): return d; default: return nil }
        }
    }

    public static func decode(_ bytes: [UInt8]) -> Value? {
        var i = 0
        return try? read(bytes, &i)
    }

    struct Bad: Error {}

    static func read(_ b: [UInt8], _ i: inout Int) throws -> Value {
        func need(_ n: Int) throws { if i + n > b.count { throw Bad() } }
        func uint(_ n: Int) throws -> UInt64 { try need(n); var v: UInt64 = 0; for k in 0..<n { v = v << 8 | UInt64(b[i + k]) }; i += n; return v }
        func str(_ n: Int) throws -> Value { try need(n); let s = String(decoding: b[i..<(i + n)], as: UTF8.self); i += n; return .string(s) }
        func arr(_ n: Int) throws -> Value { var a: [Value] = []; a.reserveCapacity(min(n, 4096)); for _ in 0..<n { a.append(try read(b, &i)) }; return .array(a) }
        func map(_ n: Int) throws -> Value {
            var m: [String: Value] = [:]
            for _ in 0..<n {
                let k = try read(b, &i), v = try read(b, &i)
                switch k { case .string(let s): m[s] = v; case .int(let n): m[String(n)] = v; default: break }
            }
            return .map(m)
        }
        try need(1)
        let t = b[i]; i += 1
        switch t {
        case 0x00...0x7f: return .int(Int64(t))
        case 0x80...0x8f: return try map(Int(t & 0x0f))
        case 0x90...0x9f: return try arr(Int(t & 0x0f))
        case 0xa0...0xbf: return try str(Int(t & 0x1f))
        case 0xc0: return .null
        case 0xc2: return .bool(false)
        case 0xc3: return .bool(true)
        case 0xc4, 0xc5, 0xc6:
            let n = Int(try uint(t == 0xc4 ? 1 : t == 0xc5 ? 2 : 4)); try need(n); let d = Data(b[i..<(i + n)]); i += n; return .data(d)
        case 0xc7, 0xc8, 0xc9:
            let n = Int(try uint(t == 0xc7 ? 1 : t == 0xc8 ? 2 : 4)); try need(n + 1); i += n + 1; return .null
        case 0xca: return .double(Double(Float(bitPattern: UInt32(try uint(4)))))
        case 0xcb: return .double(Double(bitPattern: try uint(8)))
        case 0xcc: return .int(Int64(try uint(1)))
        case 0xcd: return .int(Int64(try uint(2)))
        case 0xce: return .int(Int64(try uint(4)))
        case 0xcf: return .int(Int64(bitPattern: try uint(8)))
        case 0xd0: return .int(Int64(Int8(truncatingIfNeeded: try uint(1))))
        case 0xd1: return .int(Int64(Int16(truncatingIfNeeded: try uint(2))))
        case 0xd2: return .int(Int64(Int32(truncatingIfNeeded: try uint(4))))
        case 0xd3: return .int(Int64(bitPattern: try uint(8)))
        case 0xd4, 0xd5, 0xd6, 0xd7, 0xd8:
            let n = [0xd4: 1, 0xd5: 2, 0xd6: 4, 0xd7: 8, 0xd8: 16][Int(t)]!; try need(n + 1); i += n + 1; return .null
        case 0xd9: return try str(Int(try uint(1)))
        case 0xda: return try str(Int(try uint(2)))
        case 0xdb: return try str(Int(try uint(4)))
        case 0xdc: return try arr(Int(try uint(2)))
        case 0xdd: return try arr(Int(try uint(4)))
        case 0xde: return try map(Int(try uint(2)))
        case 0xdf: return try map(Int(try uint(4)))
        default: return .int(Int64(Int8(bitPattern: t)))   // negative fixint
        }
    }
}

/// Lightroom (cloud) keeps each asset as a MessagePack record; geotagged ones carry `location` and `captureDate`.
public enum LightroomCloudRecord {
    public static func trackPoint(_ bytes: [UInt8]) -> TrackPoint? {
        guard let v = MessagePack.decode(bytes), v["type"]?.string == "asset",
              let loc = v["location"], let la = loc["latitude"]?.number, let lo = loc["longitude"]?.number,
              abs(la) > 0.0001 || abs(lo) > 0.0001, let cap = v["captureDate"]?.string,
              let d = LocationMatcher.parseDate(cap, zone: { LocationMatcher.zoneGuess(lat: la, lon: lo) }) else { return nil }
        return TrackPoint(date: d, lat: la, lon: lo, city: loc["city"]?.string, region: loc["state"]?.string, country: loc["country"]?.string,
                          source: "Lightroom")
    }
}

/// EXIF wants positive degrees and a hemisphere letter.
public enum GPSFormat {
    public static func exif(_ lat: Double, _ lon: Double) -> (lat: Double, latRef: String, lon: Double, lonRef: String) {
        (abs(lat), lat >= 0 ? "N" : "S", abs(lon), lon >= 0 ? "E" : "W")
    }
    /// XMP's form: "36,34.894200N".
    public static func xmp(_ v: Double, positive: String, negative: String) -> String {
        let a = abs(v), d = Int(a), m = (a - Double(d)) * 60
        return String(format: "%d,%.6f%@", d, m, v >= 0 ? positive : negative)
    }
}
