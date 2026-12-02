import SwiftUI
import UIKit

/// Sizes for the bottom bar. Tune them against Safari screenshots on a device.
enum FileBarMetrics {
    // iOS 26+: floating Liquid Glass capsule.
    static let glassHeight: CGFloat = 48
    static let glassCollapsedHeight: CGFloat = 30
    static let glassHorizontalMargin: CGFloat = 20
    static let glassBottomPadding: CGFloat = 4
    /// Room for the handle above the capsule: 3 points, the handle, 3 points.
    static let glassGapAboveCapsule: CGFloat = 10

    // iOS 18: rounded field in a full-width material bar.
    static let fieldHeight: CGFloat = 44
    static let fieldCollapsedHeight: CGFloat = 24
    static let fieldCornerRadius: CGFloat = 12
    static let fieldHorizontalMargin: CGFloat = 12
    static let barVerticalPadding: CGFloat = 8
    /// More above the field than below it, for the handle: 3 points, the handle, 3 points.
    static let fieldTopPadding: CGFloat = 10


    static let titleSize: CGFloat = 17
    static let collapsedTitleSize: CGFloat = 12
    static let progressHeight: CGFloat = 3

    /// Height of the expanded bar alone, above the bottom safe area.
    static var barHeight: CGFloat {
        if #available(iOS 26.0, *) {
            return glassGapAboveCapsule + glassHeight + glassBottomPadding
        } else {
            return fieldTopPadding + fieldHeight + barVerticalPadding
        }
    }

    /// Height of the expanded bar, above the bottom safe area. Content keeps this much free at
    /// its end, and never changes it, so nothing jumps when the bar collapses.
    static var expandedHeight: CGFloat {
        barHeight
    }
}

/// Safari-style bottom bar that shows only the file name, with Safari's loading line.
/// It looks like the Safari of the iOS version it runs on.
/// Tapping it expands it when collapsed, and starts editing the address when expanded.
struct FileBar: View {
    /// Empty shows the "Enter URL" placeholder (start page).
    let title: String
    let isCollapsed: Bool
    let progressFraction: Double
    let isProgressVisible: Bool
    let onExpand: @MainActor () -> Void
    let onEdit: @MainActor () -> Void
    /// Long-press menu, like Safari's: copy the current URL…
    let copyText: String?
    /// …and Paste and Go.
    let onPasteAndGo: (@MainActor () -> Void)?
    /// In Symbols mode: the symbol search (empty when there's none, `nil` in other modes). A
    /// non-empty search is shown instead of the title, with a clear button.
    let searchQuery: String?
    let onClearSearch: (@MainActor () -> Void)?
    /// iOS 26's glass swells and stretches under the finger: not on a bar that's swiped
    /// sideways, which should keep its size as it moves.
    let reactsToTouch: Bool
    /// Swiping it (`BottomBarStack`): how far the finger has moved, in the window; then where it
    /// let go and where it was flung to. `nil`: it doesn't swipe.
    let onPan: (@MainActor (CGSize) -> Void)?
    let onPanEnded: (@MainActor (_ translation: CGSize, _ predicted: CGSize) -> Void)?

    // An explicit init (not the memberwise one) so passing in an existing `@MainActor` closure
    // doesn't warn about converting it to `@Sendable`.
    init(title: String, isCollapsed: Bool, progressFraction: Double, isProgressVisible: Bool,
         onExpand: @escaping @MainActor () -> Void, onEdit: @escaping @MainActor () -> Void,
         copyText: String? = nil, onPasteAndGo: (@MainActor () -> Void)? = nil,
         searchQuery: String? = nil, onClearSearch: (@MainActor () -> Void)? = nil,
         reactsToTouch: Bool = true,
         onPan: (@MainActor (CGSize) -> Void)? = nil,
         onPanEnded: (@MainActor (_ translation: CGSize, _ predicted: CGSize) -> Void)? = nil) {
        self.title = title
        self.reactsToTouch = reactsToTouch
        self.onPan = onPan
        self.onPanEnded = onPanEnded
        self.isCollapsed = isCollapsed
        self.progressFraction = progressFraction
        self.isProgressVisible = isProgressVisible
        self.onExpand = onExpand
        self.onEdit = onEdit
        self.copyText = copyText
        self.onPasteAndGo = onPasteAndGo
        self.searchQuery = searchQuery
        self.onClearSearch = onClearSearch
    }

    private var activeSearch: String? {
        guard let searchQuery, !searchQuery.isEmpty else { return nil }
        return searchQuery
    }

    private var clearButton: ClearSearchButton? {
        guard activeSearch != nil, !isCollapsed, let onClearSearch else { return nil }
        return ClearSearchButton(action: onClearSearch)
    }

