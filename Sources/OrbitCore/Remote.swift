import Foundation
import Security
import CryptoKit

/// A server folder tree Orbit can browse and transfer to and from.
public protocol RemoteFileSystem: AnyObject {
    func list(_ url: URL) throws -> [FileItem]
    func stat(_ url: URL) throws -> FileItem?
    /// Downloads into `local`, appending from `offset`. `progress` gets bytes so far; returning false stops.
    func download(_ url: URL, to local: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws
    func upload(_ local: URL, to url: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws
    func makeDirectory(_ url: URL) throws
    func remove(_ url: URL, isDirectory: Bool) throws
    func rename(_ from: URL, to: URL) throws
}

/// The app tells the core how to find the connection for a remote URL.
public enum RemoteRegistry {
    nonisolated(unsafe) public static var resolve: ((URL) -> RemoteFileSystem?)?
}

public enum RemoteError: LocalizedError {
    case failed(String)
    case unknownHost(host: String, fingerprint: String, keyLines: String)
    case hostKeyChanged(String)
    case untrustedCertificate(host: String, pin: String)
    case authentication(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let s): s
        case .unknownHost(let h, let f, _): "Orbit hasn't seen \(h) before. Its key fingerprint is \(f)."
        case .hostKeyChanged(let h): "The key for \(h) has changed since Orbit last connected. This can mean someone is intercepting the connection, so Orbit won't connect."
        case .untrustedCertificate(let h, let p): "\(h)'s certificate isn't one Orbit knows (\(p.prefix(20))…)."
        case .authentication(let s): "The server didn't accept the login. \(s)"
        }
    }
}

// MARK: - Locations

public struct RemoteLocation: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case sftp, ftp, ftps, webdav, smb
        public var title: String {
            switch self {
            case .sftp: "SFTP"
            case .ftp: "FTP"
            case .ftps: "FTPS"
            case .webdav: "WebDAV"
            case .smb: "SMB"
            }
        }
        public var defaultPort: Int {
            switch self {
            case .sftp: 22
            case .ftp, .ftps: 21
            case .webdav: 443
            case .smb: 445
            }
        }
    }
    public enum Auth: String, Codable, CaseIterable, Sendable {
        case password, privateKey, agent, token, none
        public var title: String {
            switch self {
            case .password: "Password"
            case .privateKey: "Private Key"
            case .agent: "SSH Agent"
            case .token: "Token"
            case .none: "None"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    public var host: String
    public var port: Int?
    public var user: String
    public var auth: Auth
    public var keyPath: String
    public var initialPath: String
    /// Hex color shown beside the location.
    public var color: String
    /// Kept between launches (password in the Keychain) or only for this session.
    public var saved: Bool
    // Per-protocol options.
    public var webdavHTTPS: Bool
    public var ftpsImplicit: Bool
    public var ftpActive: Bool
    public var smbShare: String
    /// Trust-on-first-use: certificate public key (FTPS) or certificate (WebDAV) SHA-256, base64.
    public var pinnedKey: String

    public init(id: UUID = UUID(), name: String = "", kind: Kind = .sftp, host: String = "", port: Int? = nil, user: String = "",
                auth: Auth = .password, keyPath: String = "", initialPath: String = "", color: String = "#5B8CFF", saved: Bool = true,
                webdavHTTPS: Bool = true, ftpsImplicit: Bool = false, ftpActive: Bool = false, smbShare: String = "", pinnedKey: String = "") {
        self.id = id; self.name = name; self.kind = kind; self.host = host; self.port = port; self.user = user; self.auth = auth
        self.keyPath = keyPath; self.initialPath = initialPath; self.color = color; self.saved = saved; self.webdavHTTPS = webdavHTTPS
        self.ftpsImplicit = ftpsImplicit; self.ftpActive = ftpActive; self.smbShare = smbShare; self.pinnedKey = pinnedKey
    }

    public var effectivePort: Int { port ?? (kind == .webdav && !webdavHTTPS ? 80 : kind == .ftps && ftpsImplicit ? 990 : kind.defaultPort) }
    public var displayName: String { name.isEmpty ? host : name }

    /// The scheme Orbit uses in pane URLs for this location.
    public var scheme: String {
        switch kind {
        case .sftp: "sftp"
        case .ftp: "ftp"
        case .ftps: "ftps"
        case .webdav: webdavHTTPS ? "davs" : "dav"
        case .smb: "smb"
        }
    }

    /// The location's root as a pane URL (sftp://user@host:port/initial/path).
    public var rootURL: URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.user = user.isEmpty ? nil : user
        if let port, port != kind.defaultPort { c.port = port }
        let p = initialPath.isEmpty ? "/" : (initialPath.hasPrefix("/") ? initialPath : "/" + initialPath)
        c.path = p
        return c.url ?? URL(string: "\(scheme)://\(host)/")!
    }

    public func owns(_ url: URL) -> Bool {
        url.scheme == scheme && url.host?.lowercased() == host.lowercased() && (url.user ?? "") == user
            && (url.port ?? kind.defaultPort) == (port ?? kind.defaultPort)
    }

    /// Fills a location from a pasted address: sftp://me@host:2222/srv, ftps://…, https://… (WebDAV), smb://…
    public static func parse(_ text: String) -> RemoteLocation? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased(), let host = c.host, !host.isEmpty else { return nil }
        var l = RemoteLocation()
        switch scheme {
        case "sftp", "ssh", "scp": l.kind = .sftp
        case "ftp": l.kind = .ftp
        case "ftps": l.kind = .ftps; l.ftpsImplicit = true
        case "http", "dav", "webdav": l.kind = .webdav; l.webdavHTTPS = false
        case "https", "davs", "webdavs": l.kind = .webdav; l.webdavHTTPS = true
        case "smb", "cifs": l.kind = .smb
        default: return nil
        }
        l.host = host
        l.port = c.port
        l.user = c.user ?? ""
        let path = c.path
        if l.kind == .smb {
            let parts = path.split(separator: "/")
            l.smbShare = parts.first.map(String.init) ?? ""
            l.initialPath = parts.dropFirst().joined(separator: "/")
        } else {
            l.initialPath = path == "/" ? "" : path
        }
        l.name = host
        if l.kind == .sftp, c.password == nil { l.auth = .agent }
        return l
    }
}

