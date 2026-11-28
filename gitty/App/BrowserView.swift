import SwiftUI
import UIKit

/// The root: the file at the URL the reader entered, or the start page before any, with the
/// sidebar (projects, Settings) to the right. The last opened URL and the open project are
/// remembered across launches. Links shared from Safari arrive as `gitty://open?url=…` (see the
/// gittyShare extension). Only projects' files open: a GitHub link opens its repository as a
/// project (added if it's new); any other address is refused, with Open in Browser.
struct BrowserView: View {
    @AppStorage("currentURL") private var currentURLString = ""
    /// The project chosen in the sidebar, shown in Project mode; "" for none yet.
    @AppStorage("openProjectID") private var openProjectID = ""
    /// The album chosen in the sidebar, whose symbols the levels show ("" for none).
    @AppStorage("openAlbumID") private var openAlbumIDString = ""
    @SceneStorage("viewMode") private var mode: ViewMode = .code
    /// The file just opened (from Project, the bar or a link), which starts at its own entry in
    /// the Code level. The file shown at launch comes back where it was left instead.
    @State private var openedURL: URL?
    /// When the open file isn't in the project chosen in the sidebar: that project's file to open
    /// on moving from Project to Files or Code, which list the open file's project.
    @State private var projectStartURL: URL?
    @State private var isEditingAddress = false
    /// A shared or pasted address that isn't a URL we can open: shown in the editor with the reason.
    @State private var rejectedAddress: String?
    /// An address that's neither one of your projects' files nor on GitHub: refused, with Open
    /// in Browser.
    @State private var refusedURL: URL?
    @Environment(\.openURL) private var openURL
    @State private var sideBar = SideBarState()
    @State private var isShowingSettings = false
    /// The review that Comment adds to, kept until it's shared or deleted.
    @State private var review = ReviewDraft()
    /// The identifier highlighted on pages, kept across files until it's removed.
    @State private var highlights = HighlightState()
    /// Naming a new album, from any menu.
    @State private var albumNaming = AlbumNaming()
    /// The code font and size, chosen in the sidebar.
    @AppStorage(CodeTextStyle.fontKey) private var codeFont: CodeFont = .courier
    @AppStorage(CodeTextStyle.sizeKey) private var codeFontSize = Double(CodeTextStyle.defaultSize)
    @AppStorage(CodeTextStyle.themeKey) private var syntaxTheme: SyntaxTheme = .default

    /// The cards and search results stacked over the open file's Code level.
    @State private var cardPath: [CardRoute] = []

    private var currentURL: URL? {
        currentURLString.isEmpty ? nil : URL(string: currentURLString)
    }

    private var openAlbumID: UUID? {
        UUID(uuidString: openAlbumIDString)
    }

