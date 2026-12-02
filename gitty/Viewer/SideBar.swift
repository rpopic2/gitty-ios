import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The right sidebar's state: how far it's pulled out. Shared through the environment so a
/// screen can turn the edge swipe off (a symbol's page uses that swipe to page).
@Observable
final class SideBarState {
    /// How much of the sidebar shows, 0 (closed) to `width` (open). It changes on every frame
    /// of a swipe: only the dimming reads it (`SideBarDim`), so nothing else redraws; the
    /// content's and the sidebar's UIKit views are moved directly (`placeSideBar`).
    var reveal: CGFloat = 0 {
        didSet {
            if !isAnimatingSideBar {
                sideBarView?.layer.removeAllAnimations()  // a drag takes over from an animation
                placeSideBar()
            }
            let isOpen = reveal > 0
            guard isOpen != self.isOpen else { return }
            self.isOpen = isOpen
            // Coming out: the keyboard goes (whatever it was typing into stays as it is).
            if isOpen {
                MainActor.assumeIsolated {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                    to: nil, from: nil, for: nil)
                }
            }
        }
    }
    var width: CGFloat = 320 {
        didSet { placeSideBar() }
    }
    /// The sidebar's own UIKit view (`SlidingHost`): moved by its transform, so a swipe's frames
    /// cost SwiftUI nothing for it, however many rows it has.
    @ObservationIgnored weak var sideBarView: UIView?
    /// The content's, moved the same way: SwiftUI moving it (an offset) laid it out on every
    /// frame, and UIKit's views in it took a new safe area each time (in landscape it squeezed
    /// before it moved).
    @ObservationIgnored weak var contentView: UIView?
    @ObservationIgnored private var isAnimatingSideBar = false
    /// The swipe from the right edge opens it. Off while a screen needs that swipe.
    var isEdgeSwipeEnabled = true

    /// Pull down on the sidebar: the open project's latest (its section sets it, `ProjectSection`).
    @ObservationIgnored var refreshProject: (@MainActor () async -> Void)?

    /// Any of it shows. Stored, not worked out from `reveal`, so reading it only redraws when
    /// it flips, not on every frame of a swipe.
    private(set) var isOpen = false

    func open() {
        slide(to: width)
    }

    func close() {
        slide(to: 0)
    }

    /// The content with SwiftUI's animation, the sidebar with UIKit's same curve.
    private func slide(to value: CGFloat) {
        isAnimatingSideBar = true
        withAnimation(Self.animation) { reveal = value }
        isAnimatingSideBar = false
        UIView.animate(springDuration: Self.duration, bounce: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.placeSideBar()
        }
    }

    /// Puts the sidebar where `reveal` says, as a pushed screen comes in: it follows the finger,
    /// off to the right by what doesn't show, and the content goes left a third as fast. Both are
    /// as wide as the window (`width`), so closed, the sidebar is just past its right edge.
    func placeSideBar() {
        let shown = width > 0 ? min(max(reveal / width, 0), 1) : 0
        sideBarView?.transform = CGAffineTransform(translationX: width * (1 - shown), y: 0)
        contentView?.transform = CGAffineTransform(translationX: -width * shown * Self.parallax, y: 0)
    }

    /// How far the content goes, for the sidebar's whole way: as a screen under a pushed one.
    private static let parallax: CGFloat = 0.3

    /// Ends a drag: open or close, whichever the finger was heading for.
    /// - Parameter velocity: points per second, positive toward opening (leftward).
    func settle(velocity: CGFloat) {
        let opens = velocity > 400 || (velocity > -400 && reveal > width / 2)
        opens ? open() : close()
    }

    /// Follows the finger while dragging.
    func track(_ value: CGFloat) {
        reveal = min(max(value, 0), width)
    }

    private static let duration = 0.3
    private static let animation = Animation.smooth(duration: duration)
}

