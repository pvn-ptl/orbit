import AppKit
import CryptoKit
import ImageIO
import OrbitCore

struct ImportOptions {
    var destination: URL
    var backup: URL?
    var folderTemplate: String
    var fileTemplate: String
    var event: String
    var skipImported: Bool
    var writeXMP: Bool
    var verify: Bool
    var eject: URL?

    static func current(event: String, eject: URL?) -> ImportOptions {
        let s = Settings.shared
        return ImportOptions(destination: URL(fileURLWithPath: s.importDestination), backup: s.importBackup.map { URL(fileURLWithPath: $0) },
                             folderTemplate: s.importFolderTemplate, fileTemplate: s.importFileTemplate, event: event,
                             skipImported: s.importSkipImported, writeXMP: s.importWriteXMP, verify: s.importVerify, eject: s.importEject ? eject : nil)
    }
}

/// Where each file of each shot goes.
struct ImportPlan {
    struct File { let source: URL; let relative: String; let size: Int64; let isDisplay: Bool }
    struct Item { let shot: Shot; let mark: CullMark; var files: [File] }
    var items: [Item] = []
    var skipped = 0
    var bytes: Int64 { items.reduce(0) { $0 + $1.files.reduce(0) { $0 + $1.size } } }

    static func make(_ shots: [(Shot, CullMark)], options o: ImportOptions, ledger: ImportLedger) -> ImportPlan {
        var plan = ImportPlan()
        var seq = 0
        var taken = Set<String>()
        for (shot, mark) in shots.sorted(by: { $0.0.date < $1.0.date }) {
            if o.skipImported, ledger.wasImported(shot) { plan.skipped += 1; continue }
            seq += 1
            let folder = ImportNaming.render(o.folderTemplate, date: shot.date, name: shot.name, camera: shot.camera, lens: shot.lens, seq: seq, event: o.event)
            var base = ImportNaming.render(o.fileTemplate, date: shot.date, name: shot.name, camera: shot.camera, lens: shot.lens, seq: seq, event: o.event)
            if base.isEmpty { base = shot.name }
            base = base.replacingOccurrences(of: "/", with: "-")
            // Two shots rendering to the same name (no {seq} in the template) get a counter.
            var candidate = base, n = 2
            while taken.contains((folder + "/" + candidate).lowercased()) { candidate = "\(base)-\(n)"; n += 1 }
            taken.insert((folder + "/" + candidate).lowercased())
            func rel(_ path: String) -> String {
                let ext = (path as NSString).pathExtension
                let name = ext.isEmpty ? candidate : "\(candidate).\(ext)"
                return folder.isEmpty ? name : "\(folder)/\(name)"
            }
            var files = shot.files.map { File(source: $0.url, relative: rel($0.path), size: $0.size, isDisplay: $0.path == shot.display.path) }
            for sc in shot.sidecars {
                let sz = (try? FileManager.default.attributesOfItem(atPath: sc)[.size] as? Int64) ?? 0
                files.append(File(source: URL(fileURLWithPath: sc), relative: rel(sc), size: sz ?? 0, isDisplay: false))
            }
            plan.items.append(Item(shot: shot, mark: mark, files: files))
        }
        return plan
    }
}

final class ImportJob: Job {
    private let plan: ImportPlan
    private let options: ImportOptions
    private let ledger: ImportLedger
    private var stop = false
    private(set) var imported: [URL] = []

    init(plan: ImportPlan, options: ImportOptions, ledger: ImportLedger, sourceName: String) {
        self.plan = plan
        self.options = options
        self.ledger = ledger
        super.init()
        title = "Importing \(plan.items.count) shot\(plan.items.count == 1 ? "" : "s") from \(sourceName)"
        to = options.destination
        totalItems = plan.items.count
        totalBytes = plan.bytes * (options.backup == nil ? 1 : 2)
    }

    override var statusText: String {
        switch state {
        case .finished: "Imported \(doneItems) shots" + (failures.isEmpty ? "" : " · \(failures.count) problems")
        case .cancelled: "Stopped after \(doneItems) shots"
        case .needsAttention: "\(failures.count) file\(failures.count == 1 ? "" : "s") couldn't be imported"
        default: "\(doneItems) of \(totalItems)" + (currentFile.map { " · \($0)" } ?? "")
        }
    }
    override var blocksQuit: Bool { isActive }
    override var canResume: Bool { false }
    override func cancel() { stop = true }

