import Foundation

/// The symbols of a project's files, for the Code level and search. `listing` gives every file at once,
/// and `read` parses a few at a time (`CodeDocumentModel` drives it). Kept in memory and saved on the
/// device, a file per folder (`load` and `save`), so only changed files are parsed again.
actor ProjectSymbolIndex {
    static let shared = ProjectSymbolIndex()

    /// A file's entry (its `isIndexed` is false until its symbols are known) and its symbols, in file
    /// order.
    nonisolated struct FileSymbols: Sendable {
        let file: CodeSymbol
        let symbols: [CodeSymbol]
        /// Another for each text the file has had. Not kept across launches.
        var version = 0

        var url: URL { file.fileURL }
    }

    nonisolated enum Result: Sendable {
        case indexed(FileSymbols)
        /// It isn't listed.
        case notText(URL)
    }

    nonisolated private struct Entry {
        var fetchedAt: Date
        /// Its `freshnessKey` when parsed.
        let key: String
        let result: Result
        var isSaved: Bool
    }

    private let store = DocumentStore.shared
    /// The files listed last, the open project's, and what's known of them.
    private var listed: [URL: DocumentMetadata] = [:]
    private var cache: [URL: Entry] = [:]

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
            return filter.isEmpty || filter.matches(metadata.url.path(under: prefix) ?? "")
        }
        let files: [DocumentMetadata]
        if let clone = CloneIndex.shared.record(forProject: project.id) {
            files = CloneIndex.shared.files(of: clone).filter(passes)
        } else {
            files = await store.downloads().filter(passes)
                .sorted { $0.url.absoluteString.localizedStandardCompare($1.url.absoluteString) == .orderedAscending }
        }
        guard !Task.isCancelled else { return ([], []) }  // another project's may be listed already
        listed = Dictionary(files.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        cache = cache.filter { listed[$0.key] != nil }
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
        return FileSymbols(file: entry, symbols: [])
    }

    /// Takes what's saved of whole folders, each with all its files left to read.
    func load(_ folders: [[URL]], in project: ProjectInfo) {
        Usage.shared.readingSymbols {
            for files in folders {
                let unknown = files.filter { known($0) == nil }
                guard let place = Self.place(of: unknown, in: project) else { continue }
                let saved = Self.loadFolder(place.file)
                for url in unknown {
                    guard let meta = listed[url], let file = saved[place.path(url)], file.key == Self.freshnessKey(meta) else { continue }
                    var reader = SavedReader(file.result)
                    cache[url] = Entry(fetchedAt: meta.fetchedAt, key: file.key,
                                       result: reader.result(for: url, version: file.key.hashValue), isSaved: true)
                }
            }
        }
    }

    /// Saves what was parsed of whole folders.
    func save(_ folders: [[URL]], in project: ProjectInfo) {
        for files in folders {
            let parsed = files.filter { cache[$0]?.isSaved == false }
            guard let place = Self.place(of: parsed, in: project) else { continue }
            var saved = Self.loadFolder(place.file)
            for url in parsed {
                guard let entry = cache[url] else { continue }
                var writer = SavedWriter()
                writer.result(entry.result)
                saved[place.path(url)] = SavedFile(key: entry.key, result: writer.bytes[...])
                cache[url]?.isSaved = true
            }
            Self.saveFolder(saved, to: place.file)
        }
    }

    /// What the open project's symbols take in memory, here and in the Code list, which shares their texts. An
    /// estimate: Swift doesn't tell.
    func memory() -> Int {
        // A short text is kept in the symbol itself.
        func bytes(of text: String) -> Int { text.utf8.count > 15 ? text.utf8.count + 32 : 0 }
        return cache.values.reduce(0) { total, entry in
            guard case .indexed(let found) = entry.result else { return total }
            return found.symbols.reduce(total) {
                $0 + 2 * MemoryLayout<CodeSymbol>.stride + bytes(of: $1.name) + bytes(of: $1.preview)
            }
        }
    }

    /// Parses these files at once, with the caller's priority (Swift runs as many as there are cores),
    /// but for those known. Those gone aren't in the result, nor the rest once it's cancelled.
    func read(_ files: [URL]) async -> [Result] {
        let store = store
        var results: [Result] = []
        await withTaskGroup(of: (DocumentMetadata, Entry)?.self) { group in
            for url in files {
                if let result = known(url) {
                    results.append(result)
                } else if let meta = listed[url] {
                    group.addTask {
                        let key = Self.freshnessKey(meta)
                        guard !Task.isCancelled, let document = await store.cached(url) else { return nil }
                        let result = Usage.shared.readingSymbols { Self.result(of: document, key: key) }
                        return (meta, Entry(fetchedAt: meta.fetchedAt, key: key, result: result, isSaved: false))
                    }
                }
            }
            for await case let (meta, entry)? in group {
                // Not if they were listed again meanwhile.
                if listed[meta.url] == meta { cache[meta.url] = entry }
                results.append(entry.result)
            }
        }
        return results
    }

    /// `nil` if it isn't, or is from an older text.
    private func known(_ url: URL) -> Result? {
        guard let entry = cache[url], let meta = listed[url] else { return nil }
        if entry.fetchedAt != meta.fetchedAt {
            guard entry.key == Self.freshnessKey(meta) else { return nil }
            cache[url]?.fetchedAt = meta.fetchedAt
        }
        return entry.result
    }

    nonisolated private static func result(of document: StoredDocument, key: String) -> Result {
        let url = document.metadata.url
        guard isText(document.data) else { return .notText(url) }
        let text = document.data.text
        // Listed even without symbols.
        return .indexed(FileSymbols(file: SymbolIndexer.fileEntry(of: url, text: text),
                                    symbols: SymbolIndexer.index(text, of: url), version: key.hashValue))
    }

    /// Tells whether a file changed: a cloned one's date and size (a checkout rewrites only the files
    /// that change), a downloaded one's download date.
    nonisolated private static func freshnessKey(_ metadata: DocumentMetadata) -> String {
        if let location = CloneIndex.shared.location(of: metadata.url) {
            // Asked of the system itself: many times faster than a URL's resource values.
            var info = stat()
            lstat(CloneIndex.shared.folder(of: location.record).path + "/" + location.path, &info)
            return "c\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)-\(info.st_size)"
        }
        return "d\(metadata.fetchedAt.timeIntervalSince1970)"
    }

    // MARK: Saved index

    /// Up when the indexer or the format changes, so older saved indexes aren't used.
    private static let version = 7

    nonisolated static let directory = URL.applicationSupportDirectory
        .appending(path: "SymbolIndex/v\(version)", directoryHint: .isDirectory)

    /// One file per folder, whichever branch it's on.
    nonisolated static func folder(projectID: String) -> URL {
        directory.appending(path: projectID.hash(bytes: 16), directoryHint: .isDirectory)
    }

    /// Where these files' folder is saved, and how each is known there: by its path, as the same file on
    /// another branch has the same one.
    nonisolated private static func place(of files: [URL], in project: ProjectInfo) -> (file: URL, path: (URL) -> String)? {
        guard let first = files.first, let prefix = prefix(of: project) else { return nil }
        let name = FolderGroup.path(of: first, scope: prefix).hash(bytes: 16)
        return (folder(projectID: project.id).appending(path: name), { String($0.absoluteString.dropFirst(prefix.count)) })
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

    nonisolated private static func loadFolder(_ url: URL) -> [String: SavedFile] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        var reader = SavedReader(Array(data)[...]), files: [String: SavedFile] = [:]
        for _ in 0..<reader.number() {
            let path = reader.text()
            files[path] = SavedFile(key: reader.text(), result: reader.data())
        }
        return files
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

    nonisolated private static func saveFolder(_ files: [String: SavedFile], to url: URL) {
        _ = removeOlderVersions
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var writer = SavedWriter()
        writer.number(files.count)
        for (path, file) in files {
            writer.data(path.utf8)
            writer.data(file.key.utf8)
            writer.data(file.result)
        }
        try? Data(writer.bytes).write(to: url, options: .atomic)
    }
}

