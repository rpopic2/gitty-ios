import Foundation

/// What was selected for a comment.
nonisolated struct ReviewSelection: Equatable, Sendable {
    /// The file, as the reader of the review knows it: the path in the repository for project
    /// files, otherwise the URL.
    var location: String
    /// 1-based.
    var startLine: Int
    var code: String
    /// For the code fence (`c`, `swift`…), from the file extension.
    var language: String?
}

/// Lines selected in a diff, for a comment.
nonisolated struct ReviewDiffSelection: Equatable, Sendable {
    /// The file's path in the repository after the change.
    var path: String
    /// Where the selected lines start in the file before the change (removed and unchanged
    /// lines) and after it (added and unchanged ones). `nil` for a side with none.
    var oldLine: Int?
    var newLine: Int?
    /// The selected lines as a unified diff: `+`, `-` or a space first.
    var diff: String
}

/// Building the review text, in Markdown: a heading with the file and its line, that line in a
/// fenced block (with its language), then the comment.
nonisolated enum ReviewText {
    /// What a new comment adds. The cursor goes at its end, ready for typing.
    static func block(for selection: ReviewSelection) -> String {
        // The selection's first line with something on it, and its number.
        let lines = selection.code.components(separatedBy: "\n")
        let index = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? 0
        let line = lines.indices.contains(index) ? trimmingTrailingWhitespace(lines[index]) : ""
        return block(location: selection.location, line: selection.startLine + index,
                     preview: line, language: selection.language)
    }

    /// `### path:line`, then the line in a fenced block, then room for the comment.
    private static func block(location: String, line: Int, preview: String, language: String?) -> String {
        guard !preview.isEmpty else { return "### \(location):\(line)\n\n" }
        return "### \(location):\(line)\n```\(language ?? "")\n\(preview)\n```\n\n"
    }

    private static func trimmingTrailingWhitespace(_ text: String) -> String {
        var text = text
        while let last = text.last, last.isWhitespace { text.removeLast() }
        return text
    }

    /// A comment on a whole file or folder: just its path (a folder's ends with `/`), no code.
    static func block(forPath path: String) -> String {
        "### \(path)\n\n"
    }

    /// A comment on lines of a diff: the file and the line of its first change (after the
    /// change; before it, for a removed line), and that line, `+` or `-` first, in a `diff` fence.
    static func block(for selection: ReviewDiffSelection) -> String {
        let lines = selection.diff.components(separatedBy: "\n").filter { !$0.isEmpty }
        let index = lines.firstIndex { $0.hasPrefix("+") || $0.hasPrefix("-") } ?? 0
        guard lines.indices.contains(index) else {
            return "### \(selection.path):\(selection.newLine ?? selection.oldLine ?? 1)\n\n"
        }
        let before = lines[..<index]
        let line: Int
        if lines[index].hasPrefix("-") {
            // Its number before the change: the lines before it there (all but added ones).
            line = (selection.oldLine ?? 1) + before.filter { !$0.hasPrefix("+") }.count
        } else {
            line = (selection.newLine ?? 1) + before.filter { !$0.hasPrefix("-") }.count
        }
        return block(location: selection.path, line: line,
                     preview: trimmingTrailingWhitespace(lines[index]), language: "diff")
    }

    /// The review with a new comment added at the end, after a blank line. Trailing blank lines
    /// of the draft are dropped first. Each comment names its file.
    static func appending(_ block: String, to draft: String) -> String {
        var trimmed = draft
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        return trimmed.isEmpty ? block : trimmed + "\n\n" + block
    }

    /// The 1-based lines a selection covers, from its first character to its last. A selection
    /// that ends with a line break (a whole line selected) ends on that line, not the next.
    static func lines(of range: NSRange, in text: NSString) -> (start: Int, end: Int) {
        let start = lineNumber(at: range.location, in: text)
        let last = max(NSMaxRange(range) - 1, range.location)
        return (start, max(start, lineNumber(at: last, in: text)))
    }

    /// The 1-based line of the character at `location`.
    static func lineNumber(at location: Int, in text: NSString) -> Int {
        let end = min(max(location, 0), text.length)
        var line = 1
        var search = NSRange(location: 0, length: end)
        while true {
            let found = text.range(of: "\n", options: .literal, range: search)
            guard found.location != NSNotFound else { return line }
            line += 1
            let next = NSMaxRange(found)
            search = NSRange(location: next, length: end - next)
        }
    }

    /// How the review names a file: its path in the repository when it belongs to a project,
    /// otherwise its URL.
    static func location(for url: URL, projects: [ProjectInfo]) -> String {
        let address = url.absoluteString
        for project in projects {
            guard let prefix = project.rawURL(for: "")?.absoluteString, address.hasPrefix(prefix) else { continue }
            let path = String(address.dropFirst(prefix.count))
            return path.removingPercentEncoding ?? path
        }
        return address
    }

    /// The code fence language for a file.
    static func language(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }
}
