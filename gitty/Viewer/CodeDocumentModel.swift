import Foundation
import SwiftUI

/// The open file's project at the Code level: every file's symbols, the pages' texts, whether the
/// file is downloading, and the bottom bar.
@MainActor @Observable
final class CodeDocumentModel {
    let url: URL
    var fileName: String { url.displayFileName }

    /// The project's files, in path order: each one's entry, then its symbols (`nil` until they're
    /// listed). Those whose symbols aren't known yet are just their titles, until they're read.
    private(set) var symbols: [CodeSymbol]?
    /// Why the open file couldn't be downloaded.
    private(set) var loadError: String?
    /// The project the open file is in (once the project's symbols are loaded). `nil` for a
    /// file that isn't in a project.
    private(set) var symbolsProjectID: String?
    /// When that project's files were checked out, as shown (`nil`: it isn't cloned).
    private var checkedOutAt: Date?
    /// That project's name, for its top folder at the Code level.
    private(set) var symbolsProjectTitle: String?
    /// Where the list's files are, for what's collapsed at the Code level (`CollapsedCodeStore`):
    /// the project's raw address prefix, or the open file's address outside projects.
    private(set) var collapseScope: String
    /// Pages' text: a file's (for its symbols' pages), or a file's whole diff. Loaded when a page
    /// needs it; the last few are kept.
    private var pageTexts: [PageKey: PageText] = [:]
    @ObservationIgnored private var pageOrder: [PageKey] = []
    @ObservationIgnored private var pageLoads: [PageKey: Task<Void, Never>] = [:]
    private static let keptPageTexts = 8

    private enum PageKey: Hashable {
        case file(URL)
        /// A file's whole diff between two commits (by its path).
        case diff(String, DiffSides)
    }

    private struct PageText {
        let text: NSAttributedString
        /// The diff it shows, line for line (for comments).
        var diff: UnifiedDiff? = nil
    }

    private(set) var isBarCollapsed = false

    /// The file is being downloaded.
    private(set) var isFetching = false

    /// Set when a pull-to-refresh fails while text is on screen.
    var refreshError: String?

    private let store: DocumentStore
    @ObservationIgnored private var files: [ProjectSymbolIndex.FileSymbols] = []
    /// Each of `files`' place, by its URL.
    @ObservationIgnored private var filePlaces: [URL: Int] = [:]
    /// Files found not to be text while indexing: left out of the list.
    @ObservationIgnored private var notTextFiles: Set<URL> = []
    /// Listing the project's files (again: the last one asked for wins).
    @ObservationIgnored private var listingTask: Task<Void, Never>?
    /// The project's files whose symbols aren't known yet, in path order (`nextPending` goes
    /// through them), and those asked for first (their titles came on screen).
    @ObservationIgnored private var pendingFiles: [URL] = []
    @ObservationIgnored private var pendingSet: Set<URL> = []
    @ObservationIgnored private var nextPending = 0
    @ObservationIgnored private var priorityFiles: [URL] = []
    @ObservationIgnored private var indexingTask: Task<Void, Never>?
    @ObservationIgnored private var indexingProject: ProjectInfo?
    @ObservationIgnored private var lastSearchPrepare = ContinuousClock.now - .seconds(60)
    /// Symbols kept for the whole project at most, read in the background: past it, only the
    /// files that show are read (a project as big as Linux has millions).
    static let backgroundSymbolLimit = 400_000

    /// How far reading the project's symbols has got, while it goes on (or has stopped at
    /// `backgroundSymbolLimit`): for search, which finds only what's been read.
    struct IndexingProgress: Equatable {
        let done: Int
        let total: Int
        /// Stopped at the limit: the rest are read as they show.
        let isPaused: Bool
    }
    private(set) var indexingProgress: IndexingProgress?
    /// The symbols' names, prepared for searching (built in the background for each new list).
    @ObservationIgnored private var searchIndex: SymbolSearch.Index?
    @ObservationIgnored private var indexTask: Task<Void, Never>?

    init(url: URL, store: DocumentStore) {
        self.url = url
        self.store = store
        collapseScope = url.absoluteString
    }

    // MARK: - Loading