    // In parts: as one chain of modifiers it was too much for the compiler to type-check.
    var body: some View {
        albumEvents(on: screen)
            .environment(\.codeTextStyle, CodeTextStyle(font: codeFont, size: CGFloat(codeFontSize), theme: syntaxTheme))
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
            .onChange(of: currentURLString) { cardPath = [] }
            // Swiping from the right edge pages cards (and scrolls results), so it doesn't open the
            // sidebar while anything is stacked.
            .onChange(of: cardPath.isEmpty) { sideBar.isEdgeSwipeEnabled = cardPath.isEmpty }
            .task(id: [openProjectID, currentURLString]) {
                let current = currentURL
                projectStartURL = nil  // until it's known: the open file stays
                projectStartURL = await ProjectStartFile.find(projectID: openProjectID, current: current)
            }
            .onChange(of: isEditingAddress) { _, isEditing in
                if !isEditing { rejectedAddress = nil }
            }
            .alert("gitty Opens GitHub Repositories", isPresented: Binding(get: { refusedURL != nil },
                                                                         set: { if !$0 { refusedURL = nil } }),
                   presenting: refusedURL) { url in
                Button("Open in Browser") { openURL(url) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This link isn’t a GitHub repository or one of its files. Folders on this device are added from the sidebar.")
            }
    }

    /// The screen in the sidebar's container, with what its views share.
    private var screen: some View {
        SideBarContainer(state: sideBar) {
            NavigationStack(path: $cardPath) {
                if let url = currentURL {
                    CodeScreen(url: url, mode: modeBinding, projectID: openProjectID,
                               opensAtFile: url == openedURL, albumID: openAlbumID, cardPath: $cardPath,
                               isEditingAddress: $isEditingAddress, rejectedAddress: rejectedAddress,
                               onOpen: open, onPasteAndGo: pasteAndGo, onOpenAlbum: { showAlbum($0) },
                               onShowProject: showWholeProject,
                               onCloseFile: closeFile)
                        .id(url)  // a new URL gets a fresh screen and model
                } else {
                    StartScreen(projectID: openProjectID, isEditingAddress: $isEditingAddress,
                                rejectedAddress: rejectedAddress, onOpen: open, onPasteAndGo: pasteAndGo,
                                onOpenAlbum: { showAlbum($0) }, onShowProject: showWholeProject)
                }
            }
            // Like Mail's compose window: swiping it down sets the review aside, docked above the bar.
            .sheet(isPresented: $review.isComposingOnScreen) { ReviewComposer(draft: review) }
        } sideBar: {
            SideBarView(
                selectedID: openProjectID,
                onSelect: showProject,
                onDelete: { id in if id == openProjectID { openProjectID = "" } },
                onSettings: {
                    sideBar.close()
                    isShowingSettings = true
                }
            )
        }
        .environment(sideBar)
        .environment(review)
        .environment(highlights)
        .environment(albumNaming)
    }

    /// Albums made or deleted elsewhere: the one to show, or the open one gone.
    private func albumEvents<Content: View>(on content: Content) -> some View {
        content
            .modifier(AlbumNamingAlert(naming: albumNaming, onCreated: { showAlbum($0.id) }))
            // New Album that shows it (the albums page's +, swiping past the last album).
            .onChange(of: albumNaming.albumToShow?.id) { _, id in
                guard let id, let album = albumNaming.albumToShow else { return }
                showMadeAlbum(id, album)
            }
            // Make Album, in a diff's list of files: its album at the Code level.
            .onChange(of: albumNaming.madeDiffAlbum?.id) { _, id in
                guard let id else { return }
                showAlbum(id)
                albumNaming.didShowDiffAlbum()
            }
            // The open album was deleted (from the Project tab, or with its project).
            .onChange(of: AlbumStore.shared.albums) { closeOpenAlbumIfGone() }
            // The open project moved to another branch or tag: the open file too, at its address
            // there (a GitHub project's has the branch in it; a local folder's doesn't change, and
            // its Code level reads the new files itself).
            .onChange(of: CloneChanges.shared.switches[openProjectID]) { _, change in
                followSwitch(change)
            }
    }

    private func followSwitch(_ change: CloneChanges.RefSwitch?) {
        guard let change, change.oldPrefix != change.newPrefix,
              currentURLString.hasPrefix(change.oldPrefix),
              URL(string: change.newPrefix + currentURLString.dropFirst(change.oldPrefix.count)) != nil
        else { return }
        let moved = change.newPrefix + currentURLString.dropFirst(change.oldPrefix.count)
        if openedURL?.absoluteString == currentURLString { openedURL = URL(string: moved) }
        currentURLString = moved  // a fresh screen, at the new branch
    }

    /// A new album: empty, Project, to add to it from (one with something in it shows its code).
    private func showMadeAlbum(_ id: UUID, _ album: Album) {
        let isEmpty = album.items.isEmpty && album.diff == nil
        let level: ViewMode = isEmpty ? .project : .code
        showAlbum(id, at: level)
        albumNaming.didShowAlbum()
    }

    private func closeOpenAlbumIfGone() {
        guard !openAlbumIDString.isEmpty, AlbumStore.shared.album(id: openAlbumID) == nil else { return }
        openAlbumIDString = ""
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
        }
    }

    /// The level shown. Leaving Project for a symbol level switches to the chosen project's
    /// file first, if the open file is in another project (see `projectStartURL`).
    private var modeBinding: Binding<ViewMode> {
        Binding(get: { mode }, set: { level in
            if mode == .project, level.showsSymbols, let url = projectStartURL {
                openFile(url, at: level)
            } else {
                mode = level
            }
        })
    }

    /// Opening a file shows its code, from its own entry.
    private func open(_ url: URL) {
        openFile(url, at: .code)
    }

    /// Only a project's file opens. A GitHub file of no project of yours: its repository is
    /// added, and the file opens once its files are listed (if it's on the project's branch).
    /// Anything else is refused.
    private func openFile(_ url: URL, at level: ViewMode) {
        isEditingAddress = false
        if let repository = RepoLink(url) {
            openProject(repository)
            return
        }
        Task {
            if ProjectSymbolIndex.project(containing: url, in: await ProjectStore.shared.projects()) != nil {
                show(url, at: level)
            } else if let repository = RepoLink(rawFile: url) {
                let project = await ProjectStore.shared.add(repository)
                ProjectListVersion.shared.bump()
                showProject(project.id)
                if let listed = try? await ProjectStore.shared.tree(for: project.id).0,
                   ProjectSymbolIndex.project(containing: url, in: [listed]) != nil {
                    show(url, at: level)
                }
            } else {
                refusedURL = url
            }
        }
    }

