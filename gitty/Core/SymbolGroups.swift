import Foundation
import Observation

/// A place in a file, as compilers print it: `SomeFile.c:980`, `src/net/SomeFile.c:980:12` (the column
/// is left out).
nonisolated struct FileLineQuery: Equatable, Sendable {
    /// Its name or the end of its path, as typed.
    let file: String
    /// 1-based.
    let line: Int

    init?(_ text: String) {
        var parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 3, let last = parts.last, !last.isEmpty, last.allSatisfy(\.isASCII), Int(last) != nil {
            parts.removeLast()
        }
        guard parts.count >= 2, let last = parts.last, last.allSatisfy(\.isASCII), let line = Int(last), line > 0
        else { return nil }
        let file = parts.dropLast().joined(separator: ":")
        guard !file.isEmpty, !file.contains(where: \.isWhitespace) else { return nil }
        self.file = file
        self.line = line
    }

    /// From the line's first character that isn't a space: a symbol starts there. `nil`: the file is shorter.
    func range(in text: NSString) -> NSRange? {
        let starts = LineEntries.lineStarts(of: text)
        guard line <= starts.count else { return nil }
        let start = starts[line - 1], end = line < starts.count ? starts[line] : text.length
        let found = text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: [],
                                          range: NSRange(location: start, length: end - start))
        return found.location == NSNotFound ? NSRange(location: start, length: 0) : found
    }

    /// Each with its entry and symbols. A path's end must match; a name alone matches as file search
    /// does.
    func files(in symbols: [CodeSymbol]) -> [CodeSymbol] {
        let name = String(file.split(separator: "/").last ?? "")
        guard !name.isEmpty else { return [] }
        let named = FileNameSearch.symbols(inFilesNamed: name, in: symbols)
        guard file.contains("/") else { return named }
        let tail = "/" + file.lowercased().drop { $0 == "/" }
        return named.filter { symbol in
            let address = symbol.fileURL.absoluteString
            return (address.removingPercentEncoding ?? address).lowercased().hasSuffix(tail)
        }
    }
}

nonisolated enum FileNameSearch {
    /// The files whose name matches, the best first, each with its entry and symbols (they come
    /// together in `symbols`).
    static func symbols(inFilesNamed query: String, in symbols: [CodeSymbol]) -> [CodeSymbol] {
        let search = SymbolSearch.Query(query)
        guard !search.text.isEmpty else { return symbols }
        var matches: [(range: Range<Int>, rank: Int)] = []
        var start = 0
        while start < symbols.count {
            var end = start + 1
            while end < symbols.count, symbols[end].kind != .file, symbols[end].fileURL == symbols[start].fileURL {
                end += 1
            }
            let entry = symbols[start]
            let name = entry.kind == .file ? entry.name : entry.fileURL.lastPathComponent
            // 5 and under: the name contains the query.
            if let rank = SymbolSearch.rank(search, SymbolSearch.Index.Entry(name, separator: ".")), rank <= 5 {
                matches.append((start..<end, rank))
            }
            start = end
        }
        // `sorted` isn't stable.
        return matches
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.range.lowerBound < $1.range.lowerBound }
            .flatMap { symbols[$0.range] }
    }
}

