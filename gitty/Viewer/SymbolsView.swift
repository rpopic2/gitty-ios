import SwiftUI
import UIKit

/// The Code level's and the results pages' list: each symbol's title sticks to the top while you read
/// its code under it. Tap a title or header to fold it, hold it for its menu, tap the code to open its
/// page (`SymbolPager`). Equatable, so the bar collapsing (which redraws the screen around it) doesn't
/// redraw this list: use `.equatable()`.
struct SymbolsView: View, Equatable {
    let symbols: [CodeSymbol]
    /// "" for none. Give each search its own list (`.id(query)`): one kept through searches piles up
    /// the blocks it built, and scrolling gets slower.
    let query: String
    /// The pager closed on another symbol. Each request scrolls once, even to the same symbol.
    let scrollRequest: SymbolScrollRequest?
    /// The saved place in the list.
    var initialID: @MainActor () -> Int? = { nil }
    /// Another symbol reached the top of the screen. It happens many times a second, so nothing is
    /// redrawn for it.
    let onCenteredSymbolChange: @MainActor (CodeSymbol) -> Void
    /// Read as the list scrolls rather than passed in, so the bar changing doesn't redraw the list.
    let isBarCollapsed: @MainActor () -> Bool
    let projectID: String
    /// Where the list's files are (see `CollapsedCodeStore`).
    let collapseScope: String
    /// The top folder's name: the project's.
    let rootFolderName: String
    let onOpen: @MainActor (CodeSymbol) -> Void
    /// With the tapped line where it was on screen.
    let onOpenAt: @MainActor (CodeSymbol, PageAnchor) -> Void
    let onBarCollapsedChange: @MainActor (Bool) -> Void
    /// The file's commits.
    let onShowHistory: @MainActor (URL) -> Void
    /// A not-downloaded file's title was tapped.
    var onDownloadFile: (@MainActor (URL) -> Void)? = nil
    let downloadingFiles: Set<URL>
    /// `symbols`' folders, built with them off the main thread. `nil`: a list without folder headers.
    let folders: [FolderGroup]?
    /// A file's title came on screen before its symbols were known.
    var onNeedsSymbols: (@MainActor (URL) -> Void)? = nil
    /// Open on a not-downloaded file's title.
    var onOpenURL: (@MainActor (URL) -> Void)? = nil
    /// The Code level's (shared, saved), or a results page's own.
    let collapsed: CollapsedCodeStore
    /// A blame's commit was tapped (its project and hash).
    var onShowCommit: (@MainActor (String, String, BlameFocus?) -> Void)? = nil
    /// A file with no symbols shows its whole text while unfolded. Only at the Code level: elsewhere a
    /// file's title may come without its symbols.
    var showsWholeFiles = false
    /// For the hold menu's text items. `nil`: just Copy and Share.
    let textActions: CodeTextActions?
    /// Dragged, coasting, or moved to a symbol.
    var onScrollingChange: (@MainActor (Bool) -> Void)? = nil
    /// The hold menu's, on a results page. `nil`: not offered.
    var onShowInCodeLevel: (@MainActor (CodeSymbol) -> Void)? = nil

