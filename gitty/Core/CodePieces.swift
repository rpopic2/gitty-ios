import Foundation

/// Long code in pieces of a few lines: only those near the screen are drawn.
nonisolated enum CodePieces {
    static let linesPerPiece = 100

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
    /// Colored whole, then without line `dropped` (from 0): the declaration, which the title shows. Each
    /// piece knows its first line in the whole code, so line numbers and taps stay right. Empty when that
    /// line was all there is.
    static func texts(_ text: String, leavingOut dropped: Int?, fileExtension: String, highlighted: Bool) -> [CodeText] {
        let colored = highlighted
            ? (SyntaxHighlighter.runs(in: text, fileExtension: fileExtension) ?? []).filter { $0.category != nil }
            : []
        let utf16 = text as NSString
        var starts = [0]  // each line's, and one past the end
        for (index, unit) in text.utf16.enumerated() where unit == 0x0A { starts.append(index + 1) }
        let count = starts.count
        starts.append(utf16.length + 1)
        let parts = dropped.map { [0..<min($0, count), min($0 + 1, count)..<count] } ?? [0..<count]
        var next = 0
        return parts.flatMap { part in
            stride(from: part.lowerBound, to: part.upperBound, by: linesPerPiece).map { ($0, min($0 + linesPerPiece, part.upperBound)) }
        }.map { first, end in
            let range = NSRange(location: starts[first], length: starts[end] - 1 - starts[first])  // not its last newline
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
            return CodeText(string: utf16.substring(with: range), runs: runs, firstLine: first)
        }
    }

    /// A hunk's lines, colored as its file's, each marked added, removed or unchanged with its number.
    static func diffTexts(_ lines: [UnifiedDiff.Line], fileExtension: String, highlighted: Bool) -> [CodeText] {
        let plain = lines.map { TabExpansion.expand($0.text) }.joined(separator: "\n")
        let marks = lines.map { line in
            DiffLineMark(kind: line.kind, number: line.kind == .removed ? line.oldNumber : line.newNumber ?? line.oldNumber)
        }
        return texts(plain, leavingOut: nil, fileExtension: fileExtension, highlighted: highlighted).map { piece in
            CodeText(string: piece.string, runs: piece.runs, firstLine: piece.firstLine,
                     diffLines: Array(marks.dropFirst(piece.firstLine).prefix(linesPerPiece)))
        }
    }
}
