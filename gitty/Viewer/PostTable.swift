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
    /// The capsules and what's over them.
    let barHeight: CGFloat
    /// On top of the keyboard, or at the bottom in the bar's place. 0: it isn't there.
    let fieldHeight: CGFloat
    /// The comment in it, kept in sight until you scroll.
    let edited: PostTableRow.ID?
    let onRefresh: () async -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CodeTableView {
        let coordinator = context.coordinator
        let table = CodeTableView(frame: .zero, style: .plain)
        // The screen's edges aren't in its safe area, as it ignores that in SwiftUI: see `makeRoom`.
        table.contentInsetAdjustmentBehavior = .never
        table.separatorStyle = .none
        table.allowsSelection = false
        table.estimatedRowHeight = 120
        table.selfSizingInvalidation = .enabledIncludingConstraints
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
        var parent: PostTable
        private weak var table: CodeTableView?
        private var source: UITableViewDiffableDataSource<Int, PostTableRow.ID>?
        private var rows: [PostTableRow.ID: PostTableRow] = [:]
        /// Until you scroll.
        private var isAtEnd: Bool
        /// Where the end was as it was last moved there.
        private var lastEnd: CGFloat?
        private var jumps = 0
        private var fieldHeight: CGFloat = 0
        private var edited: PostTableRow.ID?
        private var keepsEditedInSight = false
        /// How much of the table the keyboard covers.
        private var keyboard: CGFloat = 0
        /// The status bar's room.
        private var top: CGFloat = 0
        private var tracker = BarCollapseTracker()

        init(_ parent: PostTable) {
            self.parent = parent
            isAtEnd = parent.isGoingToEnd
        }

        func attach(to table: CodeTableView) {
            self.table = table
            table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
            source = UITableViewDiffableDataSource(tableView: table) { [weak self] table, indexPath, id in
                let cell = table.dequeueReusableCell(withIdentifier: "row", for: indexPath)
                cell.contentConfiguration = UIHostingConfiguration {
                    self?.rows[id]?.content
                        .fixedSize(horizontal: false, vertical: true)
                        .id(id)
                }
                .margins(.all, 0)
                .minSize(width: 0, height: 0)
                return cell
            }
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
            center.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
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
            if edited != parent.edited {
                edited = parent.edited
                keepsEditedInSight = edited != nil
                if keepsEditedInSight { isAtEnd = false }
            }
            if fieldHeight != parent.fieldHeight {
                // Opened at the end, it doesn't cover the last comment.
                if fieldHeight == 0, edited == nil, let table, table.contentOffset.y >= endOffset(of: table) - 1 { isAtEnd = true }
                fieldHeight = parent.fieldHeight
                follow(duration: 0.25, options: [])
            }
        }

        @objc func refresh(_ control: UIRefreshControl) {
            Task { @MainActor in
                await parent.onRefresh()
                control.endRefreshing()
            }
        }

        // MARK: Room

        /// For the status bar, and the bar or the field.
        func makeRoom() {
            guard let table, let safe = table.window?.safeAreaInsets else { return }
            if safe.top != top {
                let isAtTop = table.contentOffset.y <= -table.contentInset.top
                table.contentInset.top += safe.top - top  // a refresh has its own in there
                top = safe.top
                if isAtTop { table.contentOffset.y = -table.contentInset.top }
            }
            let bottom = bottomRoom(over: safe.bottom)
            if table.contentInset.bottom != bottom { table.contentInset.bottom = bottom }
        }

        private func bottomRoom(over safeArea: CGFloat) -> CGFloat {
            fieldHeight > 0 ? fieldHeight + max(keyboard, safeArea) : parent.barHeight + 12 + safeArea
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

        // MARK: The keyboard and the field

        @objc private func keyboardWillShow(_ notification: Notification) {
            guard let table, let window = table.window,
                  let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let keyboardTop = table.convert(frame, from: window.screen.coordinateSpace).minY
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
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
            follow(duration: duration, options: UIView.AnimationOptions(rawValue: curve << 16))
        }

        private func follow(duration: Double, options: UIView.AnimationOptions) {
            guard let table, let window = table.window else { return }
            var leaving: UIView?
            if bottomRoom(over: window.safeAreaInsets.bottom) > table.contentInset.bottom {
                makeRoom()  // more of it moves nothing
                // The table drops the rows that go off the top as the animation starts: a picture of them stays.
                let start = table.contentOffset.y
                let strip = CGRect(x: 0, y: start, width: table.bounds.width, height: wantedOffset(of: table) - start)
                if strip.height > 0 {
                    leaving = table.resizableSnapshotView(from: strip, afterScreenUpdates: false, withCapInsets: .zero)
                    leaving?.frame = strip
                    if let leaving { table.insertSubview(leaving, at: 0) }
                }
            }
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                self.makeRoom()
                let offset = self.wantedOffset(of: table)
                if self.isAtEnd { self.lastEnd = offset }
                if table.contentOffset.y != offset { table.contentOffset.y = offset }
                table.layoutIfNeeded()
            } completion: { _ in
                leaving?.removeFromSuperview()
            }
        }

        /// The end, or only as far as the comment being changed isn't covered (a long one from its top).
        private func wantedOffset(of table: UITableView) -> CGFloat {
            let end = endOffset(of: table)
            if isAtEnd { return end }
            let offset = min(table.contentOffset.y, end)
            guard keepsEditedInSight, let edited, let place = source?.indexPath(for: edited) else { return offset }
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
            keepsEditedInSight = false
            tracker.beginDrag(at: scrollView.contentOffset.y)
        }

        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
            isAtEnd = false
            return true
        }
    }
}