    @State private var codeBlocks = CodeBlockStore()
    /// For the files' titles.
    @State private var fileCounts = FileSymbolCounts()
    /// For grouping a project with many.
    @State private var folderTrees = FolderTreeCache()
    /// Not observed: updated every scroll frame.
    @State private var scroll = ScrollTracking()
    /// The line-number peek.
    @State private var peek = CodePeek()
    /// For the peek's second stop.
    @State private var blames = BlameStore()
    /// The width the code wraps in.
    @State private var codeWidth: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.codeTextStyle) private var codeTextStyle
    /// Handed to the table's cells, which don't get the environment around it.
    @Environment(\.codeMark) private var codeMark
    @Environment(HighlightState.self) private var highlights: HighlightState?
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    /// The pager closed on another symbol.
    @State private var tableScroll: CodeTableScrollRequest?

    /// The closures aren't compared: they reach the screen's state and model, which stay current.
    nonisolated static func == (lhs: SymbolsView, rhs: SymbolsView) -> Bool {
        lhs.symbols == rhs.symbols && lhs.query == rhs.query
            && lhs.scrollRequest == rhs.scrollRequest
            && lhs.projectID == rhs.projectID && lhs.collapseScope == rhs.collapseScope
            && lhs.rootFolderName == rhs.rootFolderName
            && lhs.downloadingFiles == rhs.downloadingFiles && lhs.collapsed === rhs.collapsed
            && lhs.folders?.count == rhs.folders?.count
    }

    var body: some View {
        container { fullCode }
            .overlay(alignment: .leading) {
                BlameStrip(peek: peek, blames: blames, onTap: openBlameCommit(at:),
                           onClone: cloneForBlame)
            }
            .onChange(of: scrollRequest) { _, request in
                guard let request else { return }
                tableScroll = CodeTableScrollRequest(request.id)
            }
            // No blame for a plain folder: the peek stops at the line numbers.
            .task(id: projectID) {
                peek.isBlameAvailable = await BlameStore.isAvailable(in: projectID)
            }
    }

    /// The saved place; search results start at the top.
    private var start: @MainActor () -> Int? {
        let scroll = scroll
        let query = query
        let initialID = initialID
        return {
            if scroll.isPositioned { return scroll.centeredID }
            return query.isEmpty ? initialID() ?? scroll.centeredID : nil
        }
    }

    // MARK: Layout

    /// Every symbol, each under its title. Nothing per symbol is made until it scrolls in: its block is
    /// made in its view's body and laid out in the background, those on screen first and the next few
    /// ahead of time (`CodeBlockStore`).
    private var fullCode: some View {
        codeBlocks.symbols = symbols
        codeBlocks.use(theme: codeTextStyle.theme)
        let collapsed = collapsed
        let scope = collapseScope
        codeBlocks.isShown = {
            !collapsed.isHidden($0, scope: scope) && !collapsed.isCollapsed($0)
        }
        codeBlocks.layoutKey = codeWidth > 0
            ? CodeLayoutKey(width: codeWidth - 2 * RawTextStyle.insets.left, style: codeTextStyle,
                            isDark: colorScheme == .dark)
            : nil
        // In path order under its folders' headers, or results as they come.
        return table(folders.map(groupedRows) ?? plainRows)
            .modifier(PeekShift(peek: peek))  // the whole list slides while peeking
    }

    /// A symbol (its title, then its code), or a folder's header.
    private enum TableRow {
        case symbol(CodeSymbol, indent: Int)
        case folder(FolderRows.Header)
    }

    /// A folded file's symbols aren't in the table at all: thousands of empty rows made scrolling lag.
    private var plainRows: [(id: Int, row: TableRow)] {
        let collapsed = collapsed
        let scope = collapseScope
        var rows: [(id: Int, row: TableRow)] = []
        for symbol in symbols where !collapsed.isHidden(symbol, scope: scope) {
            rows.append((id: symbol.id, row: TableRow.symbol(symbol, indent: 0)))
        }
        return rows
    }

    /// Each folder's header is a row above its files.
    private func groupedRows(_ groups: [FolderGroup]) -> [(id: Int, row: TableRow)] {
        let collapsed = collapsed
        let scope = collapseScope
        let tree = folderTrees.tree(of: groups)
        let layout = FolderRows(groups: groups, tree: tree,
                                isGroupOpen: { collapsed.isGroupOpen($0, scope: scope) },
                                isFolded: { collapsed.isFolderFolded($0.path, scope: scope) },
                                isShown: { !collapsed.isHidden($0, scope: scope) })
        var rows: [(id: Int, row: TableRow)] = []
        for item in layout.items {
            switch item.content {
            case .header(let header): rows.append((id: item.id, row: TableRow.folder(header)))
            case .symbol(let symbol, let indent): rows.append((id: item.id, row: TableRow.symbol(symbol, indent: indent)))
            }
        }
        return rows
    }

    /// Each title and row is made as it comes on screen.
    private func table(_ rows: [(id: Int, row: TableRow)]) -> some View {
        var byID: [Int: TableRow] = [:]
        var sections: [CodeTableSection] = []
        byID.reserveCapacity(rows.count)
        sections.reserveCapacity(rows.count)
        for entry in rows {
            if byID[entry.id] == nil { byID[entry.id] = entry.row }
            switch entry.row {
            case .folder:
                sections.append(CodeTableSection(id: entry.id, hasHeader: false, hasRow: true))
            case .symbol(let symbol, _):
                sections.append(CodeTableSection(id: entry.id, hasHeader: true, hasRow: hasCode(symbol)))
            }
        }
        let view = self
        let scroll = scroll
        let report = onCenteredSymbolChange
        let blocks = codeBlocks
        let lineHeight = codeTextStyle.lineHeight
        let header: @MainActor (Int) -> AnyView = { id in
            guard case .symbol(let symbol, let indent)? = byID[id] else { return AnyView(EmptyView()) }
            return view.inEnvironment(view.header(for: symbol, indent: indent), id: id)
        }
        let row: @MainActor (Int) -> AnyView = { id in
            switch byID[id] {
            case .symbol(let symbol, _)?: view.inEnvironment(view.code(for: symbol), id: id)
            case .folder(let folder)?: view.inEnvironment(view.folderRowHeader(folder), id: id)
            case nil: AnyView(EmptyView())
            }
        }
        // Closed, or nothing under its title once laid out. Left to size itself, an empty row kept a
        // gap under its title.
        let isRowEmpty: @MainActor (Int) -> Bool = { id in
            guard case .symbol(let symbol, _)? = byID[id] else { return false }
            return !view.isCodeShown(symbol) || blocks.block(for: symbol).layouts?.isEmpty == true
        }
        let estimatedRow: @MainActor (Int) -> CGFloat = { id in
            switch byID[id] {
            case .folder?: 50
            case .symbol(let symbol, _)?:
                CGFloat(blocks.estimatedLineCount(of: symbol)) * lineHeight + 16
            case nil: 0
            }
        }
        let estimatedHeader: @MainActor (Int) -> CGFloat = { id in
            guard case .symbol(let symbol, _)? = byID[id] else { return 0 }
            return symbol.kind == .file ? SymbolTitleHeight.file : SymbolTitleHeight.symbol
        }
        let menu: @MainActor (Int, CodeTableMenuPart) -> CodeTableMenu? = { id, part in
            view.tableMenu(byID[id], part: part)
        }
        let rowBackground: @MainActor (Int) -> Color = { id in
            if case .folder? = byID[id] { Color(uiColor: .systemGroupedBackground) } else { Color(uiColor: RawTextStyle.backgroundColor) }
        }
        return CodeTable(
            sections: sections, header: header, row: row, rowBackground: rowBackground, isRowEmpty: isRowEmpty, menu: menu,
            estimatedRowHeight: estimatedRow, estimatedHeaderHeight: estimatedHeader,
            initialID: start, scrollRequest: tableScroll,
            bottomInset: StackCaption<EmptyView>.height + 24,
            onTopSectionChange: { id in
                guard id != scroll.centeredID else { return }
                scroll.centeredID = id
                if scroll.isPositioned, let symbol = blocks.symbol(withID: id) { report(symbol) }
            },
            onPositioned: { scroll.isPositioned = true },
            onScroll: { position in view.scrolled(position) },
            onBeginDragging: { scroll.tracker.beginDrag(at: $0) },
            onScrollingChange: onScrollingChange,
            observeHeights: { [collapsed, blocks] in
                _ = blocks.emptied.count
                _ = collapsed.changed
                _ = collapsed.collapsed
            },
            // A drag to the right peeks (either way while the blame stays open: left closes it). From
            // the left edge it's going back.
            peek: CodeTable.Peek(
                shouldBegin: { [peek] startX, velocity in
                    abs(velocity.x) > abs(velocity.y) && (velocity.x > 0 || peek.isLocked)
                        && startX > CodePeek.edgeWidth
                },
                onChange: { [peek] in peek.follow($0) },
                onEnd: { [peek] in peek.end() }
            ),
            // Results a page at a time: thousands of sections hung UIKit.
            pageSize: query.isEmpty ? nil : 200
        )
        // In landscape, under the notch: UIKit keeps the content in the safe area, and the backgrounds
        // go to the edges.
        .ignoresSafeArea(.container, edges: .horizontal)
    }

    /// A symbol's code, or a file's whole text (one without symbols).
    private func hasCode(_ symbol: CodeSymbol) -> Bool {
        symbol.kind != .file || isWholeFile(symbol)
    }

    private func isWholeFile(_ symbol: CodeSymbol) -> Bool {
        showsWholeFiles && symbol.kind == .file && symbol.diff == nil && symbol.isDownloaded && symbol.isIndexed
            && fileCounts.count(of: symbol, in: symbols) == 0
    }

    /// Not collapsed or folded.
    private func isCodeShown(_ symbol: CodeSymbol) -> Bool {
        if symbol.kind == .file {
            return isWholeFile(symbol) && !collapsed.isFileCollapsed(symbol.fileURL, scope: collapseScope)
        }
        return !collapsed.isCollapsed(symbol)
    }

    /// For a table cell: with this list's environment, and its own identity, so a cell used again for
    /// another section starts that one afresh.
    private func inEnvironment(_ content: some View, id: Int) -> AnyView {
        AnyView(content
            .environment(\.codeTextStyle, codeTextStyle)
            .environment(\.codeMark, codeMark)
            .environment(highlights)
            .environment(diffRequests)
            .id(id))
    }

    /// The bar collapses or expands with it, like Safari's.
    private func scrolled(_ position: CodeTableScroll) {
        scroll.tracker.isCollapsed = isBarCollapsed()
        let change = scroll.tracker.scrolled(
            to: position.offset, top: position.top, bottom: position.bottom,
            isUserScrolling: position.isUserScrolling, isCoasting: position.isCoasting,
            contentHeight: position.contentHeight
        )
        if let change { onBarCollapsedChange(change) }
    }

    @ViewBuilder
    private func folderRowHeader(_ header: FolderRows.Header) -> some View {
        switch header {
        case .folder(let group, let label, let indent): folderHeader(group, label: label, indent: indent)
        case .group(let node, let label, let indent): groupHeader(node, label: label, indent: indent)
        }
    }

    /// A folder with many folders under it.
    private func groupHeader(_ node: FolderTree.Node, label: String, indent: Int) -> some View {
        let collapsed = collapsed
        let scope = collapseScope
        let isOpen = collapsed.isGroupOpen(node.path, scope: scope)
        let toggle = { collapsed.toggleGroup(node.path, scope: scope) }
        return FolderHeader(path: label, fileCount: node.fileCount, isFolded: !isOpen, indent: indent, onToggle: toggle)
    }

    /// - Parameter label: its path from the group it's in ("" for the project's top files).
    private func folderHeader(_ group: FolderGroup, label: String, indent: Int) -> some View {
        let collapsed = collapsed
        let scope = collapseScope
        let isFolded = collapsed.isFolderFolded(group.path, scope: scope)
        let toggle = { collapsed.toggleFolder(group.path, scope: scope) }
        return FolderHeader(path: label.isEmpty ? rootFolderName : label, fileCount: group.fileCount,
                            isFolded: isFolded, indent: indent, onToggle: toggle)
    }

    /// Made when it opens. Its preview is the folder's whole path (the header cuts a long one short)
    /// and how many files it has.
    private func folderMenu(_ header: FolderRows.Header) -> CodeTableMenu {
        let collapsed = collapsed
        let scope = collapseScope
        let comment = textActions?.onCommentOnFolder
        func action(_ title: String.LocalizationValue, _ image: String, _ handler: @escaping @MainActor () -> Void) -> UIAction {
            UIAction(title: String(localized: title), image: UIImage(systemName: image)) { _ in handler() }
        }
        var items: [UIMenuElement] = []
        let path: String, fileCount: Int
        switch header {
        case .group(let node, _, _):
            // One level under it: its folders.
            let folders = ((node.group.map { [$0] } ?? []) + node.below).map(\.path)
            items.append(Self.levelAction(isOpen: collapsed.isGroupLevelOpen(node.path, folders: folders, scope: scope)) {
                collapsed.setGroupLevel(open: $0, node.path, folders: folders, scope: scope)
            })
            if let comment { items.append(action("Comment", "text.bubble") { comment(node.path) }) }
            path = rootFolderName + "/" + node.path
            fileCount = node.fileCount
        case .folder(let group, _, _):
            // One level under it: its files.
            items.append(Self.levelAction(isOpen: collapsed.isFolderLevelOpen(group.path, files: group.files, scope: scope)) {
                collapsed.setFolderLevel(open: $0, group.path, files: group.files, scope: scope)
            })
            if let comment { items.append(action("Comment", "text.bubble") { comment(group.path) }) }
            path = group.path.isEmpty ? rootFolderName : rootFolderName + "/" + group.path
            fileCount = group.fileCount
        }
        return CodeTableMenu(menu: UIMenu(children: items)) {
            let controller = UIHostingController(rootView: FolderPathPreview(path: path, fileCount: fileCount))
            controller.preferredContentSize = controller.sizeThatFits(in: CGSize(width: 320, height: 600))
            return controller
        }
    }

    /// Collapse All when something one level under it shows, or else Expand All. `set` opens (`true`)
    /// or closes it and what's one level under it.
    private static func levelAction(isOpen: Bool, _ set: @escaping @MainActor (_ opens: Bool) -> Void) -> UIAction {
        UIAction(title: isOpen ? String(localized: "Collapse All") : String(localized: "Expand All"),
                 image: UIImage(systemName: isOpen ? "chevron.right.2" : "chevron.down.2")) { _ in
            set(!isOpen)
        }
    }

    /// Made as it opens.
    private func tableMenu(_ row: TableRow?, part: CodeTableMenuPart) -> CodeTableMenu? {
        switch (row, part) {
        case (.folder(let header)?, .row):
            return folderMenu(header)
        case (.symbol(let symbol, _)?, _):
            let menu = contextMenu(for: symbol, part: part == .title ? .title : .code)
            let style = codeTextStyle
            // A file's: where it is, not the start of its text.
            let path = symbol.kind == .file ? pathInProject(symbol.fileURL) : nil
            // Tapping the preview opens the card.
            return CodeTableMenu(menu: menu.menu(),
                                 preview: { path.map { FilePathPreview.controller(name: symbol.name, path: $0) }
                                     ?? menu.preview(style: style) },
                                 onPreviewTap: { menu.onOpen(symbol) })
        default:
            return nil
        }
    }

    /// A file outside the project: its whole path or address.
    private func pathInProject(_ file: URL) -> String {
        let address = file.absoluteString
        if address.hasPrefix(collapseScope), address.count > collapseScope.count {
            let relative = String(address.dropFirst(collapseScope.count))
            return relative.removingPercentEncoding ?? relative
        }
        return file.isFileURL ? file.path : (address.removingPercentEncoding ?? address)
    }

    /// A file with no symbols (a README, say) shows its whole text: otherwise unfolding it would show
    /// nothing.
    private func code(for symbol: CodeSymbol) -> some View {
        let isWholeFile = showsWholeFiles && symbol.kind == .file && symbol.diff == nil && symbol.isDownloaded
            && symbol.isIndexed
            && fileCounts.count(of: symbol, in: symbols) == 0
        return SymbolCode(symbol: symbol, isWholeFile: isWholeFile, store: codeBlocks, peek: peek, blames: blames,
                   collapsed: collapsed, scope: collapseScope, onTap: { onOpen(symbol) },
                   onTapAt: { onOpenAt(symbol, $0) })
    }

    /// - Parameter indent: one step in from its folder's header inside a group.
    private func header(for symbol: CodeSymbol, indent: Int = 0) -> some View {
        CodeHeader(symbol: symbol, collapsed: collapsed, blocks: codeBlocks, peek: peek,
                   scope: collapseScope, indent: indent,
                   symbolCount: symbol.kind == .file ? fileCounts.count(of: symbol, in: symbols) : 0,
                   isDownloading: downloadingFiles.contains(symbol.fileURL),
                   onDownload: onDownloadFile,
                   onNeedsSymbols: onNeedsSymbols)
    }

    /// With a small preview, not a snapshot of what may be hundreds of lines (see `CodeMenu`).
    private func contextMenu(for symbol: CodeSymbol, part: CodeMenu.Part) -> CodeMenu {
        let onOpen = onOpen
        let onOpenURL = onOpenURL
        let blocks = codeBlocks
        // A file's title: one level under it, its symbols' code.
        var levelAction: UIAction?
        if symbol.kind == .file, symbol.isDownloaded {
            let collapsed = collapsed, scope = collapseScope
            let file = symbol.fileURL
            let inFile = symbols.filter { $0.kind != .file && $0.fileURL == file }
            levelAction = Self.levelAction(isOpen: collapsed.isFileLevelOpen(file, inFile, scope: scope)) {
                collapsed.setFileLevel(open: $0, file, inFile, scope: scope)
            }
        }
        let codeRange: @MainActor () -> NSRange = { blocks.shownRange(of: symbol) }
        let open: @MainActor (CodeSymbol) -> Void = { symbol in
            // Opening the file downloads it.
            if !symbol.isDownloaded, let onOpenURL { onOpenURL(symbol.fileURL) } else { onOpen(symbol) }
        }
        return CodeMenu(symbol: symbol, part: part,
                        onOpen: open,
                        onShowInCodeLevel: onShowInCodeLevel,
                        onShowHistory: onShowHistory,
                        textActions: textActions,
                        codeRange: codeRange,
                        levelAction: levelAction)
    }

    // MARK: Gestures

    /// Goes to the sidebar, where Clone is.
    private var cloneForBlame: (@MainActor () -> Void)? {
        guard let diffRequests else { return nil }
        return { diffRequests.showSideBar() }
    }

    /// Left of the code, while it stays open.
    private func openBlameCommit(at point: CGPoint) {
        guard let onShowCommit,
              let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
              let found = CodePieceUIView.piece(atWindowY: point.y, in: window)?.blameHunk(atWindowY: point.y),
              !found.hunk.commitID.allSatisfy({ $0 == "0" })  // not committed
        else { return }
        onShowCommit(found.projectID, found.hunk.commitID, found.focus)
    }

    // MARK: Scrolling

    /// Reads the list's width, and draws the code's background where a peek uncovers it.
    private func container<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            // In the safe area, though the list goes out to the edges.
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width - $0.safeAreaInsets.leading - $0.safeAreaInsets.trailing
            } action: { width in
                if width != codeWidth { codeWidth = width }
            }
            .background(Color(uiColor: RawTextStyle.backgroundColor))
            // Gone mid-scroll, it never says it stopped: new lists would wait for good.
            .onDisappear { onScrollingChange?(false) }
    }
}

