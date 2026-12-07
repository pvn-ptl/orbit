import AppKit
import OrbitCore

extension Notification.Name {
    /// The job list or a job's progress changed.
    static let orbitJobsChanged = Notification.Name("OrbitJobsChanged")
}

/// Long work shown in the Job Manager: transfers, Calculate Size, Compress, searches.
class Job: NSObject {
    enum State: Equatable { case preparing, running, paused, cancelled, finished, needsAttention }

    let id = UUID()
    var title = ""
    /// Every top-level item, for the hover list.
    var items: [URL] = []
    var from: URL?
    var to: URL?
    var state: State = .preparing { didSet { changed() } }
    var totalBytes: Int64 = 0
    var doneBytes: Int64 = 0
    var totalItems = 0
    var doneItems = 0
    var currentFile: String?
    var bytesPerSecond: Double = 0
    var failures: [TransferFailure] = []
    var indeterminate = false
    let started = Date()
    var finishedAt: Date?
    /// Runs on the main thread when the job finishes, with what it produced.
    var onFinish: (([URL]) -> Void)?

    var isActive: Bool { state == .preparing || state == .running }
    var fraction: Double { totalBytes > 0 ? min(1, Double(doneBytes) / Double(totalBytes)) : (totalItems > 0 ? Double(doneItems) / Double(totalItems) : 0) }

    var canPause: Bool { false }
    var canResume: Bool { state == .paused || state == .cancelled }
    var canCancel: Bool { isActive || state == .paused }
    var canRetry: Bool { state == .needsAttention }
    var canDiscard: Bool { state == .cancelled || state == .needsAttention }
    /// Short status under the title.
    var statusText: String { "" }
    /// Whether quitting should ask first.
    var blocksQuit: Bool { isActive || state == .paused }

    func pause() {}
    func resume() {}
    func cancel() {}
    func retry() {}
    func discard() { JobManager.shared.remove(self) }

    private var lastPost = Date.distantPast
    func changed(force: Bool = true) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPost) > 0.1 else { return }
        lastPost = now
        if Thread.isMainThread { NotificationCenter.default.post(name: .orbitJobsChanged, object: self) }
        else { DispatchQueue.main.async { NotificationCenter.default.post(name: .orbitJobsChanged, object: self) } }
    }

    static func describe(_ verb: String, _ items: [URL]) -> String {
        guard let first = items.first else { return verb }
        let name = first.lastPathComponent
        return items.count == 1 ? "\(verb) “\(name)”" : "\(verb) “\(name)” and \(items.count - 1) more"
    }
}

/// Copies and moves, backed by `TransferEngine`.
final class TransferJob: Job {
    let op: TransferOp
    let engine: TransferEngine
    let control = TransferControl()
    private let queue = DispatchQueue(label: "orbit.transfer")
    private var lastSample = (Date(), Int64(0))

