import Foundation

/// A saved window layout: its tabs, panes, folders and views.
public struct Workspace: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var window: WindowState
    public var saved: Date
    /// Earlier saved versions, newest first (Restore Previous Saved Version).
    public var history: [WindowState]

    public init(id: UUID = UUID(), name: String, window: WindowState, saved: Date = Date(), history: [WindowState] = []) {
        self.id = id; self.name = name; self.window = window; self.saved = saved; self.history = history
    }

    /// Every folder the workspace opens, for matching in the picker.
    public var folders: [String] { window.tabs.flatMap { $0.panes.map(\.path) } }

    public mutating func update(_ w: WindowState) {
        history.insert(window, at: 0)
        if history.count > 10 { history.removeLast(history.count - 10) }
        window = w
        saved = Date()
    }
}

public struct WorkspaceLibrary: Codable, Equatable, Sendable {
    public var workspaces: [Workspace] = []
    /// Deleted ones, newest first, so they can be restored.
    public var deleted: [Workspace] = []
    public init() {}

    public func uniqueName(_ base: String) -> String {
        var n = base, i = 2
        while workspaces.contains(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) { n = "\(base) \(i)"; i += 1 }
        return n
    }

    public mutating func delete(_ id: UUID) {
        guard let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        deleted.insert(workspaces.remove(at: i), at: 0)
        if deleted.count > 20 { deleted.removeLast() }
    }

    public mutating func restoreDeleted(_ id: UUID) {
        guard let i = deleted.firstIndex(where: { $0.id == id }) else { return }
        var w = deleted.remove(at: i)
        w.name = uniqueName(w.name)
        workspaces.append(w)
    }

    /// Fuzzy match on name and folders: every typed character in order. Best matches first.
    public func search(_ query: String) -> [Workspace] {
        let q = query.lowercased().filter { !$0.isWhitespace }
        guard !q.isEmpty else { return workspaces.sorted { $0.saved > $1.saved } }
        func score(_ s: String) -> Int? {
            let t = s.lowercased()
            if t.contains(q) { return 100 - min(50, t.count - q.count) + (t.hasPrefix(q) ? 50 : 0) }
            var idx = t.startIndex, gaps = 0
            for ch in q {
                guard let f = t[idx...].firstIndex(of: ch) else { return nil }
                gaps += t.distance(from: idx, to: f)
                idx = t.index(after: f)
            }
            return 50 - min(49, gaps)
        }
        return workspaces.compactMap { w -> (Workspace, Int)? in
            let best = ([score(w.name).map { $0 + 20 }] + w.folders.map { score(($0 as NSString).lastPathComponent) }).compactMap { $0 }.max()
            return best.map { (w, $0) }
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

/// Zip naming rules for Compress.
public enum ArchiveNaming {
    /// One item → "name.zip"; several from one folder → "Archive.zip" (the user can rename it);
    /// any mix → "Archive.zip". Taken names get " 2", " 3"…
    public static func name(for sources: [URL], exists: (String) -> Bool) -> String {
        let base = sources.count == 1 ? sources[0].lastPathComponent : "Archive"
        return NameRules.unique(base + ".zip", hasExtension: true, exists: exists)
    }

    /// Where the archive goes: the folder holding the items (the first one's, for a mix).
    public static func folder(for sources: [URL]) -> URL { sources[0].deletingLastPathComponent() }

    public static func allInOneFolder(_ sources: [URL]) -> Bool {
        Set(sources.map { $0.deletingLastPathComponent().standardizedFileURL.path }).count == 1
    }
}
