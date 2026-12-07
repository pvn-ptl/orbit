import AppKit
import OrbitCore

/// Orbit › Settings (⌘,): General, Appearance, Haptics, Workspaces, About.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static var shared: SettingsWindowController?

    static func show(tab: Int? = nil) {
        if shared == nil { shared = SettingsWindowController() }
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
        if let tab { (shared?.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = tab }
    }

    init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        let pages: [(String, String, NSViewController)] = [
            ("General", "gearshape", GeneralSettings()),
            ("Appearance", "paintpalette", AppearanceSettings()),
            ("Haptics", "hand.tap", HapticsSettings()),
            ("Workspaces", "square.stack.3d.up", WorkspaceSettings()),
            ("About", "info.circle", AboutSettings()),
        ]
        for (t, s, vc) in pages {
            let item = NSTabViewItem(viewController: vc)
            item.label = t
            item.image = NSImage(systemSymbolName: s, accessibilityDescription: t)
            tabs.addTabViewItem(item)
        }
        let w = NSWindow(contentViewController: tabs)
        w.title = "Orbit Settings"
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.appearance = Theme.current.appearance
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        w.center()
        NotificationCenter.default.addObserver(forName: .orbitThemeChanged, object: nil, queue: .main) { [weak w] _ in w?.appearance = Theme.current.appearance }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Builds a settings page as rows: a right-aligned label and a control.
class SettingsPage: NSViewController {
    let stack = FlippedView()
    private var y: CGFloat = 20
    let width: CGFloat = 560
    let labelW: CGFloat = 190

    override func loadView() {
        view = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        build()
        view.setFrameSize(NSSize(width: width, height: y + 20))
        preferredContentSize = view.frame.size
    }

    func build() {}

    @discardableResult
    func row(_ label: String, _ control: NSView, width w: CGFloat? = nil, height h: CGFloat = 24) -> NSView {
        if !label.isEmpty {
            let l = NSTextField(labelWithString: label)
            l.alignment = .right
            l.font = .systemFont(ofSize: 13)
            l.frame = NSRect(x: 10, y: y + 3, width: labelW - 10, height: 18)
            view.addSubview(l)
        }
        control.frame = NSRect(x: labelW + 10, y: y, width: w ?? (width - labelW - 40), height: h)
        view.addSubview(control)
        y += h + 10
        return control
    }

    func note(_ text: String) {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: 11)
        l.textColor = .secondaryLabelColor
        let h = l.sizeThatFits(NSSize(width: width - labelW - 40, height: 200)).height
        l.frame = NSRect(x: labelW + 10, y: y - 6, width: width - labelW - 40, height: h)
        view.addSubview(l)
        y += h + 6
    }

    func gap(_ h: CGFloat = 10) {
        let line = NSBox()
        line.boxType = .separator
        line.frame = NSRect(x: 30, y: y + h / 2 - 1, width: width - 60, height: 1)
        view.addSubview(line)
        y += h + 4
    }

    func check(_ title: String, _ key: String, label: String = "") -> NSButton {
        let b = SettingCheck(title: title, key: key)
        row(label, b, height: 20)
        return b
    }

    func popup(_ label: String, _ titles: [String], selected: Int, width w: CGFloat = 200, _ changed: @escaping (Int) -> Void) -> NSPopUpButton {
        let p = ClosurePopUp(titles: titles, selected: selected, changed: changed)
        row(label, p, width: w)
        return p
    }
}

final class SettingCheck: NSButton {
    let key: String
    init(title: String, key: String) {
        self.key = key
        super.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        state = Settings.shared.defaults.bool(forKey: key) ? .on : .off
        target = self
        action = #selector(toggled)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func toggled() { Settings.shared.setValue(state == .on, forKey: key) }
}

final class ClosurePopUp: NSPopUpButton {
    private var changed: (Int) -> Void = { _ in }
    convenience init(titles: [String], selected: Int, changed: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        addItems(withTitles: titles)
        selectItem(at: max(0, selected))
        self.changed = changed
        target = self
        action = #selector(fire)
    }
    @objc private func fire() { changed(indexOfSelectedItem) }
}

final class ClosureSlider: NSSlider {
    private var changed: (Double) -> Void = { _ in }
    convenience init(value: Double, min: Double, max: Double, changed: @escaping (Double) -> Void) {
        self.init(frame: .zero)
        minValue = min
        maxValue = max
        doubleValue = value
        isContinuous = true
        self.changed = changed
        target = self
        action = #selector(fire)
    }
    @objc private func fire() { changed(doubleValue) }
}

// MARK: - General

final class GeneralSettings: SettingsPage {
    private let preview = NSTextField(labelWithString: "")
    private let format = NSTextField()