    init(op: TransferOp, sources: [URL], destination: URL) {
        self.op = op
        engine = TransferEngine(op: op, sources: sources, destination: destination)
        super.init()
        items = sources
        from = sources.first?.deletingLastPathComponent()
        to = destination
        title = Job.describe(op == .copy ? "Copying" : "Moving", sources)
        engine.deletion = Settings.shared.moveSourceDeletion
        engine.onProgress = { [weak self] p in self?.progress(p) }
        engine.resolve = { [weak self] q in self?.ask(q) ?? ConflictDecision(.abort) }
        engine.trash = { url in try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    }

    override var canPause: Bool { isActive }
    override var statusText: String {
        switch state {
        case .preparing: return "Preparing…"
        case .paused: return "Paused"
        case .cancelled: return "Stopped — resume to continue"
        case .needsAttention: return "\(failures.count) item\(failures.count == 1 ? "" : "s") need attention"
        case .finished: return putBackStarted ? "Stopped and put back" : (op == .copy ? "Copied" : "Moved")
        case .running:
            var parts: [String] = []
            if totalBytes > 0 { parts.append("\(SizeFormat.string(doneBytes, units: Settings.shared.sizeUnits)) of \(SizeFormat.string(totalBytes, units: Settings.shared.sizeUnits))") }
            if bytesPerSecond > 1 { parts.append("\(SizeFormat.string(Int64(bytesPerSecond), units: Settings.shared.sizeUnits))/s") }
            if let f = currentFile { parts.append(f) }
            return parts.joined(separator: " · ")
        }
    }

    func start() {
        state = .preparing
        control.reset()
        queue.async { [weak self] in
            guard let self else { return }
            let outcome = self.engine.run(control: self.control)
            DispatchQueue.main.async { self.ended(outcome) }
        }
    }

    private func progress(_ p: TransferProgress) {
        let now = Date()
        let dt = now.timeIntervalSince(lastSample.0)
        if dt > 0.5 {
            let rate = Double(p.doneBytes - lastSample.1) / dt
            bytesPerSecond = bytesPerSecond == 0 ? rate : bytesPerSecond * 0.6 + rate * 0.4
            lastSample = (now, p.doneBytes)
        }
        DispatchQueue.main.async {
            self.totalBytes = p.totalBytes
            self.doneBytes = p.doneBytes
            self.totalItems = p.totalItems
            self.doneItems = p.doneItems
            self.currentFile = p.currentFile
            if p.phase != .preparing, self.state == .preparing { self.state = .running }
            self.changed(force: false)
        }
    }

    private func ask(_ q: ConflictQuestion) -> ConflictDecision {
        let sem = DispatchSemaphore(value: 0)
        var answer = ConflictDecision(.abort)
        DispatchQueue.main.async {
            ConflictResolver.shared.ask(q, job: self) { d in answer = d; sem.signal() }
        }
        sem.wait()
        return answer
    }

    private func ended(_ outcome: TransferEngine.Outcome) {
        if putBackStarted { return }
        failures = engine.failures
        switch outcome {
        case .cancelled:
            state = .cancelled
        case .aborted, .finished:
            finishedAt = Date()
            state = failures.isEmpty ? .finished : .needsAttention
            if !failures.isEmpty {
                Haptics.shared.alert()
                ToastCenter.shared.show("\(failures.count) item\(failures.count == 1 ? "" : "s") couldn't be \(op == .copy ? "copied" : "moved")",
                                        style: .attention, action: ("Show", { JobManager.shared.reveal(self) }))
            } else if Date().timeIntervalSince(started) > 2 {
                Haptics.shared.completed()
            }
            let placed = engine.placed
            if !placed.isEmpty { UndoHistory.shared.recordTransfer(op, placed, job: self) }
            onFinish?(placed.map(\.dest))
        }
    }

    override func pause() { control.pause(); state = .paused }
    override func resume() {
        if state == .paused { control.resume(); state = .running } else { start() }
    }

    /// Something to put back: the transfer is running, paused or stopped, and has placed items.
    var canPutBack: Bool { (isActive || state == .paused || state == .cancelled) && !putBackStarted }
    private(set) var putBackStarted = false

    /// Stops the transfer and reverses what it already did: copies are removed, moved items go back where they were.
    func stopAndPutBack() {
        putBackStarted = true
        control.cancel()
        let e = engine
        queue.async { [weak self] in
            // The engine's loop has returned once this block runs (the same serial queue).
            e.discardPartials()
            let fm = FileManager.default
            var problems: [TransferFailure] = []
            for (src, dest) in e.placed.reversed() {
                do {
                    if fm.fileExists(atPath: src.path) { try fm.removeItem(at: dest) }
                    else { try fm.moveItem(at: dest, to: src) }
                } catch { problems.append(TransferFailure(item: dest, reason: error.localizedDescription)) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.failures = problems
                self.finishedAt = Date()
                self.state = problems.isEmpty ? .finished : .needsAttention
                ToastCenter.shared.show(problems.isEmpty ? "Stopped and put back \(e.placed.count) item\(e.placed.count == 1 ? "" : "s")"
                                                         : "Put back all but \(problems.count) item\(problems.count == 1 ? "" : "s")",
                                        style: problems.isEmpty ? .success : .attention, symbol: "arrow.uturn.backward.circle.fill")
            }
        }
    }
    override func cancel() { control.cancel(); if state == .paused { state = .cancelled } }
    override func retry() { failures = []; start() }
    override func discard() {
        let e = engine
        queue.async { e.discardPartials() }
        super.discard()
    }
}

/// Calculate Size: adds up folders and stores the totals for the Size column.
final class SizeJob: Job {
    private let control = TransferControl()

    init(folders: [URL]) {
        super.init()
        items = folders
        title = Job.describe("Calculating size of", folders)
        indeterminate = true
    }

    override var statusText: String {
        state == .finished ? "Done" : "\(doneItems) items · \(SizeFormat.string(doneBytes, units: Settings.shared.sizeUnits))"
    }

    func start() {
        state = .running
        let folders = items
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            for f in folders {
                var bytes: Int64 = 0
                if let e = FileManager.default.enumerator(at: f, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]) {
                    for case let u as URL in e {
                        if self.control.isCancelled { break }
                        if let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                            bytes += Int64(v.fileSize ?? 0)
                        }
                        self.doneItems += 1
                        if self.doneItems % 400 == 0 { self.doneBytes = bytes; self.changed(force: false) }
                    }
                }
                let total = bytes
                DispatchQueue.main.async {
                    SizeCache.shared.set(total, for: f)
                    self.doneBytes += total
                }
            }
            DispatchQueue.main.async {
                self.state = self.control.isCancelled ? .cancelled : .finished
                self.finishedAt = Date()
                self.onFinish?(folders)
            }
        }
    }

    override func cancel() { control.cancel() }
    override var canResume: Bool { false }
}