/// The files of one folder, grouped under a header.
nonisolated struct FolderGroup: Identifiable, Sendable {
    let path: String
    let symbols: [CodeSymbol]
    /// Kept: going through all its symbols as each row scrolled in made scrolling hitch.
    let files: [URL]

    var id: String { path }
    var fileCount: Int { files.count }

    /// In the order each folder's first file comes: a folder's files are together even when its
    /// subfolders' come between them.
    /// - Parameter scope: where the project's files start.
    static func groups(of symbols: [CodeSymbol], scope: String) -> [FolderGroup] {
        var order: [String] = []
        var byFolder: [String: [CodeSymbol]] = [:]
        var files: [String: [URL]] = [:]
        var folder = ""
        var current: URL?
        for symbol in symbols {
            let file = symbol.fileURL
            if file != current {
                current = file
                folder = path(of: file, scope: scope)
            }
            if byFolder[folder] == nil { order.append(folder) }
            byFolder[folder, default: []].append(symbol)
            if symbol.kind == .file { files[folder, default: []].append(file) }
        }
        return order.map { FolderGroup(path: $0, symbols: byFolder[$0] ?? [], files: files[$0] ?? []) }
    }

    /// "" at the project's top.
    static func path(of file: URL, scope: String) -> String {
        guard let path = file.path(under: scope), let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

/// The folders as a tree. One with more than `threshold` folders under it, at any depth, shows as one
/// header (a group) until it's opened, so Linux doesn't list thousands.
nonisolated struct FolderTree: Sendable {
    /// Under it, at any depth.
    static let threshold = 50

    nonisolated struct Node: Sendable {
        /// "" for the project.
        let path: String
        /// In the list's order.
        var children: [String] = []
        /// Its own files (`nil`: it has only folders).
        var group: FolderGroup?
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

/// What's folded in a list. In a project, groups, folders and files start folded, and symbols open;
/// only what differs is kept. `scope` is the project's address (it ends with `/`).
@MainActor @Observable
final class CollapsedCodeStore {
    static let shared = CollapsedCodeStore(defaults: .standard)

    /// Starts with nothing folded and isn't saved, for a results page: the Code level's folds don't
    /// hide its results.
    static func temporary() -> CollapsedCodeStore { CollapsedCodeStore(defaults: nil) }

    /// Groups, folders and files that aren't as they start.
    private(set) var changed: Set<String> {
        didSet { defaults?.set(Array(changed), forKey: Self.changedKey) }
    }
    private(set) var collapsed: Set<String> {
        didSet { defaults?.set(Array(collapsed), forKey: Self.collapsedKey) }
    }
    /// `nil`: not saved.
    @ObservationIgnored private let defaults: UserDefaults?

    private static let changedKey = "collapsedCode.changed"
    private static let collapsedKey = "collapsedCode.symbols"

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        changed = Set(defaults?.stringArray(forKey: Self.changedKey) ?? [])
        collapsed = Set(defaults?.stringArray(forKey: Self.collapsedKey) ?? [])
    }

    /// The project's gone.
    func forget(under prefix: String) {
        changed = changed.filter { !$0.contains(prefix) }
        collapsed = collapsed.filter { !$0.hasPrefix(prefix) }
    }

    // MARK: Groups, folders and files

    /// At the Code level, not on a results page.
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

    /// In a folded file (its own title always shows).
    func isHidden(_ symbol: CodeSymbol, scope: String) -> Bool {
        symbol.kind != .file && isFileCollapsed(symbol.fileURL, scope: scope)
    }

    // MARK: Symbols

    nonisolated private static func key(for symbol: CodeSymbol) -> String {
        let key = symbol.fileURL.absoluteString + "#" + symbol.kind.rawValue + "#" + symbol.name
        switch symbol.kind {
        case .hunk, .lines:
            // Hunks often share their title: their line tells them apart.
            return key + "#" + String(symbol.line)
        default:
            // Overloads share their name: their declaration tells them apart, not their line, which
            // moves.
            return key + "#" + signature(of: symbol)
        }
    }

    /// The declaration, up to `{` or `;`, runs of spaces made one.
    nonisolated private static func signature(of symbol: CodeSymbol) -> String {
        let head = symbol.preview.split(separator: "\n", omittingEmptySubsequences: false).prefix(4)
            .joined(separator: " ")
        let declaration = head.prefix { $0 != "{" && $0 != ";" }
        return declaration.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func isCollapsed(_ symbol: CodeSymbol) -> Bool {
        // Working out the key reads the declaration, and the table asks for every result: only when
        // needed.
        !collapsed.isEmpty && collapsed.contains(Self.key(for: symbol))
    }

    /// A file, or a symbol's code.
    func toggle(_ symbol: CodeSymbol) {
        if symbol.kind == .file {
            changed.formSymmetricDifference([Self.fileKey(symbol.fileURL)])
        } else {
            collapsed.formSymmetricDifference([Self.key(for: symbol)])
        }
    }

    // MARK: A title or a header and one level under it (its Collapse All and Expand All)
    // Expand All opens it and what's one level under it; Collapse All closes both.

    func setFileLevel(open: Bool, _ file: URL, _ symbols: [CodeSymbol], scope: String) {
        let keys = symbols.map { Self.key(for: $0) }
        if open { collapsed.subtract(keys) } else { collapsed.formUnion(keys) }
        setFolded(!open, [Self.fileKey(file)], scope)
    }

    func isFileLevelOpen(_ file: URL, _ symbols: [CodeSymbol], scope: String) -> Bool {
        !isFileCollapsed(file, scope: scope)
            && (symbols.isEmpty || symbols.contains { !isCollapsed($0) })
    }

    func setFolderLevel(open: Bool, _ path: String, files: [URL], scope: String) {
        setFolded(!open, [Self.folderKey(path, scope)] + files.map { Self.fileKey($0) }, scope)
    }

    func isFolderLevelOpen(_ path: String, files: [URL], scope: String) -> Bool {
        !isFolderFolded(path, scope: scope) && files.contains { !isFileCollapsed($0, scope: scope) }
    }

    func setGroupLevel(open: Bool, _ path: String, folders paths: [String], scope: String) {
        setFolded(!open, [Self.groupKey(path, scope)] + paths.map { Self.folderKey($0, scope) }, scope)
    }

    func isGroupLevelOpen(_ path: String, folders paths: [String], scope: String) -> Bool {
        isGroupOpen(path, scope: scope) && paths.contains { !isFolderFolded($0, scope: scope) }
    }

    /// Unfolds what a symbol is in, and its code. Nothing else changes.
    func reveal(_ symbol: CodeSymbol, scope: String) {
        let file = symbol.fileURL
        let folder = FolderGroup.path(of: file, scope: scope)
        var keys = [Self.folderKey(folder, scope), Self.fileKey(file)]
        // Any folder down to it may be a group.
        var path = ""
        for part in folder.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            keys.append(Self.groupKey(path, scope))
        }
        setFolded(false, keys, scope)
        collapsed.remove(Self.key(for: symbol))
    }
}
