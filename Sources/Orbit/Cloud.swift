import AppKit
import CoreServices
import OrbitCore
import UniformTypeIdentifiers

// MARK: - Cloud storage

/// iCloud Drive and the folders cloud apps (Dropbox, OneDrive, Google Drive…) keep in ~/Library/CloudStorage.
enum CloudPlaces {
    struct Place { let name: String; let url: URL; let symbol: String }

    static func list() -> [Place] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var out: [Place] = []
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloud.path) { out.append(Place(name: "iCloud Drive", url: icloud, symbol: "icloud.fill")) }
        let storage = home.appendingPathComponent("Library/CloudStorage")
        let kids = (try? FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for k in kids.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let raw = k.lastPathComponent   // e.g. "OneDrive-Personal", "GoogleDrive-me@example.com", "Dropbox"
            let provider = raw.split(separator: "-").first.map(String.init) ?? raw
            let pretty: String
            switch provider {
            case "GoogleDrive": pretty = "Google Drive"
            case "OneDrive": pretty = raw.contains("Personal") ? "OneDrive" : "OneDrive – " + raw.dropFirst("OneDrive-".count)
            case "Box": pretty = "Box"
            default: pretty = provider
            }
            let symbol = provider == "Dropbox" ? "shippingbox.fill" : provider == "GoogleDrive" ? "externaldrive.fill.badge.icloud" : "cloud.fill"
            out.append(Place(name: pretty, url: k, symbol: symbol))
        }
        return out
    }

    static func isCloud(_ url: URL) -> Bool {
        url.path.contains("/Library/Mobile Documents/") || url.path.contains("/Library/CloudStorage/")
    }
}

extension PaneController {
    /// Download Now: fetches online-only items (and everything inside selected folders).
    func downloadNow(_ urls: [URL]) {
        var count = 0
        for u in urls {
            if (try? FileManager.default.startDownloadingUbiquitousItem(at: u)) != nil { count += 1 }
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
               let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil) {
                for case let c as URL in e { if (try? FileManager.default.startDownloadingUbiquitousItem(at: c)) != nil { count += 1 } }
            }
        }
        ToastCenter.shared.show(count > 0 ? "Downloading \(urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) items")" : "Nothing to download",
                                style: count > 0 ? .info : .attention, symbol: "icloud.and.arrow.down.fill")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.reload() }
    }

    /// Remove Download: keeps the item in the cloud, frees the space here.
    func removeDownload(_ urls: [URL]) {
        var failed: Error?
        for u in urls { do { try FileManager.default.evictUbiquitousItem(at: u) } catch { failed = error } }
        if let failed { showError(failed, "Couldn't remove the download") }
        else { ToastCenter.shared.show("Removed download\(urls.count == 1 ? "" : "s") — still in the cloud", style: .success, symbol: "icloud") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.reload() }
    }
}

extension CloudStatus {
    var symbol: String? {
        switch self {
        case .downloaded: nil
        case .onlineOnly: "icloud"
        case .downloading: "icloud.and.arrow.down"
        case .uploading: "icloud.and.arrow.up"
        case .conflict: "exclamationmark.icloud"
        case .error: "exclamationmark.icloud.fill"
        }
    }
}

// MARK: - Drive colors

/// A color per drive (by volume UUID), shown in the sidebar and — with Location Indication — around
/// panes showing that drive.
enum DriveColors {
    static let palette: [(String, String)] = [("Blue", "#3D8BFF"), ("Purple", "#A066FF"), ("Pink", "#FF5FA8"), ("Red", "#FF4D4D"),
                                              ("Orange", "#FF9A2E"), ("Yellow", "#FFD23F"), ("Green", "#36D66B"), ("Teal", "#2ED3C6")]

    static func uuid(for url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
    }

    static func color(for url: URL) -> NSColor? {
        guard url.isFileURL else {
            return RemoteManager.shared.location(for: url).flatMap { NSColor(hex: $0.color) }
        }
        guard let vol = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume, vol.path != "/",
              let id = uuid(for: vol), let hex = Settings.shared.driveColors[id] else { return nil }
        return NSColor(hex: hex)
    }

    static func set(_ hex: String?, for volume: URL) {
        guard let id = uuid(for: volume) else { return }
        var m = Settings.shared.driveColors
        m[id] = hex
        Settings.shared.driveColors = m
    }

    static func menu(for volume: URL) -> NSMenuItem {
        let item = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let current = uuid(for: volume).flatMap { Settings.shared.driveColors[$0] }
        for (name, hex) in palette {
            let i = ClosureMenuItem(title: name) { set(hex, for: volume) }
            i.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
                NSColor(hex: hex)?.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill(); return true
            }
            i.state = current == hex ? .on : .off
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "No Color") { set(nil, for: volume) })
        item.submenu = sub
        return item
    }
}

