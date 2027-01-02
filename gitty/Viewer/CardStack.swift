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
    case issue(IssueModel)
    case image(ImageModel)
    case find(FindModel)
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
    /// Where pages other than the first open, by symbol: an occurrence's line.
    private(set) var pageAnchors: [Int: PageAnchor]
    /// The symbol on screen, once it has opened.
    var currentID: Int?
    /// Where its pages were left, by symbol.
    @ObservationIgnored var leftAnchors: [Int: PageAnchor] = [:]

    /// Of all those given, only the symbols of `initialID`'s file: with a page for each of a project's tens
    /// of thousands, a text coming in froze the app for seconds (iOS 18). A diff's pages are its changed
    /// files.
    init(symbols: [CodeSymbol], initialID: Int, anchor: PageAnchor?, pageAnchors: [Int: PageAnchor] = [:]) {
        if let first = symbols.first(where: { $0.id == initialID }), first.diff == nil {
            self.symbols = symbols.filter { $0.fileURL == first.fileURL && $0.diff == nil }
        } else {
            self.symbols = symbols
        }
        self.initialID = initialID
        self.anchor = anchor
        self.pageAnchors = pageAnchors
    }

    /// The symbol it's on.
    var symbol: CodeSymbol {
        let id = currentID ?? initialID
        return symbols.first { $0.id == id } ?? symbols[0]
    }

    func startAnchor(of symbol: CodeSymbol) -> PageAnchor? {
        symbol.id == initialID ? anchor : pageAnchors[symbol.id]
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
    /// Instead of No Results. `download`: its button, if that helps.
    var emptyMessage: (title: String, detail: String, download: (() -> Void)?)? { get }
}

extension ResultsPageSearch {
    var startsEditing: Bool { false }
    var placeholder: String { "" }
    var emptyMessage: (title: String, detail: String, download: (() -> Void)?)? { nil }
}

/// A search: the files whose name contains it (each with its symbols), then the symbols it matches.
@MainActor @Observable
final class StackSearch: ResultsPageSearch, StackPageContent {
    /// Edited on the results page.
    var query: String {
        didSet { if query != oldValue { start() } }
    }
    private(set) var results: [CodeSymbol] = []
    /// `SomeFile.c:980`'s, with what each opens.
    @ObservationIgnored private(set) var lines: OccurrenceList?
    private(set) var resultsQuery = ""
    private(set) var version = 0
    private(set) var isSearching = false
    /// Its own, or the Code level's folded files would hide results.
    @ObservationIgnored let collapsed = CollapsedCodeStore.temporary()
    /// With the field focused: a new, empty search.
    @ObservationIgnored let startsEditing: Bool
    @ObservationIgnored private let model: CodeDocumentModel
    @ObservationIgnored private var task: Task<Void, Never>?

    init(query: String, startsEditing: Bool, model: CodeDocumentModel) {
        self.startsEditing = startsEditing
        self.query = query
        self.model = model
        start()
    }

    var isPending: Bool {
        isSearching || resultsQuery != query
    }

    var symbolName: String { "magnifyingglass" }
    /// An address opens with its row on top of the results.
    var placeholder: String { String(localized: "Symbol · File · URL") }

