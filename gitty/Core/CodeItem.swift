import Foundation

/// A thing in the code, kept to find it again later (a card of a stack set aside): a whole file,
/// a symbol, or some lines.
nonisolated enum CodeItem: Codable, Hashable, Sendable {
    /// A whole file: its entry and all its symbols, whatever they become as it changes.
    case file(URL)
    /// One symbol, found again by its file, kind and name (see `SymbolRef`).
    case symbol(SymbolRef)
    /// Some lines of a file, a selection on a page.
    case lines(LineRange)

    var file: URL {
        switch self {
        case .file(let url): url
        case .symbol(let symbol): symbol.file
        case .lines(let lines): lines.file
        }
    }

    /// The same thing: a symbol is the same one wherever it has moved to in its file.
    func isSame(as other: CodeItem) -> Bool {
        switch (self, other) {
        case (.file(let lhs), .file(let rhs)): lhs == rhs
        case (.symbol(let lhs), .symbol(let rhs)): lhs.file == rhs.file && lhs.kind == rhs.kind && lhs.name == rhs.name
        case (.lines(let lhs), .lines(let rhs)): lhs == rhs
        default: false
        }
    }

    /// The item for an entry in the list: a file's entry is the whole file, lines are lines,
    /// anything else that symbol.
    /// - Parameter openFile: the file that symbols without a `fileURL` are in.
    init(_ symbol: CodeSymbol, openFile: URL) {
        let file = symbol.fileURL ?? openFile
        switch symbol.kind {
        case .file:
            self = .file(file)
        case .lines:
            self = .lines(LineRange(file: file, start: symbol.line, end: symbol.endLine ?? symbol.line))
        default:
            self = .symbol(SymbolRef(file: file, name: symbol.name, kind: symbol.kind.rawValue,
                                       location: symbol.range.location))
        }
    }
}

/// A symbol, kept. Files change, so it's kept by name: it's the symbol of that kind and
/// name in its file, the one nearest where it was when several share the name (overloads).
nonisolated struct SymbolRef: Codable, Hashable, Sendable {
    let file: URL
    let name: String
    /// `CodeSymbol.Kind`'s raw value.
    let kind: String
    /// Where it started in its file (UTF-16) when it was added.
    let location: Int
}

/// Lines of a file, 1-based, both included.
nonisolated struct LineRange: Codable, Hashable, Sendable {
    let file: URL
    let start: Int
    let end: Int
}

// MARK: - Lines as entries

/// Some lines of a file as an entry of a list (a card), like a symbol's.
nonisolated enum LineEntries {
    /// The entry a kept item is now in `symbols` (each file's entry, then its symbols): a whole
    /// file's entry; the symbol of its kind and name nearest where it was (overloads share a
    /// name); or its lines, from `text` (the file's text), as an entry of their own.
    /// - Parameter openFile: the file that symbols without a `fileURL` are in.
    static func symbol(for item: CodeItem, in symbols: [CodeSymbol], openFile: URL, text: NSString?) -> CodeSymbol? {
        switch item {
        case .file(let url):
            return symbols.first { $0.kind == .file && ($0.fileURL ?? openFile) == url }
        case .symbol(let wanted):
            return symbols
                .filter { ($0.fileURL ?? openFile) == wanted.file && $0.kind.rawValue == wanted.kind && $0.name == wanted.name }
                .min { abs($0.range.location - wanted.location) < abs($1.range.location - wanted.location) }
        case .lines(let lines):
            guard let text,
                  let file = symbols.first(where: { $0.kind == .file && ($0.fileURL ?? openFile) == lines.file })
            else { return nil }
            // From its file and lines, like the list's ids (`CodeSymbol.stableID`): the same each
            // time, and not one of the list's.
            let id = CodeSymbol.stableID(fileHash: CodeSymbol.fileHash("lines:" + lines.file.absoluteString),
                                         index: lines.start &* 1_000_003 &+ lines.end)
            return entry(for: lines, in: text, lineStarts: lineStarts(of: text), id: id, fileURL: file.fileURL)
        }
    }

    /// An entry for some lines: from the start of the first to the end of the last (without
    /// its line break), named after its first line that isn't blank. `nil` when the file is
    /// shorter now than where the lines start.
    static func entry(for lines: LineRange, in text: NSString, lineStarts starts: [Int], id: Int,
                      fileURL: URL?) -> CodeSymbol? {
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
                          line: first, preview: preview, fileURL: fileURL, endLine: last)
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