// MARK: - Default file browser

/// Makes Orbit the app that opens folders and handles "Show in Finder"-style reveals from other apps.
enum DefaultBrowser {
    /// Apps ask the global NSFileViewer setting which app shows files ("Show in Finder", "Reveal in Finder").
    static var isDefault: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let viewer = CFPreferencesCopyValue("NSFileViewer" as CFString, kCFPreferencesAnyApplication,
                                            kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
        return viewer == id
    }

    static func set(_ on: Bool, quiet: Bool = false) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        CFPreferencesSetValue("NSFileViewer" as CFString, on ? id as CFString : nil, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        // macOS keeps Finder as the app that opens folders (it refuses public.folder handler changes), so the
        // file-viewer setting is what other apps' "Show in Finder" follows.
        if !quiet { ToastCenter.shared.show(on ? "“Show in Finder” from other apps now opens Orbit" : "“Show in Finder” goes to Finder again", style: .success) }
    }

    /// Other apps' "reveal this file" requests arrive as this Apple event.
    static func installRevealHandler(_ target: AnyObject, selector: Selector) {
        NSAppleEventManager.shared().setEventHandler(target, andSelector: selector,
                                                     forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible))
    }

    static func urls(from event: NSAppleEventDescriptor) -> [URL] {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
        var out: [URL] = []
        let n = list.numberOfItems
        if n == 0, let u = list.fileURLValue { return [u] }
        if n > 0 { for i in 1...n { if let u = list.atIndex(i)?.fileURLValue { out.append(u) } } }
        return out
    }
}

extension NSAppleEventDescriptor {
    var fileURLValue: URL? {
        if let d = coerce(toDescriptorType: typeFileURL)?.data, let s = String(data: d, encoding: .utf8) { return URL(string: s) }
        if let s = stringValue, s.hasPrefix("/") { return URL(fileURLWithPath: s) }
        return nil
    }
}

// MARK: - Sync progress

extension Notification.Name {
    static let orbitCloudProgress = Notification.Name("OrbitCloudProgress")
}

/// Upload and download progress for iCloud items, and roll-ups for the folders that contain them.
/// One Spotlight query per watched cloud folder, limited to items that are moving or need attention.
final class CloudProgress: NSObject {
    static let shared = CloudProgress()
    struct State { var percent: Double?; var uploading: Bool; var problem: Bool; var count: Int = 1 }
    private var queries: [String: NSMetadataQuery] = [:]
    private var watchers: [String: Int] = [:]
    private(set) var items: [String: State] = [:]
    private var rollups: [String: State] = [:]

    func state(for path: String) -> State? { items[path] ?? rollups[path] }