    override func build() {
        let s = Settings.shared
        _ = popup("Panes in a new window:", ["1", "2", "3", "4"], selected: s.defaultPaneCount - 1, width: 70) { Settings.shared.defaultPaneCount = $0 + 1 }
        let start = PathPicker(path: s.defaultInitialPath) { Settings.shared.defaultInitialPath = $0 }
        row("New panes open:", start)
        _ = check("New tabs copy the current tab's panes and views", "inheritDefaults")
        _ = check("Reopen windows when Orbit starts", "reopenWindows")
        let def = ClosureButton(title: DefaultBrowser.isDefault ? "Make Finder the Default Again" : "Make Orbit the Default File Browser") {}
        def.target = self
        def.action = #selector(toggleDefault(_:))
        row("Folders:", def, width: 290)
        note("Other apps’ “Show in Finder” requests open in Orbit. macOS keeps Finder for double-clicked folders.")
        _ = check("Open and Save dialogs start in Orbit’s folder", "dialogsFollow", label: "File dialogs:")
        note("Uploading or saving in another app opens the dialog at the folder Orbit is showing. macOS owns that dialog, so Orbit types the folder into it, which needs Accessibility access: macOS asks when you turn this on.")
        gap()
        _ = check("Hidden files", "showHiddenFiles", label: "Show:")
        _ = check(".DS_Store files", "showDSStore")
        _ = check("AppleDouble (._) files", "showAppleDouble")
        _ = check("System files", "showSystemFiles")
        _ = check("Folders before files", "separateFilesAndFolders", label: "Sort:")
        _ = check("Search hidden files too", "searchIncludesHidden", label: "Search:")
        gap()
        _ = popup("Cut, copy and move:", ["Cut & Paste and Copy & Move", "Cut & Paste only", "Copy & Move only"],
                  selected: [MoveBehavior.both, .cutPaste, .copyMove].firstIndex(of: s.moveBehavior) ?? 0, width: 250) {
            Settings.shared.setValue([MoveBehavior.both, .cutPaste, .copyMove][$0].rawValue, forKey: "moveBehavior")
        }
        _ = popup("Moving between drives:", ["Delete originals after everything is copied (Safe)", "Delete each original once copied (Concurrent)"],
                  selected: s.moveSourceDeletion == .safe ? 0 : 1, width: 320) { Settings.shared.moveSourceDeletion = $0 == 0 ? .safe : .concurrent }
        _ = check("Ask before deleting immediately", "warnBeforePermanentDelete", label: "Deleting:")
        let term = PathPicker(path: s.terminalApp.path, chooseApps: true) { Settings.shared.setValue($0, forKey: "terminalApp") }
        row("Terminal:", term)
        gap()
        _ = popup("Sizes:", ["Decimal (1 KB = 1000 bytes)", "Binary (1 KiB = 1024 bytes)"], selected: s.sizeUnits == .decimal ? 0 : 1, width: 250) {
            Settings.shared.setValue($0 == 0 ? SizeUnits.decimal.rawValue : SizeUnits.binary.rawValue, forKey: "sizeUnits")
        }
        let rel: [Double] = [0, 60, 3600, 86400]
        _ = popup("Relative dates (“5 min ago”):", ["Off", "Within a minute", "Within an hour", "Within a day"],
                  selected: rel.firstIndex(of: s.defaults.double(forKey: "relativeTimesWithin")) ?? 2, width: 160) {
            Settings.shared.setValue(rel[$0], forKey: "relativeTimesWithin")
        }
        _ = check("Say Today and Yesterday", "useTodayYesterday")
        format.stringValue = s.defaults.string(forKey: "timestampFormat") ?? ""
        format.target = self
        format.action = #selector(formatChanged)
        format.placeholderString = TimestampFormat.default.pattern
        row("Date format:", format, width: 230)
        let presets = ClosurePopUp(titles: ["Presets", "Dec 4, 2026 at 9:41 PM", "2026-12-04 21:41", "04/12/2026 21:41", "Thu 4 Dec 21:41"], selected: 0) { [weak self] i in
            let p = ["", "", "yyyy-MM-dd HH:mm", "dd/MM/yyyy HH:mm", "EEE d MMM HH:mm"]
            guard i > 0, let self else { return }
            self.format.stringValue = i == 1 ? TimestampFormat.default.pattern : p[i]
            self.formatChanged()
        }
        presets.frame = NSRect(x: labelW + 250, y: format.frame.minY, width: 110, height: 24)
        view.addSubview(presets)
        row("", preview, width: 300, height: 18)
        updatePreview()
    }

