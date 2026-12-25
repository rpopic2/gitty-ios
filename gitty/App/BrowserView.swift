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
    @State private var addFailure: AddFailure?
    @Environment(\.openURL) private var openURL
    @State private var isCodeShown = true
    @State private var code: CodeScreenState?
    @Namespace private var pagerNamespace
    @State private var isShowingSettings = false
    @State private var review = ReviewDraft()
    @State private var highlights = HighlightState()
    /// Diffs asked for anywhere: the Code level shows them.
    @State private var diffRequests = DiffRequests()
    @AppStorage(CodeTextStyle.fontKey) private var codeFont: CodeFont = .courier
    @AppStorage(CodeTextStyle.sizeKey) private var codeFontSize = Double(CodeTextStyle.defaultSize)
    @AppStorage(CodeTextStyle.themeKey) private var syntaxTheme: SyntaxTheme = .default

    @State private var cardPath: [CardRoute] = []

    private var codeTextStyle: CodeTextStyle {
        CodeTextStyle(font: codeFont, size: CGFloat(codeFontSize), theme: syntaxTheme)
    }

    // In parts: too much for the compiler to type-check as one chain.
    var body: some View {
        screen
            .modifier(FollowsProject(projectID: openProjectID))
            .environment(\.codeTextStyle, codeTextStyle)
            .sheet(isPresented: $isShowingSettings) { SettingsView() }
            .modifier(AddFailureAlert(failure: $addFailure) { link in Task { await add(link) } })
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

    private var screen: some View {
        NavigationStack(path: screens) {
            SideBarView(
                selectedID: openProjectID,
                onShowCode: openProjectID.isEmpty ? nil : { isCodeShown = true },
                onSelect: {
                    open(projectID: $0)
                    isCodeShown = true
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
        // Like Mail's compose window: swiping it down sets the review aside, docked above the bar.
        .sheet(isPresented: $review.isComposing) { ReviewComposer(draft: review) }
        .background {
            if let code { codeScreen(nil, code).id(ObjectIdentifier(code)) }
        }
        .environment(review)
        .environment(highlights)
        .environment(diffRequests)
    }

    /// The Code level, then the stack's pages.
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
            addFailure = AddFailure(link: link, message: error.localizedDescription,
                                    mayBePrivate: error as? ProjectError == .notFound && link.forge == .github,
                                    isSignedIn: await GitHubAuth.shared.isSignedIn)
            return nil
        }
    }

    /// A repository's link opens it, a file's its project at that file, adding the project if it's new.
    /// Anything else is refused.
    private func open(_ url: URL) {
        Task {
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
            isCodeShown = true
        }
    }
}

private struct AddFailure {
    let link: RepoLink
    let message: String
    /// GitHub says a private repository isn't there.
    let mayBePrivate: Bool
    let isSignedIn: Bool
}

/// Signed in from it, the project is looked for again.
private struct AddFailureAlert: ViewModifier {
    @Binding var failure: AddFailure?
    let retry: (RepoLink) -> Void
    @State private var signingInFor: RepoLink?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .alert("Couldn’t Add Project", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                   presenting: failure) { failure in
                if failure.mayBePrivate {
                    if failure.isSignedIn {
                        Button("Choose Repositories") { openURL(GitHubAppConfig.installURL) }
                    } else {
                        Button("Sign In to GitHub") { signingInFor = failure.link }
                    }
                }
                Button("OK", role: .cancel) {}
            } message: { failure in
                if !failure.mayBePrivate {
                    Text(failure.message)
                } else if failure.isSignedIn {
                    Text("\(failure.message) If it’s private, check that gitty’s GitHub app can read it.")
                } else {
                    Text("\(failure.message) If it’s private, sign in to GitHub.")
                }
            }
            .sheet(item: $signingInFor) { link in
                GitHubSignInView {
                    signingInFor = nil
                    retry(link)
                }
            }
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
