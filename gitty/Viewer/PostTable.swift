import SwiftUI
import UIKit

struct PostTableRow {
    nonisolated enum ID: Hashable, Sendable {
        case post, event(String), note
        /// Loads what follows, after this many.
        case more(Int)
    }

    let id: ID
    /// Its row is made and measured again only when this changes, not each time the page is drawn.
    let value: [AnyHashable]
    /// With what it needs from the environment, which cells don't get.
    let content: AnyView
}

/// An issue's page as a UIKit table of SwiftUI rows: the page moves with the keyboard, and stays at its end
/// as rows load, which a `List` can't.
struct PostTable: UIViewRepresentable {
    let rows: [PostTableRow]
    /// Its rows aren't all there yet.
    let isGoingToEnd: Bool
    /// Raised to jump to the end.
    let jumps: Int
    @Binding var isBarHidden: Bool
    /// Above the bar, or on top of the keyboard. 0: there's none.
    let fieldHeight: CGFloat
    /// The comment being changed: the keyboard doesn't cover it.
    let edited: PostTableRow.ID?
    let onRefresh: () async -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CodeTableView {
        let coordinator = context.coordinator
        let table = PostTableView(frame: .zero, style: .plain)
        // The screen's bottom isn't in its safe area, as it ignores that in SwiftUI: see `makeRoom`.
        table.contentInsetAdjustmentBehavior = .never
        table.separatorStyle = .none
        table.allowsSelection = false
        table.estimatedRowHeight = 120
        table.keyboardDismissMode = .interactive
        table.onLayout = { [weak coordinator] in
            coordinator?.makeRoom()
            coordinator?.stayAtEnd()
        }
        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(coordinator, action: #selector(Coordinator.refresh(_:)), for: .valueChanged)
        table.refreshControl = refreshControl
        table.delegate = coordinator
        coordinator.attach(to: table)
        return table
    }

    func updateUIView(_ table: CodeTableView, context: Context) {
        context.coordinator.parent = self
        table.isScrollEnabled = !isGoingToEnd
        context.coordinator.update()
    }

    @MainActor
    final class Coordinator: NSObject, UITableViewDelegate {
        static let barRoom = StackCaption<EmptyView>.height + 12

        var parent: PostTable
        private weak var table: CodeTableView?
        private var source: UITableViewDiffableDataSource<Int, PostTableRow.ID>?
        private var rows: [PostTableRow.ID: PostTableRow] = [:]
        private var cells: [PostTableRow.ID: PostCell] = [:]
        /// Until you scroll.
        private var isAtEnd: Bool
        /// Where the end was as it was last moved there.
        private var lastEnd: CGFloat?
        private var jumps = 0
        /// How much of the table the keyboard covers.
        private var keyboard: CGFloat = 0
        private var tracker = BarCollapseTracker()

        init(_ parent: PostTable) {
            self.parent = parent
            isAtEnd = parent.isGoingToEnd
        }

        func attach(to table: CodeTableView) {
            self.table = table
            source = UITableViewDiffableDataSource(tableView: table) { [weak self] _, _, id in self?.cell(for: id) }
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
            center.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        }

        private func cell(for id: PostTableRow.ID) -> UITableViewCell {
            if let cell = cells[id] { return cell }
            let cell = PostCell()
            cells[id] = cell
            if let row = rows[id] { cell.show(row) }
            return cell
        }

        func update() {
            guard let source else { return }
            let old = rows
            rows = Dictionary(parent.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var known = Set<PostTableRow.ID>()
            let ids = parent.rows.map(\.id).filter { known.insert($0).inserted }  // one listed twice crashes
            var snapshot = NSDiffableDataSourceSnapshot<Int, PostTableRow.ID>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            let isChanged = ids != source.snapshot().itemIdentifiers
            let changed = ids.filter { id in old[id].map { $0.value != rows[id]?.value } ?? false }
            for id in changed { if let row = rows[id] { cells[id]?.show(row) } }
            cells = cells.filter { rows[$0.key] != nil }
            if isChanged || !changed.isEmpty {
                snapshot.reconfigureItems(changed)
                source.apply(snapshot, animatingDifferences: false)
            }
            if jumps != parent.jumps {
                jumps = parent.jumps
                isAtEnd = true
                jumpToEnd()
            } else if isChanged, isAtEnd {
                jumpToEnd()
            }
            makeRoom()
            stayAtEnd()
        }

        @objc func refresh(_ control: UIRefreshControl) {
            Task { @MainActor in
                await parent.onRefresh()
                control.endRefreshing()
            }
        }

        // MARK: Room

        /// For the field above the bar or the keyboard.
        func makeRoom() {
            guard let table, let safe = table.window?.safeAreaInsets else { return }
            let bottom = max(Self.barRoom + safe.bottom, keyboard) + parent.fieldHeight
            if table.contentInset.bottom != bottom { table.contentInset.bottom = bottom }
        }

        // MARK: The end

        private func endOffset(of table: UITableView) -> CGFloat {
            let inset = table.adjustedContentInset
            return max(-inset.top, table.contentSize.height - table.bounds.height + inset.bottom)
        }

        /// After each layout: rows load in, and those not made yet have only a guessed height.
        func stayAtEnd() {
            guard isAtEnd, let table, table.bounds.height > 0 else { return }
            let end = endOffset(of: table)
            guard end != lastEnd else { return }  // VoiceOver may have scrolled away
            lastEnd = end
            table.contentOffset.y = end
        }

        /// Twice, before it's shown: the first jump measures the rows it lands on, which moves the end.
        private func jumpToEnd() {
            guard let table, table.window != nil else { return }
            let last = IndexPath(row: table.numberOfRows(inSection: 0) - 1, section: 0)
            UIView.performWithoutAnimation {
                for _ in 0..<2 {
                    lastEnd = nil
                    table.scrollToRow(at: last, at: .bottom, animated: false)
                    table.layoutIfNeeded()
                }
            }
        }

        // MARK: The keyboard

        @objc private func keyboardWillShow(_ notification: Notification) {
            guard let table, let window = table.window,
                  let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let keyboardTop = table.convert(frame, from: window.screen.coordinateSpace).minY
            if parent.edited != nil {
                isAtEnd = false
            } else if table.contentOffset.y >= endOffset(of: table) - 1 {
                isAtEnd = true
            }
            keyboard = max(0, table.bounds.maxY - keyboardTop)
            follow(notification)
        }

        @objc private func keyboardWillHide(_ notification: Notification) {
            guard keyboard > 0 else { return }
            keyboard = 0
            follow(notification)
        }

        /// The page moves in the keyboard's own animation.
        private func follow(_ notification: Notification) {
            guard let table else { return }
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
            UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: curve << 16)) {
                self.makeRoom()
                let offset = self.wantedOffset(of: table)
                if self.isAtEnd { self.lastEnd = offset }
                if table.contentOffset.y != offset { table.contentOffset.y = offset }
                table.layoutIfNeeded()
            }
        }

        /// The end, or where it is: only a comment being changed is moved out of the keyboard's way (a long
        /// one up to its top).
        private func wantedOffset(of table: UITableView) -> CGFloat {
            let end = endOffset(of: table)
            if isAtEnd { return end }
            let offset = min(table.contentOffset.y, end)
            guard keyboard > 0, let edited = parent.edited, let place = source?.indexPath(for: edited) else { return offset }
            let row = table.rectForRow(at: place), inset = table.contentInset
            return max(offset, min(row.maxY - table.bounds.height + inset.bottom, row.minY - inset.top))
        }

        // MARK: Scrolling

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            tracker.isCollapsed = parent.isBarHidden
            let change = tracker.scrolled(scrollView)
            // Later: this may be in a view update.
            if let change { DispatchQueue.main.async { [weak self] in self?.parent.isBarHidden = change } }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            isAtEnd = false
            tracker.beginDrag(at: scrollView.contentOffset.y)
        }

        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
            isAtEnd = false
            return true
        }
    }
}

/// Each row keeps its own, as it was made. In a `UIHostingConfiguration`, SwiftUI drops all of it as the row
/// leaves the screen: a long text took several frames each time it was scrolled back to.
private final class PostCell: UITableViewCell {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))

    func show(_ row: PostTableRow) {
        host.rootView = AnyView(row.content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] height in
                // By itself, as an image came in. Less is only rounding.
                guard let self, abs(height - self.bounds.height) >= 1 else { return }
                self.invalidateIntrinsicContentSize()
            })
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        contentView.addSubview(host.view)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        host.view.frame = contentView.bounds
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                          verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        host.sizeThatFits(in: CGSize(width: targetSize.width, height: .greatestFiniteMagnitude))
    }
}

/// Its rows have no safe area: it changed as a row's end neared the screen's edge, and each time all of the
/// row's text was laid out again. `makeRoom` has the room at the end.
private final class PostTableView: CodeTableView {
    override var safeAreaInsets: UIEdgeInsets { .zero }
}
