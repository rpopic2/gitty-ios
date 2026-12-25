import SwiftUI
import UIKit

/// A symbol's title (pinned while its code scrolls under it) and code, or a folder's header (a row, no
/// title).
struct CodeTableSection: Equatable {
    let id: Int
    /// A title that sticks to the top.
    let hasHeader: Bool
    /// A symbol's code, a file's whole text, or a folder's header.
    let hasRow: Bool
}

struct CodeTableScrollRequest: Equatable {
    let id: Int
    let token = UUID()

    init(_ id: Int) {
        self.id = id
    }
}

/// A section's title, or its row.
enum CodeTableMenuPart {
    case title, row
}

/// Made as it opens. `preview` is `nil` for the cell itself, lifted.
struct CodeTableMenu {
    let menu: UIMenu
    let preview: (@MainActor () -> UIViewController)?
    /// A tap on the preview opens the symbol's card. `nil`: it just closes.
    var onPreviewTap: (@MainActor () -> Void)? = nil
}

/// For the bar collapsing (`BarCollapseTracker`).
struct CodeTableScroll {
    let offset: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    let isUserScrolling: Bool
    let isCoasting: Bool
    let contentHeight: CGFloat
}

/// The Code level's list in UIKit: a table whose section headers stick to the top, each title and row a
/// SwiftUI view (`UIHostingConfiguration`). Only the rows on screen are made: SwiftUI's lazy stack took
/// half a second for a new list.
struct CodeTable: UIViewRepresentable {
    let sections: [CodeTableSection]
    /// With what they need from the environment, which cells don't get.
    let header: @MainActor (Int) -> AnyView
    let row: @MainActor (Int) -> AnyView
    /// Out to the screen's edges; the content stays in the safe area.
    let rowBackground: @MainActor (Int) -> Color
    /// No height now (a collapsed symbol's code).
    let isRowEmpty: @MainActor (Int) -> Bool
    /// Asked for only as it opens (SwiftUI's was made every time a row was drawn).
    let menu: @MainActor (Int, CodeTableMenuPart) -> CodeTableMenu?
    /// Before they're made.
    let estimatedRowHeight: @MainActor (Int) -> CGFloat
    let estimatedHeaderHeight: @MainActor (Int) -> CGFloat
    /// Where the list starts, asked once (`nil`: the top).
    let initialID: @MainActor () -> Int?
    let scrollRequest: CodeTableScrollRequest?
    /// For the bar.
    let bottomInset: CGFloat
    /// Reported once the list is where it starts.
    let onTopSectionChange: @MainActor (Int) -> Void
    /// Later top sections are the reader's.
    let onPositioned: @MainActor () -> Void
    let onScroll: @MainActor (CodeTableScroll) -> Void
    let onBeginDragging: @MainActor (CGFloat) -> Void
    let onScrollingChange: (@MainActor (Bool) -> Void)?
    /// Reads what rows' heights depend on (what's collapsed), to be told when it changes.
    let observeHeights: @MainActor () -> Void
    /// A drag sideways.
    let peek: Peek
    /// Sections given to the table at a time, more as it nears its end (`nil`: all). UIKit adds up
    /// those before a section to place it, and goes through all on each resize: thousands of results
    /// hung for over a second.
    var pageSize: Int? = nil

    /// See `PeekPan`.
    struct Peek {
        let shouldBegin: @MainActor (_ startX: CGFloat, _ velocity: CGPoint) -> Bool
        let onChange: @MainActor (CGFloat) -> Void
        let onEnd: @MainActor () -> Void
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CodeTableView {
        let table = CodeTableView(frame: .zero, style: .plain)
        table.backgroundColor = .clear
        // The content is kept in the safe area by `CodeTableView.sideInsets`; backgrounds go to the
        // edges.
        table.insetsContentViewsToSafeArea = false
        table.onSideInsetsChange = { [weak coordinator = context.coordinator] in coordinator?.refreshVisible() }
        table.onLayout = { [weak coordinator = context.coordinator] in coordinator?.holdTitle() }
        // The peek draws the numbers and blame left of the table, which would clip them away.
        table.clipsToBounds = false
        table.separatorStyle = .none
        table.allowsSelection = false
        table.sectionHeaderTopPadding = 0
        table.sectionFooterHeight = 0
        table.estimatedSectionFooterHeight = 0
        table.estimatedRowHeight = 120
        table.estimatedSectionHeaderHeight = SymbolTitleHeight.symbol
        // A row grows as its code is laid out.
        table.selfSizingInvalidation = .enabledIncludingConstraints
        table.register(UITableViewCell.self, forCellReuseIdentifier: Coordinator.cellID)
        table.register(CodeTableHeaderView.self, forHeaderFooterViewReuseIdentifier: Coordinator.headerID)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        context.coordinator.trackHeights()
        // The current handlers, through the coordinator's parent.
        let pan = context.coordinator.peekPan
        let coordinator = context.coordinator
        pan.shouldBegin = { [weak coordinator] in coordinator?.parent.peek.shouldBegin($0, $1) ?? false }
        pan.onChange = { [weak coordinator] in coordinator?.parent.peek.onChange($0) }
        pan.onEnd = { [weak coordinator] in coordinator?.parent.peek.onEnd() }
        table.addGestureRecognizer(pan.recognizer)
        return table
    }

