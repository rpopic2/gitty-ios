import SwiftUI
import UIKit

/// The cards (pagers) and the search results pushed over the Code level, in the order they
/// were opened: tapping a symbol in the list opens a card, searching (in the bar, or Search on
/// a card) pushes the results, and a result pushes another card on top.
/// Nothing is ever taken out from under the page on screen (that cost the card above its
/// swipe-down).
/// Each holds what it shows, so a page lives as long as a stack has it: the open one (or the pages
/// gone back from), or one set aside.
enum CardRoute: Hashable {
    case card(StackedCard)
    case results(StackSearch)
    /// Occurrences of a word (a card's text menu).
    case occurrences(OccurrenceSearch)
    /// The branch's or a file's commits (`HistoryPage`).
    case history(HistoryModel)
    /// A project's branches, for their diffs (`BranchesPage`).
    case branches(projectID: String)
}

/// What a page of the stack shows (`CardRoute`): equal only to itself.
nonisolated protocol StackPageContent: AnyObject, Hashable {}

nonisolated extension StackPageContent {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// What a card in the stack pages through, where it opened, and where it is now.
@MainActor @Observable
final class StackedCard: StackPageContent {
    let symbols: [CodeSymbol]
    /// The page it opens on. (Not the one on screen: `currentID`.)
    private(set) var initialID: Int
    private(set) var anchor: PageAnchor?
    /// What it zooms out of, and back into when it's swiped down.
    let zoomSource: AnyHashable
    /// Where its other pages open (see `SymbolPager.pageAnchors`): an occurrence's line.
    private(set) var pageAnchors: [Int: PageAnchor]
    /// The symbol on screen (paging changes it), once it has opened.
    var currentID: Int?
    /// Where its pages were left (by symbol).
    @ObservationIgnored var leftAnchors: [Int: PageAnchor] = [:]

    init(symbols: [CodeSymbol], initialID: Int, anchor: PageAnchor?, zoomSource: AnyHashable,
         pageAnchors: [Int: PageAnchor] = [:]) {
        self.symbols = symbols
        self.initialID = initialID
        self.anchor = anchor
        self.zoomSource = zoomSource
        self.pageAnchors = pageAnchors
    }

    /// The symbol it's on (it always has one: it opened on it).
    var symbol: CodeSymbol {
        let id = currentID ?? initialID
        return symbols.first { $0.id == id } ?? symbols[0]
    }

    /// Where that symbol's page was left (or where it was tapped).
    var leftAnchor: PageAnchor? {
        let id = currentID ?? initialID
        return leftAnchors[id] ?? (id == initialID ? anchor : nil)
    }

    /// Before it's shown again (gone forward to, or its stack brought back): it opens on the
    /// symbol it was on, each page where it was.
    func startWhereLeft() {
        anchor = leftAnchor
        initialID = currentID ?? initialID
        pageAnchors.merge(leftAnchors) { $1 }
    }
}

/// What a results page shows (a search, or occurrences): its text, edited in the capsule (it
/// looks again as you type), and what it found so far.
@MainActor
protocol ResultsPageSearch: AnyObject, Observable {
    var query: String { get set }
    var results: [CodeSymbol] { get }
    /// The text `results` are for.
    var resultsQuery: String { get }
    /// Up with each set of results.
    var version: Int { get }
    /// Still looking.
    var isPending: Bool { get }
    /// The page opens with the field focused.
    var startsEditing: Bool { get }
    /// The capsule's icon and the field's placeholder.
    var symbolName: String { get }
    var placeholder: String { get }
    /// A line above the capsule (files left out, say).
    var note: String? { get }
    /// Said when nothing's found, in place of No Results for its text.
    var emptyMessage: (title: String, detail: String)? { get }
    /// Its text can be changed (a tap on its capsule): not a diff's.
    var isEditable: Bool { get }
}

extension ResultsPageSearch {
    var isEditable: Bool { true }
    var emptyMessage: (title: String, detail: String)? { nil }
}

/// A search, for a results page: the files whose name contains it (each with all its symbols),
/// then the symbols it matches. The Code list itself is never
/// filtered. Or a diff (`diff`): its changed files and their hunks, named by `query`.
@MainActor @Observable
final class StackSearch: ResultsPageSearch, StackPageContent {
    /// What its results page zooms out of.
    let source: AnyHashable
    /// Edited on the results page: the search runs again.
    var query: String {
        didSet { if query != oldValue { start() } }
    }
    private(set) var results: [CodeSymbol] = []
    /// The query `results` are for.
    private(set) var resultsQuery = ""
    /// Up with each set of matches.
    private(set) var version = 0
    private(set) var isSearching = false
    /// What's collapsed on its page: its own, starting with nothing, so every result shows
    /// (the Code level's folded files hid theirs, under a count that included them).
    @ObservationIgnored let collapsed = CollapsedCodeStore.temporary()
    /// Its page opens with the search field focused (a search from the bar, which starts empty
    /// and shows results as you type).
    @ObservationIgnored let startsEditing: Bool
    /// A diff's page: its changes are the results (`query` is its name). A comparison's changes
    /// in place (`compare`), from its info.
    private(set) var diff: DiffSpec?
    /// Why the diff couldn't be shown (a side not downloaded, say).
    private(set) var diffError: String?
    /// The same, as it was thrown (its info offers Download for what's missing).
    @ObservationIgnored private(set) var diffFailure: (any Error)?
    /// How many files the diff changes in the whole repository, the project's folder and
    /// filter aside.
    @ObservationIgnored private var diffChangeCount = 0
    /// All the diff's cards: `results` are those the project's filter lets through. Each file's
    /// entry first, its hunks after it once they're read (`loadHunks`).
    @ObservationIgnored private var diffCards: [CodeSymbol] = []
    /// What the diff's cards need to read a file's hunks.
    @ObservationIgnored private var diffSource: (project: ProjectInfo, sides: DiffSides, changes: [String: GitChange])?
    /// The hunks being read, by file.
    @ObservationIgnored private var hunkLoads: [URL: Task<Void, Never>] = [:]
    /// Waiting for the diff's files (`diffLoaded`).
    @ObservationIgnored private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    @ObservationIgnored private let model: CodeDocumentModel
    @ObservationIgnored private var task: Task<Void, Never>?

    init(query: String, source: AnyHashable, startsEditing: Bool = false,
         diff: DiffSpec? = nil, model: CodeDocumentModel) {
        self.startsEditing = startsEditing
        self.diff = diff
        self.query = query
        self.source = source
        self.model = model
        start()
    }

    /// Nothing found yet, but the search hasn't finished.
    var isPending: Bool {
        isSearching || resultsQuery != query
    }

    var symbolName: String { diff == nil ? "magnifyingglass" : "plusminus" }
    var isEditable: Bool { diff == nil }
    /// What it finds (an address opens with its row on top of the results).
    var placeholder: String { String(localized: "Symbol · Branch · Commit · URL") }
    /// `SomeFile.c:980`: the files it names, and the line their title opens at.
    var lineQuery: FileLineQuery? { diff == nil ? FileLineQuery(query) : nil }

    /// A diff with no files shown: none changed, or none in the project's folder and filter.
    var emptyMessage: (title: String, detail: String)? {
        guard diff != nil else { return nil }
        if diffFailure != nil {
            return (String(localized: "Couldn’t Show the Diff"), diffError ?? "")
        }
        if diffChangeCount == 0 {
            return (String(localized: "No Changes"), String(localized: "No files differ."))
        }
        let detail = diffChangeCount == 1
            ? String(localized: "The file it changes is outside the project’s folder or filter.")
            : String(localized: "The \(diffChangeCount.formatted()) files it changes are outside the project’s folder or filter.")
        return (String(localized: "No Files Shown"), detail)
    }

    /// While the project's symbols are still being read, the search finds only those read.
    var note: String? {
        if diff != nil { return diffError }
        if let lineQuery {
            return String(localized: "Tap a file’s name to open it at line \(lineQuery.line).")
        }
        guard let progress = model.indexingProgress else { return nil }
        let left = (progress.total - progress.done).formatted()
        if progress.isPaused {
            return String(localized: "Symbols of \(left) files aren’t read yet (the project is very big): they’re read as their files show.")
        }
        return String(localized: "Still reading symbols: \(progress.done.formatted()) of \(progress.total.formatted()) files.")
    }

    /// A diff's file title showed: its hunks, read now (from the clone, or GitHub), after it.
    func loadHunks(of file: URL) {
        guard let source = diffSource, hunkLoads[file] == nil,
              let index = diffCards.firstIndex(where: { $0.kind == .file && $0.fileURL == file && !$0.isIndexed }),
              let path = diffCards[index].diff?.path, let change = source.changes[path]
        else { return }
        hunkLoads[file] = Task { [weak self] in
            let patch = try? await DiffContents.patch(of: path, sides: source.sides, projectID: source.project.id)
            guard let self else { return }
            hunkLoads[file] = nil
            guard let index = diffCards.firstIndex(where: { $0.kind == .file && $0.fileURL == file }) else { return }
            diffCards.replaceSubrange(index...index,
                                      with: DiffContents.cards(for: change, patch: patch ?? "",
                                                                    project: source.project, sides: source.sides))
            results = model.filtered(diffCards: diffCards)
            version += 1
        }
    }

    /// A line of a changed file (1-based, in its newer version) in the file's whole diff: the
    /// new file's lines before it, the lines removed before it, and the diff's header. Counted
    /// from the file's hunks read so far (`hunksLoaded`).
    func wholeDiffLine(ofNewLine target: Int, path: String) -> Int {
        var removed = 0
        for hunk in diffCards where hunk.kind == .hunk && hunk.diff?.path == path {
            var lastNew = (hunk.diff?.lines.first(where: { $0.newNumber != nil })?.newNumber ?? 1) - 1
            for line in hunk.diff?.lines ?? [] {
                if line.kind == .removed {
                    if lastNew < target { removed += 1 }
                } else if let new = line.newNumber {
                    lastNew = new
                }
            }
        }
        return (target - 1) + removed + 1
    }

    /// The diff's files shown (each one's entry), in its order.
    var diffFiles: [CodeSymbol] {
        results.filter { $0.kind == .file && $0.diff != nil }
    }

    /// The project it searches.
    var projectID: String? { model.symbolsProjectID }

    /// Another comparison on the same page (a side changed in its info, swapped, or the other
    /// way of comparing): its files follow, and its name.
    func compare(_ comparison: GitComparison) {
        let source = DiffSpec.Source.comparison(base: comparison.base, head: comparison.head, mode: comparison.mode)
        diff = DiffSpec(source: source)
        let name = DiffSpec.name(for: source)
        if name == query { start() } else { query = name }  // a new name starts it itself
    }

    /// The same diff read again (what was missing, downloaded).
    func reload() {
        start()
    }

    /// The lines the diff adds and removes in the files shown, from each one's patch (`nil`:
    /// its files aren't listed yet).
    func lineTotals() async -> (added: Int, removed: Int)? {
        guard let source = diffSource else { return nil }
        var added = 0, removed = 0
        for path in diffFiles.compactMap(\.diff?.path) {
            guard !Task.isCancelled else { return nil }
            guard let patch = try? await DiffContents.patch(of: path, sides: source.sides,
                                                                 projectID: source.project.id) else { continue }
            for line in UnifiedDiff(patch).lines {
                if line.kind == .added { added += 1 } else if line.kind == .removed { removed += 1 }
            }
        }
        return (added, removed)
    }

    /// Once the diff's files are listed (at once if they are).
    func diffLoaded() async {
        guard diff != nil, isPending else { return }
        await withCheckedContinuation { loadWaiters.append($0) }
    }

    /// Once a file's hunks are read (at once if they are).
    func hunksLoaded(of file: URL) async {
        loadHunks(of: file)
        await hunkLoads[file]?.value
    }

    private func resumeWaiters() {
        let waiters = loadWaiters
        loadWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// A diff's page, after the project's filter may have changed: the files it lets through.
    func refilter() {
        guard diff != nil else { return }
        let shown = model.filtered(diffCards: diffCards)
        guard shown != results else { return }
        results = shown
        version += 1
    }

    /// No stack has its page anymore: stops looking.
    deinit { task?.cancel() }

    private func start() {
        task?.cancel()
        task = nil
        let query = query
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            results = []
            resultsQuery = query
            version += 1
            isSearching = false
            return
        }
        isSearching = true
        let model = model
        if let diff {
            // A diff: the files it changes, from the clone (or GitHub, for a Web project); each
            // one's hunks when its title shows (`loadHunks`).
            task = Task { [weak self] in
                var cards: [CodeSymbol] = []
                var total = 0
                var failure: (any Error)?
                var source: (project: ProjectInfo, sides: DiffSides, changes: [String: GitChange])?
                if let project = await model.findProject() {  // perhaps not known yet, as the app opens
                    do {
                        let (sides, changes, all) = try await DiffContents.changes(diff, project: project)
                        total = all
                        cards = changes.map { DiffContents.entry(for: $0, project: project, sides: sides) }
                        source = (project, sides, Dictionary(changes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }))
                    } catch {
                        failure = error
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.diffSource = source
                self.diffCards = cards
                self.diffChangeCount = total
                self.results = model.filtered(diffCards: cards)
                self.diffError = failure?.localizedDescription
                self.diffFailure = failure
                self.resultsQuery = query
                self.version += 1
                self.isSearching = false
                self.resumeWaiters()
            }
            return
        }
        if let target = FileLineQuery(query) {
            // A place in a file: just the files it names.
            let all = model.listSymbols, openFile = model.url
            task = Task { [weak self] in
                let files = await Task.detached(priority: .userInitiated) {
                    target.files(in: all, openFile: openFile)
                }.value
                guard !Task.isCancelled, let self else { return }
                self.results = files
                self.resultsQuery = query
                self.version += 1
                self.isSearching = false
            }
            return
        }
        task = Task { [weak self] in
            // The symbols may still be getting ready (a search right after opening a file).
            guard let stream = await model.searchStream(query), !Task.isCancelled else {
                // No symbols to search: nothing found (not still looking).
                guard let self, !Task.isCancelled else { return }
                self.resultsQuery = query
                self.version += 1
                self.isSearching = false
                return
            }
            let all = model.listSymbols
            let files = await Task.detached(priority: .userInitiated) {
                FileNameSearch.symbols(inFilesNamed: query, in: all, maxRank: 5)
            }.value
            var listed: [CodeSymbol] = []
            var listedIDs: Set<Int> = []
            for await matches in stream {
                guard !Task.isCancelled, let self else { return }
                // Rows already showing keep their places; matches found since go after them, best
                // first (each batch is ranked again, so a better one would push the others down).
                for symbol in files + matches where listedIDs.insert(symbol.id).inserted {
                    listed.append(symbol)
                }
                self.results = listed
                self.resultsQuery = query
                self.version += 1
            }
            guard !Task.isCancelled, let self else { return }
            if self.results.isEmpty, self.resultsQuery != query {  // nothing came at all
                self.resultsQuery = query
                self.version += 1
            }
            self.isSearching = false
        }
    }
}

/// A results page (a search's, or occurrences'), stacked over what it was made from: the same
/// code blocks as the Code level's, with what it looks for in a capsule at the bottom (tap it to
/// change it; the results follow as you type). Tap a result's code for its card, stacked on top.
/// Swipe down to go back.
struct StackResultsView<Search: ResultsPageSearch, Results: View>: View {
    @Bindable var search: Search
    /// How many cards are under it in the stack (searches don't count), shown before the search
    /// (0: the stack's icon alone).
    let stackDepth: Int
    let stackActions: StackActions?
    /// The results shown: the ones not folded away on the page (a folded file hides its), so
    /// the count is what's there.
    let shownCount: @MainActor ([CodeSymbol]) -> Int
    /// The list, for the results so far and their query.
    @ViewBuilder let list: (_ symbols: [CodeSymbol], _ query: String, _ bar: ResultsBar) -> Results

    /// What's typed is exactly a branch's name or a commit's hash (`nil`: neither). A row on top
    /// of the results opens it, as Return does.
    var exactMatch: (@MainActor (String) async -> ExactMatch?)? = nil
    /// That row tapped, or Return on it.
    var onOpenMatch: (@MainActor (ExactMatch) -> Void)? = nil
    /// Show Info in its capsule's fan (a diff's page: the diff's own info). `nil`: none.
    var onInfo: (@MainActor () -> Void)? = nil
    /// What was searched lately, newest first: listed while nothing's typed (tap one to search
    /// it again). Read each time the field's emptied, so one just searched is there.
    var recentQueries: @MainActor () -> [String] = { [] }
    /// Return pressed on what's typed: it counts as searched (`recentQueries`).
    var onSearched: (@MainActor () -> Void)? = nil
    @State private var match: ExactMatch?

    @State private var isEditing: Bool
    /// Scrolling down hides the capsule; scrolling up shows it.
    @State private var isBarHidden = false
    /// The capsule's actions are fanned out (the page blurs behind them).
    @State private var isMenuOpen = false
    @Environment(\.dismiss) private var dismiss

    init(search: Search, stackDepth: Int, stackActions: StackActions?,
         exactMatch: (@MainActor (String) async -> ExactMatch?)? = nil,
         onOpenMatch: (@MainActor (ExactMatch) -> Void)? = nil,
         onInfo: (@MainActor () -> Void)? = nil,
         recentQueries: @escaping @MainActor () -> [String] = { [] },
         onSearched: (@MainActor () -> Void)? = nil,
         shownCount: @escaping @MainActor ([CodeSymbol]) -> Int,
         @ViewBuilder list: @escaping (_ symbols: [CodeSymbol], _ query: String,
                                       _ bar: ResultsBar) -> Results) {
        self.search = search
        self.stackDepth = stackDepth
        self.stackActions = stackActions
        self.exactMatch = exactMatch
        self.onOpenMatch = onOpenMatch
        self.onInfo = onInfo
        self.recentQueries = recentQueries
        self.onSearched = onSearched
        self.shownCount = shownCount
        self.list = list
        // Come forward to again, it's not being typed anymore.
        _isEditing = State(initialValue: search.startsEditing && search.query.isEmpty)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            content
            // The capsule's actions fanned out: the page blurs, as under a menu. A tap folds them.
            if isMenuOpen {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { isMenuOpen = false }
                    .transition(.opacity)
            }
            if !isEditing {
                capsule
                    .padding(.bottom, 8)
                    .offset(y: isBarHidden ? 120 : 0)
                    .opacity(isBarHidden ? 0 : 1)
                    .allowsHitTesting(!isBarHidden)
                    .animation(.smooth(duration: 0.25), value: isBarHidden)
            }
        }
        .animation(.smooth(duration: 0.25), value: isMenuOpen)
        // The field sits right on the keyboard: UIKit's keyboard guide places it (SwiftUI's own
        // keyboard room, on a pushed page, left it floating above it or under it).
        .overlay {
            if isEditing {
                KeyboardDocked {
                    SymbolSearchEditor(query: $search.query, isSearching: search.isPending,
                                       placeholder: search.placeholder,
                                       onClose: { isEditing = false },
                                       onSubmit: {
                                           if let match, let onOpenMatch {
                                               onOpenMatch(match)
                                           } else {
                                               if !isQueryEmpty { onSearched?() }
                                               isEditing = false
                                           }
                                       },
                                       // A search begun in the bar goes on being typed here.
                                       selectsAll: !search.startsEditing)
                }
                .ignoresSafeArea(.keyboard)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        // Closing the field before typing anything: nothing to show, so back to where it was.
        .onChange(of: isEditing) {
            if !isEditing, isQueryEmpty { dismiss() }
        }
        // Looked up a moment after typing stops (a Web project's commit asks GitHub).
        .task(id: trimmedQuery) {
            match = nil
            guard let exactMatch, !trimmedQuery.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await exactMatch(trimmedQuery)
            if !Task.isCancelled { match = found }
        }
    }

    private var trimmedQuery: String {
        search.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isQueryEmpty: Bool { trimmedQuery.isEmpty }

    @ViewBuilder
    private var content: some View {
        if isQueryEmpty {
            // Waiting for the first letters: what was searched lately, to search again.
            RecentQueriesList(queries: recentQueries()) { search.query = $0 }
        } else {
            VStack(spacing: 0) {
                if let match, let onOpenMatch {
                    ExactMatchRow(match: match) { onOpenMatch(match) }
                }
                // A branch or commit found: no No Results under it.
                SearchResultsContent(search: search, showsNoResults: match == nil) { symbols, query in
                    list(symbols, query, ResultsBar(isHidden: { isBarHidden }, setHidden: { isBarHidden = $0 }))
                }
            }
            // The whole screen, the row at the top, whatever's under it: with nothing found but a
            // branch or commit, the page was only as tall as its row, and the capsule (at the
            // bottom of the page) came up over it in the middle of the screen.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    /// A tap on its capsule: change the search (`nil` for a diff's: a new one on top).
    private var editAction: (@MainActor () -> Void)? {
        guard search.isEditable else { return nil }
        return { isEditing = true }
    }

    private var capsule: some View {
        VStack(spacing: 6) {
            if let note = search.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // The stack's place (searches don't count: with no card under it, just the icon).
            // A tap changes the search (a diff's starts a new one on top, as a card's does).
            StackCaption(depth: stackDepth, showsDepth: true, symbolImage: search.symbolName, title: search.query,
                         actions: stackActions,
                         ownItems: onInfo.map { info in
                             [FanItem(id: "info", title: String(localized: "Show Info"), symbolImage: "info.circle",
                                      action: info)]
                         } ?? [],
                         isMenuOpen: $isMenuOpen,
                         onTap: editAction) {
                if search.isPending {
                    ProgressView().controlSize(.small)
                } else {
                    Text(verbatim: "· \(shownCount(search.results))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
        }
    }
}

/// Content docked right on top of the keyboard (or at the bottom without one), with UIKit's
/// keyboard layout guide. The rest of it lets touches through.
struct KeyboardDocked<Content: View>: UIViewControllerRepresentable {
    @ViewBuilder let content: () -> Content

    func makeUIViewController(context: Context) -> KeyboardDockController<Content> {
        KeyboardDockController(rootView: content())
    }

    func updateUIViewController(_ controller: KeyboardDockController<Content>, context: Context) {
        controller.host.rootView = content()
    }
}

final class KeyboardDockController<Content: View>: UIViewController {
    let host: UIHostingController<Content>

    init(rootView: Content) {
        host = UIHostingController(rootView: rootView)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        view = PassThroughView()
        view.backgroundColor = .clear
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        host.view.backgroundColor = .clear
        host.sizingOptions = [.intrinsicContentSize]
        host.safeAreaRegions = []  // the guide places it; no keyboard room inside too
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    /// Touches outside the docked content go to what's under it.
    private final class PassThroughView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? nil : hit
        }
    }
}

/// What's typed, found exactly: a branch (compared with the checkout) or a commit (its files).
enum ExactMatch: Equatable {
    case branch(String)
    case commit(GitCommit)
    /// An https:// address: a repository, or one of its files.
    case url(URL)
}

/// What was searched lately, on an empty search's page: tap one to search it again.
private struct RecentQueriesList: View {
    let queries: [String]
    let onChoose: @MainActor (String) -> Void

    var body: some View {
        List {
            if !queries.isEmpty {
                Section("Recent") {
                    ForEach(queries, id: \.self) { query in
                        Button { onChoose(query) } label: {
                            Label {
                                Text(verbatim: query).lineLimit(1)
                            } icon: {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.never)
    }
}

/// A branch, commit or address found exactly as typed, on top of a search's results: tap it (or
/// press Return) to open it.
private struct ExactMatchRow: View {
    let match: ExactMatch
    let onOpen: @MainActor () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: symbolImage)
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(verbatim: detail)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityHint(hint)
    }

    private var hint: Text {
        switch match {
        case .branch: Text("Compares the checked out code with this branch")
        case .commit: Text("Shows the files this commit changed")
        case .url: Text("Opens the repository, or its file")
        }
    }

    private var symbolImage: String {
        switch match {
        case .branch: "arrow.left.arrow.right"
        case .commit: "smallcircle.filled.circle"
        case .url: "link"
        }
    }

    private var title: String {
        switch match {
        case .branch: String(localized: "Compare with Branch")
        case .commit(let commit): commit.summary.isEmpty ? String(localized: "Show Commit") : commit.summary
        case .url: String(localized: "Open Link")
        }
    }

    /// The branch's name; the commit's hash, author and when; the address.
    private var detail: String {
        switch match {
        case .branch(let name): name
        case .commit(let commit):
            commit.shortID + " · " + commit.author + " · " + commit.date.formatted(.relative(presentation: .named))
        case .url(let url): url.absoluteString
        }
    }
}

/// The capsule under a results list, for the list's scrolling: scrolling down hides it, up shows
/// it. The list asks whether it's hidden now, so it knows to show it again.
struct ResultsBar {
    let isHidden: @MainActor () -> Bool
    let setHidden: @MainActor (Bool) -> Void

    /// For results with nothing to hide.
    static let none = ResultsBar(isHidden: { false }, setHidden: { _ in })
}

/// A search's results so far, as a list (`list`): a spinner until the first come, and No
/// Results if none do. Observes the search itself, so only this redraws as results come in.
/// The results, the same list while matches come in (a fresh one for each query).
struct SearchResultsContent<Search: ResultsPageSearch, Results: View>: View {
    let search: Search
    /// `false`: nothing at all when nothing's found (a row above says what was).
    var showsNoResults = true
    @ViewBuilder let list: (_ symbols: [CodeSymbol], _ query: String) -> Results

    var body: some View {
        if search.results.isEmpty && search.isPending {
            placeholder { ProgressView() }
        } else if search.results.isEmpty {
            placeholder {
                if let message = search.emptyMessage {
                    ContentUnavailableView(message.title, systemImage: search.symbolName,
                                           description: Text(message.detail))
                } else if showsNoResults {
                    ContentUnavailableView.search(text: search.query)
                }
            }
        } else {
            // A fresh list for each query, not for each batch of matches: rebuilt, every row's
            // code was laid out and colored again (it flashed) and its counts worked out again.
            list(search.results, search.resultsQuery)
                .id(search.resultsQuery)
        }
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        // In a stack, so an empty one (nothing to say) still takes the space below the row.
        ZStack {
            Color.clear
            content()
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
    }
}

/// What a stack page's capsule offers (`StackCaption`), and its stack's sheet.
struct StackActions {
    /// Show Stack: the stack's pages, in a sheet.
    let show: @MainActor () -> Void
    /// Sets the stack aside (the chip over the bar brings it back): Set Aside in the caption's
    /// menu.
    var setAside: (@MainActor () -> Void)? = nil
    /// Close Stack in the caption's menu: every page closes at once.
    var close: (@MainActor () -> Void)? = nil
    /// A tap on a page's capsule: a new search, on top.
    var search: (@MainActor () -> Void)? = nil
    /// Show in Code Level in a card's caption menu (and a result's hold menu): the stack set
    /// aside, and the Code level at the symbol, unfolded.
    var showInCodeLevel: (@MainActor (CodeSymbol) -> Void)? = nil
    /// The stack has more than this page (under it, or gone back from): a card shows its icon.
    var hasOtherPages = false
}

/// A stack page's capsule at the bottom, a card's or a results page's: "▣ 3 | icon title detail".
/// Hold it for its actions, fanned out as the set-aside stacks' chip does (`HoldFan`), from the
/// capsule up: Set Aside, the page's own (Show Info), Review (a review in progress), Close Stack.
/// Tap its stack count for the stack's pages (Show Stack), anywhere else to search.
struct StackCaption<Detail: View>: View {
    /// The page's place in the stack (0: none, the icon alone).
    let depth: Int
    /// The place before the title (a card's when it isn't the only page; the others' always).
    let showsDepth: Bool
    let symbolImage: String
    let title: String
    let actions: StackActions?
    /// The page's own actions, first.
    var ownItems: [FanItem] = []
    /// The stacks set aside (the Code level's), last: over a line, with the review.
    var stacks: [FanItem] = []
    /// Its actions are fanned out (the page blurs behind them).
    @Binding var isMenuOpen: Bool
    /// The stack count on screen: a tap there shows the stack.
    @State private var depthFrame: CGRect = .zero
    /// A tap (`nil`: the stack's search, `StackActions.search`).
    var onTap: (@MainActor () -> Void)? = nil
    /// After the title (a card's file, a results page's count).
    @ViewBuilder let detail: () -> Detail

    static var height: CGFloat { 36 }

    /// The review in progress: Review in the fan, on every page.
    @Environment(ReviewDraft.self) private var review: ReviewDraft?

    /// Nearest the capsule first: Set Aside at the bottom (and a flick up), Close Stack at the top.
    private var items: [FanItem] {
        var items: [FanItem] = []
        if let setAside = actions?.setAside {
            items.append(FanItem(id: "aside", title: String(localized: "Set Aside"),
                                 symbolImage: "square.stack.3d.down.right", isFlicked: true, action: setAside))
        }
        items += ownItems
        // The review in progress: it opens again. Slid off to the left, it's hidden (kept, in
        // the sidebar), as its composer's X does.
        if let review, review.isShown {
            items.append(FanItem(id: "review", title: String(localized: "Review"), symbolImage: "text.bubble",
                                 action: { review.open(projectID: review.projectID) },
                                 onClose: { review.putAway() }))
        }
        if let close = actions?.close {
            items.append(FanItem(id: "close", title: String(localized: "Close Stack"), symbolImage: "xmark",
                                 isDestructive: true, action: close))
        }
        return items + stacks
    }

    /// The Code level's own items open something new; those after them come back to something.
    private var lineBefore: Int? {
        actions == nil && !ownItems.isEmpty && items.count > ownItems.count ? ownItems.count : nil
    }

    var body: some View {
        // Tap: search. Hold: its actions.
        HoldFan(items: items, lineBefore: lineBefore, isOpen: $isMenuOpen, onTap: { point in tap(at: point) }) {
            capsule
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text("Searches. Touch and hold for its actions."))
                .accessibilityActions {
                    if let actions, showsDepth {
                        Button("Show Stack", action: actions.show)
                    }
                }
        }
    }

    /// On the stack's icon or count: the stack's pages. Elsewhere: the capsule's own tap (search).
    private func tap(at point: CGPoint) {
        if let actions, showsDepth, depthFrame.insetBy(dx: -8, dy: -12).contains(point) {
            actions.show()
        } else if let action = onTap ?? actions?.search {
            action()
        } else {
            isMenuOpen = true
        }
    }

    @ViewBuilder
    private var capsule: some View {
        let label = HStack(spacing: 6) {
            if showsDepth {
                HStack(spacing: 2) {
                    Image(systemName: "square.stack")
                    // No number with no card in the stack (a search page at the bottom).
                    if depth > 0 {
                        Text(depth, format: .number)
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.secondary)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { depthFrame = $0 }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(depth > 0 ? Text("Page \(depth) in the stack") : Text("The stack"))
                Divider().frame(height: 14)
            }
            Image(systemName: symbolImage)
                .foregroundStyle(.tint)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            detail()
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .frame(height: Self.height)
        .contentShape(Capsule())

        if #available(iOS 26.0, *) {
            label.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            label.background(.bar, in: Capsule())
        }
    }
}

/// A page of the stack, in its sheet: one row, whatever the page shows.
struct StackItem: Identifiable {
    let id: CardRoute
    let title: String
    let symbolImage: String
    /// Under the title: a card's file, or how much a page found.
    var detail: String? = nil
    /// A card's: its symbol, for its first lines of code under the chevron.
    var symbol: CodeSymbol? = nil
    /// A search's or Occurrences' results, or a diff's files, under the chevron.
    var results: [CodeSymbol] = []
}

/// The stack's pages in a sheet, a row each, growing up as a stack does: the first at the bottom,
/// the ones gone back from dimmed above the open ones. Tap one to go back (or forward) to it. Its
/// chevron unfolds what's in it: a card's first lines of code, or what a page found (tap a
/// result for its card).
struct StackSheet: View {
    let items: [StackItem]
    /// How many of them are open; the rest were gone back from.
    let openCount: Int
    let openFile: URL
    /// A row tapped, or a result in it.
    let onChoose: @MainActor (CardRoute, CodeSymbol?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(items.enumerated().reversed(), id: \.element.id) { index, item in
                let isOpen = index < openCount
                if !item.results.isEmpty {
                    DisclosureGroup {
                        ForEach(item.results) { result in
                            row(result.name, image: result.kind.systemImage, detail: place(of: result)) {
                                onChoose(item.id, result)
                            }
                        }
                    } label: {
                        row(for: item, isOpen: isOpen)
                    }
                } else if let symbol = item.symbol, !symbol.preview.isEmpty {
                    DisclosureGroup {
                        CodePreviewText(symbol: symbol, fileExtension: (symbol.fileURL ?? openFile).pathExtension)
                    } label: {
                        row(for: item, isOpen: isOpen)
                    }
                } else {
                    row(for: item, isOpen: isOpen)
                }
            }
            .navigationTitle("Stack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(for item: StackItem, isOpen: Bool) -> some View {
        row(item.title, image: item.symbolImage, detail: item.detail) { onChoose(item.id, nil) }
            .opacity(isOpen ? 1 : 0.4)
            .accessibilityHint(isOpen ? "" : "Goes forward to it")
    }

    /// Plain-styled, so in a chevron's row a tap on it isn't the chevron's.
    private func row(_ title: String, image: String, detail: String?,
                     action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .lineLimit(1)
                    if let detail {
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } icon: {
                Image(systemName: image)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "main.c · Line 12"; a file's own row has its name already.
    private func place(of symbol: CodeSymbol) -> String? {
        guard symbol.kind != .file else { return nil }
        return (symbol.fileURL ?? openFile).displayFileName + " · " + symbol.lineLabel
    }
}
