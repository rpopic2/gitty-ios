import CryptoKit
import Foundation

/// The symbols of a project's files, for the Code level and search. `listing` gives every file at once,
/// and `index` reads and parses a batch at a time (`CodeDocumentModel` drives it). Kept in memory and
/// saved on the device, a file per folder, so only changed files are parsed again.
actor ProjectSymbolIndex {
    static let shared = ProjectSymbolIndex()

    /// A file's entry (its `isIndexed` is false until its symbols are known) and its symbols, in file
    /// order.
    nonisolated struct FileSymbols: Sendable {
        let url: URL
        let file: CodeSymbol
        let symbols: [CodeSymbol]
        /// Another for each text the file has had. Not kept across launches.
        var version = 0
    }

    nonisolated enum Result: Sendable {
        case indexed(FileSymbols)
        /// It isn't listed.
        case notText(URL)
    }

    private struct Entry {
        let fetchedAt: Date
        let result: Result
    }

    private let store: DocumentStore
    private var cache: [URL: Entry] = [:]
    /// For `index`, a batch at a time.
    private var listed: [URL: DocumentMetadata] = [:]

    init(store: DocumentStore = .shared) {
        self.store = store
    }

    /// Its raw URL for the project's folder.
    static func prefix(of project: ProjectInfo) -> String? {
        let folder = project.folder ?? ""
        return project.rawURL(for: folder.isEmpty ? "" : folder + "/")?.absoluteString
    }

    /// No NUL bytes in its first few kilobytes, as `grep` and Git tell.
    nonisolated static func isText(_ data: Data) -> Bool {
        !data.prefix(8_000).contains(0)
    }

    /// By their extension.
    nonisolated static func isNeverText(_ path: String) -> Bool {
        neverText.contains((path as NSString).pathExtension.lowercased())
    }

    nonisolated private static let neverText: Set<String> = [
        "png", "jpg", "jpeg", "gif", "bmp", "ico", "icns", "webp", "tif", "tiff", "heic", "pdf", "zip", "gz", "tgz",
        "bz2", "xz", "7z", "rar", "tar", "jar", "a", "o", "so", "dylib", "dll", "exe", "bin", "class", "woff", "woff2",
        "ttf", "otf", "mp3", "mp4", "mov", "wav", "m4a", "aac", "psd", "sketch", "car", "pbxuser",
    ]

    /// The one with the most specific folder.
    static func project(containing url: URL, in projects: [ProjectInfo]) -> ProjectInfo? {
        let address = url.absoluteString
        return projects
            .compactMap { project in prefix(of: project).map { (project, $0) } }
            .filter { address.hasPrefix($0.1) }
            .max { $0.1.count < $1.1.count }?
            .0
    }

    // MARK: Listing and indexing

    /// The project's downloaded files that may be text and pass its filter, in path order, with the
    /// symbols known. Reads no file. A clone's stay in Git's order: sorting tens of thousands took
    /// seconds. `stale`: those that changed since they were indexed.
    func listing(in project: ProjectInfo, matching filter: FileFilter) async
        -> (files: [FileSymbols], stale: Set<URL>) {
        guard let prefix = Self.prefix(of: project) else { return ([], []) }
        func passes(_ metadata: DocumentMetadata) -> Bool {
            let address = metadata.url.absoluteString
            guard address.hasPrefix(prefix), !Self.isNeverText(address) else { return false }
            guard !filter.isEmpty else { return true }
            let relative = String(address.dropFirst(prefix.count))
            return filter.matches(relative.removingPercentEncoding ?? relative)
        }
        let files: [DocumentMetadata]
        if let clone = CloneIndex.shared.record(forProject: project.id) {
            files = CloneIndex.shared.files(of: clone).filter(passes)
        } else {
            files = await store.savedDocuments().filter(passes)
                .sorted { $0.url.absoluteString.localizedStandardCompare($1.url.absoluteString) == .orderedAscending }
        }
        listed = Dictionary(files.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        var stale: Set<URL> = []
        let found = files.compactMap { metadata -> FileSymbols? in
            guard let entry = cache[metadata.url] else { return Self.unindexed(metadata.url) }
            if entry.fetchedAt != metadata.fetchedAt { stale.insert(metadata.url) }
            switch entry.result {
            case .indexed(let file): return file
            case .notText: return nil
            }
        }
        return (found, stale)
    }

    nonisolated static func unindexed(_ url: URL) -> FileSymbols {
        let entry = CodeSymbol(id: 0, name: url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent,
                               kind: .file, range: NSRange(location: 0, length: 0), line: 1, preview: "",
                               fileURL: url, isIndexed: false)
        return FileSymbols(url: url, file: entry, symbols: [])
    }

    /// Reads and parses these files, or takes them from the saved index if they haven't changed. Stops
    /// early when cancelled.
    func index(_ urls: [URL], in project: ProjectInfo) async -> [Result] {
        guard let prefix = Self.prefix(of: project) else { return [] }
        var metadata: [URL: DocumentMetadata] = [:]
        for url in urls { metadata[url] = listed[url] }
        if metadata.count < urls.count {  // listed since (downloaded from its title, say)
            let wanted = Set(urls)
            for document in await store.savedDocuments() where wanted.contains(document.url) {
                metadata[document.url] = document
            }
        }
        // By path: the same file on another branch is known by it.
        func path(_ url: URL) -> String { String(url.absoluteString.dropFirst(prefix.count)) }
        var results: [Result] = []
        // A folder at a time, with its saved index.
        var byFolder: [String: [URL]] = [:]
        var order: [String] = []
        for url in urls {
            let folder = FolderGroup.path(of: url, scope: prefix)
            if byFolder[folder] == nil { order.append(folder) }
            byFolder[folder, default: []].append(url)
        }
        for folder in order {
            guard !Task.isCancelled else { break }
            let shardURL = Self.shardURL(projectID: project.id, folder: folder)
            var shard = openShard(shardURL)
            var changed = 0
            var toParse: [(url: URL, key: String)] = []
            for url in byFolder[folder] ?? [] {
                guard let meta = metadata[url] else { continue }  // deleted meanwhile
                let key = Self.freshnessKey(meta)
                if let cached = shard[path(url)], cached.key == key {
                    let result = cached.result(for: url)
                    cache[url] = Entry(fetchedAt: meta.fetchedAt, result: result)
                    results.append(result)
                } else {
                    toParse.append((url, key))
                }
            }
            let parsed = await parse(toParse.map(\.url))
            for (item, result) in zip(toParse, parsed) {
                guard var result, let meta = metadata[item.url] else { continue }
                if case .indexed(var file) = result {
                    file.version = item.key.hashValue
                    result = .indexed(file)
                }
                cache[item.url] = Entry(fetchedAt: meta.fetchedAt, result: result)
                shard[path(item.url)] = SavedFile(key: item.key, result: result)
                changed += 1
                results.append(result)
            }
            if changed > 0 { keep(shard, at: shardURL, changed: changed) }
        }
        return results
    }

    // A big folder is read in many batches: its saved index stays open between them, as it's rewritten
    // whole.
    private var openShards: [URL: [String: SavedFile]] = [:]
    private var shardOrder: [URL] = []
    private var unsavedFiles: [URL: Int] = [:]

    private func openShard(_ url: URL) -> [String: SavedFile] {
        if let shard = openShards[url] { return shard }
        let shard = Self.loadShard(url)
        openShards[url] = shard
        shardOrder.append(url)
        while shardOrder.count > 6 {
            let oldest = shardOrder.removeFirst()
            if unsavedFiles[oldest] != nil, let old = openShards[oldest] { Self.saveShard(old, to: oldest) }
            unsavedFiles[oldest] = nil
            openShards[oldest] = nil
        }
        return shard
    }

    private func keep(_ shard: [String: SavedFile], at url: URL, changed: Int) {
        openShards[url] = shard
        let unsaved = unsavedFiles[url, default: 0] + changed
        if unsaved >= 400 {
            Self.saveShard(shard, to: url)
            unsavedFiles[url] = nil
        } else {
            unsavedFiles[url] = unsaved
        }
    }

    func saveIndex() {
        for (url, _) in unsavedFiles {
            if let shard = openShards[url] { Self.saveShard(shard, to: url) }
        }
        unsavedFiles = [:]
    }

    /// Side by side, off this actor.
    private func parse(_ urls: [URL]) async -> [Result?] {
        guard !urls.isEmpty else { return [] }
        let width = max(2, ProcessInfo.processInfo.activeProcessorCount)
        var results = [Result?](repeating: nil, count: urls.count)
        var start = 0
        while start < urls.count, !Task.isCancelled {
            let end = min(start + width, urls.count)
            var documents: [(Int, StoredDocument)] = []
            for index in start..<end {
                if let document = await store.cached(urls[index]) { documents.append((index, document)) }
            }
            await withTaskGroup(of: (Int, Result).self) { group in
                for (index, document) in documents {
                    group.addTask(priority: .utility) { (index, Self.parse(document)) }
                }
                for await (index, result) in group { results[index] = result }
            }
            start = end
        }
        return results
    }

    nonisolated private static func parse(_ document: StoredDocument) -> Result {
        let url = document.metadata.url
        guard isText(document.data) else { return .notText(url) }
        let text = RawTextDecoder.decode(document.data, contentType: document.metadata.contentType)
        // Listed even without symbols.
        return .indexed(FileSymbols(url: url, file: SymbolIndexer.fileEntry(of: url, text: text),
                                    symbols: SymbolIndexer.index(text, of: url)))
    }

    /// Tells whether a file changed: a cloned one's date and size (a checkout rewrites only the files
    /// that change), a downloaded one's download date.
    nonisolated private static func freshnessKey(_ metadata: DocumentMetadata) -> String {
        if let location = CloneIndex.shared.location(of: metadata.url) {
            let file = CloneIndex.shared.folder(of: location.record).appending(path: location.path)
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return "c\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(values?.fileSize ?? -1)"
        }
        return "d\(metadata.fetchedAt.timeIntervalSince1970)"
    }

    // MARK: Saved index

    /// Up when the indexer or the format changes, so older saved indexes aren't used.
    private static let version = 5

    nonisolated static let directory = URL.applicationSupportDirectory
        .appending(path: "SymbolIndex/v\(version)", directoryHint: .isDirectory)

    nonisolated private static func hash(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// One file per folder, whichever branch it's on.
    nonisolated static func folder(projectID: String) -> URL {
        directory.appending(path: hash(projectID), directoryHint: .isDirectory)
    }

    nonisolated private static func shardURL(projectID: String, folder: String) -> URL {
        Self.folder(projectID: projectID).appending(path: hash(folder) + ".plist")
    }

    nonisolated static func savedBytes(projectID: String) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(projectID: projectID),
                                                                  includingPropertiesForKeys: Array(keys))) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0) }
    }

    nonisolated static func deleteSaved(projectID: String) {
        try? FileManager.default.removeItem(at: folder(projectID: projectID))
    }

    nonisolated private static func loadShard(_ url: URL) -> [String: SavedFile] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? PropertyListDecoder().decode([String: SavedFile].self, from: data)) ?? [:]
    }

    /// Older versions' saved indexes, removed the first time one is saved.
    nonisolated private static let removeOlderVersions: Void = {
        let parent = directory.deletingLastPathComponent()
        let folders = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.lastPathComponent != directory.lastPathComponent
            && folder.lastPathComponent.hasPrefix("v") {
            try? FileManager.default.removeItem(at: folder)
        }
    }()

    nonisolated private static func saveShard(_ shard: [String: SavedFile], to url: URL) {
        _ = removeOlderVersions
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(shard) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// `key`: its `freshnessKey` when indexed.
nonisolated private struct SavedFile: Codable {
    let key: String
    let file: SavedSymbol?
    let symbols: [SavedSymbol]

    init(key: String, result: ProjectSymbolIndex.Result) {
        self.key = key
        switch result {
        case .indexed(let found):
            file = SavedSymbol(found.file)
            symbols = found.symbols.map(SavedSymbol.init)
        case .notText:
            file = nil
            symbols = []
        }
    }

    func result(for url: URL) -> ProjectSymbolIndex.Result {
        guard let file else { return .notText(url) }
        return .indexed(ProjectSymbolIndex.FileSymbols(url: url, file: file.symbol(id: 0, in: url),
                                                       symbols: symbols.enumerated().map { $1.symbol(id: $0, in: url) },
                                                       version: key.hashValue))
    }
}

nonisolated private struct SavedSymbol: Codable {
    let name: String
    let kind: String
    let location: Int
    let length: Int
    let line: Int
    let preview: String

    init(_ symbol: CodeSymbol) {
        name = symbol.name
        kind = symbol.kind.rawValue
        location = symbol.range.location
        length = symbol.range.length
        line = symbol.line
        preview = symbol.preview
    }

    func symbol(id: Int, in file: URL) -> CodeSymbol {
        CodeSymbol(id: id, name: name, kind: CodeSymbol.Kind(rawValue: kind) ?? .global,
                   range: NSRange(location: location, length: length), line: line, preview: preview,
                   fileURL: file)
    }
}
