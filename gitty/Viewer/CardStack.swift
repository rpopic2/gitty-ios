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
    /// The branch's or a file's.
    case history(HistoryModel)
    case branches(projectID: String)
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
        model.readAll()  // before anything's typed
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
            // In the order found: rows already showing keep their places, new ones go after them, best
            // first. Each as last read.
            var order: [Int] = []
            var matched: [Int: CodeSymbol] = [:]
            var version: Int?
            while let next = await model.nextIndex(after: version) {
                version = next.version
                let files = await Task.detached(priority: .userInitiated) {
                    FileNameSearch.symbols(inFilesNamed: query, in: next.index.symbols, maxRank: 5)
                }.value
                let fileIDs = Set(files.map(\.id))
                for await matches in SymbolSearch.stream(query, in: next.index) {
                    guard !Task.isCancelled, let self else { return }
                    for symbol in matches where matched.updateValue(symbol, forKey: symbol.id) == nil {
                        order.append(symbol.id)
                    }
                    self.results = files + order.filter { !fileIDs.contains($0) }.compactMap { matched[$0] }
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
    let shownCount: @MainActor ([CodeSymbol]) -> Int
    @ViewBuilder let list: (_ symbols: [CodeSymbol], _ query: String, _ bar: ResultsBar) -> Results

    /// What's typed is exactly a branch, a commit or an address (`nil`: none). A row on top of the
    /// results opens it, as Return does.
    var exactMatch: (@MainActor (String) async -> ExactMatch?)? = nil
    var onOpenMatch: (@MainActor (ExactMatch) -> Void)? = nil
    /// `nil`: no Show Info.
    var onInfo: (@MainActor () -> Void)? = nil
    /// Newest first, listed while nothing's typed. Read each time the field's emptied.
    var recentQueries: @MainActor () -> [String] = { [] }
    /// Return pressed: it counts as searched.
    var onSearched: (@MainActor () -> Void)? = nil
    @State private var match: ExactMatch?

    @State private var isEditing: Bool
    @State private var isBarHidden = false
    @State private var isMenuOpen = false
    @Environment(\.dismiss) private var dismiss

    init(search: Search, text: Binding<String>? = nil, stackDepth: Int, stackActions: StackActions?,
         exactMatch: (@MainActor (String) async -> ExactMatch?)? = nil,
         onOpenMatch: (@MainActor (ExactMatch) -> Void)? = nil,
         onInfo: (@MainActor () -> Void)? = nil,
         recentQueries: @escaping @MainActor () -> [String] = { [] },
         onSearched: (@MainActor () -> Void)? = nil,
         shownCount: @escaping @MainActor ([CodeSymbol]) -> Int,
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
        ZStack(alignment: .bottom) {
            content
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
        .toolbar(.hidden, for: .navigationBar)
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

    private var editAction: (@MainActor () -> Void)? {
        guard text != nil else { return nil }
        return { isEditing = true }
    }

    private var capsule: some View {
        VStack(spacing: 6) {
            if let note = search.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // A tap changes the search (a diff's starts a new one on top).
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

/// On top of a search's results: tap it (or press Return) to open it.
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
    let isHidden: @MainActor () -> Bool
    let setHidden: @MainActor (Bool) -> Void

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

/// What a stack page's capsule offers.
struct StackActions {
    /// The stack's pages, in a sheet.
    let show: @MainActor () -> Void
    /// The chip over the bar brings it back.
    var setAside: (@MainActor () -> Void)? = nil
    /// Every page closes at once.
    var close: (@MainActor () -> Void)? = nil
    /// A tap on the capsule: a new search, on top.
    var search: (@MainActor () -> Void)? = nil
    /// Sets the stack aside, and goes to the symbol in Code.
    var showInCodeLevel: (@MainActor (CodeSymbol) -> Void)? = nil
    /// Under it, or gone back from: a card shows its icon.
    var hasOtherPages = false
}

/// A page's capsule: "▣ 3 | icon title detail". Hold it for its actions (`HoldFan`), tap its stack
/// count for the stack's pages, anywhere else to search.
struct StackCaption<Detail: View>: View {
    /// 0: none, the icon alone.
    let depth: Int
    /// A card's only when it isn't the only page.
    let showsDepth: Bool
    let symbolImage: String
    let title: String
    let actions: StackActions?
    /// The page's own actions, first.
    var ownItems: [FanItem] = []
    /// The stacks set aside, last, over a line.
    var stacks: [FanItem] = []
    @Binding var isMenuOpen: Bool
    /// A tap there shows the stack.
    @State private var depthFrame: CGRect = .zero
    /// `nil`: `StackActions.search`.
    var onTap: (@MainActor () -> Void)? = nil
    /// After the title.
    @ViewBuilder let detail: () -> Detail

    static var height: CGFloat { 36 }

    @Environment(ReviewDraft.self) private var review: ReviewDraft?

    /// Nearest the capsule first: a flick up picks that one.
    private var items: [FanItem] {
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

    /// On the stack's icon or count: its pages. Elsewhere: the capsule's own tap.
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
                    // No cards under it.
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

    /// Plain-styled, so a tap on it isn't the chevron's.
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
        return symbol.fileURL.displayFileName + " · " + symbol.lineLabel
    }
}