/// A title: tap it to collapse or expand what's under it, hold it for its menu. Observes the collapsed
/// state itself, so a tap redraws just what's on screen, not the list.
private struct CodeHeader: View {
    let symbol: CodeSymbol
    let collapsed: CollapsedCodeStore
    /// For whether there's any code under the title.
    let blocks: CodeBlockStore
    /// While peeking, the title's line number shows beside it.
    let peek: CodePeek
    let scope: String
    /// Steps in (inside a group).
    let indent: Int
    let symbolCount: Int
    let isDownloading: Bool
    /// A not-downloaded file's title was tapped.
    let onDownload: (@MainActor (URL) -> Void)?
    /// A file's title showed before its symbols were known.
    let onNeedsSymbols: (@MainActor (URL) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            if !collapsed.isHidden(symbol, scope: scope) {
                let isCollapsed = symbol.kind == .file
                    ? collapsed.isFileCollapsed(symbol.fileURL, scope: scope)
                    : collapsed.isCollapsed(symbol)
                Button {
                    toggle(isCollapsed)
                } label: {
                    if symbol.kind == .file {
                        FileTitle(name: symbol.name, count: symbolCount, isFolded: isCollapsed,
                                  isDownloaded: symbol.isDownloaded, isDownloading: isDownloading,
                                  isIndexed: symbol.isIndexed, indent: indent, change: symbol.diff?.change)
                            .onAppear {
                                if !symbol.isIndexed { onNeedsSymbols?(symbol.fileURL) }
                            }
                    } else {
                        // Collapsed, the title has its line's number. Otherwise the code draws it,
                        // above its first line, so it scrolls away with the code instead of staying
                        // with the pinned title.
                        SymbolTitle(symbol: symbol, isCollapsed: isCollapsed, canCollapse: canCollapse(isCollapsed),
                                    fileExtension: symbol.fileURL.pathExtension)
                            .overlay(alignment: .leading) {
                                if isCollapsed { PeekLineNumber(peek: peek, line: symbol.line) }
                            }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// A one-line symbol has nothing under its title.
    private func toggle(_ isCollapsed: Bool) {
        if !symbol.isDownloaded {
            onDownload?(symbol.fileURL)
            return
        }
        guard symbol.kind == .file || canCollapse(isCollapsed) else { return }
        collapsed.toggle(symbol)
    }

    /// Whether there's code under the title besides its declaration, so it has a chevron. Known once
    /// its code is laid out; until then, guessed from its first lines.
    private func canCollapse(_ isCollapsed: Bool) -> Bool {
        if symbol.kind == .lines || symbol.kind == .hunk { return true }
        if !isCollapsed, let layouts = blocks.block(for: symbol).layouts { return !layouts.isEmpty }
        let lines = symbol.preview.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
        return lines.contains { !$0.allSatisfy(\.isWhitespace) }
    }

    /// The preview's first line (it starts after any comment); the name if there's none.
    static func declaration(of symbol: CodeSymbol) -> String {
        let line = symbol.preview.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? symbol.name : line
    }
}

/// A file's title, bigger than a symbol's: its name, how many symbols it has, and a chevron.
private struct FileTitle: View {
    let name: String
    let count: Int
    let isFolded: Bool
    /// If not: grayed, with a download mark, no chevron or count.
    var isDownloaded = true
    var isDownloading = false
    /// If not: no count yet.
    var isIndexed = true
    /// Steps in, in line with its folder's header (inside a group).
    var indent = 0
    /// A diff's file: how it changed (`count` is its hunks).
    var change: GitChange.Kind? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isFolded ? 0 : 90))
                .opacity(isDownloaded ? 1 : 0)
            if let change {
                ChangeBadge(change: change)
            }
            Text(name)
                .font(.headline)
                .foregroundStyle(isDownloaded ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if isDownloaded, isIndexed {
                Text("· \(count)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isDownloading || !isIndexed {
                ProgressView()
            } else if !isDownloaded {
                Image(systemName: "arrow.down.circle")
                    .foregroundStyle(.tint)
            }
        }
        .padding(.leading, 16 + CGFloat(indent) * 16)
        .padding(.trailing, 16)
        .frame(minHeight: 44)  // on the bar's material: its section's (`CodeTable`)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isDownloaded ? Text("\(name), \(count) symbols") : Text("\(name), not downloaded"))
        .accessibilityValue(isDownloaded ? (isFolded ? Text("Folded") : Text("Unfolded")) : Text(verbatim: ""))
        .accessibilityHint(!isDownloaded ? Text("Downloads the file")
            : count == 0 ? (isFolded ? Text("Shows the file’s text") : Text("Hides the file’s text"))
            : isFolded ? Text("Shows the file’s symbols") : Text("Hides the file’s symbols"))
        .accessibilityAddTraits([.isHeader, .isButton])
    }
}

/// A folder's long-press preview: its whole path, wrapped (the header cuts a long one short), and how
/// many files it has.
private struct FolderPathPreview: View {
    let path: String
    let fileCount: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "folder.fill")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(path)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(fileCount == 1 ? "1 file" : "\(fileCount) files")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
    }
}