    @objc private func formatChanged() {
        if (try? TimestampFormat(format.stringValue)) != nil || format.stringValue.isEmpty {
            Settings.shared.setValue(format.stringValue.isEmpty ? TimestampFormat.default.pattern : format.stringValue, forKey: "timestampFormat")
        }
        updatePreview()
    }

    private func updatePreview() {
        do {
            let f = try TimestampFormat(format.stringValue.isEmpty ? TimestampFormat.default.pattern : format.stringValue)
            preview.stringValue = "Looks like: " + DateDisplay(format: f, relativeWithin: 0, useTodayYesterday: false).string(Date())
            preview.textColor = .secondaryLabelColor
        } catch {
            preview.stringValue = "That format isn't valid."
            preview.textColor = .systemOrange
        }
    }

    @objc private func toggleDefault(_ b: NSButton) {
        DefaultBrowser.set(!DefaultBrowser.isDefault)
        b.title = DefaultBrowser.isDefault ? "Make Finder the Default Again" : "Make Orbit the Default File Browser"
    }
}

/// A path with a Choose… button.
final class PathPicker: NSView {
    private let field = NSTextField(labelWithString: "")
    private let button = ClosureButton(title: "Choose…") {}
    private var changed: (String) -> Void
    private let apps: Bool

    init(path: String, chooseApps: Bool = false, changed: @escaping (String) -> Void) {
        self.changed = changed
        apps = chooseApps
        super.init(frame: .zero)
        field.stringValue = (path as NSString).abbreviatingWithTildeInPath
        field.lineBreakMode = .byTruncatingMiddle
        button.target = self
        button.action = #selector(choose)
        addSubview(field)
        addSubview(button)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        button.sizeToFit()
        button.frame = NSRect(x: bounds.width - button.frame.width, y: 0, width: button.frame.width, height: bounds.height)
        field.frame = NSRect(x: 0, y: 3, width: bounds.width - button.frame.width - 8, height: 18)
    }

    @objc private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = !apps
        p.canChooseFiles = apps
        if apps { p.allowedContentTypes = [.application]; p.directoryURL = URL(fileURLWithPath: "/Applications") }
        if p.runModal() == .OK, let u = p.url {
            field.stringValue = (u.path as NSString).abbreviatingWithTildeInPath
            changed(u.path)
        }
    }
}

// MARK: - Appearance

final class AppearanceSettings: SettingsPage {
    private var themePopup: NSPopUpButton!
    private var wells: [(NSColorWell, WritableKeyPath<Theme, NSColor>)] = []
    private var radius: ClosureSlider!
    private var opacity: ClosureSlider!
    private var editing = Theme.current

