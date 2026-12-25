import Foundation

/// Long code in pieces of a few lines: SwiftUI lays out only those on screen.
nonisolated enum CodePieces {
    static let linesPerPiece = 100

    /// Without the newline between two pieces. One piece even for empty text.
    static func ranges(in text: NSString, linesPerPiece: Int = linesPerPiece) -> [NSRange] {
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

    /// How many columns of white space are before `location` on its line; 0 when there's code before
    /// it.
    static func indentation(before location: Int, in text: NSString) -> Int {
        let start = text.lineRange(for: NSRange(location: min(location, text.length), length: 0)).location
        let before = text.substring(with: NSRange(location: start, length: min(location, text.length) - start))
        guard before.allSatisfy({ $0 == " " || $0 == "\t" }) else { return 0 }
        return TabExpansion.expand(before).count
    }

    static func trimmingTrailingWhitespace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
        return String(text[..<end])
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
