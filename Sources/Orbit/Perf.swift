import AppKit

/// Timings for tuning: `ORBIT_PERF=1` prints them to stderr; otherwise nothing is measured.
enum Perf {
    static let on = ProcessInfo.processInfo.environment["ORBIT_PERF"] != nil
    private static let start = CACurrentMediaTime()

    static func log(_ s: @autoclosure () -> String) {
        guard on else { return }
        FileHandle.standardError.write(Data(String(format: "[perf %7.3f] %@\n", CACurrentMediaTime() - start, s()).utf8))
    }

    @discardableResult
    static func time<T>(_ label: String, _ f: () throws -> T) rethrows -> T {
        guard on else { return try f() }
        let t = CACurrentMediaTime()
        defer { log(String(format: "%@: %.1f ms", label, (CACurrentMediaTime() - t) * 1000)) }
        return try f()
    }
}