    private var accessibilityTitle: Text {
        if let activeSearch { return Text("Search: \(activeSearch)") }
        return title.isEmpty ? Text("Enter URL") : Text(title)
    }

    private var accessibilityEditHint: Text {
        if isCollapsed { return Text("Shows the bar") }
        return searchQuery == nil ? Text("Edits the address") : Text("Searches symbols")
    }

    private func tap() {
        if isCollapsed { onExpand() } else { onEdit() }
    }

    private var menu: BarMenu {
        BarMenu(copyText: copyText, onPasteAndGo: onPasteAndGo)
    }

    /// Where the capsule (iOS 26) or the field (iOS 18) is in the bar, for the menu's lifted
    /// preview.
    private var previewInsets: UIEdgeInsets {
        if #available(iOS 26.0, *) {
            let margin = FileBarMetrics.glassHorizontalMargin
            return UIEdgeInsets(top: 0, left: margin, bottom: FileBarMetrics.glassBottomPadding, right: margin)
        }
        let margin = FileBarMetrics.fieldHorizontalMargin
        return UIEdgeInsets(top: isCollapsed ? 0 : FileBarMetrics.fieldTopPadding, left: margin,
                            bottom: isCollapsed ? 0 : FileBarMetrics.barVerticalPadding, right: margin)
    }

    /// `nil`: a capsule.
    private var previewCornerRadius: CGFloat? {
        if #available(iOS 26.0, *) { return nil }
        return FileBarMetrics.fieldCornerRadius
    }

    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                GlassFileBar(title: title, search: activeSearch, isCollapsed: isCollapsed,
                             progress: ProgressLine(fraction: progressFraction, isVisible: isProgressVisible),
                             clearButton: clearButton, reactsToTouch: reactsToTouch)
            } else {
                ClassicFileBar(title: title, search: activeSearch, isCollapsed: isCollapsed,
                               progress: ProgressLine(fraction: progressFraction, isVisible: isProgressVisible),
                               clearButton: clearButton)
            }
        }
        // Its touches in UIKit, as Safari's bar: the tap, the touch-and-hold menu and the swipes.
        // SwiftUI's own menu held back any drag on the bar until it knew the touch wasn't a hold:
        // a short pull, held, stood still for half a second.
        .overlay {
            BarTouchLayer(onTap: { tap() }, menu: { menu.uiMenu }, onPan: onPan, onPanEnded: onPanEnded,
                          previewInsets: previewInsets, previewCornerRadius: previewCornerRadius)
                .padding(.trailing, clearButton == nil ? 0 : 50)  // not over the clear button
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(isProgressVisible ? Text("Loading") : Text(""))
        .accessibilityHint(accessibilityEditHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap() }
        .accessibilityActions {
            if activeSearch != nil, let onClearSearch {
                Button("Clear Search") { onClearSearch() }
            }
        }
    }
}

extension EnvironmentValues {
    /// The bottom bar leaves out its iOS 18 material: something with the same material is
    /// behind it.
    @Entry var barBackgroundHidden = false
}

/// The bar's touch-and-hold menu: Copy (the address) and Paste and Go.
struct BarMenu: View {
    var copyText: String?
    var onPasteAndGo: (@MainActor () -> Void)?

    var body: some View {
        if let copyText {
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = copyText
            }
        }
        if let onPasteAndGo, Clipboard.hasAddress {
            Button("Paste and Go", systemImage: "doc.on.clipboard") { onPasteAndGo() }
        }
    }
}

extension BarMenu {
    /// The same menu, for UIKit's touch-and-hold (the bar's `BarTouchLayer`).
    var uiMenu: UIMenu? {
        var items: [UIMenuElement] = []
        if let copyText {
            items.append(UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = copyText
            })
        }
        if let onPasteAndGo, Clipboard.hasAddress {
            items.append(UIAction(title: String(localized: "Paste and Go"),
                                  image: UIImage(systemName: "doc.on.clipboard")) { _ in onPasteAndGo() })
        }
        return items.isEmpty ? nil : UIMenu(children: items)
    }
}