/// `key`: its `freshnessKey` when indexed.
nonisolated private struct SavedFile {
    let key: String
    /// Read only once it's needed.
    let result: ArraySlice<UInt8>
}

/// What's saved: numbers and texts, one after another, in the order `SavedReader` reads them. Property
/// lists took most of the time to load a big project.
nonisolated private struct SavedWriter {
    private(set) var bytes: [UInt8] = []

    /// 7 bits in a byte, the smallest first: most are small.
    mutating func number(_ number: Int) {
        var rest = UInt(number)
        while rest > 127 {
            bytes.append(UInt8(rest & 127) | 128)
            rest >>= 7
        }
        bytes.append(UInt8(rest))
    }

    mutating func data(_ data: some Collection<UInt8>) {
        number(data.count)
        bytes.append(contentsOf: data)
    }

    private mutating func symbol(_ symbol: CodeSymbol) {
        data(symbol.name.utf8)
        data(symbol.kind.rawValue.utf8)
        number(symbol.range.location)
        number(symbol.range.length)
        number(symbol.line)
        data(symbol.preview.utf8)
        number(symbol.isOneLine ? 1 : 0)
    }

    /// The file itself and its symbols. None: it isn't text.
    mutating func result(_ result: ProjectSymbolIndex.Result) {
        guard case .indexed(let found) = result else { return number(0) }
        number(1 + found.symbols.count)
        symbol(found.file)
        for item in found.symbols { symbol(item) }
    }
}

nonisolated private struct SavedReader {
    private var rest: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) { rest = bytes }

    mutating func number() -> Int {
        var number: UInt = 0, shift: UInt = 0
        while let byte = rest.popFirst() {
            number |= UInt(byte & 127) << shift
            if byte < 128 { break }
            shift += 7
        }
        return Int(number)
    }

    mutating func data() -> ArraySlice<UInt8> {
        let count = number()
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }

    mutating func text() -> String { String(decoding: data(), as: UTF8.self) }

    private mutating func symbol(id: Int, in file: URL) -> CodeSymbol {
        let name = text(), kind = CodeSymbol.Kind(rawValue: text()) ?? .global
        let range = NSRange(location: number(), length: number())
        return CodeSymbol(id: id, name: name, kind: kind, range: range, line: number(), preview: text(),
                          fileURL: file, isOneLine: number() == 1)
    }

    mutating func result(for url: URL, version: Int) -> ProjectSymbolIndex.Result {
        let count = number()
        guard count > 0 else { return .notText(url) }
        let file = symbol(id: 0, in: url)
        return .indexed(ProjectSymbolIndex.FileSymbols(file: file, symbols: (1..<count).map { symbol(id: $0 - 1, in: url) },
                                                       version: version))
    }
}
