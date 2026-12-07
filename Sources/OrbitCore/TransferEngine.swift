import Foundation

/// When a move between drives deletes its sources.
public enum MoveSourceDeletion: String, Codable, CaseIterable, Sendable {
    /// After everything has been copied (nothing is lost if the copy fails half way).
    case safe
    /// Each file as soon as it has been copied (needs less free space on neither side, finishes sooner).
    case concurrent
}

public enum ConflictKind: Sendable, Equatable { case file, folder, package, link }

public enum ConflictAnswer: Sendable, Equatable {
    case skip, overwrite, keepBoth, merge, trashAndReplace, abort
}

public struct ConflictQuestion: Sendable {
    public let source: URL
    public let existing: URL
    public let kind: ConflictKind
    public let op: TransferOp
}

public struct ConflictDecision: Sendable {
    public var answer: ConflictAnswer
    /// Use the same answer for every later clash of this kind.
    public var forAll: Bool
    public init(_ answer: ConflictAnswer, forAll: Bool = false) { self.answer = answer; self.forAll = forAll }
}

public struct TransferFailure: Sendable, Equatable {
    public let item: URL
    public let reason: String
    public init(item: URL, reason: String) { self.item = item; self.reason = reason }
}

public struct TransferProgress: Sendable {
    public enum Phase: Sendable { case preparing, transferring, deleting, finished }
    public var phase: Phase = .preparing
    public var totalBytes: Int64 = 0
    public var doneBytes: Int64 = 0
    public var totalItems = 0
    public var doneItems = 0
    public var currentFile: String?
}

/// Pause, resume and cancel, shared between the job's UI and its worker thread.
public final class TransferControl: @unchecked Sendable {
    private let cond = NSCondition()
    private var paused = false
    private var cancelled = false

    public init() {}

    public func pause() { cond.lock(); paused = true; cond.unlock() }
    public func resume() { cond.lock(); paused = false; cond.broadcast(); cond.unlock() }
    public func cancel() { cond.lock(); cancelled = true; paused = false; cond.broadcast(); cond.unlock() }
    /// Clears a cancel so the same work can be resumed.
    public func reset() { cond.lock(); cancelled = false; paused = false; cond.unlock() }
    public var isCancelled: Bool { cond.lock(); defer { cond.unlock() }; return cancelled }
    public var isPaused: Bool { cond.lock(); defer { cond.unlock() }; return paused }

    /// Waits while paused. False once cancelled.
    public func checkpoint() -> Bool {
        cond.lock(); defer { cond.unlock() }
        while paused && !cancelled { cond.wait() }
        return !cancelled
    }
}

/// Copies or moves items between folders on this Mac and remote locations.
///
/// One engine is one job. `run` can be called again after a cancel: finished files are skipped,
/// partly written files continue where they stopped, and conflict answers are remembered.
public final class TransferEngine: @unchecked Sendable {
    public enum Outcome: Sendable, Equatable { case finished, cancelled, aborted }
    struct Cancelled: Error {}
    struct Aborted: Error {}

    public let op: TransferOp
    public let sources: [URL]
    public let destination: URL
    public var deletion: MoveSourceDeletion = .safe
    public var onProgress: ((TransferProgress) -> Void)?
    public var resolve: ((ConflictQuestion) -> ConflictDecision)?
    /// Moves an existing item out of the way for "Move Existing to Trash and Replace".
    public var trash: ((URL) throws -> Void)?

    /// Where each top-level source ended up (for selecting results and for undo).
    public private(set) var placed: [(source: URL, dest: URL)] = []
    public private(set) var failures: [TransferFailure] = []
    public private(set) var progress = TransferProgress()

    private var prepared = false
    private var finishedSources = Set<String>()
    private var skippedUnder = Set<String>()
    private var decisions: [String: ConflictAnswer] = [:]
    private var forAll: [ConflictKind: ConflictAnswer] = [:]
    /// Final destination path → its hidden partial file, for resuming.
    private var partials: [String: URL] = [:]
    private var lastReport = Date.distantPast
    private var control = TransferControl()

    public init(op: TransferOp, sources: [URL], destination: URL) {
        self.op = op
        self.sources = sources
        self.destination = destination
    }

    // MARK: Running

    @discardableResult
    public func run(control: TransferControl) -> Outcome {
        self.control = control
        failures = []
        do {
            if !prepared { try prepare(); prepared = true }
            progress.phase = .transferring
            report(force: true)
            for src in sources {
                guard control.checkpoint() else { throw Cancelled() }
                try transferTop(src)
            }
            if op == .move, deletion == .safe { try deleteMovedSources() }
            progress.phase = .finished
            progress.currentFile = nil
            report(force: true)
            return .finished
        } catch is Cancelled {
            return .cancelled
        } catch is Aborted {
            return .aborted
        } catch {
            failures.append(TransferFailure(item: destination, reason: error.localizedDescription))
            return .finished
        }
    }

