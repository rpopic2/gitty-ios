import SwiftUI
import UIKit

/// The open file's project at the Code level: every symbol's code, with the capsule at the bottom
/// (tap it to search). Cards and results pages stack over it. The project's filter, Git and review
/// are in the sidebar (`ProjectSection`).
struct CodeScreen: View {
    @State private var model: CodeDocumentModel
    /// For the pager's zoom transition, which closes it with a pinch or a swipe down. No view in
    /// the list is marked as its source (that tracking cost scrolling), so it zooms from the
    /// middle of the screen.
    @Namespace private var pagerNamespace
    /// Tapping the bar edits the address; the editor covers the screen while it's open.
    @Binding var isEditingAddress: Bool
    /// A shared link that couldn't be opened: the editor starts with it and says why.
    let rejectedAddress: String?
    let onOpen: @MainActor (URL) -> Void
    let onPasteAndGo: @MainActor () -> Void
    /// A file that couldn't be read, closed (see `BrowserView.closeFile`).
    let onCloseFile: @MainActor () -> Void
    /// The project chosen in the sidebar ("" for none).
    let projectID: String
    /// Just opened: the list starts at the file's own entry, not where it was left.
    let opensAtFile: Bool

    /// The cards and search results pushed over the Code level (`CardRoute`).
    @Binding var cardPath: [CardRoute]
    /// `cardPath`, and after it the pages gone back from, to go forward to again in the stack's
    /// sheet: until another page opens in their place, as a browser's history (read `stackPages`).
    @State private var keptPages: [CardRoute] = []
    /// The cards in `cardPath`. Ones no longer in it are dropped when the next card opens (not
    /// when they close: they're still on screen while they zoom away).
    @State private var stackedCards: [UUID: StackedCard] = [:]
    /// The occurrences pages in `cardPath`.
    @State private var stackedOccurrences: [UUID: OccurrenceSearch] = [:]
    /// The identifier highlighted on pages: Occurrences highlights what it looks for.
    @Environment(HighlightState.self) private var highlights: HighlightState?
    /// The search results pages in `cardPath`, each with its own search (like Occurrences').
    @State private var stackedSearches: [UUID: StackSearch] = [:]
    /// The symbol on screen in each card.
    @State private var cardPlaces = CardPlaces()
    /// The stack's pages, in a sheet (tap a page's stack icon).
    @State private var isShowingStack = false
    /// The page to go back to once that sheet has gone (tapped in it).
    @State private var stackJump: StackJump?

    private struct StackJump {
        let page: CardRoute
        /// A result tapped under the page's chevron: its card opens on the page.
        let result: CodeSymbol?
    }

    /// A diff page's Show Info: the diff's commit (or comparison), totals and files.
    @State private var diffInfo: DiffInfoItem?

    private struct DiffInfoItem: Identifiable {
        let search: StackSearch
        var downloadsAtOnce = false
        var id: UUID { search.id }
    }

    /// Brings a symbol into view in the Code list (the open file's entry, chosen in Project).
    @State private var listScrollRequest: SymbolScrollRequest?
    /// The History pages in `cardPath` (each keeps its list, so going back finds it as it was).
    @State private var stackedHistories: [UUID: HistoryModel] = [:]
    /// The stacks set aside while the app runs, as they were (`SetAsideStore` keeps what makes
    /// them again, for after a relaunch).
    @State private var liveStacks: [UUID: LiveStack] = [:]
    /// The stacks set aside are fanned out over the bar (the screen blurs behind them).
    @State private var areStacksFanned = false
    /// A stack to open again once the symbols are ready (chosen before they were).
    @State private var pendingReopen: SetAsideStack?

    /// A stack set aside: its pages and what they show, as they were.
    private struct LiveStack {
        var path: [CardRoute] = []
        var cards: [UUID: StackedCard] = [:]
        var searches: [UUID: StackSearch] = [:]
        var occurrences: [UUID: OccurrenceSearch] = [:]
        var histories: [UUID: HistoryModel] = [:]
    }
    /// The list hasn't started yet: when `opensAtFile`, it starts at the file's own entry.
    @State private var startsAtFile: Bool
    /// The review that Comment adds to.
    @Environment(ReviewDraft.self) private var review
    @AppStorage("reviewFormat") private var reviewFormat: ReviewFormat = .compact
    /// The code font: when it changes, the pages' text is styled again.
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    init(url: URL, projectID: String, opensAtFile: Bool = false,
         cardPath: Binding<[CardRoute]>, isEditingAddress: Binding<Bool>, rejectedAddress: String? = nil,
         onOpen: @escaping @MainActor (URL) -> Void, onPasteAndGo: @escaping @MainActor () -> Void,
         onCloseFile: @escaping @MainActor () -> Void = {},
         store: DocumentStore = .shared) {
        _model = State(initialValue: CodeDocumentModel(url: url, store: store))
        _cardPath = cardPath
        self.projectID = projectID
        self.opensAtFile = opensAtFile
        _startsAtFile = State(initialValue: opensAtFile)
        _isEditingAddress = isEditingAddress
        self.rejectedAddress = rejectedAddress
        self.onOpen = onOpen
        self.onPasteAndGo = onPasteAndGo
        self.onCloseFile = onCloseFile
    }

    // In parts: as one chain of modifiers it was too much for the compiler to type-check.
    var body: some View {
        dialogs(on: events(on: screen))
    }

    /// The code and the bar.
    private var screen: some View {
        ZStack(alignment: .bottom) {
            // Behind the code as it slides aside with the bar.
            Color(uiColor: RawTextStyle.backgroundColor)
                .ignoresSafeArea()
            content
            // The stacks set aside fanned out over the bar: the rest blurs, as under a menu. A tap
            // on it folds them.
            if areStacksFanned {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { areStacksFanned = false }
                    .transition(.opacity)
            }
            // Only the bar animates when it collapses or expands: the list keeps
            // scrolling undisturbed.
            bottom
                .animation(.smooth(duration: 0.3), value: model.isBarCollapsed)
        }
        .animation(.smooth(duration: 0.25), value: areStacksFanned)
        .overlay(alignment: .top) { StatusBarBackdrop() }
        .toolbar(.hidden, for: .navigationBar)
    }