    /// Lists the project's files, the open one downloaded first if it isn't saved.
    func load() async {
        loadError = nil
        await findProject()  // first: the bar and the sidebar follow it even if the file can't be read
        if await store.cached(url) == nil {
            guard !isFetching else { return }
            isFetching = true
            defer { isFetching = false }
            do {
                _ = try await store.fetch(url)
                ProjectSizes.shared.invalidate(symbolsProjectID)
            } catch {
                loadError = error.localizedDescription
                return
            }
        }
        listFiles()
    }

    /// For a file in a clone: pulls the clone (the branch's latest commit) and, if that changed
    /// anything, lists the project's files again. `nil` for other files.
    private func pullIfCloned(_ file: URL) async -> Bool? {
        guard let location = CloneIndex.shared.location(of: file) else { return nil }
        let projectID = location.record.projectID
        do {
            let isMoved = try await CloneStore.shared.pull(projectID: projectID)
            if isMoved { _ = try? await ProjectStore.shared.tree(for: projectID, refresh: true) }
            CloneChanges.shared.didChange(projectID)
            projectChanged()
            return isMoved
        } catch {
            refreshError = error.localizedDescription
            return false
        }
    }

    /// The project changed. If other files are checked out than those shown (or it was cloned, or
    /// its clone deleted): listed again, and those that changed read again.
    func projectChanged() {
        guard let projectID = symbolsProjectID else { return }
        let record = CloneIndex.shared.record(forProject: projectID)
        let rawPrefix = record?.rawPrefix ?? collapseScope
        // At another branch's addresses, the open file moves there (`BrowserView`), on a new screen.
        guard record?.checkedOutAt != checkedOutAt, url.absoluteString.hasPrefix(rawPrefix) else { return }
        checkedOutAt = record?.checkedOutAt
        loadError = nil  // it may be here now
        forgetPageTexts()
        listFiles()
    }

    /// The code font changed: pages' texts are styled again as they show.
    func restyle() {
        forgetPageTexts()
    }

    /// Pull to refresh on a file's page: downloads the file again (a clone's pulls instead). Its
    /// page shows the new text once it's loaded, and its symbols are read again.
    func refresh(file: URL) async {
        guard await pullIfCloned(file) == nil else { return }
        do {
            _ = try await store.fetch(file)
            ProjectSizes.shared.invalidate(symbolsProjectID)
            forgetPageTexts()
            listFiles()  // only the changed one is read again
        } catch {
            refreshError = error.localizedDescription
        }
    }

    /// The open file's project: `symbolsProjectID`, its title and its files' scope.
    @discardableResult
    func findProject() async -> ProjectInfo? {
        let projects = await ProjectStore.shared.projects()
        let project = ProjectSymbolIndex.project(containing: url, in: projects)
        if let project, let prefix = ProjectSymbolIndex.prefix(of: project), collapseScope != prefix {
            collapseScope = prefix
        }
        if let project, symbolsProjectID != project.id {
            symbolsProjectID = project.id
            symbolsProjectTitle = project.title
            checkedOutAt = CloneIndex.shared.record(forProject: project.id)?.checkedOutAt
        }
        return project
    }

    /// Lists the project's files that its filter lets through, each with its symbols if they're
    /// known, then reads the rest (`startIndexing`). In a Web project, those not downloaded come in
    /// too, from its file list, as titles that download them.
    func listFiles() {
        listingTask?.cancel()
        listingTask = Task {
            let project = await findProject()
            var listed: [ProjectSymbolIndex.FileSymbols] = []
            var stale: Set<URL> = []
            if let project {
                let filter = ProjectFilterStore.standard.filter(for: project.id)
                let listing = await ProjectSymbolIndex.shared.listing(in: project, matching: filter, orOpened: url)
                stale = listing.stale
                // A clone has every file: none to add from the file list (and its order stays Git's).
                let isCloned = CloneIndex.shared.record(forProject: project.id) != nil
                let tree = isCloned ? nil : (try? await ProjectStore.shared.tree(for: project.id))?.1
                listed = await Task.detached(priority: .userInitiated) {
                    Self.merging(listing.files, notDownloadedFrom: tree, of: project, matching: filter)
                }.value
            }
            guard !Task.isCancelled else { return }
            indexingTask?.cancel()  // it reads for the old list
            indexingTask = nil
            files = listed
            filePlaces = Dictionary(files.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { first, _ in first })
            notTextFiles = []
            pendingFiles = files.filter { !$0.file.isIndexed || stale.contains($0.url) }.map(\.url)
            pendingSet = Set(pendingFiles)
            nextPending = 0
            priorityFiles = []
            indexingProject = project
            // The open one is read before the list shows: it starts there, or where it was left.
            if let project, pendingSet.contains(url) {
                let results = await ProjectSymbolIndex.shared.index([url], in: project)
                guard !Task.isCancelled else { return }
                take(results, of: [url])
            }
            let published = publishSymbols()
            // The folders first: reading the files' symbols waits a moment (not for files on screen).
            startIndexing(after: .seconds(1.5))
            await published.value  // for a search waiting for the list
        }
    }

