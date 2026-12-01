import SwiftUI
import UIKit

/// The open file and its project, with a Safari-style bar and the Photos-style selector at the
/// bottom, which switches between the levels (`ViewMode`): the project's files, then its symbols
/// as rows, as cards, and as whole code. A file's own page (tap its entry) is the whole file.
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
    /// An album chosen in the Project tab.
    let onOpenAlbum: @MainActor (UUID) -> Void
    /// The Project tab's project row: the whole project (out of an album).
    let onShowProject: @MainActor () -> Void
    /// A file that couldn't be read, closed (see `BrowserView.closeFile`).
    let onCloseFile: @MainActor () -> Void
    @Binding var mode: ViewMode
    /// The project chosen in the sidebar ("" for Files), shown in Project mode.
    let projectID: String
    /// Just opened: the list starts at the file's own entry, not where it was left.
    let opensAtFile: Bool
    /// The album chosen in the sidebar: the levels show only what's in it (when it's of the
    /// open file's project).
    let albumID: UUID?

    /// The cards and search results pushed over the Code level (`CardRoute`).
    @Binding var cardPath: [CardRoute]
    /// The cards in `cardPath`. Ones no longer in it are dropped when the next card opens (not
    /// when they close: they're still on screen while they zoom away).
    @State private var stackedCards: [UUID: StackedCard] = [:]
    /// The occurrences pages in `cardPath`.
    @State private var stackedOccurrences: [UUID: OccurrenceSearch] = [:]
    /// The identifier highlighted on pages: Occurrences highlights what it looks for.
    @Environment(HighlightState.self) private var highlights: HighlightState?
    /// The search results pages in `cardPath`, each with its own search (like Occurrences').
    @State private var stackedSearches: [UUID: StackSearch] = [:]
    /// Tapping the bar shows Project with a search field, like Safari's start page (`mode` is
    /// `.project` while it's open): the first letters typed open a results page, as Search on
    /// a card does, the typing going on in its field.
    @State private var browseQuery = ""
    /// The symbol on screen in each card.
    @State private var cardPlaces = CardPlaces()
    /// The stack's symbols, in a sheet (tap a page's stack icon).
    @State private var isShowingStack = false
    /// The card to go back to once that sheet has gone (a symbol tapped in it).
    @State private var stackJump: CardRoute?
    /// A commit tapped in the blame (the peek's second stop): its files and diffs, in a sheet.
    @State private var blameCommit: BlameCommit?

    private struct BlameCommit: Identifiable {
        let projectID: String
        let commit: GitCommit
        /// The file and line the blame was tapped on: first in the list, its diff opening there.
        var focus: BlameFocus? = nil
        var id: String { commit.id }
    }

    /// A branch's comparison with the checkout (its name typed in a search, then Return).
    @State private var branchComparison: BranchComparison?
    /// A comparison's diff album's commits (the bar's Show Commits).
    @State private var albumCommits: AlbumCommits?

    private struct AlbumCommits: Identifiable {
        let projectID: String
        let comparison: GitComparison
        var id: String { comparison.title }
    }

    private struct BranchComparison: Identifiable {
        let projectID: String
        let branch: String
        var id: String { branch }
    }

    /// What's folded in that sheet: its own, not the Code level's.
    @State private var stackSheetFolds = CollapsedCodeStore.temporary()
    /// Brings a symbol into view in the Code list (the open file's entry, chosen in Project).
    @State private var listScrollRequest: SymbolScrollRequest?
    /// The file whose info and history are showing (Show History in the Code level's menu).
    @State private var historyFile: HistoryFile?
    /// Pull or Load More History failed, for a diff album.
    @State private var diffAlbumError: String?
    @State private var historyDetent: PresentationDetent = .large
    /// Delete Album chosen in the bar's menu, waiting to be confirmed.
    @State private var albumToDelete: Album?
    /// The albums page (swiped up from the bar): open or not, and how far it's dragged. Its own
    /// object, read only by the page, so dragging it doesn't redraw this whole screen.
    @State private var albumsPageState = AlbumsPageState()
    /// The code following the bar swiped sideways (read only by its offset).
    @State private var albumSlide = AlbumSlideState()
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
    }

    private struct HistoryFile: Identifiable {
        let url: URL
        /// The symbol it was asked from (`nil`: a file's title), for Open Whole File.
        var symbol: CodeSymbol? = nil
        var id: URL { url }
    }
    /// The list hasn't started yet: when `opensAtFile`, it starts at the file's own entry.
    @State private var startsAtFile: Bool
    /// Project has been shown at least once (it's kept from then on).
    @State private var hasShownProject = false
    /// The project chosen in the sidebar, for the bar in Project mode (`nil` for Files).
    @State private var project: ProjectInfo?
    /// The review that Comment adds to.
    @Environment(ReviewDraft.self) private var review
    @AppStorage("reviewFormat") private var reviewFormat: ReviewFormat = .compact
    /// The code font: when it changes, the pages' text is styled again.
    @Environment(\.codeTextStyle) private var codeTextStyle
    @Environment(AlbumNaming.self) private var albumNaming: AlbumNaming?

    init(url: URL, mode: Binding<ViewMode>, projectID: String, opensAtFile: Bool = false, albumID: UUID? = nil,
         cardPath: Binding<[CardRoute]>, isEditingAddress: Binding<Bool>, rejectedAddress: String? = nil,
         onOpen: @escaping @MainActor (URL) -> Void, onPasteAndGo: @escaping @MainActor () -> Void,
         onOpenAlbum: @escaping @MainActor (UUID) -> Void = { _ in },
         onShowProject: @escaping @MainActor () -> Void = {},
         onCloseFile: @escaping @MainActor () -> Void = {},
         store: DocumentStore = .shared) {
        _model = State(initialValue: CodeDocumentModel(url: url, store: store))
        _mode = mode
        _cardPath = cardPath
        self.projectID = projectID
        self.opensAtFile = opensAtFile
        self.albumID = albumID
        _startsAtFile = State(initialValue: opensAtFile)
        _isEditingAddress = isEditingAddress
        self.rejectedAddress = rejectedAddress
        self.onOpen = onOpen
        self.onPasteAndGo = onPasteAndGo
        self.onOpenAlbum = onOpenAlbum
        self.onShowProject = onShowProject
        self.onCloseFile = onCloseFile
    }

    // In parts: as one chain of modifiers it was too much for the compiler to type-check.
    var body: some View {
        dialogs(on: events(on: screen))
    }

    /// The code, the albums page and the bar.
    private var screen: some View {
        ZStack(alignment: .bottom) {
            // Behind the code as it slides aside with the bar.
            Color(uiColor: RawTextStyle.backgroundColor)
                .ignoresSafeArea()
            content
                .modifier(AlbumSlide(state: albumSlide))
            // Under the bar: swiped up, the bar itself rises, the page hanging from it.
            albumsPage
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
                .modifier(AlbumsBarLift(state: albumsPageState))
        }
        .animation(.smooth(duration: 0.25), value: areStacksFanned)
        .overlay(alignment: .top) { StatusBarBackdrop() }
        .toolbar(.hidden, for: .navigationBar)
    }

    /// What the screen follows: loading, the mode, the album, the search typed in the bar, and
    /// the stack's pages.
    private func events<Content: View>(on screen: Content) -> some View {
        screen
        .task { await model.load() }
        .task(id: projectID) {
            project = projectID.isEmpty ? nil : await ProjectStore.shared.project(id: projectID)
        }
        .onChange(of: mode) { old, _ in
            model.setBarCollapsed(false)
            if mode != .project { browseQuery = "" }
            // Back from Project, where the filter may have changed: index again if it did.
            if mode.showsSymbols, model.symbolIndex.isReady { model.loadProjectSymbols() }
            // …and a diff's page shows the files it lets through now.
            if mode.showsSymbols { for search in stackedSearches.values { search.refilter() } }
            // …and where files may have been added to the album.
            if old == .project, mode.showsSymbols { model.refreshAlbumFiles() }
        }
        .onChange(of: AlbumStore.shared.album(id: albumID), initial: true) { _, album in
            model.show(album: album)
        }
        // Swiped to another album: its code slides in.
        .onChange(of: model.activeAlbum?.id) { albumSlide.albumChanged() }

        .modifier(FollowsCloneChanges(model: model))
        .onChange(of: AlbumStore.shared.downloadCount) { model.refreshAlbumFiles() }
        .onChange(of: mode, initial: true) {
            if mode == .project { hasShownProject = true }
        }
        // The levels list the whole project, so its files are indexed right away.
        .onChange(of: model.symbolIndex.isReady, initial: true) {
            guard model.symbolIndex.isReady else { return }
            model.loadProjectSymbols()
            // A stack whose album came back before its symbols were read.
            if let stack = pendingReopen {
                pendingReopen = nil
                reopen(stack)
            }
        }
        .onChange(of: codeTextStyle) { Task { await model.restyle() } }
        // Show Diff, in a commit's or a comparison's files (perhaps in a sheet over Project).
        .onChange(of: albumNaming?.diffToShow?.id) {
            guard let shown = albumNaming?.diffToShow else { return }
            showDiff(shown)
            albumNaming?.didShowDiff()
        }
        .onChange(of: browseQuery) { _, query in
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            // An address being typed (or pasted) stays here, for Return.
            guard !text.isEmpty, !Self.mayBeAddress(text) else { return }
            browseQuery = ""
            searchFromBar(query)
        }
        .navigationDestination(for: CardRoute.self) { route in
            switch route {
            case .card(let id):
                if let card = stackedCards[id] { cardView(card, id: id, route: route) }
            case .results(let id):
                if let search = stackedSearches[id] { resultsView(search, route: route) }
            case .occurrences(let id):
                if let search = stackedOccurrences[id] { occurrencesView(search, route: route) }
            }
        }
    }

    /// The sheets, the confirmation and the alerts over it.
    private func dialogs<Content: View>(on screen: Content) -> some View {
        screen
        .sheet(isPresented: $isShowingStack, onDismiss: {
            if let jump = stackJump {
                stackJump = nil
                goBack(to: jump)
            }
        }) {
            stackSheet
        }
        .sheet(item: $blameCommit) { item in
            NavigationStack {
                CommitFilesView(projectID: item.projectID, commit: item.commit, focus: item.focus)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { blameCommit = nil }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $albumCommits) { item in
            NavigationStack {
                ComparisonCommitsView(projectID: item.projectID, comparison: item.comparison)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { albumCommits = nil }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $branchComparison) { item in
            NavigationStack {
                CompareView(projectID: item.projectID, base: .checkedOut, head: .branch(item.branch))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { branchComparison = nil }
                        }
                    }
            }
        }
        .sheet(item: $historyFile) { file in
            // All the way up, for the history: it can be pulled down to half.
            FileInfoView(url: file.url, onOpenWholeFile: file.symbol.map { symbol in { openWholeFile(from: symbol) } })
                .presentationDetents([.medium, .large], selection: $historyDetent)
                .presentationDragIndicator(.visible)
        }
        // Delete Album in the bar's menu: asked first, like Photos.
        .confirmationDialog(albumToDeleteTitle, isPresented: isAskingToDeleteAlbum,
                            titleVisibility: .visible, presenting: albumToDelete) { album in
            Button("Delete Album", role: .destructive) { delete(album) }
        } message: { _ in
            Text("What’s in it stays in the project.")
        }
        .alert("Couldn’t Refresh", isPresented: refreshAlertIsPresented, presenting: model.refreshError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert("Couldn’t Download", isPresented: isShowingDiffAlbumError, presenting: diffAlbumError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    /// Pulled or fetched in Project: the open file, the project's files and the album shown
    /// (a diff album too) as the clone has them now.
    private struct FollowsCloneChanges: ViewModifier {
        let model: CodeDocumentModel

        func body(content: Content) -> some View {
            let projectID = model.symbolsProjectID ?? ""
            content
                .onChange(of: CloneChanges.shared.pulls[projectID]) { Task { await model.clonePulled() } }
                .onChange(of: CloneChanges.shared.fetches[projectID]) { model.cloneFetched() }
                // Another branch checked out in a local folder: the same addresses, new files.
                // (A GitHub project's open file moves to the new branch's address instead.)
                .onChange(of: CloneChanges.shared.switches[projectID]) { _, change in
                    if let change, change.oldPrefix == change.newPrefix { Task { await model.clonePulled() } }
                }
        }
    }

    private var albumToDeleteTitle: String {
        albumToDelete.map { "Delete “\($0.name)”?" } ?? ""
    }

    private var isAskingToDeleteAlbum: Binding<Bool> {
        Binding(get: { albumToDelete != nil }, set: { if !$0 { albumToDelete = nil } })
    }

    private var isShowingDiffAlbumError: Binding<Bool> {
        Binding(get: { diffAlbumError != nil }, set: { if !$0 { diffAlbumError = nil } })
    }

    private var content: some View {
        ZStack {
            document
                .accessibilityHidden(mode == .project)
            // Project lists files, so it doesn't depend on this file loading (or failing with a 404).
            // Built on first use, then kept (hidden) like the symbols, so switching back is
            // instant: it doesn't read and group the project's files again.
            if hasShownProject {
                let isShowingProject = mode == .project
                ProjectView(projectID: projectID, currentURL: model.url, isActive: isShowingProject,
                            currentAlbumID: albumID, onOpenAlbum: onOpenAlbum,
                            onShowProject: onShowProject) { url in
                    open(url)
                }
                .equatable()  // hidden, its big list mustn't redraw each time this screen does
                .opacity(isShowingProject ? 1 : 0)
                .allowsHitTesting(isShowingProject)
                .accessibilityHidden(!isShowingProject)
            }
        }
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
            // Kept alive while Project covers it, so it keeps its exact scroll position.
            symbols
                .opacity(mode.showsSymbols ? 1 : 0)
                .allowsHitTesting(mode.showsSymbols)
                .accessibilityHidden(!mode.showsSymbols)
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
        // Not a diff album: its cards come once it's compared (the list's overlay says so meanwhile).
        case .ready where model.activeAlbum != nil && model.activeAlbum?.diff == nil && model.albumSymbols.isEmpty:
            placeholder {
                ContentUnavailableView(
                    model.activeAlbum?.name ?? "",
                    systemImage: "rectangle.stack",
                    description: Text("Nothing in this album yet. To add a symbol or a file, touch and hold it, then choose Add to Album; on a page, select lines.")
                )
            }
        case .ready:
            // The list's own place, fixed as it's made: a list on its way out (the album just
            // switched) saved its middle card as the new album's place, so coming back to that
            // album found no such card and started at the top.
            let place = listPlace
            SymbolsView(
                symbols: model.listSymbols,
                query: "",
                isActive: mode.showsSymbols,
                ownText: ownText,
                scrollRequest: listScrollRequest,
                initialID: { savedListSymbolID() },
                onCenteredSymbolChange: { saveListPosition($0, at: place) },
                isBarCollapsed: { model.isBarCollapsed },
                barTapCount: model.barTapCount,
                openFile: model.url,
                collapseScope: model.collapseScope,
                rootFolderName: model.symbolsProjectTitle ?? model.fileName,
                onOpen: { openPager(at: $0, anchor: nil) },
                onOpenAt: { openPager(at: $0, anchor: $1) },
                onBarCollapsedChange: { model.setBarCollapsed($0) },
                albumContext: albumContext,
                onShowHistory: { url, symbol in
                    historyDetent = .large
                    historyFile = HistoryFile(url: url, symbol: symbol)
                },
                onDownloadFile: { model.download(file: $0) },
                downloadingFiles: model.downloadingFiles,
                // The whole project's list shows its folders; an album's is as you made it.
                folders: model.activeAlbum == nil ? model.folderGroups : nil,
                onNeedsSymbols: { model.needsSymbols(of: $0) },
                onOpenURL: { onOpen($0) },
                // Each album folds on its own (the whole project's are the shared ones).
                collapsed: CollapsedCodeStore.forAlbum(model.activeAlbum?.id),
                onShowCommit: { showBlameCommit(projectID: $0, id: $1, focus: $2) },
                showsWholeFiles: true,
                textActions: codeTextActions(from: nil),
                // New lists (the project's symbols being read) wait until it stops.
                onScrollingChange: { model.setListScrolling($0) }
            )
            // The bar collapsing redraws this screen, not the list.
            .equatable()
            // A diff album that can't show its cards yet says why, over the empty list.
            .overlay { diffAlbumNote }
            // A fresh list for each album, and once the project's files are in, when the open file
            // showed alone before them (the list finds its symbol by name). Searches go on results pages: this list is never filtered.
            .id([model.activeAlbum?.id.uuidString ?? "", model.projectSymbolsLoaded ? "project" : "file"])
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
        if let diff = symbol.diff { return openDiffPage(at: symbol, diff, anchor: anchor) }
        let id = UUID()
        // Where its code was tapped, the page opens at those lines and fades in over them
        // (zooming from the whole screen) instead of zooming from the middle.
        stackedCards = [id: StackedCard(symbols: model.listSymbols,
                                        initialID: symbol.id, anchor: anchor,
                                        zoomSource: anchor == nil ? AnyHashable(symbol.id) : Self.screenSourceID,
                                        depth: 1)]
        closeSearches()
        cardPlaces.current = [:]
        cardPath = [.card(id)]
    }

    /// A diff album's card: its file's whole diff, full screen, at the hunk (at the line tapped,
    /// where it was on screen), paging through the album's other files.
    private func openDiffPage(at symbol: CodeSymbol, _ diff: DiffPart, anchor: PageAnchor?) {
        let files = model.listSymbols.filter { $0.kind == .file && $0.diff != nil }
        guard let entry = files.first(where: { $0.diff?.path == diff.path }) else { return }
        let line = symbol.kind == .hunk ? diff.wholeDiffLine(of: anchor?.line ?? diff.firstChange) : 0
        let id = UUID()
        stackedCards = [id: StackedCard(symbols: files, initialID: entry.id,
                                        anchor: PageAnchor(line: line, screenY: anchor?.screenY ?? 160),
                                        zoomSource: anchor == nil ? AnyHashable(symbol.id) : Self.screenSourceID,
                                        depth: 1)]
        closeSearches()
        cardPlaces.current = [:]
        cardPath = [.card(id)]
    }

    /// A diff album that can't show its cards (yet): comparing, a side isn't downloaded (Pull
    /// it), its history is too short, or no changes.
    @ViewBuilder
    private var diffAlbumNote: some View {
        if let state = model.diffAlbumState {
            Group {
                switch state {
                case .loading:
                    ProgressView("Comparing…")
                case .notDownloaded(let side):
                    ContentUnavailableView {
                        Label("“\(side)” Isn’t Downloaded", systemImage: "icloud.and.arrow.down")
                    } description: {
                        Text("This album compares it as the clone has it. Pull downloads its latest commit (nothing is checked out).")
                    } actions: {
                        Button("Pull \(side)") { Task { await runDiffAlbumAction { try await model.pullDiffAlbumSide(side) } } }
                            .buttonStyle(.borderedProminent)
                    }
                case .historyTooShort:
                    ContentUnavailableView {
                        Label("Where They Split Isn’t Downloaded", systemImage: "clock.arrow.circlepath")
                    } description: {
                        Text("The clone’s history doesn’t go back far enough to compare them.")
                    } actions: {
                        Button("Load More History") {
                            Task { await runDiffAlbumAction { try await model.loadMoreDiffAlbumHistory() } }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .failed(let message):
                    ContentUnavailableView("Couldn’t Show the Changes", systemImage: "exclamationmark.triangle",
                                           description: Text(message))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
        } else if model.activeAlbum?.diff != nil, model.listSymbols.isEmpty {
            ContentUnavailableView("No Changes", systemImage: "checkmark",
                                   description: Text("The two sides have the same files now."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    /// Pull or Load More History for the diff album, its error shown if it fails.
    private func runDiffAlbumAction(_ action: @escaping @MainActor () async throws -> Void) async {
        do {
            try await action()
        } catch {
            if !Task.isCancelled { diffAlbumError = error.localizedDescription }
        }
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
            albumMenu: albumMenuAction,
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
                                onOpenMatch: { open($0) },
                                shownCount: { results in
                                    results.filter { !search.collapsed.isHidden($0, openFile: openFile, scope: scope) }.count
                                }) { symbols, query, bar in
            resultsList(search, symbols: symbols, query: query, bar: bar)
        }
        // Its cards zoom out of it; it zooms out of (and back into) its card.
        .matchedTransitionSource(id: AnyHashable(route), in: pagerNamespace)
        .navigationTransition(.zoom(sourceID: search.source, in: pagerNamespace))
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
            albumContext: albumContext,
            onShowHistory: { url, symbol in
                historyDetent = .large
                historyFile = HistoryFile(url: url, symbol: symbol)
            },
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

    // MARK: The stack's symbols

    /// Each card's symbol as it is now, and each search or Occurrences page's results, bottom
    /// page first, with the page to go back to (the topmost one showing it, when two show the
    /// same symbol).
    private func stackedSymbols() -> [(symbol: CodeSymbol, card: CardRoute)] {
        var result: [(symbol: CodeSymbol, card: CardRoute)] = []
        var places: [Int: Int] = [:]
        func add(_ symbol: CodeSymbol, _ route: CardRoute) {
            if let place = places[symbol.id] {
                result[place].card = route
            } else {
                places[symbol.id] = result.count
                result.append((symbol, route))
            }
        }
        for route in cardPath {
            switch route {
            case .card(let id):
                guard let card = stackedCards[id] else { continue }
                let current = cardPlaces.current[id] ?? card.initialID
                if let symbol = card.symbols.first(where: { $0.id == current }) { add(symbol, route) }
            // A search or Occurrences page: what it found (tap one to go back to the page).
            case .results(let id):
                for symbol in stackedSearches[id]?.results ?? [] { add(symbol, route) }
            case .occurrences(let id):
                for symbol in stackedOccurrences[id]?.results ?? [] { add(symbol, route) }
            }
        }
        return result
    }

    /// A page's number in the stack: the cards up to it (searches and Occurrences pages don't
    /// count). A results page's is the cards under it.
    private func stackNumber(of route: CardRoute) -> Int {
        let index = cardPath.firstIndex(of: route) ?? cardPath.count - 1
        return cardPath.prefix(index + 1).filter { if case .card = $0 { true } else { false } }.count
    }

    /// A page's stack icon: tap for the stack's symbols, touch and hold to add them to an album.
    private var stackActions: StackActions {
        let openFile = model.url
        return StackActions(
            show: {
                // Its symbols start collapsed to their titles, a list to choose from.
                let folds = CollapsedCodeStore.temporary()
                folds.setAllCollapsed(true, scope: model.collapseScope)
                stackSheetFolds = folds
                isShowingStack = true
            },
            albumItems: { stackedSymbols().map { AlbumItem($0.symbol, openFile: openFile) } },
            albumContext: albumContext,
            // The stack becomes the album: every page closes, and the Code level shows it.
            onAddedToAlbum: { id in
                stackJump = nil
                isShowingStack = false
                cardPath = []
                onOpenAlbum(id)
            },
            setAside: { setAsideStack() },
            // Every page closes, back to the Code level (nothing kept).
            close: { cardPath = [] },
            search: { searchInStack(for: "", from: cardPath.last, startsEditing: true) },
            showInCodeLevel: { showInCodeLevel($0) }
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

    /// The stack's symbols, as code blocks: tap one to go back to its card.
    private var stackSheet: some View {
        let entries = stackedSymbols()
        let cards = Dictionary(entries.map { ($0.symbol.id, $0.card) }, uniquingKeysWith: { $1 })
        let jump: @MainActor (CodeSymbol) -> Void = { symbol in
            stackJump = cards[symbol.id]
            isShowingStack = false
        }
        return StackSheet(actions: stackActions) {
            SymbolsView(
                symbols: entries.map(\.symbol),
                query: "",
                isActive: true,
                ownText: ownText,
                scrollRequest: nil,
                onCenteredSymbolChange: { _ in },
                isBarCollapsed: { false },
                barTapCount: 0,
                openFile: model.url,
                collapseScope: model.collapseScope,
                rootFolderName: model.symbolsProjectTitle ?? model.fileName,
                onOpen: jump,
                onOpenAt: { symbol, _ in jump(symbol) },
                onBarCollapsedChange: { _ in },
                downloadingFiles: model.downloadingFiles,
                onNeedsSymbols: { model.needsSymbols(of: $0) },
                collapsed: stackSheetFolds
            )
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// What's typed (pasted, like a pull request's branch or a commit from a log) is exactly:
    /// a cloned project's branch (any the remote has, downloaded or not), or a commit's hash (or
    /// the start of one) that the clone has, or GitHub for a Web project.
    private func exactMatch(_ text: String) async -> ExactMatch? {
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
    /// branch, or the commit's files.
    private func open(_ match: ExactMatch) {
        guard let projectID = model.symbolsProjectID else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        switch match {
        case .branch(let name): branchComparison = BranchComparison(projectID: projectID, branch: name)
        case .commit(let commit): blameCommit = BlameCommit(projectID: projectID, commit: commit)
        }
    }

    /// A commit tapped in the blame: looked up in the clone, then shown.
    private func showBlameCommit(projectID: String, id: String, focus: BlameFocus?) {
        Task {
            guard let commit = try? await CloneStore.shared.commit(projectID: projectID, id: id) else { return }
            blameCommit = BlameCommit(projectID: projectID, commit: commit, focus: focus)
        }
    }

    /// Back to a card of the stack: everything above it closes.
    private func goBack(to card: CardRoute) {
        guard let index = cardPath.firstIndex(of: card), index < cardPath.count - 1 else { return }
        cardPath = Array(cardPath.prefix(through: index))
    }

    /// The bar's search (over Project): a results page, the first in the stack, a card like
    /// Occurrences': it zooms out of the screen, its field focused with what was typed, and a
    /// swipe down or a pinch closes it back to the code. (Pushed without its zoom, it had no
    /// zoom to close with either.)
    private func searchFromBar(_ query: String) {
        let search = StackSearch(query: query, source: Self.screenSourceID, startsEditing: true, model: model)
        stackedCards = [:]
        closeSearches()
        stackedSearches = [search.id: search]
        // The keyboard stays up: the bar's field hands it over to the page's.
        KeyboardHandOff.hold()
        cardPath = [.results(search.id)]
        // Under it, the Code level it was searched from (not Project, whose field it was typed
        // in): closing it goes back to the code, as Occurrences' page does.
        mode = .code
    }

    /// A diff (Show Diff, in a commit's or a comparison's files): a page of its own, the first
    /// in the stack, its hunks folded by file. Searches and cards go on top of it, as on any page.
    private func showDiff(_ shown: AlbumNaming.DiffToShow) {
        // The sheet it was chosen in (a branch's comparison, a commit's files) closes.
        branchComparison = nil
        blameCommit = nil
        albumCommits = nil
        historyFile = nil
        let search = StackSearch(query: shown.name, source: Self.screenSourceID, diff: shown.diff, model: model)
        stackedCards = [:]
        closeSearches()
        stackedSearches = [search.id: search]
        cardPath = [.results(search.id)]
        mode = .code
    }

    /// The start of an https:// (or http://) address, or one.
    private static func mayBeAddress(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["https://", "http://"].contains { $0.hasPrefix(lower) || lower.hasPrefix($0) }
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

    /// Cards and results pages that have closed since are gone for good. (Not as they close:
    /// they're still on screen while they zoom away.)
    private func pruneStack() {
        stackedCards = stackedCards.filter { cardPath.contains(.card($0.key)) }
        for (id, search) in stackedSearches where !cardPath.contains(.results(id)) {
            if !isSetAside(.results(id)) { search.cancel() }
            stackedSearches[id] = nil
        }
        for (id, search) in stackedOccurrences where !cardPath.contains(.occurrences(id)) {
            if !isSetAside(.occurrences(id)) { search.cancel() }
            stackedOccurrences[id] = nil
        }
    }

    // MARK: Stacks set aside

    /// Where the stacks set aside belong: the album shown, or the project as a whole (outside
    /// projects, the open file).
    private var setAsidePlace: String {
        if let album = model.activeAlbum { return "album:" + album.id.uuidString }
        return "project:" + (model.symbolsProjectID ?? model.url.absoluteString)
    }

    /// Sets the open stack aside: it closes (back to the Code level), and the chip over the bar
    /// brings it back, each card on the symbol it was on.
    private func setAsideStack() {
        guard keepStack() != nil else { return }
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
        mode = .code
        guard let entry else { return }
        let openFile = model.url, scope = model.collapseScope
        CollapsedCodeStore.forAlbum(model.activeAlbum?.id).reveal(entry, openFile: openFile, scope: scope)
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
                guard let card = stackedCards[id] else { continue }
                let current = cardPlaces.current[id] ?? card.initialID
                // Back on the symbol it was on (where it was tapped, if it's still that one).
                live.cards[id] = StackedCard(symbols: card.symbols, initialID: current,
                                             anchor: current == card.initialID ? card.anchor : nil,
                                             zoomSource: card.zoomSource, depth: card.depth,
                                             pageAnchors: card.pageAnchors)
                let symbol = card.symbols.first { $0.id == current }
                pages.append(SetAsidePage(kind: .card, item: symbol.map { AlbumItem($0, openFile: model.url) }))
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
        cardPath = live.path
    }

    /// A stack set aside, thrown away (swiped off its chip).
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
                live.cards[id] = StackedCard(symbols: symbols, initialID: symbol.id, anchor: nil,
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
            }
            live.path.append(route)
            source = AnyHashable(route)
        }
        return live.path.isEmpty ? nil : live
    }

    /// The symbol an album item is now (as an album finds it).
    private func symbol(for item: AlbumItem, in all: [CodeSymbol]) -> CodeSymbol? {
        var texts: [URL: NSString] = [:]
        if case .lines(let lines) = item,
           let text = model.fullText(of: lines.file == model.url ? nil : lines.file) {
            texts[lines.file] = text.string as NSString
        }
        let album = Album(name: "", projectID: "", items: [item])
        return AlbumContents.symbols(of: album, in: all, openFile: model.url, texts: texts).first
    }

    // MARK: Occurrences

    /// Occurrences on a card: where the selection is used, as a whole word, in the project's
    /// downloaded files that pass its filter (in the album shown, if any), on a page over the card. The pages highlight it.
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

    /// Occurrences of `query` in the project's downloaded files (see `findOccurrences`), or in
    /// what the album shown has: its whole files, and in its other files only its symbols' and
    /// lines' code (a diff album: its changes' own lines).
    private func occurrenceSearch(for query: OccurrenceTerm, source: AnyHashable) -> OccurrenceSearch {
        // A diff album: in its changes themselves (both sides), not the checkout's files.
        if model.activeAlbum?.diff != nil {
            return OccurrenceSearch(query: query, source: source, diffCards: model.listSymbols)
        }
        var whole: Set<URL> = []
        var parts: [URL: [NSRange]] = [:]
        if model.activeAlbum != nil {
            for entry in model.listSymbols {
                let file = entry.fileURL ?? model.url
                if entry.kind == .file {
                    whole.insert(file)
                } else {
                    parts[file, default: []].append(entry.range)
                }
            }
        }
        var files: [OccurrenceFile] = []
        var skipped = 0
        let symbols = indexedSymbols
        var start = 0
        while start < symbols.count {
            var end = start + 1
            while end < symbols.count, symbols[end].kind != .file { end += 1 }
            let entry = symbols[start]
            let url = entry.fileURL ?? model.url
            // What's looked through (`nil`: all of it); a file out of the album, nothing.
            let within: [NSRange]?
            if model.activeAlbum == nil || whole.contains(url) {
                within = nil
            } else if let inAlbum = parts[url] {
                within = inAlbum
            } else {
                start = end
                continue
            }
            if entry.kind == .file {
                if entry.isDownloaded {
                    files.append(OccurrenceFile(url: url, fileURL: entry.fileURL, entry: entry,
                                                symbols: Array(symbols[start..<end]), within: within))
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
                albumContext: albumContext,
                onShowHistory: { url, symbol in
                    historyDetent = .large
                    historyFile = HistoryFile(url: url, symbol: symbol)
                },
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
        // A diff album's hunk: its file's whole diff, at the first line with it.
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

    /// For Add to Album in the menus: the open file's project, and the album shown.
    private var albumContext: AlbumMenuContext? {
        model.symbolsProjectID.map {
            AlbumMenuContext(projectID: $0, shownAlbumID: model.activeAlbum?.id, scope: model.collapseScope,
                             projectTitle: model.symbolsProjectTitle ?? "")
        }
    }

    /// Add to Album in a page's text menu: the selected lines of the symbol's file.
    private var albumMenuAction: (@MainActor (CodeSymbol, NSRange) -> UIMenu?)? {
        guard let context = albumContext else { return nil }
        let naming = albumNaming
        return { symbol, range in
            guard let full = model.fullText(of: symbol.fileURL) else { return nil }
            let text = full.string as NSString
            let inFile = NSRange(location: symbol.range.location + range.location, length: range.length)
            guard inFile.length > 0, NSMaxRange(inFile) <= text.length else { return nil }
            let lines = ReviewText.lines(of: inFile, in: text)
            let item = AlbumItem.lines(AlbumLines(file: symbol.fileURL ?? model.url, start: lines.start, end: lines.end))
            return AlbumTextMenu.menu(for: item, context: context, naming: naming)
        }
    }


    /// Where the list starts: the file's own entry when it was just opened, otherwise where it
    /// was left last time this file was open.
    private func savedListSymbolID() -> Int? {
        if startsAtFile {
            // Until the project's files are in: the list starts again with them (see `.id`).
            if model.projectSymbolsLoaded { startsAtFile = false }
            return ownEntryID
        }
        // Each album keeps its own place, like a Safari tab.
        if let album = model.activeAlbum {
            return ReadingPositionStore.standard.symbolsPosition(forAlbum: album.id)?.symbolID(in: model.listSymbols)
        }
        return ReadingPositionStore.standard.symbolsPosition(for: model.url)?.symbolID(in: model.listSymbols)
    }

    /// Saves the card in the middle of the Symbols list, like File saves its place. It changes
    /// only when another card reaches the middle (a few times a second at most), and the save is
    /// a few bytes. (Searches go on results pages, so this list is always the whole one.)
    private func saveListPosition(_ symbol: CodeSymbol, at place: ListPlace) {
        switch place {
        case .album(let id):
            ReadingPositionStore.standard.saveSymbolsPosition(SymbolsPosition(symbol), forAlbum: id)
        case .file(let url):
            ReadingPositionStore.standard.saveSymbolsPosition(SymbolsPosition(symbol), for: url)
        }
    }

    /// Where the list's place is kept: an album's own, or (the whole project) the open file's.
    private enum ListPlace {
        case album(UUID)
        case file(URL)
    }

    private var listPlace: ListPlace {
        model.activeAlbum.map { .album($0.id) } ?? .file(model.url)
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
        } else if mode == .project {
            // Like Safari's address field over its start page: Project shows until you type, then
            // the symbols found. Return opens an https:// address; Cancel or a swipe down goes back.
            SymbolSearchEditor(query: $browseQuery,
                               placeholder: String(localized: "Symbol · Branch · Commit · URL"),
                               onClose: { mode = .code }, onSubmit: submitBrowse, onCancel: { mode = .code })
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
            // A review set aside floats above it, at either end (swipe it across).
            .overlay(alignment: .top) {
                if review.isDocked {
                    ReviewDock(draft: review)
                        .offset(y: -ReviewDock.floatingRise)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .offset(y: model.isBarCollapsed ? 120 : 0)
            .opacity(model.isBarCollapsed ? 0 : 1)
            .allowsHitTesting(!model.isBarCollapsed)
            .animation(.smooth(duration: 0.25), value: review.isDocked)
        }
    }

    /// The Code level capsule's fan: the stacks set aside here, the latest nearest (a flick
    /// opens it), then Changes, then the project (for now: it'll be in the sidebar).
    private var codeLevelItems: [FanItem] {
        let stacks = SetAsideStore.shared.stacks(at: setAsidePlace)
        let latest = stacks.last?.id
        return stacks.reversed().map { stack in
            FanItem(id: stack.id.uuidString, title: stack.title, symbolImage: stack.symbolImage,
                    count: stack.cardCount, isFlicked: stack.id == latest, action: { reopen(stack) })
        } + changesItem + [FanItem(id: "project", title: String(localized: "Project"), symbolImage: "folder",
                                   action: { mode = .project })]
    }

    /// Changes: what the checkout changed since it split off the default branch, like a pull
    /// request, as a diff's page. A clone's (its default branch is known from Git).
    private var changesItem: [FanItem] {
        guard let projectID = model.symbolsProjectID,
              let refs = CloneIndex.shared.record(forProject: projectID)?.remoteRefs,
              let base = refs.defaultBranch ?? ["main", "master"].first(where: { refs.branches.contains($0) })
        else { return [] }
        let source = AlbumDiff.Source.comparison(base: .branch(base), head: .checkedOut, mode: .sinceSplit)
        return [FanItem(id: "changes", title: String(localized: "Changes"), symbolImage: "plusminus", action: {
            showDiff(AlbumNaming.DiffToShow(name: AlbumDiff.name(for: source), diff: AlbumDiff(source: source)))
        })]
    }

    /// Deletes the album shown, going to the one before it (the whole project, from the first),
    /// like closing a Safari tab.
    private func delete(_ album: Album) {
        let albums = AlbumStore.shared.albums(inProject: album.projectID)
        if let index = albums.firstIndex(where: { $0.id == album.id }), index > 0 {
            onOpenAlbum(albums[index - 1].id)
        } else {
            onShowProject()
        }
        AlbumStore.shared.delete(album.id)
    }

    /// Swiping the bar sideways, like Safari's tabs: through the project's albums, the whole
    /// project first. Past the last, a new empty album (not while the last one is empty).
    private var albumSwipe: BarSwipe? {
        guard let projectID = model.symbolsProjectID else { return nil }
        let albums = AlbumStore.shared.albums(inProject: projectID)
        // 0: the whole project; then each album, as Project lists them.
        let index = model.activeAlbum.flatMap { album in albums.firstIndex { $0.id == album.id } }.map { $0 + 1 } ?? 0
        let whole = BarSwipe.Neighbour(title: model.symbolsProjectTitle ?? model.fileName, icon: nil)
        let neighbour = { (place: Int) -> BarSwipe.Neighbour in
            place == 0 ? whole : BarSwipe.Neighbour(title: albums[place - 1].name, icon: "rectangle.stack")
        }
        let previous: BarSwipe.Neighbour? = index > 0 ? neighbour(index - 1) : nil
        // A new album past the last, unless the last is still empty (use that one first).
        let lastIsEmpty = albums.last.map { $0.items.isEmpty && $0.diff == nil } ?? false
        let next: BarSwipe.Neighbour? = index < albums.count ? neighbour(index + 1)
            : lastIsEmpty ? nil
            : BarSwipe.Neighbour(title: AlbumStore.shared.freeName(AlbumStore.name(for: [], in: AlbumMenuContext(projectID: projectID, shownAlbumID: nil)), projectID: projectID), icon: "plus", isNew: true)
        let showProject = onShowProject, openAlbum = onOpenAlbum, naming = albumNaming
        return BarSwipe(previous: previous, next: next, currentID: model.activeAlbum?.id.uuidString ?? "",
                        onSwitch: { forward in
            let place = forward ? index + 1 : index - 1
            if place <= 0 {
                showProject()
            } else if place <= albums.count {
                openAlbum(albums[place - 1].id)
            } else {
                // Shown by the app: an empty one goes to Project, to add to it from.
                naming?.begin(in: AlbumMenuContext(projectID: projectID, shownAlbumID: nil), opensAlbum: true)
            }
        }, onLift: { distance in
            let page = albumsPageState
            if distance > 0, page.drag == 0, !page.isShowing { page.projectDetail = projectDetail() }
            page.lift(distance)
        }, onLiftEnded: { distance, predicted in
            albumsPageState.settle(opens: distance > 120 || predicted > 320)
        }, isAway: { albumsPageState.isActive },
        onDrag: { albumSlide.follow($0) },
        onRelease: { albumSlide.release(switching: $0) })
    }

    // MARK: Albums page

    /// Under the whole project's tile: its branch or tag, and how many files (both known here).
    private func projectDetail() -> String {
        let files = indexedSymbols.reduce(0) { $1.kind == .file ? $0 + 1 : $0 }
        let count = String(localized: "\(files) files")
        guard let projectID = model.symbolsProjectID,
              let ref = CloneIndex.shared.record(forProject: projectID)?.ref.name ?? project?.ref
        else { return count }
        return ref + " · " + count
    }

    /// The albums page, over everything: below the screen until the bar is swiped up, rising
    /// with the finger; open, its top drags it down.
    @ViewBuilder
    private var albumsPage: some View {
        if let projectID = model.symbolsProjectID {
            let page = albumsPageState
            AlbumsPageHost(state: page) {
                AlbumsOverview(
                    projectID: projectID,
                    projectTitle: model.symbolsProjectTitle ?? model.fileName,
                    projectDetail: page.projectDetail,
                    currentAlbumID: model.activeAlbum?.id,
                    onShowProject: {
                        onShowProject()
                        page.settle(opens: false)
                    },
                    onOpen: { id in
                        onOpenAlbum(id)
                        page.settle(opens: false)
                    },
                    onDelete: { delete($0) },
                    onClose: { page.settle(opens: false) },
                    onDragDown: { page.drag = $0 },
                    onDragDownEnded: { distance, predicted in
                        page.settle(opens: !(distance > 120 || predicted > 320))
                    }
                )
            }
            // A new album made on it (+) shows: the page closes for it.
            .onChange(of: AlbumStore.shared.albums(inProject: projectID).count) { old, new in
                if new > old, page.isShowing { page.settle(opens: false) }
            }
        }
    }

    /// The album shown, or the open file's project, or (outside projects) the file.
    private var barTitle: String {
        model.activeAlbum?.name ?? model.symbolsProjectTitle ?? model.fileName
    }

    /// Return in the bar's field: an https:// address opens; anything else just puts the
    /// keyboard away, leaving the results.
    private func submitBrowse() {
        if case .url(let url) = AddressParser.parse(browseQuery) {
            onOpen(url)
        } else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private var barAddress: String {
        guard mode == .project, let address = project?.webURL?.absoluteString else {
            return model.url.absoluteString
        }
        return address
    }


    /// Search in the text menu: what to search for, for any selection.
    private func symbolSearchTerm(forSelection selection: String) -> String? {
        SymbolSearch.query(fromSelection: selection)
    }

    /// Comment on lines of a diff album's change: the commit, the file, both sides' line numbers
    /// and the change (`ReviewDiffSelection`), at the end of the project's review.
    private func comment(onDiff selection: ReviewDiffSelection?) {
        guard let selection, let projectID = model.symbolsProjectID else { return }
        review.add(selection, format: reviewFormat, projectID: projectID, overSheet: false)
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

    /// Opening a file from Project: the Code level, at the file's own entry. The open file just
    /// scrolls there; another file opens (and becomes the open one).
    private func open(_ url: URL) {
        guard url == model.url else { return onOpen(url) }
        withAnimation(.smooth(duration: 0.3)) { mode = .code }
        if let ownEntryID { listScrollRequest = SymbolScrollRequest(ownEntryID) }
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
