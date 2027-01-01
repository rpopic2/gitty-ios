import SwiftUI
import UIKit

/// The root: the sidebar, with the open project's code over it. A repository's link opens it as a
/// project; other addresses are refused.
struct BrowserView: View {
    /// The open project; "" for none yet.
    @AppStorage("openProjectID") private var openProjectID = ""
    /// Neither one of your projects' files nor a repository.
    @State private var refusedAddress: String?
    @State private var isAdding = false
    @State private var addError: String?
    @Environment(\.openURL) private var openURL
    /// Those of the open project under the stack's pages: the feed, then the Code level.
    @State private var levels: [Screen] = [.feed]
    @State private var code: CodeScreenState?
    @Namespace private var pagerNamespace
    @State private var isShowingSettings = false
    @State private var review = ReviewDraft()
    @State private var highlights = HighlightState()
    /// Diffs asked for anywhere: the Code level shows them.
    @State private var diffRequests = DiffRequests()
    @AppStorage(CodeTextStyle.fontKey) private var codeFont: CodeFont = .default
    @AppStorage(CodeTextStyle.sizeKey) private var codeFontSize = Double(CodeTextStyle.defaultSize)
    @AppStorage(CodeTextStyle.themeKey) private var syntaxTheme: SyntaxTheme = .default
    @AppStorage(CodeTextStyle.wrapsLinesKey) private var wrapsLines = true

    @State private var cardPath: [CardRoute] = []

    private var codeTextStyle: CodeTextStyle {
        CodeTextStyle(font: codeFont, size: CGFloat(codeFontSize), theme: syntaxTheme, wrapsLines: wrapsLines)
    }

    // In parts: too much for the compiler to type-check as one chain.
    var body: some View {
        screen
            .modifier(FollowsProject(projectID: openProjectID))
            .environment(\.codeTextStyle, codeTextStyle)
            .sheet(isPresented: $isShowingSettings) { SettingsView() }
            .alert("Couldn’t Add Project", isPresented: Binding(get: { addError != nil }, set: { if !$0 { addError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(addError ?? "")
            }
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
                Text("This isn’t a link to a repository on GitHub or Codeberg, or one of its files, commits, issues or pull requests. Folders on this device are added from the sidebar.")
            }
    }

    private var screen: some View {
        NavigationStack(path: screens) {
            SideBarView(
                onSelect: {
                    open(projectID: $0)
                    levels = [.feed]
                },
                isAdding: isAdding,
                onAdd: { link in Task { await add(link) } },
                onDelete: { if $0 == openProjectID { open(projectID: "") } },
                onSettings: { isShowingSettings = true }
            )
            .navigationDestination(for: Screen.self) { shown in
                if let code { codeScreen(shown, code) }
            }
        }
        .overlay(alignment: .top) {
            if !screens.wrappedValue.isEmpty { StatusCapsule(projectID: openProjectID).id(openProjectID) }
        }
        .modifier(GitProblemAlert())
        // Like Mail's compose window: swiping it down sets the review aside, docked above the bar.
        .sheet(isPresented: $review.isComposing) { ReviewComposer(draft: review) }
        .background {
            if let code { codeScreen(nil, code).id(ObjectIdentifier(code)) }
        }
        .environment(review)
        .environment(highlights)
        .environment(diffRequests)
    }

    /// The levels, then the stack's pages.
    private var screens: Binding<[Screen]> {
        Binding(get: {
                    let under: [CardRoute?] = [nil] + cardPath.map { $0 }
                    return (openProjectID.isEmpty ? [] : levels) + zip(cardPath, under).map { Screen.page($0, under: $1) }
                },
                set: { screens in
                    cardPath = screens.compactMap { if case .page(let page, under: _) = $0 { page } else { nil } }
                    levels = screens.filter { if case .page = $0 { false } else { true } }
                })
    }

    private func codeScreen(_ screen: Screen?, _ code: CodeScreenState) -> CodeScreen {
        CodeScreen(screen: screen, state: code, pagerNamespace: pagerNamespace, levels: $levels,
                   onOpen: open(_:), cardPath: $cardPath)
    }

    private func openShared(_ link: URL) {
        guard let address = AddressParser.sharedAddress(in: link) else { return }
        guard let url = AddressParser.url(from: address) else { return refusedAddress = address }
        open(url)
    }

    private func open(projectID: String) {
        guard projectID != openProjectID || code == nil else { return }
        openProjectID = projectID
        cardPath = []
        code?.model.close()
        code = projectID.isEmpty ? nil : CodeScreenState(projectID: projectID)
    }

    /// `nil`: it couldn't be found, and an alert says so.
    @discardableResult
    private func add(_ link: RepoLink) async -> ProjectInfo? {
        isAdding = true
        defer { isAdding = false }
        do {
            return try await ProjectStore.shared.add(link)
        } catch {
            addError = error.localizedDescription
            return nil
        }
    }

    /// A repository's link opens it, a file's its project at that file, a commit's or an issue's its page,
    /// adding the project if it's new. Anything else is refused.
    private func open(_ url: URL) {
        Task {
            if let page = Reference.page(url) { return await open(page.reference, in: page.repository) }
            if let project = ProjectSymbolIndex.project(containing: url, in: await ProjectStore.shared.projects()) {
                open(projectID: project.id)
                code?.fileToShow = url
            } else if let repository = RepoLink(url) ?? RepoLink(rawFile: url) {
                guard let project = await add(repository) else { return }
                open(projectID: project.id)
                if RepoLink(url) == nil { code?.fileToShow = url }
            } else {
                return refusedAddress = url.absoluteString
            }
            cardPath = []
            levels = RepoLink(url) == nil ? [.feed, .code] : [.feed]  // a file shows in Code
        }
    }
}

extension BrowserView {
    /// On top of the stack, if its project is on screen. A local folder's `origin` counts too.
    private func open(_ reference: Reference, in repository: RepoLink) async {
        let projects = await ProjectStore.shared.projects().filter { $0.forgeLink?.isSameRepository(as: repository) == true }
        var project = projects.first { $0.id == openProjectID } ?? projects.first
        if project == nil { project = await add(repository) }
        guard let project else { return }
        let isOnScreen = project.id == openProjectID && !levels.isEmpty
        open(projectID: project.id)
        if !isOnScreen { levels = [.feed] }
        code?.referenceToShow = reference
    }
}

/// Keeps the open project up to date: opened or come back to, a local folder is read again and the
/// branches listed.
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
        Task {
            let branches = ProjectBranches.of(projectID)
            // Just cloned, a Codeberg project learns its branch.
            if let project = await ProjectStore.shared.project(id: projectID) { branches.current = project.ref }
            await branches.load()
        }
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
        await branches.updateAutomatically()
    }
}
