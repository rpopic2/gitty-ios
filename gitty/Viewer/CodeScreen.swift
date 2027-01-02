import SwiftUI
import UIKit

/// The feed, the Code level, or a page of the stack.
enum Screen: Hashable {
    case feed
    case code
    case toDo
    /// It zooms out of the one under it. `nil`: the Code level, or the feed.
    case page(CardRoute, under: CardRoute?)
}

/// What the open project's screens share. Each screen is a `CodeScreen`, gone once it's swiped away;
/// this stays.
@MainActor @Observable
final class CodeScreenState {
    let model: CodeDocumentModel
    /// `cardPath`, then the pages gone back from, until another opens in their place or the stack is
    /// closed. Read `stackPages`.
    fileprivate var keptPages: [CardRoute] = []
    /// A diff page's Show Info.
    fileprivate var diffInfo: DiffInfoItem?

    fileprivate struct DiffInfoItem: Identifiable {
        let diff: DiffModel
        var id: ObjectIdentifier { ObjectIdentifier(diff) }
    }

    /// A file just opened: the Code list goes to it once it's listed.
    var fileToShow: URL?
    /// A link just opened: its page goes on top.
    var referenceToShow: Reference?
    fileprivate var listScrollRequest: SymbolScrollRequest?
    /// As they were. (`SetAsideStore` keeps what makes them again after a relaunch.)
    fileprivate var liveStacks: [UUID: [CardRoute]] = [:]
    /// Chosen before the files were listed.
    fileprivate var pendingReopen: SetAsideStack?

    init(projectID: String) {
        model = CodeDocumentModel(projectID: projectID)
    }
}

/// One screen of the open project: the feed or the Code level with their bar, or a page of the stack.
struct CodeScreen: View {
    /// `nil`: none, just what goes on whichever shows (events and dialogs).
    let screen: Screen?
    @Bindable var state: CodeScreenState
    private var model: CodeDocumentModel { state.model }
    /// The pages' zoom.
    let pagerNamespace: Namespace.ID
    /// Under the stack's pages.
    @Binding var levels: [Screen]
    @State private var isBarHidden = false
    /// Full Timeline, as ticked in its menu, in every project. The feed follows once that's closed.
    @AppStorage("feedShowsAll") private var isTimelineTicked = false
    @State private var showsTimeline = UserDefaults.standard.bool(forKey: "feedShowsAll")
    @State private var isFilteringFiles = false
    let onOpen: (URL) -> Void
    private var projectID: String { model.projectID }

