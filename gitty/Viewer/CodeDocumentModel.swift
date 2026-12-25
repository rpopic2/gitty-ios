import Foundation
import SwiftUI

/// The open project at the Code level: every file's symbols, the pages' texts and the bottom bar.
@MainActor @Observable
final class CodeDocumentModel {
    let projectID: String
    /// The project's name, for the top folder and the capsule.
    private(set) var title = ""

    /// The project's files, in path order: each one's entry, then its symbols (`nil` until they're
    /// listed). Those whose symbols aren't known yet are just their titles, until they're read.
    private(set) var symbols: [CodeSymbol]?
    /// Why there's nothing to list (a Web project's file list couldn't be downloaded).
    private(set) var loadError: String?
    /// Where the project's files are (its raw address prefix, with a GitHub project's branch in it),
    /// for what's collapsed at the Code level (`CollapsedCodeStore`). Changes with the list.
    private(set) var collapseScope = ""
    /// What's listed: another branch's files are elsewhere, a pull's checked out later.
    @ObservationIgnored private var checkout: Checkout?

    private struct Checkout: Equatable {
        let prefix: String?
        let date: Date?

        init(_ project: ProjectInfo) {
            prefix = ProjectSymbolIndex.prefix(of: project)
            date = CloneIndex.shared.record(forProject: project.id)?.checkedOutAt
        }
    }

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
    /// The project's files whose symbols aren't known yet (or were read from an older text).
    @ObservationIgnored private var pendingSet: Set<URL> = []
    /// Those to read, in path order (`nextPending` goes through them): the changed ones, or all
    /// once something was searched (`readsAll`).
    @ObservationIgnored private var pendingFiles: [URL] = []
    @ObservationIgnored private var nextPending = 0
    @ObservationIgnored private var readsAll = false
    /// Those read first: their titles came on screen (`askedFiles`: all that ever did).
    @ObservationIgnored private var priorityFiles: [URL] = []
    @ObservationIgnored private var askedFiles: Set<URL> = []
    @ObservationIgnored private var indexingTask: Task<Void, Never>?
    @ObservationIgnored private var indexingProject: ProjectInfo?
    /// Symbols kept for the whole project at most, read for a search: past it, only the
    /// files that show are read (a project as big as Linux has millions).
    static let backgroundSymbolLimit = 400_000

    /// How far reading all the project's symbols has got, while it goes on (or has stopped at
    /// `backgroundSymbolLimit`): for search, which finds only what's been read.
    struct IndexingProgress: Equatable {
        let done: Int
        let total: Int
        /// Stopped at the limit: the rest are read as they show.
        let isPaused: Bool
    }
    private(set) var indexingProgress: IndexingProgress?
    /// The latest list, shown or held (`heldList`), and its names prepared for searching, made when
    /// it's searched.
    @ObservationIgnored private var latest: (version: Int, symbols: [CodeSymbol])?
    @ObservationIgnored private var searchIndex: (version: Int, task: Task<SymbolSearch.Index, Never>)?

    init(projectID: String, store: DocumentStore) {
        self.projectID = projectID
        self.store = store
    }

    // MARK: - Loading

    /// For a file in a clone: pulls the clone (the branch's latest commit) and, if that changed
    /// anything, lists the project's files again. `nil` for other files.
    private func pullIfCloned(_ file: URL) async -> Bool? {
        guard let location = CloneIndex.shared.location(of: file) else { return nil }
        let projectID = location.record.projectID
        do {
            let isMoved = try await CloneStore.shared.pull(projectID: projectID)
            if isMoved { _ = try? await ProjectStore.shared.tree(for: projectID, refresh: true) }
            CloneChanges.shared.didChange(projectID)  // the files are listed again (`projectChanged`)
            return isMoved
        } catch {
            refreshError = error.localizedDescription
            return false
        }
    }

