import SwiftUI
import UIKit

/// The feed, the Code level, or a page of the stack.
enum Screen: Hashable {
    case feed
    case code
    case toDo
    case project
    case page(CardRoute)
}

/// What the open project's screens share. Each screen is a `CodeScreen`, gone once it's swiped away;
/// this stays.
@MainActor @Observable
final class CodeScreenState {
    let model: CodeDocumentModel
    /// `cardPath`, then the pages gone back from, until another opens in their place or the stack is
    /// closed. Read `stackPages`.
    fileprivate var keptPages: [CardRoute] = []
    /// The stack's pages, in a sheet.
    fileprivate var isShowingStack = false
    /// Where to go once that sheet has closed.
    fileprivate var stackJump: StackJump?

    fileprivate struct StackJump {
        let page: CardRoute
        /// Its card opens on the page.
        let result: CodeSymbol?
    }

    /// A diff page's Show Info.
    fileprivate var diffInfo: DiffInfoItem?

    fileprivate struct DiffInfoItem: Identifiable {
        let diff: DiffModel
        var closesOnceDownloaded = false
        var id: ObjectIdentifier { ObjectIdentifier(diff) }
    }

    /// A link's.
    fileprivate var isMissingCommit = false

    /// A file just opened: the Code list goes to it once it's listed.
    var fileToShow: URL?
    fileprivate var listScrollRequest: SymbolScrollRequest?
    /// As they were. (`SetAsideStore` keeps what makes them again after a relaunch.)
    fileprivate var liveStacks: [UUID: [CardRoute]] = [:]
    /// Chosen before the files were listed.
    fileprivate var pendingReopen: SetAsideStack?

    init(projectID: String) {
        model = CodeDocumentModel(projectID: projectID, store: .shared)
    }
}

/// One screen of the open project: the feed or the Code level with their bar, or a page of the stack.
struct CodeScreen: View {
    /// `nil`: none, just what goes on whichever shows (events and dialogs).
    let screen: Screen?
    @Bindable var state: CodeScreenState
    private var model: CodeDocumentModel { state.model }
    /// No view in the list is marked as the zoom's source (that tracking cost scrolling), so it zooms
    /// from the middle of the screen.
    let pagerNamespace: Namespace.ID
    /// Under the stack's pages.
    @Binding var levels: [Screen]
    @State private var isBarHidden = false
    @State private var feedFilter = FeedFilter()
    /// In every project.
    @AppStorage("feedShowsAll") private var feedShowsAll = false
    let onOpen: (URL) -> Void
    private var projectID: String { model.projectID }

