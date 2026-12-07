// A made-up home folder for README screenshots, so they never show anyone's real files:
//   swift scripts/make-demo-home.swift /Users/Shared/maya [--wallpaper out.png]
// Painted landscape photos (with camera data, GPS and place names, so the globe and Photo Desk have
// something to show), documents with real text, a couple of projects, and Rewind activity in
// <home>/.rewind.json. Everything is drawn here; nothing is downloaded.
import AppKit
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: make-demo-home <dir> [--wallpaper out.png]"); exit(1) }
let home = URL(fileURLWithPath: args[1])
let fm = FileManager.default
let space = CGColorSpace(name: CGColorSpace.sRGB)!
var rng = SystemRandomNumberGenerator()

// MARK: painting

struct Look {
    var sky: [UInt32]            // top to horizon
    var sun: (x: CGFloat, y: CGFloat, r: CGFloat, color: UInt32)?
    var far: UInt32, near: UInt32 // ridge colours, farthest and nearest
    var layers = 5
    var jag: CGFloat = 1          // 0 = dunes, 1 = mountains
    var stars = false
    var lake = false
    var fog: UInt32? = nil
}

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> CGColor {
    func c(_ s: UInt32) -> CGFloat { CGFloat(s & 255) }
    let r = c(a >> 16) + (c(b >> 16) - c(a >> 16)) * t, g = c(a >> 8) + (c(b >> 8) - c(a >> 8)) * t, bl = c(a) + (c(b) - c(a)) * t
    return CGColor(srgbRed: r / 255, green: g / 255, blue: bl / 255, alpha: 1)
}

/// A seeded generator, so the same photo is drawn the same way every run.
struct Seeded: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
}

func paint(_ look: Look, w: Int, h: Int, seed: UInt64) -> CGImage {
    var r = Seeded(s: seed | 1)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let W = CGFloat(w), H = CGFloat(h)
    // Sky, top to horizon (Core Graphics' y runs up).
    let stops = (0..<look.sky.count).map { CGFloat($0) / CGFloat(look.sky.count - 1) }
    let sky = CGGradient(colorsSpace: space, colors: look.sky.map { rgb($0) } as CFArray, locations: stops)!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: H * 0.35), options: [.drawsAfterEndLocation])
    if look.stars {
        for _ in 0..<(w * h / 2600) {
            let x = CGFloat.random(in: 0..<W, using: &r), y = CGFloat.random(in: H * 0.45..<H, using: &r)
            let s = CGFloat.random(in: 0.4...1.6, using: &r) * W / 1800
            ctx.setFillColor(rgb(0xFFFFFF, CGFloat.random(in: 0.25...0.9, using: &r)))
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: s, height: s))
        }
    }
    if let sun = look.sun {
        let c = CGPoint(x: W * sun.x, y: H * sun.y), rad = W * sun.r
        let glow = CGGradient(colorsSpace: space, colors: [rgb(sun.color, 0.55), rgb(sun.color, 0.12), rgb(sun.color, 0)] as CFArray, locations: [0, 0.35, 1])!
        ctx.drawRadialGradient(glow, startCenter: c, startRadius: 0, endCenter: c, endRadius: rad * 9, options: [])
        ctx.setFillColor(rgb(0xFFF6E8, 0.95))
        ctx.fillEllipse(in: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
    }
    // Ridges, far to near: each a little lower, darker and more detailed.
    let n = look.layers
    for i in 0..<n {
        let t = CGFloat(i) / CGFloat(max(1, n - 1))
        let base = H * (0.62 - 0.5 * t * (look.lake ? 0.62 : 0.78))
        let amp = H * (0.16 - 0.06 * t) * (0.6 + 0.4 * look.jag)
        var phases: [CGFloat] = []
        for _ in 0..<6 { phases.append(CGFloat.random(in: 0..<(2 * .pi), using: &r)) }
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        var x: CGFloat = 0
        while x <= W {
            var y: CGFloat = 0, f: CGFloat = 1.6 / W * 2 * .pi, a: CGFloat = 1
            for k in 0..<6 {
                let s = sin(x * f + phases[k])
                y += (look.jag > 0.5 ? (1 - abs(s)) * 2 - 1 : s) * a
                f *= 2.1; a *= look.jag > 0.5 ? 0.48 : 0.35
            }
            p.addLine(to: CGPoint(x: x, y: base + y * amp * 0.5))
            x += max(1, W / 900)
        }
        p.addLine(to: CGPoint(x: W, y: 0))
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(mix(look.far, look.near, pow(t, 0.8)))
        ctx.fillPath()
        if let fog = look.fog, i < n - 1 {
            let band = CGGradient(colorsSpace: space, colors: [rgb(fog, 0), rgb(fog, 0.35), rgb(fog, 0)] as CFArray, locations: [0, 0.5, 1])!
            ctx.drawLinearGradient(band, start: CGPoint(x: 0, y: base - amp * 0.9), end: CGPoint(x: 0, y: base + amp * 0.1), options: [])
        }
        if look.lake && i == n - 2 {
            // Still water in front: the sky upside down, darker, with the sun's path across it.
            let top = base - amp * 0.75
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: top))
            ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: top), options: [])
            ctx.setFillColor(rgb(0x000000, 0.28)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: top))
            if let sun = look.sun {
                for k in 0..<40 {
                    let y = top - CGFloat(k) * top / 40, len = W * 0.12 * (1 - CGFloat(k) / 50)
                    ctx.setFillColor(rgb(sun.color, 0.25 * (1 - CGFloat(k) / 40)))
                    ctx.fill(CGRect(x: W * sun.x - len / 2 + CGFloat.random(in: -8...8, using: &r), y: y, width: len, height: max(1, H / 500)))
                }
            }
            ctx.restoreGState()
            break
        }
    }
    return ctx.makeImage()!
}

