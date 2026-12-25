import Foundation

/// Fuzzy symbol search, like Xcode's Open Quickly: the typed letters appear in order in the name
/// ("crdr" finds `Circle.draw`). Spaces separate words, each starting a word of the name: "read
/// regable" finds `read_regable` and `Reader.regable`; "regable read" too, a little lower.
nonisolated enum SymbolSearch {
    // MARK: - Searching in the background

    /// A list's names, prepared once instead of on every keystroke.
    nonisolated struct Index: Sendable {
        let symbols: [CodeSymbol]
        let entries: [Entry]

        init(_ symbols: [CodeSymbol]) {
            self.symbols = symbols
            entries = symbols.map { Entry($0.name) }
        }

        nonisolated struct Entry: Sendable {
            let full: String
            let member: String
            let fullWords: [String]
            let memberWords: [String]

            /// - Parameter separator: what the name's last part follows, which counts most (a branch's
            ///   `/`).
            init(_ name: String, separator: Character = ".") {
                full = name.lowercased()
                member = SymbolSearch.memberName(full, separator: separator)
                fullWords = SymbolSearch.words(of: name)
                memberWords = SymbolSearch.words(of: SymbolSearch.memberName(name, separator: separator))
            }
        }
    }

    /// Names ranked between checks for a newer search.
    static let chunkSize = 2_000

    /// Each snapshot redraws the list, so a search that finishes within this shows its results once.
    static let snapshotInterval = Duration.milliseconds(100)

    /// Snapshots of all the matches so far, best first, the complete list last. A slow search gives one
    /// every `snapshotInterval`, the first even if empty, so the previous results go. Stop iterating
    /// and the search stops. An empty query gives every symbol.
    static func stream(_ text: String, in index: Index) -> AsyncStream<[CodeSymbol]> {
        let query = Query(text)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let producer = Task.detached(priority: .userInitiated) {
                guard !query.text.isEmpty else {
                    continuation.yield(index.symbols)
                    continuation.finish()
                    return
                }
                let count = index.entries.count
                var found: [Ranked] = []
                var start = 0
                var hasYielded = false
                var hasNew = false
                var lastYield = ContinuousClock.now  // the start, until the first snapshot
                repeat {
                    guard !Task.isCancelled else {
                        continuation.finish()
                        return
                    }
                    let end = min(start + chunkSize, count)
                    let before = found.count
                    collect(query, in: index, start..<end, into: &found)
                    hasNew = hasNew || found.count > before
                    start = end
                    let now = ContinuousClock.now
                    if start < count, now - lastYield >= snapshotInterval, !hasYielded || hasNew {
                        continuation.yield(snapshot(found))
                        hasYielded = true
                        hasNew = false
                        lastYield = now
                    }
                } while start < count
                if !Task.isCancelled { continuation.yield(snapshot(found)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    nonisolated struct Query: Sendable {
        /// Lowercased and trimmed.
        let text: String
        let hasSpaces: Bool
        /// Of each typed word, when there are spaces.
        let words: [String]
        /// When there are spaces.
        let typed: [String]
        let joined: String

        init(_ raw: String) {
            text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            hasSpaces = text.contains(where: \.isWhitespace)
            typed = text.split(whereSeparator: \.isWhitespace).map(String.init)
            words = typed.flatMap { SymbolSearch.words(of: $0) }
            joined = typed.joined()
        }
    }

    /// Ranks the names at `positions`, adding the matches to `found`.
    private static func collect<Positions: Sequence<Int>>(_ query: Query, in index: Index, _ positions: Positions,
                                                          into found: inout [Ranked]) {
        for position in positions {
            if let rank = rank(query, index.entries[position]) {
                found.append(Ranked(symbol: index.symbols[position], rank: rank, position: position))
            }
        }
    }

    private static func snapshot(_ found: [Ranked]) -> [CodeSymbol] {
        found.sorted(by: Ranked.isBetter).map { (match: Ranked) -> CodeSymbol in match.symbol }
    }

    /// Not a tuple: closures over tuples were too slow for the type checker.
    nonisolated private struct Ranked: Sendable {
        let symbol: CodeSymbol
        let rank: Int
        /// In the list (ids don't follow it).
        let position: Int

        static func isBetter(_ lhs: Ranked, _ rhs: Ranked) -> Bool {
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.position < rhs.position
        }
    }

    // MARK: - Ranking

    /// Lower is better; `nil` means no match. The member name's rank is even, the full name's one more.
    /// Without spaces: 0 it is the query, 2 starts with it, 4 contains it, 6 has its letters in order.
    /// With spaces: 0 its words are the search's, 2 the search's start its words in order, 4 in any
    /// order; then 6 every word appears in the name, 7 all the letters do in order.
    static func rank(_ query: Query, _ entry: Index.Entry) -> Int? {
        guard query.hasSpaces else {
            let text = query.text
            if entry.member == text { return 0 }
            if entry.full == text { return 1 }
            if entry.member.hasPrefix(text) { return 2 }
            if entry.full.hasPrefix(text) { return 3 }
            if entry.member.contains(text) { return 4 }
            if entry.full.contains(text) { return 5 }
            if isSubsequence(text, of: entry.member) { return 6 }
            if isSubsequence(text, of: entry.full) { return 7 }
            return nil
        }
        guard !query.words.isEmpty else { return nil }
        if entry.memberWords == query.words { return 0 }
        if entry.fullWords == query.words { return 1 }
        if startsWordsInOrder(query.words, entry.memberWords) { return 2 }
        if startsWordsInOrder(query.words, entry.fullWords) { return 3 }
        if startsWordsInAnyOrder(query.words, entry.memberWords) { return 4 }
        if startsWordsInAnyOrder(query.words, entry.fullWords) { return 5 }
        if query.typed.allSatisfy({ entry.full.contains($0) }) { return 6 }
        if isSubsequence(query.joined, of: entry.full) { return 7 }
        return nil
    }

    /// Lowercased, split at punctuation and camelCase: `HTTPServer` → http, server;
    /// `List.ICollection<T>` → list, i, collection, t.
    static func words(of name: String) -> [String] {
        let characters = Array(name)
        var words: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current) }
                current = ""
                continue
            }
            if let previous = current.last {
                let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
                let lowerToUpper = previous.isLowercase && character.isUppercase
                let endOfAcronym = previous.isUppercase && character.isUppercase && (next?.isLowercase ?? false)
                if lowerToUpper || endOfAcronym {
                    words.append(current)
                    current = ""
                }
            }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.lowercased() }
    }

    /// Each query word starts a later word than the one before it.
    static func startsWordsInOrder(_ query: [String], _ words: [String]) -> Bool {
        var next = 0
        for word in words where next < query.count && word.hasPrefix(query[next]) {
            next += 1
        }
        return next == query.count
    }

    /// Each query word starts a different word.
    static func startsWordsInAnyOrder(_ query: [String], _ words: [String]) -> Bool {
        var used = Array(repeating: false, count: words.count)
        func assign(_ index: Int) -> Bool {
            guard index < query.count else { return true }
            for (wordIndex, word) in words.enumerated() where !used[wordIndex] && word.hasPrefix(query[index]) {
                used[wordIndex] = true
                if assign(index + 1) { return true }
                used[wordIndex] = false
            }
            return false
        }
        return assign(0)
    }

    // MARK: - Searching for a selection

    /// What Search looks for: a selected name without the punctuation around it, otherwise the text
    /// with its white space collapsed. `nil` when only spaces are selected.
    static func query(fromSelection selection: String) -> String? {
        if let name = searchTerm(fromSelection: selection) { return name }
        let words = selection.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        return String(words.joined(separator: " ").prefix(100))
    }

    /// A selected name, the punctuation around it trimmed. `nil` when it isn't a single name.
    static func searchTerm(fromSelection selection: String) -> String? {
        let name = selection.trimmingCharacters(in: CharacterSet.alphanumerics.union(["_"]).inverted)
        guard !name.isEmpty, !name.contains(where: \.isWhitespace),
              name.contains(where: { $0.isLetter || $0 == "_" })
        else { return nil }
        return name
    }

    /// The last part, split at ", ", without leading keywords (`struct point` → `point`).
    static func definedNames(in name: String) -> [String] {
        memberName(name)
            .components(separatedBy: ", ")
            .compactMap { $0.split(separator: " ").last.map(String.init) }
    }

    /// After the last dot: `IsReadOnly` in `List.ICollection<T>.IsReadOnly`.
    static func memberName(_ name: String, separator: Character = ".") -> String {
        guard let dot = name.lastIndex(of: separator), name.index(after: dot) < name.endIndex else { return name }
        return String(name[name.index(after: dot)...])
    }

    /// Names that match, best first, ranked as symbols are. An empty query keeps them all.
    /// - Parameter separator: what a name's last part follows, which counts most (`parser` finds
    ///   `feature/parser` before `parser-old/main`).
    static func matchingNames(_ query: String, in names: [String], separator: Character = "/") -> [String] {
        let query = Query(query)
        guard !query.text.isEmpty else { return names }
        var ranked: [(name: String, rank: Int, index: Int)] = []
        for (index, name) in names.enumerated() {
            guard let score = rank(query, Index.Entry(name, separator: separator)) else { continue }
            ranked.append((name: name, rank: score, index: index))
        }
        ranked.sort { a, b in a.rank != b.rank ? a.rank < b.rank : a.index < b.index }
        return ranked.map { $0.name }
    }

    static func isSubsequence(_ query: String, of text: String) -> Bool {
        var remaining = query[...]
        for character in text where character == remaining.first {
            remaining = remaining.dropFirst()
            if remaining.isEmpty { return true }
        }
        return remaining.isEmpty
    }
}