    override func build() {
        let s = Settings.shared
        let names = ThemeStore.shared.all.map(\.name)
        themePopup = popup("Theme:", names, selected: names.firstIndex(of: Theme.current.name) ?? 0, width: 200) { [weak self] i in
            Settings.shared.themeName = names[i]
            Settings.shared.matchSystemTheme = false
            ThemeStore.shared.apply()
            self?.loadEditor()
        }
        _ = check("Match the system's light or dark appearance", "matchSystemTheme")
        _ = popup("Light theme:", names, selected: names.firstIndex(of: s.lightThemeName) ?? 1, width: 200) { Settings.shared.lightThemeName = names[$0]; ThemeStore.shared.apply() }
        _ = popup("Dark theme:", names, selected: names.firstIndex(of: s.darkThemeName) ?? 0, width: 200) { Settings.shared.darkThemeName = names[$0]; ThemeStore.shared.apply() }
        gap()
        let colors: [(String, WritableKeyPath<Theme, NSColor>)] = [("Background", \.background), ("Text", \.foreground), ("Primary", \.primary),
                                                                    ("Selection", \.selection), ("Accent", \.accent),
                                                                    ("Destructive", \.destructive)]
        let grid = FlippedView()
        for (i, (name, kp)) in colors.enumerated() {
            let w = NSColorWell(style: .minimal)
            w.target = self
            w.action = #selector(colorChanged)
            w.frame = NSRect(x: CGFloat(i % 4) * 82, y: CGFloat(i / 4) * 48, width: 36, height: 24)
            let l = NSTextField(labelWithString: name)
            l.font = .systemFont(ofSize: 10)
            l.textColor = .secondaryLabelColor
            l.frame = NSRect(x: CGFloat(i % 4) * 82, y: CGFloat(i / 4) * 48 + 26, width: 80, height: 14)
            grid.addSubview(w)
            grid.addSubview(l)
            wells.append((w, kp))
        }
        row("Colors:", grid, width: 330, height: 92)
        radius = ClosureSlider(value: 10, min: 0, max: 20) { [weak self] v in self?.editing.radius = CGFloat(v); self?.preview() }
        row("Corner radius:", radius, width: 200)
        opacity = ClosureSlider(value: 0.6, min: 0.2, max: 1) { [weak self] v in self?.editing.windowOpacity = CGFloat(v); self?.preview() }
        row("Window opacity:", opacity, width: 200)
        let buttons = FlippedView()
        let save = ClosureButton(title: "Save Theme") { [weak self] in self?.saveTheme() }
        let dup = ClosureButton(title: "Duplicate…") { [weak self] in self?.duplicate() }
        let del = ClosureButton(title: "Move to Trash") { [weak self] in self?.deleteTheme() }
        let folder = ClosureButton(title: "Open Themes Folder") { NSWorkspace.shared.open(ThemeStore.shared.folder) }
        var x: CGFloat = 0
        for b in [save, dup, del, folder] { b.sizeToFit(); b.frame.origin = NSPoint(x: x, y: 0); x += b.frame.width + 6; buttons.addSubview(b) }
        row("", buttons, width: 360, height: 26)
        note("Themes are JSON files in the Themes folder; edit them in any editor and Orbit updates live.")
        gap()
        _ = popup("Text size:", ["Standard", "Large", "Larger"], selected: TextSize.allCases.firstIndex(of: s.textSize) ?? 0, width: 140) {
            Settings.shared.textSize = TextSize.allCases[$0]
        }
        _ = check("Grow and shrink text and icons with the window", "scaleWithWindow", label: "Scale:")
        _ = popup("Icons:", ["Orbit", "macOS"], selected: s.iconStyle == .orbit ? 0 : 1, width: 140) { Settings.shared.iconStyle = $0 == 0 ? .orbit : .system }
        _ = check("Animations", "animations", label: "Motion:")
        _ = check("Colored halo that follows the pointer", "showHalo")
        row("Halo strength:", ClosureSlider(value: s.haloStrength, min: 0.2, max: 2) { Settings.shared.haloStrength = $0 }, width: 200)
        gap()
        _ = check("Address bar under the tabs", "showAddressBar", label: "Show:")
        _ = check("Preview pane opens by itself for the selection (⌘P pauses it)", "autoPreview")
        _ = check("Open Photo Desk when a camera card is connected", "openPhotoDeskForCards")
        _ = check("Path bar in each pane", "showPanePathBars")
        _ = check("Wrap long paths onto more lines (instead of folding early folders into “…”)", "pathbarWrap")
        _ = check("Status bar", "showStatusBar")
        _ = check("Alternating row colors", "alternatingRows")
        _ = check("Dim panes that aren't active", "dimNonFocusedPanes")
        _ = check("Pane close buttons", "showPaneButtons")
        _ = check("Sidebar in new windows", "showSidebar")
        _ = check("Volumes in the sidebar", "showVolumes")
        _ = check("Dropzone at the bottom of the sidebar", "showDropzone")
        _ = check("Animate opening and closing folders", "animateFolders")
        row("", ClosureButton(title: "Reset Sidebar to Default…") {
            let a = NSAlert()
            a.messageText = "Reset the sidebar?"
            a.informativeText = "Your categories are replaced with Orbit's starting set. Folders themselves aren't touched."
            a.addButton(withTitle: "Reset").hasDestructiveAction = true
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn { SidebarStore.shared.update { $0 = SidebarConfig.defaults() } }
        }, width: 200)
        _ = popup("Drive color around panes:", ["Off", "Outline", "Glow"], selected: LocationIndication.allCases.firstIndex(of: s.locationIndication) ?? 2, width: 120) {
            Settings.shared.locationIndication = LocationIndication.allCases[$0]
        }
        loadEditor()
    }

    private func loadEditor() {
        editing = Theme.current
        for (w, kp) in wells { w.color = editing[keyPath: kp] }
        radius?.doubleValue = Double(editing.radius)
        opacity?.doubleValue = Double(editing.windowOpacity)
    }