private struct FolderHeader: View {
    let path: String
    let fileCount: Int
    let isFolded: Bool
    /// How many groups it's in.
    let indent: Int
    let onToggle: @MainActor () -> Void

    var body: some View {
        // Bigger than a file's title, and on another background, so a folder doesn't look like one of
        // its files.
        Button(action: onToggle) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isFolded ? 0 : 90))
                Image(systemName: "folder.fill")
                    .foregroundStyle(.tint)
                Text(path)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.head)
                Text("· \(fileCount)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
            }
            .padding(.leading, 16 + CGFloat(indent) * 16)
            .padding(.trailing, 16)
            .frame(minHeight: 50)  // on its row's background (`rowBackground`)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(path), \(fileCount) files")
        .accessibilityValue(isFolded ? Text("Folded") : Text("Unfolded"))
        .accessibilityHint(isFolded ? Text("Shows the folder’s files") : Text("Hides the folder’s files"))
        .accessibilityAddTraits([.isHeader, .isButton])
    }
}

/// The grouped view's items, in order: each folder's header, then its shown symbols.
private struct FolderRows {
    /// A folder's header, or a group's (a folder with many folders under it, `FolderTree`).
    enum Header {
        /// `label`: its path from the group it's in ("" for the project's top files); `indent`: how
        /// many groups it's in.
        case folder(FolderGroup, label: String, indent: Int)
        case group(FolderTree.Node, label: String, indent: Int)

        var key: String {
            switch self {
            case .folder(let group, _, _): "folder:" + group.path
            case .group(let node, _, _): "group:" + node.path
            }
        }
    }

    /// A header, or a symbol that shows.
    struct Item: Identifiable {
        enum Content {
            case header(Header)
            /// `indent`: one step in from its folder's header (inside a group).
            case symbol(CodeSymbol, indent: Int)
        }

        /// A symbol's own; a header's is negative, and the list's position skips it.
        let id: Int
        let content: Content
    }

    private(set) var items: [Item] = []

    /// - Parameters:
    ///   - tree: when the project has many folders: each open group shows its folders, then its own
    ///     files' folder. `nil`: every folder, as they come.
    ///   - isShown: whether a symbol shows (not in a folded file).
    init(groups: [FolderGroup], tree: FolderTree?, isGroupOpen: (String) -> Bool,
         isFolded: (FolderGroup) -> Bool, isShown: (CodeSymbol) -> Bool) {
        func add(_ header: Header) {
            let hash = UInt(bitPattern: header.key.hashValue) >> 1
            items.append(Item(id: -1 - Int(hash), content: .header(header)))
        }
        /// `fileIndent`: one step in from its header inside a group (0 outside).
        func add(_ group: FolderGroup, label: String, indent: Int, fileIndent: Int? = nil) {
            add(.folder(group, label: label, indent: indent))
            guard !isFolded(group) else { return }
            let fileIndent = fileIndent ?? indent + 1
            for symbol in group.symbols where isShown(symbol) {
                items.append(Item(id: symbol.id, content: .symbol(symbol, indent: fileIndent)))
            }
        }
        guard let tree, tree.root.isGroup else {
            for group in groups { add(group, label: group.path, indent: 0, fileIndent: 0) }
            return
        }
        func relative(_ path: String, to base: String) -> String {
            base.isEmpty ? path : String(path.dropFirst(base.count + 1))
        }
        func addChildren(of node: FolderTree.Node, indent: Int) {
            for path in node.children {
                guard let child = tree.node(path) else { continue }
                if child.isGroup {
                    add(.group(child, label: relative(child.path, to: node.path), indent: indent))
                    guard isGroupOpen(child.path) else { continue }
                    addChildren(of: child, indent: indent + 1)
                    if let own = child.group { add(own, label: child.name, indent: indent + 1) }
                } else {
                    for group in (child.group.map { [$0] } ?? []) + child.below {
                        add(group, label: relative(group.path, to: node.path), indent: indent)
                    }
                }
            }
        }
        addChildren(of: tree.root, indent: 0)
        if let own = tree.root.group { add(own, label: "", indent: 0) }
    }
}

/// Worked out again only when the folders change. Not observed.
private final class FolderTreeCache {
    private var key: [Int] = []
    private var tree: FolderTree?

    func tree(of groups: [FolderGroup]) -> FolderTree {
        let key = [groups.count, groups.first?.symbols.first?.id ?? -1, groups.last?.symbols.last?.id ?? -1,
                   groups.reduce(0) { $0 + $1.symbols.count }]
        if key != self.key || tree == nil {
            self.key = key
            tree = FolderTree(groups)
        }
        return tree!
    }
}

/// Worked out again only when the list changes, not on every redraw: a big project has tens of
/// thousands of symbols. Not observed.
private final class FileSymbolCounts {
    private var key: [Int?] = []
    private var counts: [Int: Int] = [:]

    /// The symbols after it, up to the next file.
    func count(of entry: CodeSymbol, in symbols: [CodeSymbol]) -> Int {
        // A new list is a new array (ids stay the same from one list to the next).
        let buffer = symbols.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
        let key: [Int?] = [buffer, symbols.count, symbols.first?.id, symbols.last?.id]
        if key != self.key {
            self.key = key
            counts = [:]
            // One pass: a file's entry, then its symbols (the same `fileURL`).
            var current: (id: Int, file: URL)?
            for symbol in symbols {
                if symbol.kind == .file {
                    current = (symbol.id, symbol.fileURL)
                    counts[symbol.id] = 0
                } else if let current, symbol.fileURL == current.file {
                    counts[current.id, default: 0] += 1
                }
            }
        }
        return counts[entry.id] ?? 0
    }
}