/// The app's content with the sidebar to its right, as wide as the screen. Swiping left from the
/// right edge of the screen pushes the content off and pulls the sidebar in, following the
/// finger; swiping right on the sidebar puts it back the same way.
struct SideBarContainer<Content: View, SideBar: View>: View {
    let state: SideBarState
    let content: () -> Content
    let sideBar: () -> SideBar

    init(state: SideBarState, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder sideBar: @escaping () -> SideBar) {
        self.state = state
        self.content = content
        self.sideBar = sideBar
    }

    // This body reads none of `state`: if it did, it would run again when that changes (on
    // every frame of a swipe, for `reveal`) and build the whole app's views again each time.
    // Small modifiers read it instead (`SideBarSlide`, `SideBarDim`), and SwiftUI redraws
    // just them.
    var body: some View {
        // In a UIKit view controller of its own, as wide as the window (it keeps its safe area
        // inside), moved by its transform.
        SlidingHost(state: state, isSideBar: false, content: content())
            .ignoresSafeArea()
            .overlay { SideBarDim(state: state) }
            .modifier(SideBarSlide(state: state, isSideBar: false))
            .accessibilityAction(named: "Show Projects") { state.open() }
            // Over the content, so its width never sizes the screen. Built ahead of time, off
            // screen, so the first frame of a swipe doesn't have to build its list.
            .overlay(alignment: .topTrailing) {
                SlidingHost(state: state, isSideBar: true, content: sideBar())
                    .modifier(SideBarSlide(state: state, isSideBar: true))
            }
            .background(ScreenEdgePan(state: state))
    }

}

/// Moves the content (left) or the sidebar (in from the right) with `reveal`, and leaves
/// touches and VoiceOver to whichever shows. As a modifier, its body is all that runs again
/// while the finger moves: the views it moves aren't rebuilt.
private struct SideBarSlide: ViewModifier {
    let state: SideBarState
    let isSideBar: Bool

    func body(content: Content) -> some View {
        // Both moved by their UIKit views' transforms (`SideBarState.placeSideBar`), not here.
        if isSideBar {
            // As wide as the window, as a pushed screen: its background goes under the notch,
            // its list stays in the safe area (`placeSideBar` moves it by its own width).
            content
                .ignoresSafeArea()
                .allowsHitTesting(state.isOpen)
                .accessibilityHidden(!state.isOpen)
        } else {
            content
                .accessibilityHidden(state.isOpen)
        }
    }
}

/// The sidebar, or the content, in a UIKit view of its own (in a hosting controller), which
/// `SideBarState` moves by its transform. SwiftUI moving them (an offset, every frame of a
/// swipe) went through their layout each time (more the more rows the sidebar had), and the
/// content's UIKit views took a new safe area each time.
private struct SlidingHost<Content: View>: UIViewControllerRepresentable {
    let state: SideBarState
    let isSideBar: Bool
    let content: Content

    func makeUIViewController(context: Context) -> SideBarHostController {
        let controller = SideBarHostController(rootView: root)
        if isSideBar {
            state.sideBarView = controller.host.view
            // Its edge over the content, as a pushed screen's.
            controller.host.view.layer.shadowColor = UIColor.black.cgColor
            controller.host.view.layer.shadowOpacity = 0.2
            controller.host.view.layer.shadowRadius = 8
            controller.host.view.layer.shadowOffset = .zero
        } else {
            state.contentView = controller.host.view
            // The window's width, side safe areas too, from the content's own view (SwiftUI's
            // was the safe area's). The sidebar mustn't size it: as wide as the screen was, it
            // kept everything at the landscape width after turning back.
            controller.onWidthChange = { [weak state] width in
                guard let state else { return }
                state.width = width
                if state.isOpen { state.reveal = width }
            }
        }
        state.placeSideBar()
        let state = state
        controller.onSafeAreaChange = { [weak state] in state?.placeSideBar() }
        return controller
    }

    func updateUIViewController(_ controller: SideBarHostController, context: Context) {
        controller.host.rootView = root
    }

