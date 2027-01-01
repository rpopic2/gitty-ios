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
            entries = symbols.map { Entry($0.name, separator: ".") }
        }

        nonisolated struct Entry: Sendable {
            let name: String
            let separator: Character
            let full: String
            let member: String
            /// See `SymbolSearch.letters`.
            let letters: UInt64

            /// - Parameter separator: what the name's last part follows, which counts most (a branch's
            ///   `/`).
            init(_ name: String, separator: Character) {
                self.name = name
                self.separator = separator
                full = name.lowercased()
                member = SymbolSearch.memberName(full, separator: separator)
                letters = SymbolSearch.letters(in: full)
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
                // Places in the list, by rank: never sorted.
                var found = [[Int]](repeating: [], count: 8)
                func snapshot() -> [CodeSymbol] { found.joined().map { index.symbols[$0] } }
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
                    for position in start..<end {
                        guard let rank = rank(query, index.entries[position]) else { continue }
                        found[rank].append(position)
                        hasNew = true
                    }
                    start = end
                    if start < count, .now - lastYield >= snapshotInterval, !hasYielded || hasNew {
                        continuation.yield(snapshot())
                        hasYielded = true
                        hasNew = false
                        lastYield = .now
                    }
                } while start < count
                if !Task.isCancelled { continuation.yield(snapshot()) }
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
        let letters: UInt64

        init(_ raw: String) {
            text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            hasSpaces = text.contains(where: \.isWhitespace)
            typed = text.split(whereSeparator: \.isWhitespace).map(String.init)
            words = typed.flatMap { SymbolSearch.words(of: $0) }
            joined = typed.joined()
            letters = SymbolSearch.letters(in: text)
        }

        /// Quick, and `false` for most names: each typed word's letters are in the name, in order.
        func mayMatch(_ entry: Index.Entry) -> Bool {
            letters & ~entry.letters == 0
                && (hasSpaces ? words : [text]).allSatisfy { SymbolSearch.isSubsequence($0, of: entry.full) }
        }
    }

    // MARK: - Ranking

    /// Lower is better; `nil` means no match. The member name's rank is even, the full name's one more.
    /// Without spaces: 0 it is the query, 2 starts with it, 4 contains it, 6 has its letters in order.
    /// With spaces: 0 its words are the search's, 2 the search's start its words in order, 4 in any
    /// order; then 6 every word appears in the name, 7 all the letters do in order.
    static func rank(_ query: Query, _ entry: Index.Entry) -> Int? {
        guard query.mayMatch(entry) else { return nil }
        guard query.hasSpaces else {
            let text = query.text
            if entry.member == text { return 0 }
            if entry.full == text { return 1 }
            if entry.member.hasPrefix(text) { return 2 }
            if entry.full.hasPrefix(text) { return 3 }
            if entry.member.contains(text) { return 4 }
            if entry.full.contains(text) { return 5 }
            return isSubsequence(text, of: entry.member) ? 6 : 7
        }
        guard !query.words.isEmpty else { return nil }
        // Slow, so not kept for every name.
        let fullWords = words(of: entry.name)
        let memberWords = words(of: memberName(entry.name, separator: entry.separator))
        if memberWords == query.words { return 0 }
        if fullWords == query.words { return 1 }
        if startsWordsInOrder(query.words, memberWords) { return 2 }
        if startsWordsInOrder(query.words, fullWords) { return 3 }
        if startsWordsInAnyOrder(query.words, memberWords) { return 4 }
        if startsWordsInAnyOrder(query.words, fullWords) { return 5 }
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
        let name = selection.trimmingCharacters(in: CharacterSet.alphanumerics.union(["_"]).inverted)
        if !name.contains(where: \.isWhitespace), name.contains(where: { $0.isLetter || $0 == "_" }) { return name }
        let words = selection.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        return String(words.joined(separator: " ").prefix(100))
    }

    /// The last part, split at ", ", without leading keywords (`struct point` → `point`).
    static func definedNames(in name: String) -> [String] {
        memberName(name, separator: ".")
            .components(separatedBy: ", ")
            .compactMap { $0.split(separator: " ").last.map(String.init) }
    }

    /// After the last separator: `IsReadOnly` in `List.ICollection<T>.IsReadOnly`.
    static func memberName(_ name: String, separator: Character) -> String {
        guard let dot = name.lastIndex(of: separator), name.index(after: dot) < name.endIndex else { return name }
        return String(name[name.index(after: dot)...])
    }

    /// Names that match, best first, ranked as symbols are. An empty query keeps them all.
    /// What follows the last slash counts most (`parser` finds `feature/parser` before `parser-old/main`).
    static func matchingNames(_ query: String, in names: [String]) -> [String] {
        let query = Query(query)
        guard !query.text.isEmpty else { return names }
        var ranked: [(name: String, rank: Int, index: Int)] = []
        for (index, name) in names.enumerated() {
            guard let score = rank(query, Index.Entry(name, separator: "/")) else { continue }
            ranked.append((name: name, rank: score, index: index))
        }
        ranked.sort { a, b in a.rank != b.rank ? a.rank < b.rank : a.index < b.index }
        return ranked.map { $0.name }
    }

    /// A bit for each of a–z and 0–9 that it has.
    static func letters(in text: String) -> UInt64 {
        text.utf8.reduce(0) { bits, byte in
            switch byte {
            case 97...122: bits | 1 << UInt64(byte - 97)
            case 48...57: bits | 1 << UInt64(byte - 48 + 26)
            default: bits
            }
        }
    }

    /// By bytes: comparing characters is much slower.
    static func isSubsequence(_ query: String, of text: String) -> Bool {
        var remaining = query.utf8[...]
        for byte in text.utf8 where byte == remaining.first {
            remaining = remaining.dropFirst()
            if remaining.isEmpty { return true }
        }
        return remaining.isEmpty
    }
}