/// In the strip the slide uncovers, its right edge where the code's numbers end. Observes the peek
/// itself, so only it redraws.
private struct PeekLineNumber: View {
    let peek: CodePeek
    let line: Int
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        if peek.isActive {
            let width = CodePieceUIView.gutterWidth
            Text(verbatim: String(line))
                .font(Font(UIFont.monospacedDigitSystemFont(ofSize: max(9, codeTextStyle.size - 2), weight: .regular)))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .lineLimit(1)
                .frame(width: width, alignment: .trailing)
                // Where the code's numbers end.
                .offset(x: RawTextStyle.insets.left - CodePeek.numberGap - width)
                .accessibilityHidden(true)
        }
    }
}

/// A symbol's declaration, in the code font and colors, with a chevron: its code under it starts after
/// that line.
private struct SymbolTitle: View {
    /// With its declaration on one line.
    static let minHeight: CGFloat = 28

    let symbol: CodeSymbol
    let isCollapsed: Bool
    /// A one-line symbol has nothing to collapse, so no chevron.
    let canCollapse: Bool
    /// For its colors.
    let fileExtension: String
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        // The declaration starts where the code under it does.
        HStack(spacing: 6) {
            title
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            // EXPERIMENT: no kind icon, to see whether titles are made faster.
            if canCollapse {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 10)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: 10, height: 1)  // the icons stay lined up
            }
        }
        // At the edge, as its code is: not in line with its folders.
        .padding(.leading, RawTextStyle.insets.left)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
        .frame(minHeight: symbol.kind == .file ? 36 : Self.minHeight)
        .background(.bar)  // its own too: on its section's alone, it showed clear
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(symbol.spokenDescription)
        .accessibilityValue(canCollapse ? (isCollapsed ? Text("Collapsed") : Text("Expanded")) : Text(verbatim: ""))
        .accessibilityHint(canCollapse ? (isCollapsed ? Text("Shows its code") : Text("Hides its code")) : Text(verbatim: ""))
        .accessibilityAddTraits(canCollapse ? [.isHeader, .isButton] : .isHeader)
    }

    @ViewBuilder
    private var title: some View {
        switch symbol.kind {
        case .file:
            Text(symbol.name)
                .font(.subheadline.weight(.semibold))
        case .lines:
            Text(symbol.name)
                .font(codeTextStyle.swiftUIFont)
                .foregroundStyle(Color(uiColor: RawTextStyle.textColor))
        case .hunk:
            // A hunk's: the code the change is in (or its lines).
            Text(SyntaxColoring.shared.attributed(symbol.name, fileExtension: fileExtension, theme: codeTextStyle.theme))
                .font(codeTextStyle.swiftUIFont)
                .foregroundStyle(Color(uiColor: RawTextStyle.textColor))
        default:
            Text(SyntaxColoring.shared.attributed(CodeHeader.declaration(of: symbol), fileExtension: fileExtension,
                                                  theme: codeTextStyle.theme))
                .font(codeTextStyle.swiftUIFont)
                .foregroundStyle(Color(uiColor: RawTextStyle.textColor))
        }
    }
}

/// One symbol's code, read, colored and laid out in the background; `layouts` is `nil` until then,
/// while the preview stands in. Observed by that symbol's view alone, so preparing it redraws nothing
/// else.
@Observable
private final class CodeBlock {
    let symbol: CodeSymbol
    /// Laid out for `layoutKey`.
    private(set) var layouts: [CodePieceLayout]?
    /// In its file, for the line peek.
    private(set) var firstLine = 1
    /// In spaces: its code is shown that far left, one level out.
    @ObservationIgnored private var indent = 0
    /// The symbol, or for a type, up to its first member.
    private let range: NSRange
    private let fileExtension: String
    private let theme: SyntaxTheme
    /// Read and colored, once.
    @ObservationIgnored private var texts: [CodeText]?
    @ObservationIgnored private(set) var layoutKey: CodeLayoutKey?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Roughly, before its text is read (`nil`: not known).
    let estimatedLines: Int?

    init(symbol: CodeSymbol, range: NSRange, fileExtension: String, theme: SyntaxTheme, estimatedLines: Int? = nil) {
        self.symbol = symbol
        self.range = range
        self.estimatedLines = estimatedLines
        self.fileExtension = fileExtension
        self.theme = theme
    }

    /// In the background. On screen it goes first; the ones prepared ahead wait at a lower priority.
    func prepare(for key: CodeLayoutKey, isVisible: Bool) {
        guard key != layoutKey else { return }
        layoutKey = key
        task?.cancel()
        let priority: TaskPriority = isVisible ? .userInitiated : .utility
        let known = texts
        let file = symbol.fileURL
        let range = range
        let preview = symbol.preview
        let fileExtension = fileExtension
        let highlighted = theme != .none
        // The title shows the declaration: the code leaves its line out.
        let dropsDeclaration = symbol.kind != .file && symbol.kind != .lines && symbol.kind != .hunk
        let declarationLine = symbol.line
        // From the diff, not from the file.
        let hunkLines = symbol.kind == .hunk ? symbol.diff?.lines : nil
        task = Task {
            var texts = known
            if texts == nil, let hunkLines {
                let made = await Task.detached(priority: priority) {
                    CodeBlock.diffTexts(hunkLines, fileExtension: fileExtension, highlighted: highlighted)
                }.value
                self.texts = made
                texts = made
            }
            if texts == nil {
                let plain: String
                var fromPreview = false
                if let loaded = await FileTextCache.shared.code(of: range, in: file, priority: priority) {
                    plain = CodePieces.trimmingTrailingWhitespace(loaded.code)
                    firstLine = loaded.firstLine
                    indent = loaded.indent
                } else {
                    plain = TabExpansion.expand(preview)
                    fromPreview = true  // starts at the declaration
                }
                // Its line in the code: after any comment above the definition.
                let dropped = dropsDeclaration ? (fromPreview ? 0 : max(0, declarationLine - firstLine)) : nil
                let made = await Task.detached(priority: priority) {
                    CodeBlock.texts(plain, leavingOut: dropped, fileExtension: fileExtension, highlighted: highlighted)
                }.value
                self.texts = made
                texts = made
            }
            guard let texts, !Task.isCancelled else { return }
            let indent = hunkLines == nil ? self.indent : 0  // a hunk's lines are the diff's
            let laidOut = await Task.detached(priority: priority) {
                texts.map { CodePieceLayout($0, key: key, indent: indent) }
            }.value
            guard !Task.isCancelled, layoutKey == key else { return }
            layouts = laidOut
        }
    }

    /// The code's pieces, without line `dropped` (0-based; the declaration, which the title shows),
    /// each numbered with its lines in the whole code, so line numbers and taps stay right. Empty when
    /// that line was all there is.
    nonisolated static func texts(_ plain: String, leavingOut dropped: Int?, fileExtension: String,
                                  highlighted: Bool) -> [CodeText] {
        let lines = plain.components(separatedBy: "\n")
        guard let dropped, dropped < lines.count else {
            return CodePieces.texts(plain, fileExtension: fileExtension, highlighted: highlighted)
        }
        var result: [CodeText] = []
        if dropped > 0 {
            result += CodePieces.texts(lines[..<dropped].joined(separator: "\n"), fileExtension: fileExtension,
                                       highlighted: highlighted)
        }
        let after = lines[(dropped + 1)...].joined(separator: "\n")
        if !after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result += CodePieces.texts(after, fileExtension: fileExtension, highlighted: highlighted).map {
                CodeText(string: $0.string, runs: $0.runs, firstLine: $0.firstLine + dropped + 1)
            }
        }
        return result
    }

    /// A hunk's lines, colored as its file's, each marked added, removed or unchanged with its number.
    nonisolated static func diffTexts(_ lines: [UnifiedDiff.Line], fileExtension: String,
                                      highlighted: Bool) -> [CodeText] {
        let plain = lines.map { TabExpansion.expand($0.text) }.joined(separator: "\n")
        let marks = lines.map { line in
            DiffLineMark(kind: line.kind, number: line.kind == .removed ? line.oldNumber : line.newNumber ?? line.oldNumber)
        }
        return CodePieces.texts(plain, fileExtension: fileExtension, highlighted: highlighted).map { piece in
            let count = piece.string.split(separator: "\n", omittingEmptySubsequences: false).count
            let start = min(piece.firstLine, marks.count)
            let end = min(start + count, marks.count)
            return CodeText(string: piece.string, runs: piece.runs, firstLine: piece.firstLine,
                            diffLines: Array(marks[start..<end]))
        }
    }

    /// Stands in until the code is laid out: its first lines, without the declaration.
    var placeholder: String {
        let preview = TabExpansion.expand(symbol.preview)
        guard symbol.kind != .file, symbol.kind != .lines, symbol.kind != .hunk else { return preview }
        return preview.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
    }

    /// Kept when its layout goes: its stand-in is that tall, so coming back into view doesn't push the
    /// list.
    private(set) var rememberedHeight: (key: CodeLayoutKey, height: CGFloat)?

    /// Off screen for a while: it's made again when it comes back.
    func discardLayout() {
        if let layouts, let layoutKey {
            rememberedHeight = (layoutKey, layouts.reduce(0) { $0 + $1.height })
        }
        task?.cancel()
        layoutKey = nil
        layouts = nil
    }
}

