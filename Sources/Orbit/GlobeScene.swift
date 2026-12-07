import AppKit
import ImageIO
import SceneKit
import simd

// The photo globe as its own 3D scene: a silver relief globe on a dark sea (Natural Earth data, rendered by
// scripts/make-globe.swift), crisp coastlines and borders, a glowing rim, stars, and the photos as light —
// glowing pools of tiny prints where they were taken, bars or towers of prints, and a ring of every photo in time
// order orbiting the planet. Look and Color lay the same prints out by what they show and by their colour.

// MARK: - Assets and geometry helpers

enum GlobeAssets {
    /// The app's Resources/Globe, or the repo's macos/Globe when run from a build folder.
    static func url(_ name: String) -> URL? {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Globe/\(name)"), FileManager.default.fileExists(atPath: r.path) { return r }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            let c = dir.appendingPathComponent("macos/Globe/\(name)")
            if FileManager.default.fileExists(atPath: c.path) { return c }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    /// Coastlines, borders, state lines: [[(lat, lon)]] per layer. Read once per launch.
    static func lines() -> [[[SIMD2<Float>]]] {
        if let l = linesCache { return l }
        guard let u = url("lines.bin"), let d = try? Data(contentsOf: u), d.count > 8, d.prefix(4) == Data("OGL1".utf8) else { return [] }
        let layers: [[[SIMD2<Float>]]] = d.withUnsafeBytes { raw in
            var i = 4
            func u32() -> Int { defer { i += 4 }; return Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
            func f32() -> Float { defer { i += 4 }; return Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
            var layers: [[[SIMD2<Float>]]] = []
            for _ in 0..<u32() {
                var polys: [[SIMD2<Float>]] = []
                for _ in 0..<u32() {
                    let n = u32()
                    guard i + n * 8 <= raw.count else { return layers }
                    var p: [SIMD2<Float>] = []
                    p.reserveCapacity(n)
                    for _ in 0..<n { let la = f32(), lo = f32(); p.append(SIMD2(la, lo)) }
                    polys.append(p)
                }
                layers.append(polys)
            }
            return layers
        }
        linesCache = layers
        return layers
    }
    nonisolated(unsafe) private static var linesCache: [[[SIMD2<Float>]]]?

    /// The planet's surface, decoded in the background the first time and kept for the rest of the launch.
    nonisolated(unsafe) private static var earthImage: CGImage?
    nonisolated(unsafe) private static var earthWaiting: [(CGImage?) -> Void]?
    static func earth(_ done: @escaping (CGImage?) -> Void) {
        if let e = earthImage { done(e); return }
        if earthWaiting != nil { earthWaiting!.append(done); return }
        earthWaiting = [done]
        DispatchQueue.global(qos: .userInitiated).async {
            let img = Perf.time("globe: earth texture decode") { () -> CGImage? in
                guard let u = url("earth.jpg"), let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            DispatchQueue.main.async {
                earthImage = img
                let w = earthWaiting ?? []
                earthWaiting = nil
                w.forEach { $0(img) }
            }
        }
    }
}

enum Geo {
    /// A point on (or above) the unit globe: lon 0 faces +Z, north is +Y.
    static func point(_ lat: Double, _ lon: Double, _ r: Float = 1) -> SIMD3<Float> {
        let la = lat * .pi / 180, lo = lon * .pi / 180
        return SIMD3(Float(cos(la) * sin(lo)), Float(sin(la)), Float(cos(la) * cos(lo))) * r
    }
    static func latLon(_ p: SIMD3<Float>) -> (Double, Double) {
        let n = simd_normalize(p)
        return (Double(asin(max(-1, min(1, n.y)))) * 180 / .pi, Double(atan2(n.x, n.z)) * 180 / .pi)
    }
    /// East and north unit vectors at a point, for laying things flat on the ground.
    static func frame(_ lat: Double, _ lon: Double) -> (up: SIMD3<Float>, east: SIMD3<Float>, north: SIMD3<Float>) {
        let up = point(lat, lon)
        let lo = Float(lon * .pi / 180), la = Float(lat * .pi / 180)
        let east = SIMD3<Float>(cos(lo), 0, -sin(lo))
        let north = SIMD3<Float>(-sin(la) * sin(lo), cos(la), -sin(la) * cos(lo))
        return (up, east, north)
    }
    /// Orientation that turns (lat, lon) to face the camera (+Z) with north up.
    static func facing(_ lat: Double, _ lon: Double) -> simd_quatf {
        simd_quatf(angle: Float(lat * .pi / 180), axis: SIMD3(1, 0, 0)) * simd_quatf(angle: Float(-lon * .pi / 180), axis: SIMD3(0, 1, 0))
    }
}

/// Builds SceneKit geometry from plain arrays.
struct Mesh {
    var pos: [SIMD3<Float>] = []
    var uv: [SIMD2<Float>] = []
    var color: [SIMD4<Float>] = []
    var idx: [UInt32] = []

    mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, uv r: SIMD4<Float>? = nil, color k: SIMD4<Float>? = nil) {
        let base = UInt32(pos.count)
        pos += [a, b, c, d]
        if let r { uv += [SIMD2(r.x, r.w), SIMD2(r.z, r.w), SIMD2(r.z, r.y), SIMD2(r.x, r.y)] }
        if let k { color += [k, k, k, k] }
        idx += [base, base + 1, base + 2, base, base + 2, base + 3]
    }

    func geometry(_ type: SCNGeometryPrimitiveType = .triangles, count: Int? = nil) -> SCNGeometry {
        var sources = [SCNGeometrySource(data: Data(bytes: pos, count: pos.count * MemoryLayout<SIMD3<Float>>.stride), semantic: .vertex,
                                         vectorCount: pos.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                         dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)]
        let normals = pos.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3<Float>(0, 0, 1) }
        sources.append(SCNGeometrySource(data: Data(bytes: normals, count: normals.count * MemoryLayout<SIMD3<Float>>.stride), semantic: .normal,
                                         vectorCount: normals.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                         dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride))
        if uv.count == pos.count {
            sources.append(SCNGeometrySource(data: Data(bytes: uv, count: uv.count * MemoryLayout<SIMD2<Float>>.stride), semantic: .texcoord,
                                             vectorCount: uv.count, usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: MemoryLayout<SIMD2<Float>>.stride))
        }
        if color.count == pos.count {
            sources.append(SCNGeometrySource(data: Data(bytes: color, count: color.count * MemoryLayout<SIMD4<Float>>.stride), semantic: .color,
                                             vectorCount: color.count, usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4,
                                             dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride))
        }
        let per = type == .line ? 2 : 3
        let n = min(idx.count, (count ?? idx.count / per) * per)
        let el = SCNGeometryElement(data: Data(bytes: idx, count: n * 4), primitiveType: type, primitiveCount: n / per, bytesPerIndex: 4)
        return SCNGeometry(sources: sources, elements: [el])
    }
}

/// Something to pick: a ball (a == b) or a rod from a to b, r thick.
struct PickTarget {
    var a: SIMD3<Float>, b: SIMD3<Float>, r: Float
    /// One per item, from a mesh where each item is `verts` vertices: a ball around them.
    static func balls(_ m: Mesh, verts: Int, scale: Float = 0.8) -> [PickTarget] {
        guard verts > 0 else { return [] }
        return stride(from: 0, to: m.pos.count - verts + 1, by: verts).map { k in
            let ps = m.pos[k..<(k + verts)]
            let c = ps.reduce(SIMD3<Float>(repeating: 0), +) / Float(verts)
            let r = ps.map { simd_distance($0, c) }.max() ?? 0
            return PickTarget(a: c, b: c, r: r * scale)
        }
    }
}

/// Every photo as a small square print in one texture, so thousands draw at once.
final class PhotoAtlas {
    let image: CGImage
    let index: [URL: Int]
    let cols: Int
    init?(_ urls: [URL], cell: Int, border: Bool = true) {
        guard !urls.isEmpty else { return nil }
        let cols = Int(Double(urls.count).squareRoot().rounded(.up))
        let size = cols * cell
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.12, green: 0.14, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.interpolationQuality = .high
        var index: [URL: Int] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            let u = urls[i]
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: cell * 2, kCGImageSourceShouldCacheImmediately: true]
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let t = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return }
            let s = min(t.width, t.height)
            guard let sq = t.cropping(to: CGRect(x: (t.width - s) / 2, y: (t.height - s) / 2, width: s, height: s)) else { return }
            let x = (i % cols) * cell, y = size - (i / cols + 1) * cell
            lock.lock()
            let b = border ? max(2, cell / 40) : 0
            if border { ctx.setFillColor(CGColor(red: 0.96, green: 0.93, blue: 0.87, alpha: 1)); ctx.fill(CGRect(x: x, y: y, width: cell, height: cell)) }
            ctx.draw(sq, in: CGRect(x: x + b, y: y + b, width: cell - 2 * b, height: cell - 2 * b))
            index[u] = i
            lock.unlock()
        }
        guard let img = ctx.makeImage() else { return nil }
        self.image = img
        self.index = index
        self.cols = cols
    }
    private init(image: CGImage, index: [URL: Int], cols: Int) { self.image = image; self.index = index; self.cols = cols }

    /// The same prints as last time come from disk; otherwise they're made and kept for next time.
    static func cached(_ urls: [URL], cell: Int) -> PhotoAtlas? {
        guard !urls.isEmpty else { return nil }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("io.github.pvn-ptl.orbit/Globe", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var sig = "\(cell)"
        for u in urls {
            var st = stat()
            _ = stat(u.path, &st)
            sig += "|\(u.path):\(st.st_size):\(st.st_mtimespec.tv_sec)"
        }
        let f = dir.appendingPathComponent("atlas-\(Hashing.hex(sig)).jpg"), missingFile = f.appendingPathExtension("missing")
        if ThumbDisk.root == nil, let src = CGImageSourceCreateWithURL(f as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            let missing = Set((try? String(contentsOf: missingFile, encoding: .utf8))?.split(separator: ",").compactMap { Int($0) } ?? [])
            var index: [URL: Int] = [:]
            for (i, u) in urls.enumerated() where !missing.contains(i) { index[u] = i }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
            return PhotoAtlas(image: img, index: index, cols: Int(Double(urls.count).squareRoot().rounded(.up)))
        }
        guard let a = PhotoAtlas(urls, cell: cell) else { return nil }
        if ThumbDisk.root == nil, let d = CGImageDestinationCreateWithURL(f as CFURL, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(d, a.image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
            if CGImageDestinationFinalize(d) {
                let missing = urls.indices.filter { a.index[urls[$0]] == nil }.map(String.init).joined(separator: ",")
                try? missing.write(to: missingFile, atomically: true, encoding: .utf8)
                // Keep the newest few.
                let old = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                    .filter { $0.pathExtension == "jpg" }
                    .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                for u in old.dropFirst(6) { try? FileManager.default.removeItem(at: u); try? FileManager.default.removeItem(at: u.appendingPathExtension("missing")) }
            }
        }
        return a
    }

    /// The print's corner coordinates in the texture: (u0, v0, u1, v1), v from the top.
    func rect(_ u: URL) -> SIMD4<Float>? {
        guard let i = index[u] else { return nil }
        let s = 1 / Float(cols), x = Float(i % cols) * s, y = Float(i / cols) * s
        let e = s * 0.004
        return SIMD4(x + e, y + e, x + s - e, y + s - e)
    }
}

/// What a photo looks like, for Look and Color: its colour, Vision's labels, and a print for similarity.
struct PhotoTraits: Codable {
    var hue: Float, sat: Float, bri: Float
    var labels: [String: Float]
    var print: Data?
    var stamp: Double
}

// MARK: - The view

final class GlobeSceneView: NSView, SCNSceneRendererDelegate {
    enum Style: String { case lights, bars, towers }
    enum Mode: String { case place, look, color }

    let scn = SCNView()
    private let scene = SCNScene()
    private let globe = SCNNode()        // turns to face the camera
    private let earth = SCNNode()
    private let linesNode = SCNNode()
    private let photoNode = SCNNode()    // glows, prints, bars, towers
    private let glowNode = SCNNode()
    private let printNode = SCNNode()
    private let barNode = SCNNode()
    private let towerNode = SCNNode()
    private let rhymeNode = SCNNode()
    private let labelNode = SCNNode()
    private let halo = SCNNode()
    private let ring = SCNNode()
    private let ringSpin = SCNNode()
    private let space = SCNNode()        // Look and Color live here
    private let camera = SCNNode()
    private let stars = SCNNode()

    var style: Style = .lights { didSet { if style != oldValue { rebuildPhotos() } } }
    private(set) var mode: Mode = .place
    /// Panels cover the left of the view; the globe centres in what's left.
    var leftInset: CGFloat = 0 { didSet { updateProjection() } }
    var onPick: ((GlobePhoto, [GlobePhoto]) -> Void)?
    var onHover: ((String?, NSPoint) -> Void)?
    var onInteract: (() -> Void)?
    var nameFor: ((GlobePhoto) -> String?)?
    var spinning = true

    private var photos: [GlobePhoto] = []
    private var atlas: PhotoAtlas?
    private var atlasMaterial = SCNMaterial()
    private var traits: [URL: PhotoTraits] = [:]
    private var highlight: Set<URL>?
    private var timeCursor: Date?

    // Camera: looking at (lat, lon) from `dist` globe radii away from the centre.
    private var lat = 25.0, lon = -40.0, dist = GlobeSceneView.wholeGlobe
    static let wholeGlobe = 4.6
    private var flight: (from: (Double, Double, Double), to: (Double, Double, Double), start: CFTimeInterval, dur: Double, hop: Double)?
    // Look / Color camera: turning around the middle of the space.
    private var yaw = 0.0, tilt = 0.35, spaceDist = 6.0, spaceFit = 8.5
    private var lastFrame: CFTimeInterval = 0
    private var idleUntil: CFTimeInterval = 0
    private var link: CADisplayLink?

    // Picking: what each shape shows, and where it stands (in its node's space).
    private var printTargets: [PickTarget] = [], towerTargets: [PickTarget] = [], barTargets: [PickTarget] = []
    private var ringTargets: [PickTarget] = [], spaceTargets: [PickTarget] = []
    private var glowCenters: [(SIMD3<Float>, [GlobePhoto])] = []
    private var glowCells: [[GlobePhoto]] = []
    private var printPhotos: [GlobePhoto] = []
    private var barCells: [[GlobePhoto]] = []
    private var towerPhotos: [GlobePhoto] = []
    private var ringPhotos: [GlobePhoto] = []
    private var spacePhotos: [GlobePhoto] = []
    private var rhymes: [(GlobePhoto, GlobePhoto)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        scn.scene = scene
        scn.delegate = self
        scn.backgroundColor = NSColor(red: 0.01, green: 0.015, blue: 0.035, alpha: 1)
        scn.antialiasingMode = .multisampling4X
        scn.preferredFramesPerSecond = 60
        scn.allowsCameraControl = false
        scn.isJitteringEnabled = false
        addSubview(scn)
        buildScene()
        link = displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
    }
    required init?(coder: NSCoder) { fatalError() }

    func stop() { link?.invalidate(); link = nil }

    override func layout() {
        super.layout()
        scn.frame = bounds
        updateProjection()
    }

    // MARK: Building the planet

    private func buildScene() {
        let cam = SCNCamera()
        cam.zNear = 0.002
        cam.zFar = 200
        cam.fieldOfView = 36
        cam.wantsHDR = true
        // A fixed exposure: auto-exposure would brighten the land whenever the scene darkens.
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = 0
        cam.minimumExposure = 0
        cam.maximumExposure = 0
        cam.bloomIntensity = 0.7
        cam.bloomThreshold = 0.97
        cam.bloomBlurRadius = 8
        cam.vignettingIntensity = 0.35
        cam.vignettingPower = 0.8
        camera.camera = cam
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(stars)
        scene.rootNode.addChildNode(globe)
        scene.rootNode.addChildNode(halo)
        scene.rootNode.addChildNode(ring)
        scene.rootNode.addChildNode(space)
        ring.addChildNode(ringSpin)
        globe.addChildNode(earth)
        globe.addChildNode(linesNode)
        globe.addChildNode(photoNode)
        globe.addChildNode(rhymeNode)
        globe.addChildNode(labelNode)
        [glowNode, printNode, barNode, towerNode].forEach(photoNode.addChildNode)

        // The ground: a sphere with explicit texture coordinates so the map lines up exactly.
        var m = Mesh()
        let rows = 180, cols = 360
        for i in 0...rows {
            for j in 0...cols {
                let la = 90 - 180 * Double(i) / Double(rows), lo = -180 + 360 * Double(j) / Double(cols)
                m.pos.append(Geo.point(la, lo))
                m.uv.append(SIMD2(Float(j) / Float(cols), Float(i) / Float(rows)))
            }
        }
        for i in 0..<rows {
            for j in 0..<cols {
                let a = UInt32(i * (cols + 1) + j), b = a + 1, c = a + UInt32(cols + 1), d = c + 1
                m.idx += [a, c, b, b, c, d]
            }
        }
        earth.geometry = m.geometry()
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        // The planet's picture is big: it's decoded off the main thread (once per launch) and appears when ready.
        mat.diffuse.contents = NSColor(red: 0.16, green: 0.22, blue: 0.38, alpha: 1)
        GlobeAssets.earth { [weak mat] img in if let img { mat?.diffuse.contents = img } }
        mat.diffuse.mipFilter = .linear
        mat.diffuse.maxAnisotropy = 8
        mat.diffuse.wrapS = .repeat
        // Shade toward the edge like a lit ball, with a cool bright rim.
        mat.shaderModifiers = [.fragment: """
            float3 n = normalize(_surface.normal);
            float facing = saturate(n.z);
            float rim = pow(1.0 - facing, 3.0);
            _output.color.rgb = _output.color.rgb * (0.40 + 0.84 * pow(facing, 0.8)) + float3(0.40, 0.55, 1.0) * rim * 0.9;
            """]
        earth.geometry?.materials = [mat]
        earth.renderingOrder = 0

        // The atmosphere: a back-facing shell that glows brightest right at the planet's edge.
        let shell = SCNSphere(radius: 1.11)
        shell.segmentCount = 96
        let hm = SCNMaterial()
        hm.lightingModel = .constant
        hm.cullMode = .front
        hm.blendMode = .add
        hm.writesToDepthBuffer = false
        hm.diffuse.contents = NSColor.black
        hm.shaderModifiers = [.fragment: """
            float3 n = normalize(_surface.normal);
            float a = saturate(-n.z);
            float g = pow(a, 3.0) * 2.1;
            _output.color = float4(float3(0.42, 0.58, 1.0) * g, 1.0);
            """]
        shell.materials = [hm]
        halo.geometry = shell
        halo.renderingOrder = 5

        buildLines()
        buildStars()
        atlasMaterial.lightingModel = .constant
        atlasMaterial.isDoubleSided = true
        atlasMaterial.diffuse.mipFilter = .linear
        atlasMaterial.diffuse.contents = NSColor(white: 0.85, alpha: 1)
        placeCamera()
    }

    private func buildLines() {
        let layers = GlobeAssets.lines()
        // Coastlines, country borders, state and province lines, then the grid of latitudes and longitudes.
        let looks: [(Float, SIMD4<Float>)] = [(1.0006, SIMD4(0.86, 0.91, 1.0, 0.55)), (1.0007, SIMD4(0.80, 0.86, 1.0, 0.32)), (1.0007, SIMD4(0.78, 0.84, 1.0, 0.16))]
        for (k, layer) in layers.enumerated() where k < looks.count {
            var m = Mesh()
            for poly in layer {
                for (i, p) in poly.enumerated() {
                    m.pos.append(Geo.point(Double(p.x), Double(p.y), looks[k].0))
                    if i > 0 { m.idx += [UInt32(m.pos.count - 2), UInt32(m.pos.count - 1)] }
                }
            }
            linesNode.addChildNode(lineNode(m, looks[k].1))
        }
        var g = Mesh()
        func seg(_ a: SIMD3<Float>, _ b: SIMD3<Float>) { g.pos += [a, b]; g.idx += [UInt32(g.pos.count - 2), UInt32(g.pos.count - 1)] }
        for lo in stride(from: -180.0, to: 180, by: 15) { for la in stride(from: -88.0, to: 88, by: 2) { seg(Geo.point(la, lo, 1.0004), Geo.point(la + 2, lo, 1.0004)) } }
        for la in stride(from: -75.0, through: 75, by: 15) { for lo in stride(from: -180.0, to: 180, by: 2) { seg(Geo.point(la, lo, 1.0004), Geo.point(la, lo + 2, 1.0004)) } }
        linesNode.addChildNode(lineNode(g, SIMD4(0.70, 0.80, 1.0, la0Alpha)))
    }
    private let la0Alpha: Float = 0.10

    private func lineNode(_ m: Mesh, _ c: SIMD4<Float>) -> SCNNode {
        let geo = m.geometry(.line)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(c.w))
        mat.writesToDepthBuffer = false
        mat.blendMode = .alpha
        geo.materials = [mat]
        let n = SCNNode(geometry: geo)
        n.renderingOrder = 2
        return n
    }

    private func buildStars() {
        var m = Mesh()
        var rng = SystemRandomNumberGenerator()
        for i in 0..<2600 {
            let z = Float.random(in: -1...1, using: &rng), t = Float.random(in: 0..<(2 * .pi), using: &rng)
            let r = (1 - z * z).squareRoot()
            m.pos.append(SIMD3(r * cos(t), z, r * sin(t)) * 60)
            let b = Float.random(in: 0.25...1, using: &rng)
            let warm = Float.random(in: 0...1, using: &rng)
            m.color.append(SIMD4(b * (0.85 + 0.15 * warm), b * 0.9, b * (1.0 - 0.15 * warm), 1))
            m.idx.append(UInt32(i))
        }
        let geo = m.geometry(.point, count: m.idx.count)
        geo.elements.first?.pointSize = 2
        geo.elements.first?.minimumPointScreenSpaceRadius = 0.6
        geo.elements.first?.maximumPointScreenSpaceRadius = 1.6
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor.white
        geo.materials = [mat]
        stars.geometry = geo
    }

    private static let glowImage: NSImage = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { r in
        let g = NSGradient(colors: [NSColor(white: 1, alpha: 1), NSColor(red: 0.80, green: 0.87, blue: 1, alpha: 0.55),
                                    NSColor(red: 0.45, green: 0.6, blue: 1, alpha: 0.12), NSColor(red: 0.3, green: 0.4, blue: 1, alpha: 0)],
                               atLocations: [0, 0.12, 0.45, 1], colorSpace: .sRGB)
        g?.draw(in: NSBezierPath(ovalIn: r), relativeCenterPosition: .zero)
        return true
    }

    // MARK: Photos

    /// The photos to show, and (optionally) which of them a search found; one rebuild for both.
    func setPhotos(_ p: [GlobePhoto], highlight h: Set<URL>?) {
        highlight = h
        setPhotos(p)
        if mode != .place { buildSpace() }
    }

    func setPhotos(_ p: [GlobePhoto]) {
        let old = Set(photos.map(\.url))
        photos = p.sorted { $0.date < $1.date }
        let urls = photos.map(\.url)
        if Set(urls) != old || atlas == nil {
            rebuildPhotos()
            buildAtlas(urls)
        } else {
            rebuildPhotos()
        }
    }

    func setTraits(_ t: [URL: PhotoTraits]) {
        traits = t
        if mode != .place { buildSpace() }
    }

    func setHighlight(_ h: Set<URL>?) {
        highlight = h
        rebuildPhotos()
        if mode != .place { buildSpace() }
    }

    /// Photos up to this moment only, for playing the years.
    func setTime(_ d: Date?) {
        timeCursor = d
        Perf.time("globe: play step rebuild") { rebuildPhotos() }
    }

    func setRhymes(_ r: [(GlobePhoto, GlobePhoto)]) {
        rhymes = r
        buildRhymes()
    }

    private var atlasToken = 0
    private func buildAtlas(_ urls: [URL]) {
        atlasToken += 1
        let token = atlasToken
        let cap = 16_384
        let use = urls.count <= cap ? urls : stride(from: 0, to: urls.count, by: max(1, urls.count / cap)).map { urls[$0] }
        let cell = use.count <= 1024 ? 160 : use.count <= 4096 ? 64 : 32
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let a = Perf.time("globe: atlas (\(use.count) × \(cell)px)") { PhotoAtlas.cached(use, cell: cell) }
            DispatchQueue.main.async {
                guard let self, token == self.atlasToken else { return }
                self.atlas = a
                self.atlasMaterial.diffuse.contents = a?.image
                self.rebuildPhotos()
                if self.mode != .place { self.buildSpace() }
            }
        }
    }

    private var visible: [GlobePhoto] {
        guard let t = timeCursor else { return photos }
        return photos.filter { $0.date <= t }
    }

    private func dim(_ p: GlobePhoto) -> Bool { highlight.map { !$0.contains(p.url) } ?? false }

    private func rebuildPhotos() {
        let shown = visible
        // Cells: about 50 km, so a park or a city gathers into one pool of light.
        var cells: [String: [GlobePhoto]] = [:]
        for p in shown { cells[p.cell, default: []].append(p) }
        let groups = cells.values.sorted { $0.count > $1.count }
        let peak = Float(groups.first?.count ?? 1)

        // Glows: brighter for more photos, and fresh ones flare while the years play.
        var g = Mesh()
        glowCells = []
        glowCenters = []
        for ps in groups {
            let c = ps[0]
            let la = ps.map(\.lat).reduce(0, +) / Double(ps.count), lo = ps.map(\.lon).reduce(0, +) / Double(ps.count)
            let (up, e, n) = Geo.frame(la, lo)
            let size = Float(0.007 + 0.009 * log2(1 + Double(ps.count))) * (style == .lights ? 1 : 0.6)
            let center = up * 1.0015
            var k = 0.9 + 1.1 * (Float(ps.count) / peak).squareRoot()
            if let t = timeCursor, let last = ps.map(\.date).max(), t.timeIntervalSince(last) < 86_400 * 45 { k = 1.9 }
            if ps.allSatisfy(dim) { k *= 0.12 }
            g.quad(center - e * size - n * size, center + e * size - n * size, center + e * size + n * size, center - e * size + n * size,
                   uv: SIMD4(0, 0, 1, 1), color: SIMD4(k * 0.85, k * 0.92, k, 1))
            glowCells.append(ps)
            glowCenters.append((up, ps))
            // A hot, tiny core that blooms, so even one photo reads as a point of light.
            let cs = size * 0.2, ck = k * 2.2
            g.quad(center - e * cs - n * cs, center + e * cs - n * cs, center + e * cs + n * cs, center - e * cs + n * cs,
                   uv: SIMD4(0, 0, 1, 1), color: SIMD4(ck, ck, ck, 1))
            glowCells.append(ps)
            _ = c
        }
        glowNode.geometry = g.idx.isEmpty ? nil : g.geometry()
        if let geo = glowNode.geometry {
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = Self.glowImage
            mat.blendMode = .add
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = true
            geo.materials = [mat]
        }
        glowNode.renderingOrder = 3

        printNode.geometry = nil; barNode.geometry = nil; towerNode.geometry = nil
        printPhotos = []; barCells = []; towerPhotos = []
        printTargets = []; barTargets = []; towerTargets = []
        if let atlas {
            switch style {
            case .lights:
                // A sunflower of tiny prints in each pool of light.
                var m = Mesh()
                for ps in groups {
                    let la = ps.map(\.lat).reduce(0, +) / Double(ps.count), lo = ps.map(\.lon).reduce(0, +) / Double(ps.count)
                    let (up, e, n) = Geo.frame(la, lo)
                    let s: Float = ps.count > 400 ? 0.0016 : ps.count > 60 ? 0.0024 : 0.0034
                    for (i, p) in ps.enumerated() {
                        guard let r = atlas.rect(p.url) else { continue }
                        let rr = s * 1.25 * Float(i).squareRoot(), th = Float(i) * 2.39996
                        let c = up * (1.0022 + Float(i % 3) * 0.00004) + e * (rr * cos(th)) + n * (rr * sin(th))
                        let k: Float = dim(p) ? 0.18 : 1
                        m.quad(c - e * s - n * s, c + e * s - n * s, c + e * s + n * s, c - e * s + n * s, uv: r, color: SIMD4(k, k, k, 1))
                        printPhotos.append(p)
                    }
                }
                printNode.geometry = m.idx.isEmpty ? nil : m.geometry()
                printNode.geometry?.materials = [atlasMaterial]
                printTargets = PickTarget.balls(m, verts: 4)
            case .bars:
                // A column of light per place, as tall as the number of photos made there.
                var m = Mesh()
                for ps in groups {
                    let la = ps.map(\.lat).reduce(0, +) / Double(ps.count), lo = ps.map(\.lon).reduce(0, +) / Double(ps.count)
                    let (up, e, n) = Geo.frame(la, lo)
                    let h = 0.03 + 0.42 * (Float(ps.count) / peak).squareRoot()
                    let w: Float = 0.0024
                    let base = up * 1.001, top = up * (1.001 + h)
                    let dimmed = ps.allSatisfy(dim)
                    let lowC = dimmed ? SIMD4<Float>(0.12, 0.12, 0.15, 1) : SIMD4<Float>(0.42, 0.38, 0.40, 1)
                    let hiC = dimmed ? SIMD4<Float>(0.22, 0.22, 0.26, 1) : SIMD4<Float>(0.98, 0.90, 0.80, 1)
                    let corners = [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { e * (Float($0.0) * w) + n * (Float($0.1) * w) }
                    for k in 0..<4 {
                        let a = corners[k], b = corners[(k + 1) % 4]
                        let i0 = UInt32(m.pos.count)
                        m.pos += [base + a, base + b, top + b, top + a]
                        m.color += [lowC, lowC, hiC, hiC]
                        m.idx += [i0, i0 + 1, i0 + 2, i0, i0 + 2, i0 + 3]
                    }
                    let i0 = UInt32(m.pos.count)
                    m.pos += corners.map { top + $0 }
                    m.color += Array(repeating: SIMD4<Float>(1.6, 1.5, 1.35, 1) * (dimmed ? 0.2 : 1), count: 4)
                    m.idx += [i0, i0 + 1, i0 + 2, i0, i0 + 2, i0 + 3]
                    barCells.append(ps)
                    barTargets.append(PickTarget(a: base, b: top, r: max(0.004, w * 2.5)))
                }
                let geo = m.geometry()
                let mat = SCNMaterial()
                mat.lightingModel = .constant
                mat.diffuse.contents = NSColor.white
                geo.materials = [mat]
                barNode.geometry = geo
            case .towers:
                // Each place a building of prints, one photo per block, the oldest at the bottom.
                var m = Mesh()
                for ps in groups {
                    let la = ps.map(\.lat).reduce(0, +) / Double(ps.count), lo = ps.map(\.lon).reduce(0, +) / Double(ps.count)
                    let (up, e, n) = Geo.frame(la, lo)
                    let foot = max(1, Int((Double(ps.count).squareRoot() / 2.2).rounded()))
                    let s: Float = 0.0032
                    for (i, p) in ps.enumerated() {
                        guard let r = atlas.rect(p.url) else { continue }
                        let floor = i / (foot * foot), slot = i % (foot * foot)
                        let ox = (Float(slot % foot) - Float(foot - 1) / 2) * s * 2.08, oy = (Float(slot / foot) - Float(foot - 1) / 2) * s * 2.08
                        let c = up * (1.0008 + Float(floor) * s * 2.08 + s) + e * ox + n * oy
                        let k: Float = dim(p) ? 0.2 : 1
                        let col = SIMD4<Float>(k, k, k, 1)
                        let x = e * s, y = n * s, z = up * s
                        // four walls and a roof, each showing the photo
                        m.quad(c - x - y - z, c + x - y - z, c + x - y + z, c - x - y + z, uv: r, color: col * 0.92)
                        m.quad(c + x - y - z, c + x + y - z, c + x + y + z, c + x - y + z, uv: r, color: col * 0.8)
                        m.quad(c + x + y - z, c - x + y - z, c - x + y + z, c + x + y + z, uv: r, color: col * 0.92)
                        m.quad(c - x + y - z, c - x - y - z, c - x - y + z, c - x + y + z, uv: r, color: col * 0.8)
                        m.quad(c - x - y + z, c + x - y + z, c + x + y + z, c - x + y + z, uv: r, color: col)
                        towerPhotos.append(p)
                    }
                }
                towerNode.geometry = m.idx.isEmpty ? nil : m.geometry()
                towerNode.geometry?.materials = [atlasMaterial]
                towerTargets = PickTarget.balls(m, verts: 20, scale: 0.75)
            }
        }
        buildRing(shown)
        if timeCursor == nil { buildLabels(groups) }
    }

    /// Names over the busiest places, shown as you come closer.
    private func buildLabels(_ groups: [[GlobePhoto]]) {
        labelNode.childNodes.forEach { $0.removeFromParentNode() }
        var used = Set<String>(), spots: [SIMD3<Float>] = []
        for ps in groups.prefix(80) where ps.count >= 3 {
            guard let p = ps.first else { continue }
            var tally: [String: Int] = [:]
            for q in ps { if let c = q.city { tally[c, default: 0] += 1 } }
            let name = tally.max { $0.value < $1.value }?.key ?? nameFor?(p)?.components(separatedBy: ",").first ?? ""
            let la = ps.map(\.lat).reduce(0, +) / Double(ps.count), lo = ps.map(\.lon).reduce(0, +) / Double(ps.count)
            let here = Geo.point(la, lo)
            // Busiest first; a quieter place close to a labelled one stays unlabelled.
            guard !name.isEmpty, !used.contains(name), used.count < 24, spots.allSatisfy({ simd_distance($0, here) > 0.024 }) else { continue }
            used.insert(name)
            spots.append(here)
            let n = textNode(name, size: 0.03, alpha: 0.95, weight: .semibold, tracking: 0.02)
            // Drawn over the prints; hidden instead when round the back of the planet.
            n.geometry?.firstMaterial?.readsFromDepthBuffer = false
            n.renderingOrder = 20
            let anchor = SCNNode()
            anchor.simdPosition = Geo.point(la, lo, 1.004)
            n.simdPosition = SIMD3(0, 0.03, 0)
            anchor.addChildNode(n)
            labelNode.addChildNode(anchor)
        }
    }

    /// Every photo in time order, as a band of prints orbiting the planet.
    private func buildRing(_ shown: [GlobePhoto]) {
        ringSpin.childNodes.forEach { $0.removeFromParentNode() }
        ringPhotos = []
        ringTargets = []
        guard let atlas, !shown.isEmpty else { ringSpin.geometry = nil; return }
        let R: Float = 1.55
        let circ = 2 * Float.pi * R
        let perRowMax = Int(circ / 0.034)
        let rows = max(shown.count > 120 ? 2 : 1, min(12, Int((Double(shown.count) / Double(perRowMax)).rounded(.up))))
        let perRow = Int((Double(shown.count) / Double(rows)).rounded(.up))
        let w = min(0.042, circ / Float(max(perRow, 24)) * 0.9) / 2
        var m = Mesh()
        var lastYear = -1
        var lastLabel: Float = -10
        let cal = Calendar.current
        for (i, p) in shown.enumerated() {
            guard let r = atlas.rect(p.url) else { continue }
            let col = i / rows, row = i % rows
            let a = Float(col) / Float(perRow) * 2 * .pi
            let out = SIMD3<Float>(sin(a), 0, cos(a))
            let side = SIMD3<Float>(cos(a), 0, -sin(a))
            let y = (Float(row) - Float(rows - 1) / 2) * w * 2.2
            let c = out * (R + Float(row % 2) * 0.01) + SIMD3(0, y, 0)
            let k: Float = dim(p) ? 0.12 : 1.0
            m.quad(c - side * w - SIMD3(0, w, 0), c + side * w - SIMD3(0, w, 0), c + side * w + SIMD3(0, w, 0), c - side * w + SIMD3(0, w, 0),
                   uv: r, color: SIMD4(k, k, k, 1))
            ringPhotos.append(p)
            let yr = cal.component(.year, from: p.date)
            if row == 0, yr != lastYear, p.date != .distantPast, a - lastLabel > 0.32, a < 2 * .pi - 0.32 {
                lastYear = yr
                lastLabel = a
                let label = textNode("\(yr)", size: 0.042, alpha: 0.6)
                label.simdPosition = out * (R + 0.02) + SIMD3(0, Float(rows) * w * 1.1 + 0.05, 0)
                ringSpin.addChildNode(label)
            }
        }
        let geo = m.geometry()
        geo.materials = [atlasMaterial]
        ringSpin.geometry = geo
        ringTargets = PickTarget.balls(m, verts: 4)
        ring.simdOrientation = simd_quatf(angle: -0.2, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: 0.26, axis: SIMD3(0, 0, 1))
    }

    private func textNode(_ s: String, size: CGFloat, alpha: CGFloat, weight: NSFont.Weight = .medium, tracking: CGFloat = 0.12) -> SCNNode {
        let font = NSFont.systemFont(ofSize: 64, weight: weight)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 10
        shadow.shadowColor = NSColor(red: 0.02, green: 0.04, blue: 0.12, alpha: 0.95)
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha), .kern: 64 * tracking, .shadow: shadow]
        let ts = (s as NSString).size(withAttributes: a)
        let img = NSImage(size: NSSize(width: ceil(ts.width) + 28, height: ceil(ts.height) + 24), flipped: false) { _ in
            (s as NSString).draw(at: NSPoint(x: 14, y: 12), withAttributes: a); return true
        }
        let plane = SCNPlane(width: size * img.size.width / img.size.height, height: size)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = img
        mat.isDoubleSided = true
        mat.writesToDepthBuffer = false
        plane.materials = [mat]
        let node = SCNNode(geometry: plane)
        node.constraints = [SCNBillboardConstraint()]
        node.renderingOrder = 10
        return node
    }

    // MARK: Photos that rhyme

    private func buildRhymes() {
        rhymeNode.childNodes.forEach { $0.removeFromParentNode() }
        guard !rhymes.isEmpty else { return }
        var m = Mesh()
        let palette: [SIMD4<Float>] = [SIMD4(1.0, 0.55, 0.75, 1), SIMD4(0.55, 0.85, 1.0, 1), SIMD4(1.0, 0.82, 0.45, 1), SIMD4(0.7, 0.65, 1.0, 1), SIMD4(0.55, 1.0, 0.75, 1)]
        for (k, (a, b)) in rhymes.enumerated() {
            let pa = Geo.point(a.lat, a.lon), pb = Geo.point(b.lat, b.lon)
            let ang = acos(max(-1, min(1, simd_dot(pa, pb))))
            let c0 = palette[k % palette.count] * 1.6, c1 = palette[(k + 2) % palette.count] * 1.6
            let steps = 72
            for i in 0...steps {
                let t = Float(i) / Float(steps)
                let dir = simd_normalize(simd_slerp(simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), simd_quatf(from: pa, to: pb), t).act(pa))
                let h = 1.002 + sin(.pi * t) * (0.04 + ang * 0.16)
                m.pos.append(dir * h)
                m.color.append(c0 * (1 - t) + c1 * t)
                if i > 0 { m.idx += [UInt32(m.pos.count - 2), UInt32(m.pos.count - 1)] }
            }
        }
        let geo = m.geometry(.line)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor.white
        mat.blendMode = .add
        mat.writesToDepthBuffer = false
        geo.materials = [mat]
        let n = SCNNode(geometry: geo)
        n.renderingOrder = 4
        rhymeNode.addChildNode(n)
        // Draw the arcs in.
        n.opacity = 0
        n.runAction(.fadeIn(duration: 1.2))
    }

    // MARK: Look and Color

    func setMode(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        let place = m == .place
        for n in [globe, halo, ring] { n.runAction(.fadeOpacity(to: place ? 1 : 0, duration: 0.5)) }
        globe.isHidden = false; halo.isHidden = false; ring.isHidden = false
        if place {
            space.runAction(.sequence([.fadeOut(duration: 0.4), .run { $0.isHidden = true }]))
        } else {
            buildSpace()
            space.isHidden = false
            space.opacity = 0
            space.runAction(.fadeIn(duration: 0.6))
            yaw = 0.4; tilt = m == .color ? 0.2 : 0.8; spaceDist = m == .color ? 11.5 : spaceFit
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self, self.mode == m else { return }
            for n in [self.globe, self.halo, self.ring] { n.isHidden = !place }
        }
        placeCamera()
    }

    /// Themes Vision's labels fall into, for Look (its label names, exactly or as a prefix like road_other).
    static let themes: [(String, [String])] = [
        ("Mountains", ["mountain", "hill", "cliff", "volcano", "glacier", "alps"]),
        ("Lakes and rivers", ["lake", "river", "waterfall", "waterways", "pond", "creek", "reflection"]),
        ("Ocean and beaches", ["ocean", "beach", "shore", "coast", "wave", "surf", "harbour", "lighthouse", "sea", "pier"]),
        ("Forests and trees", ["forest", "tree", "palm_tree", "conifer", "woodland", "jungle", "foliage"]),
        ("Deserts and canyons", ["desert", "canyon", "sand", "dune", "rocks", "arch", "mesa", "cave", "sandstone"]),
        ("Snow and ice", ["snow", "ice", "frozen", "iceberg", "ski", "snowfield"]),
        ("Sunsets", ["sunset_sunrise", "sunset", "sunrise", "rainbow", "dusk", "twilight"]),
        ("Night skies", ["night_sky", "night", "star", "milky_way", "aurora", "fireworks", "moon", "astronomy"]),
        ("Cities and buildings", ["cityscape", "city", "building", "skyscraper", "architecture", "street", "bridge", "tower", "house", "downtown"]),
        ("People", ["people", "adult", "child", "crowd", "portrait", "selfie", "baby"]),
        ("Wildlife", ["animal", "bird", "mammal", "insect", "butterfly", "deer", "bear", "dog", "cat", "fish", "cattle", "horse"]),
        ("Flowers and fields", ["flower", "blossom", "field", "meadow", "garden", "prairie", "farm", "crop"]),
        ("Food and drink", ["food", "dessert", "drink", "meal", "coffee", "cake", "fruit", "baked_goods", "beverage"]),
        ("On the road", ["road", "automobile", "car", "vehicle", "train", "airplane", "highway", "boat", "watercraft", "dashboard"]),
    ]
    /// Labels that say little on their own count for less.
    private static let weak: [String: Float] = ["rocks": 0.7, "hill": 0.85, "tree": 0.8, "vehicle": 0.8, "road": 0.85, "building": 0.85]

    static func theme(_ t: PhotoTraits?) -> String {
        guard let t else { return "Everything else" }
        var best = ("Everything else", Float(0.2))
        for (name, keys) in themes {
            for (label, c) in t.labels {
                guard let k = keys.first(where: { label == $0 || label.hasPrefix($0 + "_") }) else { continue }
                let v = c * (weak[k] ?? 1)
                if v > best.1 { best = (name, v) }
            }
        }
        return best.0
    }

    private func buildSpace() {
        space.childNodes.forEach { $0.removeFromParentNode() }
        spacePhotos = []
        spaceTargets = []
        guard let atlas, mode != .place else { return }
        var m = Mesh()
        let shown = photos
        if mode == .color {
            // Hue around, light up, colour out: greys rise in a column through the middle, black at the floor.
            let s: Float = shown.count > 2000 ? 0.028 : shown.count > 400 ? 0.045 : 0.062
            var glow = Mesh()
            for p in shown {
                guard let r = atlas.rect(p.url) else { continue }
                let t = traits[p.url]
                let hue = t?.hue ?? 0, sat = t?.sat ?? 0, bri = t?.bri ?? 0.5
                let a = hue * 2 * .pi
                let rad = sat < 0.12 ? sat * 1.5 : 0.35 + pow(sat, 0.8) * 2.4
                var jitter = SIMD3<Float>(Float.random(in: -1...1), Float.random(in: -1...1), Float.random(in: -1...1)) * s * 0.9
                if sat < 0.12 { jitter *= 0.6 }
                let c = SIMD3<Float>(sin(a) * rad, (bri - 0.5) * 4.2, cos(a) * rad) + jitter
                let out = rad > 0.2 ? SIMD3<Float>(sin(a), 0, cos(a)) : SIMD3<Float>(0, 0, 1)
                let side = simd_normalize(simd_cross(SIMD3(0, 1, 0), out))
                let k: Float = dim(p) ? 0.15 : 1
                m.quad(c - side * s - SIMD3(0, s, 0), c + side * s - SIMD3(0, s, 0), c + side * s + SIMD3(0, s, 0), c - side * s + SIMD3(0, s, 0),
                       uv: r, color: SIMD4(k, k, k, 1))
                spacePhotos.append(p)
                // Each print casts its own colour into the cloud.
                let col = NSColor(hue: CGFloat(hue), saturation: CGFloat(min(1, sat * 1.4)), brightness: CGFloat(max(0.35, bri)), alpha: 1)
                let g = s * 4.2, gk: Float = dim(p) ? 0.05 : 0.5
                let cc = SIMD4<Float>(Float(col.redComponent) * gk, Float(col.greenComponent) * gk, Float(col.blueComponent) * gk, 1)
                let back = c - out * 0.01
                glow.quad(back - side * g - SIMD3(0, g, 0), back + side * g - SIMD3(0, g, 0), back + side * g + SIMD3(0, g, 0), back - side * g + SIMD3(0, g, 0),
                          uv: SIMD4(0, 0, 1, 1), color: cc)
            }
            if !glow.idx.isEmpty {
                let gg = glow.geometry()
                let gm = SCNMaterial()
                gm.lightingModel = .constant
                gm.diffuse.contents = Self.glowImage
                gm.blendMode = .add
                gm.writesToDepthBuffer = false
                gm.isDoubleSided = true
                gg.materials = [gm]
                let gn = SCNNode(geometry: gg)
                gn.renderingOrder = 3
                space.addChildNode(gn)
            }
            let names = ["RED", "ORANGE", "YELLOW", "GREEN", "CYAN", "BLUE", "VIOLET", "MAGENTA"]
            for (i, n) in names.enumerated() {
                let a = Float(i) / Float(names.count) * 2 * .pi
                let l = textNode(n, size: 0.13, alpha: 0.55)
                l.simdPosition = SIMD3(sin(a) * 3.2, 0, cos(a) * 3.2)
                space.addChildNode(l)
            }
            for (n, y) in [("WHITE", Float(2.55)), ("BLACK", Float(-2.55))] {
                let l = textNode(n, size: 0.14, alpha: 0.7, weight: .semibold, tracking: 0.3)
                l.simdPosition = SIMD3(0, y, 0)
                space.addChildNode(l)
            }
        } else {
            // Look: islands of prints, one per theme, biggest in the middle.
            var groups: [String: [GlobePhoto]] = [:]
            for p in shown { groups[Self.theme(traits[p.url]), default: []].append(p) }
            let order = groups.sorted { $0.value.count > $1.value.count }
            let s: Float = shown.count > 2000 ? 0.03 : shown.count > 400 ? 0.05 : 0.075
            var placed: [(SIMD2<Float>, Float)] = []
            for (gi, (name, ps)) in order.enumerated() {
                let radius = s * 1.25 * Float(ps.count).squareRoot() + s * 2
                // Next free spot on a spiral around the middle.
                var spot = SIMD2<Float>(0, 0)
                var t: Float = 0
                while gi > 0 {
                    let rr = 0.25 * t, a = t * 1.3
                    spot = SIMD2(cos(a) * rr, sin(a) * rr)
                    if placed.allSatisfy({ simd_distance($0.0, spot) > $0.1 + radius + 0.35 }) { break }
                    t += 0.08
                }
                placed.append((spot, radius))
                for (i, p) in ps.sorted(by: { (traits[$0.url]?.hue ?? 0) < (traits[$1.url]?.hue ?? 0) }).enumerated() {
                    guard let r = atlas.rect(p.url) else { continue }
                    let rr = s * 1.25 * Float(i).squareRoot(), th = Float(i) * 2.39996
                    let bump = (1 - min(1, rr / max(radius, 0.001))) * 0.35 * radius
                    let c = SIMD3<Float>(spot.x + rr * cos(th), bump + Float.random(in: 0...s * 0.6), spot.y + rr * sin(th))
                    let k: Float = dim(p) ? 0.15 : 1
                    m.quad(c + SIMD3(-s, 0, s), c + SIMD3(s, 0, s), c + SIMD3(s, 0, -s), c + SIMD3(-s, 0, -s), uv: r, color: SIMD4(k, k, k, 1))
                    spacePhotos.append(p)
                }
                let l = textNode("\(name)  \(ps.count)", size: 0.16, alpha: 0.85, weight: .semibold, tracking: 0.04)
                l.simdPosition = SIMD3(spot.x, radius * 0.45 + 0.25, spot.y)
                space.addChildNode(l)
            }
            // Centre the cluster of islands and step back far enough to see them all.
            if !placed.isEmpty {
                let mid = placed.map(\.0).reduce(SIMD2<Float>(0, 0), +) / Float(placed.count)
                space.simdPivot = simd_float4x4(translation: SIMD3(mid.x, 0, mid.y))
                let reach = placed.map { simd_distance($0.0, mid) + $0.1 }.max() ?? 2
                spaceFit = Double(max(3, reach * 2.6 + 1.2))
                if mode == .look, abs(spaceDist - spaceFit) > 0.5 { spaceDist = spaceFit }
            }
        }
        if mode == .color { space.simdPivot = matrix_identity_float4x4 }
        spaceTargets = PickTarget.balls(m, verts: 4)
        let geo = m.geometry()
        geo.materials = [atlasMaterial]
        let n = SCNNode(geometry: geo)
        n.name = "prints"
        space.addChildNode(n)
        if mode == .color {
            // The axis of light, black to white.
            let axis = SCNCylinder(radius: 0.012, height: 4.6)
            let am = SCNMaterial()
            am.lightingModel = .constant
            am.diffuse.contents = NSGradient(starting: .black, ending: .white).map { g in
                NSImage(size: NSSize(width: 4, height: 256), flipped: false) { r in g.draw(in: r, angle: 90); return true }
            }
            axis.materials = [am]
            space.addChildNode(SCNNode(geometry: axis))
        }
    }

    // MARK: Camera

    private func updateProjection() {
        guard bounds.width > 0, bounds.height > 0, let cam = camera.camera else { return }
        let aspect = Double(bounds.width / bounds.height)
        let f = 1 / tan(cam.fieldOfView * .pi / 360)
        let near = cam.zNear, far = cam.zFar
        var m = SCNMatrix4()
        m.m11 = CGFloat(f / aspect); m.m22 = CGFloat(f)
        m.m33 = CGFloat((far + near) / (near - far)); m.m34 = -1
        m.m43 = CGFloat(2 * far * near / (near - far))
        // Shift the centre right by half the panels' width.
        m.m31 = -leftInset / bounds.width
        cam.projectionTransform = m
    }

    /// Pitch rises as you come down, so close-ups look across the land like from a plane.
    private func pitch(for d: Double) -> Double {
        let h = d - 1
        let t = max(0, min(1, (0.55 - h) / 0.5))
        return t * t * (3 - 2 * t) * 58 * .pi / 180
    }

    private func placeCamera() {
        if mode == .place {
            globe.simdOrientation = Geo.facing(lat, lon)
            let h = dist - 1, p = pitch(for: dist)
            let T = SIMD3<Float>(0, 0, 1)
            let pos = T + SIMD3<Float>(0, Float(-sin(p) * h), Float(cos(p) * h))
            let blend = Float(max(0, min(1, (h - 0.4) / 1.2)))
            let look = T * (1 - blend)
            camera.simdPosition = pos
            camera.simdLook(at: look, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
            let near = max(0.0006, h * 0.15)
            if abs(Double(camera.camera!.zNear) - near) / near > 0.2 { camera.camera?.zNear = near; updateProjection() }
            // The ring steps aside for close-ups; place names come in.
            ring.opacity = CGFloat(max(0, min(1, (dist - 2.4) / 1.0)))
            labelNode.opacity = CGFloat(max(0, min(1, (2.3 - dist) / 0.6)))
            let ls = Float(max(0.03, min(0.9, (dist - 1) / 1.9)))
            if labelNode.opacity > 0 {
                let cam = camera.simdWorldPosition
                for a in labelNode.childNodes {
                    a.simdScale = SIMD3(repeating: ls)
                    let w = globe.simdConvertPosition(a.simdPosition, to: nil)
                    a.isHidden = simd_dot(simd_normalize(w), simd_normalize(cam - w)) < 0.08
                }
            }
        } else {
            let pos = SIMD3<Float>(Float(sin(yaw) * cos(tilt)), Float(sin(tilt)), Float(cos(yaw) * cos(tilt))) * Float(spaceDist)
            camera.simdPosition = pos
            camera.simdLook(at: SIMD3(0, 0, 0), up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
            if abs(camera.camera!.zNear - 0.01) > 0.001 { camera.camera?.zNear = 0.01; updateProjection() }
        }
    }

    var cameraTarget: (lat: Double, lon: Double, dist: Double) { (lat, lon, dist) }

    func fly(to la: Double, _ lo: Double, dist d: Double, duration: Double = 2.2) {
        if mode != .place { lat = la; lon = lo; dist = d; return }
        var tl = lo
        while tl - lon > 180 { tl -= 360 }
        while tl - lon < -180 { tl += 360 }
        let arc = acos(max(-1, min(1, Double(simd_dot(Geo.point(lat, lon), Geo.point(la, lo))))))
        flight = ((lat, lon, dist), (la, tl, d), CACurrentMediaTime(), duration, arc > 0.3 ? min(2.2, arc * 1.2) : 0)
        idleUntil = CACurrentMediaTime() + duration + 4
    }

    /// Fits the photos in view; `whole` keeps the whole planet in view, turned to face them.
    func frame(_ ps: [GlobePhoto], animated: Bool = true, whole: Bool = false) {
        guard !ps.isEmpty else { return }
        var s = SIMD3<Float>(0, 0, 0)
        for p in ps { s += Geo.point(p.lat, p.lon) }
        let (la, lo) = Geo.latLon(s)
        let c = Geo.point(la, lo)
        let spread = ps.map { acos(max(-1, min(1, Double(simd_dot(c, Geo.point($0.lat, $0.lon)))))) }.sorted()
        let reach = spread[min(spread.count - 1, Int(Double(spread.count) * 0.9))]
        let d = whole ? Self.wholeGlobe : max(1.2, min(Self.wholeGlobe, 1.15 + reach * 4.2))
        let tl = whole ? max(-35, min(45, la)) : la
        if animated { fly(to: tl, lo, dist: d) } else { lat = tl; lon = lo; dist = d; placeCamera() }
    }

    func flyToGlobe() { fly(to: max(-30, min(40, lat)), lon, dist: Self.wholeGlobe, duration: 1.8) }

    @objc private func tick(_ l: CADisplayLink) {
        // Nothing to draw for a hidden or covered window.
        guard let w = window, w.isVisible, w.occlusionState.contains(.visible), !isHidden else { lastFrame = 0; scn.isPlaying = false; return }
        scn.isPlaying = true
        let now = CACurrentMediaTime()
        let dt = lastFrame == 0 ? 1.0 / 60 : min(0.1, now - lastFrame)
        lastFrame = now
        if let f = flight {
            let t = min(1, (now - f.start) / f.dur)
            let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            lat = f.from.0 + (f.to.0 - f.from.0) * e
            lon = f.from.1 + (f.to.1 - f.from.1) * e
            // Rise out and come back down on long hops, like a flight.
            let base = f.from.2 + (f.to.2 - f.from.2) * e
            dist = base + f.hop * sin(.pi * e) * max(0, 1 - min(f.from.2, f.to.2) / 4)
            if t >= 1 { flight = nil; lon = lon.truncatingRemainder(dividingBy: 360) }
        } else if spinning, now > idleUntil {
            if mode == .place, dist > 3.0 { lon -= dt * 3 } else if mode != .place { yaw += dt * 0.06 }
        }
        ringSpin.simdOrientation = simd_quatf(angle: Float(now * 0.012).truncatingRemainder(dividingBy: 2 * .pi), axis: SIMD3(0, 1, 0))
        placeCamera()
    }

    // MARK: Mouse

    private var dragStart: NSPoint?
    override func mouseDown(with e: NSEvent) {
        dragStart = convert(e.locationInWindow, from: nil)
        flight = nil
        idleUntil = CACurrentMediaTime() + 12
        onInteract?()
        if e.clickCount == 2 {
            let p = convert(e.locationInWindow, from: nil)
            if mode == .place, let ll = groundPoint(p) { fly(to: ll.0, ll.1, dist: max(1.1, 1 + (dist - 1) * 0.4), duration: 1.2) }
            else if mode != .place { spaceDist = max(1.5, spaceDist * 0.6) }
        }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let s = dragStart else { return }
        let p = convert(e.locationInWindow, from: nil)
        let dx = Double(p.x - s.x), dy = Double(p.y - s.y)
        dragStart = p
        if mode == .place {
            let k = (dist - 1) * 0.22
            lon -= dx * k
            lat = max(-85, min(85, lat - dy * k))
        } else {
            yaw -= dx * 0.006
            tilt = max(-1.2, min(1.45, tilt - dy * 0.006))
        }
        idleUntil = CACurrentMediaTime() + 12
    }
    override func mouseUp(with e: NSEvent) {
        defer { dragStart = nil }
        guard e.clickCount == 1, let s = dragStart else { return }
        let p = convert(e.locationInWindow, from: nil)
        if hypot(p.x - s.x, p.y - s.y) < 3, let hit = pick(p) { onPick?(hit.0, hit.1) }
    }
    override func scrollWheel(with e: NSEvent) {
        let dy = Double(e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.01 : e.scrollingDeltaY * 0.08)
        zoom(by: exp(-dy))
    }
    override func magnify(with e: NSEvent) { zoom(by: exp(-Double(e.magnification) * 1.6)) }

    private func zoom(by f: Double) {
        flight = nil
        idleUntil = CACurrentMediaTime() + 12
        onInteract?()
        if mode == .place { dist = max(1.04, min(8, 1 + (dist - 1) * f)) }
        else { spaceDist = max(1.2, min(20, spaceDist * f)) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    private var lastHover: CFTimeInterval = 0
    override func mouseMoved(with e: NSEvent) {
        let now = CACurrentMediaTime()
        guard now - lastHover > 0.05 else { return }
        lastHover = now
        let p = convert(e.locationInWindow, from: nil)
        if let hit = pick(p) {
            let n = hit.1.count
            onHover?((nameFor?(hit.0) ?? hit.0.url.lastPathComponent) + (n > 1 ? "  ·  \(n) photos" : ""), p)
        } else { onHover?(nil, p) }
    }
    override func mouseExited(with event: NSEvent) { onHover?(nil, .zero) }

    /// The view point as a ray in world space: origin and direction.
    private func worldRay(_ p: NSPoint) -> (SIMD3<Float>, SIMD3<Float>)? {
        guard bounds.width > 0, bounds.height > 0, let cam = camera.camera else { return nil }
        let x = Float(2 * p.x / bounds.width - 1), y = Float(2 * p.y / bounds.height - 1)
        let inv = (simd_float4x4(cam.projectionTransform) * camera.simdWorldTransform.inverse).inverse
        let n = inv * SIMD4<Float>(x, y, -1, 1), f = inv * SIMD4<Float>(x, y, 1, 1)
        let a = SIMD3(n.x, n.y, n.z) / n.w, b = SIMD3(f.x, f.y, f.z) / f.w
        return (a, simd_normalize(b - a))
    }

    /// The ray in a node's own space (every node here only turns or moves, so distances along it stay the same).
    private func ray(_ r: (SIMD3<Float>, SIMD3<Float>), in node: SCNNode) -> (SIMD3<Float>, SIMD3<Float>) {
        (node.simdConvertPosition(r.0, from: nil), simd_normalize(node.simdConvertVector(r.1, from: nil)))
    }

    /// Where a ray first meets the planet (radius 1, in the globe's space).
    private static func hitSphere(_ o: SIMD3<Float>, _ d: SIMD3<Float>, radius: Float = 1) -> Float? {
        let b = simd_dot(o, d), c = simd_dot(o, o) - radius * radius
        let disc = b * b - c
        guard disc >= 0 else { return nil }
        let t = -b - disc.squareRoot()
        return t > 0 ? t : nil
    }

    /// The target a ray passes closest to the middle of: index and distance along the ray. Anything at least
    /// `minPixel` (world size of one pixel per unit of distance) × 4 across counts, so tiny prints can still be pointed at.
    private static func nearest(_ targets: [PickTarget], _ o: SIMD3<Float>, _ d: SIMD3<Float>, before limit: Float, minPixel: Float = 0) -> (Int, Float)? {
        var best: (Int, Float, Float)?
        for (i, t) in targets.enumerated() {
            // Closest approach between the ray and the segment a–b.
            let u = t.b - t.a, w = o - t.a
            let uu = simd_dot(u, u), ud = simd_dot(u, d), uw = simd_dot(u, w), dw = simd_dot(d, w)
            var s: Float = 0, rt: Float
            if uu < 1e-12 { rt = -dw } else {
                let den = uu - ud * ud
                s = den > 1e-9 ? max(0, min(1, (ud * -dw + uw) / den)) : 0
                rt = simd_dot(t.a + u * s - o, d)
            }
            guard rt > 0, rt < limit else { continue }
            if uu >= 1e-12 { s = max(0, min(1, simd_dot(o + d * rt - t.a, u) / uu)) }
            let r = max(t.r, rt * minPixel * 4)
            let miss = simd_distance(o + d * rt, t.a + u * s) / r
            if miss <= 1, best.map({ miss < $0.2 }) ?? true { best = (i, rt, miss) }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// The world size of one pixel, per unit of distance from the camera.
    private var pixelAngle: Float { Float(2 * tan((camera.camera?.fieldOfView ?? 36) * .pi / 360) / max(1, Double(bounds.height))) }

    /// Where on the ground a point in the view lands.
    private func groundPoint(_ p: NSPoint) -> (Double, Double)? {
        guard let r = worldRay(p) else { return nil }
        let (o, d) = ray(r, in: globe)
        guard let t = Self.hitSphere(o, d) else { return nil }
        return Geo.latLon(o + d * t)
    }

    /// The photo under a point, and the others from the same place. Worked out from the shapes' positions
    /// rather than asking SceneKit, which would wait for the frame being drawn.
    func pick(_ p: NSPoint) -> (GlobePhoto, [GlobePhoto])? {
        guard let r = worldRay(p) else { return nil }
        if mode != .place {
            let (o, d) = ray(r, in: space)
            guard let (i, _) = Self.nearest(spaceTargets, o, d, before: .infinity, minPixel: pixelAngle), spacePhotos.indices.contains(i) else { return nil }
            let ph = spacePhotos[i]
            let theme = Self.theme(traits[ph.url])
            return (ph, mode == .look ? spacePhotos.filter { Self.theme(traits[$0.url]) == theme } : [ph])
        }
        let (o, d) = ray(r, in: globe)
        let ground = Self.hitSphere(o, d)
        let limit = (ground ?? .infinity) + 0.0015
        var best: (Float, (GlobePhoto, [GlobePhoto]))?
        func offer(_ t: Float, _ v: @autoclosure () -> (GlobePhoto, [GlobePhoto])) { if best.map({ t < $0.0 }) ?? true { best = (t, v()) } }
        let px = pixelAngle
        if let (i, t) = Self.nearest(printTargets, o, d, before: limit, minPixel: px), printPhotos.indices.contains(i) {
            let ph = printPhotos[i]; offer(t, (ph, photos.filter { $0.cell == ph.cell }))
        }
        if let (i, t) = Self.nearest(towerTargets, o, d, before: limit, minPixel: px), towerPhotos.indices.contains(i) {
            let ph = towerPhotos[i]; offer(t, (ph, photos.filter { $0.cell == ph.cell }))
        }
        if let (i, t) = Self.nearest(barTargets, o, d, before: limit, minPixel: px), barCells.indices.contains(i) {
            let ps = barCells[i]; offer(t, (ps.max { $0.date < $1.date }!, ps))
        }
        if ring.opacity > 0.3 {
            let (ro, rd) = ray(r, in: ringSpin)
            if let (i, t) = Self.nearest(ringTargets, ro, rd, before: limit, minPixel: px), ringPhotos.indices.contains(i) {
                let ph = ringPhotos[i]
                offer(t, (ph, Array(ringPhotos[max(0, i - 6)..<min(ringPhotos.count, i + 7)])))
            }
        }
        if let best { return best.1 }
        // Near a pool of light counts as on it.
        guard let g = ground else { return nil }
        let here = o + d * g
        let tol = Float(0.004 + (dist - 1) * 0.02)
        var near: (Float, [GlobePhoto])?
        for c in glowCenters where simd_distance(c.0, here) < tol && (near.map { simd_distance(c.0, here) < $0.0 } ?? true) { near = (simd_distance(c.0, here), c.1) }
        guard let ps = near?.1 else { return nil }
        return (ps.max { $0.date < $1.date }!, ps)
    }

    var isFlying: Bool { flight != nil }

    /// For tests: clicking where a print is drawn picks that print's place.
    func debugPickCheck() -> (tried: Int, ok: Int) {
        var tried = 0, ok = 0
        for (t, ph) in zip(printTargets + towerTargets, printPhotos + towerPhotos).prefix(12) {
            let w = globe.simdConvertPosition(t.a, to: nil)
            // Only prints on the side facing us.
            guard simd_dot(simd_normalize(w), simd_normalize(camera.simdWorldPosition - w)) > 0.2 else { continue }
            let p = scn.projectPoint(SCNVector3(w))
            tried += 1
            if let hit = pick(NSPoint(x: CGFloat(p.x), y: CGFloat(p.y))), hit.0.cell == ph.cell { ok += 1 }
        }
        return (tried, ok)
    }

    private(set) var framesDrawn = 0
    func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.framesDrawn == 0 { Perf.log("globe: first frame") }
            self.framesDrawn += 1
        }
    }

    /// For tests and the snapshot tool.
    var debugState: (photos: Int, prints: Int, ring: Int, atlas: Bool) { (photos.count, printPhotos.count + towerPhotos.count, ringPhotos.count, atlas != nil) }
}

extension simd_float4x4 {
    init(translation t: SIMD3<Float>) {
        self = matrix_identity_float4x4
        columns.3 = SIMD4(t.x, t.y, t.z, 1)
    }
}
