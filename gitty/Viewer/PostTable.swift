import SwiftUI
import UIKit

struct PostTableRow {
    nonisolated enum ID: Hashable, Sendable {
        case post, event(String), note, field
        /// Loads what follows, after this many.
        case more(Int)
    }

    let id: ID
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
        /// Until you scroll.
        private var isAtEnd: Bool
        /// Where the end was as it was last moved there.
        private var lastEnd: CGFloat?
        private var jumps = 0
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
            for cellID in ["field", "row"] { table.register(UITableViewCell.self, forCellReuseIdentifier: cellID) }
            source = UITableViewDiffableDataSource(tableView: table) { [weak self] table, indexPath, id in
                // The field has a cell of its own: another row's would take its place, and what it's sending.
                let cell = table.dequeueReusableCell(withIdentifier: id == .field ? "field" : "row", for: indexPath)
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
            rows = Dictionary(parent.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var known = Set<PostTableRow.ID>()
            let ids = parent.rows.map(\.id).filter { known.insert($0).inserted }  // one listed twice crashes
            var snapshot = NSDiffableDataSourceSnapshot<Int, PostTableRow.ID>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            let isChanged = ids != source.snapshot().itemIdentifiers
            snapshot.reconfigureItems(source.snapshot().itemIdentifiers.filter(known.contains))
            source.apply(snapshot, animatingDifferences: false)
            if jumps != parent.jumps {
                jumps = parent.jumps
                isAtEnd = true
                jumpToEnd()
            } else if isChanged, isAtEnd {
                jumpToEnd()
            }
        }

        @objc func refresh(_ control: UIRefreshControl) {
            Task { @MainActor in
                await parent.onRefresh()
                control.endRefreshing()
            }
        }

        // MARK: Room

        /// For the status bar, and the bar or the keyboard.
        func makeRoom() {
            guard let table, let safe = table.window?.safeAreaInsets else { return }
            if safe.top != top {
                let isAtTop = table.contentOffset.y <= -table.contentInset.top
                table.contentInset.top += safe.top - top  // a refresh has its own in there
                top = safe.top
                if isAtTop { table.contentOffset.y = -table.contentInset.top }
            }
            let bottom = max(Self.barRoom + safe.bottom, keyboard)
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
            // Not a sheet's.
            guard let table, let window = table.window, table.hasFirstResponder,
                  let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let keyboardTop = table.convert(frame, from: window.screen.coordinateSpace).minY
            if keyboard == 0 { isAtEnd = true }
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
            var leaving: UIView?
            if keyboard > table.contentInset.bottom {
                makeRoom()  // more of it moves nothing
                // The table drops the rows that go off the top as the animation starts: a picture of them stays.
                let start = table.contentOffset.y
                let strip = CGRect(x: 0, y: start, width: table.bounds.width, height: endOffset(of: table) - start)
                if isAtEnd, strip.height > 0 {
                    leaving = table.resizableSnapshotView(from: strip, afterScreenUpdates: false, withCapInsets: .zero)
                    leaving?.frame = strip
                    if let leaving { table.insertSubview(leaving, at: 0) }
                }
            }
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
            let curve = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
            UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: curve << 16)) {
                self.makeRoom()
                let end = self.endOffset(of: table)
                if self.isAtEnd || table.contentOffset.y > end {
                    self.lastEnd = end
                    table.contentOffset.y = end
                }
                table.layoutIfNeeded()
            } completion: { _ in
                leaving?.removeFromSuperview()
            }
        }

        // MARK: Scrolling

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            let inset = scrollView.adjustedContentInset
            tracker.isCollapsed = parent.isBarHidden
            let change = tracker.scrolled(
                to: scrollView.contentOffset.y, top: -inset.top,
                bottom: scrollView.contentSize.height - scrollView.bounds.height + inset.bottom,
                isUserScrolling: scrollView.isTracking || scrollView.isDecelerating,
                isCoasting: scrollView.isDecelerating, contentHeight: scrollView.contentSize.height
            )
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

private extension UIView {
    var hasFirstResponder: Bool { isFirstResponder || subviews.contains { $0.hasFirstResponder } }
}