// MARK: files

func dir(_ rel: String) { try? fm.createDirectory(at: home.appendingPathComponent(rel), withIntermediateDirectories: true) }
func date(_ s: String) -> Date { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s)! }
func daysAgo(_ d: Double, _ hour: Double) -> Date {
    Calendar.current.startOfDay(for: Date()).addingTimeInterval(-d * 86400 + hour * 3600)
}
func stamp(_ rel: String, _ d: Date) {
    try? fm.setAttributes([.creationDate: d, .modificationDate: d], ofItemAtPath: home.appendingPathComponent(rel).path)
}
func text(_ rel: String, _ body: String, _ d: Date) {
    dir((rel as NSString).deletingLastPathComponent)
    try? body.write(to: home.appendingPathComponent(rel), atomically: true, encoding: .utf8)
    stamp(rel, d)
}
/// A file of a given size with nothing in it (sparse, so it costs no disk).
func blob(_ rel: String, _ mb: Double, _ d: Date) {
    dir((rel as NSString).deletingLastPathComponent)
    let u = home.appendingPathComponent(rel)
    fm.createFile(atPath: u.path, contents: nil)
    if let h = try? FileHandle(forWritingTo: u) { try? h.truncate(atOffset: UInt64(mb * 1_048_576)); try? h.close() }
    stamp(rel, d)
}
func pdf(_ rel: String, _ title: String, _ lines: [String], _ d: Date) {
    dir((rel as NSString).deletingLastPathComponent)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(home.appendingPathComponent(rel) as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = ns
    (title as NSString).draw(at: NSPoint(x: 64, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 26, weight: .semibold)])
    for (i, l) in lines.enumerated() {
        (l as NSString).draw(at: NSPoint(x: 64, y: 650 - i * 22), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.darkGray])
    }
    ctx.setStrokeColor(rgb(0x7A3FB8)); ctx.setLineWidth(3)
    ctx.move(to: CGPoint(x: 64, y: 680)); ctx.addLine(to: CGPoint(x: 160, y: 680)); ctx.strokePath()
    NSGraphicsContext.current = nil
    ctx.endPDFPage(); ctx.closePDF()
    stamp(rel, d)
}

