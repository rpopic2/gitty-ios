import CryptoKit
import Foundation

/// A downloaded file and what the server told us about it.
nonisolated struct StoredDocument: Sendable {
    let url: URL
    let data: Data
    let metadata: DocumentMetadata
}

nonisolated struct DocumentMetadata: Codable, Sendable, Equatable {
    var url: URL
    var etag: String?
    var lastModified: String?
    var contentType: String?
    var fetchedAt: Date
}

nonisolated enum FetchResult: Sendable {
    /// The server sent new bytes; they are saved and returned.
    case updated(StoredDocument)
    /// The server said the saved copy is still current (HTTP 304).
    case notModified(StoredDocument)
}

nonisolated enum DocumentStoreError: LocalizedError, Equatable {
    case notHTTP
    case badStatus(Int)
    /// A clone's or a folder's file that isn't there: read from disk only, never downloaded.
    case notInProject

    var errorDescription: String? {
        switch self {
        case .notHTTP:
            "The server sent an unexpected response."
        case .notInProject:
            "This file isn’t in the project any more: it was moved or deleted, or it’s on another branch."
        case .badStatus(let code):
            "The server responded with status \(code) (\(HTTPURLResponse.localizedString(forStatusCode: code)))."
        }
    }
}

/// Keeps downloaded files forever and only goes to the network when asked.
///
/// - Files live in Application Support, which iOS never purges (unlike Caches/tmp).
/// - Nothing here refreshes on its own: no timers, no launch checks, no HTTP cache.
/// - `fetch` is a conditional GET when a copy exists, so an unchanged file costs a 304.
/// - A cloned project's files (`CloneIndex`) come from its clone instead: they count as
///   saved, opening one never downloads it, and they can't be deleted one by one.
actor DocumentStore {
    static let shared = DocumentStore()

    static let defaultDirectory: URL = URL.applicationSupportDirectory
        .appending(path: "Documents", directoryHint: .isDirectory)

    private let directory: URL
    private let session: URLSession
    /// Adds the GitHub token to files from private repositories. It decides which hosts get it.
    private let authorizer: (any RequestAuthorizer)?
    private let clones: CloneIndex?
    private var directoryReady = false

    init(directory: URL = DocumentStore.defaultDirectory,
         configuration: URLSessionConfiguration = .ephemeral,
         authorizer: (any RequestAuthorizer)? = GitHubAuth.shared,
         clones: CloneIndex? = .shared) {
        self.directory = directory
        self.authorizer = authorizer
        self.clones = clones
        // Our saved copy is the only cache. Never let URLSession keep (or consult) another one.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: configuration)
    }

    /// The saved copy (or the cloned file), read from disk only. Never touches the network.
    func cached(_ url: URL) -> StoredDocument? {
        if let cloned = clones?.document(for: url) { return cloned }
        let paths = paths(for: url)
        guard let metadataBytes = try? Data(contentsOf: paths.metadata),
              let metadata = try? JSONDecoder().decode(DocumentMetadata.self, from: metadataBytes),
              let data = try? Data(contentsOf: paths.data, options: .mappedIfSafe)
        else { return nil }
        return StoredDocument(url: url, data: data, metadata: metadata)
    }

    /// What's saved on the device, newest download first. Reads the small metadata files the
    /// first time, then answers from memory: this store is the only thing that changes them.
    func savedDocuments() -> [DocumentMetadata] {
        if let savedList { return savedList }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let downloaded = files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(DocumentMetadata.self, from: Data(contentsOf: $0)) }
        let list = (downloaded + (clones?.allFiles() ?? [])).sorted { $0.fetchedAt > $1.fetchedAt }
        savedList = list
        return list
    }

    /// A project was cloned, switched or its clone deleted: its files changed.
    func clonesChanged() {
        savedList = nil
    }

    /// Deletes the files downloaded one by one under `prefix` (a project just cloned: its files
    /// come from the clone now).
    func deleteDownloads(under prefix: String) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let metadata = try? JSONDecoder().decode(DocumentMetadata.self, from: Data(contentsOf: file)),
                  metadata.url.absoluteString.hasPrefix(prefix)
            else { continue }
            let paths = paths(for: metadata.url)
            try? FileManager.default.removeItem(at: paths.metadata)
            try? FileManager.default.removeItem(at: paths.data)
        }
        savedList = nil
    }

    /// `savedDocuments()`, once read. Cleared whenever a saved copy changes.
    private var savedList: [DocumentMetadata]?

    /// Deletes the saved copy of `url`, if there is one. Opening it again downloads it. A
    /// cloned file stays: only deleting the clone removes it.
    func delete(_ url: URL) {
        guard clones?.location(of: url) == nil else { return }
        savedList = nil
        let paths = paths(for: url)
        try? FileManager.default.removeItem(at: paths.metadata)
        try? FileManager.default.removeItem(at: paths.data)
    }

    /// How many files are saved and how much space they take, for Settings.
    func storageUsage() -> (count: Int, bytes: Int64) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])) ?? []
        var count = 0
        var bytes: Int64 = 0
        for file in files {
            if file.pathExtension == "data" { count += 1 }
            let size = (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize
            bytes += Int64(size ?? 0)
        }
        return (count, bytes)
    }

    /// The space the files downloaded one by one under `prefix` (a project's) take; not a
    /// clone's files.
    func downloadedBytes(under prefix: String) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var bytes: Int64 = 0
        for file in files where file.pathExtension == "json" {
            guard let metadata = try? JSONDecoder().decode(DocumentMetadata.self, from: Data(contentsOf: file)),
                  metadata.url.absoluteString.hasPrefix(prefix)
            else { continue }
            let data = paths(for: metadata.url).data
            let size = (try? data.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize
            bytes += Int64(size ?? 0)
        }
        return bytes
    }

    /// Deletes every saved copy. Files download again when they're opened.
    func deleteAll() {
        savedList = nil
        try? FileManager.default.removeItem(at: directory)
        directoryReady = false
    }

    /// Downloads `url`. If a copy exists, asks the server whether it changed first.
    /// On any failure the saved copy is left untouched.
    ///
    /// - Parameter progress: called with the download fraction, or `nil` while the size is unknown.
    func fetch(_ url: URL, progress: (@Sendable (Double?) -> Void)? = nil) async throws -> FetchResult {
        // A cloned file is current as of the clone's checkout. One under a clone's (or a folder's)
        // address that isn't there is gone from the project: nothing to download it from.
        if let cloned = clones?.document(for: url) { return .notModified(cloned) }
        if clones?.location(of: url) != nil { throw DocumentStoreError.notInProject }
        let existing = cached(url)

        var request = URLRequest(url: url)
        if let existing {
            if let etag = existing.metadata.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = existing.metadata.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        let authorization = await authorizer?.authorization(for: url)
        var (data, response) = try await send(request, authorization: authorization, progress: progress)
        if authorization != nil, (response as? HTTPURLResponse)?.statusCode == 401 {
            // The token was revoked or expired: forget it and try once without it.
            await authorizer?.tokenRejected()
            (data, response) = try await send(request, authorization: nil, progress: progress)
        }
        guard let http = response as? HTTPURLResponse else { throw DocumentStoreError.notHTTP }

        switch http.statusCode {
        case 304:
            guard let existing else { throw DocumentStoreError.badStatus(304) }
            return .notModified(existing)
        case 200:
            let metadata = DocumentMetadata(
                url: url,
                etag: http.value(forHTTPHeaderField: "ETag"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                fetchedAt: .now
            )
            try save(data, metadata: metadata, for: url)
            return .updated(StoredDocument(url: url, data: data, metadata: metadata))
        default:
            throw DocumentStoreError.badStatus(http.statusCode)
        }
    }

    private func send(_ request: URLRequest, authorization: String?,
                      progress: (@Sendable (Double?) -> Void)?) async throws -> (Data, URLResponse) {
        var request = request
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        let delegate = progress.map(ProgressTaskDelegate.init(onProgress:))
        return try await session.data(for: request, delegate: delegate)
    }

    // MARK: - Disk

    private func save(_ data: Data, metadata: DocumentMetadata, for url: URL) throws {
        savedList = nil
        try ensureDirectory()
        let paths = paths(for: url)
        try data.write(to: paths.data, options: .atomic)
        try JSONEncoder().encode(metadata).write(to: paths.metadata, options: .atomic)
    }

    private func ensureDirectory() throws {
        guard !directoryReady else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Files can be downloaded again, so keep them out of iCloud backups (Apple's guideline).
        // This does not make them purgeable.
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        directoryReady = true
    }

    private func paths(for url: URL) -> (data: URL, metadata: URL) {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return (directory.appending(path: name + ".data"),
                directory.appending(path: name + ".json"))
    }
}

/// Reports a task's download progress through KVO on `URLSessionTask.progress`.
nonisolated private final class ProgressTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double?) -> Void
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?
    private var lastReported: Double?

    init(onProgress: @escaping @Sendable (Double?) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let observation = task.progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] progress, _ in
            let fraction = progress.totalUnitCount > 0 ? progress.fractionCompleted : nil
            self?.report(fraction)
        }
        lock.withLock { self.observation = observation }
    }

    /// Drops updates smaller than 2% so the main thread hears about only a handful per download.
    private func report(_ fraction: Double?) {
        let shouldReport: Bool = lock.withLock {
            switch (lastReported, fraction) {
            case (nil, nil):
                return false
            case (let last?, let new?) where new < 1 && abs(new - last) < 0.02:
                return false
            default:
                lastReported = fraction
                return true
            }
        }
        if shouldReport { onProgress(fraction) }
    }
}