    /// What reading some files found.
    private func take(_ results: [ProjectSymbolIndex.Result], of batch: [URL]) {
        for result in results {
            switch result {
            case .indexed(let file):
                if let place = filePlaces[file.url] { files[place] = file }
            case .notText(let file):
                notTextFiles.insert(file)
            }
        }
        pendingSet.subtract(batch)  // those gone, or unreadable, too
    }

    /// A file's title came on screen before its symbols were known: read it next.
    func needsSymbols(of file: URL) {
        guard pendingSet.contains(file), !priorityFiles.contains(file) else { return }
        priorityFiles.append(file)
        if indexingTask == nil { startIndexing() }
    }

    /// Reads the files whose symbols aren't known, a batch at a time: those on screen first,
    /// then the rest in path order (up to `backgroundSymbolLimit`). The list is published
    /// again now and then, not for every batch (each time builds the whole list).
    /// - Parameter delay: before reading files that aren't on screen.
    private func startIndexing(after delay: Duration = .zero) {
        indexingTask?.cancel()
        indexingTask = nil
        guard let project = indexingProject, !pendingSet.isEmpty else {
            indexingProgress = nil
            return
        }
        indexingTask = Task {
            let start = ContinuousClock.now
            while ContinuousClock.now - start < delay, priorityFiles.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            var lastPublish = ContinuousClock.now
            var symbolCount = files.reduce(0) { $0 + $1.symbols.count }
            var paused = false
            while !Task.isCancelled {
                let isPriority = !priorityFiles.isEmpty
                let batch: [URL]
                if isPriority {
                    batch = Array(priorityFiles.prefix(24))
                    priorityFiles.removeFirst(batch.count)
                } else if symbolCount < Self.backgroundSymbolLimit {
                    batch = takePending(48)
                } else {
                    paused = true
                    break
                }
                guard !batch.isEmpty else { break }
                let results = await ProjectSymbolIndex.shared.index(batch, in: project)
                guard !Task.isCancelled else {
                    await ProjectSymbolIndex.shared.saveIndex()
                    return
                }
                take(results, of: batch)
                for case .indexed(let file) in results { symbolCount += file.symbols.count }
                updateIndexingProgress(paused: false)
                // Files on screen soon after they show; the rest every few seconds (each new list
                // is built again whole).
                let interval: Duration = isPriority ? .milliseconds(300) : .seconds(3)
                if ContinuousClock.now - lastPublish > interval {
                    publishSymbols()
                    lastPublish = .now
                }
            }
            await ProjectSymbolIndex.shared.saveIndex()
            ProjectSizes.shared.invalidate(project.id)  // its saved symbols
            guard !Task.isCancelled else { return }
            indexingTask = nil
            publishSymbols()
            updateIndexingProgress(paused: paused)
        }
    }

    /// The next files in path order whose symbols still aren't known.
    private func takePending(_ count: Int) -> [URL] {
        var batch: [URL] = []
        while batch.count < count, nextPending < pendingFiles.count {
            let file = pendingFiles[nextPending]
            nextPending += 1
            if pendingSet.contains(file) { batch.append(file) }
        }
        return batch
    }

    private func updateIndexingProgress(paused: Bool) {
        let total = files.count - notTextFiles.count
        let progress = pendingSet.isEmpty ? nil
            : IndexingProgress(done: max(0, total - pendingSet.count), total: total, isPaused: paused)
        if progress != indexingProgress { indexingProgress = progress }
    }

