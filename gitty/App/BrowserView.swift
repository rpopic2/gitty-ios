import SwiftUI
import UIKit

/// The root: the sidebar (projects, Settings), with the open project's code over it. The open project
/// is remembered across launches. Links shared from Safari arrive as `gitty://open?url=…` (see the
/// gittyShare extension). Only projects' files open: a GitHub link opens its repository as a
/// project (added if it's new); any other address is refused, with Open in Browser.
struct BrowserView: View {
    /// The open project; "" for none yet.
    @AppStorage("openProjectID") private var openProjectID = ""
    /// An address that's neither one of your projects' files nor a repository: refused, with Open
    /// in Browser if it's a link at all.
    @State private var refusedAddress: String?
    @Environment(\.openURL) private var openURL
    /// The Code level is open over the sidebar (once there's a project).
    @State private var isCodeShown = true
    /// What the open project's screens share.
    @State private var code: CodeScreenState?
    @Namespace private var pagerNamespace
    @State private var isShowingSettings = false
    /// The review that Comment adds to, kept until it's shared or deleted.
    @State private var review = ReviewDraft()
    /// The identifier highlighted on pages, kept across files until it's removed.
    @State private var highlights = HighlightState()
    /// Diffs asked for anywhere (History, a comparison chosen): the Code level shows them.
    @State private var diffRequests = DiffRequests()
    /// The code font and size, chosen in the sidebar.
    @AppStorage(CodeTextStyle.fontKey) private var codeFont: CodeFont = .courier
    @AppStorage(CodeTextStyle.sizeKey) private var codeFontSize = Double(CodeTextStyle.defaultSize)
    @AppStorage(CodeTextStyle.themeKey) private var syntaxTheme: SyntaxTheme = .default

    /// The cards and search results stacked over the Code level.
    @State private var cardPath: [CardRoute] = []

    private var codeTextStyle: CodeTextStyle {
        CodeTextStyle(font: codeFont, size: CGFloat(codeFontSize), theme: syntaxTheme)
    }

    // In parts: as one chain of modifiers it was too much for the compiler to type-check.
    var body: some View {
        followsProject(on: screen)
            .environment(\.codeTextStyle, codeTextStyle)
            .sheet(isPresented: $isShowingSettings) { SettingsView() }
            .onOpenURL(perform: openShared)
            .onAppear { if code == nil { open(projectID: openProjectID) } }  // the one left open last time
            .alert("gitty Opens Repositories", isPresented: Binding(get: { refusedAddress != nil },
                                                                    set: { if !$0 { refusedAddress = nil } }),
                   presenting: refusedAddress) { address in
                if let url = AddressParser.url(from: address) {
                    Button("Open in Browser") { openURL(url) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This isn’t a link to a repository on GitHub or Codeberg, or one of its files. Folders on this device are added from the sidebar.")
            }
    }

    /// The sidebar and what's over it, with what its views share.
    private var screen: some View {
        NavigationStack(path: screens) {
            SideBarView(
                selectedID: openProjectID,
                onShowCode: openProjectID.isEmpty ? nil : { isCodeShown = true },
                onSelect: open(projectID:),
                onDelete: { if $0 == openProjectID { open(projectID: "") } },
                onSettings: { isShowingSettings = true }
            )
            .navigationDestination(for: Screen.self) { shown in
                if let code { codeScreen(shown, code) }
            }
        }
        // Like Mail's compose window: swiping it down sets the review aside, docked above the bar.
        .sheet(isPresented: $review.isComposing) { ReviewComposer(draft: review) }
        .background {
            if let code { codeScreen(nil, code).id(ObjectIdentifier(code)) }
        }
        .environment(review)
        .environment(highlights)
        .environment(diffRequests)
    }

    /// What's open over the sidebar: the Code level, then the stack's pages. No project, no Code level.
    private var screens: Binding<[Screen]> {
        Binding(get: { (isCodeShown && !openProjectID.isEmpty ? [Screen.code] : []) + cardPath.map { Screen.page($0) } },
                set: { screens in
                    isCodeShown = screens.contains(.code)
                    cardPath = screens.compactMap { if case .page(let page) = $0 { page } else { nil } }
                })
    }

    private func codeScreen(_ screen: Screen?, _ code: CodeScreenState) -> CodeScreen {
        CodeScreen(screen: screen, state: code, pagerNamespace: pagerNamespace, isCodeShown: $isCodeShown,
                   onOpen: open(_:), cardPath: $cardPath)
    }

    private func showSideBar() {
        cardPath = []
        isCodeShown = false
    }

    private func followsProject<Content: View>(on content: Content) -> some View {
        content
            .onChange(of: diffRequests.sideBarCount) { showSideBar() }
            .modifier(FollowsProject(projectID: openProjectID))
    }

    private func openShared(_ link: URL) {
        guard let address = AddressParser.sharedAddress(in: link) else { return }
        guard let url = AddressParser.url(from: address) else { return refusedAddress = address }
        open(url)
    }

    /// Makes a project the open one, on fresh screens. Chosen in the sidebar, it stays there: Code
    /// shows it.
    private func open(projectID: String) {
        guard projectID != openProjectID || code == nil else { return }
        openProjectID = projectID
        cardPath = []
        code?.model.close()
        code = projectID.isEmpty ? nil : CodeScreenState(projectID: projectID)
    }

    /// A repository's link opens it (added to your projects if it's new), a file's its project, with
    /// the Code level at the file. A GitHub file of no project of yours: its repository is added
    /// (the file shows if it's on the project's branch). Anything else is refused.
    private func open(_ url: URL) {
        Task {
            if let project = ProjectSymbolIndex.project(containing: url, in: await ProjectStore.shared.projects()) {
                open(projectID: project.id)
                code?.fileToShow = url
            } else if let repository = RepoLink(url) ?? RepoLink(rawFile: url) {
                open(projectID: await ProjectStore.shared.add(repository).id)
                if RepoLink(url) == nil { code?.fileToShow = url }
            } else {
                return refusedAddress = url.absoluteString
            }
            cardPath = []
            isCodeShown = true
        }
    }
}

/// Keeps the open project as it is now, whatever shows: as the app opens or is come back to, a local
/// folder is read again (edited elsewhere meanwhile) and the branches are listed; they're read again
/// each time it changes.
private struct FollowsProject: ViewModifier {
    let projectID: String

    func body(content: Content) -> some View {
        content
            .task(id: projectID) { await update() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { await update() }
            }
            .onChange(of: CloneChanges.shared.changes[projectID]) { reload() }
    }

    private func reload() {
        guard !projectID.isEmpty else { return }
        Task { await ProjectBranches.of(projectID).load() }
    }

    private func update() async {
        if CloneIndex.shared.record(forProject: projectID)?.isLocal == true,
           (try? await CloneStore.shared.refreshLocal(projectID: projectID)) == true {
            CloneChanges.shared.didChange(projectID)
        }
        guard let project = await ProjectStore.shared.project(id: projectID) else { return }
        let branches = ProjectBranches.of(projectID)
        branches.current = project.ref
        if branches.refs == nil { await branches.load() }
        guard branches.clone.map({ CloneIndex.shared.isRepository($0) }) ?? (project.webLink != nil) else { return }
        branches.updateAutomatically()
    }
}