/// See `CodeBlockStore.emptied`.
@Observable
private final class EmptiedBlocks {
    var count = 0
}

/// The list's blocks, made as symbols scroll in. Not observed. Kept by what they show (the file, the
/// part of it, and how), not by the symbol's id: a new list moves those, which gave a row another
/// symbol's block.
private final class CodeBlockStore {
    private struct Key: Hashable {
        let file: URL
        let range: NSRange
        let kind: CodeSymbol.Kind
        /// The declaration's, which a symbol's block leaves out.
        let line: Int
        /// Changed text is another block.
        let fileVersion: Int
    }

    /// Set as the list is drawn.
    var symbols: [CodeSymbol] = []
    /// Counts the blocks on screen found to have nothing in them, so the list's heights follow.
    let emptied = EmptiedBlocks()
    private var blocks: [Key: CodeBlock] = [:]
    private var theme = SyntaxTheme.none
    /// In `symbols`, for loading ahead.
    private var positions: [Int: Int] = [:]
    private var positionsKey: [Int?] = []

    /// How many of the next symbols to prepare when one comes into view.
    static let lookahead = 6
    /// Not collapsed: only those are prepared ahead.
    var isShown: @MainActor (CodeSymbol) -> Bool = { _ in true }

    /// Another theme starts the blocks over.
    func use(theme: SyntaxTheme) {
        if theme != self.theme {
            blocks.removeAll()
            laidOut.removeAll()
            laidOutOrder.removeAll()
        }
        self.theme = theme
    }

    func block(for symbol: CodeSymbol) -> CodeBlock {
        let range = shownRange(of: symbol)
        let key = Key(file: symbol.fileURL, range: range, kind: symbol.kind, line: symbol.line,
                      fileVersion: symbol.fileVersion)
        if let block = blocks[key] { return block }
        let block = CodeBlock(symbol: symbol, range: range, fileExtension: symbol.fileURL.pathExtension, theme: theme,
                              estimatedLines: estimatedLines(of: symbol))
        blocks[key] = block
        return block
    }

    /// Up to the next symbol of its file, less its own declaration and a blank line. `nil` for the last
    /// in its file, which nothing bounds.
    private func estimatedLines(of symbol: CodeSymbol) -> Int? {
        guard symbol.kind != .file, symbol.kind != .lines,
              let position = positions[symbol.id], position + 1 < symbols.count else { return nil }
        let next = symbols[position + 1]
        guard next.kind != .file, next.kind != .lines, next.fileURL == symbol.fileURL, next.line > symbol.line
        else { return nil }
        return max(0, next.line - symbol.line - 2)
    }

    /// For the table's estimate: `estimatedLines`, or its preview's.
    func estimatedLineCount(of symbol: CodeSymbol) -> Int {
        updatePositions()
        if let lines = estimatedLines(of: symbol) { return lines }
        return max(1, symbol.preview.split(separator: "\n", omittingEmptySubsequences: false).count - 1)
    }

    /// A type stops where its first member starts: the members follow as their own blocks. In search
    /// results, where they don't, the type is whole.
    func shownRange(of symbol: CodeSymbol) -> NSRange {
        updatePositions()
        guard let position = positions[symbol.id], position + 1 < symbols.count else { return symbol.range }
        let next = symbols[position + 1]
        guard next.kind != .file, next.kind != .lines, next.fileURL == symbol.fileURL,
              next.range.location > symbol.range.location, NSMaxRange(next.range) <= NSMaxRange(symbol.range)
        else { return symbol.range }
        return NSRange(location: symbol.range.location, length: next.range.location - symbol.range.location)
    }

    func symbol(withID id: Int) -> CodeSymbol? {
        updatePositions()
        return positions[id].map { symbols[$0] }
    }

    private func updatePositions() {
        // A new list is a new array (ids stay the same from one to the next).
        let buffer = symbols.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
        let key: [Int?] = [buffer, symbols.count, symbols.first?.id, symbols.last?.id]
        guard key != positionsKey else { return }
        positionsKey = key
        positions = Dictionary(symbols.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// `nil` until the list's width is known.
    var layoutKey: CodeLayoutKey?

    /// The ones used longest ago let their layouts go.
    static let laidOutLimit = 120
    private var laidOut: [ObjectIdentifier: CodeBlock] = [:]
    /// The one used longest ago first.
    private var laidOutOrder: [ObjectIdentifier] = []

    /// Prepares it first, then the next few below and above it, so they're at their final height before
    /// they're on screen: a block coming in above, then growing, made scrolling up jump.
    func appeared(_ symbol: CodeSymbol) {
        guard let key = layoutKey else { return }
        prepare(symbol, for: key, isVisible: true)
        updatePositions()
        guard let start = positions[symbol.id] else { return }
        let end = min(start + Self.lookahead + 1, symbols.count)
        for next in symbols[(start + 1)..<max(start + 1, end)] where next.kind != .file && isShown(next) {
            prepare(next, for: key, isVisible: false)
        }
        let begin = max(start - Self.lookahead, 0)
        for previous in symbols[begin..<start].reversed() where previous.kind != .file && isShown(previous) {
            prepare(previous, for: key, isVisible: false)
        }
    }

    func prepare(_ symbol: CodeSymbol, for key: CodeLayoutKey, isVisible: Bool) {
        let block = block(for: symbol)
        block.prepare(for: key, isVisible: isVisible)
        let id = ObjectIdentifier(block)
        laidOutOrder.removeAll { $0 == id }
        laidOutOrder.append(id)
        laidOut[id] = block
        while laidOutOrder.count > Self.laidOutLimit {
            laidOut.removeValue(forKey: laidOutOrder.removeFirst())?.discardLayout()
        }
    }
}

/// A symbol's code, or a file's whole text (`isWholeFile`; otherwise a file's entry has nothing). Its
/// block is made here, once it scrolls in.
private struct SymbolCode: View {
    let symbol: CodeSymbol
    /// A file without symbols: its whole text shows while it's unfolded.
    let isWholeFile: Bool
    let store: CodeBlockStore
    let peek: CodePeek
    let blames: BlameStore
    let collapsed: CollapsedCodeStore
    let scope: String
    let onTap: @MainActor () -> Void
    let onTapAt: @MainActor (PageAnchor) -> Void
    /// Read so a new theme makes it take its new block.
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        VStack(spacing: 0) {
            if isShown {
                let block = store.block(for: symbol)
                SymbolCodeText(block: block, peek: peek, blames: blames, file: symbol.fileURL,
                               layoutKey: store.layoutKey, onTap: onTap, onTapAt: onTapAt)
                    .onAppear { store.appeared(symbol) }
                    // A new theme's block, or its file's new text's, while this is on screen.
                    .onChange(of: ObjectIdentifier(block)) { store.appeared(symbol) }
                    // A one-line symbol after all: its row closes up.
                    .onChange(of: block.layouts?.isEmpty == true) { _, isEmpty in
                        if isEmpty { store.emptied.count += 1 }
                    }
            }
        }
    }

    /// A file's entry has nothing under its title, unless it's a whole file.
    private var isShown: Bool {
        if isWholeFile {
            return !collapsed.isHidden(symbol, scope: scope)
                && !collapsed.isFileCollapsed(symbol.fileURL, scope: scope)
        }
        return symbol.kind != .file && !collapsed.isHidden(symbol, scope: scope)
            && !collapsed.isCollapsed(symbol)
    }
}

struct CodeTextActions {
    let onSearch: @MainActor (String) -> Void
    let onFindOccurrences: (@MainActor (OccurrenceTerm) -> Void)?
    /// A range of a file, and the file's text the range is in.
    let onComment: (@MainActor (NSRange, URL, NSString) -> Void)?
    /// A file's title: just its path.
    var onCommentOnFile: (@MainActor (URL) -> Void)? = nil
    var onCommentOnFolder: (@MainActor (String) -> Void)? = nil
    /// A diff's hunk: a comment on its change.
    var onCommentOnDiff: (@MainActor (CodeSymbol) -> Void)? = nil
}

/// The long-press menu of a symbol's title or code: a small preview (tap it to open the card), Show in
/// Code Level (on a results page), Show History, then the items a page's text menu has, for the title
/// or for all the block shows. UIKit's, made only when it opens: SwiftUI's was made for every row each
/// time it was drawn.
private struct CodeMenu {
    enum Part { case title, code }