    /// The saved files' symbols, with the project's other files from its list (`tree`) as titles
    /// only, all in path order. Leaves out images and other files that are never text.
    nonisolated static func merging(_ saved: [ProjectSymbolIndex.FileSymbols], notDownloadedFrom tree: ProjectTree?,
                                    of project: ProjectInfo, matching filter: FileFilter) -> [ProjectSymbolIndex.FileSymbols] {
        guard let tree else { return saved }
        let known = Set(saved.map(\.url))
        let missing = tree.files(under: project.folder ?? "", matching: filter).compactMap { entry -> ProjectSymbolIndex.FileSymbols? in
            guard !ProjectSymbolIndex.isNeverText(entry.path), let url = project.rawURL(for: entry.path), !known.contains(url) else { return nil }
            let name = (entry.path as NSString).lastPathComponent
            let title = CodeSymbol(id: 0, name: name, kind: .file, range: NSRange(location: 0, length: 0), line: 1,
                                   preview: "", fileURL: url, isDownloaded: false)
            return ProjectSymbolIndex.FileSymbols(url: url, file: title, symbols: [])
        }
        guard !missing.isEmpty else { return saved }
        return (saved + missing).sorted {
            $0.url.absoluteString.localizedStandardCompare($1.url.absoluteString) == .orderedAscending
        }
    }

    /// Files being downloaded from their title at the Code level.
    private(set) var downloadingFiles: Set<URL> = []

    /// A title of a file that isn't downloaded was tapped: download it, then index it, so its
    /// symbols show under its title.
    func download(file: URL) {
        guard !downloadingFiles.contains(file) else { return }
        downloadingFiles.insert(file)
        Task {
            do {
                _ = try await store.fetch(file)
                ProjectSizes.shared.invalidate(symbolsProjectID)
            } catch {
                refreshError = error.localizedDescription
            }
            downloadingFiles.remove(file)
            listFiles()
        }
    }

    /// One flat list, in path order: each file's entry, then its symbols in file order. Ids come
    /// from each file and the place in it (`CodeSymbol.stableID`), so they stay the same from one
    /// list to the next. Builds the list, and its folders for the Code level, away from the main
    /// thread (a big project has tens of thousands of files), then shows both at once. A newer one
    /// wins.
    @discardableResult
    private func publishSymbols() -> Task<Void, Never> {
        let files = files, notText = notTextFiles
        let scope = collapseScope
        publishVersion += 1
        let version = publishVersion
        return Task {
            let (combined, groups) = await Task.detached(priority: .userInitiated) {
                let combined = Self.combine(files, leavingOut: notText)
                return (combined, FolderGroup.groups(of: combined, scope: scope))
            }.value
            guard version == publishVersion else { return }  // a newer list is on its way
            // Not while the list scrolls: a new list redraws the whole list, which made scrolling
            // stutter while the project's symbols were read.
            if isListScrolling {
                heldList = (combined, groups)
            } else {
                show(combined, groups: groups)
            }
        }
    }

    private func show(_ combined: [CodeSymbol], groups: [FolderGroup]) {
        heldList = nil
        symbols = combined
        folderGroups = groups
        // Building the search index takes a while for a big project: while its files are
        // being read, not for every new list.
        if indexingTask == nil || ContinuousClock.now - lastSearchPrepare > .seconds(6) {
            lastSearchPrepare = .now
            prepareSearch(for: combined)
        }
    }

    /// The Code level's list is scrolling (dragged, coasting or moved): new lists wait until it
    /// stops, then the latest shows.
    @ObservationIgnored private var isListScrolling = false
    @ObservationIgnored private var heldList: (symbols: [CodeSymbol], groups: [FolderGroup])?

    func setListScrolling(_ scrolling: Bool) {
        guard scrolling != isListScrolling else { return }
        isListScrolling = scrolling
        if !scrolling, let heldList { show(heldList.symbols, groups: heldList.groups) }
    }

