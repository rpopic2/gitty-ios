import CryptoKit
import Foundation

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
    case updated(StoredDocument)
    /// HTTP 304.
    case notModified(StoredDocument)
}

nonisolated enum DocumentStoreError: LocalizedError, Equatable {
    case notHTTP
    case badStatus(Int)
    /// A clone's or folder's file that isn't there: never downloaded.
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

/// Keeps downloaded files (in Application Support, which iOS never purges) and only goes to the network
/// when asked. A cloned project's come from its clone (`CloneIndex`).
actor DocumentStore {
    static let shared = DocumentStore()

    static let defaultDirectory: URL = URL.applicationSupportDirectory
        .appending(path: "Documents", directoryHint: .isDirectory)

    private let directory: URL
    private let session: URLSession
    /// For private repositories. It decides which hosts get the token.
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
        // Our saved copy is the only cache.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: configuration, delegate: Usage.shared, delegateQueue: nil)
    }

    /// Never touches the network.
    func cached(_ url: URL) -> StoredDocument? {
        if let cloned = clones?.document(for: url) { return cloned }
        let paths = paths(for: url)
        guard let metadataBytes = try? Data(contentsOf: paths.metadata),
              let metadata = try? JSONDecoder().decode(DocumentMetadata.self, from: metadataBytes),
              let data = try? Data(contentsOf: paths.data, options: .mappedIfSafe)
        else { return nil }
        return StoredDocument(url: url, data: data, metadata: metadata)
    }

    /// Newest download first. Answered from memory after the first time.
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

    /// A clone's or folder's files changed.
    func clonesChanged() async {
        savedList = nil
        await FileTextCache.shared.forget()
    }

    /// The files downloaded one by one under `prefix`.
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

    private var savedList: [DocumentMetadata]?

    /// Not a clone's files.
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

    /// Asks the server first whether a saved copy changed. On failure that copy is left as it is.
    func fetch(_ url: URL) async throws -> FetchResult {
        // A cloned file is as current as its checkout. One that isn't there is gone from the project.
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
        var (data, response) = try await send(request, authorization: authorization)
        if authorization != nil, (response as? HTTPURLResponse)?.statusCode == 401 {
            // Revoked or expired: forget it and try once without it.
            await authorizer?.tokenRejected()
            (data, response) = try await send(request, authorization: nil)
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
            await FileTextCache.shared.forget(url)
            return .updated(StoredDocument(url: url, data: data, metadata: metadata))
        default:
            throw DocumentStoreError.badStatus(http.statusCode)
        }
    }

    private func send(_ request: URLRequest, authorization: String?) async throws -> (Data, URLResponse) {
        var request = request
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        return try await session.data(for: request)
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
        // They can be downloaded again: not in iCloud backups (Apple's guideline).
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
