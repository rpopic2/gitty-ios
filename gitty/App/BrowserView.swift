import SwiftUI
import UIKit

/// The root: the sidebar (projects, Settings), with the file at the URL the reader entered over it,
/// or the start page before any (it opens there; going back shows the sidebar). The last opened URL and the open project are
/// remembered across launches. Links shared from Safari arrive as `gitty://open?url=…` (see the
/// gittyShare extension). Only projects' files open: a GitHub link opens its repository as a
/// project (added if it's new); any other address is refused, with Open in Browser.
struct BrowserView: View {
    @AppStorage("currentURL") private var currentURLString = ""
    /// The project chosen in the sidebar (its section there); "" for none yet.
    @AppStorage("openProjectID") private var openProjectID = ""
    /// The file just opened (from the search, the bar or a link), which starts at its own entry
    /// in the Code level. The file shown at launch comes back where it was left instead.
    @State private var openedURL: URL?
    /// The open project, for the bar while no file is open.
    @State private var openProject: ProjectInfo?
    @State private var isEditingAddress = false
    /// A shared or pasted address that isn't a URL we can open: shown in the editor with the reason.
    @State private var rejectedAddress: String?
    /// An address that's neither one of your projects' files nor on GitHub: refused, with Open
    /// in Browser.
    @State private var refusedURL: URL?
    @Environment(\.openURL) private var openURL
    /// The Code level (or, with no file, the start page) is open over the sidebar.
    @State private var isCodeShown = true
    /// What the open file's screens share.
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

    /// The cards and search results stacked over the open file's Code level (or, opened from the
    /// sidebar, right over it).
    @State private var cardPath: [CardRoute] = []
    /// The app or a project just opened: its Diffs page is to come up, once its file shows, if it
    /// was left there.
    @State private var isOpeningProject = true

    private var codeTextStyle: CodeTextStyle {
        CodeTextStyle(font: codeFont, size: CGFloat(codeFontSize), theme: syntaxTheme)
    }

    private var currentURL: URL? {
        currentURLString.isEmpty ? nil : URL(string: currentURLString)
    }

