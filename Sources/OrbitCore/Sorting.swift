import Foundation

public enum SortKey: String, Codable, CaseIterable, Sendable {
    case name, kind, modified, created, accessed, size, dateAdded

    public var title: String {
        switch self {
        case .name: "Name"
        case .kind: "Kind"
        case .modified: "Date Modified"
        case .created: "Date Created"
        case .accessed: "Date Accessed"
        case .size: "Size"
        case .dateAdded: "Date Added"
        }
    }

    /// Dates and sizes start newest/largest first; everything else A→Z.
    public var defaultAscending: Bool { self == .name || self == .kind }
}

public struct SortOrder: Codable, Equatable, Sendable {
    public var key: SortKey
    /// For dates, ascending means oldest first; for sizes, smallest first.
    public var ascending: Bool

    public init(key: SortKey, ascending: Bool) { self.key = key; self.ascending = ascending }
    public init(key: SortKey) { self.init(key: key, ascending: key.defaultAscending) }

    public static let byName = SortOrder(key: .name)

    /// Choosing a sort: the same key reverses it, another key starts at that key's default direction.
    public func choosing(_ k: SortKey) -> SortOrder {
        k == key ? SortOrder(key: k, ascending: !ascending) : SortOrder(key: k)
    }
}

public enum Sorter {
    /// Sorts a listing. `sizes` supplies sizes worked out for folders on request.
    public static func sort(_ items: [FileItem], by order: SortOrder, foldersFirst: Bool,
                            sizes: [URL: Int64] = [:]) -> [FileItem] {
        items.sorted { a, b in
            if foldersFirst, a.isFolder != b.isFolder { return a.isFolder }
            let c = compare(a, b, order.key, sizes)
            if c != .orderedSame { return order.ascending ? c == .orderedAscending : c == .orderedDescending }
            // Ties always fall back to name, A→Z.
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func compare(_ a: FileItem, _ b: FileItem, _ key: SortKey, _ sizes: [URL: Int64]) -> ComparisonResult {
        switch key {
        case .name: return a.name.localizedStandardCompare(b.name)
        case .kind: return a.kind.localizedStandardCompare(b.kind)
        case .modified: return cmp(a.modified, b.modified)
        case .created: return cmp(a.created, b.created)
        case .accessed: return cmp(a.accessed, b.accessed)
        case .dateAdded: return cmp(a.added, b.added)
        case .size:
            let x = a.size ?? sizes[a.url] ?? -1, y = b.size ?? sizes[b.url] ?? -1
            return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        }
    }

    static func cmp(_ a: Date?, _ b: Date?) -> ComparisonResult {
        let x = a ?? .distantPast, y = b ?? .distantPast
        return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
    }
}
