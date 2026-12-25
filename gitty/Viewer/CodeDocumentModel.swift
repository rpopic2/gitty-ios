import Foundation
import SwiftUI

/// The open project: its files' symbols, the pages' texts and the bottom bar.
@MainActor @Observable
final class CodeDocumentModel {
    let projectID: String
    private(set) var title = ""

    /// In path order: each file's entry, then its symbols (none until they're read). `nil` until the
    /// files are listed.
    private(set) var symbols: [CodeSymbol]?
    /// Why there's nothing to list.
    private(set) var loadError: String?
    /// The project's raw address prefix, for what's collapsed. Changes with the list.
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

    /// Loaded when a page needs it; the last few are kept.
    private var pageTexts: [PageKey: PageText] = [:]
    @ObservationIgnored private var pageOrder: [PageKey] = []
    @ObservationIgnored private var pageLoads: [PageKey: Task<Void, Never>] = [:]
    private static let keptPageTexts = 8

    private enum PageKey: Hashable {
        case file(URL)
        /// By its path.
        case diff(String, DiffSides)
    }

    private struct PageText {
        let text: NSAttributedString
        var diff: UnifiedDiff? = nil
    }

    private(set) var isBarCollapsed = false

    /// While text is on screen.
    var refreshError: String?

    private let store: DocumentStore
    @ObservationIgnored private var files: [ProjectSymbolIndex.FileSymbols] = []
    @ObservationIgnored private var filePlaces: [URL: Int] = [:]
    /// Found while indexing: left out of the list.
    @ObservationIgnored private var notTextFiles: Set<URL> = []
    @ObservationIgnored private var listingTask: Task<Void, Never>?
    /// The files whose symbols aren't known, or are from an older text.
    @ObservationIgnored private var pendingSet: Set<URL> = []
    /// Those to read, in path order: the changed ones, or all once something was searched (`readsAll`).
    @ObservationIgnored private var pendingFiles: [URL] = []
    @ObservationIgnored private var nextPending = 0
    @ObservationIgnored private var readsAll = false
    /// Read first: their titles came on screen (`askedFiles`: all that ever did).
    @ObservationIgnored private var priorityFiles: [URL] = []
    @ObservationIgnored private var askedFiles: Set<URL> = []
    @ObservationIgnored private var indexingTask: Task<Void, Never>?
    @ObservationIgnored private var indexingProject: ProjectInfo?
    /// Past it, only the files that show are read: a project as big as Linux has millions.
    static let backgroundSymbolLimit = 400_000

    /// How far reading every file has got, or stopped at `backgroundSymbolLimit`: search finds only
    /// what's been read.
    struct IndexingProgress: Equatable {
        let done: Int
        let total: Int
        /// Stopped at the limit.
        let isPaused: Bool
    }
    private(set) var indexingProgress: IndexingProgress?
    /// The latest list, shown or held, and its names prepared when it's searched.
    @ObservationIgnored private var latest: (version: Int, symbols: [CodeSymbol])?
    @ObservationIgnored private var searchIndex: (version: Int, task: Task<SymbolSearch.Index, Never>)?

    init(projectID: String, store: DocumentStore) {
        self.projectID = projectID
        self.store = store
    }

    // MARK: - Loading

    /// Pulls the file's clone. `nil` for a file not in one.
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

    /// Listed again if other files are checked out.
    func projectChanged() async {
        guard let project = await findProject(), Checkout(project) != checkout else { return }
        forgetPageTexts()
        listFiles()
    }

    /// The code font changed.
    func restyle() {
        forgetPageTexts()
    }

    /// Pull to refresh on a file's page: downloads it again (a clone's pulls instead).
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

    func findProject() async -> ProjectInfo? {
        await ProjectStore.shared.project(id: projectID)
    }