struct Place { var name, city, region, country: String; var lat, lon, alt: Double }
func photo(_ rel: String, _ img: CGImage, taken: Date, at p: Place?, lens: String, focal: Double, f: Double, shutter: Double, iso: Int) {
    dir((rel as NSString).deletingLastPathComponent)
    let u = home.appendingPathComponent(rel)
    let fmt = DateFormatter(); fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
    var props: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: 0.86,
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T5"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: fmt.string(from: taken), kCGImagePropertyExifDateTimeDigitized: fmt.string(from: taken),
                                         kCGImagePropertyExifLensModel: lens, kCGImagePropertyExifFocalLength: focal, kCGImagePropertyExifFNumber: f,
                                         kCGImagePropertyExifExposureTime: shutter, kCGImagePropertyExifISOSpeedRatings: [iso]],
    ]
    if let p {
        props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: abs(p.lat), kCGImagePropertyGPSLatitudeRef: p.lat >= 0 ? "N" : "S",
                                                kCGImagePropertyGPSLongitude: abs(p.lon), kCGImagePropertyGPSLongitudeRef: p.lon >= 0 ? "E" : "W",
                                                kCGImagePropertyGPSAltitude: p.alt]
        props[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCSubLocation: p.name, kCGImagePropertyIPTCCity: p.city,
                                                 kCGImagePropertyIPTCProvinceState: p.region, kCGImagePropertyIPTCCountryPrimaryLocationName: p.country]
    }
    let dest = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, props as CFDictionary)
    CGImageDestinationFinalize(dest)
    stamp(rel, taken)
}

// MARK: wallpaper only

if let i = args.firstIndex(of: "--wallpaper"), i + 1 < args.count {
    let look = Look(sky: [0x0E0C16, 0x1E1530, 0x3B2450, 0x6A3F6E], sun: (0.72, 0.34, 0.016, 0xF2B6A0),
                    far: 0x3E2A55, near: 0x0B0A10, layers: 6, jag: 1, fog: 0x6A4A80)
    let img = paint(look, w: 2940, h: 1912, seed: 77)
    let rep = NSBitmapImageRep(cgImage: img)
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[i + 1]))
    print("wrote \(args[i + 1])")
    exit(0)
}

// MARK: the home

try? fm.removeItem(at: home)
for d in ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Pictures/Screenshots", "Projects", "Public", ".Trash"] { dir(d) }

