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

    private let directory = URL.applicationSupportDirectory.appending(path: "Documents", directoryHint: .isDirectory)
    private let session = URLSession.uncached()
    private let clones = CloneIndex.shared

    /// Never touches the network.
    func cached(_ url: URL) -> StoredDocument? {
        if let cloned = clones.document(for: url) { return cloned }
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
        let list = (downloads() + clones.allFiles()).sorted { $0.fetchedAt > $1.fetchedAt }
        savedList = list
        return list
    }

    /// A clone's or folder's files changed.
    func clonesChanged() async {
        savedList = nil
        await FileTextCache.shared.forgetAll()
    }

    /// The files downloaded one by one.
    private func downloads() -> [DocumentMetadata] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(DocumentMetadata.self, from: Data(contentsOf: $0)) }
    }

    func deleteDownloads(under prefix: String) {
        for file in downloads() where file.url.absoluteString.hasPrefix(prefix) {
            let paths = paths(for: file.url)
            try? FileManager.default.removeItem(at: paths.metadata)
            try? FileManager.default.removeItem(at: paths.data)
        }
        savedList = nil
    }

    private var savedList: [DocumentMetadata]?

    /// Not a clone's files.
    func downloadedBytes(under prefix: String) -> Int64 {
        downloads().filter { $0.url.absoluteString.hasPrefix(prefix) }.reduce(0) { bytes, file in
            let size = try? paths(for: file.url).data.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            return bytes + Int64(size?.totalFileAllocatedSize ?? 0)
        }
    }

    /// Asks the server first whether a saved copy changed. On failure that copy is left as it is.
    func fetch(_ url: URL) async throws {
        // A cloned file is as current as its checkout. One that isn't there is gone from the project.
        if clones.document(for: url) != nil { return }
        if clones.location(of: url) != nil { throw DocumentStoreError.notInProject }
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

        let (data, response) = try await GitHubAuth.shared.data(for: request, with: session)
        guard let http = response as? HTTPURLResponse else { throw DocumentStoreError.notHTTP }

        switch http.statusCode {
        case 304:
            return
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
        default:
            throw DocumentStoreError.badStatus(http.statusCode)
        }
    }

    // MARK: - Disk

    private func save(_ data: Data, metadata: DocumentMetadata, for url: URL) throws {
        savedList = nil
        try directory.createFolder()
        let paths = paths(for: url)
        try data.write(to: paths.data, options: .atomic)
        try JSONEncoder().encode(metadata).write(to: paths.metadata, options: .atomic)
    }

    private func paths(for url: URL) -> (data: URL, metadata: URL) {
        let name = url.absoluteString.hash(bytes: 32)
        return (directory.appending(path: name + ".data"),
                directory.appending(path: name + ".json"))
    }
}
