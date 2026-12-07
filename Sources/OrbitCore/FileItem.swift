import Foundation
import UniformTypeIdentifiers

/// One entry in a folder listing, read once when the folder is listed.
public struct FileItem: Hashable, @unchecked Sendable {
    public let url: URL
    public let name: String
    /// A directory of any kind, packages included.
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymlink: Bool
    /// The symlink points at a folder (so opening it navigates).
    public let isSymlinkToFolder: Bool
    public let isHidden: Bool
    /// Logical size for files; nil for folders and packages (their size is only worked out on request).
    public let size: Int64?
    public let modified: Date?
    public let created: Date?
    public let accessed: Date?
    public let added: Date?
    public let kind: String
    public let ownerName: String?
    public let groupName: String?
    /// POSIX permission bits (mode & 0o7777).
    public let permissions: Int?
    /// Finder tags, in the order the file lists them.
    /// iCloud / File Provider state; nil for ordinary local files.
    public var cloud: CloudStatus?
    /// Bytes the file takes on disk (less than its size when it's online-only or compressed).
    public var allocatedSize: Int64?
    /// Lives on a server (sftp://, ftp://, dav://…) rather than this Mac.
    public var isRemote: Bool { !url.isFileURL }

    /// A folder you can open in a pane: a directory that isn't a package, or a link to one.
    public var isFolder: Bool { (isDirectory && !isPackage) || isSymlinkToFolder }
    public var pathExtension: String { url.pathExtension }

    public static func == (a: FileItem, b: FileItem) -> Bool { a.url == b.url }
    public func hash(into h: inout Hasher) { h.combine(url) }

    public init(url: URL, name: String, isDirectory: Bool, isPackage: Bool, isSymlink: Bool, isSymlinkToFolder: Bool,
                isHidden: Bool, size: Int64?, modified: Date?, created: Date?, accessed: Date?, added: Date?,
                kind: String, ownerName: String?, groupName: String?, permissions: Int?) {
        self.url = url; self.name = name; self.isDirectory = isDirectory; self.isPackage = isPackage
        self.isSymlink = isSymlink; self.isSymlinkToFolder = isSymlinkToFolder; self.isHidden = isHidden
        self.size = size; self.modified = modified; self.created = created; self.accessed = accessed; self.added = added
        self.kind = kind; self.ownerName = ownerName; self.groupName = groupName; self.permissions = permissions
    }
}

/// Which hidden things a listing includes.
public struct ListingOptions: Equatable, Sendable {
    public var showHidden: Bool
    /// .DS_Store files (only while hidden files show).
    public var showDSStore: Bool
    /// ._ AppleDouble files macOS writes on non-Mac drives (only while hidden files show).
    public var showAppleDouble: Bool
    /// Other macOS bookkeeping: .fseventsd, .Spotlight-V100, .Trashes, Icon\r … (only while hidden files show).
    public var showSystemFiles: Bool

    public init(showHidden: Bool = false, showDSStore: Bool = false, showAppleDouble: Bool = false, showSystemFiles: Bool = false) {
        self.showHidden = showHidden; self.showDSStore = showDSStore
        self.showAppleDouble = showAppleDouble; self.showSystemFiles = showSystemFiles
    }

    public static let bookkeepingNames: Set<String> = [
        ".localized", ".fseventsd", ".Spotlight-V100", ".Trashes", ".DocumentRevisions-V100", ".TemporaryItems",
        ".VolumeIcon.icns", ".com.apple.timemachine.donotpresent", ".file", ".vol", ".HFS+ Private Directory Data\r",
        ".PKInstallSandboxManager", ".PKInstallSandboxManager-SystemSoftware", "Icon\r", ".apdisk",
    ]

    /// Whether a name passes, given whether the file system marks it hidden.
    public func includes(name: String, isHidden: Bool) -> Bool {
        if name == ".DS_Store" { return showHidden && showDSStore }
        if name.hasPrefix("._") { return showHidden && showAppleDouble }
        if Self.bookkeepingNames.contains(name) { return showHidden && showSystemFiles }
        if isHidden || name.hasPrefix(".") { return showHidden }
        return true
    }
}