    /// The stack's pages.
    @Binding var cardPath: [CardRoute]
    @Environment(HighlightState.self) private var highlights: HighlightState?
    @Environment(ReviewDraft.self) private var review
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        switch screen {
        case nil: dialogs(on: events(on: Color.clear))
        case .feed: feedLevel
        case .code: codeLevel
        case .toDo: toDoLevel
        case .project: projectLevel
        case .page(let route):
            Group {
                switch route {
                case .card(let card): cardView(card, route: route)
                case .results(let search): resultsView(search, route: route)
                case .diff(let diff): diffView(diff, route: route)
                case .occurrences(let search): occurrencesView(search, route: route)
                case .history(let history): historyView(history, route: route)
                case .issue(let issue): issueView(issue, route: route)
                case .image(let image): imageView(image, route: route)
                }
            }
            .environment(\.openURL, followsReferences)
            .id(route)  // another stack's page in the same place is a fresh one
        }
    }

    private var feedLevel: some View {
        BarPage(isHidden: $isBarHidden) {
            FeedPage(branches: ProjectBranches.of(projectID), filter: feedFilter,
                     showsAll: feedShowsAll, randomFunctions: { await model.randomFunctions() },
                     onOpen: { openPager(at: $0, anchor: nil) },
                     onOpenIssue: { showIssue($0.id, known: $0) },
                     onToDo: { go(to: .toDo) })
        } bar: { isMenuOpen in
            levelBar(from: .feed, filter: $feedFilter, isMenuOpen: isMenuOpen)
        }
        .environment(\.openURL, followsReferences)
        .gesture(RightEdgeSwipe { go(to: .code) })
        .levelBack { levels = [] }
        .id(ObjectIdentifier(state))
    }

    private var codeLevel: some View {
        BarPage(isHidden: $isBarHidden) {
            ZStack {
                // Behind the code as it slides aside with the bar.
                Color(uiColor: RawTextStyle.backgroundColor)
                    .ignoresSafeArea()
                content
            }
        } bar: { isMenuOpen in
            levelBar(from: .code, isMenuOpen: isMenuOpen)
        }
        .overlay(alignment: .top) { StatusBarBackdrop() }
        .levelBack { go(to: .feed) }
        .id(ObjectIdentifier(state))  // another project: a fresh list
    }

    private var toDoLevel: some View {
        BarPage(isHidden: $isBarHidden) {
            ToDoPage(branches: ProjectBranches.of(projectID), onOpenIssue: { showIssue($0.id, known: $0) })
        } bar: { isMenuOpen in
            levelBar(from: .toDo, isMenuOpen: isMenuOpen)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .levelBack { go(to: .feed) }
        .id(ObjectIdentifier(state))
    }

    private var projectLevel: some View {
        BarPage(isHidden: $isBarHidden) {
            ProjectPage(branches: ProjectBranches.of(projectID), title: model.title)
        } bar: { isMenuOpen in
            levelBar(from: .project, isMenuOpen: isMenuOpen)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .levelBack { go(to: .feed) }
        .id(ObjectIdentifier(state))
    }

    /// The feed is under the others.
    private func go(to level: Screen) {
        if level == .project { UnseenCommits.shared.openedProject(projectID) }
        levels = level == .feed ? [.feed] : [.feed, level]
    }

    /// What's followed whichever screen shows.
    private func events<Content: View>(on screen: Content) -> some View {
        screen
        .onChange(of: cardPath) {
            guard !cardPath.isEmpty else { return state.keptPages = [] }
            // A search closed before anything was typed isn't one to go forward to.
            state.keptPages = stackPages.enumerated().filter { index, page in
                guard index >= cardPath.count, case .results(let search) = page else { return true }
                return !search.query.isEmpty
            }.map(\.element)
        }
        .task { model.listFiles() }
        // Editing the filter ended.
        .onChange(of: CloneChanges.shared.filters[projectID]) {
            model.listFiles()
            // A diff's page follows the filter too.
            for case .diff(let diff) in stackPages { diff.refilter() }
        }
        // Pulled, cloned, another branch checked out…
        .onChange(of: CloneChanges.shared.changes[projectID]) {
            Task { await model.projectChanged() }
        }
        // Another branch: its files are elsewhere, so the open pages can't be read anymore.
        .onChange(of: model.collapseScope) { old, _ in
            guard !old.isEmpty else { return }
            state.liveStacks = [:]
            cardPath = []
        }
        .onChange(of: state.fileToShow, initial: true) { showOpenedFile() }
        // A file opened, or a stack reopened, before the files were listed.
        .onChange(of: model.symbols != nil) {
            showOpenedFile()
            guard let stack = state.pendingReopen else { return }
            state.pendingReopen = nil
            reopen(stack)
        }
        .onChange(of: codeTextStyle) { model.restyle() }
        // From History, the project's page or a diff's info.
        .onChange(of: diffRequests?.diffToShow?.id) {
            guard let shown = diffRequests?.diffToShow else { return }
            showDiff(shown)
            diffRequests?.didShowDiff()
        }
        // From a file's info.
        .onChange(of: diffRequests?.historyToShow?.id) {
            guard let shown = diffRequests?.historyToShow else { return }
            showHistory(shown.scope)
            diffRequests?.didShowHistory()
        }
        .onChange(of: diffRequests?.projectCount) {
            setAsideStack()
            go(to: .project)
        }
    }

    /// The sheets and alerts.
    private func dialogs<Content: View>(on screen: Content) -> some View {
        screen
        .sheet(isPresented: $state.isShowingStack, onDismiss: {
            if let jump = state.stackJump {
                state.stackJump = nil
                follow(jump)
            }
        }) {
            stackSheet
        }
        .sheet(item: $state.diffInfo) { item in
            DiffInfoView(diff: item.diff, closesOnceDownloaded: item.closesOnceDownloaded)
                .environment(\.openURL, followsReferences)
        }
        .alert("Couldn’t Change the Like", isPresented: Binding(get: { Likes.of(projectID).errorMessage != nil },
                                                               set: { if !$0 { Likes.of(projectID).errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(Likes.of(projectID).errorMessage ?? "")
        }
        .alert("Couldn’t Open the Commit", isPresented: $state.isMissingCommit) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("It may be older than the downloaded history, or on a branch that isn’t downloaded.")
        }
        .alert("Couldn’t Refresh", isPresented: refreshAlertIsPresented, presenting: model.refreshError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var content: some View {
        document
        // For pages opened at the lines tapped (see `screenSourceID`).
        .matchedTransitionSource(id: Self.screenSourceID, in: pagerNamespace)
    }

    @ViewBuilder
    private var document: some View {
        if let message = model.loadError {
            ContentUnavailableView {
                Label("Couldn’t List Files", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.listFiles() }
                    .buttonStyle(.borderedProminent)
            }
        } else if let symbols = model.symbols {
            if symbols.isEmpty {
                placeholder {
                    ContentUnavailableView {
                        Label("No Files", systemImage: "doc")
                    } description: {
                        Text("The filter leaves them out, or the project isn’t cloned yet.")
                    } actions: {
                        Button("Show Project") { go(to: .project) }
                    }
                }
            } else {
                list(of: symbols)
            }
        } else {
            placeholder { ProgressView() }
        }
    }

    private func list(of symbols: [CodeSymbol]) -> some View {
        SymbolsView(
            symbols: symbols,
            query: "",
            scrollRequest: state.listScrollRequest,
            initialID: { savedListSymbolID() },
            onCenteredSymbolChange: { saveListPosition($0) },
            isBarCollapsed: { isBarHidden },
            projectID: projectID,
            collapseScope: model.collapseScope,
            rootFolderName: model.title,
            onOpen: { openPager(at: $0, anchor: nil) },
            onOpenAt: { openPager(at: $0, anchor: $1) },
            onBarCollapsedChange: { isBarHidden = $0 },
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
            // New lists wait until it stops.
            onScrollingChange: { model.setListScrolling($0) }
        )
        // The bar collapsing redraws this screen, not the list.
        .equatable()
        .id(model.collapseScope)  // another branch: a fresh list, at the same place
    }

    private static let screenSourceID = AnyHashable("codeScreen")

    private func openPager(at symbol: CodeSymbol, anchor: PageAnchor?) {
        // Where its code was tapped, the page fades in over those lines instead of zooming from the
        // middle.
        cardPath = [.card(StackedCard(symbols: model.listSymbols, initialID: symbol.id, anchor: anchor,
                                      zoomSource: anchor == nil ? AnyHashable(symbol.id) : Self.screenSourceID))]
    }

    /// Opened from the list, or from results.
    private func cardView(_ card: StackedCard, route: CardRoute) -> some View {
        SymbolPager(
            symbols: card.symbols,
            initialID: card.initialID,
            initialAnchor: card.anchor,
            currentID: Binding(get: { card.currentID }, set: { card.currentID = $0 }),
            text: model.text(of:),
            onRefresh: { await model.refresh(file: $0) },
            symbolSearchTerm: { symbolSearchTerm(forSelection: $0) },
            onSearchSymbols: { searchInStack(for: $0, from: route) },
            onFindOccurrences: { findOccurrences(of: $0, from: route) },
            onOpenWholeFile: { openWholeFile(from: $0) },
            pageAnchors: card.pageAnchors,
            onLeave: { card.leftAnchors[$0] = $1 },
            // The page's text starts where the symbol does.
            onComment: { symbol, range in
                // A diff page's text is the diff: the comment is on its lines.
                if symbol.diff != nil {
                    comment(onDiff: model.diffSelection(for: symbol, range: range))
                    return
                }
                comment(on: NSRange(location: symbol.range.location + range.location, length: range.length),
                        inFile: symbol.fileURL)
            },
            stackDepth: stackNumber(of: route),
            stackActions: stackActions
        )
        // A results page stacked on it zooms out of it.
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: card.zoomSource, in: pagerNamespace))
    }

    /// Each keeps its own search and results, so coming back to it is instant.
    private func resultsView(_ search: StackSearch, route: CardRoute) -> some View {
        StackResultsView(search: search, text: Binding(get: { search.query }, set: { search.query = $0 }),
                         stackDepth: stackNumber(of: route),
                         stackActions: stackActions,
                         exactMatch: { await exactMatch($0) },
                         onOpenMatch: { match in
                             noteSearched(search)
                             open(match)
                         },
                         recentQueries: { RecentNamesStore.searches.names(for: projectID) },
                         onSearched: {
                             noteSearched(search)
                             lookUpBranch(search.query)
                         },
                         shownCount: shownCount(in: search.collapsed)) { symbols, query, bar in
            resultsList(symbols, query: query, bar: bar, route: route, collapsed: search.collapsed,
                        onNeedsSymbols: { model.needsSymbols(of: $0) },
                        onOpen: { openStackedCard(at: $0, anchor: $1, from: search) })
        }
        // Its cards zoom out of it, and it out of its card.
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: search.source, in: pagerNamespace))
    }

    private func diffView(_ diff: DiffModel, route: CardRoute) -> some View {
        StackResultsView(search: diff, stackDepth: stackNumber(of: route), stackActions: stackActions,
                         onInfo: { state.diffInfo = CodeScreenState.DiffInfoItem(diff: diff) },
                         shownCount: shownCount(in: diff.collapsed)) { symbols, query, bar in
            resultsList(symbols, query: query, bar: bar, route: route, collapsed: diff.collapsed,
                        onNeedsSymbols: { diff.loadHunks(of: $0) },
                        onOpen: { openDiffCard(at: $0, anchor: $1, in: diff) })
        }
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: diff.source, in: pagerNamespace))
    }

    private func shownCount(in collapsed: CollapsedCodeStore) -> ([CodeSymbol]) -> Int {
        let scope = model.collapseScope
        return { results in results.filter { !collapsed.isHidden($0, scope: scope) }.count }
    }

    /// Its query is a recent search.
    private func noteSearched(_ search: StackSearch) {
        let query = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        RecentNamesStore.searches.add(query, for: projectID)
    }

    /// Return with nothing found: the remote is asked for a branch made since the last fetch. Its diff
    /// opens, offering to download it.
    private func lookUpBranch(_ query: String) {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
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

    /// As code blocks, like the Code level's.
    private func resultsList(_ symbols: [CodeSymbol], query: String, bar: ResultsBar, route: CardRoute,
                             collapsed: CollapsedCodeStore,
                             onNeedsSymbols: @escaping (URL) -> Void,
                             onOpen open: @escaping (CodeSymbol, PageAnchor?) -> Void) -> some View {
        SymbolsView(
            symbols: symbols,
            query: query,
            scrollRequest: nil,
            onCenteredSymbolChange: { _ in },
            // Without it, scrolling up never brought the capsule back.
            isBarCollapsed: bar.isHidden,
            projectID: projectID,
            collapseScope: model.collapseScope,
            rootFolderName: model.title,
            onOpen: { open($0, nil) },
            onOpenAt: { open($0, $1) },
            onBarCollapsedChange: bar.setHidden,
            onShowHistory: { showHistory(.file($0)) },
            onDownloadFile: { model.download(file: $0) },
            downloadingFiles: model.downloadingFiles,
            folders: nil,
            onNeedsSymbols: onNeedsSymbols,
            onOpenURL: { onOpen($0) },
            collapsed: collapsed,
            onShowCommit: { showBlameCommit(projectID: $0, id: $1, focus: $2) },
            textActions: codeTextActions(from: route),
            onShowInCodeLevel: { showInCodeLevel($0) }
        )
        .equatable()
    }

    // MARK: The stack's sheet

    /// The open pages, then the ones gone back from.
    private var stackPages: [CardRoute] {
        state.keptPages.starts(with: cardPath) ? state.keptPages : cardPath
    }

    private func label(of page: CardRoute) -> (title: String, image: String) {
        switch page {
        case .card(let card): (card.symbol.name, card.symbol.kind.systemImage)
        case .results(let search): (search.query.isEmpty ? String(localized: "New Search") : search.query, search.symbolName)
        case .diff(let diff): (diff.query, diff.symbolName)
        case .occurrences(let search): (search.query, search.symbolName)
        case .history(let history): (history.title, HistoryPage.symbolName)
        case .issue(let issue): (issue.title, issue.symbolImage)
        case .image(let image): (image.title, ImageModel.symbolName)
        }
    }

    private var stackItems: [StackItem] {
        stackPages.map { route in
            let named = label(of: route)
            switch route {
            case .card(let card):
                let symbol = card.symbol
                return StackItem(id: route, title: named.title, symbolImage: named.image,
                                 detail: symbol.kind == .file ? nil : symbol.fileURL.displayFileName,
                                 symbol: symbol)
            case .results(let search):
                return StackItem(id: route, title: named.title, symbolImage: named.image,
                                 detail: String(localized: "Search · \(search.results.count)"), results: search.results)
            case .diff(let diff):
                return StackItem(id: route, title: named.title, symbolImage: named.image,
                                 detail: String(localized: "Diff · \(diff.files.count)"), results: diff.files)
            case .occurrences(let search):
                // No rows for the files: each line names its own.
                return StackItem(id: route, title: named.title, symbolImage: named.image,
                                 detail: String(localized: "Occurrences · \(search.count)"),
                                 results: search.results.filter { $0.kind != .file })
            case .history:
                return StackItem(id: route, title: named.title, symbolImage: named.image,
                                 detail: String(localized: "History"))
            case .issue(let issue):
                return StackItem(id: route, title: named.title, symbolImage: named.image, detail: "#\(issue.id)")
            case .image:
                return StackItem(id: route, title: named.title, symbolImage: named.image, detail: nil)
            }
        }
    }

    /// The cards up to it: results pages don't count.
    private func stackNumber(of route: CardRoute) -> Int {
        let index = cardPath.firstIndex(of: route) ?? cardPath.count - 1
        return cardPath.prefix(index + 1).filter { if case .card = $0 { true } else { false } }.count
    }

    private var stackActions: StackActions {
        // As many as fit: the sheet has them all.
        let pages = stackPages
        let under = pages.indices.prefix(max(0, cardPath.count - 1)).suffix(6)
        let over = pages.indices.dropFirst(cardPath.count).prefix(3)
        return StackActions(
            show: { state.isShowingStack = true },
            pages: (Array(under) + Array(over)).map { index in
                let page = pages[index], named = label(of: page)
                return FanItem(id: "page\(index)", title: named.title, symbolImage: named.image, action: { go(to: page) })
            },
            pagesUnder: under.count,
            setAside: { setAsideStack() },
            close: { cardPath = [] },
            search: { searchInStack(for: "", from: cardPath.last, startsEditing: true) },
            recentSearches: recentSearches,
            showInCodeLevel: { showInCodeLevel($0) },
            hasOtherPages: pages.count > 1,
            stacks: setAsideItems
        )
    }

    /// From a symbol's hold menu; the pages go on top of `page` (`nil`: the Code level).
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
        StackSheet(items: stackItems, openCount: cardPath.count) { page, result in
            state.stackJump = CodeScreenState.StackJump(page: page, result: result)
            state.isShowingStack = false
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Chosen in the stack's sheet: to the page, then the result's card on top of it.
    private func follow(_ jump: CodeScreenState.StackJump) {
        let isOnTop = cardPath.last == jump.page
        go(to: jump.page)
        guard let result = jump.result else { return }
        Task {
            // A card pushed as the others close wouldn't zoom out of it.
            if !isOnTop { try? await Task.sleep(for: .milliseconds(450)) }
            guard cardPath.last == jump.page else { return }
            switch jump.page {
            case .results(let search): openStackedCard(at: result, anchor: nil, from: search)
            case .diff(let diff): openDiffCard(at: result, anchor: nil, in: diff)
            case .occurrences(let search): openOccurrence(result, anchor: nil, in: search, route: jump.page)
            case .card, .history, .issue, .image: break  // no results
            }
        }
    }

    /// What's typed is exactly a branch the remote has (downloaded or not), an address, or a commit the
    /// clone (or GitHub, for a Web project) has.
    private func exactMatch(_ text: String) async -> ExactMatch? {
        // Return opens it.
        if ["https://", "http://"].contains(where: { text.lowercased().hasPrefix($0) }) {
            return AddressParser.url(from: text).map { .url($0) }
        }
        if CloneIndex.shared.record(forProject: projectID)?.remoteRefs?.branches.contains(text) == true {
            return .branch(text)
        }
        guard let hash = GitSide.commitHash(in: text),
              let commit = try? await CloneStore.shared.commit(projectID: projectID, id: hash)
        else { return nil }
        return .commit(commit)
    }

    /// The checkout compared with the branch, or the commit's diff.
    private func open(_ match: ExactMatch) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if case .url(let url) = match { return onOpen(url) }
        switch match {
        case .branch(let name): showComparison(GitComparison(base: .checkedOut, head: .branch(name)))
        case .commit(let commit): showCommit(commit)
        case .url: break
        }
    }

    /// The commit's diff, with the blamed file's card on top at the line.
    private func showBlameCommit(projectID: String, id: String, focus: BlameFocus?) {
        Task {
            guard let commit = try? await CloneStore.shared.commit(projectID: projectID, id: id) else { return }
            showCommit(commit, path: focus?.path, line: focus?.line)
        }
    }

    /// With `path`, that file's card on top.
    private func showCommit(_ commit: GitCommit, path: String? = nil, line: Int? = nil) {
        let source = DiffSpec.Source.commit(commit.id)
        showDiff(DiffRequests.DiffToShow(name: DiffSpec.name(for: source, commitSummary: commit.summary),
                                        diff: DiffSpec(source: source), path: path, line: line))
    }

    /// Back, or forward to one gone back from.
    private func go(to page: CardRoute) {
        let pages = stackPages
        guard page != cardPath.last, let index = pages.firstIndex(of: page) else { return }
        for case .card(let card) in pages.prefix(through: index).dropFirst(cardPath.count) { card.startWhereLeft() }
        cardPath = Array(pages.prefix(through: index))
    }

    /// A diff, on top of the stack. With a file: its card on top, once the diff's files are listed.
    private func showDiff(_ shown: DiffRequests.DiffToShow) {
        // The sheet it was chosen in closes.
        state.diffInfo = nil
        let source = cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID
        let diff = DiffModel(shown.diff, name: shown.name, source: source, model: model)
        cardPath.append(.diff(diff))
        switch shown.diff.source {
        case .commit(let id):
            UnseenCommits.shared.markSeen(id, in: projectID)
        case .comparison(base: _, head: .branch(let name)):
            // Wherever it was opened from: read, on the project's page too.
            ProjectBranches.of(projectID).markRead([name])
        case .comparison:
            break
        }
        if let path = shown.path {
            Task { await openDiffCard(path: path, line: shown.line, in: diff) }
        }
        Task {
            // A sheet presented while the page is pushed didn't show.
            try? await Task.sleep(for: .milliseconds(450))
            if !shown.showsInfo { await diff.loaded() }
            if shown.showsInfo || diff.needsDownload, cardPath.last == .diff(diff) {
                state.diffInfo = CodeScreenState.DiffInfoItem(diff: diff, closesOnceDownloaded: !shown.showsInfo && !DownloadPrompt.asks)
            }
        }
    }

    /// With its info up, to change the sides there.
    private func showComparison(_ comparison: GitComparison) {
        let source = DiffSpec.Source.comparison(base: comparison.base, head: comparison.head)
        showDiff(DiffRequests.DiffToShow(name: DiffSpec.name(for: source), diff: DiffSpec(source: source),
                                        showsInfo: true))
    }

    /// The checked-out branch's or a file's commits, on top of the stack.
    private func showHistory(_ scope: HistoryScope) {
        let history = HistoryModel(scope: scope, source: cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID)
        cardPath.append(.history(history))
    }

    private func showIssue(_ id: Int, known: Issue? = nil) {
        state.diffInfo = nil  // a link in it
        let source = cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID
        cardPath.append(.issue(IssueModel(id: id, issue: known, projectID: projectID, source: source)))
    }

    private func issueView(_ issue: IssueModel, route: CardRoute) -> some View {
        IssuePage(model: issue, branches: ProjectBranches.of(projectID),
                  stackDepth: stackNumber(of: route), stackActions: stackActions)
            .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
            .navigationTransition(.zoom(sourceID: issue.source, in: pagerNamespace))
    }

    private func imageView(_ image: ImageModel, route: CardRoute) -> some View {
        ImagePage(model: image, stackDepth: stackNumber(of: route), stackActions: stackActions)
            .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
            .navigationTransition(.zoom(sourceID: image.source, in: pagerNamespace))
    }

    /// `Reference`'s links open on top of the stack, others as ever.
    private var followsReferences: OpenURLAction {
        OpenURLAction { url in
            switch Reference(url) {
            case .issue(let id): showIssue(id)
            case .commit(let hash):
                Task {
                    if let commit = try? await CloneStore.shared.commit(projectID: projectID, id: hash) {
                        showCommit(commit)
                    } else {
                        state.isMissingCommit = true
                    }
                }
            case .image(let image, let post):
                let source = cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID
                cardPath.append(.image(ImageModel(url: image, post: post, projectID: projectID, source: source)))
            case nil: return .systemAction
            }
            return .handled
        }
    }

    private func historyView(_ history: HistoryModel, route: CardRoute) -> some View {
        HistoryPage(model: history, stackDepth: stackNumber(of: route), stackActions: stackActions)
            // Its diffs zoom out of it, and it out of its card.
            .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
            .navigationTransition(.zoom(sourceID: history.source, in: pagerNamespace))
    }

    /// On top of its diff's page, at a line of its newer version.
    private func openDiffCard(path: String, line: Int?, in diff: DiffModel) async {
        await diff.loaded()
        // Left meanwhile, or the filter leaves the file out.
        guard cardPath.last == .diff(diff),
              let entry = diff.files.first(where: { $0.diff?.path == path || $0.diff?.oldPath == path })
        else { return }
        var place = 0
        if let line, let part = entry.diff {
            await diff.hunksLoaded(of: entry.fileURL)
            place = diff.wholeDiffLine(ofNewLine: line, path: part.path)
        }
        guard cardPath.last == .diff(diff) else { return }
        openDiffCard(of: entry, anchor: PageAnchor(line: place, screenY: 160), in: diff)
    }

    /// The file's whole diff, at the hunk tapped, that line staying where it was on screen.
    private func openDiffCard(at symbol: CodeSymbol, anchor: PageAnchor?, in diff: DiffModel) {
        guard let part = symbol.diff, let entry = diff.files.first(where: { $0.diff?.path == part.path }) else { return }
        let line = symbol.kind == .hunk ? part.wholeDiffLine(of: anchor?.line ?? part.firstChange) : 0
        openDiffCard(of: entry, anchor: PageAnchor(line: line, screenY: anchor?.screenY ?? 160), in: diff)
    }

    private func openDiffCard(of entry: CodeSymbol, anchor: PageAnchor, in diff: DiffModel) {
        cardPath.append(.card(StackedCard(symbols: diff.files, initialID: entry.id, anchor: anchor,
                                          zoomSource: AnyHashable(CardRoute.diff(diff)))))
    }

    /// The symbol's file's card, on top of the stack, opened at the symbol.
    private func openWholeFile(from symbol: CodeSymbol) {
        guard let entry = model.listSymbols.first(where: { $0.kind == .file && $0.fileURL == symbol.fileURL })
        else { return }
        cardPath.append(.card(StackedCard(symbols: [entry], initialID: entry.id,
                                          anchor: PageAnchor(line: max(0, symbol.line - 1), screenY: 160),
                                          zoomSource: cardPath.last.map { AnyHashable($0) } ?? Self.screenSourceID)))
    }

    /// A search's results, on top of `card` (`nil`: the Code level).
    /// - Parameter startsEditing: a new, empty search, its field focused.
    private func searchInStack(for query: String, from card: CardRoute?, startsEditing: Bool = false) {
        let source = card.map { AnyHashable($0) } ?? Self.screenSourceID
        let search = StackSearch(query: query, source: source, startsEditing: startsEditing, model: model)
        cardPath.append(.results(search))
    }

    /// The latest nearest the button.
    private var recentSearches: [FanItem] {
        RecentNamesStore.searches.names(for: projectID).map { query in
            FanItem(id: query, title: query, symbolImage: "clock",
                    action: { searchInStack(for: query, from: cardPath.last) })
        }
    }

    // MARK: Stacks set aside

    private var setAsidePlace: String {
        "project:" + projectID
    }

    /// It closes, and the bar's menu brings it back.
    private func setAsideStack() {
        if keepStack() != nil { cardPath = [] }
    }

    /// Sets the stack aside and scrolls the Code level to the symbol, unfolded.
    private func showInCodeLevel(_ symbol: CodeSymbol) {
        Task {
            await model.read([symbol.fileURL])
            let entry = codeLevelEntry(for: symbol)
            setAsideStack()
            go(to: .code)
            if let entry { scrollList(to: entry) }
        }
    }

    /// Goes to the file just opened, downloading it if it isn't.
    private func showOpenedFile() {
        guard let file = state.fileToShow, model.symbols != nil else { return }
        state.fileToShow = nil
        // The filter leaves it out, or it isn't on this branch.
        guard let entry = model.listSymbols.first(where: { $0.kind == .file && $0.fileURL == file }) else { return }
        if !entry.isDownloaded { model.download(file: file) }
        scrollList(to: entry)
    }

    /// With its folder, file and code unfolded.
    private func scrollList(to entry: CodeSymbol) {
        // Not on screen, it starts there; on screen, it scrolls there.
        saveListPosition(entry)
        CollapsedCodeStore.shared.reveal(entry, scope: model.collapseScope)
        state.listScrollRequest = SymbolScrollRequest(entry.id)
    }

    /// The same symbol (by its id, or its place in the file), else the innermost one around it, else
    /// its file's title.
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

    /// Keeps the open stack, as it is and as what makes it again.
    private func keepStack() -> SetAsideStack? {
        guard let top = cardPath.last.map(label(of:)) else { return nil }
        var pages: [SetAsidePage] = []
        for route in cardPath {
            switch route {
            case .card(let card):
                pages.append(page(for: card.symbol, at: card.leftAnchor))
            case .results(let search):
                pages.append(SetAsidePage(kind: .search, query: search.query))
            case .diff(let diff):
                pages.append(SetAsidePage(kind: .search, query: diff.query, diff: diff.spec))
            case .occurrences(let search):
                pages.append(SetAsidePage(kind: .occurrences, query: search.query))
            case .history(let history):
                var page = SetAsidePage(kind: .history)
                if case .file(let url) = history.scope { page.path = path(of: url) }
                pages.append(page)
            case .issue(let issue):
                pages.append(SetAsidePage(kind: .issue, query: String(issue.id)))
            case .image(let image):
                let reference = Reference.image(image.url, post: image.post)
                pages.append(SetAsidePage(kind: .image, query: reference.url?.absoluteString))
            }
        }
        let stack = SetAsideStack(id: UUID(), pages: pages, title: top.title, symbolImage: top.image,
                                  cardCount: cardPath.filter { if case .card = $0 { true } else { false } }.count)
        state.liveStacks[stack.id] = cardPath
        SetAsideStore.shared.add(stack, at: setAsidePlace)
        return stack
    }

    /// As it was, or after a relaunch made again from what was kept.
    private func reopen(_ stack: SetAsideStack) {
        if let path = state.liveStacks[stack.id] { return open(stack, as: path) }
        // The files aren't listed yet: once they are.
        guard model.symbols != nil else { return state.pendingReopen = stack }
        Task {
            await model.read(stack.pages.compactMap { $0.path.flatMap { URL(string: model.collapseScope + $0) } })
            // None of its files here: it stays, for the branch it's from.
            if let path = remade(stack) { open(stack, as: path) }
        }
    }

    private func open(_ stack: SetAsideStack, as path: [CardRoute]) {
        state.liveStacks[stack.id] = nil
        SetAsideStore.shared.remove(stack.id, at: setAsidePlace)
        _ = keepStack()  // the open one takes its place
        for page in path {
            switch page {
            case .card(let card): card.startWhereLeft()
            case .diff(let diff): diff.refilter()  // the filter may have changed since
            case .results, .occurrences, .history, .issue, .image: break
            }
        }
        cardPath = path
    }

    /// Its chip was slid off to the left.
    private func drop(_ stack: SetAsideStack) {
        state.liveStacks[stack.id] = nil
        SetAsideStore.shared.remove(stack.id, at: setAsidePlace)
    }

    /// A card's page to keep. Lines (around an occurrence) are their file, at them.
    private func page(for symbol: CodeSymbol, at anchor: PageAnchor?) -> SetAsidePage {
        var page = SetAsidePage(kind: .card, path: path(of: symbol.fileURL), part: symbol.diff, anchor: anchor)
        switch symbol.kind {
        case .file: break
        case .lines: page.anchor = PageAnchor(line: symbol.line - 1 + (anchor?.line ?? 0), screenY: anchor?.screenY ?? 160)
        default: page.symbol = SymbolRef(name: symbol.name, kind: symbol.kind.rawValue, location: symbol.range.location)
        }
        return page
    }

    /// As its address has it, from where the project's files are.
    private func path(of file: URL) -> String {
        String(file.absoluteString.dropFirst(model.collapseScope.count))
    }

    /// A kept stack made again: a card for each file still there, each search searching again. `nil`
    /// when none of its files are.
    private func remade(_ stack: SetAsideStack) -> [CardRoute]? {
        let list = model.listSymbols
        guard !list.isEmpty else { return nil }
        var path: [CardRoute] = []
        var source: AnyHashable = Self.screenSourceID
        for page in stack.pages {
            let route: CardRoute
            switch page.kind {
            case .card:
                guard let card = remadeCard(page, in: list, source: source) else { continue }
                route = .card(card)
            case .search:
                guard let query = page.query else { continue }
                if let diff = page.diff {
                    route = .diff(DiffModel(diff, name: query, source: source, model: model))
                } else {
                    route = .results(StackSearch(query: query, source: source, model: model))
                }
            case .occurrences:
                guard let query = page.query else { continue }
                route = .occurrences(occurrenceSearch(for: OccurrenceTerm(text: query, identifier: nil), source: source))
            case .history:
                let scope: HistoryScope
                if let file = page.path.flatMap({ URL(string: model.collapseScope + $0) }) {
                    scope = .file(file)
                } else {
                    scope = .branch(projectID: projectID)
                }
                route = .history(HistoryModel(scope: scope, source: source))
            case .project: continue
            case .issue:
                guard let id = page.query.flatMap({ Int($0) }) else { continue }
                route = .issue(IssueModel(id: id, projectID: projectID, source: source))
            case .image:
                guard case .image(let url, let post)? = page.query.flatMap({ URL(string: $0) }).flatMap({ Reference($0) })
                else { continue }
                route = .image(ImageModel(url: url, post: post, projectID: projectID, source: source))
            }
            path.append(route)
            source = AnyHashable(route)
        }
        return path.isEmpty ? nil : path
    }

    /// If its symbol's gone: its file's card. A diff's shows that file's changes.
    private func remadeCard(_ page: SetAsidePage, in list: [CodeSymbol], source: AnyHashable) -> StackedCard? {
        guard let path = page.path, let file = URL(string: model.collapseScope + path) else { return nil }
        if let part = page.part {
            let entry = CodeSymbol(id: 0, name: file.displayFileName, kind: .file, range: NSRange(location: 0, length: 0),
                                   line: 1, preview: "", fileURL: file, diff: part)
            return StackedCard(symbols: [entry], initialID: entry.id, anchor: page.anchor, zoomSource: source)
        }
        let inFile = list.filter { $0.fileURL == file }
        if let kept = page.symbol,
           let symbol = inFile.filter({ $0.kind.rawValue == kept.kind && $0.name == kept.name })
               .min(by: { abs($0.range.location - kept.location) < abs($1.range.location - kept.location) }) {
            return StackedCard(symbols: list, initialID: symbol.id, anchor: page.anchor, zoomSource: source)
        }
        guard let entry = inFile.first(where: { $0.kind == .file }) else { return nil }
        return StackedCard(symbols: list, initialID: entry.id, anchor: page.symbol == nil ? page.anchor : nil,
                           zoomSource: source)
    }

    // MARK: Occurrences

    /// Where a word is used in the project's downloaded files that pass its filter, on top of `card`
    /// (`nil`: the Code level). The pages highlight it.
    private func findOccurrences(of query: OccurrenceTerm, from card: CardRoute?) {
        let search = occurrenceSearch(for: query, source: card.map { AnyHashable($0) } ?? Self.screenSourceID)
        // Of its kind, with Same Kind; any identifier of the name otherwise.
        let term = query.text
        if let identifier = query.identifier {
            highlights?.current = identifier
        } else if term.unicodeScalars.allSatisfy({ $0.value > 127 || Occurrences.isWordCharacter(unichar($0.value)) }) {
            highlights?.current = IdentifierHighlight(name: term, kind: nil, language: nil)
        }
        cardPath.append(.occurrences(search))
    }

    /// See `findOccurrences`.
    private func occurrenceSearch(for query: OccurrenceTerm, source: AnyHashable) -> OccurrenceSearch {
        var files: [OccurrenceFile] = []
        var skipped = 0
        let symbols = model.listSymbols
        var start = 0
        while start < symbols.count {
            var end = start + 1
            while end < symbols.count, symbols[end].kind != .file { end += 1 }
            let entry = symbols[start]
            if entry.kind == .file {
                if entry.isDownloaded {
                    files.append(OccurrenceFile(url: entry.fileURL, entry: entry,
                                                symbols: Array(symbols[start..<end])))
                } else {
                    skipped += 1
                }
            }
            start = end
        }
        return OccurrenceSearch(query: query, source: source, files: files, skippedFiles: skipped)
    }

    private func occurrencesView(_ search: OccurrenceSearch, route: CardRoute) -> some View {
        // The same page as a search's.
        StackResultsView(search: search, text: Binding(get: { search.query }, set: { search.query = $0 }),
                         stackDepth: stackNumber(of: route),
                         stackActions: stackActions,
                         shownCount: { _ in search.count }) { entries, query, bar in
            resultsList(entries, query: query, bar: bar, route: route, collapsed: search.collapsed,
                        onNeedsSymbols: { model.needsSymbols(of: $0) },
                        onOpen: { openOccurrence($0, anchor: $1, in: search, route: route) })
            .environment(\.codeMark, query)  // what it found, marked
        }
        // Its cards zoom out of it, and it out of its card.
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: search.source, in: pagerNamespace))
    }

    /// The symbol an occurrence is in (or the lines around it), at its line, paging through the others.
    /// A file's title opens the file.
    private func openOccurrence(_ symbol: CodeSymbol, anchor: PageAnchor?, in search: OccurrenceSearch,
                                route: CardRoute) {
        guard let place = search.places[symbol.id] else {
            guard symbol.kind == .file else { return }
            cardPath.append(.card(StackedCard(symbols: [symbol], initialID: symbol.id, anchor: nil,
                                              zoomSource: AnyHashable(route))))
            return
        }
        // A line tapped stays where it was on screen; otherwise it's a little way down.
        let screenY: CGFloat = 220
        let first = anchor.map { PageAnchor(line: place.line + $0.line, screenY: $0.screenY) }
            ?? PageAnchor(line: place.line, screenY: screenY)
        let others = search.pageLines.mapValues { PageAnchor(line: $0, screenY: screenY) }
        cardPath.append(.card(StackedCard(symbols: search.pages, initialID: place.page, anchor: first,
                                          zoomSource: AnyHashable(route), pageAnchors: others)))
    }

    private func openStackedCard(at symbol: CodeSymbol, anchor: PageAnchor?, from search: StackSearch) {
        noteSearched(search)
        guard !search.results.isEmpty else { return }  // its text was cleared as it was tapped
        // `SomeFile.c:980`: a file's title opens it at the line.
        let anchor = symbol.kind == .file
            ? search.lineQuery.map { PageAnchor(line: $0.line - 1, screenY: 160) } ?? anchor
            : anchor
        cardPath.append(.card(StackedCard(symbols: search.results, initialID: symbol.id, anchor: anchor,
                                          zoomSource: AnyHashable(CardRoute.results(search)))))
    }

    private func savedListSymbolID() -> Int? {
        ReadingPositionStore.standard.symbolsPosition(for: projectID)?
            .symbolID(in: model.listSymbols, scope: model.collapseScope)
    }

    /// The symbol in the middle of the Code list, to come back to.
    private func saveListPosition(_ symbol: CodeSymbol) {
        ReadingPositionStore.standard.saveSymbolsPosition(SymbolsPosition(symbol, scope: model.collapseScope),
                                                          for: projectID)
    }

    /// Full-screen and opaque.
    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
    }

    /// - Parameter level: its menu has the others.
    private func levelBar(from level: Screen, filter: Binding<FeedFilter>? = nil,
                          isMenuOpen: Binding<Bool>) -> some View {
        let isNew = !ProjectBranches.of(projectID).unread.isEmpty || UnseenCommits.shared.hasNew(in: projectID)
        let symbolImage = ProjectInfo.symbolImage(forID: projectID)
        let levels: [(level: Screen, item: FanItem)] = [
            (.feed, FanItem(id: "feed", title: String(localized: "Feed"), symbolImage: FeedPage.symbolName,
                            action: { go(to: .feed) })),
            (.code, FanItem(id: "code", title: String(localized: "Code"), symbolImage: "chevron.left.forwardslash.chevron.right",
                            action: { go(to: .code) })),
            (.toDo, FanItem(id: "toDo", title: String(localized: "To Do"), symbolImage: ToDoPage.symbolName,
                            action: { go(to: .toDo) })),
            (.project, FanItem(id: "project", title: String(localized: "Project"), symbolImage: symbolImage, isNew: isNew,
                               action: { go(to: .project) })),
        ]
        return StackCaption(depth: 0, showsDepth: false, symbolImage: symbolImage, title: model.title,
                            actions: StackActions(search: { searchInStack(for: "", from: nil, startsEditing: true) },
                                                  recentSearches: recentSearches, stacks: setAsideItems),
                            ownItems: levels.filter { $0.level != level }.map(\.item),
                            isMenuOpen: isMenuOpen, isFiltered: filter?.wrappedValue.isOn == true,
                            filterItems: filter.map {
                                FeedFilter.menu($0, showsAll: $feedShowsAll, projectID: projectID)
                            } ?? []) {
            if isNew, level != .project { NewDot() }
        }
    }

    /// The latest on top (a flick opens it).
    private var setAsideItems: [FanItem] {
        let stacks = SetAsideStore.shared.stacks(at: setAsidePlace)
        let latest = stacks.last?.id
        return stacks.map { stack in
            FanItem(id: stack.id.uuidString, title: stack.title, symbolImage: stack.symbolImage,
                    count: stack.cardCount, isFlicked: stack.id == latest, action: { reopen(stack) },
                    onClose: { drop(stack) })
        }
    }

    private func symbolSearchTerm(forSelection selection: String) -> String? {
        SymbolSearch.query(fromSelection: selection)
    }

    /// Added at the end of the project's review.
    private func comment(onDiff selection: ReviewDiffSelection?) {
        guard let selection else { return }
        review.add(selection, projectID: projectID)
    }

    /// A whole file or folder: its path is added to the review, without code.
    /// - Parameters:
    ///   - url: the file; for a folder, where the project's files start.
    ///   - folder: the folder's path from there, or `nil` for the file.
    private func comment(onPathOf url: URL, folder: String?) {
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
            review.add(path: path, projectID: project?.id ?? "")
        }
    }

    /// On what's selected on a page. Added at the end of the review, which opens.
    private func comment(on range: NSRange, inFile file: URL) {
        guard let text = model.fullText(of: file)?.string as NSString?, NSMaxRange(range) <= text.length else { return }
        // Several lines are quoted whole, wherever in them the selection starts and ends.
        let lines = ReviewText.lines(of: range, in: text)
        comment(on: lines.end > lines.start ? text.lineRange(for: range) : range, inFile: file, text: text, isSelected: true)
    }

    /// - Parameter text: the file's.
    private func comment(on range: NSRange, inFile file: URL, text: NSString, isSelected: Bool = false) {
        guard range.length > 0, NSMaxRange(range) <= text.length else { return }
        let line = ReviewText.lineNumber(at: range.location, in: text)
        let code = text.substring(with: range)
        let review = review
        Task {
            let projects = await ProjectStore.shared.projects()
            let selection = ReviewSelection(
                location: ReviewText.location(for: file, projects: projects),
                startLine: line, code: code, language: ReviewText.language(for: file), isSelected: isSelected
            )
            let project = ProjectSymbolIndex.project(containing: file, in: projects)
            // "" for files outside projects.
            review.add(selection, projectID: project?.id ?? "")
        }
    }

    private var refreshAlertIsPresented: Binding<Bool> {
        Binding(
            get: { model.refreshError != nil },
            set: { if !$0 { model.refreshError = nil } }
        )
    }
}

/// iOS 18 Safari tints the status bar area with bar material; iOS 26 uses the scroll views' edge
/// effect.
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

extension View {
    /// Back without a navigation bar: a swipe from the left edge, and VoiceOver's.
    func levelBack(_ back: @escaping () -> Void) -> some View {
        background { LevelBackSwipe() }
            .accessibilityAction(named: "Back", back)
    }
}

/// UIKit turns the edge swipe off where the navigation bar is hidden: this turns it on while a level
/// is on top.
private struct LevelBackSwipe: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var swipe: UIGestureRecognizer?
        private weak var usualDelegate: (any UIGestureRecognizerDelegate)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard swipe == nil, let found = navigationController?.interactivePopGestureRecognizer else { return }
            swipe = found
            usualDelegate = found.delegate
            found.delegate = self
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if swipe?.delegate === self { swipe?.delegate = usualDelegate }  // or the next level has it
            swipe = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }
}