/// The bar's touches, in UIKit, as Safari's bar has them: a tap, the touch-and-hold menu (with
/// the bar lifted as its preview), and a pan for the swipes, all together. A pan starts as soon
/// as the finger moves; SwiftUI's drag on a view with SwiftUI's menu waited for the menu to
/// give up first. Hidden from VoiceOver: the bar's own element has the actions.
struct BarTouchLayer: UIViewRepresentable {
    let onTap: @MainActor () -> Void
    /// Made when the menu opens (Paste and Go depends on the clipboard then).
    let menu: @MainActor () -> UIMenu?
    let onPan: (@MainActor (CGSize) -> Void)?
    let onPanEnded: (@MainActor (_ translation: CGSize, _ predicted: CGSize) -> Void)?
    /// Where the capsule is in the bar, for the lifted preview.
    let previewInsets: UIEdgeInsets
    /// `nil`: a capsule.
    let previewCornerRadius: CGFloat?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        let coordinator = context.coordinator
        coordinator.view = view
        view.addInteraction(UIContextMenuInteraction(delegate: coordinator))
        view.addGestureRecognizer(UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped)))
        let pan = BarPanRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        view.addGestureRecognizer(pan)
        coordinator.pan = pan
        update(coordinator)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        update(context.coordinator)
    }

    private func update(_ coordinator: Coordinator) {
        coordinator.onTap = onTap
        coordinator.menu = menu
        coordinator.onPan = onPan
        coordinator.onPanEnded = onPanEnded
        coordinator.previewInsets = previewInsets
        coordinator.previewCornerRadius = previewCornerRadius
        coordinator.pan?.isEnabled = onPan != nil
    }

    final class Coordinator: NSObject, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
        weak var view: UIView?
        weak var pan: UIPanGestureRecognizer?
        var onTap: (@MainActor () -> Void)?
        var menu: (@MainActor () -> UIMenu?)?
        var onPan: (@MainActor (CGSize) -> Void)?
        var onPanEnded: (@MainActor (CGSize, CGSize) -> Void)?
        var previewInsets = UIEdgeInsets.zero
        var previewCornerRadius: CGFloat?
        /// The bar as it was when the menu opened, to put back as it closes.
        private var shownPreview: UITargetedPreview?

        @objc func tapped() {
            onTap?()
        }

        @objc func panned(_ recognizer: UIPanGestureRecognizer) {
            let point = recognizer.translation(in: nil), speed = recognizer.velocity(in: nil)
            let translation = CGSize(width: point.x, height: point.y)
            switch recognizer.state {
            case .began, .changed:
                onPan?(translation)
            case .ended, .cancelled, .failed:
                // Like SwiftUI's prediction: a little further at the speed it left with.
                onPanEnded?(translation, CGSize(width: point.x + speed.x * 0.25, height: point.y + speed.y * 0.25))
            default:
                break
            }
        }

        /// Not from the screen's right edge: that's the sidebar's swipe.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan, let window = view?.window else { return true }
            return gestureRecognizer.location(in: window).x < window.bounds.width - 24
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let menu = menu?() else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configuration: UIContextMenuConfiguration,
                                    highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            shownPreview = preview()
            return shownPreview
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configuration: UIContextMenuConfiguration,
                                    dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
            // The one it opened with: a new snapshot now has the lifted bar in it (moved up to
            // make room for the menu), which then went back down a few points too high.
            defer { shownPreview = nil }
            return shownPreview ?? preview()
        }

        /// The bar's capsule as it is on screen (this layer itself is clear), lifted in place.
        private func preview() -> UITargetedPreview? {
            guard let view, let window = view.window else { return nil }
            let rect = view.bounds.inset(by: previewInsets)
            guard rect.width > 0, rect.height > 0,
                  let snapshot = window.resizableSnapshotView(from: view.convert(rect, to: window),
                                                              afterScreenUpdates: false, withCapInsets: .zero)
            else { return nil }
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(roundedRect: snapshot.bounds,
                                                  cornerRadius: previewCornerRadius ?? rect.height / 2)
            let target = UIPreviewTarget(container: view, center: CGPoint(x: rect.midX, y: rect.midY))
            return UITargetedPreview(view: snapshot, parameters: parameters, target: target)
        }
    }
}

/// The bar's pan: the sidebar's swipes don't make it wait (see `SideBar`), so it starts at once.
final class BarPanRecognizer: UIPanGestureRecognizer {}

/// The file name, the "Enter URL" placeholder, or the active symbol search.
private struct BarTitle: View {
    let title: String
    let search: String?
    let isCollapsed: Bool

    /// Animated point by point with the bar's own collapsing, so the text shrinks with it (as
    /// a content transition, it lagged a moment behind).
    private var size: TitleSize {
        TitleSize(size: isCollapsed ? FileBarMetrics.collapsedTitleSize : FileBarMetrics.titleSize)
    }

    var body: some View {
        if let search {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                Text(search)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .modifier(size)
        } else {
            Text(title.isEmpty ? "Enter URL" : title)
                .foregroundStyle(title.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .modifier(size)
        }
    }
}

/// The bar's title's font size, animatable: each frame of the bar collapsing lays the title out
/// at that frame's size.
private struct TitleSize: ViewModifier, Animatable {
    var size: CGFloat

    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size))
    }
}

/// Clears the symbol search, at the trailing end of the bar.
private struct ClearSearchButton: View {
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 6)
    }
}

