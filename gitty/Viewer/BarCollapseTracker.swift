import UIKit

/// Decides when the bottom bar collapses, like Safari's: scrolling 10pt down collapses it, 10pt up
/// expands it, and it's expanded at both ends. While a fling coasts, only movement in its direction
/// counts: the other way is the list correcting its offset. While dragging, so is a move as the
/// content's height changes.
struct BarCollapseTracker {
    private static let threshold: CGFloat = 10
    var isCollapsed = false

    private var lastOffset: CGFloat = 0
    private var lastContentHeight: CGFloat?
    private var accumulated: CGFloat = 0
    /// Positive: down the list.
    private var dragDirection: CGFloat = 0

    mutating func beginDrag(at offset: CGFloat) {
        lastOffset = offset
        accumulated = 0
        dragDirection = 0
    }

    /// Returns the new state when it changes.
    mutating func scrolled(_ view: UIScrollView) -> Bool? {
        let inset = view.adjustedContentInset
        return moved(to: view.contentOffset.y, top: -inset.top,
                     bottom: view.contentSize.height - view.bounds.height + inset.bottom,
                     isUserScrolling: view.isTracking || view.isDecelerating,
                     isCoasting: view.isDecelerating, contentHeight: view.contentSize.height)
    }

    /// Returns the new state when it changes. `top` and `bottom` are the offsets at the content's ends,
    /// `isUserScrolling` is dragging or coasting (not a programmatic scroll).
    mutating func moved(to offset: CGFloat, top: CGFloat, bottom: CGFloat, isUserScrolling: Bool,
                        isCoasting: Bool, contentHeight: CGFloat) -> Bool? {
        let delta = offset - lastOffset
        lastOffset = offset
        let resized = lastContentHeight.map { abs(contentHeight - $0) > 0.5 } ?? false
        lastContentHeight = contentHeight
        let against = dragDirection != 0 && delta != 0 && (delta > 0) != (dragDirection > 0)
        let isCorrection = against && (isCoasting || resized)
        if isUserScrolling, !isCoasting, delta != 0, !isCorrection { dragDirection = delta }

        var wanted = isCollapsed
        if offset <= top + 1 || offset >= bottom - 1 {
            wanted = false
        } else if isUserScrolling, delta != 0, !isCorrection {
            if (delta > 0) != (accumulated > 0) { accumulated = 0 }  // direction changed
            accumulated += delta
            if accumulated > Self.threshold {
                wanted = true
            } else if accumulated < -Self.threshold {
                wanted = false
            }
        }
        guard wanted != isCollapsed else { return nil }
        isCollapsed = wanted
        return wanted
    }
}