/// Folder sizes worked out by Calculate Size, shown in the Size column until the folder changes.
final class SizeCache {
    static let shared = SizeCache()
    private var sizes: [String: (Int64, Date?)] = [:]

    func set(_ bytes: Int64, for url: URL) {
        sizes[url.standardizedFileURL.path] = (bytes, (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
        NotificationCenter.default.post(name: .orbitSizesChanged, object: nil)
    }

    func size(for item: FileItem) -> Int64? {
        guard let s = sizes[item.url.standardizedFileURL.path] else { return nil }
        return s.1 == nil || s.1 == item.modified ? s.0 : nil
    }
}

extension Notification.Name {
    static let orbitSizesChanged = Notification.Name("OrbitSizesChanged")
}

/// Compress: a zip made with macOS's `ditto`.
final class CompressJob: Job {
    private var process: Process?
    let output: URL

    init(items: [URL], output: URL) {
        self.output = output
        super.init()
        self.items = items
        title = Job.describe("Compressing", items)
        to = output.deletingLastPathComponent()
        indeterminate = true
    }

    override var statusText: String {
        switch state {
        case .finished: "Made “\(output.lastPathComponent)”"
        case .cancelled: "Stopped"
        case .needsAttention: failures.first?.reason ?? "Failed"
        default: "Making “\(output.lastPathComponent)”…"
        }
    }

    func start() {
        state = .running
        let items = self.items, out = output
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // One item: ditto -c -k --keepParent. Several: stage them as links in a temp folder.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            var stage: URL?
            if items.count == 1 {
                p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", items[0].path, out.path]
            } else {
                let s = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-zip-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: s, withIntermediateDirectories: true)
                for i in items { try? FileManager.default.copyItem(at: i, to: s.appendingPathComponent(i.lastPathComponent)) }
                stage = s
                p.arguments = ["-c", "-k", "--sequesterRsrc", s.path, out.path]
            }
            let err = Pipe()
            p.standardError = err
            DispatchQueue.main.async { self?.process = p }
            do { try p.run(); p.waitUntilExit() } catch {}
            if let stage { try? FileManager.default.removeItem(at: stage) }
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.finishedAt = Date()
                if p.terminationReason == .uncaughtSignal {
                    try? FileManager.default.removeItem(at: out)
                    self.state = .cancelled
                } else if p.terminationStatus != 0 {
                    self.failures = [TransferFailure(item: out, reason: msg.isEmpty ? "ditto failed" : msg)]
                    self.state = .needsAttention
                } else {
                    self.state = .finished
                    UndoHistory.shared.record(.created(name: "Compress", urls: [out]))
                    self.onFinish?([out])
                }
            }
        }
    }

    override func cancel() { process?.terminate() }
    override var canResume: Bool { false }
    override var blocksQuit: Bool { isActive }
}

