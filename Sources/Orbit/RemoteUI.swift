import AppKit
import NetFS
import OrbitCore

extension Notification.Name {
    /// Saved locations, connections or found network services changed.
    static let orbitRemoteChanged = Notification.Name("OrbitRemoteChanged")
}

/// Server locations and their connections: SFTP, FTP/FTPS and WebDAV are browsed in panes; SMB shares
/// are mounted by macOS and then browsed like any drive.
final class RemoteManager: NSObject {
    static let shared = RemoteManager()

    private(set) var saved: [RemoteLocation] = []
    /// "This session only" locations: never written to disk.
    private(set) var sessionOnly: [RemoteLocation] = []
    private var connections: [UUID: RemoteFileSystem] = [:]
    private var passwords: [UUID: String] = [:]
    private let lock = NSLock()
    /// Files open for editing: working copy → remote URL.
    private var edits: [String: RemoteEdit] = [:]

    var all: [RemoteLocation] { saved + sessionOnly }
    var supportDir: URL { StateStore.directory.appendingPathComponent("Remote", isDirectory: true) }
    var editsDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Orbit/Remote Edits", isDirectory: true)
    }

    func start() {
        saved = StateStore.load([RemoteLocation].self, "remote-locations.json") ?? []
        RemoteRegistry.resolve = { [weak self] url in self?.fileSystem(for: url) }
        NetworkBrowser.shared.start()
    }

    private func persist() {
        StateStore.save(saved, "remote-locations.json")
        NotificationCenter.default.post(name: .orbitRemoteChanged, object: nil)
    }

    func location(for url: URL) -> RemoteLocation? { all.first { $0.owns(url) } }

    // MARK: Connections

    func fileSystem(for url: URL) -> RemoteFileSystem? {
        guard let loc = location(for: url) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let c = connections[loc.id] { return c }
        let secret = passwords[loc.id] ?? (loc.saved ? Keychain.load(account: loc.id.uuidString) : nil)
        let fs: RemoteFileSystem
        switch loc.kind {
        case .sftp:
            fs = SFTPFileSystem(location: loc, password: secret, supportDir: supportDir, askpassTool: Bundle.main.executablePath ?? CommandLine.arguments[0])
        case .ftp, .ftps:
            fs = FTPFileSystem(location: loc, password: secret)
        case .webdav:
            fs = WebDAVFileSystem(location: loc, secret: secret)
        case .smb:
            return nil
        }
        connections[loc.id] = fs
        return fs
    }

    func list(_ url: URL, options: ListingOptions) throws -> [FileItem] {
        guard let fs = fileSystem(for: url) else {
            throw RemoteError.failed("Orbit doesn't have a saved location for \(url.host ?? "this server"). Connect with File › Connect to Server (⇧⌘K).")
        }
        let items = try fs.list(url)
        return options.showHidden ? items : items.filter { !$0.name.hasPrefix(".") }
    }

    func ensureConnected(_ url: URL, from pane: PaneController) {}

    /// True once Orbit has talked to this location in this session (or it's a mounted share).
    func isConnected(_ loc: RemoteLocation) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return connections[loc.id] != nil
    }

    func forget(_ loc: RemoteLocation) {
        saved.removeAll { $0.id == loc.id }
        sessionOnly.removeAll { $0.id == loc.id }
        Keychain.delete(account: loc.id.uuidString)
        lock.lock(); connections[loc.id] = nil; lock.unlock()
        SidebarStore.shared.update { c in
            for i in c.categories.indices { c.categories[i].entries.removeAll { $0.isRemote && loc.owns($0.url) } }
        }
        persist()
    }

    /// Stores a location (and its password) and drops any old connection to it.
    func store(_ loc: RemoteLocation, secret: String?) {
        lock.lock(); connections[loc.id] = nil; lock.unlock()
        if let secret, !secret.isEmpty {
            passwords[loc.id] = secret
            if loc.saved { Keychain.save(secret, account: loc.id.uuidString) }
        }
        saved.removeAll { $0.id == loc.id }
        sessionOnly.removeAll { $0.id == loc.id }
        if loc.saved { saved.append(loc) } else { sessionOnly.append(loc) }
        persist()
    }

    /// Connects (checking host keys and certificates), then opens the location in `pane`.
    func connect(_ loc: RemoteLocation, secret: String?, in pane: PaneController?, done: ((Error?) -> Void)? = nil) {
        if loc.kind == .smb { mountSMB(loc, secret: secret, in: pane, done: done); return }
        store(loc, secret: secret)
        guard let fs = fileSystem(for: loc.rootURL) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var err: Error?
            do {
                switch fs {
                case let s as SFTPFileSystem: try s.connect()
                case let f as FTPFileSystem: _ = try f.list(loc.rootURL)
                case let w as WebDAVFileSystem: try w.connect()
                default: break
                }
            } catch { err = error }
            DispatchQueue.main.async {
                if let e = err as? RemoteError {
                    switch e {
                    case .unknownHost(let host, let fp, let lines):
                        if self.askTrust("Trust \(host)?", "This is the first time Orbit connects to \(host). Its key fingerprint is:\n\n\(fp)\n\nCompare it with the one the server's administrator gave you.", trust: "Trust and Connect") {
                            try? (fs as? SFTPFileSystem)?.trust(keyLines: lines)
                            self.connect(loc, secret: secret, in: pane, done: done)
                        } else { done?(e) }
                        return
                    case .untrustedCertificate(let host, let pin):
                        if self.askTrust("\(host)'s certificate isn't trusted", "It may be self-signed. Orbit can remember this certificate and trust only it from now on.\n\nSHA-256: \(pin)", trust: "Trust Certificate") {
                            var l = loc
                            l.pinnedKey = pin
                            self.connect(l, secret: secret, in: pane, done: done)
                        } else { done?(e) }
                        return
                    default: break
                    }
                }
                if let err {
                    done?(err)
                    return
                }
                Haptics.shared.completed()
                ToastCenter.shared.show("Connected to \(loc.displayName)", style: .success, symbol: "network")
                self.addToSidebar(loc)
                pane?.navigate(to: loc.rootURL)
                done?(nil)
            }
        }
    }

    private func askTrust(_ title: String, _ text: String, trust: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: trust)
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Saved locations show in the sidebar's Remote section on their own; nothing to add.
    private func addToSidebar(_ loc: RemoteLocation) { NotificationCenter.default.post(name: .orbitRemoteChanged, object: nil) }

    /// A typed or pasted address (sftp://…): a known location opens; otherwise the Connect dialog fills in.
    func open(address: String, in pane: PaneController) {
        guard let parsed = RemoteLocation.parse(address) else { NSSound.beep(); return }
        if let known = all.first(where: { $0.kind == parsed.kind && $0.host.lowercased() == parsed.host.lowercased() && ($0.user == parsed.user || parsed.user.isEmpty) }) {
            var c = URLComponents(url: known.rootURL, resolvingAgainstBaseURL: false)!
            if !parsed.initialPath.isEmpty { c.path = parsed.initialPath.hasPrefix("/") ? parsed.initialPath : "/" + parsed.initialPath }
            pane.navigate(to: c.url ?? known.rootURL)
            return
        }
        ConnectWindow.show(prefill: parsed, pane: pane)
    }

    // MARK: SMB

    private func mountSMB(_ loc: RemoteLocation, secret: String?, in pane: PaneController?, done: ((Error?) -> Void)?) {
        var c = URLComponents()
        c.scheme = "smb"
        c.host = loc.host
        if let p = loc.port, p != 445 { c.port = p }
        c.path = "/" + loc.smbShare
        guard let url = c.url else { done?(RemoteError.failed("That address isn't valid.")); return }
        store(loc, secret: secret)
        var requestID: AsyncRequestID?
        let user = loc.user.isEmpty ? nil : loc.user as CFString
        let pw = (secret?.isEmpty ?? true) ? nil : secret! as CFString
        let open = NSMutableDictionary()
        if user == nil { open[kNetFSUseGuestKey] = true }
        NetFSMountURLAsync(url as CFURL, nil, user, pw, open as CFMutableDictionary, nil, &requestID, .main) { status, _, mounts in
            if status != 0 {
                done?(RemoteError.failed("Couldn't connect to \(loc.host) (error \(status))."))
                return
            }
            let paths = (mounts as? [String]) ?? []
            if let p = paths.first {
                pane?.navigate(to: URL(fileURLWithPath: p))
                ToastCenter.shared.show("Mounted \(loc.smbShare.isEmpty ? loc.host : loc.smbShare)", style: .success, symbol: "externaldrive.connected.to.line.below")
            }
            done?(nil)
        }
    }

    /// The shares on an SMB server (for the Connect dialog).
    func smbShares(host: String, user: String) -> [String] {
        let target = "//" + (user.isEmpty ? "guest@" : user + "@") + host
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        p.arguments = ["view", "-N", target]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try? p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[1] == "Disk" else { return nil }
            return String(parts[0])
        }
    }

    // MARK: Preview and editing

    /// Fetches a small remote file (under 8 MB) to a temporary copy for previewing.
    func previewCopy(of url: URL, completion: @escaping (URL?) -> Void) {
        guard let fs = fileSystem(for: url) else { completion(nil); return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let item = try? fs.stat(url), !item.isDirectory, (item.size ?? 0) < 8_000_000 else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-preview", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let local = dir.appendingPathComponent(url.lastPathComponent)
            let ok = (try? fs.download(url, to: local, offset: 0) { _ in true }) != nil
            DispatchQueue.main.async { completion(ok ? local : nil) }
        }
    }

    func isEditing(_ url: URL) -> Bool { edits.values.contains { $0.remote == url } }

    /// Opening a remote file: download a working copy, open it, and upload it again whenever it's saved.
    func openForEditing(_ url: URL) {
        guard let fs = fileSystem(for: url) else { NSSound.beep(); return }
        let local = editsDir.appendingPathComponent(url.host ?? "server").appendingPathComponent(url.path)
        try? FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        ToastCenter.shared.show("Downloading “\(url.lastPathComponent)”…", symbol: "arrow.down.circle.fill")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let before = try fs.stat(url)
                try fs.download(url, to: local, offset: 0) { _ in true }
                DispatchQueue.main.async {
                    let e = RemoteEdit(remote: url, local: local, remoteModified: before?.modified, remoteSize: before?.size)
                    self.edits[local.path]?.stop()
                    self.edits[local.path] = e
                    e.start()
                    NSWorkspace.shared.open(local)
                    NotificationCenter.default.post(name: .orbitRemoteChanged, object: nil)
                }
            } catch {
                DispatchQueue.main.async { ToastCenter.shared.show("Couldn't open “\(url.lastPathComponent)”: \(error.localizedDescription)", style: .attention) }
            }
        }
    }

    func stopEditing(_ url: URL) {
        for (k, e) in edits where e.remote == url { e.stop(); edits[k] = nil }
        NotificationCenter.default.post(name: .orbitRemoteChanged, object: nil)
    }
}