    /// Forgets a file that couldn't be read (so its project doesn't open at it again) and its
    /// saved copy (never a clone's file), and opens the project's file it opens at now, at the
    /// Code level; with none, its files.
    private func closeFile() {
        guard let url = currentURL else { return }
        Task {
            await OpenHistory.shared.remove(url)
            await DocumentStore.shared.delete(url)
            let start = await ProjectStartFile.find(projectID: openProjectID, current: nil)
            guard currentURL == url else { return }  // something else opened meanwhile
            if let start, start != url {
                show(start, at: .code)
            } else {
                currentURLString = ""
            }
        }
    }

    private func show(_ url: URL, at level: ViewMode) {
        Task { await OpenHistory.shared.recordOpen(url) }  // for the file a project opens at
        leaveAlbumIfOutside(url)
        openedURL = url
        projectStartURL = nil
        mode = level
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
        openAlbumIDString = ""
        showCode(of: id)
    }
}

extension BrowserView {
    /// Shows an album: its project becomes the open one, and the Code level shows what's
    /// in it (from one of the project's files, if the open file is in another project).
    /// - Parameter level: where to go: an album just made empty goes to Project, where its
    ///   project's files are to add.
    private func showAlbum(_ id: UUID, at level: ViewMode = .code) {
        guard let album = AlbumStore.shared.album(id: id) else { return }
        openAlbumIDString = id.uuidString
        showCode(of: album.projectID, at: level)
    }

    /// The Project tab's project row: out of the album, the whole project at the Code level.
    private func showWholeProject() {
        showProject(openProjectID)
    }

    private func showCode(of projectID: String, at level: ViewMode = .code) {
        openProjectID = projectID
        isEditingAddress = false
        sideBar.close()
        let current = currentURL
        Task {
            let start = await ProjectStartFile.find(projectID: projectID, current: current)
            // Another project chosen, or a file opened, meanwhile: that wins.
            guard openProjectID == projectID, currentURL == current else { return }
            if let start {
                openFile(start, at: level)
            } else if current != nil {
                mode = level
            } else {
                mode = .project  // nothing of the project to open yet
            }
        }
    }

    /// Opening a file of another project leaves the album.
    private func leaveAlbumIfOutside(_ url: URL) {
        guard let album = AlbumStore.shared.album(id: openAlbumID) else { return }
        Task {
            let projects = await ProjectStore.shared.projects()
            if ProjectSymbolIndex.project(containing: url, in: projects)?.id != album.projectID,
               openAlbumID == album.id {
                openAlbumIDString = ""
            }
        }
    }
}

/// Before any file is open: the Project list with the address bar selected and the keyboard
/// up, like a new Safari tab.
private struct StartScreen: View {
    let projectID: String
    @Binding var isEditingAddress: Bool
    let rejectedAddress: String?
    let onOpen: @MainActor (URL) -> Void
    let onPasteAndGo: @MainActor () -> Void
    let onOpenAlbum: @MainActor (UUID) -> Void
    let onShowProject: @MainActor () -> Void
    /// The project chosen in the sidebar, for the bar (`nil`: none yet).
    @State private var project: ProjectInfo?

    init(projectID: String, isEditingAddress: Binding<Bool>, rejectedAddress: String?,
         onOpen: @escaping @MainActor (URL) -> Void, onPasteAndGo: @escaping @MainActor () -> Void,
         onOpenAlbum: @escaping @MainActor (UUID) -> Void, onShowProject: @escaping @MainActor () -> Void) {
        self.projectID = projectID
        _isEditingAddress = isEditingAddress
        self.rejectedAddress = rejectedAddress
        self.onOpen = onOpen
        self.onPasteAndGo = onPasteAndGo
        self.onOpenAlbum = onOpenAlbum
        self.onShowProject = onShowProject
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ProjectView(projectID: projectID, onOpenAlbum: onOpenAlbum, onShowProject: onShowProject, onOpen: onOpen)
            if isEditingAddress {
                // Empty ("Enter URL"), not the project's own link: there's nothing to change in
                // it, only another to open (Copy in the bar's menu still has it).
                AddressEditor(initialText: rejectedAddress ?? "",
                              showsInitialError: rejectedAddress != nil,
                              onOpen: onOpen, onCancel: { isEditingAddress = false })
                    .id(rejectedAddress)  // a new rejected share restarts the editor with it
            } else {
                BottomBarStack(
                    title: project?.title ?? "",  // empty: "Enter URL"
                    isCollapsed: false,
                    progressFraction: 0,
                    isProgressVisible: false,
                    onExpand: {},
                    onEdit: { isEditingAddress = true },
                    copyText: project == nil ? nil : projectAddress,
                    onPasteAndGo: onPasteAndGo
                )
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { isEditingAddress = projectID.isEmpty }  // a project to browse keeps the keyboard down
        .task(id: projectID) {
            project = projectID.isEmpty ? nil : await ProjectStore.shared.project(id: projectID)
        }
    }

    /// The project's address on github.com, or nothing.
    private var projectAddress: String {
        project?.webURL?.absoluteString ?? ""
    }
}