let trips: [(folder: String, place: Place, when: String, looks: [Look])] = [
    ("Iceland", Place(name: "Reynisfjara", city: "Vík", region: "Southern Region", country: "Iceland", lat: 63.4044, lon: -19.0451, alt: 12), "2024-03-18 07:10", [
        Look(sky: [0x2B3A55, 0x6D7FA0, 0xD9A7A0, 0xF4D3B5], sun: (0.3, 0.42, 0.012, 0xFFD2A8), far: 0x7D8BA6, near: 0x1C2230, layers: 5, jag: 1, lake: true),
        Look(sky: [0x46576B, 0x8C9BAA, 0xC7CCD0], sun: nil, far: 0x8A97A6, near: 0x26303A, layers: 6, jag: 1, fog: 0xD6DCE0),
        Look(sky: [0x0B1022, 0x1B2846, 0x2F4468], sun: nil, far: 0x2A3A58, near: 0x070A12, layers: 4, jag: 1, stars: true),
    ]),
    ("Kyoto", Place(name: "Arashiyama", city: "Kyoto", region: "Kyoto", country: "Japan", lat: 35.0094, lon: 135.6668, alt: 60), "2024-11-22 16:40", [
        Look(sky: [0x3A2A4A, 0x9A5A6A, 0xE89A6A, 0xF6C98A], sun: (0.62, 0.4, 0.014, 0xFFC27A), far: 0xB0707A, near: 0x2A1620, layers: 6, jag: 0.4, fog: 0xF2B890),
        Look(sky: [0x56627A, 0xA8AFBF, 0xE6D9CF], sun: nil, far: 0x8E8898, near: 0x23222C, layers: 5, jag: 0.35, fog: 0xE8E2DA),
    ]),
    ("Yosemite", Place(name: "Tunnel View", city: "Yosemite Valley", region: "California", country: "United States", lat: 37.7156, lon: -119.6767, alt: 1340), "2025-06-14 19:42", [
        Look(sky: [0x3D5C8A, 0x8FA9C8, 0xF2C79A, 0xF8DDB0], sun: (0.8, 0.46, 0.013, 0xFFCF8A), far: 0x9AA6BC, near: 0x1E2A22, layers: 5, jag: 1, fog: 0xF4D8B8),
        Look(sky: [0x1E3B66, 0x4E78A8, 0x9CC0DE], sun: (0.2, 0.75, 0.01, 0xFFFFFF), far: 0x6E8AA8, near: 0x16241C, layers: 5, jag: 1, lake: true),
        Look(sky: [0x2A1E3A, 0x7A4A6A, 0xE0886A], sun: (0.5, 0.38, 0.016, 0xFFB070), far: 0x7A5A78, near: 0x140F18, layers: 4, jag: 1),
    ]),
    ("Patagonia", Place(name: "Laguna de los Tres", city: "El Chaltén", region: "Santa Cruz", country: "Argentina", lat: -49.2717, lon: -73.0433, alt: 1170), "2025-02-09 06:05", [
        Look(sky: [0x1E2440, 0x5A4A78, 0xE07A6A, 0xF7B48A], sun: (0.55, 0.4, 0.012, 0xFFB080), far: 0xC0707A, near: 0x1A1626, layers: 5, jag: 1, lake: true),
        Look(sky: [0x4A6688, 0x9CB4CC, 0xDCE6EE], sun: nil, far: 0xA6B8CA, near: 0x22303E, layers: 6, jag: 1, fog: 0xEEF2F6),
        Look(sky: [0x26304A, 0x56688A, 0xA0A8B8], sun: nil, far: 0x5E6E8A, near: 0x0E121A, layers: 5, jag: 1),
    ]),
    ("Lofoten", Place(name: "Reine", city: "Moskenes", region: "Nordland", country: "Norway", lat: 67.9326, lon: 13.0890, alt: 8), "2026-01-21 15:20", [
        Look(sky: [0x0A1226, 0x16284A, 0x2E5A7A, 0x5A9AA0], sun: nil, far: 0x2E4A66, near: 0x060A12, layers: 4, jag: 1, stars: true, lake: true),
        Look(sky: [0x3E5068, 0x7E92A8, 0xE0C8B8], sun: (0.15, 0.36, 0.01, 0xFFD0B0), far: 0x6A7E96, near: 0x141C26, layers: 5, jag: 1, lake: true),
    ]),
    ("Dolomites", Place(name: "Tre Cime di Lavaredo", city: "Auronzo di Cadore", region: "Veneto", country: "Italy", lat: 46.6186, lon: 12.3020, alt: 2320), "2026-07-03 05:50", [
        Look(sky: [0x2A3A6A, 0x7A8AC0, 0xF0B8A8, 0xFAD8C0], sun: (0.35, 0.44, 0.012, 0xFFC8A0), far: 0xB09AB8, near: 0x1E2430, layers: 6, jag: 1, fog: 0xF4D0C8),
        Look(sky: [0x3A6AA8, 0x82AEDC, 0xCFE4F4], sun: (0.82, 0.8, 0.01, 0xFFFFFF), far: 0x88A2C0, near: 0x24402A, layers: 5, jag: 1),
    ]),
    ("Namib", Place(name: "Sossusvlei", city: "Sesriem", region: "Hardap", country: "Namibia", lat: -24.7275, lon: 15.3426, alt: 580), "2026-09-12 17:55", [
        Look(sky: [0x3A5A8A, 0x8AAACA, 0xF0D0A0], sun: (0.7, 0.5, 0.012, 0xFFE0A0), far: 0xE8925A, near: 0x7A2E1A, layers: 5, jag: 0),
        Look(sky: [0x1A1A3A, 0x5A3A6A, 0xD87A5A, 0xF6B070], sun: (0.4, 0.38, 0.016, 0xFFB060), far: 0xC0603A, near: 0x3A140E, layers: 4, jag: 0),
    ]),
]
let lenses = [("XF16-55mmF2.8 R LM WR", 23.0), ("XF70-300mmF4-5.6 R LM OIS WR", 140.0), ("XF8-16mmF2.8 R LM WR", 10.0)]
var n = 3104
for trip in trips {
    for (k, look) in trip.looks.enumerated() {
        for burst in 0..<2 {
            let taken = date(trip.when).addingTimeInterval(Double(k * 1900 + burst * 4))
            let img = paint(look, w: 1800, h: 1200, seed: UInt64(n * 31 + k))
            let lens = lenses[(k + burst) % lenses.count]
            photo("Pictures/\(trip.folder) \(trip.when.prefix(4))/DSCF\(n).jpg", img, taken: taken, at: trip.place,
                  lens: lens.0, focal: lens.1, f: [8, 5.6, 11][k % 3], shutter: [1.0 / 250, 1.0 / 125, 1.0 / 60][(k + burst) % 3], iso: [160, 320, 800][k % 3])
            n += 1
        }
    }
}

