import SwiftUI

/// A file to look through, with its symbols for the one each occurrence is in. A diff's (`entry.diff`)
/// is looked through as its card shows it.
nonisolated struct OccurrenceFile: Sendable {
    let url: URL
    let entry: CodeSymbol
    let symbols: [CodeSymbol]
}

/// Where a word is used in the project's downloaded files that pass its filter. Each occurrence is its
/// line (and the two after it) under its file; tap one for its card. Files not downloaded are left out
/// (`skippedFiles`).
@MainActor @Observable
final class OccurrenceSearch: ResultsPageSearch, StackPageContent {
    private(set) var lookup: OccurrenceTerm
    var term: String { lookup.text }
    /// Edited in its page's capsule: it looks again, by the text alone unless it's back to the
    /// identifier it started with.
    var query: String {
        get { lookup.text }
        set {
            guard newValue != lookup.text else { return }
            let identifier = lookup.identifier?.name == newValue ? lookup.identifier : nil
            lookup = OccurrenceTerm(text: newValue, identifier: identifier)
            restart()
        }
    }
    private(set) var resultsQuery = ""
    /// The card it was found from.
    let source: AnyHashable
    /// Each file's entry, then its occurrences' lines.
    private(set) var entries: [CodeSymbol] = []
    private(set) var version = 0
    private(set) var count = 0
    private(set) var isSearching = true
    let skippedFiles: Int
    @ObservationIgnored let collapsed = CollapsedCodeStore.temporary()
    @ObservationIgnored private let files: [OccurrenceFile]
    @ObservationIgnored private let diff: DiffModel?

    // As a results page (`ResultsPageSearch`).
    var results: [CodeSymbol] { entries }
    var isPending: Bool { isSearching || resultsQuery != lookup.text }
    var startsEditing: Bool { false }
    var symbolName: String { "text.magnifyingglass" }
    var placeholder: String { String(localized: "Find Occurrences") }
    var note: String? {
        skippedFiles == 0 ? nil : String(localized: "\(skippedFiles) files that aren’t downloaded weren’t searched.")
    }

    /// What an occurrence's line opens: its page among `pages`, and its line there (0-based).
    struct Place {
        let page: Int
        let line: Int
    }
    @ObservationIgnored private(set) var places: [Int: Place] = [:]
    /// One per occurrence, in order, with each one's line.
    @ObservationIgnored private(set) var pages: [CodeSymbol] = []
    @ObservationIgnored private(set) var pageLines: [Int: Int] = [:]

    @ObservationIgnored private var task: Task<Void, Never>?
    /// The list's ids; the pages' have their own. Neither is a place in the full list.
    @ObservationIgnored private var nextEntryID = 10_000_000
    @ObservationIgnored private var nextPageID = 20_000_000

    /// - Parameter diff: the files it changes are its own, in place of those in `files`.
    init(query: OccurrenceTerm, source: AnyHashable, files: [OccurrenceFile], skippedFiles: Int, diff: DiffModel?) {
        lookup = query
        self.source = source
        self.files = files
        self.skippedFiles = skippedFiles
        self.diff = diff
        restart()
    }