    func updateUIView(_ table: CodeTableView, context: Context) {
        let coordinator = context.coordinator
        // Scrolling from here is reported after this update (see `scrollViewDidScroll`).
        coordinator.isInSwiftUIUpdate = true
        defer { coordinator.isInSwiftUIUpdate = false }
        coordinator.parent = self
        if table.contentInset.bottom != bottomInset { table.contentInset.bottom = bottomInset }
        coordinator.update(sections)
        if let scrollRequest, scrollRequest != coordinator.lastScrollRequest {
            coordinator.lastScrollRequest = scrollRequest
            coordinator.scroll(to: scrollRequest.id)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate, UIContextMenuInteractionDelegate {
        static let cellID = "row"
        static let headerID = "title"

        var parent: CodeTable
        weak var table: CodeTableView?
        let peekPan = PeekPan()
        private var sections: [CodeTableSection] = []
        private var indexByID: [Int: Int] = [:]
        /// See `pageSize`.
        private var shownLimit = 0
        private var shown: Int { min(shownLimit, sections.count) }
        var lastScrollRequest: CodeTableScrollRequest?
        private var isPositioned = false
        private var topID: Int?

        init(_ parent: CodeTable) {
            self.parent = parent
        }

        // MARK: Contents

        /// Shows new sections, keeping the one at the top where it was on screen.
        func update(_ new: [CodeTableSection]) {
            guard let table else { return }
            guard new != sections else {
                refreshVisible()
                return
            }
            // Nothing yet: it starts once there's something.
            let isFirst = !isPositioned && !new.isEmpty
            let anchor = isPositioned ? topAnchor() : nil
            sections = new
            indexByID = Dictionary(new.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            let start = isFirst ? parent.initialID() : nil
            if let pageSize = parent.pageSize {
                let needed = start.flatMap { indexByID[$0] }.map { $0 + pageSize } ?? 0
                shownLimit = max(shownLimit, pageSize, needed)
            } else {
                shownLimit = .max
            }
            table.reloadData()
            if isFirst {
                // At the saved place, once the table has its size.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let start { self.scroll(to: start) }
                    self.isPositioned = true
                    self.parent.onPositioned()
                    self.reportTop()
                }
            } else if let anchor {
                restore(anchor)
            }
        }

        /// What's on screen, made again from the current state; the sections are the same.
        func refreshVisible() {
            guard let table else { return }
            for indexPath in table.indexPathsForVisibleRows ?? [] {
                guard indexPath.section < shown, let cell = table.cellForRow(at: indexPath)
                else { continue }
                configure(cell, id: sections[indexPath.section].id)
            }
            // Only those on screen: a big project has tens of thousands.
            for index in visibleSections() where sections[index].hasHeader {
                guard let header = table.headerView(forSection: index) else { continue }
                configure(header, id: sections[index].id)
            }
        }

        /// From the one at the top to the one at the bottom.
        private func visibleSections() -> [Int] {
            guard let table, let first = topIndex() else { return [] }
            let bottom = table.contentOffset.y + table.bounds.height
            var last = first
            while last + 1 < shown, table.rect(forSection: last + 1).minY < bottom { last += 1 }
            return Array(first...last)
        }

        private func configure(_ cell: UITableViewCell, id: Int) {
            let sides = table?.sideInsets ?? .zero
            cell.contentConfiguration = UIHostingConfiguration { parent.row(id) }
                .margins(.vertical, 0)
                .margins(.leading, sides.left)
                .margins(.trailing, sides.right)
                .minSize(width: 0, height: 0)
                .background(parent.rowBackground(id))
        }

        private func configure(_ header: UITableViewHeaderFooterView, id: Int) {
            // Out to the screen's edges, in landscape under the notch too.
            let sides = table?.sideInsets ?? .zero
            header.contentConfiguration = UIHostingConfiguration { parent.header(id) }
                .margins(.vertical, 0)
                .margins(.leading, sides.left)
                .margins(.trailing, sides.right)
                .minSize(width: 0, height: 0)
                .background(.bar)
        }

        func numberOfSections(in tableView: UITableView) -> Int {
            shown
        }

        /// Adds the next page of sections.
        private func showMoreIfNearEnd(_ scrollView: UIScrollView) {
            guard let pageSize = parent.pageSize, let table, shown < sections.count,
                  scrollView.contentOffset.y + scrollView.bounds.height * 3 > scrollView.contentSize.height
            else { return }
            let old = shown
            shownLimit = old + pageSize
            UIView.performWithoutAnimation {
                table.insertSections(IndexSet(old..<shown), with: .none)
            }
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            sections.indices.contains(section) && sections[section].hasRow ? 1 : 0
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellID, for: indexPath)
            cell.backgroundConfiguration = .clear()
            cell.selectionStyle = .none
            configure(cell, id: sections[indexPath.section].id)
            return cell
        }

        func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
            guard sections.indices.contains(section), sections[section].hasHeader,
                  let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: Self.headerID) as? CodeTableHeaderView
            else { return nil }
            header.backgroundConfiguration = .clear()
            header.sectionID = sections[section].id
            if !header.hasMenu {
                header.addInteraction(UIContextMenuInteraction(delegate: self))
                header.hasMenu = true
            }
            configure(header, id: sections[section].id)
            return header
        }

