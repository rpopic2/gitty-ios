import Foundation

/// A project's file filter: space-separated words and globs, such as `src/*.swift !*Tests.cs`. A file
/// passes if its path contains every word, matches any glob (or there are none), and nothing after a
/// `!`. A glob without `/` matches the file name, one with it the path; ending in `/`, everything in
/// that folder. `**` crosses folders. Case doesn't matter.
nonisolated struct FileFilter: Equatable, Sendable {
    let text: String
    /// Each must be in the path (lowercased).
    private let words: [String]
    private let includes: [Pattern]
    /// None may be in the path (lowercased).
    private let excludedWords: [String]
    private let excludes: [Pattern]

    init(_ text: String) {
        self.text = text
        var words: [String] = [], includes: [Pattern] = []
        var excludedWords: [String] = [], excludes: [Pattern] = []
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "," }) {
            let excluded = token.hasPrefix("!")
            let body = excluded ? token.dropFirst() : token
            if Self.isWord(body) {
                if excluded { excludedWords.append(body.lowercased()) } else { words.append(body.lowercased()) }
            } else if let pattern = Pattern(body) {
                if excluded { excludes.append(pattern) } else { includes.append(pattern) }
            }
        }
        self.words = words
        self.includes = includes
        self.excludedWords = excludedWords
        self.excludes = excludes
    }

    /// Text to find in the path, not a glob.
    private static func isWord(_ token: Substring) -> Bool {
        !token.isEmpty && !token.contains(where: { "*?/".contains($0) })
    }

    static let none = FileFilter("")

    var isEmpty: Bool { words.isEmpty && includes.isEmpty && excludedWords.isEmpty && excludes.isEmpty }

    /// - Parameter path: inside the project, without a leading `/`.
    func matches(_ path: String) -> Bool {
        guard !isEmpty else { return true }
        let lowered = path.lowercased()
        if excludedWords.contains(where: { lowered.contains($0) }) { return false }
        guard words.allSatisfy({ lowered.contains($0) }) else { return false }
        guard !includes.isEmpty || !excludes.isEmpty else { return true }
        let path = Array(lowered)
        let name = Array(path.split(separator: "/").last ?? [])
        if excludes.contains(where: { $0.matches(path: path, name: name) }) { return false }
        return includes.isEmpty || includes.contains { $0.matches(path: path, name: name) }
    }

    private nonisolated struct Pattern: Equatable, Sendable {
        let glob: [Character]
        let isPath: Bool
        /// `*.cs` and the like, the usual case: just the name's end.
        let suffix: [Character]?

        init?(_ token: Substring) {
            var text = token.lowercased()
            while text.hasPrefix("/") { text.removeFirst() }
            if text.hasSuffix("/") { text += "**" }  // a directory: everything in it
            guard !text.isEmpty else { return nil }
            glob = Array(text)
            isPath = text.contains("/")
            let rest = text.dropFirst()
            suffix = text.hasPrefix("*") && !rest.contains(where: { "*?/".contains($0) }) ? Array(rest) : nil
        }

        func matches(path: [Character], name: [Character]) -> Bool {
            if let suffix {
                return name.count >= suffix.count && name.suffix(suffix.count).elementsEqual(suffix)
            }
            var matcher = GlobMatcher(pattern: glob, text: isPath ? path : name)
            return matcher.matches()
        }
    }
}

/// Remembers each (pattern, text) position tried, so it takes at most pattern × text steps.
private nonisolated struct GlobMatcher {
    let pattern: [Character]
    let text: [Character]
    private var tried: [Int: Bool] = [:]

    init(pattern: [Character], text: [Character]) {
        self.pattern = pattern
        self.text = text
    }

    mutating func matches() -> Bool {
        match(0, 0)
    }

    private mutating func match(_ p: Int, _ t: Int) -> Bool {
        let key = p * (text.count + 1) + t
        if let known = tried[key] { return known }
        let result = step(p, t)
        tried[key] = result
        return result
    }

    private mutating func step(_ p: Int, _ t: Int) -> Bool {
        guard p < pattern.count else { return t == text.count }
        switch pattern[p] {
        case "*" where p + 1 < pattern.count && pattern[p + 1] == "*":
            let next = p + 2
            if next < pattern.count, pattern[next] == "/", match(next + 1, t) { return true }
            for end in t...text.count where match(next, end) { return true }
            return false
        case "*":
            var end = t
            while true {
                if match(p + 1, end) { return true }
                guard end < text.count, text[end] != "/" else { return false }
                end += 1
            }
        case "?":
            return t < text.count && text[t] != "/" && match(p + 1, t + 1)
        case let character:
            return t < text.count && text[t] == character && match(p + 1, t + 1)
        }
    }
}

nonisolated struct ProjectFilterStore: @unchecked Sendable {
    static let standard = ProjectFilterStore(defaults: .standard)

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func text(for projectID: String) -> String {
        defaults.string(forKey: key(for: projectID)) ?? ""
    }

    func filter(for projectID: String) -> FileFilter {
        FileFilter(text(for: projectID))
    }

    func save(_ text: String, for projectID: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: key(for: projectID))
        } else {
            defaults.set(trimmed, forKey: key(for: projectID))
        }
    }

    func remove(for projectID: String) {
        defaults.removeObject(forKey: key(for: projectID))
    }

    private func key(for projectID: String) -> String {
        "projectFilter:" + projectID
    }
}