    /// For `lookup`.
    private func restart() {
        task?.cancel()
        entries = []
        places = [:]
        pages = []
        pageLines = [:]
        count = 0
        version += 1
        let text = lookup.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            resultsQuery = text
            isSearching = false
            return
        }
        isSearching = true
        let query = lookup, own = files, diff = diff
        // Held weakly, so it stops once its page is gone.
        task = Task { [weak self] in
            var files = own
            if let diff {
                await diff.loaded()
                let changed = diff.files, addresses = Set(changed.map(\.fileURL))
                files = changed.map { OccurrenceFile(url: $0.fileURL, entry: $0, symbols: []) }
                    + own.filter { !addresses.contains($0.url) }
            }
            await Self.search(files, for: query, projectID: diff?.projectID ?? "") { self?.publish($0) }
            guard !Task.isCancelled, let self else { return }
            resultsQuery = query.text
            isSearching = false
        }
    }

    /// No stack has its page anymore.
    deinit { task?.cancel() }

    /// A few files side by side, their occurrences kept in file order.
    private static func search(_ files: [OccurrenceFile], for query: OccurrenceTerm, projectID: String,
                               publish: ([(OccurrenceFile, [Found])]) -> Void) async {
        var lastPublish = ContinuousClock.now
        var pending: [(OccurrenceFile, [Found])] = []
        let width = max(2, ProcessInfo.processInfo.activeProcessorCount)
        var start = 0
        while start < files.count {
            guard !Task.isCancelled else { return }
            let chunk = Array(files[start..<min(start + width, files.count)])
            start += chunk.count
            let found = await withTaskGroup(of: (Int, [Found]).self) { group in
                for (index, file) in chunk.enumerated() {
                    group.addTask(priority: .userInitiated) {
                        if let part = file.entry.diff {
                            return (index, await Self.find(query, in: part, file: file, projectID: projectID))
                        }
                        guard let text = await FileTextCache.shared.text(of: file.url) else { return (index, []) }
                        return (index, Self.find(query, in: text, file: file))
                    }
                }
                var found = [[Found]](repeating: [], count: chunk.count)
                for await (index, result) in group { found[index] = result }
                return found
            }
            guard !Task.isCancelled else { return }  // a newer search has started
            for (file, result) in zip(chunk, found) where !result.isEmpty { pending.append((file, result)) }
            // So the list isn't rebuilt for every file.
            if ContinuousClock.now - lastPublish > .milliseconds(250) {
                publish(pending)
                pending = []
                lastPublish = .now
            }
        }
        guard !Task.isCancelled else { return }
        publish(pending)
    }

    private func publish(_ batch: [(OccurrenceFile, [Found])]) {
        guard !batch.isEmpty else { return }
        var entries = entries
        for (file, found) in batch {
            var title = file.entry.moved(to: takeEntryID())
            title.isIndexed = true  // `find` read it
            entries.append(title)
            for occurrence in found {
                let pageID = takePageID()
                pages.append(occurrence.page.moved(to: pageID))
                pageLines[pageID] = occurrence.lineInPage
                let entryID = takeEntryID()
                entries.append(occurrence.line.moved(to: entryID))
                places[entryID] = Place(page: pageID, line: occurrence.lineInPage)
                count += 1
            }
        }
        self.entries = entries
        resultsQuery = lookup.text
        version += 1
    }

    private func takeEntryID() -> Int {
        defer { nextEntryID += 1 }
        return nextEntryID
    }

    private func takePageID() -> Int {
        defer { nextPageID += 1 }
        return nextPageID
    }

    /// An occurrence's line, the page it opens (the innermost symbol it's in, or the lines around it),
    /// and its line there.
    nonisolated struct Found: Sendable {
        let line: CodeSymbol
        let page: CodeSymbol
        let lineInPage: Int
    }

    /// In its text as the card has it, so a line's number is its place there.
    nonisolated private static func find(_ query: OccurrenceTerm, in part: DiffPart, file: OccurrenceFile,
                                         projectID: String) async -> [Found] {
        guard let sides = part.sides,
              let patch = try? await DiffContents.patch(of: part.path, sides: sides, projectID: projectID, wholeFile: true)
        else { return [] }
        let lines = UnifiedDiff(patch).lines
        func isCode(_ line: UnifiedDiff.Line) -> Bool { line.kind != .hunk && line.kind != .note }
        let text = lines.map { isCode($0) ? $0.text : "" }.joined(separator: "\n")
        let starts = LineEntries.lineStarts(of: text as NSString)
        let ranges = Occurrences.ranges(of: query, in: text, fileExtension: file.url.pathExtension)
        return Set(ranges.map { Occurrences.line(of: $0.location, lineStarts: starts) }).sorted().map { index in
            var shown = part
            shown.lines = Array(lines[index...].prefix(3).prefix(while: isCode))
            let line = CodeSymbol(id: 0, name: lines[index].text.trimmingCharacters(in: .whitespaces), kind: .hunk,
                                  // A removed and an added line can have one number: this tells them apart.
                                  range: NSRange(location: index, length: 0),
                                  line: lines[index].newNumber ?? lines[index].oldNumber ?? 1,
                                  preview: DiffContents.preview(of: shown.lines), fileURL: file.url, diff: shown)
            return Found(line: line, page: file.entry, lineInPage: index)
        }
    }

    nonisolated static func find(_ query: OccurrenceTerm, in string: String, file: OccurrenceFile) -> [Found] {
        let ranges = Occurrences.ranges(of: query, in: string, fileExtension: file.url.pathExtension)
        guard !ranges.isEmpty else { return [] }
        let text = string as NSString
        let starts = LineEntries.lineStarts(of: text)
        // Not read yet: read here, only for a file with occurrences.
        let symbols = file.entry.isIndexed ? file.symbols.filter { $0.kind != .file } : SymbolIndexer.index(string, of: file.url)
        var found: [Found] = []
        var lastLine = -1
        for range in ranges {
            let line = Occurrences.line(of: range.location, lineStarts: starts)  // 0-based
            guard line != lastLine else { continue }  // one entry per line
            lastLine = line
            guard let entry = LineEntries.entry(for: LineRange(file: file.url, start: line + 1, end: line + 3),
                                                  in: text, lineStarts: starts, id: 0)
            else { continue }
            let inside = symbols
                .filter { NSLocationInRange(range.location, $0.range) && NSMaxRange($0.range) <= text.length }
                .min { $0.range.length < $1.range.length }
            let page = inside ?? LineEntries.entry(
                for: LineRange(file: file.url, start: max(1, line + 1 - 10), end: line + 1 + 10),
                in: text, lineStarts: starts, id: 0) ?? entry
            let pageStart = Occurrences.line(of: page.range.location, lineStarts: starts)
            found.append(Found(line: entry, page: page, lineInPage: line - pageStart))
        }
        return found
    }
}
