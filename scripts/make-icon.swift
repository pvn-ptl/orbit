// Draws Orbit's app icon into an .iconset folder. Original designs, three styles, each with the orbit line the app
// uses for progress (a track, the part reached, a planet riding its end):
//   orbit — graphite tile, a purple folder ringed by the orbit (default)
//   paper — the same on a porcelain tile, the orbit in graphite
//   panes — graphite tile, two panes side by side, the active one purple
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

/// A folder in one hue: the back a shade deeper, the front a little lighter at the top. No gloss.
func folder(_ ctx: CGContext, hue top: CGColor, _ bottom: CGColor, back: CGColor) {
    let bx: CGFloat = 232, by: CGFloat = 300, bw: CGFloat = 560, bh: CGFloat = 372, r: CGFloat = 48
    let p = CGMutablePath()
    p.move(to: CGPoint(x: bx + r, y: by))
    p.addLine(to: CGPoint(x: bx + bw - r, y: by))
    p.addArc(tangent1End: CGPoint(x: bx + bw, y: by), tangent2End: CGPoint(x: bx + bw, y: by + r), radius: r)
    p.addLine(to: CGPoint(x: bx + bw, y: by + bh - r))
    p.addArc(tangent1End: CGPoint(x: bx + bw, y: by + bh), tangent2End: CGPoint(x: bx + bw - r, y: by + bh), radius: r)
    p.addLine(to: CGPoint(x: bx + 262, y: by + bh))
    p.addCurve(to: CGPoint(x: bx + 212, y: by + bh + 42), control1: CGPoint(x: bx + 238, y: by + bh), control2: CGPoint(x: bx + 236, y: by + bh + 42))
    p.addLine(to: CGPoint(x: bx + 36, y: by + bh + 42))
    p.addArc(tangent1End: CGPoint(x: bx, y: by + bh + 42), tangent2End: CGPoint(x: bx, y: by + bh + 6), radius: 36)
    p.addLine(to: CGPoint(x: bx, y: by + r))
    p.addArc(tangent1End: CGPoint(x: bx, y: by), tangent2End: CGPoint(x: bx + r, y: by), radius: r)
    p.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0, 0, 0, 0.28))
    ctx.addPath(p); ctx.setFillColor(back); ctx.fillPath()
    ctx.restoreGState()
    let front = CGPath(roundedRect: CGRect(x: 216, y: 280, width: 592, height: 352), cornerWidth: 46, cornerHeight: 46, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(0, 0, 0, 0.30))
    ctx.addPath(front); ctx.setFillColor(bottom); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, front, [top, bottom], from: CGPoint(x: 512, y: 632), to: CGPoint(x: 512, y: 280))
    // One hairline of light along the top edge.
    ctx.saveGState()
    ctx.addPath(front); ctx.setLineWidth(4); ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(1, 1, 1, 0.35), rgb(1, 1, 1, 0)]), start: CGPoint(x: 512, y: 632), end: CGPoint(x: 512, y: 590), options: [])
    ctx.restoreGState()
}

/// Orbit's signature, as in the app's progress line: a quiet track, the part reached lit, and a small planet riding
/// its end. The far half runs behind the folder (draw it first), the near half over it.
struct Orbit {
    let center = CGPoint(x: 512, y: 500), a: CGFloat = 380, b: CGFloat = 185, tilt: CGFloat = -0.26
    let at: CGFloat = -0.30 * .pi   // where the planet rides, on the near half
    var t: CGAffineTransform { CGAffineTransform(translationX: center.x, y: center.y).rotated(by: tilt).scaledBy(x: a, y: b) }
    func arc(_ ctx: CGContext, from: CGFloat, to: CGFloat, width: CGFloat, color: CGColor) {
        let p = CGMutablePath()
        p.addArc(center: .zero, radius: 1, startAngle: from, endAngle: to, clockwise: false, transform: t)
        ctx.saveGState()
        ctx.addPath(p); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setStrokeColor(color); ctx.strokePath()
        ctx.restoreGState()
    }
    func far(_ ctx: CGContext, small: Bool, track: CGColor) {
        if !small { arc(ctx, from: 0, to: .pi, width: 10, color: track) }
    }
    func near(_ ctx: CGContext, small: Bool, track: CGColor, lit: CGColor, planet: CGColor, shade: CGColor) {
        if !small { arc(ctx, from: at, to: 0, width: 10, color: track) }
        arc(ctx, from: -.pi, to: at, width: small ? 40 : 12, color: lit)
        let pt = CGPoint(x: 0, y: 0).applying(CGAffineTransform(translationX: cos(at), y: sin(at)).concatenating(t))
        let r: CGFloat = small ? 70 : 34
        let disc = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
        ctx.setFillColor(planet); ctx.fillEllipse(in: disc)
        // Its night side, so it reads as a body and not a dot.
        ctx.saveGState()
        ctx.addEllipse(in: disc); ctx.clip()
        ctx.setFillColor(shade); ctx.fillEllipse(in: disc.offsetBy(dx: r * 0.55, dy: -r * 0.55))
        ctx.restoreGState()
    }
}

