import Foundation

/// For a comment.
nonisolated struct ReviewSelection: Equatable, Sendable {
    /// In the repository.
    var path: String
    /// 1-based.
    var startLine: Int
    var code: String
    /// For the code fence, from the file extension.
    var language: String?
    /// By hand, on a page: all of it is quoted. A block held in a list is too long: only a line.
    var isSelected: Bool
}

/// The review's Markdown: a heading with the file and lines, the lines in a fenced block, then the
/// comment.
nonisolated enum ReviewText {
    /// The cursor goes at its end.
    static func codeBlock(for selection: ReviewSelection) -> String {
        // Without the empty lines around it.
        let lines = selection.code.components(separatedBy: "\n")
        func hasText(_ line: String) -> Bool { !line.trimmingCharacters(in: .whitespaces).isEmpty }
        let first = lines.firstIndex(where: hasText) ?? 0
        let last = selection.isSelected ? lines.lastIndex(where: hasText) ?? first : first
        return block(path: selection.path, start: selection.startLine + first, end: selection.startLine + last,
                     preview: lines[first...last].joined(separator: "\n"), language: selection.language)
    }

    /// `### path:line` (or `:first-last`), then the lines in a fenced block, then room for the comment.
    private static func block(path: String, start: Int, end: Int, preview: String, language: String?) -> String {
        let heading = "### \(path):\(start)" + (end > start ? "-\(end)" : "") + "\n"
        let preview = preview.trimmingTrailingWhitespace()
        return preview.isEmpty ? heading + "\n" : heading + "```\(language ?? "")\n\(preview)\n```\n\n"
    }

    /// In a `diff` fence: all of them when they were selected, or only the first changed one. Numbered as
    /// after the change, but removed lines by themselves as before it.
    static func diffBlock(for lines: [UnifiedDiff.Line], of path: String, isSelected: Bool) -> String {
        let first = lines.firstIndex { $0.kind == .added || $0.kind == .removed } ?? 0
        let quoted = isSelected ? lines : Array(lines[first...].prefix(1))
        let after = quoted.compactMap(\.newNumber)
        let numbers = after.isEmpty ? quoted.compactMap(\.oldNumber) : after
        return block(path: path, start: numbers.first ?? 1, end: numbers.last ?? 1,
                     preview: quoted.map(\.marked).joined(separator: "\n"), language: "diff")
    }

    /// After a blank line.
    static func appending(_ block: String, to draft: String) -> String {
        let trimmed = draft.trimmingTrailingWhitespace()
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

    static func language(for url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }
}
