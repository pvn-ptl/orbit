import Foundation

// Reading Mole's output (https://github.com/tw93/mole, GPL-3.0). Orbit runs the `mo` command the user installed and reads
// what it prints; no Mole code is included in Orbit.

public enum MoleOutput {
    /// Mole prints sizes in decimal units: "2.67GB", "170.8MB", "4KB", "0B".
    public static func bytes(_ s: String) -> Int64? {
        let t = s.trimmingCharacters(in: .whitespaces).uppercased()
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("KB", 1e3), ("B", 1)]
        for (u, m) in units where t.hasSuffix(u) {
            guard let v = Double(t.dropLast(u.count).trimmingCharacters(in: .whitespaces)) else { return nil }
            return Int64((v * m).rounded())
        }
        return nil
    }

    /// Removes terminal color codes and spinner redraws.
    public static func plain(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "\r", with: "\n")
        return out
    }
}

/// `mo clean --dry-run`, read into sections and items.
public struct MoleCleanPreview: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var name: String
        public var detail: String
        public var bytes: Int64?
        /// "review" items (⊙) are only reported, not cleaned.
        public var reviewOnly: Bool
    }
    public struct Section: Equatable, Sendable {
        public var name: String
        public var items: [Item]
        public var bytes: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
    }
    public var sections: [Section] = []
    public var totalBytes: Int64?
    public var itemCount: Int?
    public var notes: [String] = []
    public var listFile: String?
    /// The keep list in force: "✓ Whitelist: 19 core patterns active" and the "↳ path" lines under it.
    public var keeping: [String] = []

    public static func parse(_ raw: String) -> MoleCleanPreview {
        var p = MoleCleanPreview()
        for line in MoleOutput.plain(raw).components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("➤ ") {
                p.sections.append(Section(name: String(t.dropFirst(2)), items: []))
            } else if t.hasPrefix("→ ") || t.hasPrefix("⊙ "), !p.sections.isEmpty {
                let review = t.hasPrefix("⊙")
                let body = String(t.dropFirst(2))
                let parts = body.components(separatedBy: " · ")
                let name = parts[0]
                var detail = parts.dropFirst().joined(separator: " · ")
                var bytes: Int64?
                // "27 items, 2.67GB dry" or "1.73GB dry"
                if let r = detail.range(of: #"([0-9.]+\s?[KMGT]?B)\s+dry"#, options: .regularExpression) {
                    let m = String(detail[r]).replacingOccurrences(of: "dry", with: "")
                    bytes = MoleOutput.bytes(m)
                    detail = detail.replacingOccurrences(of: " dry", with: "")
                }
                p.sections[p.sections.count - 1].items.append(Item(name: name, detail: detail, bytes: bytes, reviewOnly: review))
            } else if t.hasPrefix("Potential space:") {
                for f in t.components(separatedBy: "|") {
                    let kv = f.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
                    guard kv.count == 2 else { continue }
                    if kv[0] == "Potential space" { p.totalBytes = MoleOutput.bytes(kv[1]) }
                    if kv[0] == "Items" { p.itemCount = Int(kv[1]) }
                }
            } else if t.hasPrefix("Detailed file list:") {
                p.listFile = t.replacingOccurrences(of: "Detailed file list:", with: "").trimmingCharacters(in: .whitespaces)
            } else if t.hasPrefix("↳ ") {
                p.keeping.append(String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            } else if t.hasPrefix("◎ ") || t.hasPrefix("⚙ ") {
                p.notes.append(String(t.dropFirst(2)))
            }
        }
        p.sections.removeAll { $0.items.isEmpty }
        return p
    }
}

/// `mo uninstall --list`.
public struct MoleApp: Codable, Equatable, Sendable {
    public var name: String
    public var bundle_id: String?
    public var source: String?
    public var uninstall_name: String
    public var path: String
    public var size: String?
    public var bytes: Int64? { size.flatMap(MoleOutput.bytes) }

    public static func parseList(_ data: Data) -> [MoleApp] {
        (try? JSONDecoder().decode([MoleApp].self, from: data)) ?? []
    }
}

/// `mo analyze --json <path>`.
public struct MoleDiskReport: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var name: String
        public var path: String
        public var size: Int64
        public var is_dir: Bool
        public var last_access: String?
        public var scan_status: String?
    }
    public var path: String
    public var entries: [Entry]
    public var scan_status: String?

    public static func parse(_ data: Data) -> MoleDiskReport? { try? JSONDecoder().decode(MoleDiskReport.self, from: data) }
}

/// `mo status --json`: the parts Orbit shows.
public struct MoleStatus: Codable, Sendable {
    public struct Hardware: Codable, Sendable { public var model: String?; public var cpu_model: String?; public var total_ram: String?; public var os_version: String? }
    public struct CPU: Codable, Sendable { public var usage: Double; public var per_core: [Double]?; public var load1: Double?; public var core_count: Int? }
    public struct Memory: Codable, Sendable {
        public var used: Int64; public var total: Int64; public var used_percent: Double
        public var swap_used: Int64?; public var swap_total: Int64?; public var pressure: String?
    }
    public struct Disk: Codable, Sendable { public var mount: String; public var used: Int64; public var total: Int64; public var used_percent: Double; public var external: Bool? }
    public struct DiskIO: Codable, Sendable { public var read_rate: Double?; public var write_rate: Double? }
    public struct Net: Codable, Sendable { public var name: String; public var rx_rate_mbs: Double?; public var tx_rate_mbs: Double?; public var ip: String? }
    public struct Battery: Codable, Sendable { public var percent: Double?; public var status: String?; public var time_left: String?; public var health: String?; public var cycle_count: Int? }
    public struct Thermal: Codable, Sendable { public var cpu_temp: Double?; public var system_power: Double?; public var fan_speed: Double?; public var fan_count: Int? }
    public struct Proc: Codable, Sendable { public var pid: Int; public var name: String; public var cpu: Double; public var memory: Double?; public var memory_bytes: Int64? }

    public var uptime: String?
    public var procs: Int?
    public var health_score: Int?
    public var health_score_msg: String?
    public var hardware: Hardware?
    public var cpu: CPU?
    public var memory: Memory?
    public var disks: [Disk]?
    public var disk_io: DiskIO?
    public var network: [Net]?
    public var batteries: [Battery]?
    public var thermal: Thermal?
    public var top_processes: [Proc]?
    public var trash_size: Int64?

    public static func parse(_ data: Data) -> MoleStatus? { try? JSONDecoder().decode(MoleStatus.self, from: data) }
}
