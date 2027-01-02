import Foundation

/// Where the Code list was left. Symbol ids belong to one version of the file, so it's kept by name and
/// place.
nonisolated struct SymbolsPosition: Codable, Equatable, Sendable {
    var name: String
    var characterIndex: Int
    /// From where the project's files are: the same on another branch.
    var path: String

    init(_ symbol: CodeSymbol, scope: String) {
        name = symbol.name
        characterIndex = symbol.range.location
        path = String(symbol.fileURL.absoluteString.dropFirst(scope.count))
    }

    /// The one with this name nearest the saved place, else whichever symbol is.
    func symbolID(in symbols: [CodeSymbol], scope: String) -> Int? {
        let file = URL(string: scope + path)
        let inFile = symbols.filter { $0.fileURL == file }
        let sameName = inFile.filter { $0.name == name }
        let candidates = sameName.isEmpty ? inFile : sameName
        return candidates.min { lhs, rhs in
            abs(lhs.range.location - characterIndex) < abs(rhs.range.location - characterIndex)
        }?.id
    }
}

/// A file page's reading position per file, the Code list's per project. Files are known by their path, the
/// same on another branch.
nonisolated enum ReadingPositionStore {
    static func position(of path: String, in projectID: String) -> PageAnchor? {
        guard let data = UserDefaults.standard.data(forKey: key(of: path, in: projectID)) else { return nil }
        return try? JSONDecoder().decode(PageAnchor.self, from: data)
    }

    static func save(_ position: PageAnchor, of path: String, in projectID: String) {
        guard let data = try? JSONEncoder().encode(position) else { return }
        UserDefaults.standard.set(data, forKey: key(of: path, in: projectID))
    }

    static func symbolsPosition(for projectID: String) -> SymbolsPosition? {
        guard let data = UserDefaults.standard.data(forKey: symbolsKey(for: projectID)) else { return nil }
        return try? JSONDecoder().decode(SymbolsPosition.self, from: data)
    }

    static func saveSymbolsPosition(_ position: SymbolsPosition, for projectID: String) {
        guard let data = try? JSONEncoder().encode(position) else { return }
        UserDefaults.standard.set(data, forKey: symbolsKey(for: projectID))
    }

    private static func key(of path: String, in projectID: String) -> String {
        "readingPosition:\(path):" + projectID
    }

    private static func symbolsKey(for projectID: String) -> String {
        "symbolsPosition:" + projectID
    }
}