// Documents and projects, dated over the last weeks.
text("Documents/Field notes.md", """
# Field notes

## Laguna de los Tres, 9 Feb
Left El Chaltén at 01:30. Headlamps off by the last climb; the towers went red at 06:05 for about four minutes.
Shot wide (10 mm) for the lake, then 140 mm for the summit cornice.

## Reine, 21 Jan
Blue hour lasts most of the day. Tripod in the snow, 8 s at f/8. The village lights come on around 15:00.
""", daysAgo(2, 21))
text("Documents/Packing list.md", "# Packing list\n\n- Tripod and L-bracket\n- Two batteries per day\n- Rain shell\n- Card wallet (4 × 128 GB)\n", daysAgo(9, 19))
pdf("Documents/Lease renewal 2027.pdf", "Lease renewal", ["Term: 12 months from 1 February 2027", "Monthly rent: unchanged", "Signed copy due by 15 December"], daysAgo(5, 11))
pdf("Documents/Print order — Patagonia.pdf", "Print order", ["3 × 40 × 60 cm, matte cotton rag", "1 × 70 × 100 cm, framed", "Ships in 6–8 working days"], daysAgo(1, 16))
blob("Documents/Portfolio review.key", 48.2, daysAgo(3, 15))
blob("Documents/Budget 2027.numbers", 0.4, daysAgo(4, 10))
text("Documents/Recipes/Pan con tomate.md", "# Pan con tomate\n\nGrate two ripe tomatoes, salt, good olive oil, toasted sourdough, a rub of garlic.\n", daysAgo(20, 18))
text("Documents/Recipes/Miso soup.md", "# Miso soup\n\nDashi, white miso off the heat, silken tofu, wakame, spring onion.\n", daysAgo(24, 19))

pdf("Downloads/Torres del Paine — W Trek map.pdf", "W Trek", ["Day 1: Las Torres to Chileno, 9 km", "Day 2: Chileno to Los Cuernos", "Day 3: Valle Francés"], daysAgo(6, 20.5))
pdf("Downloads/Boarding pass LH 1863.pdf", "Boarding pass", ["Gate B44 · Seat 23A", "Boarding 06:25"], daysAgo(8, 7))
blob("Downloads/Topo maps Norway.zip", 212, daysAgo(10, 22))
blob("Downloads/Firmware X-T5 v4.10.dmg", 96.5, daysAgo(12, 9))
photo("Downloads/Shared from Anna.jpg", paint(trips[1].looks[0], w: 1600, h: 1067, seed: 5), taken: daysAgo(3, 20), at: nil, lens: "XF16-55mmF2.8 R LM WR", focal: 18, f: 4, shutter: 1.0 / 60, iso: 1600)

