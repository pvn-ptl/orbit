import Foundation

public enum ViewMode: String, Codable, Sendable { case list, grid }

public enum ColumnID: String, Codable, CaseIterable, Sendable {
    case name, size, kind, modified, created, accessed, dateAdded, owner, group, permissions
    case containingFolder, availability, sizeOnDisk

    public var title: String {
        switch self {
        case .name: "Name"
        case .size: "Size"
        case .kind: "Kind"
        case .modified: "Date Modified"
        case .created: "Date Created"
        case .accessed: "Date Accessed"
        case .dateAdded: "Date Added"
        case .owner: "Owner"
        case .group: "Group"
        case .permissions: "Permissions"
        case .containingFolder: "Containing Folder"
        case .availability: "Availability"
        case .sizeOnDisk: "Size on Disk"
        }
    }

    public var sortKey: SortKey? {
        switch self {
        case .name: .name
        case .size: .size
        case .kind: .kind
        case .modified: .modified
        case .created: .created
        case .accessed: .accessed
        case .dateAdded: .dateAdded
        case .owner, .group, .permissions, .containingFolder, .availability, .sizeOnDisk: nil
        }
    }

    public var defaultWidth: Double {
        switch self {
        case .name: 260
        case .size: 84
        case .kind: 120
        case .modified, .created, .accessed, .dateAdded: 150
        case .owner, .group: 80
        case .permissions: 96
        case .containingFolder: 180
        case .availability: 110
        case .sizeOnDisk: 90
        }
    }

    public var minWidth: Double {
        switch self {
        case .name: 120
        case .size: 52
        case .kind: 60
        case .modified, .created, .accessed, .dateAdded: 64
        case .owner, .group: 48
        case .permissions: 40
        case .containingFolder: 80
        case .availability: 60
        case .sizeOnDisk: 52
        }
    }
}

public struct ColumnLayout: Codable, Equatable, Sendable {
    public var id: ColumnID
    public var visible: Bool
    public var width: Double

    public init(id: ColumnID, visible: Bool, width: Double? = nil) {
        self.id = id; self.visible = visible; self.width = width ?? id.defaultWidth
    }

    /// Name, Date Modified and Size on; the rest available from the header menu.
    public static let defaults: [ColumnLayout] = [
        .init(id: .name, visible: true), .init(id: .modified, visible: true), .init(id: .size, visible: true),
        .init(id: .kind, visible: false), .init(id: .created, visible: false), .init(id: .accessed, visible: false),
        .init(id: .dateAdded, visible: false), .init(id: .owner, visible: false), .init(id: .group, visible: false),
        .init(id: .permissions, visible: false),
        .init(id: .availability, visible: false), .init(id: .sizeOnDisk, visible: false),
        .init(id: .containingFolder, visible: true),
    ]
}

/// List view icon sizes.
public enum ListIconSize: Int, Codable, Sendable, CaseIterable {
    case small, medium, large
    public var icon: Double { [16, 22, 32][rawValue] }
    public var rowHeight: Double { [24, 30, 42][rawValue] }
}

public struct PaneState: Codable, Equatable, Sendable {
    public var path: String
    public var viewMode: ViewMode
    public var sort: SortOrder
    public var columns: [ColumnLayout]
    public var listIconSize: ListIconSize
    public var gridIconSize: Double
    public var autoCloseColumns: Bool
    /// Folders opened in place in list view.
    public var expanded: [String]
    /// The search typed in this pane (kept while switching folders), and the advanced one.
    public var searchText: String = ""
    public var advancedSearch: SearchSpec?

    public init(path: String, viewMode: ViewMode = .list, sort: SortOrder = .byName, columns: [ColumnLayout] = ColumnLayout.defaults,
                listIconSize: ListIconSize = .small, gridIconSize: Double = 64, autoCloseColumns: Bool = true, expanded: [String] = []) {
        self.path = path; self.viewMode = viewMode; self.sort = sort; self.columns = columns
        self.listIconSize = listIconSize; self.gridIconSize = gridIconSize
        self.autoCloseColumns = autoCloseColumns; self.expanded = expanded
    }

    /// The same view settings at another folder, nothing opened in place.
    public func copy(at path: String) -> PaneState {
        var p = self
        p.path = path
        p.expanded = []
        return p
    }

