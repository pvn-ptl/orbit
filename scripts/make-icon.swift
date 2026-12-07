// Draws Orbit's app icon into an .iconset folder. Three styles:
//   dial   — the tile is a machined dial in anodized purple; a steel ball rides an engraved track (default)
//   ring   — a matte ceramic ring at an angle, like a planet's, with a small moon in front
//   orrery — an observatory instrument at night: orbits around a warm sun, three bodies
// Usage: swift scripts/make-icon.swift build/Orbit.iconset [style]
//        swift scripts/make-icon.swift --sheet out.png   (all three, large and small, for choosing)
import AppKit

let args = CommandLine.arguments
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
func hex(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { rgb(CGFloat((h >> 16) & 255) / 255, CGFloat((h >> 8) & 255) / 255, CGFloat(h & 255) / 255, a) }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ colors: [CGColor], _ locs: [CGFloat]? = nil) -> CGGradient { CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)! }

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

func tileBase(_ ctx: CGContext, _ colors: [CGColor], _ locs: [CGFloat]? = nil) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(tilePath); ctx.setFillColor(colors.last!); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    ctx.drawLinearGradient(gradient(colors, locs), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()
}

func tileRim(_ ctx: CGContext, _ a: CGFloat) {
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
    ctx.setLineWidth(3)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(1, 1, 1, a), rgb(1, 1, 1, 0)]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()
}

func fill(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint, locs: [CGFloat]? = nil) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(gradient(colors, locs), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// MARK: shared parts

func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2) }

/// A matte sphere lit from the upper left, with its contact shadow; `bounce` tints the shaded edge with what's below.
func sphere(_ ctx: CGContext, _ c: CGPoint, _ r: CGFloat, _ colors: [CGColor], bounce: CGColor? = nil, shadow: CGFloat = 0.35) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: r * 0.12, height: -r * 0.22), blur: r * 0.45, color: rgb(0, 0, 0, shadow))
    ctx.setFillColor(colors.last!); ctx.fillEllipse(in: circle(c, r))
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: circle(c, r)); ctx.clip()
    let hl = CGPoint(x: c.x - r * 0.35, y: c.y + r * 0.42)
    ctx.drawRadialGradient(gradient(colors, [0, 0.3, 0.8, 1]), startCenter: hl, startRadius: 0, endCenter: c, endRadius: r * 1.02, options: [.drawsAfterEndLocation])
    if let bounce {
        ctx.drawLinearGradient(gradient([bounce, bounce.copy(alpha: 0)!]), start: CGPoint(x: c.x, y: c.y - r), end: CGPoint(x: c.x, y: c.y - r * 0.2), options: [])
    }
    ctx.restoreGState()
}

/// Pressed into the surface: the floor a shade darker, shaded by the walls from the light above, the lower lips lit.
func engrave(_ ctx: CGContext, _ shape: CGPath, floor: CGColor, small: Bool) {
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip(using: .evenOdd)
    ctx.setFillColor(floor); ctx.fill(tile)
    if !small {
        let outside = CGMutablePath()
        outside.addRect(tile.insetBy(dx: -300, dy: -300)); outside.addPath(shape)
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 12, color: rgb(0, 0, 0, 0.55))
        ctx.addPath(outside); ctx.setFillColor(rgb(0, 0, 0, 1)); ctx.fillPath(using: .evenOdd)
    }
    ctx.restoreGState()
}

// MARK: dial

/// The sheen of brushed metal turned around the centre: light lobes at upper left and lower right, dark between.
/// Worked out per pixel from its angle (no conic gradients in Core Graphics), once.
let sheen: CGImage = {
    let n = 1024
    var px = [UInt8](repeating: 0, count: n * n * 4)
    for y in 0..<n {
        for x in 0..<n {
            let th = atan2(Double(n - 1 - y) + 0.5 - 512, Double(x) + 0.5 - 512)   // memory row 0 is the top
            let v = cos(2 * (th - 0.75 * .pi))
            let a = v > 0 ? 0.17 * v * v : 0.13 * v * v
            let i = (y * n + x) * 4, ink = UInt8((v > 0 ? a : 0) * 255)
            px[i] = ink; px[i + 1] = ink; px[i + 2] = ink; px[i + 3] = UInt8(a * 255)
        }
    }
    let bmp = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return bmp.makeImage()!
}()

