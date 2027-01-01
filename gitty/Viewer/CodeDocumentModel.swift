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

    /// While text is on screen.
    var refreshError: String?

    @ObservationIgnored private var files: [ProjectSymbolIndex.FileSymbols] = []
    @ObservationIgnored private var filePlaces: [URL: Int] = [:]
    /// Found while indexing: left out of the list.
    @ObservationIgnored private var notTextFiles: Set<URL> = []
    @ObservationIgnored private var listingTask: Task<Void, Never>?
    /// The files whose symbols aren't known, or are from an older text.
    @ObservationIgnored private var unread: Set<URL> = []
    /// The same by folder, the next one last. Those read since because they showed are still in it.
    @ObservationIgnored private var waiting: [[URL]] = []
    /// Their titles came on screen: read at once, beside the others.
    @ObservationIgnored private var askedFiles: Set<URL> = []
    @ObservationIgnored private var askedTask: Task<Void, Never>?
    @ObservationIgnored private var indexingTask: Task<Void, Never>?
    /// Past it, only the files that show are read: a project as big as Linux has millions.
    static let backgroundSymbolLimit = 400_000

    /// Not read, once stopped at the limit: search doesn't find what's in them.
    private(set) var skippedFiles = 0
    /// The latest list, shown or held, and its names prepared for searching.
    @ObservationIgnored private var latest: (version: Int, symbols: [CodeSymbol])?
    @ObservationIgnored private var searchIndex: (version: Int, task: Task<SymbolSearch.Index, Never>)?

    init(projectID: String) {
        self.projectID = projectID
    }

    // MARK: - Loading

    /// Listed again if other files are checked out.
    func projectChanged() async {
        guard let project = await findProject(), Checkout(project) != checkout else { return }
        forgetPageTexts()
        listFiles()
    }

    /// Pulling down on a Web project's file downloads it again.
    func refresh(file: URL) async {
        do {
            try await DocumentStore.shared.fetch(file)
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

    /// Lists the files the filter lets through, with the symbols known, then reads the others. A Web
    /// project's files not downloaded come in as titles that download them.
    func listFiles() {
        listingTask?.cancel()
        listingTask = Task {
            guard let project = await findProject() else { return }
            title = project.title
            var tree: ProjectTree?
            var failure: String?
            if CloneIndex.shared.record(forProject: projectID) == nil {  // a clone has every file
                do {
                    tree = try await ProjectStore.shared.tree(for: projectID, refresh: false)
                } catch {
                    failure = error.localizedDescription
                }
            }
            let checkout = Checkout(project), scope = checkout.prefix ?? ""
            let filter = ProjectFilterStore.filter(for: projectID)
            let (saved, stale) = await ProjectSymbolIndex.shared.listing(in: project, matching: filter)
            let (listed, unread, folders) = await Task.detached(priority: .userInitiated) { [tree] in
                let listed = Self.merging(saved, notDownloadedFrom: tree, of: project, matching: filter)
                let unread = listed.map(\.file).filter { !$0.isIndexed || stale.contains($0.fileURL) }.map(\.fileURL)
                let folders = Dictionary(grouping: unread) { FolderGroup.path(of: $0, scope: scope) }
                return (listed, Set(unread), folders.sorted { $0.key > $1.key }.map(\.value))
            }.value
            guard !Task.isCancelled else { return }
            stopReading()  // it's for the old list
            self.checkout = checkout
            loadError = listed.isEmpty ? failure : nil
            files = listed
            filePlaces = Dictionary(files.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { first, _ in first })
            notTextFiles = []
            self.unread = unread
            waiting = folders
            await publishSymbols().value  // the list first
            guard !Task.isCancelled else { return }
            startIndexing(project)
            readAsked()
        }
    }

    /// What reading them found.
    private func take(_ results: [ProjectSymbolIndex.Result], of batch: some Sequence<URL>) {
        for result in results {
            switch result {
            case .indexed(let file):
                if let place = filePlaces[file.url] { files[place] = file }
            case .notText(let file):
                notTextFiles.insert(file)
            }
        }
        unread.subtract(batch)  // those gone, or unreadable, too
        if skippedFiles > 0 { skippedFiles = unread.count }
    }

    /// Its title came on screen: read it next.
    func needsSymbols(of file: URL) {
        askedFiles.insert(file)
        readAsked()
    }

    private func readAsked() {
        guard askedTask == nil else { return }
        askedTask = Task {
            while !Task.isCancelled {
                let files = askedFiles.intersection(unread)
                guard !files.isEmpty else { return askedTask = nil }
                await read(Array(files))
                try? await Task.sleep(for: .milliseconds(300))  // what shows meanwhile is read together
            }
        }
    }

    /// These files' symbols are in the list once it returns.
    func read(_ urls: [URL]) async {
        let urls = urls.filter(unread.contains)
        guard !urls.isEmpty else { return }
        let results = await ProjectSymbolIndex.shared.read(urls)
        guard !Task.isCancelled else { return }
        take(results, of: urls)
        await publishSymbols().value
    }

    /// Another project was opened.
    func close() {
        listingTask?.cancel()
        stopReading()
        GitDownloads.shared.symbols(of: projectID, read: nil)
    }

    private func stopReading() {
        indexingTask?.cancel()
        indexingTask = nil
        askedTask?.cancel()
        askedTask = nil
    }

    /// Reads the files whose symbols aren't known, so that a search is ready. The list is published only
    /// now and then: each time builds it whole.
    private func startIndexing(_ project: ProjectInfo) {
        // Lower than what's read because it shows, so that goes first.
        indexingTask = Task(priority: .utility) {
            let index = ProjectSymbolIndex.shared
            var lastPublish = ContinuousClock.now
            var symbolCount = files.reduce(0) { $0 + (unread.contains($1.url) ? 0 : $1.symbols.count) }
            let hadUnread = !unread.isEmpty
            while !Task.isCancelled, symbolCount < Self.backgroundSymbolLimit {
                let folders = nextFolders(), files = folders.flatMap { $0 }
                guard !files.isEmpty else { break }
                await index.load(folders, in: project)
                // A big folder in steps.
                for start in stride(from: 0, to: files.count, by: 48) where symbolCount < Self.backgroundSymbolLimit {
                    let batch = files[start..<min(start + 48, files.count)]
                    let results = await index.read(Array(batch))
                    guard !Task.isCancelled else { break }
                    take(results, of: batch)
                    for case .indexed(let file) in results { symbolCount += file.symbols.count }
                    if ContinuousClock.now - lastPublish > .seconds(3) {
                        // With the list, so what's quickly read from the saved index doesn't show.
                        GitDownloads.shared.symbols(of: projectID, read: 1 - Double(unread.count) / Double(self.files.count))
                        await publishSymbols().value
                        lastPublish = .now
                    }
                }
                await index.save(folders, in: project)
            }
            if hadUnread, !Task.isCancelled { await publishSymbols().value }
            guard !Task.isCancelled else { return }
            indexingTask = nil
            GitDownloads.shared.symbols(of: projectID, read: nil)
            skippedFiles = unread.count
            prepareSearch()
            if hadUnread { ProjectSizes.shared.invalidate(project.id) }
        }
    }

    /// Small ones together, so that no core waits. Empty: that's all.
    private func nextFolders() -> [[URL]] {
        var folders: [[URL]] = [], count = 0
        while count < 48, let folder = waiting.popLast() {
            folders.append(folder)
            count += folder.count
        }
        return folders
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
            return ProjectSymbolIndex.FileSymbols(file: title, symbols: [])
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
                try await DocumentStore.shared.fetch(file)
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
            func add(_ symbol: CodeSymbol, at index: Int) {
                var listed = symbol.moved(to: CodeSymbol.stableID(fileHash: fileHash, index: index))
                listed.fileVersion = file.version
                combined.append(listed)
            }
            add(file.file, at: 0)
            for (place, symbol) in file.symbols.enumerated() { add(symbol, at: place + 1) }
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
        let filter = ProjectFilterStore.filter(for: projectID)
        guard !filter.isEmpty else { return diffCards }
        let scope = collapseScope
        return diffCards.filter { card in card.fileURL.path(under: scope).map { filter.matches($0) } ?? true }
    }

    /// On a diff page, whose text has one line per diff line.
    func diffSelection(for symbol: CodeSymbol, range: NSRange) -> ReviewDiffSelection? {
        guard let part = symbol.diff, let sides = part.sides,
              let shown = pageTexts[.diff(part.path, sides)], let diff = shown.diff,
              range.length > 0, NSMaxRange(range) <= shown.text.length else { return nil }
        let lines = ReviewText.lines(of: range, in: shown.text.string as NSString)
        let picked = diff.selection((lines.start - 1)...(lines.end - 1))
        return ReviewDiffSelection(path: part.path, oldLine: picked.old, newLine: picked.new, diff: picked.text,
                                   isSelected: true)
    }

    /// On a whole hunk.
    func hunkSelection(of symbol: CodeSymbol) -> ReviewDiffSelection? {
        guard let part = symbol.diff, !part.lines.isEmpty else { return nil }
        return part.reviewSelection
    }

    /// Its file's whole diff (`nil` until it's loaded).
    private func diffText(of part: DiffPart) -> NSAttributedString? {
        guard let sides = part.sides else { return nil }
        let path = part.path, projectID = projectID
        return pageText(.diff(path, sides)) {
            guard let patch = try? await CloneStore.shared.patch(of: path, sides, projectID: projectID, wholeFile: true) else { return nil }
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

    /// The symbols read so far, prepared for searching. `nil` if the files couldn't be listed.
    func index() async -> SymbolSearch.Index? {
        await listingTask?.value
        return await prepareSearch()?.value
    }

    /// Once everything's read, or when searching before that.
    @discardableResult
    private func prepareSearch() -> Task<SymbolSearch.Index, Never>? {
        if let latest, searchIndex?.version != latest.version {
            searchIndex = (latest.version, Task.detached(priority: .userInitiated) { SymbolSearch.Index(latest.symbols) })
        }
        return searchIndex?.task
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
        pageText(.file(file)) {
            guard let document = await DocumentStore.shared.cached(file) else { return nil }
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

    /// The code font or the files changed.
    func forgetPageTexts() {
        for load in pageLoads.values { load.cancel() }
        pageLoads = [:]
        pageOrder = []
        pageTexts = [:]
    }
}