// MARK: - Keychain

public enum Keychain {
    static let service = "Orbit Remote Locations"

    public static func save(_ secret: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(secret.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    public static func load(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func delete(account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - Listing parsers

public enum ListingParser {
    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]

    /// One `ls -l` style line (SFTP longnames, FTP LIST). Returns (name, isDir, isLink, size, date, mode).
    public static func unixLine(_ line: String, now: Date = Date()) -> (name: String, isDir: Bool, isLink: Bool, size: Int64, date: Date?, mode: Int)? {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 8, let first = fields.first, first.count >= 10 else { return nil }
        let type = first.first!
        guard "-dlcbps".contains(type) else { return nil }
        // Find the month column: size is the number before it, the name starts three fields after.
        guard let mi = fields.indices.dropFirst(3).first(where: { months[fields[$0].lowercased()] != nil && $0 + 2 < fields.count }),
              let size = Int64(fields[mi - 1]) else { return nil }
        let month = months[fields[mi].lowercased()]!
        let day = Int(fields[mi + 1]) ?? 1
        let timeOrYear = String(fields[mi + 2])
        var comps = DateComponents()
        comps.month = month
        comps.day = day
        let cal = Calendar(identifier: .gregorian)
        if timeOrYear.contains(":") {
            let hm = timeOrYear.split(separator: ":")
            comps.hour = Int(hm[0]); comps.minute = Int(hm[1])
            comps.year = cal.component(.year, from: now)
            if let d = cal.date(from: comps), d > now.addingTimeInterval(86400 * 2) { comps.year! -= 1 }
        } else {
            comps.year = Int(timeOrYear)
        }
        // The name is the rest of the line after the time/year field, spaces kept.
        var rest = Substring(line)
        for _ in 0...(mi + 2) {
            rest = rest.drop(while: { $0 == " " })
            rest = rest.drop(while: { $0 != " " })
        }
        var name = String(rest.dropFirst())
        if type == "l", let r = name.range(of: " -> ") { name = String(name[..<r.lowerBound]) }
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let perms = String(first.dropFirst().prefix(9))
        var mode = 0
        for (i, ch) in perms.enumerated() where ch != "-" && ch != "S" && ch != "T" { mode |= 1 << (8 - i) }
        return (name, type == "d", type == "l", size, cal.date(from: comps), mode)
    }

    /// One MLSD line: "type=dir;size=12;modify=20240102030405; name".
    public static func mlsdLine(_ line: String) -> (name: String, isDir: Bool, size: Int64, date: Date?)? {
        guard let sp = line.firstIndex(of: " ") else { return nil }
        let facts = line[..<sp].split(separator: ";").reduce(into: [String: String]()) { d, f in
            let kv = f.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { d[kv[0].lowercased()] = String(kv[1]) }
        }
        let name = String(line[line.index(after: sp)...])
        let type = facts["type"]?.lowercased() ?? "file"
        guard type != "cdir", type != "pdir", !name.isEmpty else { return nil }
        var date: Date?
        if let m = facts["modify"], m.count >= 14 {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyyMMddHHmmss"
            date = f.date(from: String(m.prefix(14)))
        }
        return (name, type == "dir", Int64(facts["size"] ?? "0") ?? 0, date)
    }

    static func item(_ url: URL, name: String, isDir: Bool, size: Int64, modified: Date?, mode: Int? = nil) -> FileItem {
        let kind = KindNames.kind(name: name, isDirectory: isDir, isPackage: false, isSymlink: false, isSymlinkToFolder: false)
        return FileItem(url: url, name: name, isDirectory: isDir, isPackage: false, isSymlink: false, isSymlinkToFolder: false,
                        isHidden: name.hasPrefix("."), size: isDir ? nil : size, modified: modified, created: nil, accessed: nil,
                        added: nil, kind: kind, ownerName: nil, groupName: nil, permissions: mode)
    }
}

// MARK: - Running tools

enum Tool {
    struct Result { var status: Int32; var out: String; var err: String }

    /// Runs a command, optionally calling `tick` every 0.2 s (return false to stop it).
    static func run(_ path: String, _ args: [String], env: [String: String] = [:], stdin: String? = nil,
                    tick: (() -> Bool)? = nil) throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var e = ProcessInfo.processInfo.environment
        for (k, v) in env { e[k] = v }
        p.environment = e
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = inp
        var outData = Data(), errData = Data()
        let lock = NSLock()
        out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); outData.append(d); lock.unlock() }
        err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); errData.append(d); lock.unlock() }
        try p.run()
        if let stdin { inp.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? inp.fileHandleForWriting.close()
        while p.isRunning {
            if let tick, !tick() { p.terminate(); break }
            Thread.sleep(forTimeInterval: tick == nil ? 0.01 : 0.2)
        }
        p.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        lock.lock(); defer { lock.unlock() }
        outData.append(out.fileHandleForReading.readDataToEndOfFile())
        errData.append(err.fileHandleForReading.readDataToEndOfFile())
        return Result(status: p.terminationStatus, out: String(decoding: outData, as: UTF8.self), err: String(decoding: errData, as: UTF8.self))
    }
}