/// The tile is a machined dial in anodized purple: fine concentric brushing with its sheen, an engraved track, a steel
/// ball riding it, and a folder pressed into the middle.
func drawDial(_ ctx: CGContext, small: Bool) {
    tileBase(ctx, [hex(0xA25AD9), hex(0x8A45C4), hex(0x7033A8)], [0, 0.55, 1])
    let c = CGPoint(x: 512, y: 512)
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    if !small {
        var r: CGFloat = 4, k = 0
        while r < 620 {
            ctx.setStrokeColor(k % 2 == 0 ? rgb(1, 1, 1, 0.03) : rgb(0, 0, 0, 0.035))
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: circle(c, r))
            r += 2.2 + CGFloat((k * 37) % 7) * 0.3
            k += 1
        }
    }
    // Brushed metal catches the light in two opposite lobes.
    ctx.draw(sheen, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    ctx.restoreGState()

    // The track.
    let R: CGFloat = 262, w: CGFloat = small ? 84 : 58
    let track = CGMutablePath()
    track.addEllipse(in: circle(c, R + w / 2)); track.addEllipse(in: circle(c, R - w / 2))
    engrave(ctx, track, floor: hex(0x5C278C), small: small)
    if !small {
        for (r, lower) in [(R + w / 2, true), (R - w / 2, false)] {
            ctx.saveGState()
            ctx.addEllipse(in: circle(c, r)); ctx.setLineWidth(3); ctx.replacePathWithStrokedPath(); ctx.clip()
            let edge = lower ? c.y - r : c.y + r
            ctx.drawLinearGradient(gradient([rgb(1, 1, 1, 0.4), rgb(1, 1, 1, 0)]), start: CGPoint(x: c.x, y: edge), end: CGPoint(x: c.x, y: c.y), options: [])
            ctx.restoreGState()
        }
    }

    // A folder pressed into the middle.
    let fw: CGFloat = small ? 250 : 216, fh: CGFloat = fw * 0.72
    let f = CGRect(x: c.x - fw / 2, y: c.y - fh / 2 - 6, width: fw, height: fh)
    // One outline: the body, and the tab rising from its top left.
    let rr: CGFloat = fw * 0.1, tabW = fw * 0.42, tabH = fh * 0.16
    let folder = CGMutablePath()
    folder.move(to: CGPoint(x: f.minX + rr, y: f.minY))
    folder.addLine(to: CGPoint(x: f.maxX - rr, y: f.minY))
    folder.addArc(tangent1End: CGPoint(x: f.maxX, y: f.minY), tangent2End: CGPoint(x: f.maxX, y: f.minY + rr), radius: rr)
    folder.addLine(to: CGPoint(x: f.maxX, y: f.maxY - rr))
    folder.addArc(tangent1End: CGPoint(x: f.maxX, y: f.maxY), tangent2End: CGPoint(x: f.maxX - rr, y: f.maxY), radius: rr)
    folder.addLine(to: CGPoint(x: f.minX + tabW + tabH * 0.6, y: f.maxY))
    folder.addCurve(to: CGPoint(x: f.minX + tabW - tabH * 0.2, y: f.maxY + tabH),
                    control1: CGPoint(x: f.minX + tabW + tabH * 0.15, y: f.maxY), control2: CGPoint(x: f.minX + tabW + tabH * 0.1, y: f.maxY + tabH))
    folder.addLine(to: CGPoint(x: f.minX + rr * 0.8, y: f.maxY + tabH))
    folder.addArc(tangent1End: CGPoint(x: f.minX, y: f.maxY + tabH), tangent2End: CGPoint(x: f.minX, y: f.maxY + tabH - rr * 0.8), radius: rr * 0.8)
    folder.addLine(to: CGPoint(x: f.minX, y: f.minY + rr))
    folder.addArc(tangent1End: CGPoint(x: f.minX, y: f.minY), tangent2End: CGPoint(x: f.minX + rr, y: f.minY), radius: rr)
    folder.closeSubpath()
    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    engrave(ctx, folder, floor: hex(0x6B2EA0), small: small)
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // The ball, in the track at the lower right.
    let t: CGFloat = -0.27 * .pi
    sphere(ctx, CGPoint(x: c.x + R * cos(t), y: c.y + R * sin(t)), small ? 64 : 42,
           [hex(0xFFFFFF), hex(0xE3E1E6), hex(0x9C99A3), hex(0x6E6A76)], bounce: hex(0xA25AD9, 0.45), shadow: 0.5)
    tileRim(ctx, 0.35)
}

