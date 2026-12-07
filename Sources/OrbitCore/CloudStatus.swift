import Foundation

/// Cloud state of an iCloud Drive or File Provider (Dropbox, Google Drive, OneDrive…) item.
public enum CloudStatus: String, Codable, Sendable {
    case downloaded, onlineOnly, downloading, uploading, conflict, error

    public init?(values v: URLResourceValues?) {
        guard let v, v.isUbiquitousItem == true else { return nil }
        if v.ubiquitousItemHasUnresolvedConflicts == true { self = .conflict; return }
        if v.ubiquitousItemUploadingError != nil || v.ubiquitousItemDownloadingError != nil { self = .error; return }
        if v.ubiquitousItemIsDownloading == true { self = .downloading; return }
        if v.ubiquitousItemIsUploading == true || v.ubiquitousItemIsUploaded == false { self = .uploading; return }
        if let s = v.ubiquitousItemDownloadingStatus, s == .notDownloaded { self = .onlineOnly; return }
        self = .downloaded
    }

    public var title: String {
        switch self {
        case .downloaded: "Downloaded"
        case .onlineOnly: "Online Only"
        case .downloading: "Downloading"
        case .uploading: "Uploading"
        case .conflict: "Conflict"
        case .error: "Error"
        }
    }

    /// Worst-first, for a folder summarising its contents.
    public var severity: Int {
        switch self {
        case .error: 5
        case .conflict: 4
        case .uploading: 3
        case .downloading: 2
        case .onlineOnly: 1
        case .downloaded: 0
        }
    }
}