/// iOS 26+: Safari 26's floating glass capsule.
@available(iOS 26.0, *)
private struct GlassFileBar: View {
    let title: String
    let search: String?
    let isCollapsed: Bool
    let progress: ProgressLine
    let clearButton: ClearSearchButton?
    let reactsToTouch: Bool

    var body: some View {
        BarTitle(title: title, search: search, isCollapsed: isCollapsed)
            .padding(.horizontal, isCollapsed ? 14 : (clearButton == nil ? 20 : 44))
            .frame(maxWidth: isCollapsed ? nil : .infinity)
            .frame(height: isCollapsed ? FileBarMetrics.glassCollapsedHeight : FileBarMetrics.glassHeight)
            .overlay(alignment: .trailing) { clearButton }
            .overlay(alignment: .bottom) { progress }
            .clipShape(Capsule())
            .glassEffect(.regular.interactive(reactsToTouch), in: Capsule())
            .padding(.horizontal, FileBarMetrics.glassHorizontalMargin)
            .padding(.bottom, FileBarMetrics.glassBottomPadding)
    }
}

/// iOS 18: Safari 18's rounded field. The toolbar material behind it is drawn by `BottomBarStack`.
private struct ClassicFileBar: View {
    let title: String
    let search: String?
    let isCollapsed: Bool
    let progress: ProgressLine
    let clearButton: ClearSearchButton?

    private var field: RoundedRectangle {
        RoundedRectangle(cornerRadius: FileBarMetrics.fieldCornerRadius, style: .continuous)
    }

    var body: some View {
        BarTitle(title: title, search: search, isCollapsed: isCollapsed)
            .padding(.horizontal, clearButton == nil ? 12 : 40)
            .frame(maxWidth: .infinity)
            .frame(height: isCollapsed ? FileBarMetrics.fieldCollapsedHeight : FileBarMetrics.fieldHeight)
            .overlay(alignment: .trailing) { clearButton }
            .background {
                field
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .opacity(isCollapsed ? 0 : 1)
            }
            .overlay(alignment: .bottom) { progress }
            .clipShape(field)
            .padding(.horizontal, FileBarMetrics.fieldHorizontalMargin)
            .padding(.top, isCollapsed ? 0 : FileBarMetrics.fieldTopPadding)
            .padding(.bottom, isCollapsed ? 0 : FileBarMetrics.barVerticalPadding)
            .frame(maxWidth: .infinity)
    }
}

/// Safari's thin loading line. Hidden whenever nothing is loading.
private struct ProgressLine: View {
    let fraction: Double
    let isVisible: Bool

    var body: some View {
        Rectangle()
            .fill(.tint)
            .frame(height: FileBarMetrics.progressHeight)
            // scaleEffect is drawn on the GPU and doesn't trigger layout while animating.
            .scaleEffect(x: min(max(fraction, 0), 1), y: 1, anchor: .leading)
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
    }
}

/// The bottom of the screen: the file bar (on iOS 18, on the toolbar's material).
struct BottomBarStack: View {
    let title: String
    let isCollapsed: Bool
    let progressFraction: Double
    let isProgressVisible: Bool
    let onExpand: @MainActor () -> Void
    let onEdit: @MainActor () -> Void
    let copyText: String?
    let onPasteAndGo: (@MainActor () -> Void)?
    @Environment(\.barBackgroundHidden) private var isBackgroundHidden

    // An explicit init (not the memberwise one) so passing in an existing `@MainActor` closure
    // doesn't warn about converting it to `@Sendable`.
    init(title: String, isCollapsed: Bool, progressFraction: Double, isProgressVisible: Bool,
         onExpand: @escaping @MainActor () -> Void, onEdit: @escaping @MainActor () -> Void,
         copyText: String? = nil, onPasteAndGo: (@MainActor () -> Void)? = nil) {
        self.title = title
        self.isCollapsed = isCollapsed
        self.progressFraction = progressFraction
        self.isProgressVisible = isProgressVisible
        self.onExpand = onExpand
        self.onEdit = onEdit
        self.copyText = copyText
        self.onPasteAndGo = onPasteAndGo
    }

    var body: some View {
        let bar = FileBar(title: title, isCollapsed: isCollapsed, progressFraction: progressFraction,
                          isProgressVisible: isProgressVisible, onExpand: onExpand, onEdit: onEdit,
                          copyText: copyText, onPasteAndGo: onPasteAndGo)
        if #available(iOS 26.0, *) {
            bar
        } else {
            // Out to the screen's edges, in landscape under the notch too.
            bar.background(Material.bar.opacity(isBackgroundHidden ? 0 : 1), ignoresSafeAreaEdges: [.bottom, .horizontal])
        }
    }
}