    /// Lists the files the filter lets through, with the symbols known. Others are read as their titles
    /// show, or for a search. A Web project's files not downloaded come in as titles that download
    /// them.
    func listFiles() {
        listingTask?.cancel()
        listingTask = Task {
            guard var project = await findProject() else { return }
            title = project.title
            // A clone has every file. A project just added learns its branch with its file list.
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

    /// What reading them found.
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

    /// Its title came on screen: read it next.
    func needsSymbols(of file: URL) {
        askedFiles.insert(file)
        guard pendingSet.contains(file), !priorityFiles.contains(file) else { return }
        priorityFiles.append(file)
        startIndexing()
    }

    /// These files' symbols are in the list once it returns.
    func read(_ urls: [URL]) async {
        let urls = urls.filter(pendingSet.contains)
        guard !urls.isEmpty, let project = indexingProject else { return }
        take(await ProjectSymbolIndex.shared.index(urls, in: project), of: urls)
        await publishSymbols().value
    }

    /// Something's searched: from now on, every file is read.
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

    /// Another project was opened.
    func close() {
        listingTask?.cancel()
        indexingTask?.cancel()
        indexingTask = nil
    }

    /// Reads the files asked for: those on screen first, then `pendingFiles`. The list is published
    /// only now and then: each time builds it whole.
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
                // Files on screen, and the last ones, soon.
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

    /// Empty: none for now.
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

    /// The project's other files, from `tree`, added as titles only, all in path order.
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

    private(set) var downloadingFiles: Set<URL> = []

    /// Its title was tapped.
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

    /// Builds the list and its folders off the main thread, then shows both at once. A newer one wins.
    /// Ids stay the same from one list to the next (`CodeSymbol.stableID`).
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
            // A new list redraws the whole list, which made scrolling stutter.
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

    /// New lists wait until scrolling stops, then the latest shows.
    @ObservationIgnored private var isListScrolling = false
    @ObservationIgnored private var heldList: (symbols: [CodeSymbol], groups: [FolderGroup], scope: String)?

    func setListScrolling(_ scrolling: Bool) {
        guard scrolling != isListScrolling else { return }
        isListScrolling = scrolling
        if !scrolling, let heldList { show(heldList.symbols, groups: heldList.groups, scope: heldList.scope) }
    }

    /// Each file's entry, then its symbols.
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

    /// Built with the list, so the Code level doesn't group it itself.
    private(set) var folderGroups: [FolderGroup] = []
    @ObservationIgnored private var publishVersion = 0
    @ObservationIgnored private var publishing: Task<Void, Never>?

    // MARK: - Diffs

    /// Those of the files the filter lets through.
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

    /// On a diff page, whose text has one line per diff line.
    func diffSelection(for symbol: CodeSymbol, range: NSRange) -> ReviewDiffSelection? {
        guard let part = symbol.diff, let sides = part.sides,
              let shown = pageTexts[.diff(part.path, sides)], let diff = shown.diff,
              range.length > 0, NSMaxRange(range) <= shown.text.length else { return nil }
        let lines = ReviewText.lines(of: range, in: shown.text.string as NSString)
        let picked = diff.selection((lines.start - 1)...(lines.end - 1))
        return ReviewDiffSelection(path: part.path, oldLine: picked.old, newLine: picked.new, diff: picked.text)
    }

    /// On a whole hunk.
    func diffSelection(forHunk symbol: CodeSymbol) -> ReviewDiffSelection? {
        guard let part = symbol.diff, !part.lines.isEmpty else { return nil }
        return part.reviewSelection
    }

    /// Its file's whole diff (`nil` until it's loaded).
    private func diffText(of part: DiffPart) -> NSAttributedString? {
        guard let sides = part.sides else { return nil }
        let path = part.path, projectID = projectID
        return pageText(.diff(path, sides)) {
            guard let patch = try? await DiffContents.patch(of: path, sides: sides, projectID: projectID,
                                                            wholeFile: true) else { return nil }
            let fileExtension = (path as NSString).pathExtension
            let style = CodeTextStyle.current
            // `RenderedText` is Sendable.
            let (diff, rendered) = await Task.detached(priority: .userInitiated) { () -> (UnifiedDiff, RenderedText?) in
                let diff = UnifiedDiff(patch)
                return (diff, DiffText.render(diff, fileExtension: fileExtension, style: style))
            }.value
            return rendered.map { PageText(text: $0.attributedString, diff: diff) }
        }
    }

    var listSymbols: [CodeSymbol] { symbols ?? [] }

    // MARK: - Symbol search

    /// The project's symbols prepared for searching; given the last `version`, again each time more
    /// have been read. `nil`: no more.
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

    /// Styled like the file. `nil` while it's loading. A file's entry gets the file's own text object.
    func text(of symbol: CodeSymbol) -> NSAttributedString? {
        if let diff = symbol.diff { return diffText(of: diff) }
        guard let full = fullText(of: symbol.fileURL) else { return nil }
        // A file not indexed yet doesn't know its length.
        if symbol.kind == .file || symbol.range == NSRange(location: 0, length: full.length) { return full }
        guard NSMaxRange(symbol.range) <= full.length else { return nil }
        return Self.aligned(full.attributedSubstring(from: symbol.range), at: symbol.range.location, in: full)
    }

    /// The text starts after its first line's indentation, given back as an indent, with every wrapped
    /// line that far in; the page sits left by it (`ReadOnlyTextView`), so the symbol is at the edge.
    /// The characters stay the file's. A line indented less is cut off.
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

    /// `nil` until it's loaded.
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

    /// `nil` while `load` gets it (then the page shows it). The last few are kept. (The Code level has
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

    private func forgetPageTexts() {
        for load in pageLoads.values { load.cancel() }
        pageLoads = [:]
        pageOrder = []
        pageTexts = [:]
    }

    // MARK: - Bottom bar

    /// Not animated here: an animation around this change would run through the scrolling list and stop
    /// a fling.
    func setBarCollapsed(_ collapsed: Bool) {
        guard collapsed != isBarCollapsed else { return }
        isBarCollapsed = collapsed
    }
}
