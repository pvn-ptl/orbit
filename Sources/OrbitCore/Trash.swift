import Foundation

/// The Trash: yours (~/.Trash) and each mounted drive's (/Volumes/<name>/.Trashes/<uid>). Emptying it erases what's
/// inside, the way Finder's Empty Trash does.
public enum TrashCan {
    /// For the self-test: folders to treat as the Trash instead of the real ones.
    nonisolated(unsafe) public static var testFolders: [URL]?

    /// Whether a folder is one of the Trash folders themselves.
    public static func isTrash(_ path: String, home: String = NSHomeDirectory(), uid: UInt32 = getuid()) -> Bool {
        let p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        if let t = testFolders { return t.contains { $0.standardizedFileURL.path == p } }
        if p == home + "/.Trash" { return true }
        let c = p.split(separator: "/", omittingEmptySubsequences: true)
        return c.count == 4 && c[0] == "Volumes" && c[2] == ".Trashes" && c[3] == "\(uid)"
    }

    /// Whether a path is inside the Trash (not the Trash folder itself).
    public static func contains(_ path: String, home: String = NSHomeDirectory(), uid: UInt32 = getuid()) -> Bool {
        var p = (path as NSString).deletingLastPathComponent
        while p.count > 1 {
            if isTrash(p, home: home, uid: uid) { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Your Trash and the Trash on each mounted drive that has one.
    public static func folders(home: String = NSHomeDirectory(), uid: UInt32 = getuid(), volumes: [URL]? = nil) -> [URL] {
        if let t = testFolders { return t }
        let fm = FileManager.default
        var out = [URL(fileURLWithPath: home + "/.Trash", isDirectory: true)]
        let vols = volumes ?? fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        for v in vols where v.path.hasPrefix("/Volumes/") {
            let t = v.appendingPathComponent(".Trashes/\(uid)", isDirectory: true)
            if fm.fileExists(atPath: t.path) { out.append(t) }
        }
        return out
    }

    /// What's in the Trash: the top-level items, without Finder's own bookkeeping files.
    public static func items(in folders: [URL]) throws -> [URL] {
        var out: [URL] = []
        for (i, f) in folders.enumerated() {
            do {
                let names = try FileManager.default.contentsOfDirectory(atPath: f.path)
                out += names.filter { $0 != ".DS_Store" && $0 != ".localized" }.sorted().map { f.appendingPathComponent($0) }
            } catch {
                // Your own Trash must be readable; a drive's may not be.
                if i == 0 { throw error }
            }
        }
        return out
    }

    /// Space the items take on disk.
    public static func bytes(_ urls: [URL], stop: () -> Bool = { false }) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        var total: Int64 = 0
        func add(_ u: URL) {
            let v = try? u.resourceValues(forKeys: Set(keys))
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        for u in urls {
            if stop() { break }
            add(u)
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard v?.isDirectory == true, v?.isSymbolicLink != true,
                  let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { continue }
            for case let f as URL in e {
                add(f)
                if stop() { break }
            }
        }
        return total
    }

    /// Erases the items. A locked item, or a folder you can't write to, is unlocked and tried again (Finder asks about
    /// locked items; emptying the Trash is already the question). Returns what couldn't be erased, with the reason.
    public static func erase(_ urls: [URL], progress: (Int) -> Void = { _ in }) -> [(URL, String)] {
        let fm = FileManager.default
        var failed: [(URL, String)] = []
        for (i, u) in urls.enumerated() {
            do {
                try fm.removeItem(at: u)
            } catch {
                unlock(u)
                do { try fm.removeItem(at: u) } catch { failed.append((u, error.localizedDescription)) }
            }
            progress(i + 1)
        }
        return failed
    }

    /// AppleScript that erases what's left as an administrator: macOS asks for the password. Only paths inside the Trash
    /// get in (it runs as root); a name with a line break is left out rather than escaped. Nil when nothing qualifies.
    public static func adminEraseScript(_ urls: [URL], home: String = NSHomeDirectory(), uid: UInt32 = getuid()) -> String? {
        let paths = urls.map(\.standardizedFileURL.path).filter { contains($0, home: home, uid: uid) && !$0.contains("\n") && !$0.contains("\r") }
        guard !paths.isEmpty else { return nil }
        let list = paths.map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }.joined(separator: ", ")
        return """
        set q to ""
        repeat with p in {\(list)}
            set q to q & " " & quoted form of (p as text)
        end repeat
        do shell script "/usr/bin/chflags -R nouchg,noschg" & q & " 2>/dev/null; /bin/chmod -RN" & q & " 2>/dev/null; /bin/rm -rf --" & q with administrator privileges
        """
    }

    /// Clears the locked flag and makes folders writable, so what's inside can go.
    static func unlock(_ u: URL) {
        let fm = FileManager.default
        func fix(_ f: URL) {
            // An access list can deny deleting even to the owner.
            if let none = acl_init(0) { _ = acl_set_link_np(f.path, ACL_TYPE_EXTENDED, none); acl_free(UnsafeMutableRawPointer(none)) }
            var v = URLResourceValues()
            v.isUserImmutable = false
            var copy = f
            try? copy.setResourceValues(v)
            if let attrs = try? fm.attributesOfItem(atPath: f.path), attrs[.type] as? FileAttributeType == .typeDirectory,
               let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue, mode & 0o700 != 0o700 {
                try? fm.setAttributes([.posixPermissions: mode | 0o700], ofItemAtPath: f.path)
            }
        }
        fix(u)
        guard let e = fm.enumerator(at: u, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) else { return }
        for case let f as URL in e { fix(f) }
    }
}