public enum DirectoryLoader {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .contentAccessDateKey, .addedToDirectoryDateKey,
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadingKey, .ubiquitousItemIsUploadedKey,
        .ubiquitousItemIsDownloadingKey, .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemUploadingErrorKey,
        .ubiquitousItemDownloadingErrorKey, .totalFileAllocatedSizeKey,
    ]

    /// Lists a folder's direct children. Throws when the folder can't be read.
    public static func list(_ dir: URL, options: ListingOptions) throws -> [FileItem] {
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [])
        var out: [FileItem] = []
        out.reserveCapacity(urls.count)
        for u in urls {
            let name = u.lastPathComponent
            let v = try? u.resourceValues(forKeys: Set(keys))
            let hidden = v?.isHidden ?? name.hasPrefix(".")
            if !options.includes(name: name, isHidden: hidden) { continue }
            // Keep the folder's own spelling of the path: the system may hand back /private/var/…
            // for a folder opened as /var/…, and paths are compared all over the app.
            out.append(make(dir.appendingPathComponent(name, isDirectory: v?.isDirectory ?? false), values: v))
        }
        return out
    }

    /// Reads one item (after creating or renaming it, for example).
    public static func item(at url: URL) -> FileItem? {
        guard (try? url.checkResourceIsReachable()) == true || isSymlink(url) else { return nil }
        let v = try? url.resourceValues(forKeys: Set(keys))
        return make(url, values: v)
    }

    static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    static func make(_ u: URL, values v: URLResourceValues?) -> FileItem {
        let name = u.lastPathComponent
        let isSymlink = v?.isSymbolicLink ?? false
        let isDir = v?.isDirectory ?? false
        let isPackage = v?.isPackage ?? false
        var linkToFolder = false
        if isSymlink {
            var isD: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.resolvingSymlinksInPath().path, isDirectory: &isD), isD.boolValue {
                linkToFolder = !NSWorkspace_isPackage(u.resolvingSymlinksInPath())
            }
        }
        var st = stat()
        let haveStat = lstat(u.path, &st) == 0
        let kind = KindNames.kind(name: name, isDirectory: isDir, isPackage: isPackage,
                                  isSymlink: isSymlink, isSymlinkToFolder: linkToFolder)
        var item = FileItem(
            url: u, name: name, isDirectory: isDir, isPackage: isPackage, isSymlink: isSymlink,
            isSymlinkToFolder: linkToFolder, isHidden: v?.isHidden ?? name.hasPrefix("."),
            size: (isDir || linkToFolder) ? nil : (v?.fileSize).map(Int64.init),
            modified: v?.contentModificationDate, created: v?.creationDate,
            accessed: v?.contentAccessDate, added: v?.addedToDirectoryDate,
            kind: kind,
            ownerName: haveStat ? UserNames.user(st.st_uid) : nil,
            groupName: haveStat ? UserNames.group(st.st_gid) : nil,
            permissions: haveStat ? Int(st.st_mode & 0o7777) : nil)
        item.cloud = CloudStatus(values: v)
        item.allocatedSize = (v?.totalFileAllocatedSize).map(Int64.init)
        return item
    }

    /// Packages are bundles shown as single items (apps, .photoslibrary …).
    static func NSWorkspace_isPackage(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }
}

/// Kind names, cached by extension: asking Launch Services per file is slow on big folders.
public enum KindNames {
    nonisolated(unsafe) private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    public static func kind(name: String, isDirectory: Bool, isPackage: Bool, isSymlink: Bool, isSymlinkToFolder: Bool) -> String {
        if isSymlink { return "Alias" }
        let ext = (name as NSString).pathExtension.lowercased()
        if isDirectory && !isPackage { return "Folder" }
        if isPackage && ext == "app" { return "Application" }
        lock.lock(); defer { lock.unlock() }
        let key = (isPackage ? "pkg:" : "") + ext
        if let k = cache[key] { return k }
        let k: String
        if ext.isEmpty {
            k = isPackage ? "Package" : "Document"
        } else if let t = UTType(filenameExtension: ext), let d = t.localizedDescription, !t.isDynamic {
            k = d.prefix(1).uppercased() + d.dropFirst()
        } else {
            k = isPackage ? "Package" : "\(ext.uppercased()) File"
        }
        cache[key] = k
        return k
    }
}

/// uid/gid → names, cached.
public enum UserNames {
    nonisolated(unsafe) private static var users: [uid_t: String] = [:]
    nonisolated(unsafe) private static var groups: [gid_t: String] = [:]
    private static let lock = NSLock()

    public static func user(_ id: uid_t) -> String {
        lock.lock(); defer { lock.unlock() }
        if let n = users[id] { return n }
        let n = getpwuid(id).flatMap { String(cString: $0.pointee.pw_name) } ?? String(id)
        users[id] = n
        return n
    }

    public static func group(_ id: gid_t) -> String {
        lock.lock(); defer { lock.unlock() }
        if let n = groups[id] { return n }
        let n = getgrgid(id).flatMap { String(cString: $0.pointee.gr_name) } ?? String(id)
        groups[id] = n
        return n
    }
}
