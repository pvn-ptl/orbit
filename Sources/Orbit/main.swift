import AppKit
import Foundation

// ssh runs Orbit as its SSH_ASKPASS helper: answer with the password Orbit handed it, and exit.
if let secret = ProcessInfo.processInfo.environment["ORBIT_ASKPASS_SECRET"] {
    FileHandle.standardOutput.write(Data((secret + "\n").utf8))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
