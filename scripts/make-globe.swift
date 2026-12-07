// Renders the photo globe's surface from Natural Earth (public domain, naturalearthdata.com):
//   swift scripts/make-globe.swift <data-dir> <out-dir>
// <data-dir> holds the GeoJSON files (github.com/nvkelso/natural-earth-vector, geojson/) and sr/SR_50M.tif.
// Writes <out-dir>/earth.jpg (an equirectangular texture: silver relief on a dark sea with depth bands)
// and <out-dir>/lines.bin (coastlines, borders and state lines as polylines, drawn crisp in 3D).
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: make-globe <data-dir> <out-dir>"); exit(1) }
let data = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let W = 8192, H = 4096

typealias Ring = [(Double, Double)]   // (lon, lat)

/// Polygons as outer + holes, and lines, from a GeoJSON file.
func geo(_ name: String) -> (polys: [[Ring]], lines: [Ring]) {
    let d = try! Data(contentsOf: data.appendingPathComponent(name + ".geojson"))
    let j = try! JSONSerialization.jsonObject(with: d) as! [String: Any]
    var polys: [[Ring]] = [], lines: [Ring] = []
    func ring(_ a: Any) -> Ring { (a as! [[Double]]).map { ($0[0], $0[1]) } }
    for f in j["features"] as! [[String: Any]] {
        guard let g = f["geometry"] as? [String: Any], let t = g["type"] as? String else { continue }
        let c = g["coordinates"]!
        switch t {
        case "Polygon": polys.append((c as! [Any]).map(ring))
        case "MultiPolygon": for p in c as! [Any] { polys.append((p as! [Any]).map(ring)) }
        case "LineString": lines.append(ring(c))
        case "MultiLineString": for l in c as! [Any] { lines.append(ring(l)) }
        default: break
        }
    }
    return (polys, lines)
}

func px(_ p: (Double, Double)) -> CGPoint { CGPoint(x: (p.0 + 180) / 360 * Double(W), y: (p.1 + 90) / 180 * Double(H)) }
func path(_ polys: [[Ring]]) -> CGPath {
    let m = CGMutablePath()
    for poly in polys { for r in poly where r.count > 2 { m.addLines(between: r.map(px)); m.closeSubpath() } }
    return m
}
func linePath(_ lines: [Ring]) -> CGPath {
    let m = CGMutablePath()
    for l in lines where l.count > 1 { m.addLines(between: l.map(px)) }
    return m
}

let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: rgb, components: [r / 255, g / 255, b / 255, a])! }

// 1. The sea: a shelf colour, then each depth band darker, each edge a faint contour line.
let sea = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sea.setFillColor(color(40, 58, 98)); sea.fill(CGRect(x: 0, y: 0, width: W, height: H))
let depths: [(String, (Double, Double, Double))] = [
    ("ne_10m_bathymetry_K_200", (30, 46, 84)), ("ne_10m_bathymetry_J_1000", (25, 39, 74)), ("ne_10m_bathymetry_I_2000", (21, 34, 66)),
    ("ne_10m_bathymetry_H_3000", (18, 30, 60)), ("ne_10m_bathymetry_G_4000", (15, 26, 53)), ("ne_10m_bathymetry_F_5000", (12, 22, 46)),
    ("ne_10m_bathymetry_E_6000", (10, 18, 40)),
]
for (name, c) in depths {
    let p = path(geo(name).polys)
    sea.addPath(p); sea.setFillColor(color(c.0, c.1, c.2)); sea.fillPath(using: .evenOdd)
    sea.addPath(p); sea.setStrokeColor(color(150, 175, 230, 0.16)); sea.setLineWidth(1.1); sea.strokePath()
    print("sea:", name)
}

// 2. Where the land is (lakes cut out), as an anti-aliased mask.
let land = geo("ne_50m_land"), lakes = geo("ne_50m_lakes")
let mask = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
mask.setFillColor(gray: 1, alpha: 1); mask.addPath(path(land.polys)); mask.fillPath(using: .evenOdd)
mask.setFillColor(gray: 0, alpha: 1); mask.addPath(path(lakes.polys)); mask.fillPath(using: .evenOdd)

// 3. The relief, at texture size.
let srSrc = CGImageSourceCreateWithURL(data.appendingPathComponent("sr/SR_50M.tif") as CFURL, nil)!
let srImg = CGImageSourceCreateImageAtIndex(srSrc, 0, nil)!
let relief = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
relief.interpolationQuality = .high
relief.draw(srImg, in: CGRect(x: 0, y: 0, width: W, height: H))
print("relief drawn")