    /// Removes partly copied files left by a cancelled run.
    public func discardPartials() {
        for (_, part) in partials { try? VFS.remove(part) }
        partials = [:]
    }

    public var hasPartials: Bool { !partials.isEmpty }

    private func report(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) > 0.08 else { return }
        lastReport = now
        onProgress?(progress)
    }

    // MARK: Preparing

    private func prepare() throws {
        progress.phase = .preparing
        report(force: true)
        var bytes: Int64 = 0, items = 0
        for src in sources {
            guard control.checkpoint() else { throw Cancelled() }
            if op == .move, VFS.sameVolume(src, destination) {
                items += 1   // a rename: no bytes to copy
                continue
            }
            let (b, n) = VFS.treeSize(src, cancelled: { self.control.isCancelled })
            bytes += b
            items += n
        }
        progress.totalBytes = bytes
        progress.totalItems = items
    }

    // MARK: Top level

    private func transferTop(_ src: URL) throws {
        if finishedSources.contains(src.path) { return }
        let parent = src.deletingLastPathComponent()
        let sameFolder = VFS.samePath(parent, destination)
        if sameFolder && op == .move { finishedSources.insert(src.path); progress.doneItems += 1; return }
        if op == .move || op == .copy, VFS.isSameOrInside(destination, src), (try? VFS.node(src))?.isDirectory == true {
            failures.append(TransferFailure(item: src, reason: "A folder can't be \(op == .move ? "moved" : "copied") into itself."))
            finishedSources.insert(src.path)
            return
        }
        var dst = destination.appendingPathComponent(src.lastPathComponent)
        if sameFolder { dst = VFS.uniqueName(for: dst) }   // copying into its own folder keeps both
        do {
            if let final = try transfer(src, to: dst, merging: false) {
                placed.append((src, final))
            }
            finishedSources.insert(src.path)
        } catch let e as Cancelled { throw e } catch let e as Aborted { throw e } catch {
            failures.append(TransferFailure(item: src, reason: error.localizedDescription))
            skippedUnder.insert(src.path)
            finishedSources.insert(src.path)
        }
    }

    /// Moving across drives with Safe deletion: remove sources once everything under them arrived.
    private func deleteMovedSources() throws {
        progress.phase = .deleting
        report(force: true)
        for (src, _) in placed where !VFS.sameVolume(src, destination) {
            guard control.checkpoint() else { throw Cancelled() }
            if skippedUnder.contains(where: { $0 == src.path || $0.hasPrefix(src.path + "/") }) { continue }
            do { try VFS.removeTree(src) } catch {
                failures.append(TransferFailure(item: src, reason: "Copied, but the original couldn't be removed: \(error.localizedDescription)"))
            }
        }
    }

    // MARK: Items

    /// Returns where the item ended up, or nil when it was skipped.
    private func transfer(_ src: URL, to proposed: URL, merging: Bool) throws -> URL? {
        guard control.checkpoint() else { throw Cancelled() }
        if finishedSources.contains(src.path) { return proposed }
        let node = try VFS.node(src)
        var dst = proposed
        var answer: ConflictAnswer?

        if partials[dst.path] == nil, let existing = try? VFS.node(dst) {
            let kind: ConflictKind = node.isLink ? .link : node.isPackage ? .package
                : (node.isDirectory && existing.isDirectory ? .folder : .file)
            if kind == .folder && merging {
                answer = .merge   // folders inside a merged folder merge without asking
            } else if let a = decisions[src.path] ?? forAll[kind] {
                answer = a
            } else {
                let d = resolve?(ConflictQuestion(source: src, existing: dst, kind: kind, op: op)) ?? ConflictDecision(.keepBoth)
                decisions[src.path] = d.answer
                if d.forAll { forAll[kind] = d.answer }
                answer = d.answer
            }
            switch answer! {
            case .skip:
                skippedUnder.insert(src.path)
                let (b, n) = VFS.treeSize(src, cancelled: { false })
                progress.doneBytes += b
                progress.doneItems += n
                report()
                return nil
            case .abort:
                throw Aborted()
            case .keepBoth:
                dst = VFS.uniqueName(for: dst)
                answer = nil
            case .trashAndReplace:
                if let trash { try trash(dst) } else { try VFS.removeTree(dst) }
                answer = nil
            case .overwrite:
                // Files are replaced atomically once the new copy is complete; anything else is cleared first.
                if node.isDirectory || existing.isDirectory || node.isLink {
                    if let trash { try trash(dst) } else { try VFS.removeTree(dst) }
                    answer = nil
                }
            case .merge:
                break
            }
        }

        // Same drive move: one rename.
        if op == .move, answer != .merge, VFS.sameVolume(src, dst.deletingLastPathComponent()) {
            try VFS.rename(src, to: dst, replacing: answer == .overwrite)
            progress.doneItems += 1
            report()
            return dst
        }

        if node.isLink {
            try VFS.copyLink(src, to: dst)
            progress.doneItems += 1
        } else if node.isDirectory {
            if answer != .merge { try VFS.makeDirectory(dst) }
            for child in try VFS.children(src) {
                _ = try transfer(child, to: dst.appendingPathComponent(child.lastPathComponent), merging: merging || answer == .merge)
            }
            VFS.copyMetadata(src, to: dst)
            progress.doneItems += 1
            if op == .move, deletion == .concurrent, !skippedUnder.contains(where: { $0.hasPrefix(src.path + "/") }) {
                try? VFS.remove(src)
            }
        } else {
            try copyFile(src, to: dst, size: node.size)
            if op == .move, deletion == .concurrent { try? VFS.remove(src) }
        }
        finishedSources.insert(src.path)
        report()
        return dst
    }

    private func copyFile(_ src: URL, to dst: URL, size: Int64) throws {
        progress.currentFile = src.lastPathComponent
        report()
        let part = partials[dst.path] ?? dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).orbitpart")
        var offset: Int64 = 0
        if partials[dst.path] != nil, let n = try? VFS.node(part) { offset = n.size } else { try? VFS.remove(part) }
        partials[dst.path] = part
        let start = progress.doneBytes
        progress.doneBytes += offset
        try VFS.copyData(src, to: part, offset: offset, control: control) { written in
            self.progress.doneBytes = start + written
            self.report()
        }
        progress.doneBytes = start + size
        try VFS.rename(part, to: dst, replacing: true)
        partials[dst.path] = nil
        VFS.copyMetadata(src, to: dst)
        progress.doneItems += 1
    }
}