    /// The search finds only the symbols read.
    var note: String? {
        guard model.skippedFiles > 0 else { return nil }
        return String(localized: "Symbols of \(model.skippedFiles.formatted()) files aren’t read yet (the project is very big): they’re read as their files show.")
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
            // That line of the files it names.
            task = Task { [weak self] in
                var named: [CodeSymbol] = []
                if let index = await model.index() { named = await target.files(in: index) }
                var lines = OccurrenceList()
                // One that isn't downloaded, or is shorter, is only its title.
                await OccurrenceSearch.search(OccurrenceFile.files(in: named)) { file in
                    guard let text = await FileTextCache.shared.text(of: file.url),
                          let range = target.range(in: text as NSString) else { return [] }
                    return OccurrenceSearch.find([range], in: text, file: file)
                } publish: { batch in
                    for (file, found) in batch { lines.add(found, in: file) }
                }
                guard !Task.isCancelled, let self else { return }
                self.lines = lines
                self.results = lines.entries
                self.resultsQuery = query
                self.version += 1
                self.isSearching = false
            }
            return
        }
        task = Task { [weak self] in
            if let index = await model.index(), !Task.isCancelled {
                let files = await FileNameSearch.symbols(inFilesNamed: query, in: index)
                let fileIDs = Set(files.map(\.id))
                for await matches in SymbolSearch.stream(query, in: index) {
                    guard !Task.isCancelled, let self else { return }
                    self.lines = nil
                    self.results = files + matches.filter { !fileIDs.contains($0.id) }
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
    let stackActions: StackActions
    /// Those not folded away.
    let shownCount: ([CodeSymbol]) -> Int
    @ViewBuilder let list: (_ symbols: [CodeSymbol], _ query: String, _ bar: ResultsBar) -> Results

    /// For an address typed: a row on top of the results opens it, as Return does.
    let onOpenURL: ((URL) -> Void)?
    /// `nil`: no Show Info.
    let onInfo: (() -> Void)?
    /// Newest first, listed while nothing's typed. Read each time the field's emptied.
    let recentQueries: () -> [String]
    /// Return pressed: it counts as searched.
    let onSearched: (() -> Void)?

    @State private var isEditing: Bool
    @State private var isBarHidden = false
    @Environment(\.dismiss) private var dismiss

    init(search: Search, text: Binding<String>?, stackActions: StackActions,
         onOpenURL: ((URL) -> Void)?,
         onInfo: (() -> Void)?,
         recentQueries: @escaping () -> [String],
         onSearched: (() -> Void)?,
         shownCount: @escaping ([CodeSymbol]) -> Int,
         @ViewBuilder list: @escaping (_ symbols: [CodeSymbol], _ query: String,
                                       _ bar: ResultsBar) -> Results) {
        self.search = search
        self.text = text
        self.stackActions = stackActions
        self.onOpenURL = onOpenURL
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
                KeyboardDocked(lift: 0) {
                    SymbolSearchEditor(query: text, isSearching: search.isPending,
                                       placeholder: search.placeholder, isCode: true,
                                       onClose: { isEditing = false },
                                       onSubmit: {
                                           if let url, let onOpenURL {
                                               onOpenURL(url)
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
    }

    private var trimmedQuery: String {
        search.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isQueryEmpty: Bool { trimmedQuery.isEmpty }
    private var url: URL? { onOpenURL == nil ? nil : AddressParser.url(from: search.query) }

    @ViewBuilder
    private var content: some View {
        if isQueryEmpty {
            // Nothing typed yet.
            RecentQueriesList(queries: recentQueries(), onChoose: { text?.wrappedValue = $0 }) {}
                .scrollDismissesKeyboard(.never)
        } else {
            VStack(spacing: 0) {
                if let url, let onOpenURL {
                    AddressRow(url: url) { onOpenURL(url) }
                }
                SearchResultsContent(search: search, showsNoResults: url == nil) { symbols, query in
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
            StackCaption(symbolImage: search.symbolName, title: search.query,
                         actions: stackActions,
                         viewItems: onInfo.map { [[FanItem.info($0)]] } ?? [],
                         isMenuOpen: isMenuOpen,
                         onEditSearch: editAction) {
                if !search.results.isEmpty {
                    Text(verbatim: "· \(shownCount(search.results))\(search.isPending ? "+" : "")")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Content docked on top of the keyboard, or at the bottom. The rest lets touches through.
struct KeyboardDocked<Content: View>: UIViewControllerRepresentable {
    /// How far it's above the bottom without the keyboard.
    let lift: CGFloat
    @ViewBuilder let content: () -> Content

    func makeUIViewController(context: Context) -> KeyboardDockController<Content> {
        KeyboardDockController(rootView: content(), lift: lift)
    }

    func updateUIViewController(_ controller: KeyboardDockController<Content>, context: Context) {
        controller.host.rootView = content()
    }
}

final class KeyboardDockController<Content: View>: UIViewController {
    let host: UIHostingController<Content>
    private let lift: CGFloat

    init(rootView: Content, lift: CGFloat) {
        self.lift = lift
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
        host.view.backgroundColor = .systemPink
        host.sizingOptions = [.intrinsicContentSize]
        host.safeAreaRegions = []  // the guide places it; no keyboard room inside too
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        let atRest = host.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -lift)
        atRest.priority = .defaultHigh
        NSLayoutConstraint.activate([
            atRest,
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    /// A swipe that closes the keyboard takes hold at the content, not only at the keyboard.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.keyboardLayoutGuide.keyboardDismissPadding = host.view.frame.height
    }

    /// Touches outside the docked content go to what's under it.
    private final class PassThroughView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? nil : hit
        }
    }
}

/// On an empty search's page.
struct RecentQueriesList<More: View>: View {
    let queries: [String]
    let onChoose: (String) -> Void
    /// Under them.
    @ViewBuilder let more: () -> More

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
            more()
        }
        .listStyle(.insetGrouped)
    }
}

/// On top of a search's results: tap it (or press Return) to open it.
private struct AddressRow: View {
    let url: URL
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: "link")
                    .foregroundStyle(.tint)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open Link")
                        .foregroundStyle(.primary)
                    Text(verbatim: url.absoluteString)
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
        .accessibilityHint("Opens the repository, or its file")
    }
}

/// Hides and shows the capsule as a results list scrolls. The list asks whether it's hidden, so it
/// knows to show it again.
struct ResultsBar {
    let isHidden: () -> Bool
    let setHidden: (Bool) -> Void
}

/// A search's results so far: a spinner until the first, and No Results if there are none. Observes the
/// search itself, so only this redraws as they come.
struct SearchResultsContent<Search: ResultsPageSearch, Results: View>: View {
    let search: Search
    /// `false` when a row above says what was found.
    let showsNoResults: Bool
    @ViewBuilder let list: (_ symbols: [CodeSymbol], _ query: String) -> Results

    var body: some View {
        if search.results.isEmpty && search.isPending {
            placeholder { ProgressView() }
        } else if search.results.isEmpty {
            placeholder {
                if let message = search.emptyMessage {
                    ContentUnavailableView {
                        Label(message.title, systemImage: search.symbolName)
                    } description: {
                        Text(message.detail)
                    } actions: {
                        if let download = message.download {
                            Button("Download", systemImage: "arrow.down.circle", action: download)
                        }
                    }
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
    let projectID: String
    /// The stack's, growing up: down to the one on screen, then those gone back from.
    var pages: [FanItem] = []
    /// The bar's menu brings it back.
    var setAside: (() -> Void)? = nil
    /// Every page closes at once.
    var close: (() -> Void)? = nil
    /// The search button's menu: each starts a new one, on top.
    let searchKinds: [FanItem]
    /// Sets the stack aside, and goes to the symbol in Code.
    var showInCodeLevel: ((CodeSymbol) -> Void)? = nil
    /// The stacks set aside: choosing one sets the open one aside.
    let stacks: [FanItem]
}

/// The bar at the bottom of every screen: what can be done with this view on the left, search on the
/// right, and between them the page's name, for getting around. Each is a menu (`HoldFan`).
struct StackCaption<Detail: View>: View {
    let symbolImage: String
    let title: String
    let actions: StackActions
    /// The view's own actions. Without any, the left button isn't there.
    var viewItems: [[FanItem]] = []
    var viewImage = "ellipsis"
    var isFiltered = false
    /// The project's other screens.
    var levels: [FanItem] = []
    @Binding var isMenuOpen: Bool
    /// A search's page: in the search button's menu too.
    var onEditSearch: (() -> Void)? = nil
    /// After the title.
    @ViewBuilder let detail: () -> Detail

    static var height: CGFloat { 36 }
    /// The same on both sides, so the name is in the middle.
    private static var sideWidth: CGFloat { 60 }

    private enum Menu { case left, page, search }
    /// The one `isMenuOpen` is about.
    @State private var openMenu = Menu.page

    /// Nearest the capsule first.
    private var menu: [FanItem] {
        var items: [FanItem] = []
        if let setAside = actions.setAside {
            items.append(FanItem(id: "aside", title: String(localized: "Set Aside"),
                                 symbolImage: "square.stack.3d.down.right", isFlicked: true, action: setAside))
        }
        items += levels
        let review = ReviewDraft.of(actions.projectID)
        if review.review.hasDraft {
            items.append(FanItem(id: "review", title: String(localized: "Review"), symbolImage: "text.bubble",
                                 action: { review.open() }))
        }
        if let close = actions.close {
            items.append(FanItem(id: "close", title: String(localized: "Close Stack"), symbolImage: "xmark",
                                 isDestructive: true, action: close))
        }
        return items
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if !viewItems.isEmpty {
                    HoldFan(sections: viewItems, edge: .leading, isOpen: isOpen(.left)) {
                        sideLabel {
                            // Not the symbol's own circle: the timeline's has none.
                            Image(systemName: viewImage)
                                .imageScale(isFiltered ? .small : .medium)
                                .foregroundStyle(isFiltered ? AnyShapeStyle(.background) : AnyShapeStyle(.tint))
                                .frame(width: 24, height: 24)
                                .background(.tint.opacity(isFiltered ? 1 : 0), in: Circle())
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("This View")
                        .accessibilityAddTraits(.isButton)
                    }
                }
            }
            .opacity(isMenuOpen && openMenu != .left ? 0 : 1)
            .frame(width: Self.sideWidth, alignment: .leading)
            HoldFan(sections: [menu, actions.pages, actions.stacks], isOpen: isOpen(.page)) {
                capsule
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(Text("Opens its menu"))
            }
            .opacity(isMenuOpen && openMenu != .page ? 0 : 1)
            .frame(maxWidth: .infinity)
            let edit = onEditSearch.map {
                FanItem(id: "edit", title: String(localized: "Edit Search"), symbolImage: "pencil", action: $0)
            }
            HoldFan(sections: [edit.map { [$0] } ?? [], actions.searchKinds], edge: .trailing, isOpen: isOpen(.search)) {
                sideLabel { Image(systemName: "magnifyingglass") }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Search")
                    .accessibilityAddTraits(.isButton)
            }
            .opacity(isMenuOpen && openMenu != .search ? 0 : 1)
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

extension View {
    @ViewBuilder
    func barGlass() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.bar, in: Capsule())
        }
    }
}