    /// What the screen follows: loading, the filter, diffs asked for, and the stack's pages.
    private func events<Content: View>(on screen: Content) -> some View {
        screen
        .onChange(of: cardPath) {
            // A search closed before anything was typed isn't one to go forward to.
            keptPages = stackPages.enumerated().filter { index, page in
                guard index >= cardPath.count, case .results(let id) = page else { return true }
                return stackedSearches[id]?.query.isEmpty == false
            }.map(\.element)
        }
        // Not cancelled when a page covers it right away (Diffs, as the app opens).
        .task { await Task { await model.load() }.value }
        // The filter changed in the sidebar (once editing it ended): index again…
        .onChange(of: CloneChanges.shared.filters[model.symbolsProjectID ?? ""]) {
            if model.symbolIndex.isReady { model.loadProjectSymbols() }
            // …and a diff's page shows the files it lets through now.
            for search in stackedSearches.values { search.refilter() }
        }
        .modifier(FollowsCloneChanges(model: model))
        // The levels list the whole project, so its files are indexed right away.
        .onChange(of: model.symbolIndex.isReady, initial: true) {
            guard model.symbolIndex.isReady else { return }
            model.loadProjectSymbols()
            // A stack reopened before the symbols were read.
            if let stack = pendingReopen {
                pendingReopen = nil
                reopen(stack)
            }
        }
        .onChange(of: codeTextStyle) { Task { await model.restyle() } }
        // Show Diff, in a commit's or a comparison's files (perhaps in a sheet over the sidebar).
        .onChange(of: diffRequests?.diffToShow?.id) {
            guard let shown = diffRequests?.diffToShow else { return }
            showDiff(shown)
            diffRequests?.didShowDiff()
        }
        // History, in the sidebar or a file's info.
        .onChange(of: diffRequests?.historyToShow?.id) {
            guard let shown = diffRequests?.historyToShow else { return }
            showHistory(shown.scope)
            diffRequests?.didShowHistory()
        }
        // Diffs, in the sidebar.
        .onChange(of: diffRequests?.diffsToShow) {
            guard let projectID = diffRequests?.diffsToShow else { return }
            showDiffs(of: projectID)
            diffRequests?.didShowDiffs()
        }
        .navigationDestination(for: CardRoute.self) { route in
            switch route {
            case .card(let id):
                if let card = stackedCards[id] { cardView(card, id: id, route: route) }
            case .results(let id):
                if let search = stackedSearches[id] { resultsView(search, route: route) }
            case .occurrences(let id):
                if let search = stackedOccurrences[id] { occurrencesView(search, route: route) }
            case .history(let id):
                if let history = stackedHistories[id] { historyView(history, route: route) }
            case .diffs(let projectID):
                diffsView(projectID: projectID, route: route)
            }
        }
    }

    /// The sheets, the confirmation and the alerts over it.
    private func dialogs<Content: View>(on screen: Content) -> some View {
        screen
        .sheet(isPresented: $isShowingStack, onDismiss: {
            if let jump = stackJump {
                stackJump = nil
                follow(jump)
            }
        }) {
            stackSheet
        }
        .sheet(item: $diffInfo) { item in
            DiffInfoView(search: item.search, downloadsAtOnce: item.downloadsAtOnce, onOpenFile: { file in
                diffInfo = nil
                openStackedCard(at: file, anchor: nil, from: item.search)
            })
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert("Couldn’t Refresh", isPresented: refreshAlertIsPresented, presenting: model.refreshError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    /// Pulled in the sidebar: the open file and the project's files as the clone has them now.
    private struct FollowsCloneChanges: ViewModifier {
        let model: CodeDocumentModel

        func body(content: Content) -> some View {
            let projectID = model.symbolsProjectID ?? ""
            content
                .onChange(of: CloneChanges.shared.pulls[projectID]) { Task { await model.clonePulled() } }
                // Another branch checked out in a local folder: the same addresses, new files.
                // (A GitHub project's open file moves to the new branch's address instead.)
                .onChange(of: CloneChanges.shared.switches[projectID]) { _, change in
                    if let change, change.oldPrefix == change.newPrefix { Task { await model.clonePulled() } }
                }
        }
    }

    private var content: some View {
        document
        // The source for pages opened at the lines tapped (see `screenSourceID`).
        .matchedTransitionSource(id: Self.screenSourceID, in: pagerNamespace)
    }

    /// The open file's symbol levels: loading, loaded, or the reason it couldn't load.
    @ViewBuilder
    private var document: some View {
        switch model.phase {
        case .loading:
            // A blank page while the progress line runs, as in Safari.
            Color(uiColor: RawTextStyle.backgroundColor)
                .ignoresSafeArea()
        case .loaded:
            symbols
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t Load File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await model.retry() } }
                    .buttonStyle(.borderedProminent)
                Button("Close File", action: onCloseFile)
            }
        }
    }

    @ViewBuilder
    private var symbols: some View {
        switch model.symbolIndex {
        case _ where !model.projectSymbolsLoaded && !opensAtFile:
            // The project's other files are being indexed, and the place to come back to may be
            // in one of them. (A file just opened starts at its own entry: it shows right away,
            // and the other files fill in after it.)
            placeholder { ProgressView() }
        case .indexing:
            placeholder { ProgressView() }
        case .ready(let symbols) where symbols.isEmpty:
            placeholder {
                ContentUnavailableView(
                    "No Symbols",
                    systemImage: "function",
                    description: Text("No definitions were found in this file or the project’s downloaded files.")
                )
            }
        case .ready:
            let file = model.url
            SymbolsView(
                symbols: model.listSymbols,
                query: "",
                isActive: true,
                ownText: ownText,
                scrollRequest: listScrollRequest,
                initialID: { savedListSymbolID() },
                onCenteredSymbolChange: { saveListPosition($0, for: file) },
                isBarCollapsed: { model.isBarCollapsed },
                barTapCount: model.barTapCount,
                openFile: model.url,
                collapseScope: model.collapseScope,
                rootFolderName: model.symbolsProjectTitle ?? model.fileName,
                onOpen: { openPager(at: $0, anchor: nil) },
                onOpenAt: { openPager(at: $0, anchor: $1) },
                onBarCollapsedChange: { model.setBarCollapsed($0) },
                isInProject: model.symbolsProjectID != nil,
                onShowHistory: { showHistory(.file($0)) },
                onDownloadFile: { model.download(file: $0) },
                downloadingFiles: model.downloadingFiles,
                folders: model.folderGroups,
                onNeedsSymbols: { model.needsSymbols(of: $0) },
                onOpenURL: { onOpen($0) },
                collapsed: .shared,
                onShowCommit: { showBlameCommit(projectID: $0, id: $1, focus: $2) },
                showsWholeFiles: true,
                textActions: codeTextActions(from: nil),
                // New lists (the project's symbols being read) wait until it stops.
                onScrollingChange: { model.setListScrolling($0) }
            )
            // The bar collapsing redraws this screen, not the list.
            .equatable()
            // A fresh list once the project's files are in, when the open file showed alone
            // before them (the list finds its symbol by name). Searches go on results pages: this
            // list is never filtered.
            .id(model.projectSymbolsLoaded)
        case .unsupportedLanguage:
            placeholder {
                ContentUnavailableView(
                    "No Symbols for This File Type",
                    systemImage: "doc.questionmark",
                    description: Text("Symbols are available for C, C#, Swift, Rust, Python, Zig, JavaScript, TypeScript, HTML, CSS and Protocol Buffers files for now.")
                )
            }
        }
    }

    /// The whole screen, as the zoom's source for a page opened at the lines tapped: zooming
    /// from a frame the size of the page looks like a quick fade.
    private static let screenSourceID = AnyHashable("codeScreen")

    private func openPager(at symbol: CodeSymbol, anchor: PageAnchor?) {
        let id = UUID()
        // Where its code was tapped, the page opens at those lines and fades in over them
        // (zooming from the whole screen) instead of zooming from the middle.
        stackedCards = [id: StackedCard(symbols: model.listSymbols,
                                        initialID: symbol.id, anchor: anchor,
                                        zoomSource: anchor == nil ? AnyHashable(symbol.id) : Self.screenSourceID,
                                        depth: 1)]
        closeSearches()
        cardPlaces.current = [:]
        cardPlaces.anchors = [:]
        cardPath = [.card(id)]
    }

