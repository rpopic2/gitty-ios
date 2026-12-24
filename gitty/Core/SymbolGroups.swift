import Foundation
import Observation

/// Search by file name: for the Code level's search, matching files come with all their
/// symbols.
/// A search for a place in a file, as compilers and stack traces print it: `SomeFile.c:980`,
/// `src/net/SomeFile.c:980`, `SomeFile.c:980:12` (the column is left out), or `:980` for the
/// open file. Its results are the files it names; tapping one's title opens it at the line.
nonisolated struct FileLineQuery: Equatable, Sendable {
    /// The file's name or the end of its path, as typed; empty for the open file.
    let file: String
    /// 1-based.
    let line: Int

    init(file: String, line: Int) {
        self.file = file
        self.line = line
    }

    init?(_ text: String) {
        var parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        // A column after the line: left out.
        if parts.count >= 3, let last = parts.last, !last.isEmpty, last.allSatisfy(\.isASCII), Int(last) != nil {
            parts.removeLast()
        }
        guard parts.count >= 2, let last = parts.last, last.allSatisfy(\.isASCII), let line = Int(last), line > 0
        else { return nil }
        let file = parts.dropLast().joined(separator: ":")
        guard !file.contains(where: \.isWhitespace) else { return nil }
        self.file = file
        self.line = line
    }

    /// The files it names, each with its entry and symbols (the open file alone for `:980`).
    /// A path's end must match the file's path; a name alone matches as file search does.
    func files(in symbols: [CodeSymbol], openFile: URL) -> [CodeSymbol] {
        guard !file.isEmpty else { return symbols.filter { ($0.fileURL ?? openFile) == openFile } }
        let name = String(file.split(separator: "/").last ?? "")
        guard !name.isEmpty else { return [] }
        let named = FileNameSearch.symbols(inFilesNamed: name, in: symbols, maxRank: 5)
        guard file.contains("/") else { return named }
        let tail = "/" + file.lowercased().drop { $0 == "/" }
        return named.filter { symbol in
            let address = (symbol.fileURL ?? openFile).absoluteString
            return (address.removingPercentEncoding ?? address).lowercased().hasSuffix(tail)
        }
    }
}

nonisolated enum FileNameSearch {
    /// The files whose name matches (fuzzy, like symbol search), the best match first (equal
    /// ones in list order), each with its entry and all its symbols. `symbols` is the whole
    /// list, where each file's entry and symbols come together.
    /// - Parameter maxRank: only matches at least this close (`SymbolSearch.rank`: 5 and under
    ///   is the name containing the query); `nil` for any.
    static func symbols(inFilesNamed query: String, in symbols: [CodeSymbol], maxRank: Int? = nil) -> [CodeSymbol] {
        let search = SymbolSearch.Query(query)
        guard !search.text.isEmpty else { return symbols }
        // Each file's run of the list, from its entry.
        var matches: [(range: Range<Int>, rank: Int)] = []
        var start = 0
        while start < symbols.count {
            var end = start + 1
            while end < symbols.count, symbols[end].kind != .file, symbols[end].fileURL == symbols[start].fileURL {
                end += 1
            }
            let entry = symbols[start]
            let name = entry.kind == .file ? entry.name : (entry.fileURL?.lastPathComponent ?? entry.name)
            if let rank = SymbolSearch.rank(search, SymbolSearch.Index.Entry(name)), rank <= (maxRank ?? .max) {
                matches.append((start..<end, rank))
            }
            start = end
        }
        // `sorted` isn't stable: break ties by place.
        return matches
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.range.lowerBound < $1.range.lowerBound }
            .flatMap { symbols[$0.range] }
    }
}

/// A folder of the list's files, for grouping them under a header (at the Code level, while
/// every file is folded).
nonisolated struct FolderGroup: Identifiable, Sendable {
    /// The folder's path in the project ("" for its top).
    let path: String
    /// Its files' entries and symbols, in list order.
    let symbols: [CodeSymbol]
    let fileCount: Int
    /// Its files, in list order (worked out with the groups: going through all its symbols for
    /// them as each row scrolled in made scrolling hitch).
    var files: [URL] = []

    var id: String { path }

    /// Groups the list (path order: each file's entry, then its symbols) by the files'
    /// folders, in the order each folder's first file comes, so a folder's files are together
    /// even when its subfolders' come between them in path order.
    /// - Parameters:
    ///   - openFile: the file that symbols without a `fileURL` are in.
    ///   - scope: where the project's files start (their paths are after it).
    static func groups(of symbols: [CodeSymbol], openFile: URL, scope: String) -> [FolderGroup] {
        var order: [String] = []
        var byFolder: [String: [CodeSymbol]] = [:]
        var files: [String: [URL]] = [:]
        var folder = ""
        var current: URL?
        for symbol in symbols {
            // Each file's folder, worked out once.
            let file = symbol.fileURL ?? openFile
            if file != current {
                current = file
                folder = path(of: file, scope: scope)
            }
            if byFolder[folder] == nil { order.append(folder) }
            byFolder[folder, default: []].append(symbol)
            if symbol.kind == .file { files[folder, default: []].append(file) }
        }
        return order.map {
            FolderGroup(path: $0, symbols: byFolder[$0] ?? [], fileCount: files[$0]?.count ?? 0, files: files[$0] ?? [])
        }
    }

    /// The folder a file is in, inside the project: "" at its top.
    static func path(of file: URL, scope: String) -> String {
        let address = file.absoluteString
        guard address.hasPrefix(scope) else { return "" }
        let relative = String(address.dropFirst(scope.count))
        let decoded = relative.removingPercentEncoding ?? relative
        guard let slash = decoded.lastIndex(of: "/") else { return "" }
        return String(decoded[..<slash])
    }
}

