import Foundation

public enum PathInput {
    /// Turns what someone typed into the path bar into a URL: `~` is home, a relative path is taken
    /// from the current folder, `file://` URLs work too. Returns nil for empty input.
    public static func resolve(_ text: String, relativeTo current: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if t.hasPrefix("file://"), let u = URL(string: t) { return u.standardizedFileURL }
        if t == "~" { return home.standardizedFileURL }
        if t.hasPrefix("~/") { t = home.path + "/" + t.dropFirst(2) }
        if t.hasPrefix("/") { return URL(fileURLWithPath: t).standardizedFileURL }
        return current.appendingPathComponent(t).standardizedFileURL
    }

    /// Breadcrumb parts for a folder: the startup disk reads "This Mac"; other drives start at their name.
    /// A folder's name as Finder shows it: the Trash is "Trash", not ".Trash".
    public static func title(_ name: String) -> String { name == ".Trash" ? "Trash" : name }

    public static func crumbs(for url: URL) -> [(title: String, url: URL)] {
        let comps = url.standardizedFileURL.pathComponents   // ["/", "Users", "me"]
        var out: [(String, URL)] = []
        var start = 1
        if comps.count >= 3, comps[1] == "Volumes" {
            out.append((comps[2], URL(fileURLWithPath: "/Volumes/\(comps[2])")))
            start = 3
        } else {
            out.append(("This Mac", URL(fileURLWithPath: "/")))
        }
        var path = start == 3 ? "/Volumes/\(comps[2])" : ""
        for c in comps.dropFirst(start) {
            path += "/" + c
            out.append((title(c), URL(fileURLWithPath: path)))
        }
        return out
    }

    /// Folders to offer while a path is typed: the folder's children whose names start with (then contain)
    /// the last part typed. "~/Doc" offers ~/Documents; "/Users/" lists /Users.
    public static func suggestions(_ text: String, relativeTo current: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                   showHidden: Bool = false, limit: Int = 12) -> [URL] {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains("://") || t.hasPrefix("file://") else { return [] }
        let dir: URL, prefix: String
        if t.hasSuffix("/") || t == "~" {
            guard let d = resolve(t, relativeTo: current, home: home) else { return [] }
            dir = d; prefix = ""
        } else {
            guard let full = resolve(t, relativeTo: current, home: home) else { return [] }
            dir = full.deletingLastPathComponent()
            prefix = (t as NSString).lastPathComponent.lowercased()
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var starts: [URL] = [], contains: [URL] = []
        for n in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            if !showHidden, n.hasPrefix("."), !prefix.hasPrefix(".") { continue }
            let u = dir.appendingPathComponent(n)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if u.pathExtension == "app" || u.pathExtension == "bundle" { continue }
            let l = n.lowercased()
            if prefix.isEmpty || l.hasPrefix(prefix) { starts.append(u) } else if l.contains(prefix) { contains.append(u) }
        }
        return Array((starts + contains).prefix(limit))
    }

    /// How to show a path for copying: home stays a full path (what terminals and other apps expect).
    public static func display(_ url: URL) -> String {
        url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }
}