    /// A card in the stack: the one opened from the list, or one opened from search results.
    private func cardView(_ card: StackedCard, id: UUID, route: CardRoute) -> some View {
        let places = cardPlaces
        return SymbolPager(
            symbols: card.symbols,
            initialID: card.initialID,
            initialAnchor: card.anchor,
            currentID: Binding(get: { places.current[id] }, set: { places.current[id] = $0 }),
            text: model.text(of:),
            // The list behind stays where it was, whatever you page to: following the card
            // (to land on the symbol you were reading) took you somewhere unexpected at times.
            onPage: { _ in },
            onWillClose: { _ in },
            openFile: model.url,
            onRefresh: { await model.refresh(file: $0) },
            symbolSearchTerm: { symbolSearchTerm(forSelection: $0) },
            onSearchSymbols: { searchInStack(for: $0, from: route) },
            onFindOccurrences: { findOccurrences(of: $0, from: route) },
            onOpenWholeFile: { openWholeFile(from: $0) },
            pageAnchors: card.pageAnchors,
            onLeave: { places.anchors[id, default: [:]][$0] = $1 },
            // The page shows the symbol's own text, which starts where the symbol does.
            onComment: { symbol, range in
                // A diff page's text is the diff: the comment is on its lines.
                if symbol.diff != nil {
                    comment(onDiff: model.diffSelection(for: symbol, range: range))
                    return
                }
                comment(on: NSRange(location: symbol.range.location + range.location, length: range.length),
                        inFile: symbol.fileURL)
            },
            firstLine: { model.firstLine(of: $0) },
            stackDepth: stackNumber(of: route),
            stackActions: stackActions
        )
        // A results page stacked on it zooms out of it.
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: card.zoomSource, in: pagerNamespace))
    }

    /// A results page, stacked over the card it was searched from: the latest search's results,
    /// or an older page coming back (it searches again).
    /// A search's results page: like Occurrences', each one keeps its own search and results,
    /// so coming back to it is instant.
    private func resultsView(_ search: StackSearch, route: CardRoute) -> some View {
        let openFile = model.url
        let scope = model.collapseScope
        return StackResultsView(search: search, stackDepth: stackNumber(of: route),
                                stackActions: stackActions,
                                exactMatch: { await exactMatch($0) },
                                onOpenMatch: { match in
                                    noteSearched(search)
                                    open(match)
                                },
                                onInfo: search.diff == nil ? nil : { diffInfo = DiffInfoItem(search: search) },
                                recentQueries: {
                                    search.diff == nil ? RecentNamesStore.searches.names(for: recentSearchesKey) : []
                                },
                                onSearched: {
                                    noteSearched(search)
                                    lookUpBranch(search.query)
                                },
                                shownCount: { results in
                                    results.filter { !search.collapsed.isHidden($0, openFile: openFile, scope: scope) }.count
                                }) { symbols, query, bar in
            resultsList(search, symbols: symbols, query: query, bar: bar)
        }
        // Its cards zoom out of it; it zooms out of (and back into) its card.
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: search.source, in: pagerNamespace))
    }

    /// Recent searches are kept by project (a lone file's by its path).
    private var recentSearchesKey: String { model.symbolsProjectID ?? model.url.path }

    /// A search's result opened, or Return pressed on it: its query is a recent search (a diff's
    /// name isn't).
    private func noteSearched(_ search: StackSearch) {
        let query = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard search.diff == nil, !query.isEmpty else { return }
        RecentNamesStore.searches.add(query, for: recentSearchesKey)
    }

    /// Return with nothing found: a branch made since the last fetch is asked of the remote (its
    /// branch list, nothing downloaded). Found, its diff with the checkout opens, offering to
    /// download it.
    private func lookUpBranch(_ query: String) {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let projectID = model.symbolsProjectID, !name.isEmpty,
              !name.contains(where: \.isWhitespace),
              CloneIndex.shared.record(forProject: projectID) != nil
        else { return }
        Task {
            guard let refs = try? await CloneStore.shared.refreshRefs(projectID: projectID),
                  refs.branches.contains(name)
            else { return }
            open(.branch(name))
        }
    }

    /// Every search page is gone (a new stack starts).
    private func closeSearches() {
        for search in stackedSearches.values where !isSetAside(.results(search.id)) { search.cancel() }
        stackedSearches = [:]
    }

    /// A page of a stack set aside: it goes on looking (its stack keeps it).
    private func isSetAside(_ route: CardRoute) -> Bool {
        liveStacks.values.contains { $0.path.contains(route) }
    }

    /// A search's results as code blocks, like the Code level's: tap one for its card.
    private func resultsList(_ search: StackSearch, symbols: [CodeSymbol], query: String,
                             bar: ResultsBar) -> some View {
        SymbolsView(
            symbols: symbols,
            query: query,
            isActive: true,
            ownText: ownText,
            scrollRequest: nil,
            onCenteredSymbolChange: { _ in },
            // Whether the capsule is hidden now: without it, the list thought it never was, so
            // scrolling up never brought it back.
            isBarCollapsed: bar.isHidden,
            barTapCount: 0,
            openFile: model.url,
            collapseScope: model.collapseScope,
            rootFolderName: model.symbolsProjectTitle ?? model.fileName,
            onOpen: { openStackedCard(at: $0, anchor: nil, from: search) },
            onOpenAt: { openStackedCard(at: $0, anchor: $1, from: search) },
            onBarCollapsedChange: bar.setHidden,
            isInProject: model.symbolsProjectID != nil,
            onShowHistory: { showHistory(.file($0)) },
            onDownloadFile: { model.download(file: $0) },
            downloadingFiles: model.downloadingFiles,
            // A diff's file title: its hunks (a search's: the file's symbols).
            onNeedsSymbols: { url in
                if search.diff != nil { search.loadHunks(of: url) } else { model.needsSymbols(of: url) }
            },
            onOpenURL: { onOpen($0) },
            collapsed: search.collapsed,
            onShowCommit: { showBlameCommit(projectID: $0, id: $1, focus: $2) },
            textActions: codeTextActions(from: .results(search.id)),
            onShowInCodeLevel: { showInCodeLevel($0) }
        )
        .equatable()
    }

    // MARK: The stack's sheet

    /// The open pages, then the ones gone back from (`keptPages`).
    private var stackPages: [CardRoute] {
        keptPages.starts(with: cardPath) ? keptPages : cardPath
    }

    /// The stack's pages for its sheet, the bottom one first: each card's symbol as it is now,
    /// each search, Occurrences or diff with what it found, each history.
    private var stackItems: [StackItem] {
        stackPages.compactMap { route in
            switch route {
            case .card(let id):
                guard let card = stackedCards[id] else { return nil }
                let current = cardPlaces.current[id] ?? card.initialID
                guard let symbol = card.symbols.first(where: { $0.id == current }) ?? card.symbols.first else { return nil }
                return StackItem(id: route, title: symbol.name, symbolImage: symbol.kind.systemImage,
                                 detail: symbol.kind == .file ? nil : (symbol.fileURL ?? model.url).displayFileName,
                                 symbol: symbol)
            case .results(let id):
                guard let search = stackedSearches[id] else { return nil }
                if search.diff != nil {
                    let files = search.results.filter { $0.kind == .file }
                    return StackItem(id: route, title: search.query, symbolImage: search.symbolName,
                                     detail: String(localized: "Diff · \(files.count)"), results: files)
                }
                return StackItem(id: route, title: search.query.isEmpty ? String(localized: "New Search") : search.query,
                                 symbolImage: search.symbolName,
                                 detail: String(localized: "Search · \(search.results.count)"), results: search.results)
            case .occurrences(let id):
                guard let search = stackedOccurrences[id] else { return nil }
                // Each line names its file: no rows for the files themselves.
                return StackItem(id: route, title: search.query, symbolImage: search.symbolName,
                                 detail: String(localized: "Occurrences · \(search.count)"),
                                 results: search.results.filter { $0.kind != .file })
            case .history(let id):
                guard let history = stackedHistories[id] else { return nil }
                return StackItem(id: route, title: history.title, symbolImage: HistoryPage.symbolName,
                                 detail: String(localized: "History"))
            case .diffs:
                return StackItem(id: route, title: DiffsPage.title, symbolImage: DiffsPage.symbolName,
                                 detail: String(localized: "Branches"))
            }
        }
    }

    /// A page's number in the stack: the cards up to it (searches and Occurrences pages don't
    /// count). A results page's is the cards under it.
    private func stackNumber(of route: CardRoute) -> Int {
        let index = cardPath.firstIndex(of: route) ?? cardPath.count - 1
        return cardPath.prefix(index + 1).filter { if case .card = $0 { true } else { false } }.count
    }

    /// A page's capsule's stack actions: the stack's sheet, Set Aside, Close Stack, search.
    private var stackActions: StackActions {
        StackActions(
            show: { isShowingStack = true },
            setAside: { setAsideStack() },
            // Every page closes, back to the Code level (nothing kept).
            close: {
                keptPages = []
                cardPath = []
            },
            search: { searchInStack(for: "", from: cardPath.last, startsEditing: true) },
            showInCodeLevel: { showInCodeLevel($0) },
            hasOtherPages: stackPages.count > 1
        )
    }

    /// A symbol's hold menu (`SymbolsView.textActions`): its Search and Occurrences pages go on
    /// top of the page it's on (`nil`: the Code level, the first page).
    private func codeTextActions(from page: CardRoute?) -> CodeTextActions {
        CodeTextActions(onSearch: { searchInStack(for: $0, from: page) },
                        onFindOccurrences: { findOccurrences(of: $0, from: page) },
                        onComment: { range, file, text in comment(on: range, inFile: file, text: text) },
                        onCommentOnFile: { comment(onPathOf: $0, folder: nil) },
                        onCommentOnFolder: { path in
                            // Folders are named from where the project's files start.
                            if let scope = URL(string: model.collapseScope) { comment(onPathOf: scope, folder: path) }
                        },
                        onCommentOnDiff: { comment(onDiff: model.diffSelection(forHunk: $0)) })
    }

    private var stackSheet: some View {
        StackSheet(items: stackItems, openCount: cardPath.count, openFile: model.url) { page, result in
            stackJump = StackJump(page: page, result: result)
            isShowingStack = false
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Chosen in the stack's sheet: back (or forward) to the page, then the result's card on top of it.
    private func follow(_ jump: StackJump) {
        let isOnTop = cardPath.last == jump.page
        go(to: jump.page)
        guard let result = jump.result else { return }
        Task {
            // Once it's there: a card pushed as the others close wouldn't zoom out of it.
            if !isOnTop { try? await Task.sleep(for: .milliseconds(450)) }
            guard cardPath.last == jump.page else { return }
            switch jump.page {
            case .results(let id):
                if let search = stackedSearches[id] { openStackedCard(at: result, anchor: nil, from: search) }
            case .occurrences(let id):
                if let search = stackedOccurrences[id] {
                    openOccurrence(result, anchor: nil, in: search, route: jump.page)
                }
            case .card, .history, .diffs:
                break  // no results
            }
        }
    }

    /// What's typed (pasted, like a pull request's branch or a commit from a log) is exactly:
    /// a cloned project's branch (any the remote has, downloaded or not), or a commit's hash (or
    /// the start of one) that the clone has, or GitHub for a Web project.
    private func exactMatch(_ text: String) async -> ExactMatch? {
        // An address: Return opens it, as the bar's editor does (a repository or one of its files).
        if ["https://", "http://"].contains(where: { text.lowercased().hasPrefix($0) }) {
            if case .url(let url) = AddressParser.parse(text) { return .url(url) }
            return nil
        }
        guard let projectID = model.symbolsProjectID else { return nil }
        if CloneIndex.shared.record(forProject: projectID)?.remoteRefs?.branches.contains(text) == true {
            return .branch(text)
        }
        guard let hash = GitSide.commitHash(in: text),
              let commit = try? await CloneStore.shared.commit(projectID: projectID, id: hash)
        else { return nil }
        return .commit(commit)
    }

    /// A results page's branch or commit row, or Return on it: the checkout compared with the
    /// branch, or the commit's diff.
    private func open(_ match: ExactMatch) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if case .url(let url) = match { return onOpen(url) }
        guard let projectID = model.symbolsProjectID else { return }
        switch match {
        case .branch(let name): showComparison(GitComparison(base: .checkedOut, head: .branch(name)))
        case .commit(let commit): showCommit(commit)
        case .url: break
        }
    }

    /// A commit tapped in the blame: looked up in the clone, then its diff, the blamed file's
    /// card on top at the line.
    private func showBlameCommit(projectID: String, id: String, focus: BlameFocus?) {
        Task {
            guard let commit = try? await CloneStore.shared.commit(projectID: projectID, id: id) else { return }
            showCommit(commit, path: focus?.path, line: focus?.line)
        }
    }

    /// A commit's diff, as a page of the stack (a file's card on top, at a line, if given).
    private func showCommit(_ commit: GitCommit, path: String? = nil, line: Int? = nil) {
        let source = DiffSpec.Source.commit(commit.id)
        showDiff(DiffRequests.DiffToShow(name: DiffSpec.name(for: source, commitSummary: commit.summary),
                                        diff: DiffSpec(source: source), path: path, line: line))
    }

    /// To a page of the stack: back, everything above it closing, or forward, to one gone back
    /// from, with the pages before it.
    private func go(to page: CardRoute) {
        let pages = stackPages
        guard page != cardPath.last, let index = pages.firstIndex(of: page) else { return }
        for case .card(let id) in pages.prefix(through: index).dropFirst(cardPath.count) {
            stackedCards[id] = leftCard(id)
        }
        cardPath = Array(pages.prefix(through: index))
    }

    /// A card as it was left: on the symbol it was on, and each page where it was (or where it
    /// was tapped).
    private func leftCard(_ id: UUID) -> StackedCard? {
        guard let card = stackedCards[id] else { return nil }
        let current = cardPlaces.current[id] ?? card.initialID
        let left = cardPlaces.anchors[id] ?? [:]
        return StackedCard(symbols: card.symbols, initialID: current,
                           anchor: left[current] ?? (current == card.initialID ? card.anchor : nil),
                           zoomSource: card.zoomSource, depth: card.depth,
                           pageAnchors: card.pageAnchors.merging(left) { $1 })
    }

    /// A diff (a commit, a comparison, Changes): a page of the stack, on top of what's stacked
    /// (from the Code level, the first), its hunks folded by file. Searches and cards go on top
    /// of it, as on any page. With a file: its card on top, once the diff's files are listed.
    private func showDiff(_ shown: DiffRequests.DiffToShow) {
        // The sheet it was chosen in (a diff's info) closes.
        diffInfo = nil
        pruneStack()
        let source = cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID
        let search = StackSearch(query: shown.name, source: source, diff: shown.diff, model: model)
        stackedSearches[search.id] = search
        cardPath.append(.results(search.id))
        let projectID = search.projectID ?? projectID
        switch shown.diff.source {
        case .commit(let id):
            UnseenCommits.shared.markSeen(id, in: projectID)
        case .comparison(base: _, head: .branch(let name), mode: _):
            // Wherever it was opened from: read, in Diffs too.
            ProjectBranches.of(projectID).markRead([name])
        case .comparison:
            break
        }
        if let path = shown.path {
            Task { await openDiffCard(path: path, line: shown.line, in: search) }
        }
        Task {
            // Once the page has come in: a sheet presented while it's pushed didn't show.
            try? await Task.sleep(for: .milliseconds(450))
            if !shown.showsInfo { await search.diffLoaded() }
            // Something to download first: its info has the button.
            let needsDownload = switch search.diffFailure as? CloneError {
            case .notFetched?, .historyTooShort?: true
            default: false
            }
            if shown.showsInfo || needsDownload {
                if cardPath.last == .results(search.id) {
                    diffInfo = DiffInfoItem(search: search, downloadsAtOnce: !shown.showsInfo && !DownloadPrompt.asks)
                }
            }
        }
    }

    /// A comparison's diff, its info up (to change the sides there).
    private func showComparison(_ comparison: GitComparison) {
        let source = DiffSpec.Source.comparison(base: comparison.base, head: comparison.head, mode: comparison.mode)
        showDiff(DiffRequests.DiffToShow(name: DiffSpec.name(for: source), diff: DiffSpec(source: source),
                                        showsInfo: true))
    }

    /// The branch's or a file's commits: a page of the stack, on top of what's stacked (from the
    /// Code level, the first). A commit tapped there opens on top of it.
    private func showHistory(_ scope: HistoryScope) {
        pruneStack()
        let history = HistoryModel(scope: scope, source: cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID)
        stackedHistories[history.id] = history
        cardPath.append(.history(history.id))
    }

    /// The project's other branches: a page of the stack (one at most). A diff tapped there opens
    /// on top of it.
    private func showDiffs(of projectID: String) {
        let route = CardRoute.diffs(projectID: projectID)
        guard !cardPath.contains(route) else { return go(to: route) }
        // No `pruneStack`: gone back from, it's the same page again, with those after it.
        cardPath.append(route)
    }

    private func diffsView(projectID: String, route: CardRoute) -> some View {
        DiffsPage(branches: ProjectBranches.of(projectID), stackDepth: stackNumber(of: route),
                  stackActions: stackActions)
            .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
            .navigationTransition(.zoom(sourceID: Self.screenSourceID, in: pagerNamespace))
    }

    private func historyView(_ history: HistoryModel, route: CardRoute) -> some View {
        HistoryPage(model: history, stackDepth: stackNumber(of: route), stackActions: stackActions)
            // The diffs opened from it zoom out of it; it zooms out of (and back into) its card.
            .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
            .navigationTransition(.zoom(sourceID: history.source, in: pagerNamespace))
    }

    /// A file's whole diff, on top of its diff's page (`showDiff`), at a line of its newer version.
    private func openDiffCard(path: String, line: Int?, in search: StackSearch) async {
        await search.diffLoaded()
        // Left meanwhile, or the file isn't shown (the project's filter leaves it out).
        guard cardPath.last == .results(search.id) else { return }
        let files = search.results.filter { $0.kind == .file && $0.diff != nil }
        guard let entry = files.first(where: { $0.diff?.path == path || $0.diff?.oldPath == path }) else { return }
        var place = 0
        if let line, let file = entry.fileURL, let part = entry.diff {
            await search.hunksLoaded(of: file)
            place = search.wholeDiffLine(ofNewLine: line, path: part.path)
        }
        guard cardPath.last == .results(search.id) else { return }
        let id = UUID()
        stackedCards[id] = StackedCard(symbols: files, initialID: entry.id,
                                       anchor: PageAnchor(line: place, screenY: 160),
                                       zoomSource: AnyHashable(CardRoute.results(search.id)),
                                       depth: cardPath.count + 1)
        cardPath.append(.card(id))
    }

    /// Open Whole File (a symbol's details): its file's card on top of the stack (the first, from
    /// the Code level), opened at the symbol.
    private func openWholeFile(from symbol: CodeSymbol) {
        let file = symbol.fileURL ?? model.url
        guard let entry = indexedSymbols.first(where: { $0.kind == .file && ($0.fileURL ?? model.url) == file })
        else { return }
        pruneStack()
        let id = UUID()
        stackedCards[id] = StackedCard(symbols: [entry], initialID: entry.id,
                                       anchor: PageAnchor(line: max(0, symbol.line - 1), screenY: 160),
                                       zoomSource: cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID,
                                       depth: cardPath.count + 1)
        cardPath.append(.card(id))
    }

    /// Search on a card: its results go on top of it. Older results pages stay where they are,
    /// keeping only their query.
    /// - Parameter card: `nil`: from the Code level (a symbol's hold menu), the first page.
    /// - Parameter startsEditing: its field focused (a tap on a capsule: a new search, empty).
    private func searchInStack(for query: String, from card: CardRoute?, startsEditing: Bool = false) {
        pruneStack()
        let source = card.map { AnyHashable($0) } ?? Self.screenSourceID
        let search = StackSearch(query: query, source: source, startsEditing: startsEditing, model: model)
        stackedSearches[search.id] = search
        cardPath.append(.results(search.id))
    }

    /// Another page is about to open: the ones gone back from are gone for good. (Not as they close:
    /// they're still on screen while they zoom away.)
    private func pruneStack() {
        keptPages = cardPath
        stackedCards = stackedCards.filter { cardPath.contains(.card($0.key)) }
        for (id, search) in stackedSearches where !cardPath.contains(.results(id)) {
            if !isSetAside(.results(id)) { search.cancel() }
            stackedSearches[id] = nil
        }
        for (id, search) in stackedOccurrences where !cardPath.contains(.occurrences(id)) {
            if !isSetAside(.occurrences(id)) { search.cancel() }
            stackedOccurrences[id] = nil
        }
        for id in stackedHistories.keys where !cardPath.contains(.history(id)) {
            stackedHistories[id] = nil
        }
    }

    // MARK: Stacks set aside

    /// Where the stacks set aside belong: the project (outside projects, the open file).
    private var setAsidePlace: String {
        "project:" + (model.symbolsProjectID ?? model.url.absoluteString)
    }

    /// Sets the open stack aside: it closes (back to the Code level), and the chip over the bar
    /// brings it back, each card on the symbol it was on.
    private func setAsideStack() {
        guard keepStack() != nil else { return }
        keptPages = []
        cardPath = []
        // The chip shows with the bar: brought back if it was scrolled away, so you see where
        // the stack went.
        model.setBarCollapsed(false)
    }

    /// Show in Code Level (a result's hold menu, a card's caption): the stack set aside, and the
    /// Code level scrolled to the symbol, with its folder, file and code unfolded (nothing else).
    private func showInCodeLevel(_ symbol: CodeSymbol) {
        let entry = codeLevelEntry(for: symbol)
        setAsideStack()
        guard let entry else { return }
        let openFile = model.url, scope = model.collapseScope
        CollapsedCodeStore.shared.reveal(entry, openFile: openFile, scope: scope)
        // In the same update: the list makes its new rows, then scrolls (`SymbolsView`).
        listScrollRequest = SymbolScrollRequest(entry.id)
    }

    /// The Code level's entry for a page's or result's symbol: the same one (by its id, or for
    /// an Occurrences page's, which has ids of its own, by its place in the file), else the
    /// innermost one around it (an occurrence's lines), else its file's title.
    private func codeLevelEntry(for symbol: CodeSymbol) -> CodeSymbol? {
        let list = model.listSymbols
        if let same = list.first(where: { $0.id == symbol.id && $0.fileURL == symbol.fileURL && $0.range == symbol.range }) {
            return same
        }
        let inFile = list.filter { $0.fileURL == symbol.fileURL }
        if let same = inFile.first(where: { $0.kind == symbol.kind && $0.range == symbol.range }) { return same }
        let around = inFile
            .filter { $0.kind != .file && NSLocationInRange(symbol.range.location, $0.range) }
            .min { $0.range.length < $1.range.length }
        return around ?? inFile.first { $0.kind == .file }
    }

    /// Keeps the open stack, as it is and as what makes it again, with this place's stacks.
    private func keepStack() -> SetAsideStack? {
        guard !cardPath.isEmpty else { return nil }
        var live = LiveStack(path: cardPath)
        var pages: [SetAsidePage] = []
        var top: (title: String, image: String)?
        for route in cardPath {
            switch route {
            case .card(let id):
                guard let card = leftCard(id) else { continue }
                live.cards[id] = card
                let symbol = card.symbols.first { $0.id == card.initialID }
                pages.append(SetAsidePage(kind: .card, item: symbol.map { CodeItem($0, openFile: model.url) },
                                          anchor: card.anchor))
                if let symbol { top = (symbol.name, symbol.kind.systemImage) }
            case .results(let id):
                guard let search = stackedSearches[id] else { continue }
                live.searches[id] = search
                pages.append(SetAsidePage(kind: .search, query: search.query, diff: search.diff))
                top = (search.query, search.symbolName)
            case .occurrences(let id):
                guard let search = stackedOccurrences[id] else { continue }
                live.occurrences[id] = search
                pages.append(SetAsidePage(kind: .occurrences, query: search.query))
                top = (search.query, search.symbolName)
            case .history(let id):
                guard let history = stackedHistories[id] else { continue }
                live.histories[id] = history
                var page = SetAsidePage(kind: .history)
                if case .file(let url) = history.scope { page.file = url }
                pages.append(page)
                top = (history.title, HistoryPage.symbolName)
            case .diffs:
                pages.append(SetAsidePage(kind: .diffs))
                top = (DiffsPage.title, DiffsPage.symbolName)
            }
        }
        guard let top else { return nil }
        let stack = SetAsideStack(id: UUID(), pages: pages, title: top.title, symbolImage: top.image,
                                  cardCount: cardPath.filter { if case .card = $0 { true } else { false } }.count)
        liveStacks[stack.id] = live
        SetAsideStore.shared.add(stack, at: setAsidePlace)
        return stack
    }

    /// A stack set aside opens again, as it was (after a relaunch, made again from what was
    /// kept: each card on its symbol, the searches searching again).
    private func reopen(_ stack: SetAsideStack) {
        guard let live = liveStacks[stack.id] ?? remade(stack) else {
            // Its symbols aren't read yet: once they are. (Nothing left of it: gone.)
            if !model.symbolIndex.isReady { pendingReopen = stack } else { drop(stack) }
            return
        }
        // The pages of the stack open before (if any) are gone; this one's stay (still kept).
        pruneStack()
        liveStacks[stack.id] = nil
        SetAsideStore.shared.remove(stack.id, at: setAsidePlace)
        stackedCards.merge(live.cards) { $1 }
        stackedSearches.merge(live.searches) { $1 }
        for search in live.searches.values { search.refilter() }  // the filter may have changed since
        stackedOccurrences.merge(live.occurrences) { $1 }
        cardPlaces.current = [:]
        cardPlaces.anchors = [:]
        stackedHistories.merge(live.histories) { $1 }
        cardPath = live.path
    }

    /// A stack set aside, thrown away (its chip slid off to the left in the fan).
    private func drop(_ stack: SetAsideStack) {
        if let live = liveStacks.removeValue(forKey: stack.id) {
            for search in live.searches.values where !cardPath.contains(.results(search.id)) { search.cancel() }
            for search in live.occurrences.values where !cardPath.contains(.occurrences(search.id)) { search.cancel() }
        }
        SetAsideStore.shared.remove(stack.id, at: setAsidePlace)
    }

    /// A stack kept from before a relaunch, made again: a card for each symbol still there (it
    /// pages through the list, if the symbol's in it), each search and Occurrences searching
    /// again. `nil` until the symbols are read, or when none of it is left.
    private func remade(_ stack: SetAsideStack) -> LiveStack? {
        let all = indexedSymbols
        guard !all.isEmpty else { return nil }
        let list = model.listSymbols
        var live = LiveStack()
        var source: AnyHashable = Self.screenSourceID
        for page in stack.pages {
            let route: CardRoute
            switch page.kind {
            case .card:
                guard let item = page.item, let symbol = symbol(for: item, in: all) else { continue }
                let id = UUID()
                let symbols = list.contains { $0.id == symbol.id } ? list : [symbol]
                live.cards[id] = StackedCard(symbols: symbols, initialID: symbol.id, anchor: page.anchor,
                                             zoomSource: source, depth: live.path.count + 1)
                route = .card(id)
            case .search:
                guard let query = page.query else { continue }
                let search = StackSearch(query: query, source: source, diff: page.diff, model: model)
                live.searches[search.id] = search
                route = .results(search.id)
            case .occurrences:
                guard let query = page.query else { continue }
                let search = occurrenceSearch(for: OccurrenceTerm(text: query, identifier: nil), source: source)
                live.occurrences[search.id] = search
                route = .occurrences(search.id)
            case .history:
                let scope: HistoryScope
                if let file = page.file {
                    scope = .file(file)
                } else if let projectID = model.symbolsProjectID {
                    scope = .branch(projectID: projectID)
                } else {
                    continue
                }
                let history = HistoryModel(scope: scope, source: source)
                live.histories[history.id] = history
                route = .history(history.id)
            case .diffs:
                guard let projectID = model.symbolsProjectID else { continue }
                route = .diffs(projectID: projectID)
            }
            live.path.append(route)
            source = AnyHashable(route)
        }
        return live.path.isEmpty ? nil : live
    }

    /// The symbol a kept item is now (`LineEntries.symbol(for:in:openFile:text:)`).
    private func symbol(for item: CodeItem, in all: [CodeSymbol]) -> CodeSymbol? {
        var text: NSString?
        if case .lines(let lines) = item {
            text = model.fullText(of: lines.file == model.url ? nil : lines.file).map { $0.string as NSString }
        }
        return LineEntries.symbol(for: item, in: all, openFile: model.url, text: text)
    }

    // MARK: Occurrences

    /// Occurrences on a card: where the selection is used, as a whole word, in the project's
    /// downloaded files that pass its filter, on a page over the card. The pages highlight it.
    /// - Parameter card: `nil`: from the Code level (a symbol's hold menu), the first page.
    private func findOccurrences(of query: OccurrenceTerm, from card: CardRoute?) {
        pruneStack()
        let search = occurrenceSearch(for: query, source: card.map { AnyHashable($0) } ?? Self.screenSourceID)
        stackedOccurrences[search.id] = search
        // The pages highlight it: of its kind, with Same Kind; any identifier of the name otherwise.
        let term = query.text
        if let identifier = query.identifier {
            highlights?.current = identifier
        } else if term.unicodeScalars.allSatisfy({ $0.value > 127 || Occurrences.isWordCharacter(unichar($0.value)) }) {
            highlights?.current = IdentifierHighlight(name: term, kind: nil, language: nil)
        }
        cardPath.append(.occurrences(search.id))
    }

    /// Occurrences of `query` in the project's downloaded files (see `findOccurrences`).
    private func occurrenceSearch(for query: OccurrenceTerm, source: AnyHashable) -> OccurrenceSearch {
        var files: [OccurrenceFile] = []
        var skipped = 0
        let symbols = indexedSymbols
        var start = 0
        while start < symbols.count {
            var end = start + 1
            while end < symbols.count, symbols[end].kind != .file { end += 1 }
            let entry = symbols[start]
            let url = entry.fileURL ?? model.url
            if entry.kind == .file {
                if entry.isDownloaded {
                    files.append(OccurrenceFile(url: url, fileURL: entry.fileURL, entry: entry,
                                                symbols: Array(symbols[start..<end]), within: nil))
                } else {
                    skipped += 1
                }
            }
            start = end
        }
        return OccurrenceSearch(query: query, source: source, files: files, skippedFiles: skipped)
    }

    private func occurrencesView(_ search: OccurrenceSearch, route: CardRoute) -> some View {
        // The same page as a search's: the word in the capsule, edited there to look again.
        StackResultsView(search: search, stackDepth: stackNumber(of: route),
                         stackActions: stackActions,
                         shownCount: { _ in search.count }) { entries, query, bar in
            SymbolsView(
                symbols: entries,
                query: query,
                isActive: true,
                ownText: ownText,
                scrollRequest: nil,
                    onCenteredSymbolChange: { _ in },
                isBarCollapsed: bar.isHidden,
                barTapCount: 0,
                openFile: model.url,
                collapseScope: model.collapseScope,
                rootFolderName: model.symbolsProjectTitle ?? model.fileName,
                onOpen: { openOccurrence($0, anchor: nil, in: search, route: route) },
                onOpenAt: { openOccurrence($0, anchor: $1, in: search, route: route) },
                onBarCollapsedChange: bar.setHidden,
                isInProject: model.symbolsProjectID != nil,
                onShowHistory: { showHistory(.file($0)) },
                downloadingFiles: model.downloadingFiles,
                onNeedsSymbols: { model.needsSymbols(of: $0) },
                collapsed: search.collapsed,
                textActions: codeTextActions(from: route),
                onShowInCodeLevel: { showInCodeLevel($0) }
            )
            .equatable()
            .environment(\.codeMark, query)  // what it found, marked
        }
        // Its cards zoom out of it; it zooms out of (and back into) its card.
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: search.source, in: pagerNamespace))
    }

    /// An occurrence's card: the symbol it's in (or the lines around it), at its line, paging
    /// through the other occurrences, each at its own line. A file's title opens the file.
    private func openOccurrence(_ symbol: CodeSymbol, anchor: PageAnchor?, in search: OccurrenceSearch,
                                route: CardRoute) {
        pruneStack()
        let id = UUID()
        let depth = cardPath.count + 1
        // A diff's hunk: its file's whole diff, at the first line with it.
        if let diff = symbol.diff {
            let files = model.listSymbols.filter { $0.kind == .file && $0.diff != nil }
            guard let entry = files.first(where: { $0.diff?.path == diff.path }) else { return }
            let line = symbol.kind == .hunk ? diff.wholeDiffLine(of: search.diffLines[symbol.id] ?? diff.firstChange) : 0
            stackedCards[id] = StackedCard(symbols: files, initialID: entry.id,
                                           anchor: PageAnchor(line: line, screenY: 220),
                                           zoomSource: AnyHashable(route), depth: depth)
            cardPath.append(.card(id))
            return
        }
        guard let place = search.places[symbol.id] else {
            guard symbol.kind == .file else { return }
            stackedCards[id] = StackedCard(symbols: [symbol], initialID: symbol.id, anchor: nil,
                                           zoomSource: AnyHashable(route), depth: depth)
            cardPath.append(.card(id))
            return
        }
        // Tapped on its code: that line stays where it was on screen. Otherwise, a little way
        // down, like each of the other pages.
        let screenY: CGFloat = 220
        let first = anchor.map { PageAnchor(line: place.line + $0.line, screenY: $0.screenY) }
            ?? PageAnchor(line: place.line, screenY: screenY)
        let others = search.pageLines.mapValues { PageAnchor(line: $0, screenY: screenY) }
        stackedCards[id] = StackedCard(symbols: search.pages, initialID: place.page, anchor: first,
                                       zoomSource: AnyHashable(route), depth: depth, pageAnchors: others)
        cardPath.append(.card(id))
    }

    /// A result's card, on top of the results, paging through them. With a diff in the stack
    /// that changes its file: the file's whole diff, at the symbol.
    private func openStackedCard(at symbol: CodeSymbol, anchor: PageAnchor?, from search: StackSearch) {
        noteSearched(search)
        pruneStack()
        let id = UUID()
        // A diff's hunk (or file): its file's whole diff, at the hunk (at the line tapped,
        // where it was on screen), paging through the diff's other files.
        if let diff = symbol.diff {
            let files = search.results.filter { $0.kind == .file && $0.diff != nil }
            guard let entry = files.first(where: { $0.diff?.path == diff.path }) else { return }
            let line = symbol.kind == .hunk ? diff.wholeDiffLine(of: anchor?.line ?? diff.firstChange) : 0
            stackedCards[id] = StackedCard(symbols: files, initialID: entry.id,
                                           anchor: PageAnchor(line: line, screenY: anchor?.screenY ?? 160),
                                           zoomSource: AnyHashable(CardRoute.results(search.id)),
                                           depth: cardPath.count + 1)
            cardPath.append(.card(id))
            return
        }
        let diffs = cardPath.reversed().compactMap { route -> StackSearch? in
            if case .results(let id) = route, let page = stackedSearches[id], page.diff != nil { page } else { nil }
        }
        if let place = diffs.lazy.compactMap({ $0.wholeDiffPage(for: symbol, openFile: model.url) }).first {
            stackedCards[id] = StackedCard(symbols: [place.entry], initialID: place.entry.id,
                                           anchor: PageAnchor(line: place.line, screenY: anchor?.screenY ?? 160),
                                           zoomSource: AnyHashable(CardRoute.results(search.id)),
                                           depth: cardPath.count + 1)
            cardPath.append(.card(id))
            return
        }
        // `SomeFile.c:980`: a file's title opens it at the line.
        let anchor = symbol.kind == .file
            ? search.lineQuery.map { PageAnchor(line: $0.line - 1, screenY: 160) } ?? anchor
            : anchor
        stackedCards[id] = StackedCard(symbols: search.results, initialID: symbol.id, anchor: anchor,
                                       zoomSource: AnyHashable(CardRoute.results(search.id)),
                                       depth: cardPath.count + 1)
        cardPath.append(.card(id))
    }

    /// The open file's text, for its symbols' code at the Code level (the same object until
    /// it's refreshed).
    private var ownText: NSString? {
        guard case .loaded = model.phase else { return nil }
        return model.plainText
    }

    private var indexedSymbols: [CodeSymbol] {
        if case .ready(let symbols) = model.symbolIndex { symbols } else { [] }
    }

    /// Where the list starts: the file's own entry when it was just opened, otherwise where it
    /// was left last time this file was open.
    private func savedListSymbolID() -> Int? {
        if startsAtFile {
            // Until the project's files are in: the list starts again with them (see `.id`).
            if model.projectSymbolsLoaded { startsAtFile = false }
            return ownEntryID
        }
        return ReadingPositionStore.standard.symbolsPosition(for: model.url)?.symbolID(in: model.listSymbols)
    }

    /// Saves the card in the middle of the Symbols list, like File saves its place. It changes
    /// only when another card reaches the middle (a few times a second at most), and the save is
    /// a few bytes. (Searches go on results pages, so this list is always the whole one.)
    private func saveListPosition(_ symbol: CodeSymbol, for file: URL) {
        ReadingPositionStore.standard.saveSymbolsPosition(SymbolsPosition(symbol), for: file)
    }

    /// Full-screen, opaque, so the hidden file text never shows through.
    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
    }

    /// The address editor while editing, otherwise the bar. At the
    /// symbol levels, tapping the bar opens a search (a results page) instead of editing the
    /// address.
    @ViewBuilder
    private var bottom: some View {
        if isEditingAddress {
            AddressEditor(
                initialText: rejectedAddress ?? barAddress,
                showsInitialError: rejectedAddress != nil,
                onOpen: onOpen,
                onCancel: { isEditingAddress = false }
            )
            .id(rejectedAddress)  // a new rejected share restarts the editor with it
        } else {
            // One capsule, as every page of the stack has: tap to search, hold for the stacks set
            // aside (the latest nearest; a flick up opens it) and the project. Scrolling down
            // hides it, as a results page's.
            StackCaption(depth: 0, showsDepth: false, symbolImage: "magnifyingglass", title: barTitle,
                         actions: nil, ownItems: codeLevelItems, isMenuOpen: $areStacksFanned,
                         onTap: { searchInStack(for: "", from: nil, startsEditing: true) }) {
                if model.isProgressVisible { ProgressView().controlSize(.small) }  // downloading
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .offset(y: model.isBarCollapsed ? 120 : 0)
            .opacity(model.isBarCollapsed ? 0 : 1)
            .allowsHitTesting(!model.isBarCollapsed)
        }
    }

    /// The Code level capsule's fan: the stack gone back from altogether (its sheet, to go
    /// forward in it), then the stacks set aside here, the latest nearest. A flick opens the
    /// nearest.
    private var codeLevelItems: [FanItem] {
        let stacks = SetAsideStore.shared.stacks(at: setAsidePlace)
        let left = cardPath.isEmpty && !keptPages.isEmpty
            ? [FanItem(id: "left", title: String(localized: "Show Stack"), symbolImage: "square.stack",
                       isFlicked: true, action: { isShowingStack = true }, onClose: { keptPages = [] })]
            : []
        let latest = left.isEmpty ? stacks.last?.id : nil
        return left + stacks.reversed().map { stack in
            FanItem(id: stack.id.uuidString, title: stack.title, symbolImage: stack.symbolImage,
                    count: stack.cardCount, isFlicked: stack.id == latest, action: { reopen(stack) },
                    onClose: { drop(stack) })
        }
    }

    /// The open file's project, or (outside projects) the file.
    private var barTitle: String {
        model.symbolsProjectTitle ?? model.fileName
    }

    private var barAddress: String {
        model.url.absoluteString
    }


    /// Search in the text menu: what to search for, for any selection.
    private func symbolSearchTerm(forSelection selection: String) -> String? {
        SymbolSearch.query(fromSelection: selection)
    }

    /// Comment on lines of a diff's change: the commit, the file, both sides' line numbers
    /// and the change (`ReviewDiffSelection`), at the end of the project's review.
    private func comment(onDiff selection: ReviewDiffSelection?) {
        guard let selection, let projectID = model.symbolsProjectID else { return }
        review.add(selection, format: reviewFormat, projectID: projectID)
    }

    /// Comment on a whole file or folder: its path (as the review names files) at the end of the
    /// review, without its code, and open the review.
    /// - Parameters:
    ///   - url: the file; for a folder, where the project's files start.
    ///   - folder: the folder's path from there ("" for the top), or `nil` for the file.
    private func comment(onPathOf url: URL, folder: String?) {
        let format = reviewFormat
        let review = review
        Task {
            let projects = await ProjectStore.shared.projects()
            var path = ReviewText.location(for: url, projects: projects)
            if let folder {
                if !path.isEmpty, !path.hasSuffix("/") { path += "/" }
                path += folder.isEmpty ? "" : folder + "/"
                if path.isEmpty { path = "/" }  // the repository's top
            }
            let project = ProjectSymbolIndex.project(containing: url, in: projects)
            review.add(path: path, format: format, projectID: project?.id ?? "")
        }
    }

    /// Comment on a range of the file: add it to the end of the review and open the review.
    /// - Parameter file: the file the range is in, when it isn't the open file (a symbol's page
    ///   from elsewhere in the project).
    private func comment(on range: NSRange, inFile file: URL?) {
        guard let full = model.fullText(of: file) else { return }
        comment(on: range, inFile: file, text: full.string as NSString)
    }

    /// - Parameter text: the file's.
    private func comment(on range: NSRange, inFile file: URL?, text: NSString) {
        guard range.length > 0, NSMaxRange(range) <= text.length else { return }
        let lines = ReviewText.lines(of: range, in: text)
        let code = text.substring(with: range)
        let url = file ?? model.url
        let format = reviewFormat
        let review = review
        Task {
            let projects = await ProjectStore.shared.projects()
            // A cloned project's file is at a known commit: the comment says which.
            let commit = CloneIndex.shared.location(of: url)?.record.commit
            let selection = ReviewSelection(
                location: ReviewText.location(for: url, projects: projects),
                startLine: lines.start, endLine: lines.end, code: code,
                language: ReviewText.language(for: url), commit: commit
            )
            let project = ProjectSymbolIndex.project(containing: url, in: projects)
            // Each project has its review ("" for files outside projects).
            review.add(selection, format: format, projectID: project?.id ?? "")
        }
    }

    /// The open file's own entry in the list (in path order among the project's files).
    private var ownEntryID: Int? {
        model.listSymbols.first { $0.kind == .file && $0.fileURL == nil }?.id
    }

    private var refreshAlertIsPresented: Binding<Bool> {
        Binding(
            get: { model.refreshError != nil },
            set: { if !$0 { model.refreshError = nil } }
        )
    }
}

/// iOS 18 Safari tints the status bar area with bar material. iOS 26 uses the scroll views'
/// edge effect instead.
private struct StatusBarBackdrop: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            EmptyView()
        } else {
            Color.clear
                .frame(height: 0)
                .background(.bar, ignoresSafeAreaEdges: .top)
        }
    }
}