    /// The project changed. If other files are checked out than those listed (a pull, another
    /// branch, a clone made or deleted): listed again, and those that changed read again.
    func projectChanged() async {
        guard let project = await findProject(), Checkout(project) != checkout else { return }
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
            ProjectSizes.shared.invalidate(projectID)
            forgetPageTexts()
            listFiles()  // only the changed one is read again
        } catch {
            refreshError = error.localizedDescription
        }
    }

    /// The project as it is now.
    func findProject() async -> ProjectInfo? {
        await ProjectStore.shared.project(id: projectID)
    }

    /// Lists the project's files that its filter lets through, each with its symbols if they're
    /// known. The others' are read as their titles show, or for a search (`startIndexing`). In a Web
    /// project, those not downloaded come in too, from its file list, as titles that download them.
    func listFiles() {
        listingTask?.cancel()
        listingTask = Task {
            guard var project = await findProject() else { return }
            title = project.title
            // A clone has every file: none to add from the file list (and its order stays Git's).
            // A project just added learns its branch, so where its files are, with its list.
            let isCloned = CloneIndex.shared.record(forProject: projectID) != nil
            var tree: ProjectTree?
            var failure: String?
            if !isCloned || ProjectSymbolIndex.prefix(of: project) == nil {
                do {
                    let found = try await ProjectStore.shared.tree(for: projectID)
                    project = found.0
                    if !isCloned { tree = found.1 }
                } catch {
                    failure = error.localizedDescription
                }
            }
            let checkout = Checkout(project)
            let filter = ProjectFilterStore.standard.filter(for: projectID)
            let (saved, stale) = await ProjectSymbolIndex.shared.listing(in: project, matching: filter)
            let listed = await Task.detached(priority: .userInitiated) { [project, tree] in
                Self.merging(saved, notDownloadedFrom: tree, of: project, matching: filter)
            }.value
            guard !Task.isCancelled else { return }
            indexingTask?.cancel()  // it reads for the old list
            indexingTask = nil
            self.checkout = checkout
            loadError = listed.isEmpty ? failure : nil
            files = listed
            filePlaces = Dictionary(files.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { first, _ in first })
            notTextFiles = []
            pendingSet = Set(files.lazy.filter { !$0.file.isIndexed || stale.contains($0.url) }.map(\.url))
            queuePending(stale: stale)
            priorityFiles = Array(askedFiles.intersection(pendingSet))
            indexingProject = project
            let published = publishSymbols()
            startIndexing()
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
        askedFiles.insert(file)
        guard pendingSet.contains(file), !priorityFiles.contains(file) else { return }
        priorityFiles.append(file)
        startIndexing()
    }

    /// These files' symbols, read now if they aren't known, are in the list once it returns.
    func read(_ urls: [URL]) async {
        let urls = urls.filter(pendingSet.contains)
        guard !urls.isEmpty, let project = indexingProject else { return }
        take(await ProjectSymbolIndex.shared.index(urls, in: project), of: urls)
        await publishSymbols().value
    }

    /// Something's searched: from now on, every file's symbols are read.
    func readAll() {
        guard !readsAll else { return }
        readsAll = true
        queuePending()
        startIndexing()
    }

    private func queuePending(stale: Set<URL> = []) {
        pendingFiles = files.map(\.url).filter { readsAll ? pendingSet.contains($0) : stale.contains($0) }
        nextPending = 0
    }

    /// Another project was opened: nothing more is read of this one.
    func close() {
        listingTask?.cancel()
        indexingTask?.cancel()
        indexingTask = nil
    }

    /// Reads the files asked for, a batch at a time: those on screen first, then `pendingFiles` (up
    /// to `backgroundSymbolLimit`). The list is published again now and then, not for every batch
    /// (each time builds the whole list).
    private func startIndexing() {
        guard indexingTask == nil, let project = indexingProject else { return }
        indexingTask = Task {
            var lastPublish = ContinuousClock.now
            var symbolCount = files.reduce(0) { $0 + $1.symbols.count }
            var hasNew = false
            while !Task.isCancelled {
                let isPriority = !priorityFiles.isEmpty
                let batch = nextBatch(symbolCount: symbolCount)
                if !batch.isEmpty {
                    let results = await ProjectSymbolIndex.shared.index(batch, in: project)
                    guard !Task.isCancelled else { return }
                    take(results, of: batch)
                    for case .indexed(let file) in results { symbolCount += file.symbols.count }
                    updateIndexingProgress(paused: false)
                    hasNew = true
                } else if !hasNew {
                    break
                }
                // Files on screen, and the last ones, soon; the rest every few seconds.
                let interval: Duration = isPriority || batch.isEmpty ? .milliseconds(300) : .seconds(3)
                let wait = interval - (ContinuousClock.now - lastPublish)
                if wait <= .zero {
                    await publishSymbols().value
                    hasNew = false
                    lastPublish = .now
                } else if batch.isEmpty {
                    try? await Task.sleep(for: wait)
                }
            }
            guard !Task.isCancelled else { return }
            indexingTask = nil
            updateIndexingProgress(paused: true)
            if readsAll {
                await ProjectSymbolIndex.shared.saveIndex()  // otherwise as the app is left
                ProjectSizes.shared.invalidate(project.id)
            }
        }
    }

    /// The next files to read: those on screen, else the next pending ones. Empty: none for now.
    private func nextBatch(symbolCount: Int) -> [URL] {
        guard priorityFiles.isEmpty else {
            let batch = Array(priorityFiles.prefix(24))
            priorityFiles.removeFirst(batch.count)
            return batch
        }
        var batch: [URL] = []
        while symbolCount < Self.backgroundSymbolLimit, batch.count < 48, nextPending < pendingFiles.count {
            let file = pendingFiles[nextPending]
            nextPending += 1
            if pendingSet.contains(file) { batch.append(file) }
        }
        return batch
    }

    private func updateIndexingProgress(paused: Bool) {
        let total = files.count - notTextFiles.count
        let progress = pendingSet.isEmpty || !readsAll ? nil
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
                ProjectSizes.shared.invalidate(projectID)
            } catch {
                refreshError = error.localizedDescription
            }
            downloadingFiles.remove(file)
            askedFiles.insert(file)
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
        let scope = checkout?.prefix ?? ""
        publishVersion += 1
        let version = publishVersion
        let task = Task {
            let (combined, groups) = await Task.detached(priority: .userInitiated) {
                let combined = Self.combine(files, leavingOut: notText)
                return (combined, FolderGroup.groups(of: combined, scope: scope))
            }.value
            guard version == publishVersion else {  // a newer list is on its way
                await publishing?.value
                return
            }
            latest = (version, combined)
            // Not while the list scrolls: a new list redraws the whole list, which made scrolling
            // stutter while the project's symbols were read.
            if isListScrolling {
                heldList = (combined, groups, scope)
            } else {
                show(combined, groups: groups, scope: scope)
            }
        }
        publishing = task
        return task
    }

    private func show(_ combined: [CodeSymbol], groups: [FolderGroup], scope: String) {
        heldList = nil
        if scope != collapseScope { collapseScope = scope }
        symbols = combined
        folderGroups = groups
    }

    /// The Code level's list is scrolling (dragged, coasting or moved): new lists wait until it
    /// stops, then the latest shows.
    @ObservationIgnored private var isListScrolling = false
    @ObservationIgnored private var heldList: (symbols: [CodeSymbol], groups: [FolderGroup], scope: String)?

    func setListScrolling(_ scrolling: Bool) {
        guard scrolling != isListScrolling else { return }
        isListScrolling = scrolling
        if !scrolling, let heldList { show(heldList.symbols, groups: heldList.groups, scope: heldList.scope) }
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
    @ObservationIgnored private var publishing: Task<Void, Never>?

    // MARK: - Diffs

    /// A diff's cards of the files the project's filter lets through, like the list's files (by
    /// their path in the project).
    func filtered(diffCards: [CodeSymbol]) -> [CodeSymbol] {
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
        guard let sides = part.sides else { return nil }
        let path = part.path, projectID = projectID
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

    /// The project's symbols, prepared for searching (`StackSearch`); then, given the `version` got
    /// last, again each time more of them have been read. `nil` once there are no more.
    func nextIndex(after version: Int?) async -> (version: Int, index: SymbolSearch.Index)? {
        readAll()
        await listingTask?.value
        while latest?.version == version, indexingTask != nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard let latest, latest.version != version, !Task.isCancelled else { return nil }
        if searchIndex?.version != latest.version {
            searchIndex = (latest.version, Task.detached(priority: .userInitiated) { SymbolSearch.Index(latest.symbols) })
        }
        guard let searchIndex else { return nil }
        return (searchIndex.version, await searchIndex.task.value)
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
