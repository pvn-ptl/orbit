import Foundation

/// How Orbit names new, duplicated and linked items.
public enum NameRules {
    /// Splits a name into stem and extension ("notes", "txt"). Folders, dotfiles and names whose
    /// "extension" has spaces or is long ("Report v1.2 final") have none.
    public static func split(_ name: String, hasExtension: Bool) -> (stem: String, ext: String) {
        guard hasExtension, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let ext = String(name[name.index(after: dot)...])
        guard !ext.isEmpty, ext.count <= 12, !ext.contains(" ") else { return (name, "") }
        return (String(name[..<dot]), ext)
    }

    static func join(_ stem: String, _ ext: String) -> String { ext.isEmpty ? stem : "\(stem).\(ext)" }

    /// "notes.txt", 2 → "notes 2.txt".
    public static func numbered(_ name: String, _ n: Int, hasExtension: Bool) -> String {
        let (stem, ext) = split(name, hasExtension: hasExtension)
        return join("\(stem) \(n)", ext)
    }

    /// The next free numbered name: "notes 2.txt", "notes 3.txt" …; "notes 2.txt" continues at "notes 3.txt".
    /// Only one- to three-digit suffixes count as numbers, so "Report 2024.pdf" becomes "Report 2024 2.pdf".
    public static func nextNumbered(_ name: String, hasExtension: Bool, exists: (String) -> Bool) -> String {
        var (stem, ext) = split(name, hasExtension: hasExtension)
        var n = 2
        if let r = stem.range(of: #" (\d{1,3})$"#, options: .regularExpression),
           let current = Int(stem[r].dropFirst()) {
            stem = String(stem[..<r.lowerBound])
            n = current + 1
        }
        while true {
            let candidate = join("\(stem) \(n)", ext)
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    /// `desired` if it's free, otherwise the next numbered name.
    public static func unique(_ desired: String, hasExtension: Bool, exists: (String) -> Bool) -> String {
        exists(desired) ? nextNumbered(desired, hasExtension: hasExtension, exists: exists) : desired
    }

    /// "notes.txt" → "notes.txt alias", then "notes.txt alias 2" …
    public static func aliasName(_ name: String, exists: (String) -> Bool) -> String {
        let base = "\(name) alias"
        if !exists(base) { return base }
        var n = 2
        while exists("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// The part of a name selected when renaming starts: everything before the extension.
    public static func renameSelection(_ name: String, hasExtension: Bool) -> NSRange {
        let (stem, ext) = split(name, hasExtension: hasExtension)
        return NSRange(location: 0, length: (ext.isEmpty ? name : stem).utf16.count)
    }

    /// Why a typed name can't be used, or nil if it can.
    public static func problem(with name: String) -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "A name can't be empty." }
        if name == "." || name == ".." { return "“\(name)” is reserved by the system." }
        if name.contains("/") { return "A name can't contain “/”." }
        if name.contains("\0") { return "A name can't contain a null character." }
        if name.utf8.count > 255 { return "That name is too long." }
        return nil
    }

    /// Whether names in a folder are compared ignoring case (true for default APFS/HFS+ volumes).
    public static func isCaseInsensitive(_ dir: URL) -> Bool {
        (try? dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames)
            .map { !$0 } ?? true
    }

    /// An `exists` check for a folder on disk.
    public static func existsIn(_ dir: URL) -> (String) -> Bool {
        { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) || isDanglingLink(dir.appendingPathComponent($0)) }
    }

    static func isDanglingLink(_ u: URL) -> Bool {
        var st = stat()
        return lstat(u.path, &st) == 0
    }
}