    /// The stack's pages.
    @Binding var cardPath: [CardRoute]
    @Environment(HighlightState.self) private var highlights: HighlightState?
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        switch screen {
        case nil: dialogs(on: events(on: Color.clear))
        case .feed: feedLevel
        case .code: codeLevel
        case .toDo: toDoLevel
        case .page(let route, let under):
            Group {
                switch route {
                case .card(let card): cardView(card)
                case .results(let search): resultsView(search)
                case .diff(let diff): diffView(diff)
                case .occurrences(let search): occurrencesView(search)
                case .issue(let issue): issueView(issue)
                case .image(let image): imageView(image)
                case .find(let find): findView(find)
                }
            }
            .environment(\.openURL, followsReferences)
            .scrollDismissesKeyboard(.interactively)  // the UIKit tables say it themselves
            // Behind it: around it, iOS cut the page off above the keyboard, until that was fully closed.
            .background {
                Color.clear
                    .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
                    .ignoresSafeArea()
            }
            .navigationTransition(.zoom(sourceID: under.map { AnyHashable($0) } ?? Self.screenSourceID, in: pagerNamespace))
            .id(route)  // another stack's page in the same place is a fresh one
        }
    }

    private var feedLevel: some View {
        BarPage(isHidden: $isBarHidden) {
            FeedPage(branches: ProjectBranches.of(projectID), showsAll: $showsTimeline, isBarHidden: $isBarHidden,
                     onOpenIssue: { showIssue($0.id, known: $0, atEnd: $1) })
                .modifier(PostTextSize())
        } bar: { isMenuOpen in
            levelBar(from: .feed, isMenuOpen: isMenuOpen)
                .onChange(of: isMenuOpen.wrappedValue ? nil : isTimelineTicked) { _, isTicked in
                    if let isTicked { showsTimeline = isTicked }
                }
        }
        .environment(\.openURL, followsReferences)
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
        .levelBack { go(to: .feed) }
        .id(ObjectIdentifier(state))  // another project: a fresh list
    }

    private var toDoLevel: some View {
        BarPage(isHidden: $isBarHidden) {
            ToDoPage(branches: ProjectBranches.of(projectID), onOpenIssue: { showIssue($0.id, known: $0, atEnd: false) })
        } bar: { isMenuOpen in
            levelBar(from: .toDo, isMenuOpen: isMenuOpen)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .levelBack { go(to: .feed) }
        .id(ObjectIdentifier(state))
    }

    /// The feed is under the others.
    private func go(to level: Screen) {
        levels = level == .feed ? [.feed] : [.feed, level]
    }

    /// What's followed whichever screen shows.
    private func events<Content: View>(on screen: Content) -> some View {
        screen
        .onChange(of: cardPath) { old, _ in
            if let left = old.last { remember(left) }
            guard !cardPath.isEmpty else { return state.keptPages = [] }
            // A search closed before anything was typed isn't one to go forward to.
            state.keptPages = stackPages.enumerated().filter { index, page in
                guard index >= cardPath.count else { return true }
                return switch page {
                case .results(let search): !search.query.isEmpty
                case .find(let find): !find.isBlank
                default: true
                }
            }.map(\.element)
        }
        .task { model.listFiles() }
        // Editing the filter ended.
        .onChange(of: CloneChanges.shared.filters[projectID]) {
            model.listFiles()
            // A diff's page follows the filter too.
            for case .diff(let diff) in stackPages { diff.refilter() }
        }
        .onChange(of: CloneChanges.shared.fileLists[projectID]) { model.listFiles() }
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
        .onChange(of: state.referenceToShow, initial: true) {
            guard let reference = state.referenceToShow else { return }
            state.referenceToShow = nil
            follow(reference)
        }
        // A file opened, or a stack reopened, before the files were listed.
        .onChange(of: model.symbols != nil) {
            showOpenedFile()
            guard let stack = state.pendingReopen else { return }
            state.pendingReopen = nil
            reopen(stack)
        }
        .onChange(of: codeTextStyle) { model.forgetPageTexts() }
        .onChange(of: diffRequests?.diffToShow?.id) {
            guard let shown = diffRequests?.diffToShow else { return }
            let diff = DiffModel(shown.diff, name: shown.name, model: model)
            if let path = shown.path {
                Task { await showFile(path, line: shown.line, in: diff) }
            } else {
                showDiff(diff)
            }
            diffRequests?.didShowDiff()
        }
        .onChange(of: diffRequests?.historyToShow) {
            guard let file = diffRequests?.historyToShow else { return }
            showHistory(of: file)
            diffRequests?.didShowHistory()
        }
    }

    /// The sheets and alerts.
    private func dialogs<Content: View>(on screen: Content) -> some View {
        screen
        .sheet(item: $state.diffInfo) { item in
            DiffInfoView(diff: item.diff)
                .environment(\.openURL, followsReferences)
        }
        .sheet(item: Binding(get: { Likes.of(projectID).listed }, set: { Likes.of(projectID).listed = $0 })) { post in
            ReactionList(post: post, projectID: projectID)
        }
        .alert("Couldn’t Change the Like", isPresented: Binding(get: { Likes.of(projectID).errorMessage != nil },
                                                               set: { if !$0 { Likes.of(projectID).errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(Likes.of(projectID).errorMessage ?? "")
        }
        .alert("Couldn’t Refresh", isPresented: refreshAlertIsPresented, presenting: model.refreshError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    private var content: some View {
        document
        // Not its rows: that tracking cost scrolling.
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
                        Text("The filter leaves them out, or the project isn’t cloned yet: tap the cloud in the list of projects.")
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
            onOpen: { openPager(at: $0, anchor: $1) },
            onBarCollapsedChange: { isBarHidden = $0 },
            onDownloadFile: { model.download(file: $0) },
            downloadingFiles: model.downloadingFiles,
            folders: model.folderGroups,
            onNeedsSymbols: { model.needsSymbols(of: $0) },
            onOpenURL: { onOpen($0) },
            collapsed: .of(projectID),
            onShowCommit: { showBlameCommit($0, focus: $1) },
            textActions: codeTextActions,
            // New lists wait until it stops.
            onScrollingChange: { model.setListScrolling($0) },
            onShowInCodeLevel: nil
        )
        // The bar collapsing redraws this screen, not the list.
        .equatable()
        .id(model.collapseScope)  // another branch: a fresh list, at the same place
    }

    private static let screenSourceID = AnyHashable("codeScreen")

    private func openPager(at symbol: CodeSymbol, anchor: PageAnchor?) {
        cardPath = [.card(StackedCard(symbols: model.listSymbols, initialID: symbol.id, anchor: anchor))]
    }

    /// Opened from the list, or from results.
    private func cardView(_ card: StackedCard) -> some View {
        SymbolPager(
            symbols: card.symbols,
            initialID: card.initialID,
            startAnchor: { card.startAnchor(of: $0) ?? savedPlace(of: $0) },
            currentID: Binding(get: { card.currentID }, set: { card.currentID = $0 }),
            text: model.text(of:),
            onRefresh: { await model.refresh(file: $0) },
            symbolSearchTerm: { symbolSearchTerm(forSelection: $0) },
            onSearchSymbols: { searchInStack(for: $0) },
            onFindOccurrences: { findOccurrences(of: $0) },
            onOpenWholeFile: { openWholeFile(from: $0) },
            onLeave: { symbol, place in
                card.leftAnchors[symbol.id] = place
                if let path = wholeFilePath(of: symbol) { ReadingPositionStore.save(place, of: path, in: projectID) }
            },
            // The page's text starts where the symbol does.
            onComment: { symbol, range in
                // A diff page's text is the diff: the comment is on its lines.
                if let part = symbol.diff {
                    commentOnDiff(model.diffLines(in: range, of: part), of: part.path, isSelected: true)
                    return
                }
                commentOnSelection(NSRange(location: symbol.range.location + range.location, length: range.length),
                                   in: symbol.fileURL)
            },
            stackActions: stackActions
        )
    }

    private func savedPlace(of symbol: CodeSymbol) -> PageAnchor? {
        wholeFilePath(of: symbol).flatMap { ReadingPositionStore.position(of: $0, in: projectID) }
    }

    /// A whole file's page comes back where it was left. `nil` for any other page.
    private func wholeFilePath(of symbol: CodeSymbol) -> String? {
        symbol.kind == .file && symbol.diff == nil ? symbol.fileURL.path(under: model.collapseScope) : nil
    }

    /// Each keeps its own search and results, so coming back to it is instant.
    private func resultsView(_ search: StackSearch) -> some View {
        StackResultsView(search: search, text: Binding(get: { search.query }, set: { search.query = $0 }),
                         stackActions: stackActions,
                         onOpenURL: { url in
                             UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil,
                                                             for: nil)
                             onOpen(url)
                         },
                         onInfo: nil,
                         onOpenRecent: { openRecent($0) },
                         shownCount: shownCount(in: search.collapsed)) { symbols, query, bar in
            resultsList(symbols, query: query, bar: bar, collapsed: search.collapsed,
                        onNeedsSymbols: { model.needsSymbols(of: $0) },
                        onOpen: { openStackedCard(at: $0, anchor: $1, from: search) })
        }
    }

    private func diffView(_ diff: DiffModel) -> some View {
        StackResultsView(search: diff, text: nil, stackActions: stackActions, onOpenURL: nil,
                         onInfo: { state.diffInfo = CodeScreenState.DiffInfoItem(diff: diff) },
                         onOpenRecent: nil,
                         shownCount: shownCount(in: diff.collapsed)) { symbols, query, bar in
            resultsList(symbols, query: query, bar: bar, collapsed: diff.collapsed,
                        onNeedsSymbols: { diff.loadHunks(of: $0) },
                        onOpen: { openDiffCard(at: $0, anchor: $1, in: diff) })
        }
    }

    private func shownCount(in collapsed: CollapsedCodeStore) -> ([CodeSymbol]) -> Int {
        let scope = model.collapseScope
        return { results in results.filter { !collapsed.isHidden($0, scope: scope) }.count }
    }

    /// As code blocks, like the Code level's.
    private func resultsList(_ symbols: [CodeSymbol], query: String, bar: ResultsBar,
                             collapsed: CollapsedCodeStore,
                             onNeedsSymbols: @escaping (URL) -> Void,
                             onOpen open: @escaping (CodeSymbol, PageAnchor?) -> Void) -> some View {
        SymbolsView(
            symbols: symbols,
            query: query,
            scrollRequest: nil,
            initialID: { nil },
            onCenteredSymbolChange: { _ in },
            // Without it, scrolling up never brought the capsule back.
            isBarCollapsed: bar.isHidden,
            projectID: projectID,
            collapseScope: model.collapseScope,
            rootFolderName: model.title,
            onOpen: open,
            onBarCollapsedChange: bar.setHidden,
            onDownloadFile: { model.download(file: $0) },
            downloadingFiles: model.downloadingFiles,
            folders: nil,
            onNeedsSymbols: onNeedsSymbols,
            onOpenURL: { onOpen($0) },
            collapsed: collapsed,
            onShowCommit: { showBlameCommit($0, focus: $1) },
            textActions: codeTextActions,
            onScrollingChange: { _ in },
            onShowInCodeLevel: { showInCodeLevel($0) }
        )
        .equatable()
    }

    // MARK: The stack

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
        case .issue(let issue): (issue.title, issue.symbolImage)
        case .image(let image): (image.title, ImageModel.symbolName)
        case .find(let find): (find.title, find.symbolImage)
        }
    }

    private var stackActions: StackActions {
        StackActions(
            projectID: projectID,
            pages: stackPages.enumerated().map { index, page in
                let named = label(of: page)
                return FanItem(id: "page\(index)", title: named.title, symbolImage: named.image,
                               isCurrent: index == cardPath.count - 1, isFaded: index >= cardPath.count, action: { show(page) })
            },
            setAside: { setAsideStack() },
            close: { cardPath = [] },
            searchKinds: searchKinds,
            showInCodeLevel: { showInCodeLevel($0) },
            stacks: setAsideItems
        )
    }

    /// From a symbol's hold menu.
    private var codeTextActions: CodeTextActions {
        CodeTextActions(onFindOccurrences: { findOccurrences(of: $0) },
                        onComment: { range, file, text in commentOnCode(range, in: file, text: text, isSelected: false) },
                        onCommentOnDiff: { commentOnDiff($0.lines, of: $0.path, isSelected: false) })
    }

    /// The blamed file's card, at the line.
    private func showBlameCommit(_ id: String, focus: BlameFocus) {
        Task {
            guard let commit = try? await CloneStore.shared.commit(projectID: projectID, id: id) else { return }
            diffRequests?.showFile(focus.path, line: focus.line, of: commit)
        }
    }

    /// Back, or forward to one gone back from.
    private func show(_ page: CardRoute) {
        let pages = stackPages
        guard page != cardPath.last, let index = pages.firstIndex(of: page) else { return }
        for case .card(let card) in pages.prefix(through: index).dropFirst(cardPath.count) { card.startWhereLeft() }
        cardPath = Array(pages.prefix(through: index))
    }

    /// A diff, on top of the stack.
    private func showDiff(_ diff: DiffModel) {
        // The sheet it was chosen in closes.
        state.diffInfo = nil
        cardPath.append(.diff(diff))
    }

    /// A file's card alone, once the diff is read, its line in the middle of the screen. If it can't be read,
    /// or the filter leaves the file out: the diff's page, which says why.
    private func showFile(_ path: String, line: Int?, in diff: DiffModel) async {
        let under = cardPath
        await diff.loaded()
        guard cardPath == under else { return }  // something else was opened meanwhile
        guard let entry = diff.files.first(where: { $0.diff?.path == path || $0.diff?.oldPath == path }) else {
            return showDiff(diff)
        }
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        await openDiffFile(entry, in: diff, screenY: window?.bounds.midY ?? 160) { $0.newNumber == line }
    }

    private func showIssue(_ id: Int, known: Issue?, atEnd: Bool) {
        state.diffInfo = nil  // a link in it
        cardPath.append(.issue(IssueModel(id: id, issue: known, projectID: projectID, startsAtEnd: atEnd)))
    }

    private func issueView(_ issue: IssueModel) -> some View {
        IssuePage(model: issue, branches: ProjectBranches.of(projectID),
                  stackActions: stackActions)
    }

    private func imageView(_ image: ImageModel) -> some View {
        ImagePage(model: image, stackActions: stackActions)
    }

    /// `Reference`'s links open on top of the stack, others as ever.
    private var followsReferences: OpenURLAction {
        OpenURLAction { url in
            guard let reference = Reference(url) else { return .systemAction }
            follow(reference)
            return .handled
        }
    }

    private func follow(_ reference: Reference) {
        switch reference {
        case .issue(let id): showIssue(id, known: nil, atEnd: false)
        case .commit(let hash):
            Task {
                if let commit = try? await CloneStore.shared.commit(projectID: projectID, id: hash) {
                    diffRequests?.showCommit(commit)
                } else {
                    // Its page says why, and offers Fetch.
                    let diff = DiffSpec(source: .commit(hash))
                    diffRequests?.showDiff(diff, name: diff.name)
                }
            }
        case .image(let image, let post):
            cardPath.append(.image(ImageModel(url: image, post: post, projectID: projectID)))
        }
    }

    /// The file's page, at the hunk tapped, that line staying where it was on screen.
    private func openDiffCard(at symbol: CodeSymbol, anchor: PageAnchor?, in diff: DiffModel) {
        guard let part = symbol.diff, let entry = diff.files.first(where: { $0.diff?.path == part.path }) else { return }
        let line = part.lines.isEmpty ? nil : part.lines[min(anchor?.line ?? part.firstChange, part.lines.count - 1)]
        Task { await openDiffFile(entry, in: diff, screenY: anchor?.screenY ?? 160) { $0 == line } }
    }

    /// At the first line that's the one looked for, or its start.
    private func openDiffFile(_ entry: CodeSymbol, in diff: DiffModel, screenY: CGFloat,
                              at isPlace: (UnifiedDiff.Line) -> Bool) async {
        guard let part = entry.diff else { return }
        let under = cardPath
        let page = await DiffContents.page(of: part, projectID: projectID)
        guard cardPath == under else { return }  // something else was opened meanwhile
        let anchor = PageAnchor(line: page?.lines.firstIndex(where: isPlace) ?? 0, screenY: screenY)
        cardPath.append(.card(StackedCard(symbols: diff.files, initialID: entry.id, anchor: anchor)))
    }

    /// The symbol's file's card, on top of the stack, opened at the symbol.
    private func openWholeFile(from symbol: CodeSymbol) {
        guard let entry = model.listSymbols.first(where: { $0.kind == .file && $0.fileURL == symbol.fileURL })
        else { return }
        cardPath.append(.card(StackedCard(symbols: [entry], initialID: entry.id,
                                          anchor: PageAnchor(line: max(0, symbol.line - 1), screenY: 160))))
    }

    /// A search's results, on top of the stack.
    private func searchInStack(for query: String) {
        cardPath.append(.results(StackSearch(query: query, model: model)))
    }

    /// Each starts a new search, on top.
    private var searchKinds: [FanItem] {
        [FanItem(id: "symbols", title: String(localized: "Symbols"), symbolImage: "curlybraces",
                 action: { searchInStack(for: "") })]
            + FindKind.kinds(for: projectID).map { kind in
                FanItem(id: kind.rawValue, title: kind.title, symbolImage: kind.symbolImage,
                        action: { cardPath.append(.find(FindModel(kind: kind, query: "", file: nil, projectID: projectID))) })
            }
    }

    private func showHistory(of file: URL) {
        Task {
            guard let project = await model.findProject(),
                  let location = ProjectFileLocation.locate(file, in: [project]) else { return }
            cardPath.append(.find(FindModel(kind: .commit, query: "", file: location.path, projectID: projectID)))
        }
    }

    private func findView(_ find: FindModel) -> some View {
        FindPage(model: find, branches: ProjectBranches.of(projectID),
                 stackActions: stackActions, onOpenIssue: { showIssue($0, known: $1, atEnd: false) })
    }

    // MARK: Opened lately

    /// As it's left: by then its title has loaded.
    private func remember(_ page: CardRoute) {
        let recent = RecentPages.of(projectID)
        var hash: String?
        switch page {
        case .issue(let model): if let issue = model.issue { recent.add(.issue(issue)) }
        case .card(let card):
            let symbol = card.symbol
            if let part = symbol.diff {
                hash = part.sides?.commit
            } else if symbol.fileURL.path(under: model.collapseScope) != nil {  // not as another branch is checked out
                recent.addCard(self.page(for: symbol, at: card.leftAnchor))
            }
        case .diff(let diff):
            switch diff.spec.source {
            case .commit(let id): hash = id
            case .comparison(base: _, head: .branch(let name)): recent.add(.branch(name))
            case .comparison: break
            }
        case .results, .occurrences, .image, .find: break
        }
        guard let id = hash else { return }
        let projectID = projectID
        Task {
            if let commit = try? await CloneStore.shared.commit(projectID: projectID, id: id) { recent.add(.commit(commit)) }
        }
    }

    /// Where it was left.
    private func openRecent(_ page: SetAsidePage) {
        Task {
            await model.read([page.path.flatMap { URL(string: model.collapseScope + $0) }].compactMap { $0 })
            if let card = remadeCard(page, in: model.listSymbols) { cardPath.append(.card(card)) }
        }
    }

    // MARK: Stacks set aside

    private var setAside: SetAsideStore { SetAsideStore.of(projectID) }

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
        CollapsedCodeStore.of(projectID).reveal(entry, scope: model.collapseScope)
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
            case .issue(let issue):
                pages.append(SetAsidePage(kind: .issue, query: String(issue.id)))
            case .image(let image):
                let reference = Reference.image(image.url, post: image.post)
                pages.append(SetAsidePage(kind: .image, query: reference.url?.absoluteString))
            case .find(let find):
                pages.append(SetAsidePage(kind: .find, path: find.file, query: find.text, find: find.kind))
            }
        }
        let stack = SetAsideStack(id: UUID(), pages: pages, title: top.title, symbolImage: top.image)
        state.liveStacks[stack.id] = cardPath
        setAside.add(stack)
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
        setAside.remove(stack.id)
        _ = keepStack()  // the open one takes its place
        for page in path {
            switch page {
            case .card(let card): card.startWhereLeft()
            case .diff(let diff): diff.refilter()  // the filter may have changed since
            case .results, .occurrences, .issue, .image, .find: break
            }
        }
        cardPath = path
    }

    /// Its chip was slid off to the left.
    private func drop(_ stack: SetAsideStack) {
        state.liveStacks[stack.id] = nil
        setAside.remove(stack.id)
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
        for page in stack.pages {
            let route: CardRoute
            switch page.kind {
            case .card:
                guard let card = remadeCard(page, in: list) else { continue }
                route = .card(card)
            case .search:
                guard let query = page.query else { continue }
                if let diff = page.diff {
                    route = .diff(DiffModel(diff, name: query, model: model))
                } else {
                    route = .results(StackSearch(query: query, model: model))
                }
            case .occurrences:
                guard let query = page.query else { continue }
                route = .occurrences(occurrenceSearch(for: OccurrenceTerm(text: query, identifier: nil), over: path))
            case .issue:
                guard let id = page.query.flatMap({ Int($0) }) else { continue }
                route = .issue(IssueModel(id: id, issue: nil, projectID: projectID, startsAtEnd: false))
            case .image:
                guard case .image(let url, let post)? = page.query.flatMap({ URL(string: $0) }).flatMap({ Reference($0) })
                else { continue }
                route = .image(ImageModel(url: url, post: post, projectID: projectID))
            case .find:
                route = .find(FindModel(kind: page.find ?? .commit, query: page.query ?? "",
                                        file: page.path.map { $0.removingPercentEncoding ?? $0 }, projectID: projectID))
            }
            path.append(route)
        }
        return path.isEmpty ? nil : path
    }

    /// If its symbol's gone: its file's card. A diff's shows that file's changes.
    private func remadeCard(_ page: SetAsidePage, in list: [CodeSymbol]) -> StackedCard? {
        guard let path = page.path, let file = URL(string: model.collapseScope + path) else { return nil }
        if let part = page.part {
            let entry = CodeSymbol(id: 0, name: file.displayFileName, kind: .file, range: NSRange(location: 0, length: 0),
                                   line: 1, preview: "", fileURL: file, diff: part)
            return StackedCard(symbols: [entry], initialID: entry.id, anchor: page.anchor)
        }
        let inFile = list.filter { $0.fileURL == file }
        if let kept = page.symbol,
           let symbol = inFile.filter({ $0.kind.rawValue == kept.kind && $0.name == kept.name })
               .min(by: { abs($0.range.location - kept.location) < abs($1.range.location - kept.location) }) {
            return StackedCard(symbols: list, initialID: symbol.id, anchor: page.anchor)
        }
        guard let entry = inFile.first(where: { $0.kind == .file }) else { return nil }
        return StackedCard(symbols: list, initialID: entry.id, anchor: page.symbol == nil ? page.anchor : nil)
    }

    // MARK: Occurrences

    /// Where a word is used in the project's downloaded files that pass its filter. The pages highlight it.
    private func findOccurrences(of query: OccurrenceTerm) {
        let search = occurrenceSearch(for: query, over: cardPath)
        // Of its kind, if it was selected in code; any identifier of the name otherwise.
        let term = query.text
        if let identifier = query.identifier {
            highlights?.current = identifier
        } else if term.unicodeScalars.allSatisfy({ $0.value > 127 || Occurrences.isWordCharacter(unichar($0.value)) }) {
            highlights?.current = IdentifierHighlight(name: term, kind: nil, language: nil)
        }
        cardPath.append(.occurrences(search))
    }

    /// See `findOccurrences`. The top diff among `pages` has its own files.
    private func occurrenceSearch(for query: OccurrenceTerm, over pages: [CardRoute]) -> OccurrenceSearch {
        let all = OccurrenceFile.files(in: model.listSymbols), files = all.filter(\.entry.isDownloaded)
        let diff = pages.compactMap { if case .diff(let diff) = $0 { diff } else { nil } }.last
        return OccurrenceSearch(query: query, files: files, skippedFiles: all.count - files.count, diff: diff)
    }

    private func occurrencesView(_ search: OccurrenceSearch) -> some View {
        // The same page as a search's.
        StackResultsView(search: search, text: Binding(get: { search.query }, set: { search.query = $0 }),
                         stackActions: stackActions, onOpenURL: nil, onInfo: nil, onOpenRecent: nil,
                         shownCount: { _ in search.list.places.count }) { entries, query, bar in
            resultsList(entries, query: query, bar: bar, collapsed: search.collapsed,
                        onNeedsSymbols: { model.needsSymbols(of: $0) },
                        onOpen: { openOccurrence($0, anchor: $1, in: search.list) })
            .environment(\.codeMark, query)  // what it found, marked
        }
    }

    /// The symbol an occurrence is in (or the lines around it), at its line, paging through the others.
    /// A file's title opens the file.
    private func openOccurrence(_ symbol: CodeSymbol, anchor: PageAnchor?, in list: OccurrenceList) {
        guard let place = list.places[symbol.id] else {
            guard symbol.kind == .file else { return }
            cardPath.append(.card(StackedCard(symbols: [symbol], initialID: symbol.id, anchor: nil)))
            return
        }
        // A line tapped stays where it was on screen; otherwise it's a little way down.
        let screenY: CGFloat = 220
        let first = anchor.map { PageAnchor(line: place.line + $0.line, screenY: $0.screenY) }
            ?? PageAnchor(line: place.line, screenY: screenY)
        let others = list.pageLines.mapValues { PageAnchor(line: $0, screenY: screenY) }
        cardPath.append(.card(StackedCard(symbols: list.pages, initialID: place.page, anchor: first,
                                          pageAnchors: others)))
    }

    private func openStackedCard(at symbol: CodeSymbol, anchor: PageAnchor?, from search: StackSearch) {
        guard !search.results.isEmpty else { return }  // its text was cleared as it was tapped
        if let lines = search.lines { return openOccurrence(symbol, anchor: anchor, in: lines) }
        cardPath.append(.card(StackedCard(symbols: search.results, initialID: symbol.id, anchor: anchor)))
    }

    private func savedListSymbolID() -> Int? {
        ReadingPositionStore.symbolsPosition(for: projectID)?
            .symbolID(in: model.listSymbols, scope: model.collapseScope)
    }

    /// The symbol in the middle of the Code list, to come back to.
    private func saveListPosition(_ symbol: CodeSymbol) {
        ReadingPositionStore.saveSymbolsPosition(SymbolsPosition(symbol, scope: model.collapseScope),
                                                          for: projectID)
    }

    /// Full-screen and opaque.
    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
    }

    /// - Parameter level: its menu has the others.
    private func levelBar(from level: Screen, isMenuOpen: Binding<Bool>) -> some View {
        let symbolImage = ProjectInfo.symbolImage(forID: projectID)
        let levels: [(level: Screen, item: FanItem)] = [
            (.feed, FanItem(id: "feed", title: String(localized: "Feed"), symbolImage: FeedPage.symbolName,
                            action: { go(to: .feed) })),
            (.code, FanItem(id: "code", title: String(localized: "Code"), symbolImage: "chevron.left.forwardslash.chevron.right",
                            action: { go(to: .code) })),
            (.toDo, FanItem(id: "toDo", title: String(localized: "To Do"), symbolImage: ToDoPage.symbolName,
                            action: { go(to: .toDo) })),
        ]
        let viewItems: [[FanItem]] = switch level {
        case .feed: [feedItems + projectItems]
        case .code: [projectItems]
        default: []
        }
        let isTimeline = level == .feed && isTimelineTicked
        return StackCaption(symbolImage: symbolImage, title: model.title,
                            actions: StackActions(projectID: projectID, searchKinds: searchKinds, stacks: setAsideItems),
                            viewItems: viewItems, viewImage: isTimeline ? Self.timelineImage : "ellipsis",
                            isFiltered: isTimeline,
                            levels: levels.filter { $0.level != level }.map(\.item), isMenuOpen: isMenuOpen) {}
        .sheet(isPresented: $isFilteringFiles) { FilterSheet(projectID: projectID) }
    }

    private static let timelineImage = "calendar.day.timeline.left"

    private var feedItems: [FanItem] {
        [FanItem(id: "all", title: String(localized: "Full Timeline"), symbolImage: Self.timelineImage,
                 isTicked: isTimelineTicked, action: { isTimelineTicked.toggle() }),
         FanItem(id: "seen", title: String(localized: "Mark All as Seen"), symbolImage: "checkmark.circle",
                 action: { FeedPlace.of(projectID).markAllSeen() })]
    }

    /// For the whole project, whichever page shows.
    private var projectItems: [FanItem] {
        var items = [FanItem(id: "files", title: String(localized: "Filter Files…"), symbolImage: "line.3.horizontal.decrease.circle",
                             action: { isFilteringFiles = true })]
        if GitDownloads.shared.downloads[projectID] == nil, let clone = ProjectBranches.of(projectID).clone,
           CloneIndex.shared.isRepository(clone) {
            items.append(FanItem(id: "pull", title: String(localized: "Pull"), symbolImage: "arrow.down.circle",
                                 action: { GitDownloads.shared.pull(projectID: projectID) }))
        }
        return items
    }

    /// The latest on top (a flick opens it).
    private var setAsideItems: [FanItem] {
        let stacks = setAside.stacks
        let latest = stacks.last?.id
        return stacks.map { stack in
            FanItem(id: stack.id.uuidString, title: stack.title, symbolImage: stack.symbolImage,
                    isFlicked: stack.id == latest, action: { reopen(stack) },
                    onClose: { drop(stack) })
        }
    }

    private func symbolSearchTerm(forSelection selection: String) -> String? {
        SymbolSearch.query(fromSelection: selection)
    }

    /// On lines of a diff. Added at the end of the review, which opens.
    private func commentOnDiff(_ lines: [UnifiedDiff.Line], of path: String, isSelected: Bool) {
        guard !lines.isEmpty else { return }
        ReviewDraft.of(projectID).add(ReviewText.diffBlock(for: lines, of: path, isSelected: isSelected))
    }

    /// On what's selected on a page.
    private func commentOnSelection(_ range: NSRange, in file: URL) {
        guard let text = model.fullText(of: file)?.string as NSString?, NSMaxRange(range) <= text.length else { return }
        // Several lines are quoted whole, wherever in them the selection starts and ends.
        let lines = ReviewText.lines(of: range, in: text)
        commentOnCode(lines.end > lines.start ? text.lineRange(for: range) : range, in: file, text: text, isSelected: true)
    }

    /// - Parameter text: the file's.
    private func commentOnCode(_ range: NSRange, in file: URL, text: NSString, isSelected: Bool) {
        guard range.length > 0, NSMaxRange(range) <= text.length else { return }
        Task {
            guard let project = await model.findProject(),
                  let location = ProjectFileLocation.locate(file, in: [project]) else { return }
            let selection = ReviewSelection(
                path: location.path, startLine: ReviewText.lineNumber(at: range.location, in: text),
                code: text.substring(with: range), language: ReviewText.language(for: file), isSelected: isSelected
            )
            ReviewDraft.of(projectID).add(ReviewText.codeBlock(for: selection))
        }
    }

    private var refreshAlertIsPresented: Binding<Bool> {
        Binding(
            get: { model.refreshError != nil },
            set: { if !$0 { model.refreshError = nil } }
        )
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