    func start() {
        state = .running
        JobManager.shared.add(self)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let fm = FileManager.default
            var fails: [TransferFailure] = []
            var done: [URL] = []
            for item in plan.items {
                if stop { break }
                var displayDest: URL?
                for f in item.files {
                    if stop { break }
                    DispatchQueue.main.async { self.currentFile = f.source.lastPathComponent; self.changed(force: false) }
                    for root in [options.destination] + (options.backup.map { [$0] } ?? []) {
                        let dest = root.appendingPathComponent(f.relative)
                        do {
                            try copy(f.source, to: dest, size: f.size)
                            if root == options.destination { if f.isDisplay { displayDest = dest }; done.append(dest) }
                        } catch {
                            fails.append(TransferFailure(item: f.source, reason: "\(dest.path): \(error.localizedDescription)"))
                        }
                        DispatchQueue.main.async { self.doneBytes += f.size; self.changed(force: false) }
                    }
                }
                if options.writeXMP, !item.mark.isEmpty {
                    for root in [options.destination] + (options.backup.map { [$0] } ?? []) { writeMark(item, root: root) }
                }
                if let d = displayDest { ledger.record(name: item.shot.display.name, size: item.shot.display.size, at: d.path) }
                DispatchQueue.main.async { self.doneItems += 1; self.changed(force: false) }
            }
            ledger.save()
            _ = fm
            DispatchQueue.main.async {
                self.imported = done
                self.failures = fails
                self.finishedAt = Date()
                self.state = self.stop ? .cancelled : (fails.isEmpty ? .finished : .needsAttention)
                self.onFinish?(done)
                if fails.isEmpty, !self.stop, let v = self.options.eject {
                    DispatchQueue.global().async { try? NSWorkspace.shared.unmountAndEjectDevice(at: v) }
                }
            }
        }
    }

    /// Copies through a temporary name so a half-copied file never looks finished; an identical file already there is kept.
    private func copy(_ src: URL, to dest: URL, size: Int64) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let s = (try? fm.attributesOfItem(atPath: dest.path))?[.size] as? Int64, s == size { return }
        var target = dest
        var n = 2
        while fm.fileExists(atPath: target.path) {
            let ext = dest.pathExtension, base = dest.deletingPathExtension().lastPathComponent
            target = dest.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)")
            n += 1
        }
        let part = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).orbit-part")
        try? fm.removeItem(at: part)
        try fm.copyItem(at: src, to: part)
        if options.verify, try Self.digest(src) != Self.digest(part) {
            try? fm.removeItem(at: part)
            throw NSError(domain: "Orbit", code: 1, userInfo: [NSLocalizedDescriptionKey: "the copy didn't match the original"])
        }
        try fm.moveItem(at: part, to: target)
    }

    static func digest(_ u: URL) throws -> Data {
        let h = try FileHandle(forReadingFrom: u)
        defer { try? h.close() }
        var sha = SHA256()
        while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { sha.update(data: d) }
        return Data(sha.finalize())
    }

    /// Ratings and labels for Lightroom and Bridge: an XMP sidecar beside a RAW, or written into a JPEG's own metadata.
    private func writeMark(_ item: ImportPlan.Item, root: URL) {
        guard let display = item.files.first(where: { $0.isDisplay }) ?? item.files.first else { return }
        if let raw = item.files.first(where: { PhotoTypes.raw.contains(($0.relative as NSString).pathExtension.lowercased()) }) {
            let xmp = root.appendingPathComponent((raw.relative as NSString).deletingPathExtension + ".xmp")
            if !FileManager.default.fileExists(atPath: xmp.path) { try? XMPSidecar.make(item.mark).write(to: xmp, atomically: true, encoding: .utf8) }
        }
        let ext = (display.relative as NSString).pathExtension.lowercased()
        if PhotoTypes.jpeg.contains(ext) || ext == "tif" || ext == "tiff" || ext == "png" {
            Self.embed(item.mark, in: root.appendingPathComponent(display.relative))
        }
    }

    /// Adds xmp:Rating and xmp:Label to an image without re-encoding it.
    static func embed(_ m: CullMark, in u: URL) {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil), let type = CGImageSourceGetType(src) else { return }
        let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
        let ns = "http://ns.adobe.com/xap/1.0/" as CFString
        CGImageMetadataRegisterNamespaceForPrefix(meta, ns, "xmp" as CFString, nil)
        CGImageMetadataSetValueWithPath(meta, nil, "xmp:Rating" as CFString, (m.flag < 0 ? -1 : m.rating) as CFNumber)
        if m.label > 0 { CGImageMetadataSetValueWithPath(meta, nil, "xmp:Label" as CFString, CullMark.labelNames[m.label] as CFString) }
        let tmp = u.deletingLastPathComponent().appendingPathComponent(".\(u.lastPathComponent).orbit-meta")
        guard let dst = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil) else { return }
        let opts: [CFString: Any] = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: true]
        if CGImageDestinationCopyImageSource(dst, src, opts as CFDictionary, nil) {
            _ = try? FileManager.default.replaceItemAt(u, withItemAt: tmp)
        } else { try? FileManager.default.removeItem(at: tmp) }
    }
}
