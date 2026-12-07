import Foundation

public struct SidebarEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// A folder path, or a remote URL string (sftp://…) for remote folders.
    public var path: String
    /// Set when the entry opens a saved workspace instead of a folder.
    public var workspace: UUID?
    public init(id: UUID = UUID(), path: String, workspace: UUID? = nil) { self.id = id; self.path = path; self.workspace = workspace }
    public var url: URL { path.contains("://") ? (URL(string: path) ?? URL(fileURLWithPath: path)) : URL(fileURLWithPath: path) }
    public var isRemote: Bool { path.contains("://") }
}

public struct SidebarCategory: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var entries: [SidebarEntry]
    public init(id: UUID = UUID(), name: String, entries: [SidebarEntry] = []) { self.id = id; self.name = name; self.entries = entries }
}

/// Orbit's own sidebar sections, below the user's categories.
public enum BuiltinSection: String, Codable, CaseIterable, Sendable {
    case photos, cloud, remote, network, volumes, tools
    public var title: String {
        switch self {
        case .photos: "Photos"
        case .tools: "Tools"
        case .cloud: "Cloud"
        case .remote: "Remote"
        case .network: "Network"
        case .volumes: "Volumes"
        }
    }
}

/// The sidebar's categories and section order, shared by every window.
public struct SidebarConfig: Codable, Equatable, Sendable {
    public var categories: [SidebarCategory]
    public var sectionOrder: [BuiltinSection]

    public init(categories: [SidebarCategory], sectionOrder: [BuiltinSection] = BuiltinSection.allCases) {
        self.categories = categories; self.sectionOrder = sectionOrder
    }

    enum CodingKeys: String, CodingKey { case categories, sectionOrder }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        categories = try c.decode([SidebarCategory].self, forKey: .categories)
        // Sections Orbit no longer has (Tags) are dropped without losing the order of the rest.
        var order = (try? c.decode([Lossy<BuiltinSection>].self, forKey: .sectionOrder))?.compactMap(\.value) ?? BuiltinSection.allCases
        // Sections added in later versions: Photos goes first (cards appear there), the rest at the end.
        for s in BuiltinSection.allCases where !order.contains(s) { if s == .photos { order.insert(s, at: 0) } else { order.append(s) } }
        sectionOrder = order
    }

    public static func defaults(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> SidebarConfig {
        let paths = [home.path, "/Applications", home.appendingPathComponent("Desktop").path,
                     home.appendingPathComponent("Documents").path, home.appendingPathComponent("Downloads").path,
                     home.appendingPathComponent("Pictures/Screenshots").path, home.appendingPathComponent(".Trash").path]
        return SidebarConfig(categories: [SidebarCategory(name: "Favorites", entries: paths.map { SidebarEntry(path: $0) })])
    }

    public enum EditError: Error, Equatable { case emptyName, duplicateName }

    public func categoryNameProblem(_ name: String, excluding id: UUID? = nil) -> EditError? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return .emptyName }
        if categories.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(n) == .orderedSame }) { return .duplicateName }
        return nil
    }

    @discardableResult
    public mutating func addCategory(_ name: String) throws -> UUID {
        if let p = categoryNameProblem(name) { throw p }
        let c = SidebarCategory(name: name.trimmingCharacters(in: .whitespaces))
        categories.append(c)
        return c.id
    }

    public mutating func renameCategory(_ id: UUID, to name: String) throws {
        if let p = categoryNameProblem(name, excluding: id) { throw p }
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[i].name = name.trimmingCharacters(in: .whitespaces)
    }

    public mutating func removeCategory(_ id: UUID) { categories.removeAll { $0.id == id } }

    public mutating func moveCategory(_ id: UUID, by delta: Int) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        let j = min(max(0, i + delta), categories.count - 1)
        guard i != j else { return }
        categories.insert(categories.remove(at: i), at: j)
    }

    public mutating func moveCategory(_ id: UUID, to index: Int) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        let c = categories.remove(at: i)
        categories.insert(c, at: min(max(0, index > i ? index - 1 : index), categories.count))
    }

    /// Adds folders at `index` (nil = end). A folder already in the category moves there instead of appearing twice.
    public mutating func addEntries(_ paths: [String], to category: UUID, at index: Int?) {
        guard let ci = categories.firstIndex(where: { $0.id == category }) else { return }
        var at = index ?? categories[ci].entries.count
        for p in paths {
            if let existing = categories[ci].entries.firstIndex(where: { $0.path == p }) {
                let e = categories[ci].entries.remove(at: existing)
                if existing < at { at -= 1 }
                categories[ci].entries.insert(e, at: min(at, categories[ci].entries.count))
            } else {
                categories[ci].entries.insert(SidebarEntry(path: p), at: min(at, categories[ci].entries.count))
            }
            at += 1
        }
    }

    public mutating func removeEntry(_ id: UUID) {
        for i in categories.indices { categories[i].entries.removeAll { $0.id == id } }
    }

    /// Reorders within a category; dragging into another category copies the entry (the original stays).
    public mutating func moveEntry(_ id: UUID, toCategory target: UUID, at index: Int) {
        guard let (ci, ei) = locate(id), let ti = categories.firstIndex(where: { $0.id == target }) else { return }
        let e = categories[ci].entries[ei]
        if ci == ti {
            categories[ci].entries.remove(at: ei)
            let at = index > ei ? index - 1 : index
            categories[ci].entries.insert(e, at: min(max(0, at), categories[ci].entries.count))
        } else {
            addEntries([e.path], to: target, at: index)
        }
    }

    public mutating func moveSection(_ s: BuiltinSection, to index: Int) {
        guard let i = sectionOrder.firstIndex(of: s) else { return }
        sectionOrder.remove(at: i)
        sectionOrder.insert(s, at: min(max(0, index > i ? index - 1 : index), sectionOrder.count))
    }

    func locate(_ id: UUID) -> (Int, Int)? {
        for (ci, c) in categories.enumerated() { if let ei = c.entries.firstIndex(where: { $0.id == id }) { return (ci, ei) } }
        return nil
    }
}