    /// Starts following a cloud folder (balanced by `unwatch`).
    func watch(_ folder: URL) {
        guard folder.isFileURL, CloudPlaces.isCloud(folder) else { return }
        let key = folder.standardizedFileURL.path
        watchers[key, default: 0] += 1
        guard queries[key] == nil else { return }
        let q = NSMetadataQuery()
        q.searchScopes = [folder]
        q.predicate = NSPredicate(format: "%K == YES OR %K == YES OR %K == YES",
                                  NSMetadataUbiquitousItemIsUploadingKey, NSMetadataUbiquitousItemIsDownloadingKey,
                                  NSMetadataUbiquitousItemHasUnresolvedConflictsKey)
        q.notificationBatchingInterval = 0.5
        NotificationCenter.default.addObserver(self, selector: #selector(updated(_:)), name: .NSMetadataQueryDidFinishGathering, object: q)
        NotificationCenter.default.addObserver(self, selector: #selector(updated(_:)), name: .NSMetadataQueryDidUpdate, object: q)
        queries[key] = q
        q.start()
    }

    func unwatch(_ folder: URL) {
        let key = folder.standardizedFileURL.path
        guard let n = watchers[key] else { return }
        if n > 1 { watchers[key] = n - 1; return }
        watchers[key] = nil
        if let q = queries.removeValue(forKey: key) { q.stop(); NotificationCenter.default.removeObserver(self, name: nil, object: q) }
        rebuild()
    }

    @objc private func updated(_ n: Notification) { rebuild() }

    private func rebuild() {
        var it: [String: State] = [:]
        for (_, q) in queries {
            q.disableUpdates()
            for case let m as NSMetadataItem in q.results {
                guard let path = m.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
                let up = (m.value(forAttribute: NSMetadataUbiquitousItemIsUploadingKey) as? Bool) ?? false
                let pct = up ? m.value(forAttribute: NSMetadataUbiquitousItemPercentUploadedKey) as? Double
                             : m.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? Double
                let conflict = (m.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool) ?? false
                it[path] = State(percent: pct.map { $0 / 100 }, uploading: up, problem: conflict)
            }
            q.enableUpdates()
        }
        // Every folder between the watched folder and a moving item shows the combined state.
        var roll: [String: State] = [:]
        for (path, s) in it {
            var dir = (path as NSString).deletingLastPathComponent
            while dir.count > 1, queries.keys.contains(where: { dir.hasPrefix($0) }) {
                var r = roll[dir] ?? State(percent: 0, uploading: s.uploading, problem: false, count: 0)
                r.percent = ((r.percent ?? 0) * Double(r.count) + (s.percent ?? 0)) / Double(r.count + 1)
                r.count += 1
                r.problem = r.problem || s.problem
                r.uploading = r.uploading || s.uploading
                roll[dir] = r
                if queries[dir] != nil { break }
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        items = it
        rollups = roll
        NotificationCenter.default.post(name: .orbitCloudProgress, object: nil)
    }
}

// MARK: - File dialogs follow Orbit

/// "Open and Save dialogs start in Orbit's folder". The dialog belongs to macOS and no app can replace it, so when one
/// opens in another app, Orbit types the folder of its front window into the dialog's Go to Folder (⌘⇧G, the path,
/// Return), as a person would. Watching other apps' windows and typing into them needs Accessibility access.
final class DialogFollower {
    static let shared = DialogFollower()
    private var observer: AXObserver?
    private var watched: pid_t = 0
    /// Dialogs already moved, so focusing one again doesn't send it back.
    private var handled = Set<Int>()

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)), name: .orbitSettingsChanged, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appActivated(_:)),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func settingsChanged(_ n: Notification) {
        guard n.object as? String == "dialogsFollow" else { return }
        guard Settings.shared.dialogsFollow else { detach(); return }
        // macOS shows its own prompt, which leads to Privacy & Security › Accessibility.
        let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if trusted, let app = NSWorkspace.shared.frontmostApplication { follow(app) }
    }

    @objc private func appActivated(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        follow(app)
    }

    private func follow(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard Settings.shared.dialogsFollow, pid != getpid(), AXIsProcessTrusted() else { detach(); return }
        guard pid != watched else { return }
        detach()
        var made: AXObserver?
        guard AXObserverCreate(pid, { _, element, _, _ in DialogFollower.shared.seen(element) }, &made) == .success, let obs = made else { return }
        let root = AXUIElementCreateApplication(pid)
        for name in [kAXSheetCreatedNotification, kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
            AXObserverAddNotification(obs, root, name as CFString, nil)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        watched = pid
    }

    private func detach() {
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observer = nil
        watched = 0
    }

    private func seen(_ element: AXUIElement) {
        guard let panel = Self.panel(in: element) else { return }
        let key = Int(CFHash(panel))
        guard handled.insert(key).inserted else { return }
        if handled.count > 200 { handled = [key] }
        guard let folder = frontFolder() else { return }
        let pid = watched
        // The dialog draws a moment after it's announced; keys sent before that are lost.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { Self.go(to: folder, pid: pid) }
    }

    /// The Open or Save dialog that is `e` or one of its sheets; macOS tags them with these identifiers.
    static func panel(in e: AXUIElement) -> AXUIElement? {
        func isPanel(_ e: AXUIElement) -> Bool {
            var v: AnyObject?
            guard AXUIElementCopyAttributeValue(e, "AXIdentifier" as CFString, &v) == .success, let id = v as? String else { return false }
            return id == "open-panel" || id == "save-panel"
        }
        if isPanel(e) { return e }
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success, let kids = v as? [AXUIElement] else { return nil }
        return kids.first(where: isPanel)
    }

    /// The folder Orbit's front window shows, when it's an open, local folder.
    private func frontFolder() -> String? {
        let front = NSApp.orderedWindows.lazy.compactMap { $0.delegate as? BrowserWindowController }
            .first { $0.window?.isVisible == true && $0.window?.isMiniaturized == false && !$0.tabs.isEmpty }
        guard let pane = front?.activePane, pane.currentURL.isFileURL, !pane.isSearching else { return nil }
        return pane.currentURL.path
    }

    /// Typed as keys from the keyboard, and only while that app is still in front, so nothing lands anywhere else.
    private static func go(to path: String, pid: pid_t) {
        let src = CGEventSource(stateID: .hidSystemState)
        func inFront() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        func press(_ code: CGKeyCode, _ flags: CGEventFlags = [], text: [UniChar]? = nil) {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
                e.flags = flags
                if let text { e.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
                e.post(tap: .cghidEventTap)
            }
        }
        guard inFront() else { return }
        press(5, .maskCommand.union(.maskShift))   // ⌘⇧G
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard inFront() else { return }
            let units = Array(path.utf16)
            for i in stride(from: 0, to: units.count, by: 20) { press(0, text: Array(units[i..<min(i + 20, units.count)])) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if inFront() { press(36) } }   // Return
        }
    }
}