text("Projects/field-guide-site/README.md", "# Field guide site\n\nA static site of trip notes and photos. `npm run dev` to preview.\n", daysAgo(0, 10))
text("Projects/field-guide-site/index.html", "<!doctype html>\n<html lang=\"en\">\n<title>Field guide</title>\n<link rel=\"stylesheet\" href=\"styles.css\">\n<main id=\"trips\"></main>\n<script src=\"app.js\"></script>\n", daysAgo(0, 11))
text("Projects/field-guide-site/styles.css", ":root { --ink: #16141c; --paper: #f6f3ee; }\nbody { font: 17px/1.6 system-ui; color: var(--ink); background: var(--paper); }\n", daysAgo(0, 11.5))
text("Projects/field-guide-site/app.js", "const trips = await fetch('trips.json').then(r => r.json());\ndocument.querySelector('#trips').append(...trips.map(card));\n", daysAgo(1, 15))
text("Projects/field-guide-site/trips.json", "[{\"name\": \"Patagonia\", \"year\": 2025}, {\"name\": \"Lofoten\", \"year\": 2026}]\n", daysAgo(1, 14))
text("Projects/Photo book/Sequence.md", "# Sequence\n\n1. Reine, blue hour\n2. Laguna de los Tres\n3. Tunnel View\n4. Sossusvlei\n", daysAgo(2, 17))
blob("Projects/Photo book/Layout v3.indd", 18.6, daysAgo(2, 18))
blob("Movies/Lofoten timelapse.mov", 842, daysAgo(14, 21))
blob("Music/Field recordings/Reine harbour.wav", 64.3, daysAgo(30, 9))
for (rel, d) in [("Documents/Recipes", 20.0), ("Projects/field-guide-site", 0.0), ("Projects/Photo book", 2.0), ("Pictures/Screenshots", 9.0), ("Desktop", 0.5), ("Documents", 1.0), ("Downloads", 3.0), ("Pictures", 6.0), ("Projects", 0.4), ("Movies", 14.0), ("Music", 30.0), ("Public", 60.0)] {
    stamp(rel, daysAgo(d, 12))
}

// Rewind activity for the demo (Spotlight's dates for /Users/Shared aren't a home folder's).
struct Ev: Encodable { var path: String; var date: Double; var action: String; var source: String? }
var evs: [Ev] = []
func ev(_ rel: String, _ d: Date, _ a: String, _ src: String? = nil) { evs.append(Ev(path: home.appendingPathComponent(rel).path, date: d.timeIntervalSince1970, action: a, source: src)) }
for (i, f) in ["README.md", "index.html", "styles.css"].enumerated() { ev("Projects/field-guide-site/\(f)", daysAgo(0, 10 + Double(i) * 0.5), "edited") }
for (i, f) in ["app.js", "trips.json"].enumerated() { ev("Projects/field-guide-site/\(f)", daysAgo(1, 14 + Double(i)), i == 0 ? "edited" : "created") }
ev("Documents/Print order — Patagonia.pdf", daysAgo(1, 16), "created")
ev("Projects/Photo book/Sequence.md", daysAgo(2, 17), "edited"); ev("Projects/Photo book/Layout v3.indd", daysAgo(2, 18), "edited")
ev("Documents/Field notes.md", daysAgo(2, 21), "edited")
ev("Documents/Portfolio review.key", daysAgo(3, 15), "opened")
ev("Downloads/Shared from Anna.jpg", daysAgo(3, 20), "downloaded", "photos.example.com")
ev("Documents/Budget 2027.numbers", daysAgo(4, 10), "edited")
ev("Documents/Lease renewal 2027.pdf", daysAgo(5, 11), "opened")
ev("Downloads/Torres del Paine — W Trek map.pdf", daysAgo(6, 20.5), "downloaded", "parks.example.org")
ev("Downloads/Boarding pass LH 1863.pdf", daysAgo(8, 7), "downloaded", "airline.example.com")
ev("Documents/Packing list.md", daysAgo(9, 19), "edited")
ev("Downloads/Topo maps Norway.zip", daysAgo(10, 22), "downloaded", "maps.example.no")
ev("Downloads/Firmware X-T5 v4.10.dmg", daysAgo(12, 9), "downloaded", "firmware.example.com")
let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
try enc.encode(evs).write(to: home.appendingPathComponent(".rewind.json"))
print("wrote \(home.path): \(n - 3104) photos")
