import Foundation

/// Lines of a file, 1-based, both included.
nonisolated struct LineRange: Hashable, Sendable {
    let file: URL
    let start: Int
    let end: Int
}

/// Some lines of a file as an entry of a list (a card), like a symbol's.
nonisolated enum LineEntries {
    /// An entry for some lines: from the start of the first to the end of the last (without
    /// its line break), named after its first line that isn't blank. `nil` when the file is
    /// shorter now than where the lines start.
    static func entry(for lines: LineRange, in text: NSString, lineStarts starts: [Int], id: Int) -> CodeSymbol? {
        let first = max(1, lines.start)
        guard first <= starts.count else { return nil }
        let last = min(max(first, lines.end), starts.count)
        let location = starts[first - 1]
        var endLocation = last < starts.count ? starts[last] : text.length
        if endLocation > location, text.character(at: endLocation - 1) == 0x0A { endLocation -= 1 }
        if endLocation > location, text.character(at: endLocation - 1) == 0x0D { endLocation -= 1 }
        let range = NSRange(location: location, length: endLocation - location)
        let code = text.substring(with: range)
        let rows = code.split(separator: "\n", omittingEmptySubsequences: false)
        let title = rows.lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let preview = rows.prefix(SymbolIndexer.previewLineCount).joined(separator: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        return CodeSymbol(id: id, name: title ?? String(localized: "Blank Lines"), kind: .lines, range: range,
                          line: first, preview: preview, fileURL: lines.file, endLine: last)
    }

    /// Where each line starts (UTF-16), the first at 0.
    static func lineStarts(of text: NSString) -> [Int] {
        var starts = [0]
        var index = 0
        while index < text.length {
            let found = text.range(of: "\n", options: .literal, range: NSRange(location: index, length: text.length - index))
            guard found.location != NSNotFound else { break }
            index = NSMaxRange(found)
            if index < text.length { starts.append(index) }
        }
        return starts
    }
}