// MARK: - File access, local or remote

/// The few operations a transfer needs, for local paths and remote locations alike.
public enum VFS {
    public struct Node: Sendable {
        public var isDirectory: Bool
        public var isPackage: Bool
        public var isLink: Bool
        public var size: Int64
    }

    static func remote(_ url: URL) -> RemoteFileSystem? { url.isFileURL ? nil : RemoteRegistry.resolve?(url) }

    public static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.isFileURL == b.isFileURL && a.standardizedFileURL.path == b.standardizedFileURL.path && a.host == b.host
    }

    public static func isSameOrInside(_ inner: URL, _ outer: URL) -> Bool {
        guard inner.isFileURL == outer.isFileURL, inner.host == outer.host else { return false }
        let i = inner.standardizedFileURL.path, o = outer.standardizedFileURL.path
        return i == o || i.hasPrefix(o.hasSuffix("/") ? o : o + "/")
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        if a.isFileURL && b.isFileURL { return FileOps.sameVolume(a, b) }
        // Two places on one server: renames happen on the server.
        return !a.isFileURL && !b.isFileURL && a.scheme == b.scheme && a.host == b.host && a.port == b.port && a.user == b.user
    }

    public static func node(_ url: URL) throws -> Node {
        if let r = remote(url) {
            guard let it = try r.stat(url) else { throw CocoaError(.fileNoSuchFile) }
            return Node(isDirectory: it.isDirectory, isPackage: false, isLink: false, size: it.size ?? 0)
        }
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        let type = st.st_mode & S_IFMT
        let isDir = type == S_IFDIR
        let isPkg = isDir && ((try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false)
        return Node(isDirectory: isDir, isPackage: isPkg, isLink: type == S_IFLNK, size: Int64(st.st_size))
    }

    public static func children(_ url: URL) throws -> [URL] {
        if let r = remote(url) { return try r.list(url).map(\.url) }
        return try FileManager.default.contentsOfDirectory(atPath: url.path).map { url.appendingPathComponent($0) }
    }

    /// Total bytes and item count under `url`.
    public static func treeSize(_ url: URL, cancelled: () -> Bool) -> (Int64, Int) {
        guard let n = try? node(url) else { return (0, 0) }
        if !n.isDirectory || n.isLink { return (n.isLink ? 0 : n.size, 1) }
        var bytes: Int64 = 0, items = 1
        if url.isFileURL {
            if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: []) {
                for case let u as URL in e {
                    if cancelled() { break }
                    items += 1
                    if let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true { bytes += Int64(v.fileSize ?? 0) }
                }
            }
        } else if let kids = try? children(url) {
            for k in kids { let (b, i) = treeSize(k, cancelled: cancelled); bytes += b; items += i }
        }
        return (bytes, items)
    }

    public static func makeDirectory(_ url: URL) throws {
        if let r = remote(url) { try r.makeDirectory(url); return }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    public static func remove(_ url: URL) throws {
        if let r = remote(url) { try r.remove(url, isDirectory: (try? node(url))?.isDirectory ?? false); return }
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return }
        if (st.st_mode & S_IFMT) == S_IFDIR { if rmdir(url.path) != 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) } }
        else if unlink(url.path) != 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    public static func removeTree(_ url: URL) throws {
        if url.isFileURL { try FileManager.default.removeItem(at: url); return }
        if (try? node(url))?.isDirectory == true { for c in try children(url) { try removeTree(c) } }
        try remove(url)
    }

    public static func rename(_ a: URL, to b: URL, replacing: Bool) throws {
        if let r = remote(a) {
            if replacing, (try? r.stat(b)) != nil { try? r.remove(b, isDirectory: false) }
            try r.rename(a, to: b)
            return
        }
        if !replacing, FileManager.default.fileExists(atPath: b.path) { throw CocoaError(.fileWriteFileExists) }
        if Darwin.rename(a.path, b.path) != 0 {
            if errno == EXDEV { try FileManager.default.moveItem(at: a, to: b); return }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    public static func copyLink(_ src: URL, to dst: URL) throws {
        guard src.isFileURL, dst.isFileURL else { throw CocoaError(.featureUnsupported) }
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: src.path)
        try FileManager.default.createSymbolicLink(atPath: dst.path, withDestinationPath: target)
    }

    /// Copies a file's bytes into `part`, continuing from `offset`. `progress` gets the bytes written so far.
    public static func copyData(_ src: URL, to part: URL, offset: Int64, control: TransferControl, progress: @escaping (Int64) -> Void) throws {
        switch (src.isFileURL, part.isFileURL) {
        case (true, true):
            try localCopy(src, part, offset: offset, control: control, progress: progress)
        case (false, true):
            guard let r = remote(src) else { throw CocoaError(.fileReadUnknown) }
            try r.download(src, to: part, offset: offset) { n in progress(n); return control.checkpoint() }
            if control.isCancelled { throw TransferEngine.Cancelled() }
        case (true, false):
            guard let r = remote(part) else { throw CocoaError(.fileWriteUnknown) }
            try r.upload(src, to: part, offset: offset) { n in progress(n); return control.checkpoint() }
            if control.isCancelled { throw TransferEngine.Cancelled() }
        case (false, false):
            // Server to server goes through a temporary file here.
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-relay-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard let a = remote(src), let b = remote(part) else { throw CocoaError(.fileReadUnknown) }
            try a.download(src, to: tmp, offset: 0) { n in progress(n / 2); return control.checkpoint() }
            if control.isCancelled { throw TransferEngine.Cancelled() }
            let half = (try? node(src))?.size ?? 0
            try b.upload(tmp, to: part, offset: 0) { n in progress(half / 2 + n / 2); return control.checkpoint() }
            if control.isCancelled { throw TransferEngine.Cancelled() }
        }
    }

    private static func localCopy(_ src: URL, _ dst: URL, offset: Int64, control: TransferControl, progress: (Int64) -> Void) throws {
        // Same APFS volume, from the start: a clone, instant and space-free.
        if offset == 0, FileOps.sameVolume(src, dst.deletingLastPathComponent()), clonefile(src.path, dst.path, 0) == 0 {
            progress((try? node(src))?.size ?? 0)
            return
        }
        let inFD = open(src.path, O_RDONLY)
        guard inFD >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(inFD) }
        let flags = offset > 0 ? (O_WRONLY | O_APPEND) : (O_WRONLY | O_CREAT | O_TRUNC)
        let outFD = open(dst.path, flags, 0o644)
        guard outFD >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(outFD) }
        if offset > 0, lseek(inFD, off_t(offset), SEEK_SET) < 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let size = 1 << 20
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buf.deallocate() }
        var written = offset
        while true {
            guard control.checkpoint() else { throw TransferEngine.Cancelled() }
            let n = read(inFD, buf, size)
            if n < 0 { if errno == EINTR { continue }; throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            if n == 0 { break }
            var off = 0
            while off < n {
                let w = write(outFD, buf + off, n - off)
                if w < 0 { if errno == EINTR { continue }; throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                off += w
            }
            written += Int64(n)
            progress(written)
        }
    }

    /// Dates, permissions, extended attributes (tags…) and ACLs, local to local only.
    public static func copyMetadata(_ src: URL, to dst: URL) {
        guard src.isFileURL, dst.isFileURL else { return }
        copyfile(src.path, dst.path, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_ACL | COPYFILE_NOFOLLOW_SRC))
    }

    /// "name 2.ext", "name 3.ext"… beside `url`.
    public static func uniqueName(for url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let isDir = (try? node(url))?.isDirectory ?? false
        let name = NameRules.unique(url.lastPathComponent, hasExtension: !isDir && !url.pathExtension.isEmpty) { n in
            (try? node(dir.appendingPathComponent(n))) != nil
        }
        return dir.appendingPathComponent(name)
    }
}