    /// Each file's entry, then its symbols. A file without symbols (a README, a web page, another
    /// language) is just its entry: its page is the whole file.
    nonisolated private static func combine(_ files: [ProjectSymbolIndex.FileSymbols],
                                            leavingOut notText: Set<URL>) -> [CodeSymbol] {
        var combined: [CodeSymbol] = []
        combined.reserveCapacity(files.count)
        for file in files where !notText.contains(file.url) {
            let fileHash = CodeSymbol.fileHash(file.url.absoluteString)
            combined.append(file.file.moved(to: CodeSymbol.stableID(fileHash: fileHash, index: 0), fileVersion: file.version))
            for (place, symbol) in file.symbols.enumerated() {
                combined.append(symbol.moved(to: CodeSymbol.stableID(fileHash: fileHash, index: place + 1), fileVersion: file.version))
            }
        }
        return combined
    }

    /// The whole list's folders (`FolderGroup`), built with it: the Code level shows these
    /// instead of grouping the list itself.
    private(set) var folderGroups: [FolderGroup] = []
    @ObservationIgnored private var publishVersion = 0

    // MARK: - Diffs

    /// A diff's cards of the files the project's filter lets through, like the list's files (by
    /// their path in the project).
    func filtered(diffCards: [CodeSymbol]) -> [CodeSymbol] {
        guard let projectID = symbolsProjectID else { return diffCards }
        let filter = ProjectFilterStore.standard.filter(for: projectID)
        guard !filter.isEmpty else { return diffCards }
        let scope = collapseScope
        return diffCards.filter { card in
            let address = card.fileURL.absoluteString
            guard address.hasPrefix(scope) else { return true }
            let relative = String(address.dropFirst(scope.count))
            return filter.matches(relative.removingPercentEncoding ?? relative)
        }
    }

    /// A comment on lines selected on a diff page: the file, where the lines start before
    /// and after, and the change (the page's text has one line per diff line).
    func diffSelection(for symbol: CodeSymbol, range: NSRange) -> ReviewDiffSelection? {
        guard let part = symbol.diff, let sides = part.sides,
              let shown = pageTexts[.diff(part.path, sides)], let diff = shown.diff,
              range.length > 0, NSMaxRange(range) <= shown.text.length else { return nil }
        let lines = ReviewText.lines(of: range, in: shown.text.string as NSString)
        let picked = diff.selection((lines.start - 1)...(lines.end - 1))
        return ReviewDiffSelection(path: part.path, oldLine: picked.old, newLine: picked.new, diff: picked.text)
    }

    /// A comment on a whole hunk (its card's long-press menu).
    func diffSelection(forHunk symbol: CodeSymbol) -> ReviewDiffSelection? {
        guard let part = symbol.diff, !part.lines.isEmpty else { return nil }
        return part.reviewSelection
    }

    /// A diff page's text: its file's whole diff, every line with the changes in it (`nil`
    /// until it's loaded; then the page shows it).
    private func diffText(of part: DiffPart) -> NSAttributedString? {
        guard let sides = part.sides, let projectID = symbolsProjectID else { return nil }
        let path = part.path
        return pageText(.diff(path, sides)) {
            guard let patch = try? await DiffContents.patch(of: path, sides: sides, projectID: projectID,
                                                            wholeFile: true) else { return nil }
            let fileExtension = (path as NSString).pathExtension
            let style = CodeTextStyle.current
            // `RenderedText` carries it back from the background (it's Sendable).
            let (diff, rendered) = await Task.detached(priority: .userInitiated) { () -> (UnifiedDiff, RenderedText?) in
                let diff = UnifiedDiff(patch)
                return (diff, DiffText.render(diff, fileExtension: fileExtension, style: style))
            }.value
            return rendered.map { PageText(text: $0.attributedString, diff: diff) }
        }
    }

    /// The list the Code level shows: every symbol.
    var listSymbols: [CodeSymbol] { symbols ?? [] }

    // MARK: - Symbol search

    /// A symbol search (`StackSearch` runs them, on results pages): matches, best first, as
    /// they're found. Waits for the files being listed, and for the search index while it's being
    /// built; `nil` if there's still none (no symbols).
    func searchStream(_ query: String) async -> AsyncStream<[CodeSymbol]>? {
        if searchIndex == nil {
            await listingTask?.value
            await indexTask?.value
        }
        return searchIndex.map { SymbolSearch.stream(query, in: $0) }
    }

    /// Builds the search index for a new list of symbols, away from the main thread.
    private func prepareSearch(for symbols: [CodeSymbol]) {
        indexTask?.cancel()
        indexTask = Task {
            let index = await Task.detached(priority: .userInitiated) { SymbolSearch.Index(symbols) }.value
            guard !Task.isCancelled else { return }
            searchIndex = index
        }
    }

