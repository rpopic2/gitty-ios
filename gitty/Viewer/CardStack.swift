import SwiftUI
import UIKit

/// The pages stacked over the Code level, in the order they were opened. None is ever taken out from
/// under the one on screen (that cost the card above its swipe-down). Each holds what it shows, so it
/// lives as long as a stack has it.
enum CardRoute: Hashable {
    case card(StackedCard)
    case results(StackSearch)
    case diff(DiffModel)
    case occurrences(OccurrenceSearch)
    /// The checked-out branch's or a file's.
    case history(HistoryModel)
    /// The project's page, with its checked-out branch's.
    case project(HistoryModel)
    case issue(IssueModel)
}

/// Equal only to itself.
nonisolated protocol StackPageContent: AnyObject, Hashable {}

nonisolated extension StackPageContent {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// What a card pages through, and where it is.
@MainActor @Observable
final class StackedCard: StackPageContent {
    let symbols: [CodeSymbol]
    /// The page it opens on, not the one on screen (`currentID`).
    private(set) var initialID: Int
    private(set) var anchor: PageAnchor?
    let zoomSource: AnyHashable
    /// See `SymbolPager.pageAnchors`.
    private(set) var pageAnchors: [Int: PageAnchor]
    /// The symbol on screen, once it has opened.
    var currentID: Int?
    /// Where its pages were left, by symbol.
    @ObservationIgnored var leftAnchors: [Int: PageAnchor] = [:]

    init(symbols: [CodeSymbol], initialID: Int, anchor: PageAnchor?, zoomSource: AnyHashable,
         pageAnchors: [Int: PageAnchor] = [:]) {
        self.symbols = symbols
        self.initialID = initialID
        self.anchor = anchor
        self.zoomSource = zoomSource
        self.pageAnchors = pageAnchors
    }

    /// The symbol it's on.
    var symbol: CodeSymbol {
        let id = currentID ?? initialID
        return symbols.first { $0.id == id } ?? symbols[0]
    }

    /// Where that symbol's page was left, or tapped.
    var leftAnchor: PageAnchor? {
        let id = currentID ?? initialID
        return leftAnchors[id] ?? (id == initialID ? anchor : nil)
    }

    /// Before it's shown again: it opens on the symbol it was on, each page where it was.
    func startWhereLeft() {
        anchor = leftAnchor
        initialID = currentID ?? initialID
        pageAnchors.merge(leftAnchors) { $1 }
    }
}

/// What a results page shows: a search, occurrences or a diff.
@MainActor
protocol ResultsPageSearch: AnyObject, Observable {
    var query: String { get }
    var results: [CodeSymbol] { get }
    /// The text `results` are for.
    var resultsQuery: String { get }
    var version: Int { get }
    var isPending: Bool { get }
    var startsEditing: Bool { get }
    var symbolName: String { get }
    var placeholder: String { get }
    /// Above the capsule (files left out, say).
    var note: String? { get }
    /// Instead of No Results.
    var emptyMessage: (title: String, detail: String)? { get }
}

extension ResultsPageSearch {
    var startsEditing: Bool { false }
    var placeholder: String { "" }
    var emptyMessage: (title: String, detail: String)? { nil }
}

/// A search: the files whose name contains it (each with its symbols), then the symbols it matches.
@MainActor @Observable
final class StackSearch: ResultsPageSearch, StackPageContent {
    let source: AnyHashable
    /// Edited on the results page.
    var query: String {
        didSet { if query != oldValue { start() } }
    }
    private(set) var results: [CodeSymbol] = []
    private(set) var resultsQuery = ""
    private(set) var version = 0
    private(set) var isSearching = false
    /// Its own, or the Code level's folded files would hide results.
    @ObservationIgnored let collapsed = CollapsedCodeStore.temporary()
    /// With the field focused: a new, empty search.
    @ObservationIgnored let startsEditing: Bool
    @ObservationIgnored private let model: CodeDocumentModel
    @ObservationIgnored private var task: Task<Void, Never>?

    init(query: String, source: AnyHashable, startsEditing: Bool = false, model: CodeDocumentModel) {
        self.startsEditing = startsEditing
        self.query = query
        self.source = source
        self.model = model
        start()
    }

    var isPending: Bool {
        isSearching || resultsQuery != query
    }

    var symbolName: String { "magnifyingglass" }
    /// An address opens with its row on top of the results.
    var placeholder: String { String(localized: "Symbol · Branch · Commit · URL") }
    /// `SomeFile.c:980`.
    var lineQuery: FileLineQuery? { FileLineQuery(query) }

    /// The search finds only the symbols read so far.
    var note: String? {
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

    /// No stack has its page anymore.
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
        if let target = FileLineQuery(query) {
            // Just the files it names.
            task = Task { [weak self] in
                @MainActor func named() async -> [CodeSymbol] {
                    let all = model.listSymbols
                    return await Task.detached(priority: .userInitiated) { target.files(in: all) }.value
                }
                await model.read(await named().filter { $0.kind == .file }.map(\.fileURL))
                let files = await named()
                guard !Task.isCancelled, let self else { return }
                self.results = files
                self.resultsQuery = query
                self.version += 1
                self.isSearching = false
            }
            return
        }
        task = Task { [weak self] in
            if let index = await model.index(), !Task.isCancelled {
                let files = await Task.detached(priority: .userInitiated) {
                    FileNameSearch.symbols(inFilesNamed: query, in: index.symbols, maxRank: 5)
                }.value
                var listed: [CodeSymbol] = []
                var listedIDs: Set<Int> = []
                for await matches in SymbolSearch.stream(query, in: index) {
                    guard !Task.isCancelled, let self else { return }
                    // Rows already showing keep their places, new ones go after them, best first.
                    for symbol in files + matches where listedIDs.insert(symbol.id).inserted {
                        listed.append(symbol)
                    }
                    self.results = listed
                    self.resultsQuery = query
                    self.version += 1
                }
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

/// A results page, stacked over what it was made from: code blocks like the Code level's, over the
/// capsule with what it looks for.
struct StackResultsView<Search: ResultsPageSearch, Results: View>: View {
    let search: Search
    /// `nil`: not editable (a diff's name).
    let text: Binding<String>?
    let stackDepth: Int
    let stackActions: StackActions?
    /// Those not folded away.
    let shownCount: ([CodeSymbol]) -> Int
    @ViewBuilder let list: (_ symbols: [CodeSymbol], _ query: String, _ bar: ResultsBar) -> Results

    /// What's typed is exactly a branch, a commit or an address (`nil`: none). A row on top of the
    /// results opens it, as Return does.
    var exactMatch: ((String) async -> ExactMatch?)? = nil
    var onOpenMatch: ((ExactMatch) -> Void)? = nil
    /// `nil`: no Show Info.
    var onInfo: (() -> Void)? = nil
    /// Newest first, listed while nothing's typed. Read each time the field's emptied.
    var recentQueries: () -> [String] = { [] }
    /// Return pressed: it counts as searched.
    var onSearched: (() -> Void)? = nil
    @State private var match: ExactMatch?

    @State private var isEditing: Bool
    @State private var isBarHidden = false
    @Environment(\.dismiss) private var dismiss

    init(search: Search, text: Binding<String>? = nil, stackDepth: Int, stackActions: StackActions?,
         exactMatch: ((String) async -> ExactMatch?)? = nil,
         onOpenMatch: ((ExactMatch) -> Void)? = nil,
         onInfo: (() -> Void)? = nil,
         recentQueries: @escaping () -> [String] = { [] },
         onSearched: (() -> Void)? = nil,
         shownCount: @escaping ([CodeSymbol]) -> Int,
         @ViewBuilder list: @escaping (_ symbols: [CodeSymbol], _ query: String,
                                       _ bar: ResultsBar) -> Results) {
        self.search = search
        self.text = text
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
        BarPage(isHidden: $isBarHidden) {
            content
        } bar: { isMenuOpen in
            if !isEditing { capsule(isMenuOpen: isMenuOpen) }
        }
        // UIKit's keyboard guide places the field: SwiftUI's own keyboard room, on a pushed page, left
        // it floating.
        .overlay {
            if isEditing, let text {
                KeyboardDocked {
                    SymbolSearchEditor(query: text, isSearching: search.isPending,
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
        // Closed before anything was typed: back to where it was.
        .onChange(of: isEditing) {
            if !isEditing, isQueryEmpty { dismiss() }
        }
        // A moment after typing stops: a Web project's commit asks GitHub.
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
            // Nothing typed yet.
            RecentQueriesList(queries: recentQueries()) { text?.wrappedValue = $0 }
        } else {
            VStack(spacing: 0) {
                if let match, let onOpenMatch {
                    ExactMatchRow(match: match) { onOpenMatch(match) }
                }
                SearchResultsContent(search: search, showsNoResults: match == nil) { symbols, query in
                    list(symbols, query, ResultsBar(isHidden: { isBarHidden }, setHidden: { isBarHidden = $0 }))
                }
            }
            // The whole screen: only as tall as its row, the page had its capsule in the middle of the
            // screen.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    private var editAction: (() -> Void)? {
        guard text != nil else { return nil }
        return { isEditing = true }
    }

    private func capsule(isMenuOpen: Binding<Bool>) -> some View {
        VStack(spacing: 6) {
            if let note = search.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Its search is changed (a diff's starts a new one on top).
            StackCaption(depth: stackDepth, showsDepth: true, symbolImage: search.symbolName, title: search.query,
                         actions: stackActions,
                         ownItems: onInfo.map { info in
                             [FanItem(id: "info", title: String(localized: "Show Info"), symbolImage: "info.circle",
                                      action: info)]
                         } ?? [],
                         isMenuOpen: isMenuOpen,
                         onSearch: editAction) {
                if search.isPending {
                    ProgressView().controlSize(.small)
                } else {
                    Text(verbatim: "· \(shownCount(search.results))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Content docked on top of the keyboard, or at the bottom. The rest lets touches through.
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

/// What's typed, found exactly.
enum ExactMatch: Equatable {
    case branch(String)
    case commit(GitCommit)
    case url(URL)
}

/// On an empty search's page.
private struct RecentQueriesList: View {
    let queries: [String]
    let onChoose: (String) -> Void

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

/// On top of a search's results: tap it (or press Return) to open it.
private struct ExactMatchRow: View {
    let match: ExactMatch
    let onOpen: () -> Void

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

    private var detail: String {
        switch match {
        case .branch(let name): name
        case .commit(let commit):
            commit.shortID + " · " + commit.author + " · " + commit.date.formatted(.relative(presentation: .named))
        case .url(let url): url.absoluteString
        }
    }
}

/// Hides and shows the capsule as a results list scrolls. The list asks whether it's hidden, so it
/// knows to show it again.
struct ResultsBar {
    let isHidden: () -> Bool
    let setHidden: (Bool) -> Void

    /// For results with nothing to hide.
    static let none = ResultsBar(isHidden: { false }, setHidden: { _ in })
}

/// A search's results so far: a spinner until the first, and No Results if there are none. Observes the
/// search itself, so only this redraws as they come.
struct SearchResultsContent<Search: ResultsPageSearch, Results: View>: View {
    let search: Search
    /// `false` when a row above says what was found.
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
            // A fresh list for each query, not for each batch: rebuilt, every row flashed.
            list(search.results, search.resultsQuery)
                .id(search.resultsQuery)
        }
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        // So an empty one still takes the space below the row.
        ZStack {
            Color.clear
            content()
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
    }
}

/// What the bar at the bottom offers. The Code level's only searches and lists the stacks set aside.
struct StackActions {
    /// The stack's pages, in a sheet.
    var show: (() -> Void)? = nil
    /// Holding its button shows them, growing up as in the sheet: those under the one on screen, then
    /// those gone back from.
    var pages: [FanItem] = []
    /// How many are under it.
    var pagesUnder = 0
    /// The bar's menu brings it back.
    var setAside: (() -> Void)? = nil
    /// Every page closes at once.
    var close: (() -> Void)? = nil
    /// A new search, on top.
    let search: () -> Void
    /// Holding the search button shows them.
    let recentSearches: [FanItem]
    /// Sets the stack aside, and goes to the symbol in Code.
    var showInCodeLevel: ((CodeSymbol) -> Void)? = nil
    /// Under it, or gone back from: a card shows its icon.
    var hasOtherPages = false
    /// The stacks set aside: choosing one sets the open one aside.
    let stacks: [FanItem]
}

/// The bar at the bottom of every screen: the stack's pages on the left, search on the right, and between
/// them the page's name, for its menu (`HoldFan`).
struct StackCaption<Detail: View>: View {
    /// 0: none, the icon alone.
    let depth: Int
    /// A card's only when it isn't the only page.
    let showsDepth: Bool
    let symbolImage: String
    let title: String
    let actions: StackActions?
    /// The page's own actions.
    var ownItems: [FanItem] = []
    @Binding var isMenuOpen: Bool
    /// `nil`: `StackActions.search`.
    var onSearch: (() -> Void)? = nil
    var isFiltered = false
    /// The feed filter's menu, in the stack button's place.
    var filterItems: [FanItem] = []
    /// After the title.
    @ViewBuilder let detail: () -> Detail

    static var height: CGFloat { 36 }
    /// The same on both sides, so the name is in the middle.
    private static var sideWidth: CGFloat { 60 }

    private enum Menu { case left, page, search }
    /// The one `isMenuOpen` is about.
    @State private var openMenu = Menu.page
    @Environment(ReviewDraft.self) private var review: ReviewDraft?

    /// What can be done here, nearest the capsule first.
    private var menu: [FanItem] {
        var items: [FanItem] = []
        if let setAside = actions?.setAside {
            items.append(FanItem(id: "aside", title: String(localized: "Set Aside"),
                                 symbolImage: "square.stack.3d.down.right", isFlicked: true, action: setAside))
        }
        items += ownItems
        // The review in progress. Slid off to the left, it's hidden, not deleted.
        if let review, review.isShown {
            items.append(FanItem(id: "review", title: String(localized: "Review"), symbolImage: "text.bubble",
                                 action: { review.open(projectID: review.projectID) },
                                 onClose: { review.putAway() }))
        }
        if let close = actions?.close {
            items.append(FanItem(id: "close", title: String(localized: "Close Stack"), symbolImage: "xmark",
                                 isDestructive: true, action: close))
        }
        return items
    }

    var body: some View {
        let menu = self.menu, stacks = actions?.stacks ?? []
        HStack(spacing: 8) {
            ZStack {
                if showsDepth, let show = actions?.show {
                    let pages = actions?.pages ?? [], under = actions?.pagesUnder ?? 0
                    HoldFan(items: pages, lineBefore: under < pages.count ? under : nil, edge: .leading, onTap: show,
                            isOpen: isOpen(.left)) {
                        sideLabel {
                            HStack(spacing: 2) {
                                Image(systemName: "square.stack")
                                // No cards under it.
                                if depth > 0 {
                                    Text(depth, format: .number)
                                        .monospacedDigit()
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(depth > 0 ? Text("Page \(depth) in the stack") : Text("The stack"))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { show() }
                    }
                } else if !filterItems.isEmpty {
                    HoldFan(items: filterItems, lineBefore: 3, edge: .leading, isOpen: isOpen(.left)) {
                        sideLabel {
                            Image(systemName: "line.3.horizontal.decrease")
                                .symbolVariant(isFiltered ? .circle.fill : .none)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Filter")
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
            .opacity(isMenuOpen && openMenu != .left ? 0 : 1)
            .frame(width: Self.sideWidth, alignment: .leading)
            HoldFan(items: menu + stacks, lineBefore: stacks.isEmpty ? nil : menu.count,
                    isOpen: isOpen(.page)) {
                capsule
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(Text("Opens its menu"))
            }
            .opacity(isMenuOpen && openMenu != .page ? 0 : 1)
            .frame(maxWidth: .infinity)
            ZStack {
                if let search = onSearch ?? actions?.search {
                    HoldFan(items: actions?.recentSearches ?? [], lineBefore: nil, edge: .trailing, onTap: search,
                            isOpen: isOpen(.search)) {
                        sideLabel { Image(systemName: "magnifyingglass") }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Search")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { search() }
                    }
                    .opacity(isMenuOpen && openMenu != .search ? 0 : 1)
                }
            }
            .frame(width: Self.sideWidth, alignment: .trailing)
        }
        .font(.subheadline)
    }

    /// One at a time; the page blurs under either.
    private func isOpen(_ menu: Menu) -> Binding<Bool> {
        Binding {
            isMenuOpen && openMenu == menu
        } set: { isOpen in
            openMenu = menu
            isMenuOpen = isOpen
        }
    }

    private func sideLabel<Icon: View>(@ViewBuilder icon: () -> Icon) -> some View {
        icon()
            .foregroundStyle(.tint)
            .padding(.horizontal, 10)
            .frame(minWidth: Self.height, minHeight: Self.height, maxHeight: Self.height)
            .contentShape(Capsule())
            .barGlass()
    }

    private var capsule: some View {
        HStack(spacing: 6) {
            Image(systemName: symbolImage)
                .foregroundStyle(.tint)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            detail()
        }
        .padding(.horizontal, 16)
        .frame(height: Self.height)
        .contentShape(Capsule())
        .barGlass()
    }
}

private extension View {
    @ViewBuilder
    func barGlass() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.bar, in: Capsule())
        }
    }
}

/// A page's row in the stack's sheet.
struct StackItem: Identifiable {
    let id: CardRoute
    let title: String
    let symbolImage: String
    /// A card's file, or how much a page found.
    var detail: String? = nil
    /// A card's, for its first lines of code under the chevron.
    var symbol: CodeSymbol? = nil
    /// What a page found, under the chevron.
    var results: [CodeSymbol] = []
}

/// The stack's pages, growing up: the first at the bottom, those gone back from dimmed above the open
/// ones. Tap one to go to it. Its chevron unfolds a card's first lines, or what a page found.
struct StackSheet: View {
    let items: [StackItem]
    /// The rest were gone back from.
    let openCount: Int
    /// A row, or a result in it.
    let onChoose: (CardRoute, CodeSymbol?) -> Void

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
                        CodePreviewText(symbol: symbol, fileExtension: symbol.fileURL.pathExtension)
                    } label: {
                        row(for: item, isOpen: isOpen)
                    }
                } else {
                    row(for: item, isOpen: isOpen)
                }
            }
            .navigationTitle("Stack")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(for item: StackItem, isOpen: Bool) -> some View {
        row(item.title, image: item.symbolImage, detail: item.detail) { onChoose(item.id, nil) }
            .opacity(isOpen ? 1 : 0.4)
            .accessibilityHint(isOpen ? "" : "Goes forward to it")
    }

    /// Plain-styled, so a tap on it isn't the chevron's.
    private func row(_ title: String, image: String, detail: String?,
                     action: @escaping () -> Void) -> some View {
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
        return symbol.fileURL.displayFileName + " · " + symbol.lineLabel
    }
}
