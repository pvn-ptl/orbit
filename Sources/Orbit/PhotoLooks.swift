import AppKit
import ImageIO
import Vision
import OrbitCore

// What each photo looks like, worked out on this Mac with Vision: its main colour, what's in it
// (mountain, lake, snow, people…), and a "print" for finding photos that look alike. Remembered per file.

enum PhotoLooks {
    private static let file = StateStore.directory.appendingPathComponent("Photo Desk/looks.plist")
    nonisolated(unsafe) private static var cache: [String: PhotoTraits]?
    private static let lock = NSLock()

    private static func loadCache() -> [String: PhotoTraits] {
        if let c = cache { return c }
        let c = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: PhotoTraits].self, from: $0) } ?? [:]
        cache = c
        return c
    }

    private static func stamp(_ u: URL) -> Double {
        ((try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast).timeIntervalSince1970
    }

    /// Looks for every photo, analysing only new or changed files. Call off the main thread.
    static func analyze(_ urls: [URL], progress: @escaping (Int, Int) -> Void) -> [URL: PhotoTraits] {
        lock.lock()
        var c = loadCache()
        lock.unlock()
        var out: [URL: PhotoTraits] = [:]
        var todo: [URL] = []
        for u in urls {
            if let t = c[u.path], t.stamp == stamp(u) { out[u] = t } else { todo.append(u) }
        }
        guard !todo.isEmpty else { return out }
        let resLock = NSLock()
        var done = 0
        let chunk = 8
        DispatchQueue.concurrentPerform(iterations: (todo.count + chunk - 1) / chunk) { k in
            for u in todo[(k * chunk)..<min(todo.count, (k + 1) * chunk)] {
                let t = look(u)
                resLock.lock()
                if let t { out[u] = t; c[u.path] = t }
                done += 1
                let d = done
                resLock.unlock()
                if d % 8 == 0 || d == todo.count { progress(d, todo.count) }
            }
        }
        lock.lock()
        cache = c
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        try? enc.encode(c).write(to: file, options: .atomic)
        lock.unlock()
        return out
    }

    static func look(_ u: URL) -> PhotoTraits? {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 384]
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let (h, s, b) = colour(img)
        var labels: [String: Float] = [:]
        var print: Data?
        let classify = VNClassifyImageRequest()
        let fp = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: img, options: [:])
        try? handler.perform([classify, fp])
        for o in (classify.results ?? []).prefix(40) where o.confidence > 0.12 { labels[o.identifier] = o.confidence }
        if let f = fp.results?.first {
            // Unit-length floats, so similarity is a plain distance.
            var v: [Float] = []
            let n = f.elementCount
            f.data.withUnsafeBytes { raw in
                if f.elementType == .float { v = Array(raw.bindMemory(to: Float.self).prefix(n)) }
                else if f.elementType == .double { v = raw.bindMemory(to: Double.self).prefix(n).map(Float.init) }
            }
            let len = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
            if len > 0 { v = v.map { $0 / len } }
            print = v.withUnsafeBufferPointer { Data(buffer: $0) }
        }
        return PhotoTraits(hue: h, sat: s, bri: b, labels: labels, print: print, stamp: stamp(u))
    }

    /// The photo's colour: a hue weighted toward its vivid parts, how colourful it is, and how light.
    static func colour(_ img: CGImage) -> (Float, Float, Float) {
        let n = 24
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0.5) }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        var hx: Float = 0, hy: Float = 0, sat: Float = 0, bri: Float = 0
        for i in 0..<(n * n) {
            let r = Float(px[i * 4]) / 255, g = Float(px[i * 4 + 1]) / 255, b = Float(px[i * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
            let s = mx > 0 ? d / mx : 0
            var h: Float = 0
            if d > 0 {
                if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
                else if mx == g { h = (b - r) / d + 2 }
                else { h = (r - g) / d + 4 }
                h /= 6
                if h < 0 { h += 1 }
            }
            let w = s * mx
            hx += cos(h * 2 * .pi) * w; hy += sin(h * 2 * .pi) * w
            sat += s; bri += mx
        }
        var hue = atan2(hy, hx) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let count = Float(n * n)
        return (hue, sat / count, bri / count)
    }

    /// Photos that look alike but were made far apart: the closest pairs, each photo used once.
    static func rhymes(_ photos: [GlobePhoto], _ t: [URL: PhotoTraits], minKm: Double = 400, limit: Int = 10) -> [(GlobePhoto, GlobePhoto, Double)] {
        var ps = photos.filter { t[$0.url]?.print != nil }
        if ps.count > 1500 { ps = stride(from: 0, to: ps.count, by: ps.count / 1500 + 1).map { ps[$0] } }
        let vecs: [[Float]] = ps.map { p in t[p.url]!.print!.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
        var pairs: [(Float, Int, Int)] = []
        for i in 0..<ps.count {
            for j in (i + 1)..<ps.count where vecs[i].count == vecs[j].count {
                let km = LocationMatcher.distanceKm(ps[i].lat, ps[i].lon, ps[j].lat, ps[j].lon)
                guard km >= minKm else { continue }
                var d: Float = 0
                let a = vecs[i], b = vecs[j]
                for k in 0..<a.count { let x = a[k] - b[k]; d += x * x }
                pairs.append((d, i, j))
            }
        }
        pairs.sort { $0.0 < $1.0 }
        var used = Set<Int>(), places = Set<String>(), out: [(GlobePhoto, GlobePhoto, Double)] = []
        for (_, i, j) in pairs where !used.contains(i) && !used.contains(j) {
            // One pair per two places, so the list isn't the same trip twice.
            let a = ps[i].city ?? ps[i].cell, b = ps[j].city ?? ps[j].cell
            let key = a < b ? a + "|" + b : b + "|" + a
            guard !places.contains(key) else { continue }
            places.insert(key)
            used.insert(i); used.insert(j)
            out.append((ps[i], ps[j], LocationMatcher.distanceKm(ps[i].lat, ps[i].lon, ps[j].lat, ps[j].lon)))
            if out.count >= limit { break }
        }
        return out
    }

    /// Words worth suggesting for search: the commonest things Vision saw.
    static func suggestions(_ t: [URL: PhotoTraits], count: Int = 5) -> [String] {
        let boring: Set<String> = ["outdoor", "sky", "structure", "land", "plant", "material", "textile", "indoor", "adult", "people", "conveyance", "wood_processed",
                                     "vegetation", "liquid", "water", "blue_sky", "cloudy", "machine", "document", "clothing", "tool", "wood_natural", "grass",
                                     "rocks", "shrub", "cloud", "sign", "text", "art", "paper", "container", "furniture"]
        var tally: [String: Float] = [:]
        for v in t.values { for (l, c) in v.labels where c > 0.3 && !boring.contains(l) { tally[l, default: 0] += c } }
        return tally.sorted { $0.value > $1.value }.prefix(count).map { $0.key.replacingOccurrences(of: "_", with: " ") }
    }

    /// Does a photo match a search: what's in it, its theme, where, or the year.
    static func matches(_ q: String, _ p: GlobePhoto, _ t: PhotoTraits?, place: String?) -> Bool {
        let words = q.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !words.isEmpty else { return true }
        let year = String(Calendar.current.component(.year, from: p.date))
        let theme = GlobeSceneView.theme(t).lowercased()
        let hay = [place, p.place, p.city, p.region, p.country].compactMap { $0?.lowercased() }.joined(separator: " ")
        return words.allSatisfy { w in
            if w == year || hay.contains(w) || theme.contains(w) { return true }
            let stem = w.hasSuffix("s") ? String(w.dropLast()) : w
            return t?.labels.contains { (l, c) in c > 0.2 && (l.contains(stem) || l.replacingOccurrences(of: "_", with: " ").contains(w)) } ?? false
        }
    }
}