/// The list's folders as a tree, for grouping: a folder (the project too) with more than
/// `threshold` folders under it, at any depth, shows as one header (a group) until it's opened,
/// so a project as big as Linux doesn't list thousands of folders.
nonisolated struct FolderTree: Sendable {
    /// Over this many folders under it, a folder is a group.
    static let threshold = 50

    nonisolated struct Node: Sendable {
        /// Its path in the project ("" for the project).
        let path: String
        /// Its folders, in the list's order.
        var children: [String] = []
        /// Its own files' folder (`nil`: it has only folders).
        var group: FolderGroup?
        /// Every folder with files under it (not itself), in the list's order.
        var below: [FolderGroup] = []
        var fileCount = 0

        var name: String { path.split(separator: "/").last.map(String.init) ?? path }
        var isGroup: Bool { below.count > FolderTree.threshold }
    }

    private(set) var nodes: [String: Node] = [:]

    var root: Node { nodes[""] ?? Node(path: "") }

    init(_ groups: [FolderGroup]) {
        nodes[""] = Node(path: "")
        for group in groups {
            let parts = group.path.split(separator: "/").map(String.init)
            var path = ""
            var ancestors = [""]
            for part in parts {
                let parent = path
                path = path.isEmpty ? part : path + "/" + part
                if nodes[path] == nil {
                    nodes[path] = Node(path: path)
                    nodes[parent]?.children.append(path)
                }
                ancestors.append(path)
            }
            nodes[group.path]?.group = group
            for ancestor in ancestors {
                nodes[ancestor]?.fileCount += group.fileCount
                if ancestor != group.path { nodes[ancestor]?.below.append(group) }
            }
        }
    }

    func node(_ path: String) -> Node? { nodes[path] }
}

/// What's folded in a list. In a project, folders (and groups of them) and files start folded, so
/// a big one starts as just its folders' headers; symbols start with their code showing. Only what
/// was changed from that is kept. The Code level's is saved in `UserDefaults`; each title and block
/// only checks the sets.
///
/// `scope` is where the list's files are: a project's address (it ends with `/`), or, outside
/// projects, the open file's own.
@MainActor @Observable
final class CollapsedCodeStore {
    static let shared = CollapsedCodeStore(defaults: .standard)

    /// One that starts with nothing folded and isn't saved: a results page's, so the Code
    /// level's folds don't hide its results, and its own go with it.
    static func temporary() -> CollapsedCodeStore { CollapsedCodeStore(defaults: nil) }

    /// Groups, folders and files that aren't as they start (`startsFolded`).
    private(set) var changed: Set<String> {
        didSet { defaults?.set(Array(changed), forKey: Self.changedKey) }
    }
    /// Symbols whose code is hidden.
    private(set) var collapsed: Set<String> {
        didSet { defaults?.set(Array(collapsed), forKey: Self.collapsedKey) }
    }
    /// `nil`: not saved (`temporary()`).
    @ObservationIgnored private let defaults: UserDefaults?

