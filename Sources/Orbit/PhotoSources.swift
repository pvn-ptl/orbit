import AppKit
import ImageCaptureCore
import OrbitCore

extension Notification.Name {
    static let orbitPhotoSourcesChanged = Notification.Name("OrbitPhotoSourcesChanged")
}

/// Somewhere photos come from: a memory card (SD, CFexpress, a camera in card-reader mode), a camera over USB, or a folder.
struct PhotoSource: Equatable {
    enum Kind: Equatable { case card, camera, folder }
    var kind: Kind
    var name: String
    var root: URL
    /// The folders to read: DCIM and friends on a card, the folder itself otherwise.
    var mediaRoots: [URL]
    /// Stable across mounts: the volume UUID for a card, the path for a folder, the serial for a camera.
    var id: String
    var capacity: Int64?
    var available: Int64?

    var symbol: String {
        switch kind {
        case .card: return "sdcard.fill"
        case .camera: return "camera.fill"
        case .folder: return "folder.fill"
        }
    }

    static func folder(_ u: URL) -> PhotoSource {
        PhotoSource(kind: .folder, name: FileManager.default.displayName(atPath: u.path), root: u, mediaRoots: [u], id: "folder:" + u.path)
    }

    /// A card when the volume has a DCIM folder or another camera layout.
    static func card(at volume: URL) -> PhotoSource? {
        let fm = FileManager.default
        let roots = PhotoTypes.cardFolders.map { volume.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
        guard !roots.isEmpty else { return nil }
        let v = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        return PhotoSource(kind: .card, name: v?.volumeName ?? volume.lastPathComponent, root: volume, mediaRoots: roots,
                           id: "card:" + (v?.volumeUUIDString ?? volume.path), capacity: v?.volumeTotalCapacity.map(Int64.init),
                           available: v?.volumeAvailableCapacity.map(Int64.init))
    }
}

/// Watches for cards and cameras being connected.
final class CardWatcher: NSObject, ICDeviceBrowserDelegate {
    static let shared = CardWatcher()
    private(set) var cards: [PhotoSource] = []
    private(set) var cameras: [ICCameraDevice] = []
    private let browser = ICDeviceBrowser()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        cards = Self.scanVolumes()
        let wc = NSWorkspace.shared.notificationCenter
        wc.addObserver(self, selector: #selector(mounted(_:)), name: NSWorkspace.didMountNotification, object: nil)
        wc.addObserver(self, selector: #selector(unmounted(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    static func scanVolumes() -> [PhotoSource] {
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsRemovableKey], options: [.skipHiddenVolumes]) ?? []
        return vols.filter { $0.path != "/" && $0.path.hasPrefix("/Volumes/") }.compactMap { PhotoSource.card(at: $0) }
    }

    @objc private func mounted(_ n: Notification) {
        guard let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        // Give the file system a moment to settle before reading the card.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, let card = PhotoSource.card(at: u), !self.cards.contains(where: { $0.root == u }) else { return }
            self.cards.append(card)
            NotificationCenter.default.post(name: .orbitPhotoSourcesChanged, object: nil)
            Haptics.shared.completed()
            if Settings.shared.openPhotoDeskForCards {
                PhotoDeskWindow.show(source: card)
            } else {
                ToastCenter.shared.show("“\(card.name)” is connected", symbol: "sdcard.fill", action: ("Open Photo Desk", { PhotoDeskWindow.show(source: card) }))
            }
        }
    }

    @objc private func unmounted(_ n: Notification) {
        guard let u = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        let before = cards.count
        cards.removeAll { $0.root.standardizedFileURL.path == u.standardizedFileURL.path }
        if cards.count != before { NotificationCenter.default.post(name: .orbitPhotoSourcesChanged, object: nil) }
    }

    // MARK: Cameras over USB (PTP)

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let cam = device as? ICCameraDevice else { return }
        cameras.append(cam)
        NotificationCenter.default.post(name: .orbitPhotoSourcesChanged, object: nil)
        if !moreComing {
            ToastCenter.shared.show("\(cam.name ?? "A camera") is connected", symbol: "camera.fill",
                                    action: ("Import…", { CameraImporter.start(cam) }))
        }
    }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        cameras.removeAll { $0 === device }
        NotificationCenter.default.post(name: .orbitPhotoSourcesChanged, object: nil)
    }
}

/// Copies everything from a camera connected over USB into a staging folder, then opens Photo Desk on it to cull and import.
final class CameraImporter: NSObject, ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate {
    private static var running: [CameraImporter] = []
    private let camera: ICCameraDevice
    private let dest: URL
    private var job: CameraJob?

    static func start(_ cam: ICCameraDevice) {
        let r = CameraImporter(cam)
        running.append(r)
        r.begin()
    }

    init(_ cam: ICCameraDevice) {
        camera = cam
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm"
        dest = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orbit Ingest", isDirectory: true)
            .appendingPathComponent("\(cam.name ?? "Camera") \(f.string(from: Date()))", isDirectory: true)
    }

    private func begin() {
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let j = CameraJob(name: camera.name ?? "Camera", to: dest)
        job = j
        JobManager.shared.add(j)
        camera.delegate = self
        camera.requestOpenSession()
    }

    private func finish(_ error: String?) {
        job?.finishedAt = Date()
        if let error { job?.failures = [TransferFailure(item: dest, reason: error)]; job?.state = .needsAttention }
        else { job?.state = .finished }
        camera.requestCloseSession()
        Self.running.removeAll { $0 === self }
        if error == nil { PhotoDeskWindow.show(source: .folder(dest)) }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        let files = device.mediaFiles?.compactMap { $0 as? ICCameraFile } ?? []
        guard !files.isEmpty else { finish("The camera has no photos or videos."); return }
        job?.totalItems = files.count
        job?.totalBytes = files.reduce(Int64(0)) { $0 + Int64($1.fileSize) }
        job?.state = .running
        for f in files {
            device.requestDownloadFile(f, options: [.downloadsDirectoryURL: dest, .overwrite: false, .sidecarFiles: true],
                                       downloadDelegate: self, didDownloadSelector: #selector(didDownloadFile(_:error:options:contextInfo:)), contextInfo: nil)
        }
    }

    func didDownloadFile(_ file: ICCameraFile, error: Error?, options: [String: Any] = [:], contextInfo: UnsafeMutableRawPointer?) {
        guard let j = job else { return }
        j.doneItems += 1
        j.doneBytes += Int64(file.fileSize)
        j.currentFile = file.name
        if let error { j.failures.append(TransferFailure(item: dest.appendingPathComponent(file.name ?? "?"), reason: error.localizedDescription)) }
        j.changed(force: false)
        if j.doneItems >= j.totalItems { finish(j.failures.isEmpty ? nil : "\(j.failures.count) files couldn't be copied") }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) { if let error { finish(error.localizedDescription) } }
    func didRemove(_ device: ICDevice) { finish("The camera was disconnected.") }
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

/// Camera downloads in the Job Manager.
final class CameraJob: Job {
    init(name: String, to: URL) {
        super.init()
        title = "Copying from \(name)"
        self.to = to
    }
    override var statusText: String {
        switch state {
        case .finished: "Copied \(doneItems) files — opening Photo Desk"
        case .needsAttention: failures.first?.reason ?? "Failed"
        default: "\(doneItems) of \(totalItems)" + (currentFile.map { " · \($0)" } ?? "")
        }
    }
}