/// The body the orbit circles, drawn a little smaller so the ring's far half shows above it.
func body(_ ctx: CGContext, _ draw: () -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 500); ctx.scaleBy(x: 0.84, y: 0.84); ctx.translateBy(x: -512, y: -497)
    draw()
    ctx.restoreGState()
}

// MARK: styles

let purple = (top: hex(0xB65CE4), bottom: hex(0x9D44CF), back: hex(0x7E33AD))

/// Graphite tile, the purple folder, the orbit in warm white.
func drawOrbit(_ ctx: CGContext, small: Bool) {
    tileBase(ctx, [hex(0x3C3D42), hex(0x2A2B2F), hex(0x202124)], [0, 0.6, 1])
    let o = Orbit()
    o.far(ctx, small: small, track: rgb(1, 1, 1, 0.16))
    body(ctx) { folder(ctx, hue: purple.top, purple.bottom, back: purple.back) }
    o.near(ctx, small: small, track: rgb(1, 1, 1, 0.28), lit: hex(0xF4F1EA), planet: hex(0xF4F1EA), shade: rgb(0, 0, 0, 0.16))
    tileRim(ctx, 0.14)
}

/// Porcelain tile, the purple folder, the orbit in graphite.
func drawPaper(_ ctx: CGContext, small: Bool) {
    tileBase(ctx, [hex(0xF7F6F3), hex(0xEDEBE6), hex(0xE2E0DA)], [0, 0.6, 1])
    let o = Orbit()
    o.far(ctx, small: small, track: rgb(0, 0, 0, 0.12))
    body(ctx) { folder(ctx, hue: purple.top, purple.bottom, back: purple.back) }
    o.near(ctx, small: small, track: rgb(1, 1, 1, 0.35), lit: hex(0x27282C), planet: hex(0x27282C), shade: rgb(1, 1, 1, 0.14))
    tileRim(ctx, 0.6)
}

/// Graphite tile, two panes side by side (the active one purple), the orbit around both.
func drawPanes(_ ctx: CGContext, small: Bool) {
    tileBase(ctx, [hex(0x3C3D42), hex(0x2A2B2F), hex(0x202124)], [0, 0.6, 1])
    let o = Orbit()
    o.far(ctx, small: small, track: rgb(1, 1, 1, 0.16))
    let panes: [(CGRect, [CGColor], CGColor)] = [
        (CGRect(x: 236, y: 276, width: 262, height: 392), [purple.top, purple.bottom], rgb(1, 1, 1, 0.5)),
        (CGRect(x: 526, y: 276, width: 262, height: 392), [hex(0xD9D8DD), hex(0xC4C3C9)], rgb(0, 0, 0, 0.22)),
    ]
    body(ctx) { for (r, colors, ink) in panes {
        let p = CGPath(roundedRect: r, cornerWidth: 40, cornerHeight: 40, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(0, 0, 0, 0.32))
        ctx.addPath(p); ctx.setFillColor(colors[1]); ctx.fillPath()
        ctx.restoreGState()
        fill(ctx, p, colors, from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: r.minY))
        if !small {
            for i in 0..<4 {
                let y = r.maxY - 70 - CGFloat(i) * 52
                ctx.addPath(CGPath(roundedRect: CGRect(x: r.minX + 36, y: y, width: (r.width - 72) * [0.85, 0.6, 0.75, 0.5][i], height: 16), cornerWidth: 8, cornerHeight: 8, transform: nil))
                ctx.setFillColor(ink); ctx.fillPath()
            }
        }
    } }
    o.near(ctx, small: small, track: rgb(1, 1, 1, 0.28), lit: hex(0xF4F1EA), planet: hex(0xF4F1EA), shade: rgb(0, 0, 0, 0.16))
    tileRim(ctx, 0.14)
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
    case "paper": drawPaper(ctx, small: small)
    case "panes": drawPanes(ctx, small: small)
    default: drawOrbit(ctx, small: small)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

if args.count > 2, args[1] == "--sheet" {
    let styles = ["orbit", "paper", "panes"]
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
let style = args.count > 2 ? args[2] : "orbit"
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px, style: style).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(name).png"))
}
print("wrote \(out.path) (\(style))")