    /// The hosting controller starts a new environment: the sidebar's state goes in again (the
    /// content's other shared things come with it, from `BrowserView`). VoiceOver's escape on
    /// the sidebar closes it.
    private var root: AnyView {
        let state = state
        guard isSideBar else { return AnyView(content.environment(state)) }
        return AnyView(content
            .environment(state)
            .accessibilityAction(.escape) { state.close() })
    }
}

final class SideBarHostController: UIViewController {
    let host: UIHostingController<AnyView>

    init(rootView: AnyView) {
        host = UIHostingController(rootView: rootView)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        view = PassThroughView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        addChild(host)
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Bounds and center, not the frame: its transform moves it.
        host.view.bounds = view.bounds
        host.view.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        // A shadow (the sidebar's) along its outline, not worked out from what's drawn each frame.
        if host.view.layer.shadowOpacity > 0 { host.view.layer.shadowPath = UIBezierPath(rect: view.bounds).cgPath }
        if view.bounds.width != reportedWidth {
            reportedWidth = view.bounds.width
            onWidthChange?(view.bounds.width)
        }
    }

    /// Turned (the safe area beside it changed) or first in a window: placed again, so it's
    /// clear of the screen's edge.
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        onSafeAreaChange?()
    }

    var onSafeAreaChange: (() -> Void)?
    /// Its width, each time it changes (the content's: the window's).
    var onWidthChange: ((CGFloat) -> Void)?
    private var reportedWidth: CGFloat = 0

    /// Touches where the sidebar isn't (it's off screen, or still sliding in) go to the content
    /// under it.
    private final class PassThroughView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? nil : hit
        }
    }
}

/// The content still showing while the sidebar slides: dimmed, and a tap puts it back.
/// (Swiping right is the window's pan, in `ScreenEdgePan`.)
private struct SideBarDim: View {
    let state: SideBarState

    var body: some View {
        Color.black
            .opacity(0.15 * state.reveal / max(state.width, 1))
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { state.close() }
            .allowsHitTesting(state.isOpen)
    }
}

/// The sidebar's swipes, on the whole window: UIKit's screen-edge swipe from the right edge opens
/// it (on a Mac, a two-finger swipe to the left near the window's right side), and a swipe to
/// the right anywhere closes it while it's open. They're attached to the
/// window (not to a view in front of the content), so they don't take touches from anything,
/// and scroll views wait for them to fail before they start scrolling. Neither starts for a
/// vertical swipe, so the sidebar's list scrolls as usual.
private struct ScreenEdgePan: UIViewRepresentable {
    let state: SideBarState

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        view.recognizers = [context.coordinator.openRecognizer, context.coordinator.closeRecognizer,
                            context.coordinator.trackpadOpenRecognizer]
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {
        context.coordinator.state = state
    }