    // In parts: as one chain of modifiers it was too much for the compiler to type-check.
    var body: some View {
        followsSwitches(on: screen)
            .environment(\.codeTextStyle, codeTextStyle)
            .sheet(isPresented: $isShowingSettings) { SettingsView() }
            .onOpenURL(perform: openShared)
            // The file left open last time, held to the rule any opened file is: one of no
            // project of yours (from before only projects' files opened, or a project since
            // removed) isn't opened again.
            .task {
                guard let url = currentURL else { return }
                if ProjectSymbolIndex.project(containing: url, in: await ProjectStore.shared.projects()) == nil,
                   currentURL == url {
                    currentURLString = ""
                }
            }
            // Another file: its own Code level, with nothing stacked on it.
            .onChange(of: currentURLString, initial: true) {
                cardPath = []
                code = currentURL.map { CodeScreenState(url: $0, opensAtFile: $0 == openedURL) }
            }
            .task(id: [openProjectID, currentURLString, "\(isOpeningProject)"]) { await showDiffsFirst() }
            .onChange(of: cardPath) {
                // Where the project opens next time. (While one's opening, the stack that closes is
                // the last one's.)
                if !isOpeningProject {
                    UserDefaults.standard.set(cardPath.contains(.diffs(projectID: openProjectID)), forKey: Self.diffsKey(openProjectID))
                }
            }
            // Again when a download ends: a project just cloned has its files.
            .task(id: [openProjectID, currentURLString, "\(GitDownloads.shared.finished[openProjectID] ?? 0)"]) {
                let current = currentURL
                openProject = openProjectID.isEmpty ? nil : await ProjectStore.shared.project(id: openProjectID)
                // No file open: the project's.
                guard current == nil,
                      let start = await ProjectStartFile.find(projectID: openProjectID, current: current),
                      currentURL == nil
                else { return }
                show(start)
            }
            .onChange(of: isEditingAddress) { _, isEditing in
                if !isEditing { rejectedAddress = nil }
            }
            .alert("gitty Opens Repositories", isPresented: Binding(get: { refusedURL != nil },
                                                                         set: { if !$0 { refusedURL = nil } }),
                   presenting: refusedURL) { url in
                Button("Open in Browser") { openURL(url) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This link isn’t a repository on GitHub or Codeberg, or one of its files. Folders on this device are added from the sidebar.")
            }
    }

    /// The sidebar and what's over it, with what its views share.
    private var screen: some View {
        let project: ProjectInfo? = openProject  // read here, so the start page follows it
        return NavigationStack(path: screens) {
            SideBarView(
                selectedID: openProjectID,
                onShowCode: { isCodeShown = true },
                onSelect: showProject,
                onDelete: { id in if id == openProjectID { openProjectID = "" } },
                onSettings: { isShowingSettings = true }
            )
            .navigationDestination(for: Screen.self) { shown in
                if let code {
                    codeScreen(shown, code)
                } else if currentURL == nil {
                    startPage(of: project)
                }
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

    /// What's open over the sidebar: the Code level, then the stack's pages.
    private var screens: Binding<[Screen]> {
        Binding(get: { (isCodeShown ? [Screen.code] : []) + cardPath.map { Screen.page($0) } },
                set: { screens in
                    isCodeShown = screens.contains(.code)
                    cardPath = screens.compactMap { if case .page(let page) = $0 { page } else { nil } }
                })
    }

    private func codeScreen(_ screen: Screen?, _ code: CodeScreenState) -> CodeScreen {
        CodeScreen(screen: screen, state: code, pagerNamespace: pagerNamespace, isCodeShown: $isCodeShown,
                   isEditingAddress: $isEditingAddress, rejectedAddress: rejectedAddress,
                   onOpen: open, onPasteAndGo: pasteAndGo, onCloseFile: closeFile,
                   projectID: openProjectID, cardPath: $cardPath)
    }

    /// No file open. A project opens at its file (see the task on `currentURLString`): this is only
    /// for no project yet, or one with no files (not cloned yet: Clone is in its section of the
    /// sidebar), with its name in the bar (empty: "Enter URL"); tap it to paste a link.
    private func startPage(of project: ProjectInfo?) -> some View {
        ZStack(alignment: .bottom) {
            NoFileView(hasProject: !openProjectID.isEmpty, onShowProject: showSideBar)
            if isEditingAddress {
                AddressEditor(initialText: rejectedAddress ?? "", showsInitialError: rejectedAddress != nil,
                              onOpen: open, onCancel: { isEditingAddress = false })
                    .id(rejectedAddress)  // a new rejected share restarts the editor with it
            } else {
                BottomBarStack(title: project?.title ?? "", isCollapsed: false, progressFraction: 0,
                               isProgressVisible: false, onExpand: {}, onEdit: { isEditingAddress = true },
                               copyText: project?.webURL?.absoluteString, onPasteAndGo: pasteAndGo)
            }
        }
        .codeLevelBack { showSideBar() }
    }

    private func showSideBar() {
        cardPath = []
        isCodeShown = false
    }

    private func followsSwitches<Content: View>(on content: Content) -> some View {
        content
            // The open project moved to another branch or tag: the open file too, at its address
            // there (a GitHub project's has the branch in it; a local folder's doesn't change, and
            // its Code level reads the new files itself).
            .onChange(of: CloneChanges.shared.switches[openProjectID]) { _, change in
                followSwitch(change)
            }
            .onChange(of: diffRequests.sideBarCount) { showSideBar() }
            .modifier(FollowsProject(projectID: openProjectID))
    }

    private func followSwitch(_ change: CloneChanges.RefSwitch?) {
        guard let change, change.oldPrefix != change.newPrefix,
              currentURLString.hasPrefix(change.oldPrefix),
              URL(string: change.newPrefix + currentURLString.dropFirst(change.oldPrefix.count)) != nil
        else { return }
        let moved = change.newPrefix + currentURLString.dropFirst(change.oldPrefix.count)
        if openedURL?.absoluteString == currentURLString { openedURL = URL(string: moved) }
        isOpeningProject = true  // on Diffs again, if it was
        currentURLString = moved  // a fresh screen, at the new branch
    }

    private func openShared(_ link: URL) {
        guard let address = AddressParser.sharedAddress(in: link) else { return }
        openAddress(address)
    }

    /// Long-press on the bar ▸ Paste and Go.
    private func pasteAndGo() {
        guard let address = Clipboard.address() else { return }
        openAddress(address)
    }

    /// Same as typing the address into the bar and tapping Go.
    private func openAddress(_ address: String) {
        switch AddressParser.parse(address) {
        case .url(let url):
            open(url)
        case .invalid:
            rejectedAddress = address
            isEditingAddress = true
            isCodeShown = true
        }
    }

    /// Opening a file shows its code, from its own entry.
    private func open(_ url: URL) {
        isOpeningProject = false
        isCodeShown = true
        openFile(url)
    }

    /// Only a project's file opens. A GitHub file of no project of yours: its repository is
    /// added, and the file opens once its files are listed (if it's on the project's branch).
    /// Anything else is refused.
    private func openFile(_ url: URL) {
        isEditingAddress = false
        if let repository = RepoLink(url) {
            openProject(repository)
            return
        }
        Task {
            if ProjectSymbolIndex.project(containing: url, in: await ProjectStore.shared.projects()) != nil {
                show(url)
            } else if let repository = RepoLink(rawFile: url) {
                let project = await ProjectStore.shared.add(repository)
                ProjectListVersion.shared.bump()
                showProject(project.id)
                if let listed = try? await ProjectStore.shared.tree(for: project.id).0,
                   ProjectSymbolIndex.project(containing: url, in: [listed]) != nil {
                    isOpeningProject = false
                    show(url)
                }
            } else {
                refusedURL = url
            }
        }
    }

    /// Forgets a file that couldn't be read (so its project doesn't open at it again) and its
    /// saved copy (never a clone's file). With no file open, the project's next one opens.
    private func closeFile() {
        guard let url = currentURL else { return }
        Task {
            await OpenHistory.shared.remove(url)
            await DocumentStore.shared.delete(url)
            if currentURL == url { currentURLString = "" }
        }
    }

    private func show(_ url: URL) {
        Task { await OpenHistory.shared.recordOpen(url) }  // for the file a project opens at
        openedURL = url
        currentURLString = url.absoluteString  // the same URL keeps its screen: no reload
    }

    /// A repository (or folder) link: add it to the projects and show its files.
    private func openProject(_ repository: RepoLink) {
        Task {
            let project = await ProjectStore.shared.add(repository)
            ProjectListVersion.shared.bump()
            showProject(project.id)
        }
    }

    /// Makes a project the open one, at the Code level: its file it opens at (the last one
    /// opened, see `ProjectStartFile`), unless the open file is already in it.
    private func showProject(_ id: String) {
        isOpeningProject = true
        showCode(of: id)
    }
}

extension BrowserView {
    /// Whether a project was left on its Diffs page (or something opened from it).
    private static func diffsKey(_ projectID: String) -> String { "opensOnDiffs:" + projectID }

    /// The project just opened, on its Diffs page if it was left there: with a repository, and
    /// once its file is the one open under it.
    private func showDiffsFirst() async {
        guard isOpeningProject, let url = currentURL,
              let project = ProjectSymbolIndex.project(containing: url, in: await ProjectStore.shared.projects()),
              project.id == openProjectID
        else { return }
        let clone = await CloneStore.shared.record(forProject: project.id)
        guard !Task.isCancelled else { return }
        isOpeningProject = false
        guard UserDefaults.standard.bool(forKey: Self.diffsKey(project.id)),
              clone.map({ CloneIndex.shared.isRepository($0) }) ?? (project.webLink != nil) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true  // where it starts, not a page opened
        withTransaction(transaction) {
            cardPath = [.diffs(projectID: project.id)]
            isCodeShown = false  // back from it is the sidebar, as when it's opened there
        }
    }

    private func showCode(of projectID: String) {
        openProjectID = projectID
        isEditingAddress = false
        isCodeShown = true
        let current = currentURL
        Task {
            let start = await ProjectStartFile.find(projectID: projectID, current: current)
            // Another project chosen, or a file opened, meanwhile: that wins.
            guard openProjectID == projectID, currentURL == current else { return }
            if let start {
                openFile(start)
            } else if let current, ProjectSymbolIndex.project(containing: current,
                                                              in: await ProjectStore.shared.projects())?.id == projectID {
                return  // the open file is in it
            } else {
                // Nothing of it to open yet (not cloned): no other project's file, and its section
                // in the sidebar, with Clone.
                currentURLString = ""
                showSideBar()
            }
        }
    }
}

/// Keeps the open project's branches as they are now, whatever shows: listed as the app opens or is
/// come back to, and read again after each pull or download.
private struct FollowsProject: ViewModifier {
    let projectID: String

    func body(content: Content) -> some View {
        content
            .task(id: projectID) { await update() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { await update() }
            }
            .onChange(of: CloneChanges.shared.pulls[projectID]) { reload() }
            .onChange(of: CloneChanges.shared.fetches[projectID]) { reload() }
            .onChange(of: CloneChanges.shared.deletedClones[projectID]) { reload() }
            .onChange(of: GitDownloads.shared.finished[projectID]) { reload() }
    }

    private func reload() {
        guard !projectID.isEmpty else { return }
        Task { await ProjectBranches.of(projectID).load() }
    }

    private func update() async {
        guard let project = await ProjectStore.shared.project(id: projectID) else { return }
        let branches = ProjectBranches.of(projectID)
        branches.current = project.ref
        if branches.refs == nil { await branches.load() }
        guard branches.clone.map({ CloneIndex.shared.isRepository($0) }) ?? (project.webLink != nil) else { return }
        branches.updateAutomatically()
    }
}

/// No file open: before any project, how to get one; a project with nothing to read yet (not
/// cloned), where Clone is.
private struct NoFileView: View {
    let hasProject: Bool
    let onShowProject: @MainActor () -> Void

    var body: some View {
        Group {
            if hasProject {
                ContentUnavailableView {
                    Label("Nothing to Read Yet", systemImage: "arrow.down.circle")
                } description: {
                    Text("Clone the project from its section in the sidebar to read its files.")
                } actions: {
                    Button("Show Project", action: onShowProject)
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView(
                    "Start with a Repository",
                    systemImage: "folder.badge.plus",
                    description: Text("Paste a link to a repository on GitHub or Codeberg into the bar below to open it as a project, like https://github.com/apple/swift. Folders on this device are added from the sidebar.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}
