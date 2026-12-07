import AppKit
import OrbitCore

/// `Orbit --icon-sheet out.png`: every Orbit icon at list, sidebar and grid sizes, on dark and light, for reviewing the set.
enum IconSheet {
    static var path: String? {
        guard let i = CommandLine.arguments.firstIndex(of: "--icon-sheet"), i + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[i + 1]
    }

    static func render(to out: String) {
        let cats = OrbitIcons.Category.allCases.filter { $0 != .folder }
        let home = NSHomeDirectory()
        let places = [home, home + "/Desktop", home + "/Documents", home + "/Downloads", home + "/Pictures", home + "/Music",
                      home + "/Movies", "/Applications", home + "/Library", home + "/.Trash"]
        let tints: [NSColor?] = [nil, .systemRed, .systemOrange, .systemGreen, .systemPurple, .systemGray]
        let colW: CGFloat = 92
        let cols = max(cats.count, places.count + 1)
        let W = CGFloat(cols) * colW + 40
        let H: CGFloat = 1000
        let img = NSImage(size: NSSize(width: W, height: H), flipped: true) { _ in
            for (half, dark) in [(0, true), (1, false)] {
                let y0 = CGFloat(half) * H / 2
                (dark ? NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1) : NSColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1)).setFill()
                NSRect(x: 0, y: y0, width: W, height: H / 2).fill()
                let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: dark ? NSColor.lightGray : NSColor.darkGray]
                func draw(_ im: NSImage?, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat) {
                    im?.draw(in: NSRect(x: x, y: y, width: s, height: s), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                for (i, c) in cats.enumerated() {
                    let x = 20 + CGFloat(i) * colW
                    let item = fake("x.\(ext(c))", folder: false)
                    draw(OrbitIcons.icon(for: item, size: 64, tint: nil), x + 10, y0 + 16, 64)
                    draw(OrbitIcons.icon(for: item, size: 16, tint: nil), x + 10, y0 + 92, 16)
                    draw(OrbitIcons.icon(for: item, size: 20, tint: nil), x + 32, y0 + 90, 20)
                    draw(OrbitIcons.icon(for: item, size: 32, tint: nil), x + 56, y0 + 84, 32)
                    (c.rawValue as NSString).draw(at: NSPoint(x: x + 8, y: y0 + 124), withAttributes: label)
                }
                let fy = y0 + 150
                for (i, p) in places.enumerated() {
                    let x = 20 + CGFloat(i) * colW
                    draw(OrbitIcons.icon(for: fake(p, folder: true), size: 64, tint: nil), x + 10, fy, 64)
                    draw(OrbitIcons.icon(for: fake(p, folder: true), size: 16, tint: nil), x + 10, fy + 74, 16)
                    draw(OrbitIcons.chip(for: p), x + 34, fy + 72, 20)
                    ((p as NSString).lastPathComponent as NSString).draw(at: NSPoint(x: x + 8, y: fy + 100), withAttributes: label)
                }
                let ty = y0 + 280
                for (i, t) in tints.enumerated() {
                    let x = 20 + CGFloat(i) * colW
                    draw(OrbitIcons.icon(for: fake("/tmp/plain", folder: true), size: 64, tint: t), x + 10, ty, 64)
                    draw(OrbitIcons.icon(for: fake("/tmp/plain", folder: true), size: 16, tint: t), x + 10, ty + 74, 16)
                }
                let x0 = 20 + CGFloat(tints.count) * colW
                draw(OrbitIcons.chip(for: "/", isVolume: true, external: false), x0, ty, 20)
                draw(OrbitIcons.chip(for: "/Volumes/X", isVolume: true, external: true), x0 + 30, ty, 20)
                draw(OrbitIcons.chip(symbol: "server.rack"), x0 + 60, ty, 20)
                draw(OrbitIcons.chip(symbol: "icloud.fill"), x0 + 90, ty, 20)
                draw(OrbitIcons.icon(for: fake("/tmp/link", folder: true, link: true), size: 64, tint: nil), x0 + 130, ty, 64)
                draw(OrbitIcons.icon(for: fake("x.swift", folder: false, link: true), size: 64, tint: nil), x0 + 210, ty, 64)
                draw(OrbitIcons.icon(for: fake("x.swift", folder: false, link: true), size: 16, tint: nil), x0 + 290, ty, 16)
                // The same at 2× for a closer look.
                let zy = y0 + 380
                for (i, c) in cats.prefix(8).enumerated() {
                    draw(OrbitIcons.icon(for: fake("x.\(ext(c))", folder: false), size: 16, tint: nil), 20 + CGFloat(i) * 48, zy, 40)
                }
                draw(OrbitIcons.icon(for: fake(home + "/Downloads", folder: true), size: 16, tint: nil), 20 + 8 * 48, zy, 40)
                draw(OrbitIcons.icon(for: fake("/tmp/plain", folder: true), size: 16, tint: nil), 20 + 9 * 48, zy, 40)
            }
            return true
        }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * 2), pixelsHigh: Int(H * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: W, height: H)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: W, height: H))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }

    private static func ext(_ c: OrbitIcons.Category) -> String {
        switch c {
        case .image: "png"; case .video: "mov"; case .audio: "mp3"; case .pdf: "pdf"; case .code: "swift"; case .text: "txt"
        case .document: "docx"; case .spreadsheet: "xlsx"; case .presentation: "key"; case .archive: "zip"; case .diskImage: "dmg"
        case .font: "otf"; case .executable: "command"; case .web: "html"; case .design: "fig"; case .model3d: "usdz"; case .data: "json"
        case .generic, .folder: "xyz"
        }
    }

    private static func fake(_ path: String, folder: Bool, link: Bool = false) -> FileItem {
        FileItem(url: URL(fileURLWithPath: path), name: (path as NSString).lastPathComponent, isDirectory: folder, isPackage: false,
                 isSymlink: link, isSymlinkToFolder: link && folder, isHidden: false, size: nil, modified: nil, created: nil,
                 accessed: nil, added: nil, kind: "", ownerName: nil, groupName: nil, permissions: nil)
    }
}