        // MARK: Menus

        /// A row held.
        func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                       point: CGPoint) -> UIContextMenuConfiguration? {
            guard sections.indices.contains(indexPath.section),
                  let made = parent.menu(sections[indexPath.section].id, .row)
            else { return nil }
            return configuration(made)
        }

        /// A title held (headers aren't rows: each has its own interaction).
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let header = interaction.view as? CodeTableHeaderView,
                  let made = parent.menu(header.sectionID, .title)
            else { return nil }
            return configuration(made)
        }

        private func configuration(_ made: CodeTableMenu) -> UIContextMenuConfiguration {
            let preview = made.preview
            let menu = made.menu
            previewTap = made.onPreviewTap
            return UIContextMenuConfiguration(identifier: nil,
                                              previewProvider: preview.map { make in { MainActor.assumeIsolated { make() } } },
                                              actionProvider: { _ in menu })
        }

        private var previewTap: (@MainActor () -> Void)?

        /// A row's preview tapped: the menu closes, then what it opens.
        func tableView(_ tableView: UITableView,
                       willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                       animator: any UIContextMenuInteractionCommitAnimating) {
            commitPreview(animator)
        }

        /// A title's preview tapped.
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                                    animator: any UIContextMenuInteractionCommitAnimating) {
            commitPreview(animator)
        }

        private func commitPreview(_ animator: any UIContextMenuInteractionCommitAnimating) {
            guard let tap = previewTap else { return }
            animator.preferredCommitStyle = .dismiss
            animator.addCompletion { tap() }
        }

        func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
            sections.indices.contains(section) && sections[section].hasHeader ? UITableView.automaticDimension : 0
        }

        func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
            guard sections.indices.contains(section), sections[section].hasHeader else { return 0 }
            return parent.estimatedHeaderHeight(sections[section].id)
        }

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            guard sections.indices.contains(indexPath.section) else { return 0 }
            return parent.isRowEmpty(sections[indexPath.section].id) ? 0 : UITableView.automaticDimension
        }

        func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
            guard sections.indices.contains(indexPath.section) else { return 0 }
            let id = sections[indexPath.section].id
            return parent.isRowEmpty(id) ? 0 : parent.estimatedRowHeight(id)
        }

        func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
            0
        }

        func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
            nil
        }

        /// Each change takes the rows' new heights, then watches again.
        func trackHeights() {
            withObservationTracking {
                parent.observeHeights()
            } onChange: { [weak self] in
                // Where the list is as the change is made (see `heldTitle`).
                MainActor.assumeIsolated { self?.heldTitle = self?.topAnchor() }
                Task { @MainActor in
                    guard let self, let table = self.table else { return }
                    self.trackHeights()
                    UIView.performWithoutAnimation {
                        table.performBatchUpdates(nil)
                        self.holdTitle()
                    }
                    // The row's cell resizes itself after this.
                    try? await Task.sleep(for: .milliseconds(250))
                    self.heldTitle = nil
                }
            }
        }

        // MARK: Places

        /// The section at the top as its code is collapsed, and how far its start was above the
        /// screen's top. Its title is held there after every layout, for a moment or until a drag: the
        /// collapsed row's cell also resizes itself, and UIKit then scrolled the list past it.
        private var heldTitle: (id: Int, offset: CGFloat)?

        /// The held title's code closed under the screen's top: back to its start.
        func holdTitle() {
            guard let held = heldTitle, let table, let index = indexByID[held.id], index < shown else { return }
            let rect = table.rect(forSection: index)
            guard rect.height <= held.offset else { return }  // still in its code: nothing moved
            let y = clamped(rect.minY - table.adjustedContentInset.top)
            if abs(table.contentOffset.y - y) > 0.5 { table.contentOffset.y = y }
        }

        /// The last section starting above the top of the screen.
        private func topIndex() -> Int? {
            guard let table, shown > 0 else { return nil }
            let y = table.contentOffset.y + table.adjustedContentInset.top + 1
            var low = 0, high = shown - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if table.rect(forSection: middle).minY <= y { low = middle } else { high = middle - 1 }
            }
            return low
        }

        /// `offset`: how far its start is above the top of the screen.
        private func topAnchor() -> (id: Int, offset: CGFloat)? {
            guard let table, let index = topIndex() else { return nil }
            let top = table.contentOffset.y + table.adjustedContentInset.top
            return (sections[index].id, top - table.rect(forSection: index).minY)
        }

        /// Back where it was: reloading forgets the heights, and the estimates above it moved it.
        private func restore(_ anchor: (id: Int, offset: CGFloat)) {
            guard let table, let index = indexByID[anchor.id], index < shown else { return }
            table.layoutIfNeeded()
            for _ in 0..<2 {
                let y = table.rect(forSection: index).minY + anchor.offset - table.adjustedContentInset.top
                table.setContentOffset(CGPoint(x: 0, y: clamped(y)), animated: false)
                table.layoutIfNeeded()  // the rows it lands on measured: their real heights
            }
        }

        /// Twice: the first jump measures the rows it lands on, which moves the section.
        func scroll(to id: Int) {
            guard let table, let index = indexByID[id] else { return }
            if index >= shown, let pageSize = parent.pageSize {
                shownLimit = index + pageSize
                table.reloadData()
            }
            table.layoutIfNeeded()
            for _ in 0..<2 {
                let y = table.rect(forSection: index).minY - table.adjustedContentInset.top
                table.setContentOffset(CGPoint(x: 0, y: clamped(y)), animated: false)
                table.layoutIfNeeded()
            }
        }

        private func clamped(_ y: CGFloat) -> CGFloat {
            guard let table else { return y }
            let top = -table.adjustedContentInset.top
            let bottom = max(top, table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom)
            return min(max(y, top), bottom)
        }

        private func reportTop() {
            guard isPositioned, let index = topIndex() else { return }
            let id = sections[index].id
            guard id != topID else { return }
            topID = id
            parent.onTopSectionChange(id)
        }

        // MARK: Scrolling

        /// In `updateUIView`.
        var isInSwiftUIUpdate = false
        private var isScrollReportPending = false

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            // Reported once the update is over: during it, it changed the bar's state ("Modifying state
            // during view update").
            if isInSwiftUIUpdate {
                guard !isScrollReportPending else { return }
                isScrollReportPending = true
                DispatchQueue.main.async { [weak self, weak scrollView] in
                    guard let self, let scrollView else { return }
                    self.isScrollReportPending = false
                    self.scrollViewDidScroll(scrollView)
                }
                return
            }
            let inset = scrollView.adjustedContentInset
            parent.onScroll(CodeTableScroll(
                offset: scrollView.contentOffset.y,
                top: -inset.top,
                bottom: scrollView.contentSize.height - scrollView.bounds.height + inset.bottom,
                isUserScrolling: scrollView.isTracking || scrollView.isDecelerating,
                isCoasting: scrollView.isDecelerating,
                contentHeight: scrollView.contentSize.height
            ))
            reportTop()
            showMoreIfNearEnd(scrollView)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            heldTitle = nil  // the reader's scrolling from here
            parent.onScrollingChange?(true)
            parent.onBeginDragging(scrollView.contentOffset.y)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { parent.onScrollingChange?(false) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            parent.onScrollingChange?(false)
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            parent.onScrollingChange?(false)
        }

        func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
            parent.onScrollingChange?(false)
        }
    }
}

/// Before they're made, for the table's estimates.
enum SymbolTitleHeight {
    static let symbol: CGFloat = 28
    static let file: CGFloat = 44
}

/// The Code level's table, as wide as the window (under the notch in landscape), its content kept in by
/// the safe area.
final class CodeTableView: UITableView {
    /// The window's safe area, left and right, not worked out from the table's place: the peek slides
    /// it, and would remake its rows every frame.
    private(set) var sideInsets: UIEdgeInsets = .zero
    /// It turned: the rows on screen are made again.
    var onSideInsetsChange: (@MainActor () -> Void)?
    var onLayout: (@MainActor () -> Void)?

    override func layoutSubviews() {
        let safe = window?.safeAreaInsets ?? .zero
        let sides = UIEdgeInsets(top: 0, left: safe.left, bottom: 0, right: safe.right)
        if sides != sideInsets {
            sideInsets = sides
            onSideInsetsChange?()
        }
        super.layoutSubviews()
        onLayout?()
    }
}

final class CodeTableHeaderView: UITableViewHeaderFooterView {
    var sectionID = 0
    var hasMenu = false
}
