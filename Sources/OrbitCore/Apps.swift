import Foundation

// What the Applications gallery knows about an app, read from its bundle: no Spotlight, no launching.

/// Which processors an app's code runs on.
public enum AppArch: String, Codable, Sendable {
    case universal, apple, intel, unknown

    public var label: String {
        switch self {
        case .universal: "Universal"
        case .apple: "Apple silicon"
        case .intel: "Intel"
        case .unknown: "Unknown"
        }
    }
}

public struct AppInfo: Codable, Sendable, Equatable {
    public var path: String
    public var name: String
    public var bundleID: String?
    public var version: String?
    /// A display name such as "Developer Tools"; "Other" when the app doesn't say.
    public var category: String
    public var arch: AppArch
    /// Bought from the Mac App Store (it carries a receipt).
    public var appStore: Bool
    /// An iPhone or iPad app running on this Mac.
    public var isIOS: Bool
    /// The folder it sits in, when that's below the gallery's folder ("Utilities").
    public var group: String?

    public var url: URL { URL(fileURLWithPath: path) }
}

public enum AppCatalog {
    /// Folders that hold apps; the gallery shows these. Others qualify by being mostly apps.
    public static func isAppFolder(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let p = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                home + "/Applications"].contains(p)
    }

    /// A folder that's mostly apps (four or more, and at least half of what's there).
    public static func looksLikeAppFolder(_ names: [String]) -> Bool {
        let visible = names.filter { !$0.hasPrefix(".") }
        let apps = visible.filter { $0.lowercased().hasSuffix(".app") }.count
        return apps >= 4 && apps * 2 >= visible.count
    }

    /// The apps in a folder, and in its plain subfolders one level down (Utilities, an app's own folder).
    public static func apps(in folder: URL) -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let top = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        // Paths spelled the way the folder was (/var, not /private/var), so they match what a pane lists.
        var out: [URL] = []
        for u in top {
            let here = folder.appendingPathComponent(u.lastPathComponent)
            if u.pathExtension.lowercased() == "app" { out.append(here); continue }
            let v = try? u.resourceValues(forKeys: Set(keys))
            guard v?.isDirectory == true, v?.isPackage != true else { continue }
            let inner = (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            out += inner.filter { $0.pathExtension.lowercased() == "app" }.map { here.appendingPathComponent($0.lastPathComponent) }
        }
        return out
    }

    /// Everything the gallery shows about one app. Nil when it isn't an app bundle.
    public static func info(at url: URL, in folder: URL? = nil) -> AppInfo? {
        let fm = FileManager.default
        var plistURL = url.appendingPathComponent("Contents/Info.plist")
        var exeDir = url.appendingPathComponent("Contents/MacOS")
        var isIOS = false
        if !fm.fileExists(atPath: plistURL.path) {
            // An iPhone or iPad app: the real bundle is wrapped inside.
            let wrapper = url.appendingPathComponent("Wrapper")
            guard let inner = (try? fm.contentsOfDirectory(at: wrapper, includingPropertiesForKeys: nil))?.first(where: { $0.pathExtension == "app" }) else { return nil }
            plistURL = inner.appendingPathComponent("Info.plist")
            exeDir = inner
            isIOS = true
        }
        let plist = (try? Data(contentsOf: plistURL)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        guard !plist.isEmpty || isIOS else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        let version = (plist["CFBundleShortVersionString"] as? String) ?? (plist["CFBundleVersion"] as? String)
        var arch = AppArch.unknown
        if let exe = plist["CFBundleExecutable"] as? String { arch = Self.arch(of: exeDir.appendingPathComponent(exe)) }
        if isIOS, arch == .unknown { arch = .apple }
        let receipt = url.appendingPathComponent("Contents/_MASReceipt/receipt").path
        let parent = url.deletingLastPathComponent().standardizedFileURL
        let group = folder.map { parent.path != $0.standardizedFileURL.path ? parent.lastPathComponent : nil } ?? nil
        return AppInfo(path: url.path, name: name, bundleID: plist["CFBundleIdentifier"] as? String, version: version,
                       category: categoryName(plist["LSApplicationCategoryType"] as? String), arch: arch,
                       appStore: isIOS || fm.fileExists(atPath: receipt), isIOS: isIOS, group: group)
    }

    /// Reads a Mach-O header: a fat file lists each processor; a thin one names its own.
    public static func arch(of executable: URL) -> AppArch {
        guard let h = FileHandle(forReadingAtPath: executable.path) else { return .unknown }
        defer { try? h.close() }
        let d = (try? h.read(upToCount: 4096)) ?? Data()
        return arch(header: d)
    }

    public static func arch(header d: Data) -> AppArch {
        guard d.count >= 8 else { return .unknown }
        let b = [UInt8](d)
        func be(_ o: Int) -> UInt32 { o + 4 <= b.count ? UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3]) : 0 }
        func le(_ o: Int) -> UInt32 { o + 4 <= b.count ? UInt32(b[o + 3]) << 24 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 1]) << 8 | UInt32(b[o]) : 0 }
        let arm: UInt32 = 0x0100_000C, x64: UInt32 = 0x0100_0007, x86: UInt32 = 7
        var cpus: [UInt32] = []
        switch be(0) {
        case 0xCAFE_BABE, 0xCAFE_BABF:
            let n = Int(be(4)), size = be(0) == 0xCAFE_BABF ? 32 : 20
            guard n > 0, n < 20 else { return .unknown }   // Java class files share the magic
            cpus = (0..<n).map { be(8 + $0 * size) }
        default:
            let m = le(0)
            guard m == 0xFEED_FACF || m == 0xFEED_FACE else { return .unknown }
            cpus = [le(4)]
        }
        let hasArm = cpus.contains(arm), hasIntel = cpus.contains(x64) || cpus.contains(x86)
        switch (hasArm, hasIntel) {
        case (true, true): return .universal
        case (true, false): return .apple
        case (false, true): return .intel
        default: return .unknown
        }
    }

    /// "public.app-category.graphics-design" → "Graphics & Design".
    public static func categoryName(_ type: String?) -> String {
        guard let t = type?.lowercased(), let tail = t.components(separatedBy: "app-category.").last, !tail.isEmpty, tail != t else { return "Other" }
        if tail.hasSuffix("-games") || tail == "games" { return "Games" }
        let named: [String: String] = [
            "graphics-design": "Graphics & Design", "healthcare-fitness": "Health & Fitness", "social-networking": "Social Networking",
            "developer-tools": "Developer Tools", "photography": "Photography", "video": "Video", "music": "Music",
        ]
        if let n = named[tail] { return n }
        return tail.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// An SF Symbol for a category.
    public static func categorySymbol(_ name: String) -> String {
        switch name {
        case "Developer Tools": "hammer.fill"
        case "Graphics & Design": "paintbrush.pointed.fill"
        case "Photography": "camera.fill"
        case "Video": "film.fill"
        case "Music": "music.note"
        case "Productivity": "checkmark.circle.fill"
        case "Utilities": "wrench.and.screwdriver.fill"
        case "Social Networking": "bubble.left.and.bubble.right.fill"
        case "Business": "briefcase.fill"
        case "Education": "graduationcap.fill"
        case "Entertainment": "sparkles.tv.fill"
        case "Finance": "chart.line.uptrend.xyaxis"
        case "Games": "gamecontroller.fill"
        case "Health & Fitness": "heart.fill"
        case "Lifestyle": "leaf.fill"
        case "News": "newspaper.fill"
        case "Reference": "book.fill"
        case "Travel": "airplane"
        case "Weather": "cloud.sun.fill"
        case "Sports": "sportscourt.fill"
        default: "square.grid.2x2.fill"
        }
    }
}
