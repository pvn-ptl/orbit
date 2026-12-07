import Foundation

public enum FileOpError: LocalizedError, Equatable {
    case exists(String)
    case invalidName(String)
    case intoItself(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .exists(let n): "An item named “\(n)” already exists in this location."
        case .invalidName(let why): why
        case .intoItself(let n): "“\(n)” can't be put inside itself."
        case .notFound(let n): "“\(n)” couldn't be found."
        }
    }
}

public enum FileOps {
    static var fm: FileManager { .default }

    public static func createFile(named name: String, in dir: URL) throws -> URL {
        if let p = NameRules.problem(with: name) { throw FileOpError.invalidName(p) }
        let u = dir.appendingPathComponent(name)
        if NameRules.existsIn(dir)(name) { throw FileOpError.exists(name) }
        guard fm.createFile(atPath: u.path, contents: Data()) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: u.path])
        }
        return u
    }

    public static func createFolder(named name: String, in dir: URL) throws -> URL {
        if let p = NameRules.problem(with: name) { throw FileOpError.invalidName(p) }
        let u = dir.appendingPathComponent(name, isDirectory: true)
        if NameRules.existsIn(dir)(name) { throw FileOpError.exists(name) }
        try fm.createDirectory(at: u, withIntermediateDirectories: false)
        return u
    }

    /// Makes a folder and moves the items into it.
    public static func newFolder(named name: String, in dir: URL, containing items: [URL]) throws -> URL {
        let folder = try createFolder(named: name, in: dir)
        for item in items {
            try fm.moveItem(at: item, to: folder.appendingPathComponent(item.lastPathComponent))
        }
        return folder
    }

    /// Renames in place. The same name is a no-op; a change of capitals alone works on case-insensitive volumes.
    @discardableResult
    public static func rename(_ url: URL, to newName: String) throws -> URL {
        if let p = NameRules.problem(with: newName) { throw FileOpError.invalidName(p) }
        if newName == url.lastPathComponent { return url }
        let dir = url.deletingLastPathComponent()
        let dest = dir.appendingPathComponent(newName)
        var a = stat(), b = stat()
        if lstat(dest.path, &b) == 0 {
            // Only the same file under other capitals may be "replaced".
            guard lstat(url.path, &a) == 0, a.st_ino == b.st_ino, a.st_dev == b.st_dev else { throw FileOpError.exists(newName) }
        }
        guard Foundation.rename(url.path, dest.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        return dest
    }

    /// Copies beside the original as "name 2.ext". Never asks.
    public static func duplicate(_ url: URL) throws -> URL {
        let dir = url.deletingLastPathComponent()
        let name = NameRules.nextNumbered(url.lastPathComponent, hasExtension: hasExtension(url), exists: NameRules.existsIn(dir))
        let dest = dir.appendingPathComponent(name)
        try fm.copyItem(at: url, to: dest)
        return dest
    }

    /// A symbolic link beside the original, "name alias".
    public static func createSymlink(to url: URL) throws -> URL {
        let dir = url.deletingLastPathComponent()
        let dest = dir.appendingPathComponent(NameRules.aliasName(url.lastPathComponent, exists: NameRules.existsIn(dir)))
        try fm.createSymbolicLink(at: dest, withDestinationURL: url)
        return dest
    }

    /// Moves items to the Trash, each on its own: one that can't go doesn't stop the rest. Returns where each one went
    /// (for undo), and what couldn't go.
    public static func trash(_ urls: [URL]) -> (moved: [(original: URL, trashed: URL?)], failed: [(url: URL, error: Error)]) {
        var moved: [(URL, URL?)] = [], failed: [(URL, Error)] = []
        for u in urls {
            var res: NSURL?
            do { try fm.trashItem(at: u, resultingItemURL: &res); moved.append((u, res as URL?)) } catch { failed.append((u, error)) }
        }
        return (moved, failed)
    }

    public static func deletePermanently(_ urls: [URL]) throws {
        for u in urls { try fm.removeItem(at: u) }
    }

    /// Files and packages have extensions; plain folders don't ("v1.2" is a name).
    public static func hasExtension(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return !(v?.isDirectory ?? false) || (v?.isPackage ?? false)
    }

    public static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func vid(_ u: URL) -> NSObject? {
            var cur = u
            // The destination may not exist yet: walk up until something does.
            while !fm.fileExists(atPath: cur.path), cur.path != "/" { cur.deleteLastPathComponent() }
            return (try? cur.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
        }
        guard let x = vid(a), let y = vid(b) else { return false }
        return x.isEqual(y)
    }

    /// Whether `inner` is `outer` or inside it.
    public static func isSameOrInside(_ inner: URL, _ outer: URL) -> Bool {
        let i = inner.standardizedFileURL.resolvingSymlinksInPath().path
        let o = outer.standardizedFileURL.resolvingSymlinksInPath().path
        return i == o || i.hasPrefix(o.hasSuffix("/") ? o : o + "/")
    }
}

public enum TransferOp: String, Codable, Sendable { case copy, move }
/// The internal cut flag: a cut puts files on the system clipboard like a copy, and remembers the
/// clipboard's change count. Pasting moves only while the clipboard still holds that cut.
public struct CutState: Equatable, Sendable {
    public var changeCount: Int
    public var urls: [URL]
    public init(changeCount: Int, urls: [URL]) { self.changeCount = changeCount; self.urls = urls }

    public static func pasteOp(cut: CutState?, clipboardChangeCount: Int, forceMove: Bool) -> TransferOp {
        if forceMove { return .move }
        if let cut, cut.changeCount == clipboardChangeCount { return .move }
        return .copy
    }
}