// 4. Land colour from the relief: lowlands a pale periwinkle, light slopes near white, shadowed slopes deeper blue.
let sp = sea.data!.assumingMemoryBound(to: UInt8.self)
let mp = mask.data!.assumingMemoryBound(to: UInt8.self)
let rp = relief.data!.assumingMemoryBound(to: UInt8.self)
var sum = 0.0, n = 0.0
for i in stride(from: 0, to: W * H, by: 97) where mp[i] > 200 { sum += Double(rp[i]); n += 1 }
let mean = sum / max(1, n)
print("relief mean on land:", mean)
for y in 0..<H {
    for x in 0..<W {
        let i = y * W + x
        let m = Double(mp[i]) / 255
        guard m > 0 else { continue }
        let s = (Double(rp[i]) - mean) / 64            // ~ -1 … +1
        let k = max(0, min(1.25, 0.86 + 0.42 * s))
        // Slight latitude cooling: poles whiter, like snow.
        let lat = 90 - (Double(y) + 0.5) / Double(H) * 180
        let ice = max(0, (abs(lat) - 60) / 30)
        var r = (168 + 40 * ice) * k, g = (184 + 36 * ice) * k, b = (226 + 22 * ice) * k
        r = min(255, r); g = min(255, g); b = min(255, b)
        let o = i * 4
        sp[o] = UInt8(Double(sp[o]) * (1 - m) + r * m)
        sp[o + 1] = UInt8(Double(sp[o + 1]) * (1 - m) + g * m)
        sp[o + 2] = UInt8(Double(sp[o + 2]) * (1 - m) + b * m)
    }
}
print("land coloured")

// 5. A soft bright edge along every coast, as in a lit glass globe.
sea.setShadow(offset: .zero, blur: 7, color: color(190, 210, 255, 0.85))
sea.addPath(path(land.polys)); sea.setStrokeColor(color(225, 234, 255, 0.55)); sea.setLineWidth(1.4); sea.strokePath()
sea.setShadow(offset: .zero, blur: 0, color: nil)
sea.addPath(path(lakes.polys)); sea.setStrokeColor(color(225, 234, 255, 0.35)); sea.setLineWidth(1); sea.strokePath()

let img = sea.makeImage()!
let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent("earth.jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
CGImageDestinationFinalize(dest)
print("wrote earth.jpg")

// 6. Lines for 3D: [magic "OGL1"][layer count] then per layer [polyline count] and per polyline [point count][lat, lon Float32 …].
func simplify(_ r: Ring, tol: Double) -> Ring {
    guard r.count > 2 else { return r }
    var keep = [Bool](repeating: false, count: r.count); keep[0] = true; keep[r.count - 1] = true
    var stack = [(0, r.count - 1)]
    while let (a, b) = stack.popLast() {
        var best = 0.0, bi = -1
        let (ax, ay) = r[a], (bx, by) = r[b]
        let dx = bx - ax, dy = by - ay, len = max(1e-12, (dx * dx + dy * dy).squareRoot())
        for i in (a + 1)..<b {
            let d = abs(dy * r[i].0 - dx * r[i].1 + bx * ay - by * ax) / len
            if d > best { best = d; bi = i }
        }
        if best > tol, bi > 0 { keep[bi] = true; stack.append((a, bi)); stack.append((bi, b)) }
    }
    return r.indices.filter { keep[$0] }.map { r[$0] }
}
var bin = Data("OGL1".utf8)
func u32(_ v: Int) { var x = UInt32(v).littleEndian; bin.append(Data(bytes: &x, count: 4)) }
func f32(_ v: Double) { var x = Float(v).bitPattern.littleEndian; bin.append(Data(bytes: &x, count: 4)) }
let layers = [geo("ne_50m_coastline").lines, geo("ne_50m_admin_0_boundary_lines_land").lines, geo("ne_50m_admin_1_states_provinces_lines").lines]
u32(layers.count)
var pts = 0
for l in layers {
    let simple = l.map { simplify($0, tol: 0.015) }.filter { $0.count > 1 }
    u32(simple.count)
    for r in simple { u32(r.count); for p in r { f32(p.1); f32(p.0); pts += 1 } }
}
try! bin.write(to: out.appendingPathComponent("lines.bin"))
print("wrote lines.bin:", pts, "points,", bin.count / 1024, "KB")