    private static let changedKey = "collapsedCode.changed"
    private static let collapsedKey = "collapsedCode.symbols"

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        changed = Set(defaults?.stringArray(forKey: Self.changedKey) ?? [])
        collapsed = Set(defaults?.stringArray(forKey: Self.collapsedKey) ?? [])
    }

    // MARK: Groups, folders and files

    /// A project's do at the Code level. A results page's, and a file's outside projects, don't.
    private func startsFolded(_ scope: String) -> Bool { defaults != nil && scope.hasSuffix("/") }

    private func isFolded(_ key: String, _ scope: String) -> Bool {
        startsFolded(scope) != changed.contains(key)
    }

    private func setFolded(_ isFolded: Bool, _ keys: [String], _ scope: String) {
        if isFolded == startsFolded(scope) { changed.subtract(keys) } else { changed.formUnion(keys) }
    }

    private static func groupKey(_ path: String, _ scope: String) -> String { "group#" + scope + path }
    private static func folderKey(_ path: String, _ scope: String) -> String { "folder#" + scope + path }
    private static func fileKey(_ file: URL) -> String { "file#" + file.absoluteString }

    func isGroupOpen(_ path: String, scope: String) -> Bool {
        !isFolded(Self.groupKey(path, scope), scope)
    }

    func toggleGroup(_ path: String, scope: String) {
        changed.formSymmetricDifference([Self.groupKey(path, scope)])
    }

    func isFolderFolded(_ path: String, scope: String) -> Bool {
        isFolded(Self.folderKey(path, scope), scope)
    }

    func toggleFolder(_ path: String, scope: String) {
        changed.formSymmetricDifference([Self.folderKey(path, scope)])
    }

    func isFileCollapsed(_ file: URL, scope: String) -> Bool {
        isFolded(Self.fileKey(file), scope)
    }

    /// Not shown at all: in a folded file (a file's own title always shows).
    /// - Parameter openFile: the file that symbols without a `fileURL` are in.
    func isHidden(_ symbol: CodeSymbol, openFile: URL, scope: String) -> Bool {
        symbol.kind != .file && isFileCollapsed(symbol.fileURL ?? openFile, scope: scope)
    }

    // MARK: Symbols

    nonisolated private static func key(for symbol: CodeSymbol, openFile: URL) -> String {
        let key = (symbol.fileURL ?? openFile).absoluteString + "#" + symbol.kind.rawValue + "#" + symbol.name
        switch symbol.kind {
        case .hunk, .lines:
            // A diff's hunks often share their title (the code they're in), as lines can: their
            // line tells them apart.
            return key + "#" + String(symbol.line)
        default:
            // Overloads share their name: their declaration (their parameters) tells them apart.
            // Not their line, so a symbol stays collapsed as code above it changes.
            return key + "#" + signature(of: symbol)
        }
    }

    /// The declaration, up to its body (`{`) or its end (`;`), in its first few lines, its runs
    /// of spaces made one: `void draw(Point p, int size)`.
    nonisolated private static func signature(of symbol: CodeSymbol) -> String {
        let head = symbol.preview.split(separator: "\n", omittingEmptySubsequences: false).prefix(4)
            .joined(separator: " ")
        let declaration = head.prefix { $0 != "{" && $0 != ";" }
        return declaration.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func isCollapsed(_ symbol: CodeSymbol, openFile: URL) -> Bool {
        // The key only when there's something to look up: working it out reads the declaration,
        // and the table asks for every result's estimated height.
        !collapsed.isEmpty && collapsed.contains(Self.key(for: symbol, openFile: openFile))
    }

    /// A file's title folds the file; a symbol's, its code.
    func toggle(_ symbol: CodeSymbol, openFile: URL) {
        if symbol.kind == .file {
            changed.formSymmetricDifference([Self.fileKey(symbol.fileURL ?? openFile)])
        } else {
            collapsed.formSymmetricDifference([Self.key(for: symbol, openFile: openFile)])
        }
    }

    // MARK: A title or a header and one level under it (its Collapse All and Expand All)
    //
    // Expand All opens it and what's one level under it; Collapse All closes both.

    /// A file and its symbols' code.
    func setFileLevel(open: Bool, _ file: URL, _ symbols: [CodeSymbol], openFile: URL, scope: String) {
        let keys = symbols.map { Self.key(for: $0, openFile: openFile) }
        if open { collapsed.subtract(keys) } else { collapsed.formUnion(keys) }
        setFolded(!open, [Self.fileKey(file)], scope)
    }

    func isFileLevelOpen(_ file: URL, _ symbols: [CodeSymbol], openFile: URL, scope: String) -> Bool {
        !isFileCollapsed(file, scope: scope)
            && (symbols.isEmpty || symbols.contains { !isCollapsed($0, openFile: openFile) })
    }

    /// A folder and its files (folded to their titles, or not).
    func setFolderLevel(open: Bool, _ path: String, files: [URL], scope: String) {
        setFolded(!open, [Self.folderKey(path, scope)] + files.map { Self.fileKey($0) }, scope)
    }

    func isFolderLevelOpen(_ path: String, files: [URL], scope: String) -> Bool {
        !isFolderFolded(path, scope: scope) && files.contains { !isFileCollapsed($0, scope: scope) }
    }

    /// A group of folders and its folders.
    func setGroupLevel(open: Bool, _ path: String, folders paths: [String], scope: String) {
        setFolded(!open, [Self.groupKey(path, scope)] + paths.map { Self.folderKey($0, scope) }, scope)
    }

    func isGroupLevelOpen(_ path: String, folders paths: [String], scope: String) -> Bool {
        isGroupOpen(path, scope: scope) && paths.contains { !isFolderFolded($0, scope: scope) }
    }

    /// Shows a symbol and its code (Show in Code Level): the groups of folders it's in opened,
    /// its folder and file unfolded, and its code expanded. Nothing else changes.
    func reveal(_ symbol: CodeSymbol, openFile: URL, scope: String) {
        let file = symbol.fileURL ?? openFile
        let folder = FolderGroup.path(of: file, scope: scope)
        var keys = [Self.folderKey(folder, scope), Self.fileKey(file)]
        // Any folder down to it may be a group (`FolderTree`): open each one.
        var path = ""
        for part in folder.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            keys.append(Self.groupKey(path, scope))
        }
        setFolded(false, keys, scope)
        collapsed.remove(Self.key(for: symbol, openFile: openFile))
    }
}
