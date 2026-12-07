import AppKit
import OrbitCore

/// Foundation has its own SortOrder; in this app the name means Orbit's.
typealias SortOrder = OrbitCore.SortOrder

extension Notification.Name {
    /// Some file icons were fetched again (see `Icons`).
    static let orbitIconsRefreshed = Notification.Name("orbitIconsRefreshed")
    /// Any setting changed; `object` is the key.
    static let orbitSettingsChanged = Notification.Name("OrbitSettingsChanged")
    static let orbitSidebarChanged = Notification.Name("OrbitSidebarChanged")
    static let orbitVolumesChanged = Notification.Name("OrbitVolumesChanged")
    static let orbitHapticsChanged = Notification.Name("OrbitHapticsChanged")
}

enum TextSize: String, CaseIterable { case standard, large, larger }
enum IconStyle: String, CaseIterable { case orbit, system }

enum MoveBehavior: String { case both, cutPaste, copyMove }
enum LocationIndication: String, CaseIterable { case off, outline, glow }
enum VolumeSpaceStyle: String { case inline, usageBar, off }

/// App settings, kept in UserDefaults. The defaults below follow common file-manager practice; a few switches are
/// also in the View menu.
final class Settings {
    static let shared = Settings()
    /// Replaced by the self-test so it never touches the real preferences.
    var defaults = UserDefaults.standard {
        didSet { register() }
    }

    init() { register() }

    private func register() {
        defaults.register(defaults: [
            "showHiddenFiles": false, "showDSStore": false, "showAppleDouble": false, "showSystemFiles": false,
            "separateFilesAndFolders": true, "defaultPaneCount": 2,
            "defaultInitialPath": FileManager.default.homeDirectoryForCurrentUser.path,
            "inheritDefaults": true, "defaultViewMode": ViewMode.list.rawValue, "defaultSortKey": SortKey.name.rawValue,
            "reopenWindows": true, "showSidebar": true, "showStatusBar": false, "showPaneButtons": true,
            "dimNonFocusedPanes": false, "dimHiddenFiles": true, "alternatingRows": false, "animateFolders": true,
            "terminalApp": "/System/Applications/Utilities/Terminal.app", "moveBehavior": MoveBehavior.both.rawValue,
            "warnBeforePermanentDelete": true, "sizeUnits": SizeUnits.decimal.rawValue,
            "relativeTimesWithin": 3600.0, "useTodayYesterday": false, "timestampFormat": TimestampFormat.default.pattern,
            "volumeSpace": VolumeSpaceStyle.inline.rawValue, "showVolumes": true, "pathbarWrap": false,
            "defaultListIconSize": ListIconSize.small.rawValue, "defaultGridIconSize": 64.0, "gridItemSpacing": 12.0,
            "scaleWithWindow": true, "textSize": TextSize.standard.rawValue, "iconStyle": IconStyle.orbit.rawValue,
            "animations": true, "showHalo": true, "haloStrength": 1.0, "showAddressBar": true, "showPanePathBars": true,
            "hapticsEnabled": true, "mouseHaptics": true, "trackpadHaptics": true, "hoverHaptics": true,
            "hoverWave": Int(Haptics.Wave.subtleCollision.rawValue),
            "moveSourceDeletion": MoveSourceDeletion.safe.rawValue,
            "locationIndication": LocationIndication.glow.rawValue, "themeName": "Orbit Dark", "matchSystemTheme": false,
            "lightThemeName": "Orbit Light", "darkThemeName": "Orbit Dark", "showDropzone": true, "autoPreview": true, "appGallery": true,
            "openPhotoDeskForCards": true, "importFolderTemplate": "{yyyy}/{date} {event}", "importFileTemplate": "{name}",
            "importWhich": "unrejected", "importSkipImported": true, "importWriteXMP": true, "importVerify": false, "importEject": false,
            "cullAutoAdvance": true,
            "previewDefaultWidth": 300.0, "remoteEditUpload": true, "searchIncludesHidden": false,
        ])
    }