    // Tolerate state files written before a field existed.
    enum CodingKeys: String, CodingKey { case path, viewMode, sort, columns, listIconSize, gridIconSize, autoCloseColumns, expanded, searchText, advancedSearch }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        viewMode = (try? c.decode(ViewMode.self, forKey: .viewMode)) ?? .list
        sort = (try? c.decode(SortOrder.self, forKey: .sort)) ?? .byName
        // Columns Orbit no longer has (Tags) are dropped; the rest keep their order and widths.
        var cols = (try? c.decode([Lossy<ColumnLayout>].self, forKey: .columns))?.compactMap(\.value) ?? ColumnLayout.defaults
        if cols.isEmpty { cols = ColumnLayout.defaults }
        for d in ColumnLayout.defaults where !cols.contains(where: { $0.id == d.id }) { cols.append(d) }
        columns = cols
        listIconSize = (try? c.decode(ListIconSize.self, forKey: .listIconSize)) ?? .small
        gridIconSize = (try? c.decode(Double.self, forKey: .gridIconSize)) ?? 64
        autoCloseColumns = (try? c.decode(Bool.self, forKey: .autoCloseColumns)) ?? true
        expanded = (try? c.decode([String].self, forKey: .expanded)) ?? []
        searchText = (try? c.decode(String.self, forKey: .searchText)) ?? ""
        advancedSearch = try? c.decode(SearchSpec.self, forKey: .advancedSearch)
    }
}

public struct TabState: Codable, Equatable, Sendable {
    public var panes: [PaneState]
    public var activePane: Int
    /// Each pane's share of the width; sums to 1.
    public var fractions: [Double]

    public init(panes: [PaneState], activePane: Int = 0, fractions: [Double]? = nil) {
        self.panes = panes
        self.activePane = min(max(0, activePane), max(0, panes.count - 1))
        self.fractions = fractions ?? Array(repeating: 1.0 / Double(max(1, panes.count)), count: panes.count)
    }
}

public struct WindowState: Codable, Equatable, Sendable {
    public var frame: String?
    public var tabs: [TabState]
    public var activeTab: Int
    public var sidebarVisible: Bool
    public var sidebarWidth: Double
    public var collapsedSections: [String]
    public var previewVisible: Bool = false
    public var previewWidth: Double = 300
    /// The workspace this window was opened from or saved as.
    public var workspace: UUID?

    public init(frame: String? = nil, tabs: [TabState], activeTab: Int = 0, sidebarVisible: Bool = true,
                sidebarWidth: Double = 216, collapsedSections: [String] = [], previewVisible: Bool = false,
                previewWidth: Double = 300, workspace: UUID? = nil) {
        self.frame = frame; self.tabs = tabs; self.activeTab = activeTab
        self.sidebarVisible = sidebarVisible; self.sidebarWidth = sidebarWidth; self.collapsedSections = collapsedSections
        self.previewVisible = previewVisible; self.previewWidth = previewWidth; self.workspace = workspace
    }

    enum CodingKeys: String, CodingKey { case frame, tabs, activeTab, sidebarVisible, sidebarWidth, collapsedSections, previewVisible, previewWidth, workspace }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        frame = try? c.decode(String.self, forKey: .frame)
        tabs = try c.decode([TabState].self, forKey: .tabs)
        activeTab = (try? c.decode(Int.self, forKey: .activeTab)) ?? 0
        sidebarVisible = (try? c.decode(Bool.self, forKey: .sidebarVisible)) ?? true
        sidebarWidth = (try? c.decode(Double.self, forKey: .sidebarWidth)) ?? 216
        collapsedSections = (try? c.decode([String].self, forKey: .collapsedSections)) ?? []
        previewVisible = (try? c.decode(Bool.self, forKey: .previewVisible)) ?? false
        previewWidth = (try? c.decode(Double.self, forKey: .previewWidth)) ?? 300
        workspace = try? c.decode(UUID.self, forKey: .workspace)
    }
}

public struct SessionState: Codable, Equatable, Sendable {
    public var version = 1
    public var windows: [WindowState]
    public init(windows: [WindowState]) { self.windows = windows }
}

/// JSON files in ~/Library/Application Support/Orbit (or $ORBIT_SUPPORT_DIR, used by the self-test).
public enum StateStore {
    public static var directory: URL = {
        if let d = ProcessInfo.processInfo.environment["ORBIT_SUPPORT_DIR"] { return URL(fileURLWithPath: d, isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Orbit", isDirectory: true)
    }()

    public static func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    public static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public static func save<T: Encodable>(_ value: T, _ name: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(value) { try? data.write(to: url(name), options: .atomic) }
    }
}

/// Decodes an element if it can, else nothing, so one unknown entry doesn't lose the whole list.
public struct Lossy<T: Decodable>: Decodable {
    public let value: T?
    public init(from d: Decoder) throws { value = try? T(from: d) }
}