    let symbol: CodeSymbol
    let part: Part
    let onOpen: @MainActor (CodeSymbol) -> Void
    /// A results page's (see `SymbolsView.onShowInCodeLevel`).
    let onShowInCodeLevel: (@MainActor (CodeSymbol) -> Void)?
    let onShowHistory: (@MainActor (URL) -> Void)?
    let textActions: CodeTextActions?
    /// What its block shows, worked out when an item is chosen.
    let codeRange: @MainActor () -> NSRange
    /// A file's title: Collapse All or Expand All in it.
    let levelAction: UIAction?

    func menu() -> UIMenu {
        let file = symbol.fileURL
        // No Open: tapping the preview opens the card.
        var first: [UIMenuElement] = []
        if let onShowInCodeLevel {
            first.append(action("Show in Code Level", "list.bullet.indent") { onShowInCodeLevel(symbol) })
        }
        if let onShowHistory {
            first.append(action("Show History", "clock.arrow.circlepath") {
                onShowHistory(file)
            })
        }
        if part == .title, let levelAction {
            first.append(levelAction)
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: first),
            UIMenu(options: .displayInline, children: symbol.diff.map(diffItems) ?? textItems),
        ])
    }

    /// The title and first lines.
    func preview(style: CodeTextStyle) -> UIViewController {
        let file = symbol.fileURL
        let controller = UIHostingController(rootView: CodeMenuPreview(symbol: symbol, fileExtension: file.pathExtension)
            .environment(\.codeTextStyle, style))
        controller.preferredContentSize = controller.sizeThatFits(in: CGSize(width: 320, height: 600))
        return controller
    }

    private func action(_ title: String.LocalizationValue, _ image: String,
                        _ handler: @escaping @MainActor () -> Void) -> UIAction {
        UIAction(title: String(localized: title), image: UIImage(systemName: image)) { _ in handler() }
    }

    /// A title's text is known at once; the code's is read from its file when an item is chosen.
    private var textItems: [UIMenuElement] {
        var items: [UIMenuElement] = []
        switch part {
        case .title:
            let text = symbol.kind == .file ? symbol.name : CodeHeader.declaration(of: symbol)
            // No Definition: the title is the definition.
            if let occurrences { items.append(occurrences) }
            if symbol.kind == .file, let onCommentOnFile = textActions?.onCommentOnFile {
                let file = symbol.fileURL
                items.append(action("Comment", "text.bubble") { onCommentOnFile(file) })
            }
            if symbol.kind != .file, symbol.isDownloaded, let onComment = textActions?.onComment {
                items.append(action("Comment", "text.bubble") {
                    withFileText { fileText in
                        if let range = Self.declarationRange(of: symbol, in: fileText) {
                            onComment(range, symbol.fileURL, fileText)
                        }
                    }
                })
            }
            items.append(action("Copy", "doc.on.doc") { UIPasteboard.general.string = text })
            items.append(action("Share", "square.and.arrow.up") { TextSharer.share(text) { _ in } })
        case .code:
            if let onSearch = textActions?.onSearch {
                items.append(action("Definition", "magnifyingglass") {
                    withCode { range, fileText in
                        // A long selection searches with its start, as on a page.
                        let head = NSRange(location: range.location, length: min(range.length, 500))
                        if let query = SymbolSearch.query(fromSelection: fileText.substring(with: head)) {
                            onSearch(query)
                        }
                    }
                })
            }
            if let occurrences { items.append(occurrences) }
            if let onComment = textActions?.onComment {
                items.append(action("Comment", "text.bubble") {
                    withCode { range, fileText in onComment(range, symbol.fileURL, fileText) }
                })
            }
            items.append(action("Copy", "doc.on.doc") {
                withCode { range, fileText in UIPasteboard.general.string = fileText.substring(with: range) }
            })
            items.append(action("Share", "square.and.arrow.up") {
                withCode { range, fileText in TextSharer.share(fileText.substring(with: range)) { _ in } }
            })
        }
        return items
    }

    /// Of the name as code has it: `Refresh` for `Foo.Refresh`. (A file's name, a CSS selector and an
    /// HTML element's aren't made of such parts.)
    private var occurrences: UIAction? {
        let isWhole = [.file, .lines, .rule, .element].contains(symbol.kind)
        let name = isWhole ? symbol.name : SymbolSearch.definedNames(in: symbol.name).first ?? symbol.name
        guard let onFind = textActions?.onFindOccurrences, let term = Occurrences.term(fromSelection: name)
        else { return nil }
        return action("Occurrences", "text.magnifyingglass") { onFind(OccurrenceTerm(text: term, identifier: nil)) }
    }

    /// Copy and Share the change as a unified diff (a file's path for its title). Its text is the
    /// diff's, not the file's.
    private func diffItems(_ diff: DiffPart) -> [UIMenuElement] {
        let text = diff.lines.isEmpty ? diff.path : DiffContents.unified(diff.lines, header: symbol.name)
        var items: [UIMenuElement] = []
        if !diff.lines.isEmpty, let onCommentOnDiff = textActions?.onCommentOnDiff {
            let symbol = symbol
            items.append(action("Comment", "text.bubble") { onCommentOnDiff(symbol) })
        }
        items.append(action("Copy", "doc.on.doc") { UIPasteboard.general.string = text })
        items.append(action("Share", "square.and.arrow.up") { TextSharer.share(text) { _ in } })
        return items
    }

    /// The code's range and its file's text, once read.
    private func withCode(_ body: @escaping @MainActor (NSRange, NSString) -> Void) {
        let range = codeRange()
        withFileText { fileText in
            guard range.length > 0, NSMaxRange(range) <= fileText.length else { return }
            body(range, fileText)
        }
    }

    private func withFileText(_ body: @escaping @MainActor (NSString) -> Void) {
        let file = symbol.fileURL
        Task {
            if let text = await FileTextCache.shared.text(of: file) { body(text as NSString) }
        }
    }

    /// The title's line in its file, without the spaces around it.
    static func declarationRange(of symbol: CodeSymbol, in text: NSString) -> NSRange? {
        var line = 1
        var index = 0
        while line < symbol.line {
            let found = text.range(of: "\n", options: .literal, range: NSRange(location: index, length: text.length - index))
            guard found.location != NSNotFound else { return nil }
            index = NSMaxRange(found)
            line += 1
        }
        var end = text.range(of: "\n", options: .literal, range: NSRange(location: index, length: text.length - index)).location
        if end == NSNotFound { end = text.length }
        let blanks = CharacterSet.whitespacesAndNewlines
        while index < end, let scalar = UnicodeScalar(text.character(at: index)), blanks.contains(scalar) { index += 1 }
        while end > index, let scalar = UnicodeScalar(text.character(at: end - 1)), blanks.contains(scalar) { end -= 1 }
        return end > index ? NSRange(location: index, length: end - index) : nil
    }
}

private struct CodeMenuPreview: View {
    let symbol: CodeSymbol
    let fileExtension: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(symbol.name, systemImage: symbol.kind.systemImage)
                .font(.headline)
                .lineLimit(1)
            CodePreviewText(symbol: symbol, fileExtension: fileExtension)
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .background(Color(uiColor: RawTextStyle.backgroundColor))
    }
}

