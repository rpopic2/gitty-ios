import Foundation

/// Where the reader left off in a project's Code list: the card in the middle of the screen.
///
/// Symbol ids are only positions in one version of the file, so it's stored as the symbol's name
/// and where it starts. After a refresh it finds the same symbol even if code above it changed.
nonisolated struct SymbolsPosition: Codable, Equatable, Sendable {
    var name: String
    var characterIndex: Int
    /// Its file, from where the project's files are: the same on another branch.
    var path: String

    init(_ symbol: CodeSymbol, scope: String) {
        name = symbol.name
        characterIndex = symbol.range.location
        path = String(symbol.fileURL.absoluteString.dropFirst(scope.count))
    }

    /// The symbol to bring back, from the same file: the one with this name nearest the saved
    /// place, or, if it's gone, whichever symbol starts nearest the saved place.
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

/// Saves reading positions in `UserDefaults`, a file page's per file and the Code list's per
/// project: a few bytes each, cheap to write each time scrolling stops.
nonisolated struct ReadingPositionStore: @unchecked Sendable {
    static let standard = ReadingPositionStore(defaults: .standard)

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func position(for url: URL) -> PageAnchor? {
        guard let data = defaults.data(forKey: key(for: url)) else { return nil }
        return try? JSONDecoder().decode(PageAnchor.self, from: data)
    }

    func save(_ position: PageAnchor, for url: URL) {
        guard let data = try? JSONEncoder().encode(position) else { return }
        defaults.set(data, forKey: key(for: url))
    }

    func symbolsPosition(for projectID: String) -> SymbolsPosition? {
        guard let data = defaults.data(forKey: symbolsKey(for: projectID)) else { return nil }
        return try? JSONDecoder().decode(SymbolsPosition.self, from: data)
    }

    func saveSymbolsPosition(_ position: SymbolsPosition, for projectID: String) {
        guard let data = try? JSONEncoder().encode(position) else { return }
        defaults.set(data, forKey: symbolsKey(for: projectID))
    }

    private func key(for url: URL) -> String {
        "readingPosition:" + url.absoluteString
    }

    private func symbolsKey(for projectID: String) -> String {
        "symbolsPosition:" + projectID
    }
}