    /// Adds the recognizers to whichever window it's in.
    final class InstallerView: UIView {
        var recognizers: [UIGestureRecognizer] = []

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            for recognizer in recognizers {
                recognizer.view?.removeGestureRecognizer(recognizer)
                newWindow?.addGestureRecognizer(recognizer)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var state: SideBarState?
        /// A drag in from the right edge: a plain pan that only takes touches starting there, as
        /// the line-number peek's does from the left (UIKit's screen-edge recognizer never
        /// started in landscape).
        let openRecognizer = UIPanGestureRecognizer()
        /// How near the window's right edge the drag has to start.
        private static let edgeWidth: CGFloat = 28
        let closeRecognizer = UIPanGestureRecognizer()
        /// On a Mac (or an iPad with a trackpad), where there's no screen edge to swipe from:
        /// a two-finger swipe to the left, with the pointer near the window's right side.
        let trackpadOpenRecognizer = UIPanGestureRecognizer()

        override init() {
            super.init()
            openRecognizer.addTarget(self, action: #selector(openPan(_:)))
            openRecognizer.delegate = self
            closeRecognizer.addTarget(self, action: #selector(closePan(_:)))
            closeRecognizer.delegate = self
            // A two-finger swipe to the right closes it too.
            closeRecognizer.allowedScrollTypesMask = .continuous
            trackpadOpenRecognizer.allowedScrollTypesMask = .continuous
            trackpadOpenRecognizer.allowedTouchTypes = []  // a trackpad's swipes only, never a touch
            trackpadOpenRecognizer.addTarget(self, action: #selector(trackpadOpenPan(_:)))
            trackpadOpenRecognizer.delegate = self
        }

        @objc private func trackpadOpenPan(_ recognizer: UIPanGestureRecognizer) {
            guard let state, let view = recognizer.view else { return }
            switch recognizer.state {
            case .changed:
                state.track(-recognizer.translation(in: view).x)
            case .ended:
                state.settle(velocity: -recognizer.velocity(in: view).x)
            case .cancelled, .failed:
                state.close()
            default:
                break
            }
        }

        /// How near the window's right side the pointer has to be for the two-finger swipe.
        private static func trackpadEdgeWidth(of window: UIView) -> CGFloat {
            max(120, window.bounds.width * 0.25)
        }

        @objc private func openPan(_ recognizer: UIPanGestureRecognizer) {
            guard let state, let view = recognizer.view else { return }
            switch recognizer.state {
            case .changed:
                state.track(-recognizer.translation(in: view).x)
            case .ended:
                state.settle(velocity: -recognizer.velocity(in: view).x)
            case .cancelled, .failed:
                state.close()
            default:
                break
            }
        }

        @objc private func closePan(_ recognizer: UIPanGestureRecognizer) {
            guard let state, let view = recognizer.view else { return }
            switch recognizer.state {
            case .changed:
                state.track(state.width - max(recognizer.translation(in: view).x, 0))
            case .ended:
                state.settle(velocity: -recognizer.velocity(in: view).x)
            case .cancelled, .failed:
                state.open()
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let state else { return false }
            if gestureRecognizer === trackpadOpenRecognizer {
                guard state.isEdgeSwipeEnabled, !state.isOpen, let window = trackpadOpenRecognizer.view
                else { return false }
                let velocity = trackpadOpenRecognizer.velocity(in: window)
                let location = trackpadOpenRecognizer.location(in: window)
                return location.x > window.bounds.width - Self.trackpadEdgeWidth(of: window)
                    && velocity.x < 0 && -velocity.x > abs(velocity.y)  // mostly leftward
            }
            if gestureRecognizer === openRecognizer {
                guard state.isEdgeSwipeEnabled, !state.isOpen, let window = openRecognizer.view else { return false }
                let velocity = openRecognizer.velocity(in: window)
                return velocity.x < 0 && -velocity.x > abs(velocity.y)  // mostly leftward
            }
            // Only for the sidebar itself: not for a sheet over it (Settings), nor while a row's
            // swipe actions (Delete) are out: swiping right puts those away, as in any list.
            guard state.isOpen, let window = closeRecognizer.view as? UIWindow,
                  window.rootViewController?.presentedViewController == nil,
                  !Self.showsSwipeActions(state.sideBarView)
            else { return false }
            let velocity = closeRecognizer.velocity(in: window)
            return velocity.x > 0 && velocity.x > abs(velocity.y)  // mostly rightward
        }

        /// A list row's swipe actions are out somewhere in `view`. UIKit has no public way to
        /// ask, so it looks for the view that holds them while it shows.
        private static func showsSwipeActions(_ view: UIView?) -> Bool {
            guard let view, !view.isHidden, view.alpha > 0 else { return false }
            if view.bounds.width > 1, NSStringFromClass(type(of: view)).contains("SwipeAction") { return true }
            return view.subviews.contains { showsSwipeActions($0) }
        }

        /// The edge drag only takes a touch that starts at the window's right edge.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === openRecognizer, let window = openRecognizer.view else { return true }
            return touch.location(in: window).x >= window.bounds.width - Self.edgeWidth
        }

        /// Alongside the screen's own drags: the Code level's peek follows any drag (it acts only
        /// on one from the left edge), and starting first, it kept the edge swipe from starting
        /// (on iPad, every time). Scroll views wait for these instead (below).
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// Scrolling (the file, the lists) waits until the touch is known not to be a sidebar
        /// swipe, which UIKit decides within a few points. (A row's swipe to delete is leftward,
        /// so it never closes the sidebar.)
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // Not the bottom bar's swipes: they start away from the edge, and waiting held them up.
            // Nothing waits for the two-finger swipe: it only starts near the right side, leftwards.
            gestureRecognizer !== trackpadOpenRecognizer
                && other is UIPanGestureRecognizer && !(other is BarPanRecognizer)
                && other !== openRecognizer && other !== closeRecognizer && other !== trackpadOpenRecognizer
        }
    }
}

/// The sidebar: the open project's row, which opens your projects' sheet, then its filter, Git
/// and review; the code font, the review's format, and Settings at the bottom.
struct SideBarView: View {
    /// The open project's id, or "" for none.
    let selectedID: String
    let onSelect: @MainActor (String) -> Void
    let onDelete: @MainActor (String) -> Void
    let onSettings: @MainActor () -> Void

    @State private var projects: [ProjectInfo] = []
    /// The projects' sheet (the title at the top of the sidebar).
    @State private var isChoosingProject = false
    /// The code font and its size, for pages and the symbol levels.
    @AppStorage(CodeTextStyle.fontKey) private var codeFont: CodeFont = .courier
    @AppStorage(CodeTextStyle.sizeKey) private var codeFontSize = Double(CodeTextStyle.defaultSize)
    @AppStorage(CodeTextStyle.themeKey) private var syntaxTheme: SyntaxTheme = .default
    /// Whether it shows: it's built ahead of time, and loads the projects each time it opens.
    @Environment(SideBarState.self) private var state: SideBarState?
    /// How comments are written in the review.
    @AppStorage("reviewFormat") private var reviewFormat: ReviewFormat = .compact
    /// Occurrences matches only identifiers of the selection's kind (tree-sitter).
    @AppStorage(OccurrenceTerm.sameKindKey) private var occurrencesSameKind = false

    // An explicit init (not the memberwise one) so passing in an existing `@MainActor` closure
    // doesn't warn about converting it to `@Sendable`.
    init(selectedID: String, onSelect: @escaping @MainActor (String) -> Void,
         onDelete: @escaping @MainActor (String) -> Void,
         onSettings: @escaping @MainActor () -> Void) {
        self.selectedID = selectedID
        self.onSelect = onSelect
        self.onDelete = onDelete
        self.onSettings = onSettings
    }

    var body: some View {
        List {
            // The open project (its title opens the projects' sheet): its filter, Git and review.
            if !selectedID.isEmpty {
                ProjectSection(projectID: selectedID, project: selectedProject) { isChoosingProject = true }
                    .id(selectedID)  // another project starts fresh
            } else {
                Section {
                    ProjectHeaderRow(project: nil) { isChoosingProject = true }
                }
            }
            // Options: denser rows than the lists above.
            Section("Code") {
                HStack(spacing: 8) {
                    Picker("Font", selection: $codeFont) {
                        ForEach(CodeFont.allCases, id: \.self) { font in
                            Text(font.title).tag(font)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer(minLength: 4)
                    Text("\(Int(codeFontSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("Size", value: $codeFontSize, in: CodeTextStyle.sizes, step: 1)
                        .labelsHidden()
                }
                .optionRow()
                Picker("Colors", selection: $syntaxTheme) {
                    ForEach(SyntaxTheme.allCases, id: \.self) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .optionRow()
                // How code looks in the chosen font, size and colors.
                CodePreviewLine(font: codeFont, size: codeFontSize, theme: syntaxTheme)
                    .optionRow()
            }
            .environment(\.defaultMinListRowHeight, 34)  // lets the option rows be shorter
            Section {
                Picker("Comments", selection: $reviewFormat) {
                    Text("Compact").tag(ReviewFormat.compact)
                    Text("Markdown").tag(ReviewFormat.markdown)
                }
                .optionRow()
                Toggle("Same Kind Occurrences", isOn: $occurrencesSameKind)
                    .optionRow()
            } header: {
                Text("Options")
            } footer: {
                Text(optionsFooter)
                    .font(.caption2)
            }
            .environment(\.defaultMinListRowHeight, 34)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .refreshable { await state?.refreshProject?() }
        .sheet(isPresented: $isChoosingProject) {
            ProjectsSheet(projects: $projects, selectedID: selectedID,
                          onSelect: { id in
                              isChoosingProject = false
                              onSelect(id)
                          },
                          onDelete: onDelete)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { settingsButton }
        .background(Color(uiColor: .systemGroupedBackground))
        .modifier(SideBarScrollLock(state: state))
        // Read once, and again only when the list is saved (not each time it opens: that was
        // work during the swipe's first frames).
        .task(id: ProjectListVersion.shared.value) {
            projects = await ProjectStore.shared.projects()
        }
    }

    /// What the options do, briefly.
    private var optionsFooter: String {
        let comments = reviewFormat == .compact
            ? String(localized: "Comments start with the file and lines, like main.c:12-14.")
            : String(localized: "Comments start with a heading for the file and lines, and the code.")
        let kind = occurrencesSameKind
            ? String(localized: "Occurrences finds only names of the same kind (a field, a type…), not in comments or strings; slower on big projects.")
            : String(localized: "Occurrences finds the word anywhere.")
        return comments + " " + kind
    }

    /// The open project, for its row on top (`nil` until the list is read).
    private var selectedProject: ProjectInfo? {
        projects.first { $0.id == selectedID }
    }

    private var settingsButton: some View {
        Button { onSettings() } label: {
            Label("Settings", systemImage: "gearshape")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// The open project's row, at the top of the sidebar: its icon, name, where it's from and the
/// space it takes on this device (or Choose Project, with none open). Tap it for the projects'
/// sheet.
struct ProjectHeaderRow: View {
    let project: ProjectInfo?
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: project?.symbolImage ?? "folder")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: project?.title ?? String(localized: "Choose Project"))
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    if let subtitle = project?.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if let project, let bytes = ProjectSizes.shared.bytes[project.id], bytes > 0 {
                    Text(bytes, format: .byteCount(style: .file))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(bytes.formatted(.byteCount(style: .file))) on this device")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Chooses another project")
    }
}

/// Your projects, from the sidebar's title: tap one to open it; swipe to delete it (or its
/// clone), hold and drag to reorder; Add Project.
private struct ProjectsSheet: View {
    @Binding var projects: [ProjectInfo]
    let selectedID: String
    let onSelect: @MainActor (String) -> Void
    let onDelete: @MainActor (String) -> Void

    /// Add Project's alert, and what's typed in it.
    @State private var isAddingProject = false
    @State private var newProjectAddress = ""
    /// Add Local Folder's picker, and why a folder couldn't be added.
    @State private var isPickingFolder = false
    /// Delete Clone swiped on a project: asks first.
    @State private var cloneToDelete: ProjectInfo?
    @State private var folderError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(projects) { project in
                        item(isSelected: isSelected(project.id)) { onSelect(project.id) } label: {
                            SideBarProjectRow(project: project)
                        }
                        .swipeActions {
                            Button(role: .destructive) { delete(project) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            // A clone downloaded here (your own folder isn't the app's to delete):
                            // its files go, the project stays.
                            if let record = CloneIndex.shared.record(forProject: project.id), !record.isLocal {
                                Button { cloneToDelete = project } label: {
                                    Label("Delete Clone", systemImage: "externaldrive.badge.minus")
                                }
                                .tint(.orange)
                            }
                        }
                        .accessibilityAction(named: "Move Up") { move(project, by: -1) }
                        .accessibilityAction(named: "Move Down") { move(project, by: 1) }
                    }
                    // Hold a project and drag it.
                    .onMove { from, to in
                        projects.move(fromOffsets: from, toOffset: to)
                        saveOrder()
                    }
                    // A repository's link (GitHub, Codeberg), or a folder on this device (in Files, or in Finder on a Mac): read
                    // where it is.
                    Menu {
                        Button("Paste Link", systemImage: "link") {
                            newProjectAddress = ""
                            isAddingProject = true
                        }
                        Button("Add Local Folder", systemImage: "folder.badge.plus") { isPickingFolder = true }
                    } label: {
                        Label("Add Project", systemImage: "plus")
                    }
                } footer: {
                    if projects.isEmpty {
                        Text("A project is a repository on GitHub or Codeberg, a folder of one on GitHub, or a folder on this device.")
                    }
                }
                .environment(\.defaultMinListRowHeight, 34)  // one line each
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): addLocalFolder(url)
            case .failure(let error): folderError = error.localizedDescription
            }
        }
        .confirmationDialog("Delete the clone?",
                            isPresented: Binding(get: { cloneToDelete != nil }, set: { if !$0 { cloneToDelete = nil } }),
                            titleVisibility: .visible, presenting: cloneToDelete) { project in
            Button("Delete Clone", role: .destructive) { deleteClone(of: project) }
        } message: { _ in
            Text("Its files are removed from this device. They download one by one again when you open them.")
        }
        .alert("Couldn’t Add Folder", isPresented: Binding(get: { folderError != nil },
                                                           set: { if !$0 { folderError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(folderError ?? "")
        }
        .alert("Add Project", isPresented: $isAddingProject) {
            TextField("owner/repository", text: $newProjectAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Cancel", role: .cancel) {}
            Button("Add") { addProject() }
                .disabled(RepoLink.typed(newProjectAddress) == nil)
        } message: {
            Text("Enter a GitHub repository, like apple/swift, or a link to one (or to a folder of one), or to a repository on Codeberg.")
        }
    }

    /// VoiceOver's Move Up and Move Down.
    private func move(_ project: ProjectInfo, by step: Int) {
        guard let from = projects.firstIndex(of: project) else { return }
        let to = from + step
        guard projects.indices.contains(to) else { return }
        projects.swapAt(from, to)
        saveOrder()
    }

    private func saveOrder() {
        let ids = projects.map(\.id)
        Task { await ProjectStore.shared.setOrder(ids) }
    }

    /// Adds the project typed in Add Project's alert, and opens it.
    private func addProject() {
        guard let link = RepoLink.typed(newProjectAddress) else { return }
        Task {
            let project = await ProjectStore.shared.add(link)
            projects = await ProjectStore.shared.projects()
            onSelect(project.id)
        }
    }

    /// Adds the folder picked as a project (read where it is, edits included), and opens it.
    private func addLocalFolder(_ url: URL) {
        Task {
            do {
                let folder = try LocalFolderAccess.folder(picked: url)
                let project = await ProjectStore.shared.add(local: folder)
                do {
                    try await CloneStore.shared.addLocal(project)
                } catch {
                    await ProjectStore.shared.remove(id: project.id)
                    throw error
                }
                projects = await ProjectStore.shared.projects()
                onSelect(project.id)
            } catch {
                folderError = error.localizedDescription
            }
        }
    }

    /// A project looks selected while it's open.
    private func isSelected(_ id: String) -> Bool {
        id == selectedID
    }

    /// A row that's tapped to choose it, gray while it's the open one.
    private func item<RowLabel: View>(isSelected: Bool, action: @escaping @MainActor () -> Void,
                                      @ViewBuilder label: () -> RowLabel) -> some View {
        return Button { action() } label: {
            label()
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .listRowBackground(isSelected
            ? Color(uiColor: .systemGray4)
            : Color(uiColor: .secondarySystemGroupedBackground))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Deletes the project's clone: it stays, its files downloading one by one again.
    private func deleteClone(of project: ProjectInfo) {
        GitDownloads.shared.cancel(projectID: project.id)  // a pull going on
        Task {
            await CloneStore.shared.delete(projectID: project.id)
            CloneChanges.shared.didDeleteClone(project.id)
        }
    }

    /// Removes the project from the list, with its clone. Files downloaded one by
    /// one stay on the device.
    private func delete(_ project: ProjectInfo) {
        projects.removeAll { $0.id == project.id }
        GitDownloads.shared.cancel(projectID: project.id)  // a clone going on
        ProjectFilterStore.standard.remove(for: project.id)
        ProjectSizes.shared.forget(project.id)
        onDelete(project.id)
        Task {
            await CloneStore.shared.delete(projectID: project.id)
            await ProjectStore.shared.remove(id: project.id)
            ProjectSymbolIndex.deleteSaved(projectID: project.id)
        }
    }
}

/// A project, on one line: its name, then owner · branch (and folder), and the space it takes
/// on this device.
private struct SideBarProjectRow: View {
    let project: ProjectInfo
    /// Cloning or pulling, perhaps while another project shows. Read here, so only the row
    /// redraws when it changes, not the whole sidebar.
    private var isDownloading: Bool { GitDownloads.shared.active.contains(project.id) }
    /// The space it takes (`ProjectSizes`, saved): measured again only once it's changed, while
    /// the sidebar shows.
    private var storedBytes: Int64? { ProjectSizes.shared.bytes[project.id] }
    @Environment(SideBarState.self) private var sideBar: SideBarState?

    private var measureKey: String {
        "\(sideBar?.isOpen ?? true) \(ProjectSizes.shared.needsMeasuring(project.id))"
    }

    var body: some View {
        Label {
            // One line: the name, then owner · branch (and folder), smaller.
            HStack(spacing: 6) {
                Text(project.title)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text([project.subtitle, project.ref].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if isDownloading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Downloading")
                } else if let storedBytes, storedBytes > 0 {
                    Text(storedBytes, format: .byteCount(style: .file))
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .accessibilityLabel("\(storedBytes.formatted(.byteCount(style: .file))) on this device")
                }
            }
        } icon: {
            Image(systemName: project.symbolImage)
                .foregroundStyle(.tint)
        }
        .task(id: measureKey) {
            guard sideBar?.isOpen != false else { return }
            await ProjectSizes.shared.measure(project)
        }
    }
}

private extension View {
    /// The sidebar's option rows: smaller text and less padding than the lists'.
    func optionRow() -> some View {
        font(.subheadline)
            .controlSize(.small)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 12))
    }
}

/// How code looks in the chosen font, size and colors. Its own view, with only those as inputs:
/// it's colored (parsed) only when one of them changes, not each time the sidebar redraws.
private struct CodePreviewLine: View {
    let font: CodeFont
    let size: Double
    let theme: SyntaxTheme

    var body: some View {
        Text(SyntaxColoring.shared.attributed("int main(void) { return 0; } // hi", fileExtension: "c", theme: theme))
            .font(CodeTextStyle(font: font, size: CGFloat(size)).swiftUIFont)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityHidden(true)
    }
}

/// Off screen, the sidebar's list doesn't scroll (status-bar taps go to the screen showing). A
/// modifier of its own, so only it redraws as the sidebar opens and closes.
private struct SideBarScrollLock: ViewModifier {
    let state: SideBarState?

    func body(content: Content) -> some View {
        content.scrollDisabled(!(state?.isOpen ?? true))
    }
}