/// One remote file being edited locally: watches the working copy and uploads it about a second after
/// each save, unless the file changed on the server meanwhile.
final class RemoteEdit {
    let remote: URL
    let local: URL
    var remoteModified: Date?
    var remoteSize: Int64?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var lastUploaded: Date?

    init(remote: URL, local: URL, remoteModified: Date?, remoteSize: Int64?) {
        self.remote = remote
        self.local = local
        self.remoteModified = remoteModified
        self.remoteSize = remoteSize
        lastUploaded = (try? local.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    func start() {
        // Editors often save by replacing the file, so watch it again after every event.
        source?.cancel()
        let fd = open(local.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend, .attrib], queue: .main)
        s.setEventHandler { [weak self] in
            guard let self else { return }
            let ev = s.data
            if ev.contains(.delete) || ev.contains(.rename) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.start() }
            }
            self.scheduleUpload()
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    func stop() { source?.cancel(); source = nil; pending?.cancel() }

    private func scheduleUpload() {
        guard Settings.shared.defaults.bool(forKey: "remoteEditUpload") else { return }
        let m = (try? local.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard m != lastUploaded else { return }
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.upload() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: w)
    }

    private func upload() {
        guard let fs = RemoteManager.shared.fileSystem(for: remote) else { return }
        let modified = (try? local.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        DispatchQueue.global(qos: .userInitiated).async {
            // Conflict check: did someone else change the server's copy since we fetched it?
            let now = try? fs.stat(self.remote)
            let changed = now != nil && ((self.remoteModified != nil && now?.modified != self.remoteModified) || (self.remoteSize != nil && now?.size != self.remoteSize))
            DispatchQueue.main.async {
                if changed {
                    let a = NSAlert()
                    a.messageText = "“\(self.remote.lastPathComponent)” changed on the server"
                    a.informativeText = "Someone changed the server's copy after you opened it. Uploading replaces their changes."
                    a.addButton(withTitle: "Upload Anyway")
                    a.addButton(withTitle: "Don't Upload")
                    guard a.runModal() == .alertFirstButtonReturn else { return }
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try fs.upload(self.local, to: self.remote, offset: 0) { _ in true }
                        let after = try? fs.stat(self.remote)
                        DispatchQueue.main.async {
                            self.remoteModified = after?.modified
                            self.remoteSize = after?.size
                            self.lastUploaded = modified
                            Haptics.shared.completed()
                            ToastCenter.shared.show("Saved “\(self.remote.lastPathComponent)” to \(self.remote.host ?? "the server")", style: .success, symbol: "icloud.and.arrow.up.fill")
                        }
                    } catch {
                        DispatchQueue.main.async {
                            Haptics.shared.alert()
                            ToastCenter.shared.show("Couldn't upload “\(self.remote.lastPathComponent)”: \(error.localizedDescription)", style: .attention,
                                                    action: ("Retry", { self.upload() }))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Network (Bonjour)

/// Servers on the local network that offer file sharing.
final class NetworkBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let shared = NetworkBrowser()
    struct Service: Hashable { let name: String; let type: String; let host: String }
    private(set) var services: [Service] = []
    private var browsers: [NetServiceBrowser] = []
    private var resolving: [NetService] = []

    func start() {
        guard browsers.isEmpty else { return }
        for t in ["_smb._tcp.", "_sftp-ssh._tcp.", "_webdav._tcp.", "_webdavs._tcp.", "_ftp._tcp."] {
            let b = NetServiceBrowser()
            b.delegate = self
            b.searchForServices(ofType: t, inDomain: "local.")
            browsers.append(b)
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        resolving.append(service)
        service.resolve(withTimeout: 5)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        let s = Service(name: sender.name, type: sender.type, host: (sender.hostName ?? sender.name).trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        if !services.contains(s) {
            services.append(s)
            services.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            NotificationCenter.default.post(name: .orbitRemoteChanged, object: nil)
        }
        resolving.removeAll { $0 === sender }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeAll { $0.name == service.name && $0.type == service.type }
        NotificationCenter.default.post(name: .orbitRemoteChanged, object: nil)
    }

    static func kind(for type: String) -> RemoteLocation.Kind {
        switch type {
        case "_sftp-ssh._tcp.": .sftp
        case "_ftp._tcp.": .ftp
        case "_webdav._tcp.", "_webdavs._tcp.": .webdav
        default: .smb
        }
    }
}

// MARK: - Connect dialog

/// File › Connect to Server (⇧⌘K).
final class ConnectWindow: NSWindowController, NSWindowDelegate {
    private static var current: ConnectWindow?
    private var loc: RemoteLocation
    private weak var pane: PaneController?
    private let kind = NSPopUpButton()
    private let name = NSTextField()
    private let host = NSTextField()
    private let port = NSTextField()
    private let user = NSTextField()
    private let auth = NSPopUpButton()
    private let password = NSSecureTextField()
    private let keyPath = NSTextField()
    private let keyBrowse = ClosureButton(title: "Choose…") {}
    private let path = NSTextField()
    private let share = NSComboBox()
    private let color = NSColorWell()
    private let save = NSButton(checkboxWithTitle: "Save this location (password in the Keychain)", target: nil, action: nil)
    private let option = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let status = makeLabel("", size: 11.5, color: Theme.current.dimText)
    private let connectButton = ClosureButton(title: "Connect") {}
    private let spinner = NSProgressIndicator()
    private var labels: [NSTextField] = []
    private let address = NSTextField()

    static func show(prefill: RemoteLocation? = nil, pane: PaneController?) {
        current?.close()
        let w = ConnectWindow(loc: prefill ?? RemoteLocation(), pane: pane)
        current = w
        w.showWindow(nil)
        w.window?.center()
        w.window?.makeKeyAndOrderFront(nil)
    }

    init(loc: RemoteLocation, pane: PaneController?) {
        self.loc = loc
        self.pane = pane
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 470), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Connect to Server"
        w.appearance = Theme.current.appearance
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        load()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let v = FlippedView(frame: NSRect(x: 0, y: 0, width: 480, height: 470))
        var y: CGFloat = 18
        func row(_ label: String, _ control: NSView, width: CGFloat = 300) {
            let l = makeLabel(label, size: 12, color: Theme.current.dimText)
            l.alignment = .right
            l.frame = NSRect(x: 16, y: y + 3, width: 120, height: 17)
            control.frame = NSRect(x: 146, y: y, width: width, height: 24)
            v.addSubview(l)
            v.addSubview(control)
            labels.append(l)
            y += 32
        }
        address.placeholderString = "Paste an address: sftp://user@host/path"
        address.target = self
        address.action = #selector(addressPasted)
        row("Address", address)
        kind.addItems(withTitles: RemoteLocation.Kind.allCases.map(\.title))
        kind.target = self
        kind.action = #selector(kindChanged)
        row("Protocol", kind, width: 120)
        name.placeholderString = "Optional"
        row("Name", name)
        host.placeholderString = "server.example.com"
        row("Server", host, width: 220)
        port.placeholderString = "22"
        port.frame = .zero
        let pl = makeLabel("Port", size: 12, color: Theme.current.dimText)
        pl.frame = NSRect(x: 374, y: y - 32 + 3, width: 30, height: 17)
        port.frame = NSRect(x: 406, y: y - 32, width: 58, height: 24)
        v.addSubview(pl)
        v.addSubview(port)
        user.placeholderString = "Optional"
        row("User", user)
        auth.target = self
        auth.action = #selector(authChanged)
        row("Sign in with", auth, width: 160)
        row("Password", password)
        keyBrowse.target = self
        keyBrowse.action = #selector(browseKey)
        keyPath.placeholderString = "~/.ssh/id_ed25519"
        row("Private key", keyPath, width: 210)
        keyBrowse.frame = NSRect(x: 362, y: y - 32, width: 90, height: 24)
        v.addSubview(keyBrowse)
        path.placeholderString = "/"
        row("Start in", path)
        share.placeholderString = "Share name"
        share.usesDataSource = false
        row("Share", share, width: 220)
        color.frame = .zero
        row("Color", color, width: 44)
        option.frame = NSRect(x: 146, y: y, width: 300, height: 18)
        v.addSubview(option)
        y += 26
        save.frame = NSRect(x: 146, y: y, width: 320, height: 18)
        v.addSubview(save)
        y += 34
        status.frame = NSRect(x: 20, y: y + 4, width: 300, height: 34)
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byWordWrapping
        v.addSubview(status)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: 330, y: y + 6, width: 16, height: 16)
        v.addSubview(spinner)
        connectButton.target = self
        connectButton.action = #selector(connect)
        connectButton.keyEquivalent = "\r"
        connectButton.frame = NSRect(x: 360, y: y, width: 104, height: 28)
        v.addSubview(connectButton)
        v.frame.size.height = y + 46
        window?.setContentSize(v.frame.size)
        window?.contentView = v
    }

    private func load() {
        kind.selectItem(at: RemoteLocation.Kind.allCases.firstIndex(of: loc.kind) ?? 0)
        name.stringValue = loc.name == loc.host ? "" : loc.name
        host.stringValue = loc.host
        port.stringValue = loc.port.map(String.init) ?? ""
        user.stringValue = loc.user
        keyPath.stringValue = loc.keyPath
        path.stringValue = loc.initialPath
        share.stringValue = loc.smbShare
        color.color = NSColor(hex: loc.color) ?? .systemBlue
        save.state = loc.saved ? .on : .off
        if let s = loc.saved ? Keychain.load(account: loc.id.uuidString) : nil { password.stringValue = s }
        kindChanged()
    }

    @objc private func addressPasted() {
        guard let p = RemoteLocation.parse(address.stringValue) else { status.stringValue = "That address isn't one Orbit understands."; return }
        loc = p
        load()
    }

    @objc private func kindChanged() {
        let k = RemoteLocation.Kind.allCases[kind.indexOfSelectedItem]
        let auths: [RemoteLocation.Auth]
        switch k {
        case .sftp: auths = [.password, .privateKey, .agent]
        case .webdav: auths = [.password, .token, .none]
        case .ftp, .ftps, .smb: auths = [.password, .none]
        }
        let cur = auth.indexOfSelectedItem >= 0 ? RemoteLocation.Auth.allCases.first { $0.title == auth.titleOfSelectedItem } : loc.auth
        auth.removeAllItems()
        auth.addItems(withTitles: auths.map(\.title))
        auth.selectItem(withTitle: (auths.contains(cur ?? loc.auth) ? (cur ?? loc.auth) : auths[0]).title)
        port.placeholderString = String(RemoteLocation(kind: k).effectivePort)
        option.isHidden = !(k == .webdav || k == .ftps || k == .ftp)
        switch k {
        case .webdav: option.title = "Use HTTPS"; option.state = loc.webdavHTTPS ? .on : .off
        case .ftps: option.title = "Implicit TLS (port 990)"; option.state = loc.ftpsImplicit ? .on : .off
        case .ftp: option.title = "Active mode"; option.state = loc.ftpActive ? .on : .off
        default: break
        }
        setRow(share, visible: k == .smb)
        setRow(path, visible: k != .smb)
        if k == .smb, !host.stringValue.isEmpty {
            let h = host.stringValue, u = user.stringValue
            DispatchQueue.global().async {
                let shares = RemoteManager.shared.smbShares(host: h, user: u)
                DispatchQueue.main.async { self.share.removeAllItems(); self.share.addItems(withObjectValues: shares) }
            }
        }
        authChanged()
    }

    @objc private func authChanged() {
        let a = RemoteLocation.Auth.allCases.first { $0.title == auth.titleOfSelectedItem } ?? .password
        setRow(password, visible: a == .password || a == .token)
        labels.first { $0.stringValue == "Password" || $0.stringValue == "Token" }?.stringValue = a == .token ? "Token" : "Password"
        setRow(keyPath, visible: a == .privateKey)
        keyBrowse.isHidden = a != .privateKey
    }

    private func setRow(_ control: NSView, visible: Bool) {
        control.isHidden = !visible
        labels.first { abs($0.frame.minY - control.frame.minY - 3) < 1 }?.isHidden = !visible
    }

    @objc private func browseKey() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh")
        p.showsHiddenFiles = true
        if p.runModal() == .OK, let u = p.url { keyPath.stringValue = (u.path as NSString).abbreviatingWithTildeInPath }
    }

    @objc private func connect() {
        var l = loc
        l.kind = RemoteLocation.Kind.allCases[kind.indexOfSelectedItem]
        l.host = host.stringValue.trimmingCharacters(in: .whitespaces)
        guard !l.host.isEmpty else { status.stringValue = "Enter the server's address."; window?.makeFirstResponder(host); return }
        l.name = name.stringValue.isEmpty ? l.host : name.stringValue
        l.port = Int(port.stringValue)
        l.user = user.stringValue.trimmingCharacters(in: .whitespaces)
        l.auth = RemoteLocation.Auth.allCases.first { $0.title == auth.titleOfSelectedItem } ?? .password
        l.keyPath = keyPath.stringValue
        l.initialPath = path.stringValue
        l.smbShare = share.stringValue
        l.color = color.color.hex
        l.saved = save.state == .on
        switch l.kind {
        case .webdav: l.webdavHTTPS = option.state == .on
        case .ftps: l.ftpsImplicit = option.state == .on
        case .ftp: l.ftpActive = option.state == .on
        default: break
        }
        status.stringValue = "Connecting…"
        spinner.startAnimation(nil)
        connectButton.isEnabled = false
        let pane = self.pane ?? (NSApp.mainWindow?.delegate as? BrowserWindowController)?.activePane
        RemoteManager.shared.connect(l, secret: password.stringValue.isEmpty ? nil : password.stringValue, in: pane) { [weak self] err in
            guard let self else { return }
            self.spinner.stopAnimation(nil)
            self.connectButton.isEnabled = true
            if let err {
                self.status.stringValue = err.localizedDescription
                self.status.textColor = .systemOrange
                Haptics.shared.alert()
            } else {
                self.close()
                ConnectWindow.current = nil
            }
        }
    }

    func windowWillClose(_ notification: Notification) { ConnectWindow.current = nil }
}

// MARK: - Dragging remote files out

/// Remote items dragged to Finder or the Desktop are downloaded when dropped.
final class RemoteFilePromise: NSObject, NSFilePromiseProviderDelegate {
    let url: URL
    init(url: URL) { self.url = url }

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String { url.lastPathComponent }

    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo dest: URL, completionHandler: @escaping (Error?) -> Void) {
        let job = JobManager.shared.transfer(.copy, [url], to: dest.deletingLastPathComponent())
        job?.onFinish = { _ in completionHandler(nil) }
        if job == nil { completionHandler(RemoteError.failed("Nothing to download.")) }
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { OperationQueue() }
}