struct CodePreviewText: View {
    let symbol: CodeSymbol
    let fileExtension: String
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        Text(SyntaxColoring.shared.attributed(TabExpansion.expand(symbol.preview), fileExtension: fileExtension,
                                              theme: codeTextStyle.theme))
            .font(codeTextStyle.previewFont)
            .foregroundStyle(Color(uiColor: RawTextStyle.textColor))
            .lineLimit(SymbolIndexer.previewLineCount)
    }
}

/// Its name, and its path in full, wrapped.
private struct FilePathPreview: View {
    let name: String
    let path: String

    static func controller(name: String, path: String) -> UIViewController {
        let controller = UIHostingController(rootView: FilePathPreview(name: name, path: path))
        controller.preferredContentSize = controller.sizeThatFits(in: CGSize(width: 320, height: 600))
        return controller
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(name, systemImage: "doc")
                .font(.headline)
                .lineLimit(1)
            Text(verbatim: path)
                .font(.subheadline.monospaced())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
    }
}

/// Drawn from Core Text layouts made in the background (`CodePieceLayout`), so scrolling a block in
/// neither measures nor shapes text. Long code is several pieces of `CodePieces.linesPerPiece` lines in
/// a lazy stack.
private struct SymbolCodeText: View {
    let block: CodeBlock
    let peek: CodePeek
    /// Its file's, while the peek shows it.
    let blames: BlameStore
    let file: URL
    let layoutKey: CodeLayoutKey?
    /// An occurrences page's word, or else the identifier highlighted on pages.
    @Environment(\.codeMark) private var codeMark
    @Environment(HighlightState.self) private var highlights: HighlightState?
    /// Around the code, or before it's laid out: opens the page at the top.
    let onTap: @MainActor () -> Void
    /// Opens the page at the line tapped.
    let onTapAt: @MainActor (PageAnchor) -> Void
    @Environment(\.codeTextStyle) private var codeTextStyle

    /// A one-line symbol: its declaration is all of it.
    private var isEmpty: Bool {
        if let layouts = block.layouts { layouts.isEmpty } else { block.placeholder.isEmpty }
    }

    var body: some View {
        code
            .font(codeTextStyle.swiftUIFont)
            .foregroundStyle(Color(uiColor: RawTextStyle.textColor))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, RawTextStyle.insets.left)
            .padding(.vertical, isEmpty ? 0 : 8)
            .background(Color(uiColor: RawTextStyle.backgroundColor))
            .contentShape(Rectangle())
            .onTapGesture { tapped(onTap) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(block.symbol.spokenDescription)
            .accessibilityHint(Text("Opens its page"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            // Laid out again for another width, font, colors or appearance.
            .task(id: layoutKey) {
                if let layoutKey { block.prepare(for: layoutKey, isVisible: true) }
            }
            // The title's number, just above the first line, so it scrolls with the code while the
            // title stays pinned.
            .overlay(alignment: .topLeading) {
                PeekLineNumber(peek: peek, line: block.symbol.line)
                    .alignmentGuide(.top) { $0[.bottom] + SymbolTitle.minHeight / 2 - $0.height / 2 }
            }
            // The first time it shows for this file, and for its text once that changes.
            .task(id: peek.isBlameShown ? block.symbol.fileVersion : nil) {
                if peek.isBlameShown { await blames.load(file, version: block.symbol.fileVersion) }
            }
    }

    /// While the blame stays open, a tap closes it (and opens nothing).
    private func tapped(_ action: @MainActor () -> Void) {
        if peek.isLocked { peek.close() } else { action() }
    }

    @ViewBuilder
    private var code: some View {
        if let layouts = block.layouts, layouts.count > 1 {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(layouts.indices, id: \.self) { index in
                    piece(layouts[index])
                }
            }
        } else if let layout = block.layouts?.first {
            piece(layout)
        } else if isEmpty {
            Color.clear.frame(height: 0)
        } else if let remembered = block.rememberedHeight, remembered.key == layoutKey {
            // Laid out before: as tall as it was, so it doesn't grow once it's laid out again.
            Text(verbatim: block.placeholder)
                .frame(height: remembered.height, alignment: .topLeading)
                .clipped()
        } else if let lines = block.estimatedLines, lines > 0, let layoutKey {
            // About as tall as it'll be: coming in shorter and growing, rows above kept moving the list
            // on scrolling up.
            Text(verbatim: block.placeholder)
                .frame(height: CGFloat(lines) * layoutKey.style.lineHeight, alignment: .topLeading)
                .clipped()
        } else {
            Text(verbatim: block.placeholder)
        }
    }

    /// While peeking, slid right with its line numbers.
    private func piece(_ layout: CodePieceLayout) -> some View {
        CodePieceView(layout: layout, firstFileLine: block.firstLine, isPeeking: peek.isActive,
                      blame: peek.isBlameShown ? blames.blame(for: file, version: block.symbol.fileVersion) : nil,
                      mark: codeMark ?? highlights?.current?.name)
            .contentShape(Rectangle())
            // Where in the piece (for the line) and where on screen (for where it goes on the page).
            .gesture(
                SpatialTapGesture(coordinateSpace: .local)
                    .simultaneously(with: SpatialTapGesture(coordinateSpace: .global))
                    .onEnded { value in
                        guard let local = value.first?.location, let screen = value.second?.location,
                              let found = layout.line(atY: local.y)
                        else { return tapped(onTap) }
                        tapped { onTapAt(PageAnchor(line: found.line, screenY: screen.y - (local.y - found.top))) }
                    }
            )
    }
}

/// The symbol at the top, and the bar's tracking. Not observed: updated every scroll frame.
private final class ScrollTracking {
    var tracker = BarCollapseTracker()
    var centeredID: Int?
    /// The list has moved to where it starts: later changes are the reader's.
    var isPositioned = false
}

/// A new `token` scrolls again, even to the same card.
nonisolated struct SymbolScrollRequest: Equatable, Sendable {
    let id: Int
    let token = UUID()

    init(_ id: Int) {
        self.id = id
    }
}

/// The blame's strip, left of the line numbers, over the list (it doesn't slide with it). Tap a line's
/// blame for its commit; for a project that isn't cloned, it offers Clone. Observes the peek and the
/// blame itself, so the list doesn't redraw.
private struct BlameStrip: View {
    let peek: CodePeek
    let blames: BlameStore
    let onTap: @MainActor (CGPoint) -> Void
    /// Goes to the sidebar, where Clone is.
    let onClone: (@MainActor () -> Void)?

    var body: some View {
        if peek.isBlameShown {
            ZStack {
                if peek.isLocked {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .global) { onTap($0) }
                        // A swipe left closes it here too.
                        .gesture(DragGesture(coordinateSpace: .global)
                            .onChanged { peek.follow($0.translation.width) }
                            .onEnded { _ in peek.end() })
                }
                if blames.needsClone, let onClone {
                    Button(action: onClone) {
                        Label("Clone for Blame", systemImage: "arrow.down.circle")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if blames.isLoading {
                    // Until the blame comes, the strip isn't just empty.
                    ProgressView()
                        .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: blames.isLoading)
            .frame(width: CodePeek.blameWidth)
            .frame(maxHeight: .infinity)
            .transition(.opacity)
        }
    }
}

/// Before a diff's file's name: added (green plus), deleted (red minus), modified (orange pencil),
/// renamed or copied (blue arrow).
struct ChangeBadge: View {
    let change: GitChange.Kind

    var body: some View {
        Image(systemName: symbol)
            .font(.subheadline)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, color)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        switch change {
        case .added: "plus.circle.fill"
        case .deleted: "minus.circle.fill"
        case .modified: "pencil.circle.fill"
        case .renamed: "arrow.right.circle.fill"
        case .copied: "doc.on.doc.fill"
        case .typeChanged: "arrow.triangle.2.circlepath.circle.fill"
        }
    }

    private var color: Color {
        switch change {
        case .added: .green
        case .deleted: .red
        case .modified: .orange
        case .renamed, .copied: .blue
        case .typeChanged: .purple
        }
    }

    private var label: Text {
        switch change {
        case .added: Text("Added")
        case .deleted: Text("Deleted")
        case .modified: Text("Modified")
        case .renamed: Text("Renamed")
        case .copied: Text("Copied")
        case .typeChanged: Text("Type changed")
        }
    }
}
