import Foundation

/// Long code in pieces of a few lines: only those near the screen are drawn.
nonisolated enum CodePieces {
    static let linesPerPiece = 100

    /// Without the newline between two pieces. One piece even for empty text.
    static func ranges(in text: NSString) -> [NSRange] {
        var ranges: [NSRange] = []
        var start = 0
        var lines = 0
        var index = 0
        while index < text.length {
            let found = text.range(of: "\n", options: .literal, range: NSRange(location: index, length: text.length - index))
            guard found.location != NSNotFound else { break }
            lines += 1
            index = NSMaxRange(found)
            if lines == linesPerPiece, index < text.length {
                ranges.append(NSRange(location: start, length: found.location - start))
                start = index
                lines = 0
            }
        }
        ranges.append(NSRange(location: start, length: text.length - start))
        return ranges
    }

    /// With its tabs expanded, and as far left as its first line: without the white space before
    /// `range`, unless there's code there too.
    static func code(in range: NSRange, of text: NSString) -> String {
        let code = TabExpansion.expand(text.substring(with: range))
        let start = text.lineRange(for: NSRange(location: range.location, length: 0)).location
        let before = text.substring(with: NSRange(location: start, length: range.location - start))
        guard !before.isEmpty, before.allSatisfy({ $0 == " " || $0 == "\t" }) else { return code }
        let indent = TabExpansion.expand(before).count
        return code.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { line in Substring(line.dropFirst(min(indent, line.prefix { $0 == 0x20 }.count))) }
            .joined(separator: "\n")
    }
}

nonisolated extension String {
    func trimmingTrailingWhitespace() -> String {
        var end = endIndex
        while end > startIndex, self[index(before: end)].isWhitespace { end = index(before: end) }
        return String(self[..<end])
    }
}

/// One piece of a symbol's code, ready to be laid out.
nonisolated struct CodeText: Equatable, Sendable {
    let string: String
    let runs: [SyntaxHighlighter.Run]
    /// Counted from the block's first (0).
    let firstLine: Int
    var diffLines: [DiffLineMark]? = nil
}

/// A hunk line's kind and number (the old file's for a removed line).
nonisolated struct DiffLineMark: Equatable, Sendable {
    let kind: UnifiedDiff.Line.Kind
    let number: Int?
}

nonisolated extension CodePieces {
    /// The text is parsed once, whole.
    static func texts(_ text: String, fileExtension: String, highlighted: Bool) -> [CodeText] {
        let utf16 = text as NSString
        let colored = highlighted
            ? (SyntaxHighlighter.runs(in: text, fileExtension: fileExtension) ?? []).filter { $0.category != nil }
            : []
        var next = 0
        var firstLine = 0
        return ranges(in: utf16).map { range in
            while next < colored.count, NSMaxRange(colored[next].range) <= range.location { next += 1 }
            var runs: [SyntaxHighlighter.Run] = []
            var index = next
            while index < colored.count, colored[index].range.location < NSMaxRange(range) {
                let part = NSIntersectionRange(colored[index].range, range)
                if part.length > 0 {
                    runs.append(.init(range: NSRange(location: part.location - range.location, length: part.length),
                                      category: colored[index].category))
                }
                index += 1
            }
            let string = utf16.substring(with: range)
            let piece = CodeText(string: string, runs: runs, firstLine: firstLine)
            firstLine += string.utf8.reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
            return piece
        }
    }
}
