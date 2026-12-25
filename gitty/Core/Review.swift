import Foundation

/// For a comment.
nonisolated struct ReviewSelection: Equatable, Sendable {
    /// The path in the repository for project files, otherwise the URL.
    var location: String
    /// 1-based.
    var startLine: Int
    var code: String
    /// For the code fence, from the file extension.
    var language: String?
}

nonisolated struct ReviewDiffSelection: Equatable, Sendable {
    /// After the change.
    var path: String
    /// Where the lines start before the change, and after it. `nil` for a side with none.
    var oldLine: Int?
    var newLine: Int?
    /// As a unified diff.
    var diff: String
}

/// The review's Markdown: a heading with the file and line, that line in a fenced block, then the
/// comment.
nonisolated enum ReviewText {
    /// The cursor goes at its end.
    static func block(for selection: ReviewSelection) -> String {
        // The first line with something on it.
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

    /// On a whole file or folder (whose path ends with `/`): no code.
    static func block(forPath path: String) -> String {
        "### \(path)\n\n"
    }

    /// The line of its first change (before the change, for a removed line), in a `diff` fence.
    static func block(for selection: ReviewDiffSelection) -> String {
        let lines = selection.diff.components(separatedBy: "\n").filter { !$0.isEmpty }
        let index = lines.firstIndex { $0.hasPrefix("+") || $0.hasPrefix("-") } ?? 0
        guard lines.indices.contains(index) else {
            return "### \(selection.path):\(selection.newLine ?? selection.oldLine ?? 1)\n\n"
        }
        let before = lines[..<index]
        let line: Int
        if lines[index].hasPrefix("-") {
            // Its number before the change: added lines don't count.
            line = (selection.oldLine ?? 1) + before.filter { !$0.hasPrefix("+") }.count
        } else {
            line = (selection.newLine ?? 1) + before.filter { !$0.hasPrefix("-") }.count
        }
        return block(location: selection.path, line: line,
                     preview: trimmingTrailingWhitespace(lines[index]), language: "diff")
    }

    /// After a blank line.
    static func appending(_ block: String, to draft: String) -> String {
        var trimmed = draft
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        return trimmed.isEmpty ? block : trimmed + "\n\n" + block
    }

    /// 1-based. A selection that ends with a line break ends on that line, not the next.
    static func lines(of range: NSRange, in text: NSString) -> (start: Int, end: Int) {
        let start = lineNumber(at: range.location, in: text)
        let last = max(NSMaxRange(range) - 1, range.location)
        return (start, max(start, lineNumber(at: last, in: text)))
    }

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

    /// The path in the repository in a project, otherwise the URL.
    static func location(for url: URL, projects: [ProjectInfo]) -> String {
        let address = url.absoluteString
        for project in projects {
            guard let prefix = project.rawURL(for: "")?.absoluteString, address.hasPrefix(prefix) else { continue }
            let path = String(address.dropFirst(prefix.count))
            return path.removingPercentEncoding ?? path
        }
        return address
    }

    static func language(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }
}
