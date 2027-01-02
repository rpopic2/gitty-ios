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
    @concurrent
    func files(in index: SymbolSearch.Index) async -> [CodeSymbol] {
        let name = String(file.split(separator: "/").last ?? "")
        guard !name.isEmpty else { return [] }
        let named = await FileNameSearch.symbols(inFilesNamed: name, in: index)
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
    /// together in `index`). Not all of them once the task is cancelled.
    @concurrent
    static func symbols(inFilesNamed query: String, in index: SymbolSearch.Index) async -> [CodeSymbol] {
        let symbols = index.symbols
        let search = SymbolSearch.Query(query)
        guard !search.text.isEmpty else { return symbols }
        var matches: [(range: Range<Int>, rank: Int)] = []
        var start = 0
        while start < symbols.count, !Task.isCancelled {
            var end = start + 1
            while end < symbols.count, symbols[end].kind != .file, symbols[end].fileURL == symbols[start].fileURL {
                end += 1
            }
            // 5 and under: the name contains the query.
            if let rank = SymbolSearch.rank(search, index.entries[start]), rank <= 5 {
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

/// What a title in the Code list opens and closes.
nonisolated enum Fold: Hashable {
    /// By their path.
    case group(String), folder(String)
    case file(URL)
    /// Its code.
    case symbol(CodeSymbol)
}

nonisolated extension CodeSymbol {
    var fold: Fold { kind == .file ? .file(fileURL) : .symbol(self) }
}

/// What's folded in a list. In a project, groups, folders and files start folded, and symbols open;
/// only what differs is kept, the same on every branch. `scope` is the project's address (it ends with `/`).
@MainActor @Observable
final class CollapsedCodeStore: PerProject {
    /// Starts with nothing folded and isn't saved, for a results page: the Code level's folds don't
    /// hide its results.
    static func temporary() -> CollapsedCodeStore { CollapsedCodeStore(savedKey: nil) }

    /// What isn't as it starts.
    private(set) var changed: Set<String> {
        didSet {
            if let savedKey { UserDefaults.standard.set(Array(changed), forKey: savedKey) }
            hasClosedSymbols = Self.hasSymbols(changed)
        }
    }
    /// Working out a symbol's key reads its declaration, and the table asks for every result: only when
    /// needed.
    private var hasClosedSymbols: Bool
    /// `nil`: not saved.
    private let savedKey: String?

    convenience init(projectID: String) {
        self.init(savedKey: "folds:" + projectID)
    }

    private init(savedKey: String?) {
        self.savedKey = savedKey
        let saved = Set(savedKey.flatMap { UserDefaults.standard.stringArray(forKey: $0) } ?? [])
        changed = saved
        hasClosedSymbols = Self.hasSymbols(saved)
    }

    private static func hasSymbols(_ keys: Set<String>) -> Bool { keys.contains { $0.hasPrefix("symbol#") } }

    /// At the Code level, not on a results page.
    private func startsOpen(_ fold: Fold, _ scope: String) -> Bool {
        if case .symbol = fold { true } else { savedKey == nil || !scope.hasSuffix("/") }
    }

    private static func key(for fold: Fold, _ scope: String) -> String {
        switch fold {
        case .group(let path): "group#" + path
        case .folder(let path): "folder#" + path
        case .file(let file): "file#" + path(of: file, scope)
        // Overloads share their name: their declaration tells them apart, not their line, which moves.
        // Hunks often share their title: theirs is their line.
        case .symbol(let symbol):
            ["symbol", path(of: symbol.fileURL, scope), symbol.kind.rawValue, symbol.name,
             symbol.kind == .hunk || symbol.kind == .lines ? String(symbol.line) : signature(of: symbol)]
                .joined(separator: "#")
        }
    }

    /// By bytes: it's asked for each symbol listed.
    private static func path(of file: URL, _ scope: String) -> String {
        let address = file.absoluteString
        return address.hasPrefix(scope) ? String(decoding: address.utf8.dropFirst(scope.utf8.count), as: UTF8.self) : address
    }

    /// The declaration, up to `{` or `;`, runs of spaces made one.
    nonisolated private static func signature(of symbol: CodeSymbol) -> String {
        let head = symbol.preview.split(separator: "\n", omittingEmptySubsequences: false).prefix(4)
            .joined(separator: " ")
        let declaration = head.prefix { $0 != "{" && $0 != ";" }
        return declaration.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func isOpen(_ fold: Fold, scope: String) -> Bool {
        if case .symbol = fold, !hasClosedSymbols { return true }
        return startsOpen(fold, scope) != changed.contains(Self.key(for: fold, scope))
    }

    func toggle(_ fold: Fold, scope: String) {
        changed.formSymmetricDifference([Self.key(for: fold, scope)])
    }

    func set(open: Bool, _ folds: [Fold], scope: String) {
        var changed = changed  // saved once
        for fold in folds {
            let key = Self.key(for: fold, scope)
            if open == startsOpen(fold, scope) { changed.remove(key) } else { changed.insert(key) }
        }
        self.changed = changed
    }

    /// In a folded file (its own title always shows).
    func isHidden(_ symbol: CodeSymbol, scope: String) -> Bool {
        symbol.kind != .file && !isOpen(.file(symbol.fileURL), scope: scope)
    }

    /// Unfolds what a symbol is in, and its code. Nothing else changes.
    func reveal(_ symbol: CodeSymbol, scope: String) {
        let folder = FolderGroup.path(of: symbol.fileURL, scope: scope)
        // Any folder down to it may be a group.
        var groups: [String] = []
        for part in folder.split(separator: "/") { groups.append((groups.last.map { $0 + "/" } ?? "") + part) }
        set(open: true, groups.map(Fold.group) + [.folder(folder), .file(symbol.fileURL), symbol.fold], scope: scope)
    }
}