    @objc private func colorChanged() {
        for (w, kp) in wells { editing[keyPath: kp] = w.color }
        preview()
    }

    private func preview() {
        Theme.current = editing
        NotificationCenter.default.post(name: .orbitThemeChanged, object: nil)
    }

    private func saveTheme() {
        if editing.builtIn { duplicate(); return }
        do { try ThemeStore.shared.save(editing); ToastCenter.shared.show("Saved “\(editing.name)”", style: .success) }
        catch { NSAlert(error: error).runModal() }
    }

    private func duplicate() {
        let a = NSAlert()
        a.messageText = "Name the new theme"
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        f.stringValue = ThemeStore.shared.uniqueName(editing.name + " Copy")
        a.accessoryView = f
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return }
        var t = editing
        t.name = ThemeStore.shared.uniqueName(f.stringValue)
        t.builtIn = false
        do {
            try ThemeStore.shared.save(t)
            Settings.shared.themeName = t.name
            ThemeStore.shared.apply()
            refreshThemes()
        } catch { NSAlert(error: error).runModal() }
    }

    private func deleteTheme() {
        guard !Theme.current.builtIn else { NSSound.beep(); return }
        let name = Theme.current.name
        try? ThemeStore.shared.delete(name)
        Settings.shared.themeName = "Orbit Dark"
        ThemeStore.shared.apply()
        refreshThemes()
    }

    private func refreshThemes() {
        themePopup.removeAllItems()
        themePopup.addItems(withTitles: ThemeStore.shared.all.map(\.name))
        themePopup.selectItem(withTitle: Theme.current.name)
        loadEditor()
    }
}

// MARK: - Haptics

final class HapticsSettings: SettingsPage {
    private let status = NSTextField(labelWithString: "")

    override func build() {
        let s = Settings.shared
        _ = check("Haptic feedback", "hapticsEnabled", label: "Haptics:")
        _ = check("Logitech MX Master 4 (through the HapticWeb plug-in)", "mouseHaptics")
        row("Mouse status:", status, width: 320, height: 18)
        let test = ClosureButton(title: "Test") { Haptics.shared.test() }
        let get = ClosureButton(title: "Get HapticWeb…") { NSWorkspace.shared.open(URL(string: "https://haptics.jmw.nz/")!) }
        let buttons = FlippedView()
        test.sizeToFit(); get.sizeToFit()
        test.frame.origin = .zero
        get.frame.origin = NSPoint(x: test.frame.width + 8, y: 0)
        buttons.addSubview(test)
        buttons.addSubview(get)
        row("", buttons, width: 320, height: 26)
        note("Install HapticWeb from the Logi Options+ Marketplace (Options+ › Marketplace › search “HapticWeb”). Orbit talks to it on this Mac only, at local.jmw.nz:41443.")
        _ = check("Tick when the pointer moves onto rows, tabs, crumbs and buttons", "hoverHaptics")
        let waves: [(String, Haptics.Wave)] = [("Subtle collision", .subtleCollision), ("Damp collision", .dampCollision), ("Sharp collision", .sharpCollision),
                                                ("Damp state change", .dampStateChange), ("Sharp state change", .sharpStateChange), ("Knock", .knock)]
        _ = popup("Hover feel:", waves.map(\.0), selected: waves.firstIndex { $0.1 == s.hoverWave } ?? 0, width: 180) { i in
            Settings.shared.hoverWave = waves[i].1
            Haptics.shared.test()
        }
        _ = check("Force Touch trackpad", "trackpadHaptics")
        updateStatus()
        NotificationCenter.default.addObserver(forName: .orbitHapticsChanged, object: nil, queue: .main) { [weak self] _ in self?.updateStatus() }
    }

    private func updateStatus() {
        switch Haptics.shared.status {
        case .connected: status.stringValue = "● Connected"; status.textColor = .systemGreen
        case .connecting: status.stringValue = "Connecting…"; status.textColor = .secondaryLabelColor
        case .unavailable: status.stringValue = "HapticWeb isn't running"; status.textColor = .systemOrange
        case .off: status.stringValue = "Not connected yet — press Test"; status.textColor = .secondaryLabelColor
        }
    }
}

// MARK: - Workspaces

