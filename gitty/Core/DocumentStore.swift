import Foundation

nonisolated struct StoredDocument: Sendable {
    let url: URL
    let data: Data
    let metadata: DocumentMetadata
}

nonisolated struct DocumentMetadata: Codable, Sendable, Equatable {
    let url: URL
    let fetchedAt: Date
}

/// Keeps downloaded files (in Application Support, which iOS never purges) and only goes to the network
/// when asked. A cloned project's come from its clone (`CloneIndex`).
actor DocumentStore {
    static let shared = DocumentStore()

    private let directory = URL.applicationSupportDirectory.appending(path: "Documents", directoryHint: .isDirectory)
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

    /// A clone's or folder's files changed.
    func clonesChanged() async {
        await FileTextCache.shared.forgetAll()
    }

    /// The files downloaded one by one, read from disk the first time.
    func downloads() -> [DocumentMetadata] {
        if let known { return known }
        let list = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(DocumentMetadata.self, from: Data(contentsOf: $0)) }
        known = list
        return list
    }

    private var known: [DocumentMetadata]?

    func deleteDownloads(under prefix: String) {
        for file in downloads() where file.url.absoluteString.hasPrefix(prefix) {
            let paths = paths(for: file.url)
            try? FileManager.default.removeItem(at: paths.metadata)
            try? FileManager.default.removeItem(at: paths.data)
        }
        known = nil
    }

    /// Not a clone's files.
    func downloadedBytes(under prefix: String) -> Int64 {
        downloads().filter { $0.url.absoluteString.hasPrefix(prefix) }.reduce(0) { bytes, file in
            let size = try? paths(for: file.url).data.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            return bytes + Int64(size?.totalFileAllocatedSize ?? 0)
        }
    }

    /// On failure a saved copy is left as it is.
    func fetch(_ url: URL) async throws {
        // A cloned file is as current as its checkout. One that isn't there is gone from the project.
        if clones.document(for: url) != nil { return }
        if clones.location(of: url) != nil { throw ProjectError.notInProject }
        try save(await ProjectStore.shared.data(at: url), for: url)
        await FileTextCache.shared.forget(url)
    }

    // MARK: - Disk

    private func save(_ data: Data, for url: URL) throws {
        known = nil
        try directory.createFolder()
        let paths = paths(for: url)
        try data.write(to: paths.data, options: .atomic)
        try JSONEncoder().encode(DocumentMetadata(url: url, fetchedAt: .now)).write(to: paths.metadata, options: .atomic)
    }

    private func paths(for url: URL) -> (data: URL, metadata: URL) {
        let name = url.absoluteString.hash(bytes: 32)
        return (directory.appending(path: name + ".data"),
                directory.appending(path: name + ".json"))
    }
}