// MARK: ring

/// A matte ceramic ring at an angle, like a planet's: a lit top face, its side wall showing at the front and inside the
/// far edge, and a small moon passing in front.
func drawRing(_ ctx: CGContext, small: Bool) {
    tileBase(ctx, [hex(0xF6F4F0), hex(0xEBE8E2), hex(0xDDD9D2)], [0, 0.6, 1])
    let c = CGPoint(x: 512, y: 548), tilt: CGFloat = -0.28, k: CGFloat = 0.46
    let ro: CGFloat = 318, ri: CGFloat = small ? 172 : 196, h: CGFloat = small ? 58 : 50
    func washer(_ dy: CGFloat) -> CGPath {
        let p = CGMutablePath(), t = CGAffineTransform(translationX: c.x, y: c.y - dy).rotated(by: tilt)
        p.addEllipse(in: CGRect(x: -ro, y: -ro * k, width: ro * 2, height: ro * k * 2), transform: t)
        p.addEllipse(in: CGRect(x: -ri, y: -ri * k, width: ri * 2, height: ri * k * 2), transform: t)
        return p
    }
    let top = washer(0), base = washer(h)
    // Side wall: the ring's underside shows below the face at the front, and inside the hole at the back.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -34), blur: 44, color: rgb(0.25, 0.1, 0.35, 0.3))
    ctx.addPath(base); ctx.setFillColor(hex(0x5A1F8A)); ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(base); ctx.clip(using: .evenOdd)
    ctx.drawLinearGradient(gradient([hex(0x8B3CC4), hex(0x5A1F8A)]), start: CGPoint(x: 512, y: c.y + 40), end: CGPoint(x: 512, y: c.y - ro * k - h), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
    // Top face, lit from above: lighter at the far edge.
    ctx.saveGState()
    ctx.addPath(top); ctx.clip(using: .evenOdd)
    ctx.drawLinearGradient(gradient([hex(0xC98AF0), hex(0xA857DD), hex(0x8E3FC8)], [0, 0.55, 1]),
                           start: CGPoint(x: 512, y: c.y + ro * k + 60), end: CGPoint(x: 512, y: c.y - ro * k - 40), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
    if !small {
        // The front edge catches a line of light where face meets wall.
        ctx.saveGState()
        ctx.addPath(top); ctx.setLineWidth(3); ctx.replacePathWithStrokedPath(); ctx.clip()
        ctx.drawLinearGradient(gradient([rgb(1, 1, 1, 0), rgb(1, 1, 1, 0.45)]), start: CGPoint(x: 512, y: c.y), end: CGPoint(x: 512, y: c.y - ro * k), options: [])
        ctx.restoreGState()
    }
    // The moon, in front of the ring's near edge.
    let mt: CGFloat = -0.68 * .pi
    let mx = ro * 0.98 * cos(mt), my = ro * k * sin(mt)
    let m = CGPoint(x: c.x + mx * cos(tilt) - my * sin(tilt), y: c.y + mx * sin(tilt) + my * cos(tilt) - h * 0.2)
    sphere(ctx, m, small ? 64 : 50, [hex(0xFFFFFF), hex(0xF1EEE8), hex(0xC9C3B8), hex(0x9E978B)], bounce: hex(0xA857DD, 0.3), shadow: 0.32)
    tileRim(ctx, 0.7)
}

// MARK: orrery

/// An observatory instrument at night: thin orbits around a warm sun, three bodies, the nearest in Orbit's purple.
func drawOrrery(_ ctx: CGContext, small: Bool) {
    tileBase(ctx, [hex(0x252838), hex(0x181A25), hex(0x11121A)], [0, 0.55, 1])
    let c = CGPoint(x: 512, y: 512), tilt: CGFloat = -0.32, squash: CGFloat = 0.42
    func pt(_ R: CGFloat, _ t: CGFloat) -> CGPoint {
        let x = R * cos(t), y = R * squash * sin(t)
        return CGPoint(x: c.x + x * cos(tilt) - y * sin(tilt), y: c.y + x * sin(tilt) + y * cos(tilt))
    }
    let orbits: [(CGFloat, CGFloat, CGFloat, [CGColor])] = [
        (170, 0.35 * .pi, small ? 34 : 26, [hex(0xFFFFFF), hex(0xD6D3DC), hex(0x8E8A98), hex(0x5D5966)]),
        (275, -0.30 * .pi, small ? 60 : 46, [hex(0xE7B6FF), hex(0xB264E6), hex(0x7E33B5), hex(0x4E1C78)]),
        (370, 0.80 * .pi, small ? 30 : 20, [hex(0xFFFFFF), hex(0xF0E9DC), hex(0xB7AE9E), hex(0x7E7668)]),
    ]
    for (R, _, _, _) in orbits {
        let p = CGMutablePath()
        p.addEllipse(in: CGRect(x: -R, y: -R * squash, width: 2 * R, height: 2 * R * squash),
                     transform: CGAffineTransform(translationX: c.x, y: c.y).rotated(by: tilt))
        ctx.addPath(p); ctx.setLineWidth(small ? 20 : 5); ctx.setStrokeColor(hex(0xC9B99A, small ? 0.6 : 0.5)); ctx.strokePath()
    }
    sphere(ctx, c, small ? 84 : 70, [hex(0xFFF8EA), hex(0xF6E2BC), hex(0xD9B67E), hex(0xA9834F)], shadow: 0.0)
    for (R, t, r, colors) in orbits { sphere(ctx, pt(R, t), r, colors, shadow: 0.45) }
    tileRim(ctx, 0.12)
}

func draw(_ px: Int, style: String) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let small = px <= 64
    switch style {
    case "ring": drawRing(ctx, small: small)
    case "orrery": drawOrrery(ctx, small: small)
    default: drawDial(ctx, small: small)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

if args.count > 2, args[1] == "--sheet" {
    let styles = ["dial", "ring", "orrery"]
    let W = 3 * 560, H = 700
    let sheet = NSImage(size: NSSize(width: W, height: H), flipped: false) { r in
        NSColor(srgbRed: 0.93, green: 0.94, blue: 0.97, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: W, height: H / 2).fill()
        NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1).setFill(); NSRect(x: 0, y: H / 2, width: W, height: H / 2).fill()
        for (i, s) in styles.enumerated() {
            let x = CGFloat(i * 560)
            func put(_ r: NSBitmapImageRep, _ rect: NSRect) { r.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil) }
            put(draw(512, style: s), NSRect(x: x + 24, y: 360, width: 320, height: 320))
            for (k, sz) in [128, 64, 32].enumerated() {
                let img = draw(sz * 2, style: s)
                put(img, NSRect(x: x + 370, y: 560 - CGFloat(k) * 110, width: CGFloat(sz), height: CGFloat(sz)))
                put(img, NSRect(x: x + 370, y: 210 - CGFloat(k) * 80, width: CGFloat(sz) * 0.7, height: CGFloat(sz) * 0.7))
            }
            put(draw(512, style: s), NSRect(x: x + 24, y: 20, width: 300, height: 300))
            (s as NSString).draw(at: NSPoint(x: x + 30, y: 335), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: NSColor.gray])
        }
        return true
    }
    let tiff = sheet.tiffRepresentation!
    try! NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
    print("wrote \(args[2])")
    exit(0)
}

let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "Orbit.iconset")
let style = args.count > 2 ? args[2] : "dial"
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px, style: style).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(name).png"))
}
print("wrote \(out.path) (\(style))")