    /// The text of one symbol, styled like the file. `nil` while another file's text is loading.
    /// A file's own entry gets the file's text object itself, the same one until it's refreshed.
    func text(of symbol: CodeSymbol) -> NSAttributedString? {
        // A diff's card: its file's whole diff.
        if let diff = symbol.diff { return diffText(of: diff) }
        guard let full = fullText(of: symbol.fileURL) else { return nil }
        // A file's entry is the whole file (one not indexed yet doesn't know its length).
        if symbol.kind == .file || symbol.range == NSRange(location: 0, length: full.length) { return full }
        guard NSMaxRange(symbol.range) <= full.length else { return nil }
        return Self.aligned(full.attributedSubstring(from: symbol.range), at: symbol.range.location, in: full)
    }

    /// A symbol's text starts after its first line's indentation; its other lines keep theirs.
    /// The first line gets that indentation back as an indent (and every line wraps that far
    /// in), and the page sits left by it (`ReadOnlyTextView`): one level out, the symbol's own at
    /// the edge. The text stays the file's, character for character. A line indented less than
    /// the first is cut off at the edge.
    private static func aligned(_ text: NSAttributedString, at location: Int, in full: NSAttributedString) -> NSAttributedString {
        let string = full.string as NSString
        let lineStart = string.lineRange(for: NSRange(location: location, length: 0)).location
        let before = NSRange(location: lineStart, length: location - lineStart)
        guard before.length > 0, text.length > 0,
              string.substring(with: before).allSatisfy({ $0 == " " || $0 == "\t" })
        else { return text }
        let width = full.attributedSubstring(from: before).size().width
        guard width > 0 else { return text }
        let aligned = NSMutableAttributedString(attributedString: text)
        let firstLine = (text.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
        func indent(_ range: NSRange, firstLine: Bool) {
            aligned.enumerateAttribute(.paragraphStyle, in: range) { value, run, _ in
                let style = ((value as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
                style.headIndent = width
                if firstLine { style.firstLineHeadIndent = width }
                aligned.addAttribute(.paragraphStyle, value: style, range: run)
            }
        }
        indent(NSRange(location: 0, length: aligned.length), firstLine: false)
        indent(firstLine, firstLine: true)
        return aligned
    }

    /// A file's whole text, loaded on first use: `nil` until it's ready.
    func fullText(of file: URL) -> NSAttributedString? {
        let store = store
        return pageText(.file(file)) {
            guard let document = await store.cached(file) else { return nil }
            let rendered = await Task.detached(priority: .userInitiated) {
                RawTextStyle.render(document)
            }.value
            return PageText(text: rendered.attributedString)
        }
    }

    /// A page's text, or `nil` while `load` gets it (then the page shows it). Pages show a few at
    /// a time: the last few are kept, not the whole project. (The Code level has its own cache:
    /// `FileTextCache`.)
    private func pageText(_ key: PageKey, load: @escaping @MainActor () async -> PageText?) -> NSAttributedString? {
        if let known = pageTexts[key] { return known.text }
        guard pageLoads[key] == nil else { return nil }
        pageLoads[key] = Task {
            let loaded = await load()
            guard !Task.isCancelled else { return }  // forgotten meanwhile: another one is loading
            pageLoads[key] = nil
            guard let loaded else { return }
            pageOrder.append(key)
            if pageOrder.count > Self.keptPageTexts { pageTexts[pageOrder.removeFirst()] = nil }
            pageTexts[key] = loaded
        }
        return nil
    }

    /// The files changed, or the font: pages' texts are made again as they show.
    private func forgetPageTexts() {
        for load in pageLoads.values { load.cancel() }
        pageLoads = [:]
        pageOrder = []
        pageTexts = [:]
    }

    // MARK: - Bottom bar

    /// Not animated here: the bar animates itself (`CodeScreen`). An animation around this
    /// change would run through the whole screen, the scrolling list included, and stop a fling.
    func setBarCollapsed(_ collapsed: Bool) {
        guard collapsed != isBarCollapsed else { return }
        isBarCollapsed = collapsed
    }
}