/// A search running in a pane, shown in the Job Manager with its counts and ×.
final class SearchJob: Job {
    let search: FolderSearch
    weak var pane: PaneController?

    init(search: FolderSearch, in folder: URL, text: String, pane: PaneController) {
        self.search = search
        self.pane = pane
        super.init()
        title = text.isEmpty ? "Searching “\(folder.lastPathComponent)”" : "Searching for “\(text)”"
        items = [folder]
        from = folder
        indeterminate = true
        state = .running
    }

    override var statusText: String {
        state == .finished ? "\(search.found) found in \(search.scanned) items" : "\(search.found) found · \(search.scanned) checked"
    }
    override func cancel() { search.cancel(); pane?.searchStopped() }
    override var canResume: Bool { false }
    override var blocksQuit: Bool { false }
}

final class JobManager {
    static let shared = JobManager()
    private(set) var jobs: [Job] = []

    func add(_ job: Job) {
        jobs.insert(job, at: 0)
        NotificationCenter.default.post(name: .orbitJobsChanged, object: nil)
    }

    func remove(_ job: Job) {
        jobs.removeAll { $0 === job }
        NotificationCenter.default.post(name: .orbitJobsChanged, object: nil)
    }

    func clearFinished() {
        jobs.removeAll { $0.state == .finished }
        NotificationCenter.default.post(name: .orbitJobsChanged, object: nil)
    }

    /// Overall progress of running work, 0…1, or nil when nothing runs.
    var overall: (fraction: Double, indeterminate: Bool)? {
        let running = jobs.filter { $0.isActive }
        guard !running.isEmpty else { return nil }
        let total = running.reduce(Int64(0)) { $0 + $1.totalBytes }
        let done = running.reduce(Int64(0)) { $0 + $1.doneBytes }
        if total > 0 { return (Double(done) / Double(total), false) }
        return (0, true)
    }

    var needsAttention: Bool { jobs.contains { $0.state == .needsAttention } }

    /// Opens the Job Manager in the front window with this job visible.
    func reveal(_ job: Job?) {
        (NSApp.keyWindow?.delegate as? BrowserWindowController ?? AppDelegate.shared?.windows.first)?.showJobs()
    }

    // MARK: Starting work

    @discardableResult
    func transfer(_ op: TransferOp, _ sources: [URL], to dest: URL, done: (([URL]) -> Void)? = nil) -> TransferJob? {
        let sources = sources.filter { !VFS.samePath($0, dest) }
        guard !sources.isEmpty else { return nil }
        let j = TransferJob(op: op, sources: sources, destination: dest)
        j.onFinish = done
        add(j)
        j.start()
        return j
    }

    /// Asks before quitting with work in flight. True means quit.
    func confirmQuit() -> Bool {
        let blocking = jobs.filter(\.blocksQuit)
        guard !blocking.isEmpty else { return true }
        let a = NSAlert()
        let transfers = blocking.filter { $0 is TransferJob && $0.isActive }
        let paused = blocking.filter { $0.state == .paused }
        if !transfers.isEmpty {
            a.messageText = transfers.count == 1 ? "A transfer is still running" : "\(transfers.count) transfers are still running"
            a.informativeText = "Quitting stops them. Files copied so far stay where they are."
            a.addButton(withTitle: "Keep Transferring")
        } else if !paused.isEmpty {
            a.messageText = "Some transfers are paused"
            a.informativeText = "Quitting cancels them."
            a.addButton(withTitle: "Cancel")
        } else {
            a.messageText = "Orbit is still working"
            a.informativeText = blocking.map(\.title).joined(separator: "\n")
            a.addButton(withTitle: "Keep Working")
        }
        a.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        guard a.runModal() == .alertSecondButtonReturn else { return false }
        for j in blocking { j.cancel() }
        return true
    }
}