final class WorkspaceSettings: SettingsPage, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let deleted = NSPopUpButton()

    override func build() {
        let sv = NSScrollView()
        sv.documentView = table
        sv.hasVerticalScroller = true
        sv.orbitScroller()
        sv.borderType = .bezelBorder
        let c = NSTableColumn(identifier: .init("name"))
        c.title = "Workspace"
        c.width = 340
        table.addTableColumn(c)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        row("", sv, width: 360, height: 220)
        let buttons = FlippedView()
        var x: CGFloat = 0
        for b in [ClosureButton(title: "Rename…") { [weak self] in self?.rename() },
                  ClosureButton(title: "Previous Version") { [weak self] in self?.previous() },
                  ClosureButton(title: "Pin to Sidebar") { [weak self] in self?.pin() },
                  ClosureButton(title: "Delete") { [weak self] in self?.delete() }] {
            b.sizeToFit()
            b.frame.origin = NSPoint(x: x, y: 0)
            x += b.frame.width + 6
            buttons.addSubview(b)
        }
        row("", buttons, width: 400, height: 26)
        deleted.pullsDown = true
        deleted.target = self
        deleted.action = #selector(restore)
        row("Recently deleted:", deleted, width: 220)
        note("⌘S saves a window as a workspace, ⌘K opens one (⇧↩ in a new window). Previous Version brings back the layout from before the last save.")
        reloadDeleted()
        NotificationCenter.default.addObserver(forName: .orbitWorkspacesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.table.reloadData(); self?.reloadDeleted()
        }
    }

    private var list: [Workspace] { WorkspaceStore.shared.library.workspaces }
    func numberOfRows(in tableView: NSTableView) -> Int { list.count }
    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let w = list[row]
        let l = NSTextField(labelWithString: "\(w.name)  —  \(w.window.tabs.count) tabs, saved \(DateFormatter.localizedString(from: w.saved, dateStyle: .short, timeStyle: .short))")
        l.lineBreakMode = .byTruncatingTail
        return l
    }

    private var selected: Workspace? { list.indices.contains(table.selectedRow) ? list[table.selectedRow] : nil }

    private func rename() {
        guard let w = selected else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = "Rename workspace"
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        f.stringValue = w.name
        a.accessoryView = f
        a.addButton(withTitle: "Rename")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return }
        WorkspaceStore.shared.update { lib in if let i = lib.workspaces.firstIndex(where: { $0.id == w.id }) { lib.workspaces[i].name = f.stringValue } }
    }

    private func previous() {
        guard let w = selected, !w.history.isEmpty else { NSSound.beep(); return }
        WorkspaceStore.shared.update { lib in
            guard let i = lib.workspaces.firstIndex(where: { $0.id == w.id }) else { return }
            let prev = lib.workspaces[i].history.removeFirst()
            lib.workspaces[i].window = prev
        }
        ToastCenter.shared.show("“\(w.name)” is back to its previous version", style: .success)
    }

    private func pin() {
        guard let w = selected else { NSSound.beep(); return }
        SidebarStore.shared.update { cfg in
            if cfg.categories.isEmpty { cfg.categories.append(SidebarCategory(name: "Favorites")) }
            cfg.categories[0].entries.append(SidebarEntry(path: "workspace://\(w.id.uuidString)", workspace: w.id))
        }
    }

    private func delete() {
        guard let w = selected else { NSSound.beep(); return }
        WorkspaceStore.shared.update { $0.delete(w.id) }
    }

    private func reloadDeleted() {
        deleted.removeAllItems()
        deleted.addItem(withTitle: WorkspaceStore.shared.library.deleted.isEmpty ? "None" : "Restore…")
        for w in WorkspaceStore.shared.library.deleted { deleted.addItem(withTitle: w.name) }
    }

    @objc private func restore() {
        let i = deleted.indexOfSelectedItem - 1
        let d = WorkspaceStore.shared.library.deleted
        guard d.indices.contains(i) else { return }
        WorkspaceStore.shared.update { $0.restoreDeleted(d[i].id) }
    }
}

// MARK: - About

final class AboutSettings: SettingsPage {
    override func build() {
        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        row("", icon, width: 96, height: 96)
        let name = NSTextField(labelWithString: "Orbit")
        name.font = .systemFont(ofSize: 22, weight: .semibold)
        row("", name, width: 300, height: 28)
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        row("", NSTextField(labelWithString: "Version \(v) (\(b))"), width: 300, height: 18)
        note("A dual-pane file manager for macOS, built locally with Swift and AppKit. Icons, themes and haptics are Orbit's own.")
    }
}