    private func set(_ key: String, _ value: Any) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .orbitSettingsChanged, object: key)
    }

    var showHidden: Bool { get { defaults.bool(forKey: "showHiddenFiles") } set { set("showHiddenFiles", newValue) } }
    var separateFoldersFirst: Bool { get { defaults.bool(forKey: "separateFilesAndFolders") } set { set("separateFilesAndFolders", newValue) } }
    var defaultPaneCount: Int { get { max(1, defaults.integer(forKey: "defaultPaneCount")) } set { set("defaultPaneCount", newValue) } }
    var defaultInitialPath: String { get { defaults.string(forKey: "defaultInitialPath") ?? NSHomeDirectory() } set { set("defaultInitialPath", newValue) } }
    var inheritDefaults: Bool { get { defaults.bool(forKey: "inheritDefaults") } set { set("inheritDefaults", newValue) } }
    var defaultViewMode: ViewMode { ViewMode(rawValue: defaults.string(forKey: "defaultViewMode") ?? "") ?? .list }
    var defaultSort: SortOrder { SortOrder(key: SortKey(rawValue: defaults.string(forKey: "defaultSortKey") ?? "") ?? .name) }
    var reopenWindows: Bool { get { defaults.bool(forKey: "reopenWindows") } set { set("reopenWindows", newValue) } }
    var showSidebar: Bool { defaults.bool(forKey: "showSidebar") }
    /// Open and Save dialogs in other apps start in the folder Orbit's front window shows (DialogFollower).
    var dialogsFollow: Bool { get { defaults.bool(forKey: "dialogsFollow") } set { set("dialogsFollow", newValue) } }
    var showStatusBar: Bool { get { defaults.bool(forKey: "showStatusBar") } set { set("showStatusBar", newValue) } }
    var showPaneButtons: Bool { get { defaults.bool(forKey: "showPaneButtons") } set { set("showPaneButtons", newValue) } }
    var dimNonFocusedPanes: Bool { get { defaults.bool(forKey: "dimNonFocusedPanes") } set { set("dimNonFocusedPanes", newValue) } }
    var dimHiddenFiles: Bool { defaults.bool(forKey: "dimHiddenFiles") }
    var alternatingRows: Bool { get { defaults.bool(forKey: "alternatingRows") } set { set("alternatingRows", newValue) } }
    var animateFolders: Bool { defaults.bool(forKey: "animateFolders") }
    var terminalApp: URL { URL(fileURLWithPath: defaults.string(forKey: "terminalApp") ?? "/System/Applications/Utilities/Terminal.app") }
    var moveBehavior: MoveBehavior { MoveBehavior(rawValue: defaults.string(forKey: "moveBehavior") ?? "") ?? .both }
    var warnBeforePermanentDelete: Bool { defaults.bool(forKey: "warnBeforePermanentDelete") }
    var sizeUnits: SizeUnits { SizeUnits(rawValue: defaults.string(forKey: "sizeUnits") ?? "") ?? .decimal }
    var volumeSpace: VolumeSpaceStyle { VolumeSpaceStyle(rawValue: defaults.string(forKey: "volumeSpace") ?? "") ?? .inline }
    var showVolumes: Bool { defaults.bool(forKey: "showVolumes") }
    var pathbarWrap: Bool { get { defaults.bool(forKey: "pathbarWrap") } set { set("pathbarWrap", newValue) } }
    var defaultListIconSize: ListIconSize { ListIconSize(rawValue: defaults.integer(forKey: "defaultListIconSize")) ?? .small }
    var defaultGridIconSize: Double { defaults.double(forKey: "defaultGridIconSize") }
    var gridItemSpacing: Double { defaults.double(forKey: "gridItemSpacing") }

    var scaleWithWindow: Bool { get { defaults.bool(forKey: "scaleWithWindow") } set { set("scaleWithWindow", newValue) } }
    var textSize: TextSize { get { TextSize(rawValue: defaults.string(forKey: "textSize") ?? "") ?? .standard } set { set("textSize", newValue.rawValue) } }
    var iconStyle: IconStyle { get { IconStyle(rawValue: defaults.string(forKey: "iconStyle") ?? "") ?? .orbit } set { set("iconStyle", newValue.rawValue) } }
    var animations: Bool { get { defaults.bool(forKey: "animations") } set { set("animations", newValue) } }
    var showHalo: Bool { get { defaults.bool(forKey: "showHalo") } set { set("showHalo", newValue) } }
    var haloStrength: Double { get { defaults.double(forKey: "haloStrength") } set { set("haloStrength", newValue) } }
    var showAddressBar: Bool { get { defaults.bool(forKey: "showAddressBar") } set { set("showAddressBar", newValue) } }
    var showPanePathBars: Bool { get { defaults.bool(forKey: "showPanePathBars") } set { set("showPanePathBars", newValue) } }
    var hapticsEnabled: Bool { get { defaults.bool(forKey: "hapticsEnabled") } set { set("hapticsEnabled", newValue) } }
    var mouseHaptics: Bool { get { defaults.bool(forKey: "mouseHaptics") } set { set("mouseHaptics", newValue) } }
    var trackpadHaptics: Bool { get { defaults.bool(forKey: "trackpadHaptics") } set { set("trackpadHaptics", newValue) } }
    var hoverHaptics: Bool { get { defaults.bool(forKey: "hoverHaptics") } set { set("hoverHaptics", newValue) } }
    var hoverWave: Haptics.Wave {
        get { Haptics.Wave(rawValue: UInt8(clamping: defaults.integer(forKey: "hoverWave"))) ?? .subtleCollision }
        set { set("hoverWave", Int(newValue.rawValue)) }
    }

    var moveSourceDeletion: MoveSourceDeletion {
        get { MoveSourceDeletion(rawValue: defaults.string(forKey: "moveSourceDeletion") ?? "") ?? .safe }
        set { set("moveSourceDeletion", newValue.rawValue) }
    }
    var locationIndication: LocationIndication {
        get { LocationIndication(rawValue: defaults.string(forKey: "locationIndication") ?? "") ?? .glow }
        set { set("locationIndication", newValue.rawValue) }
    }
    /// Colors chosen for drives, by volume UUID (hex strings).
    var driveColors: [String: String] {
        get { defaults.dictionary(forKey: "driveColors") as? [String: String] ?? [:] }
        set { set("driveColors", newValue) }
    }
    var themeName: String { get { defaults.string(forKey: "themeName") ?? "Orbit Dark" } set { set("themeName", newValue) } }
    var matchSystemTheme: Bool { get { defaults.bool(forKey: "matchSystemTheme") } set { set("matchSystemTheme", newValue) } }
    var lightThemeName: String { get { defaults.string(forKey: "lightThemeName") ?? "Orbit Light" } set { set("lightThemeName", newValue) } }
    var darkThemeName: String { get { defaults.string(forKey: "darkThemeName") ?? "Orbit Dark" } set { set("darkThemeName", newValue) } }
    var showDropzone: Bool { get { defaults.bool(forKey: "showDropzone") } set { set("showDropzone", newValue) } }
    // Photo Desk
    var openPhotoDeskForCards: Bool { get { defaults.bool(forKey: "openPhotoDeskForCards") } set { set("openPhotoDeskForCards", newValue) } }
    var importDestination: String {
        get { defaults.string(forKey: "importDestination") ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].path }
        set { set("importDestination", newValue) }
    }
    var importBackup: String? {
        get { defaults.string(forKey: "importBackup") }
        set { if let v = newValue { set("importBackup", v) } else { defaults.removeObject(forKey: "importBackup") } }
    }
    var importFolderTemplate: String { get { defaults.string(forKey: "importFolderTemplate") ?? "" } set { set("importFolderTemplate", newValue) } }
    var importFileTemplate: String { get { defaults.string(forKey: "importFileTemplate") ?? "{name}" } set { set("importFileTemplate", newValue) } }
    var importWhich: String { get { defaults.string(forKey: "importWhich") ?? "unrejected" } set { set("importWhich", newValue) } }
    var importSkipImported: Bool { get { defaults.bool(forKey: "importSkipImported") } set { set("importSkipImported", newValue) } }
    var importWriteXMP: Bool { get { defaults.bool(forKey: "importWriteXMP") } set { set("importWriteXMP", newValue) } }
    var importVerify: Bool { get { defaults.bool(forKey: "importVerify") } set { set("importVerify", newValue) } }
    var importEject: Bool { get { defaults.bool(forKey: "importEject") } set { set("importEject", newValue) } }
    var cullAutoAdvance: Bool { get { defaults.bool(forKey: "cullAutoAdvance") } set { set("cullAutoAdvance", newValue) } }
    var recentPhotoFolders: [String] { get { defaults.stringArray(forKey: "recentPhotoFolders") ?? [] } set { set("recentPhotoFolders", newValue) } }

    /// The preview pane opens by itself for the selection and closes when nothing is selected.
    var autoPreview: Bool { get { defaults.bool(forKey: "autoPreview") } set { set("autoPreview", newValue) } }
    /// App folders (Applications…) show as a gallery of apps rather than a file list.
    var appGallery: Bool { get { defaults.bool(forKey: "appGallery") } set { set("appGallery", newValue) } }
    var searchIncludesHidden: Bool { get { defaults.bool(forKey: "searchIncludesHidden") } set { set("searchIncludesHidden", newValue) } }
    /// Folders recently shown in any pane, newest first (the address bar's history menu).
    var recentLocations: [String] {
        get { defaults.stringArray(forKey: "recentLocations") ?? [] }
        set { defaults.set(Array(newValue.prefix(20)), forKey: "recentLocations") }
    }
    func noteRecent(_ path: String) {
        var r = recentLocations.filter { $0 != path }
        r.insert(path, at: 0)
        recentLocations = r
    }

    /// Writes any setting by key (the Settings window uses this).
    func setValue(_ value: Any?, forKey key: String) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .orbitSettingsChanged, object: key)
    }

    var dateDisplay: DateDisplay {
        DateDisplay(format: (try? TimestampFormat(defaults.string(forKey: "timestampFormat") ?? "")) ?? .default,
                    relativeWithin: defaults.double(forKey: "relativeTimesWithin"),
                    useTodayYesterday: defaults.bool(forKey: "useTodayYesterday"))
    }

    var listingOptions: ListingOptions {
        ListingOptions(showHidden: showHidden, showDSStore: defaults.bool(forKey: "showDSStore"),
                       showAppleDouble: defaults.bool(forKey: "showAppleDouble"), showSystemFiles: defaults.bool(forKey: "showSystemFiles"))
    }

    /// The pane a fresh window or tab starts with when not copying another.
    func defaultPaneState(path: String? = nil) -> PaneState {
        PaneState(path: path ?? defaultInitialPath, viewMode: defaultViewMode, sort: defaultSort,
                  listIconSize: defaultListIconSize, gridIconSize: defaultGridIconSize)
    }
}
