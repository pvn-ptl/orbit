import AppKit
import CoreServices
import OrbitCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

// MARK: - Icons

/// File icons, cached: by path for apps, packages, links and the special folders macOS draws
/// its own icons for; by type for everything else.
enum Icons {
    private static let cache = NSCache<NSString, NSImage>()
    private static let specialFolders: Set<String> = {
        let home = NSHomeDirectory()
        var s: Set<String> = ["/", "/Applications", "/System", "/Library", "/Users", "/Volumes", home]
        for n in ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications", "Sites", ".Trash"] {
            s.insert(home + "/" + n)
        }
        return s
    }()

    static func icon(for item: FileItem) -> NSImage {
        let byPath = item.isPackage || item.isSymlink || specialFolders.contains(item.url.path)
            || item.url.path.hasPrefix("/Volumes/") && item.url.pathComponents.count == 3
        let key: String
        if byPath { key = "p:" + item.url.path }
        else if item.isFolder { key = "folder" }
        else { key = "t:" + item.url.pathExtension.lowercased() }
        if let i = cache.object(forKey: key as NSString) { return i }
        let img: NSImage
        if byPath { img = NSWorkspace.shared.icon(forFile: item.url.path); refreshLater(key, item.url.path) }
        else if item.isFolder { img = NSWorkspace.shared.icon(for: .folder) }
        else {
            let ext = item.url.pathExtension
            img = NSWorkspace.shared.icon(for: ext.isEmpty ? .data : (UTType(filenameExtension: ext) ?? .data))
        }
        cache.setObject(img, forKey: key as NSString)
        return img
    }

    /// The icon Orbit shows for an item: its own icon set, or macOS's.
    static func display(for item: FileItem, size: CGFloat) -> NSImage {
        if Settings.shared.iconStyle == .orbit {
            if let img = OrbitIcons.icon(for: item, size: size) { return img }
        }
        return item.url.isFileURL ? icon(for: item) : NSWorkspace.shared.icon(for: item.isFolder ? .folder : (UTType(filenameExtension: item.url.pathExtension) ?? .data))
    }

    /// Icons for an item whose name is still being typed.
    static func placeholder(folder: Bool, size: CGFloat) -> NSImage {
        if Settings.shared.iconStyle == .orbit {
            return folder ? OrbitIcons.folder(glyph: nil, tier: OrbitIcons.Tier(size)) : OrbitIcons.file(.generic, tier: OrbitIcons.Tier(size))
        }
        return NSWorkspace.shared.icon(for: folder ? .folder : .plainText)
    }

    static func icon(forPath path: String) -> NSImage {
        let key = "p:" + path
        if let i = cache.object(forKey: key as NSString) { return i }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(img, forKey: key as NSString)
        refreshLater(key, path)
        return img
    }

    /// Icons for cloud folders and the like can arrive as a "loading" placeholder, so ask once more
    /// a moment later and let the views redraw.
    private static var refreshed = Set<String>()
    private static var postScheduled = false
    private static func refreshLater(_ key: String, _ path: String) {
        guard refreshed.insert(key).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            cache.setObject(NSWorkspace.shared.icon(forFile: path), forKey: key as NSString)
            guard !postScheduled else { return }
            postScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                postScheduled = false
                NotificationCenter.default.post(name: .orbitIconsRefreshed, object: nil)
            }
        }
    }

    /// Whether a grid thumbnail is worth asking Quick Look for.
    static func wantsThumbnail(_ item: FileItem) -> Bool {
        guard !item.isFolder, !item.isPackage, let t = UTType(filenameExtension: item.url.pathExtension) else { return false }
        return t.conforms(to: .image) || t.conforms(to: .movie) || t.conforms(to: .pdf) || t.conforms(to: .audiovisualContent)
    }
}

enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    static func load(_ item: FileItem, size: CGFloat, scale: CGFloat, completion: @escaping (NSImage) -> Void) {
        let key = "\(item.url.path)|\(Int(size))|\(item.modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let i = cache.object(forKey: key) { completion(i); return }
        let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: size, height: size), scale: scale,
                                               representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let rep else { return }
            let img = rep.nsImage
            cache.setObject(img, forKey: key)
            DispatchQueue.main.async { completion(img) }
        }
    }
}

// MARK: - Watching folders

/// Tells its owner when anything changes under the folders it watches (FSEvents, so it's recursive).
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([String]) -> Void
    private(set) var paths: [String] = []

    init(onChange: @escaping ([String]) -> Void) { self.onChange = onChange }
    deinit { stop() }

    func watch(_ newPaths: [String]) {
        guard newPaths != paths else { return }
        stop()
        paths = newPaths
        guard !newPaths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let me = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            me.onChange(Array(arr.prefix(count)))
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, newPaths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        stream = nil
        paths = []
    }
}

// MARK: - Volumes

struct VolumeInfo: Equatable {
    let url: URL
    let name: String
    let isRoot: Bool
    let total: Int64?
    let available: Int64?
    let ejectable: Bool
}

enum Volumes {
    static let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsBrowsableKey, .volumeIsRootFileSystemKey,
                                         .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeAvailableCapacityKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]

    /// The startup disk first, then the other drives by name.
    static func list() -> [VolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeInfo] = []
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.volumeIsBrowsable ?? true else { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (u.path == "/")
            out.append(VolumeInfo(url: u, name: v.volumeLocalizedName ?? u.lastPathComponent, isRoot: isRoot,
                                  total: v.volumeTotalCapacity.map(Int64.init),
                                  available: v.volumeAvailableCapacityForImportantUsage ?? v.volumeAvailableCapacity.map(Int64.init),
                                  ejectable: !isRoot && ((v.volumeIsEjectable ?? false) || (v.volumeIsRemovable ?? false) || !(v.volumeIsInternal ?? true))))
        }
        return out.sorted { a, b in a.isRoot != b.isRoot ? a.isRoot : a.name.localizedStandardCompare(b.name) == .orderedAscending }
    }

    static func openFullDiskAccess() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    static func freeSpace(at url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? v?.volumeAvailableCapacity.map(Int64.init)
    }

    static func startObserving() {
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { _ in
                NotificationCenter.default.post(name: .orbitVolumesChanged, object: nil)
            }
        }
    }
}

// MARK: - Sidebar store

/// The sidebar's categories, shared by every window and saved as sidebar.json.
final class SidebarStore {
    static let shared = SidebarStore()
    private(set) var config: SidebarConfig

    init() { config = StateStore.load(SidebarConfig.self, "sidebar.json") ?? .defaults() }

    func reload() { config = StateStore.load(SidebarConfig.self, "sidebar.json") ?? .defaults() }

    func update(_ change: (inout SidebarConfig) throws -> Void) rethrows {
        var c = config
        try change(&c)
        guard c != config else { return }
        config = c
        StateStore.save(c, "sidebar.json")
        NotificationCenter.default.post(name: .orbitSidebarChanged, object: nil)
    }
}