func fileSize(_ url: URL) -> Int64 {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
}

// MARK: - SFTP

/// SFTP through macOS's own `sftp`, sharing one SSH connection per server.
public final class SFTPFileSystem: RemoteFileSystem {
    public let location: RemoteLocation
    let password: String?
    let supportDir: URL
    /// The Orbit executable, which doubles as the SSH password helper (`Orbit --askpass`).
    let askpassTool: String

    public init(location: RemoteLocation, password: String?, supportDir: URL, askpassTool: String) {
        self.location = location
        self.password = password
        self.supportDir = supportDir
        self.askpassTool = askpassTool
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    var knownHosts: String { supportDir.appendingPathComponent("known_hosts").path }

    func sshOptions() -> [String] {
        var o = ["-o", "ControlMaster=auto", "-o", "ControlPath=\(supportDir.path)/cm-%C", "-o", "ControlPersist=600",
                 "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=\(NSHomeDirectory())/.ssh/known_hosts \(knownHosts)",
                 "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=20"]
        switch location.auth {
        case .privateKey: o += ["-i", (location.keyPath as NSString).expandingTildeInPath, "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes"]
        case .agent: o += ["-o", "BatchMode=yes"]
        case .password: o += ["-o", "PreferredAuthentications=keyboard-interactive,password", "-o", "NumberOfPasswordPrompts=1"]
        default: break
        }
        return o
    }

    var env: [String: String] {
        guard location.auth == .password, let password else { return [:] }
        return ["SSH_ASKPASS": askpassTool, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0", "ORBIT_ASKPASS_SECRET": password]
    }

    var target: String { (location.user.isEmpty ? "" : location.user + "@") + location.host }

    static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    @discardableResult
    func batch(_ commands: [String], tick: (() -> Bool)? = nil) throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-sftp-\(UUID().uuidString)")
        try commands.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let r = try Tool.run("/usr/bin/sftp", ["-q", "-b", file.path, "-P", String(location.effectivePort)] + sshOptions() + [target], env: env, tick: tick)
        if r.status != 0 { throw classify(r.err.isEmpty ? r.out : r.err) }
        return r.out
    }

    func classify(_ message: String) -> Error {
        let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if m.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") { return RemoteError.hostKeyChanged(location.host) }
        if m.contains("Host key verification failed") || m.contains("No ED25519 host key is known") || m.contains("host key is known") {
            if let (fp, lines) = try? scanHostKey() { return RemoteError.unknownHost(host: location.host, fingerprint: fp, keyLines: lines) }
        }
        if m.contains("Permission denied") || m.contains("Authentication failed") { return RemoteError.authentication(m.components(separatedBy: "\n").last ?? m) }
        let lines = m.components(separatedBy: "\n").filter { !$0.hasPrefix("sftp>") && !$0.isEmpty }
        return RemoteError.failed(lines.last ?? "The server didn't respond.")
    }

    /// The server's key and fingerprint, for asking whether to trust it.
    public func scanHostKey() throws -> (String, String) {
        let r = try Tool.run("/usr/bin/ssh-keyscan", ["-T", "8", "-p", String(location.effectivePort), location.host])
        let lines = r.out.split(separator: "\n").filter { !$0.hasPrefix("#") }.joined(separator: "\n")
        guard !lines.isEmpty else { throw RemoteError.failed("Couldn't reach \(location.host).") }
        let fp = try Tool.run("/usr/bin/ssh-keygen", ["-lf", "-"], stdin: lines + "\n")
        let pick = fp.out.split(separator: "\n").first { $0.contains("ED25519") } ?? fp.out.split(separator: "\n").first ?? ""
        let parts = pick.split(separator: " ")
        return (parts.count > 1 ? String(parts[1]) : String(pick), lines)
    }

    /// Remembers a server's key after the user said to trust it.
    public func trust(keyLines: String) throws {
        let h = FileHandle(forWritingAtPath: knownHosts) ?? {
            FileManager.default.createFile(atPath: knownHosts, contents: nil, attributes: [.posixPermissions: 0o600])
            return FileHandle(forWritingAtPath: knownHosts)!
        }()
        h.seekToEndOfFile()
        h.write(Data((keyLines + "\n").utf8))
        try h.close()
    }

    func remotePath(_ url: URL) -> String { url.path.isEmpty ? "/" : url.path }

    public func list(_ url: URL) throws -> [FileItem] {
        let out = try batch(["ls -la \(Self.quote(remotePath(url)))"])
        return out.split(separator: "\n").compactMap { line -> FileItem? in
            let l = String(line)
            if l.hasPrefix("sftp>") { return nil }
            guard let p = ListingParser.unixLine(l) else { return nil }
            let name = (p.name as NSString).lastPathComponent
            return ListingParser.item(url.appendingPathComponent(name, isDirectory: p.isDir), name: name, isDir: p.isDir, size: p.size, modified: p.date, mode: p.mode)
        }
    }

    public func stat(_ url: URL) throws -> FileItem? {
        let path = remotePath(url)
        if path == "/" { return ListingParser.item(url, name: "/", isDir: true, size: 0, modified: nil) }
        let parent = url.deletingLastPathComponent()
        return try list(parent).first { $0.name == url.lastPathComponent }
    }

    public func download(_ url: URL, to local: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws {
        let cmd = offset > 0 ? "reget" : "get"
        if offset == 0 { try? FileManager.default.removeItem(at: local) }
        try batch(["\(cmd) \(Self.quote(remotePath(url))) \(Self.quote(local.path))"]) { progress(fileSize(local)) }
    }

    public func upload(_ local: URL, to url: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws {
        let cmd = offset > 0 ? "reput" : "put"
        let total = fileSize(local)
        try batch(["\(cmd) \(Self.quote(local.path)) \(Self.quote(remotePath(url)))"]) { progress(offset) }
        _ = progress(total)
    }

    public func makeDirectory(_ url: URL) throws { try batch(["mkdir \(Self.quote(remotePath(url)))"]) }
    public func remove(_ url: URL, isDirectory: Bool) throws { try batch(["\(isDirectory ? "rmdir" : "rm") \(Self.quote(remotePath(url)))"]) }
    public func rename(_ from: URL, to: URL) throws { try batch(["rename \(Self.quote(remotePath(from))) \(Self.quote(remotePath(to)))"]) }

    /// Runs a trivial command to check the login (and to start the shared connection).
    public func connect() throws { _ = try batch(["pwd"]) }
}

// MARK: - FTP / FTPS

/// FTP and FTPS through macOS's `curl`.
public final class FTPFileSystem: RemoteFileSystem {
    public let location: RemoteLocation
    let password: String?

    public init(location: RemoteLocation, password: String?) { self.location = location; self.password = password }

    func baseURL(_ path: String, dir: Bool = false) -> String {
        let scheme = location.kind == .ftps && location.ftpsImplicit ? "ftps" : "ftp"
        var p = path.isEmpty ? "/" : path
        if dir, !p.hasSuffix("/") { p += "/" }
        let enc = p.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p
        return "\(scheme)://\(location.host):\(location.effectivePort)\(enc)"
    }

    var config: String {
        var c = "silent\nshow-error\nconnect-timeout = 15\n"
        let u = location.user.isEmpty ? "anonymous" : location.user
        let pw = password ?? (location.user.isEmpty ? "orbit@" : "")
        c += "user = \"\(u.replacingOccurrences(of: "\"", with: "\\\"")):\(pw.replacingOccurrences(of: "\"", with: "\\\""))\"\n"
        if location.kind == .ftps {
            if !location.ftpsImplicit { c += "ssl-reqd\n" }
            if !location.pinnedKey.isEmpty { c += "insecure\npinnedpubkey = \"sha256//\(location.pinnedKey)\"\n" }
        }
        if location.ftpActive { c += "ftp-port = -\n" }
        return c
    }

    func curl(_ args: [String], tick: (() -> Bool)? = nil) throws -> String {
        let r = try Tool.run("/usr/bin/curl", ["-K", "-"] + args, stdin: config, tick: tick)
        if r.status != 0 {
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if r.status == 67 { throw RemoteError.authentication(msg) }
            if r.status == 60 || r.status == 90 || r.status == 35 || r.status == 51 {
                if let pin = try? FTPFileSystem.certificatePin(host: location.host, port: location.effectivePort, starttls: !location.ftpsImplicit) {
                    throw RemoteError.untrustedCertificate(host: location.host, pin: pin)
                }
            }
            throw RemoteError.failed(msg.isEmpty ? "curl exited with \(r.status)" : msg.replacingOccurrences(of: "curl: ", with: ""))
        }
        return r.out
    }

    /// SHA-256 of the server certificate's public key, for trust-on-first-use.
    public static func certificatePin(host: String, port: Int, starttls: Bool) throws -> String {
        var args = ["s_client", "-connect", "\(host):\(port)", "-servername", host, "-showcerts"]
        if starttls { args += ["-starttls", "ftp"] }
        let r = try Tool.run("/usr/bin/openssl", args, stdin: "")
        guard let b = r.out.range(of: "-----BEGIN CERTIFICATE-----"), let e = r.out.range(of: "-----END CERTIFICATE-----", range: b.upperBound..<r.out.endIndex) else {
            throw RemoteError.failed("No certificate from \(host).")
        }
        let pem = String(r.out[b.lowerBound..<e.upperBound])
        let pub = try Tool.run("/usr/bin/openssl", ["x509", "-pubkey", "-noout"], stdin: pem)
        let der = try Tool.run("/bin/sh", ["-c", "/usr/bin/openssl pkey -pubin -outform der | /usr/bin/openssl dgst -sha256 -binary | /usr/bin/base64"], stdin: pub.out)
        let pin = der.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pin.isEmpty else { throw RemoteError.failed("Couldn't read \(host)'s certificate.") }
        return pin
    }

    public func list(_ url: URL) throws -> [FileItem] {
        let path = url.path
        var out = (try? curl(["-X", "MLSD", baseURL(path, dir: true)])) ?? ""
        var items: [FileItem] = out.split(whereSeparator: \.isNewline).compactMap { line in
            guard let p = ListingParser.mlsdLine(String(line)) else { return nil }
            return ListingParser.item(url.appendingPathComponent(p.name, isDirectory: p.isDir), name: p.name, isDir: p.isDir, size: p.size, modified: p.date)
        }
        if items.isEmpty {
            out = try curl([baseURL(path, dir: true)])
            items = out.split(whereSeparator: \.isNewline).compactMap { line in
                guard let p = ListingParser.unixLine(String(line)) else { return nil }
                return ListingParser.item(url.appendingPathComponent(p.name, isDirectory: p.isDir), name: p.name, isDir: p.isDir, size: p.size, modified: p.date, mode: p.mode)
            }
        }
        return items
    }

    public func stat(_ url: URL) throws -> FileItem? {
        if url.path == "/" || url.path.isEmpty { return ListingParser.item(url, name: "/", isDir: true, size: 0, modified: nil) }
        return try list(url.deletingLastPathComponent()).first { $0.name == url.lastPathComponent }
    }

    public func download(_ url: URL, to local: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws {
        if offset == 0 { try? FileManager.default.removeItem(at: local) }
        var args = ["-o", local.path]
        if offset > 0 { args += ["-C", String(offset)] }
        _ = try curl(args + [baseURL(url.path)]) { progress(fileSize(local)) }
    }

    public func upload(_ local: URL, to url: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws {
        var args = ["-T", local.path]
        if offset > 0 { args += ["-C", "-"] }
        _ = try curl(args + [baseURL(url.path)]) { progress(offset) }
        _ = progress(fileSize(local))
    }

    func command(_ cmds: [String]) throws {
        var args: [String] = []
        for c in cmds { args += ["-Q", c] }
        _ = try curl(args + ["--list-only", "-o", "/dev/null", baseURL("/", dir: true)])
    }

    public func makeDirectory(_ url: URL) throws { try command(["MKD \(url.path)"]) }
    public func remove(_ url: URL, isDirectory: Bool) throws { try command([(isDirectory ? "RMD " : "DELE ") + url.path]) }
    public func rename(_ from: URL, to: URL) throws { try command(["RNFR \(from.path)", "RNTO \(to.path)"]) }
    public func connect() throws { _ = try list(URL(string: "ftp://\(location.host)/")!) }
}

// MARK: - WebDAV

public final class WebDAVFileSystem: NSObject, RemoteFileSystem, URLSessionDataDelegate, URLSessionTaskDelegate {
    public let location: RemoteLocation
    let secret: String?
    private var session: URLSession!
    /// SHA-256 of a certificate the user chose to trust.
    public var pinnedCertificate: String?

    public init(location: RemoteLocation, secret: String?) {
        self.location = location
        self.secret = secret
        pinnedCertificate = location.pinnedKey.isEmpty ? nil : location.pinnedKey
        super.init()
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    }

    func httpURL(_ url: URL) -> URL {
        var c = URLComponents()
        c.scheme = location.webdavHTTPS ? "https" : "http"
        c.host = location.host
        c.port = location.port
        c.path = url.path.isEmpty ? "/" : url.path
        return c.url!
    }

    func request(_ url: URL, method: String, depth: String? = nil, body: Data? = nil, headers: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: httpURL(url))
        r.httpMethod = method
        r.timeoutInterval = 30
        if let depth { r.setValue(depth, forHTTPHeaderField: "Depth") }
        if let body { r.httpBody = body; r.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        switch location.auth {
        case .password:
            let token = Data("\(location.user):\(secret ?? "")".utf8).base64EncodedString()
            r.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        case .token: r.setValue("Bearer \(secret ?? "")", forHTTPHeaderField: "Authorization")
        default: break
        }
        return r
    }

    private var lastServerPin: String?

    func send(_ req: URLRequest, ok: Set<Int> = [200, 201, 204, 207]) throws -> (Data, HTTPURLResponse) {
        let sem = DispatchSemaphore(value: 0)
        var result: (Data?, URLResponse?, Error?)
        session.dataTask(with: req) { d, r, e in result = (d, r, e); sem.signal() }.resume()
        sem.wait()
        if let e = result.2 {
            if let pin = lastServerPin, (e as NSError).code == NSURLErrorServerCertificateUntrusted || (e as NSError).code == NSURLErrorCancelled {
                throw RemoteError.untrustedCertificate(host: location.host, pin: pin)
            }
            throw RemoteError.failed(e.localizedDescription)
        }
        guard let http = result.1 as? HTTPURLResponse else { throw RemoteError.failed("No response from \(location.host).") }
        if http.statusCode == 401 || http.statusCode == 403 { throw RemoteError.authentication("HTTP \(http.statusCode)") }
        guard ok.contains(http.statusCode) else { throw RemoteError.failed("The server answered \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode)).") }
        return (result.0 ?? Data(), http)
    }

    static let propfindBody = Data("""
    <?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:creationdate/></d:prop></d:propfind>
    """.utf8)

    public func list(_ url: URL) throws -> [FileItem] {
        let (data, _) = try send(request(url, method: "PROPFIND", depth: "1", body: Self.propfindBody))
        let selfPath = httpURL(url).path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return DAVParser.parse(data).compactMap { e -> FileItem? in
            let path = (e.href.removingPercentEncoding ?? e.href)
            let p = (URL(string: e.href)?.path ?? path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard p != selfPath else { return nil }
            let name = (p as NSString).lastPathComponent
            guard !name.isEmpty else { return nil }
            return ListingParser.item(url.appendingPathComponent(name, isDirectory: e.isCollection), name: name, isDir: e.isCollection,
                                      size: e.length, modified: e.modified)
        }
    }

    public func stat(_ url: URL) throws -> FileItem? {
        let (data, _) = try send(request(url, method: "PROPFIND", depth: "0", body: Self.propfindBody), ok: [207, 200, 404])
        guard let e = DAVParser.parse(data).first else { return nil }
        let name = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
        return ListingParser.item(url, name: name, isDir: e.isCollection, size: e.length, modified: e.modified)
    }

    // Streaming downloads and uploads with progress.
    private final class Transfer {
        var handle: FileHandle?
        var written: Int64 = 0
        var progress: (Int64) -> Bool
        var error: Error?
        var status = 0
        let done = DispatchSemaphore(value: 0)
        init(progress: @escaping (Int64) -> Bool) { self.progress = progress }
    }
    private var transfers: [Int: Transfer] = [:]
    private let lock = NSLock()

    public func download(_ url: URL, to local: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws {
        if offset == 0 { FileManager.default.createFile(atPath: local.path, contents: nil) }
        let t = Transfer(progress: progress)
        t.handle = try FileHandle(forWritingTo: local)
        t.handle?.seekToEndOfFile()
        t.written = offset
        var req = request(url, method: "GET")
        if offset > 0 { req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: req)
        lock.lock(); transfers[task.taskIdentifier] = t; lock.unlock()
        task.resume()
        t.done.wait()
        try? t.handle?.close()
        if let e = t.error { throw e }
        if offset > 0, t.status == 200 {
            // The server ignored the range: it sent the whole file, so start over.
            try download(url, to: local, offset: 0, progress: progress)
        }
    }

    public func upload(_ local: URL, to url: URL, offset: Int64, progress: @escaping (Int64) -> Bool) throws {
        let t = Transfer(progress: progress)
        let task = session.uploadTask(with: request(url, method: "PUT"), fromFile: local)
        lock.lock(); transfers[task.taskIdentifier] = t; lock.unlock()
        task.resume()
        t.done.wait()
        if let e = t.error { throw e }
        guard [200, 201, 204].contains(t.status) else { throw RemoteError.failed("Upload failed (HTTP \(t.status)).") }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); let t = transfers[dataTask.taskIdentifier]; lock.unlock()
        guard let t else { return }
        if let http = dataTask.response as? HTTPURLResponse { t.status = http.statusCode }
        if t.status == 200 || t.status == 206 { t.handle?.write(data); t.written += Int64(data.count) }
        if !t.progress(t.written) { dataTask.cancel() }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock(); let t = transfers[task.taskIdentifier]; lock.unlock()
        if let t, !t.progress(totalBytesSent) { task.cancel() }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let t = transfers.removeValue(forKey: task.taskIdentifier); lock.unlock()
        guard let t else { return }
        if let http = task.response as? HTTPURLResponse { t.status = http.statusCode }
        if let error, (error as NSError).code != NSURLErrorCancelled { t.error = RemoteError.failed(error.localizedDescription) }
        if t.status == 401 || t.status == 403 { t.error = RemoteError.authentication("HTTP \(t.status)") }
        else if t.status >= 400, t.error == nil { t.error = RemoteError.failed("HTTP \(t.status)") }
        t.done.signal()
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust {
            var err: CFError?
            let pin = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first.map {
                Data(SHA256.hash(data: SecCertificateCopyData($0) as Data)).base64EncodedString()
            }
            lastServerPin = pin
            if SecTrustEvaluateWithError(trust, &err) { completionHandler(.useCredential, URLCredential(trust: trust)); return }
            if let pin, pin == pinnedCertificate { completionHandler(.useCredential, URLCredential(trust: trust)); return }
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        if space.authenticationMethod == NSURLAuthenticationMethodHTTPDigest, location.auth == .password, challenge.previousFailureCount == 0 {
            completionHandler(.useCredential, URLCredential(user: location.user, password: secret ?? "", persistence: .forSession))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    public func makeDirectory(_ url: URL) throws { _ = try send(request(url, method: "MKCOL"), ok: [200, 201, 204]) }
    public func remove(_ url: URL, isDirectory: Bool) throws { _ = try send(request(url, method: "DELETE"), ok: [200, 202, 204]) }
    public func rename(_ from: URL, to: URL) throws {
        _ = try send(request(from, method: "MOVE", headers: ["Destination": httpURL(to).absoluteString, "Overwrite": "T"]), ok: [200, 201, 204])
    }
    public func connect() throws { _ = try list(location.rootURL) }
}

/// Reads a WebDAV multistatus reply.
public enum DAVParser {
    public struct Entry { public var href = ""; public var isCollection = false; public var length: Int64 = 0; public var modified: Date? }

    public static func parse(_ data: Data) -> [Entry] {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        p.delegate = d
        p.parse()
        return d.entries
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var entries: [Entry] = []
        var cur: Entry?
        var text = ""
        static let rfc1123: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "GMT")
            f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return f
        }()

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            if name == "response" { cur = Entry() }
            if name == "collection" { cur?.isCollection = true }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "href": if cur?.href.isEmpty == true { cur?.href = t }
            case "getcontentlength": cur?.length = Int64(t) ?? 0
            case "getlastmodified": cur?.modified = Self.rfc1123.date(from: t)
            case "response": if let c = cur { entries.append(c) }; cur = nil
            default: break
            }
            text = ""
        }
    }
}
