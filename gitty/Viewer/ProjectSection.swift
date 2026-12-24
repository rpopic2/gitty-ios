import SwiftUI
import UIKit

/// The open project, at the top of the sidebar: its row (where it's from, the space it takes;
/// tap it for the projects' sheet), the filter (`Scripts`, `*.cs *.md`, see `FileFilter`) that narrows the project's files
/// at the Code level, Git (the branch or tag, Clone, Pull, History), its recent branches' diffs
/// and its review. Pull the sidebar down to list the branches again.
///
/// The first section of the sidebar's list. Its sheets and alerts hang on its first row (always
/// there), not on the section: modifiers on a section can go to each of its rows.
struct ProjectSection: View {
    let projectID: String
    /// Its row on top (as listed, until it's read here): tap it for the projects' sheet.
    let project: ProjectInfo?
    let onChooseProject: @MainActor () -> Void
    /// Whether the sidebar shows: closing it ends editing the filter, opening it measures the
    /// space taken again (files may have downloaded meanwhile).
    @Environment(SideBarState.self) private var sideBar: SideBarState?
    /// Show Diff in History or Compare: the diff's page shows, so these close.
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    /// The project's review, in progress and last shared.
    @Environment(ReviewDraft.self) private var review: ReviewDraft?
    @State private var shownSharedReview: SharedReview?

    @State private var state: LoadState = .loading
    /// The project's clone, if it's cloned.
    @State private var clone: CloneRecord?
    /// A Git download going on (Clone, Pull, a branch), in the Pull row with Cancel.
    /// Kept for the whole app: it goes on while another project shows.
    private var download: GitDownloads.Download? { GitDownloads.shared.download(for: projectID) }
    /// A download tapped, before it starts (its size is asked for first on a mobile network):
    /// its row shows it right away.
    @State private var preparing: String?

    private var isBusy: Bool { download != nil || preparing != nil }
    /// Asks before a big download on a mobile network.
    @State private var downloads = DownloadGuard()
    @State private var cloneError: (any Error)?
    /// What the error alert is about (cloning, or a local folder's checkout or refresh).
    @State private var errorTitle = String(localized: "Couldn’t Clone")
    /// The whole repository's files' size, roughly what Clone downloads (compressed, less).
    @State private var repositoryBytes: Int64 = 0
    /// Branches and tags, for the branch row.
    @State private var refs: ProjectRefs?
    /// Diffs' rows: the branches with the latest commits, without the one checked out.
    @State private var recentBranches: [String] = []
    /// Branches and tags with something new, not opened yet: a blue dot.
    @State private var newBranches: Set<String> = []
    /// When the downloaded branches' latest commits were made.
    @State private var branchDates: [String: Date] = [:]
    /// The branch being downloaded by itself (`updateAutomatically`).
    @State private var downloadingBranch: String?
    @State private var autoTask: Task<Void, Never>?
    @State private var lastAutoRefresh: Date?
    @State private var isSwitchingRef = false
    /// A cloned project's branches and tags the clone has downloaded (the others need a pull).
    @State private var fetchedRefs: Set<String> = []
    /// The branch picker is up.
    @State private var isPickingRef = false
    /// A branch or tag held in the picker, compared with the checkout once the picker's gone.
    @State private var pendingComparison: Comparing?
    /// Show All Branches: the picker, to choose what to compare the checkout with.
    @State private var isPickingComparison = false

    private struct Comparing: Identifiable {
        let head: GitSide
        var id: GitSide { head }
    }
    /// A branch or tag chosen that the clone hasn't downloaded: asks to pull it.
    @State private var refToPull: GitRef?

    @State private var isSignedIn = false
    @State private var isSigningIn = false
    /// The filter as typed, saved as it changes; `filter` (the icon's colour) when editing ends.
    @State private var filterText = ""
    @State private var filter = FileFilter.none
    @FocusState private var isEditingFilter: Bool
    @State private var hasLoadedFilter = false
    @Environment(\.openURL) private var openURL

    private enum LoadState {
        case loading
        case loaded(ProjectInfo, ProjectTree)
        case failed(any Error)
    }

    var body: some View {
        Section {
            ProjectHeaderRow(project: loadedProject ?? project, action: onChooseProject)
            presentations(on: firstRow)
            if case .loaded(let project, _) = state {
                rows(project: project)
            }
        }
        .environment(\.defaultMinListRowHeight, 53)  // a fifth taller than a list's usual rows
        if case .loaded(let project, _) = state {
            if hasGit(project) {
                Section("Diffs") {
                    diffRows(project: project)
                }
                .environment(\.defaultMinListRowHeight, 44)
            }
            Section("Review") {
                reviewRows(project: project)
            }
            .environment(\.defaultMinListRowHeight, 34)  // one line each, as the project list's
        }
    }

    private var loadedProject: ProjectInfo? {
        if case .loaded(let project, _) = state { return project }
        return nil
    }

    /// What the section does besides its rows, on its first row (see the type's comment).
    private func presentations<Content: View>(on content: Content) -> some View {
        content
            .task {
                sideBar?.refreshProject = { await refresh() }
                if case .loading = state {  // once, not on each appearance
                    await load(refresh: false)
                    updateAutomatically(refreshing: true)
                }
            }
            // Not the scene's phase: the sidebar, in a view controller of its own, doesn't get it.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                updateAutomatically(refreshing: true)
            }
            .sheet(isPresented: $isSigningIn) {
                GitHubSignInView {
                    isSigningIn = false
                    Task { await load(refresh: true) }
                }
            }
            // History or Compare: its page shows on the Code level, so the sidebar closes.
            .onChange(of: diffRequests?.requestCount) {
                sideBar?.close()
            }
            // Pulled elsewhere (a History page's pull to refresh): the branch row follows.
            .onChange(of: CloneChanges.shared.pulls[projectID]) {
                Task { await loadRefs() }
            }
            // A diff's Download brought branches in.
            .onChange(of: CloneChanges.shared.fetches[projectID]) {
                Task { await loadRefs() }
            }
            .sheet(item: $shownSharedReview) { shared in
                SharedReviewView(review: shared)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .alert(errorTitle, isPresented: cloneErrorIsPresented, presenting: cloneError) { _ in
                if cloneNeedsSignIn {
                    Button("Sign In to GitHub") { isSigningIn = true }
                }
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.localizedDescription)
            }
            .confirmationDialog(
                refToPull.map { String(localized: "“\($0.name)”’s latest commit isn’t downloaded") } ?? "",
                isPresented: Binding(get: { refToPull != nil }, set: { if !$0 { refToPull = nil } }),
                titleVisibility: .visible, presenting: refToPull
            ) { ref in
                Button("Pull \(ref.name)") { pullRef(ref) }
            } message: { ref in
                Text("Pull downloads it into the clone and shows the branch’s files. Until then the project stays on \(clone?.ref.name ?? "its branch").")
            }
            .downloadConfirmation(downloads)
            // A download ended, perhaps started by this project's view before it was left: show
            // what it did (the clone, the branch, the space taken).
            .onChange(of: GitDownloads.shared.finished[projectID]) {
                Task {
                    await load(refresh: false)
                    await loadRefs()
                }
            }
            // Delete Clone, swiping the project in the sidebar: Clone again, GitHub's branches.
            .onChange(of: CloneChanges.shared.deletedClones[projectID]) {
                Task {
                    clone = nil
                    await loadRefs()
                }
            }
            // Closed while typing: it stays alive off screen, so the field wouldn't end editing
            // by itself.
            .onChange(of: sideBar?.isOpen) { _, isOpen in
                if isOpen != true {
                    isEditingFilter = false
                    applyFilter()
                }
            }
    }

    /// Pull down on the sidebar: the remote's branches listed again (nothing of the branch checked
    /// out changes: that's Pull); a folder without Git is read again; a Web project's files and
    /// branches come from GitHub again.
    private func refresh() async {
        if let clone, CloneIndex.shared.isRepository(clone) {
            if let error = await refreshRefs() {
                errorTitle = String(localized: "Couldn’t Refresh")
                cloneError = error
            }
        } else if clone != nil {
            await refreshLocalFolder()
        } else {
            await load(refresh: true)
        }
    }

    // MARK: Content

    /// The filter; while loading, a spinner; failing, why.
    @ViewBuilder
    private var firstRow: some View {
        switch state {
        case .loading:
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        case .failed(let error):
            VStack(alignment: .leading, spacing: 8) {
                Label("Couldn’t Load Project", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Text(failureMessage(for: error))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    failureActions(for: error)
                }
                .buttonStyle(.borderless)  // each button, not the whole row
            }
            .padding(.vertical, 4)
        case .loaded:
            filterRow
        }
    }

    /// Git's rows (the filter is the first row).
    @ViewBuilder
    private func rows(project: ProjectInfo) -> some View {
        // The same rows for every project, each where it applies: Git's with a repository (a
        // clone, your folder, or a Web project that can be cloned), Refresh alone without.
        if hasGit(project) { branchRow(project: project) }
        pullRow(project: project)
        webRefreshRow
        if hasGit(project) { historyRow }
    }

    /// A Web project's: its files and branches listed again (a clone has Pull; pull the sidebar
    /// down for its branches).
    @ViewBuilder
    private var webRefreshRow: some View {
        if clone == nil {
            Button { Task { await refresh() } } label: {
                gitLabel("Refresh", systemImage: "arrow.clockwise", detail: nil)
            }
            .disabled(isBusy)
            .accessibilityHint("Lists the project’s files again")
        }
    }

    /// Git's rows apply: a repository on this device, or a Web project (Clone makes it one). A
    /// repository that's only read from a clone (Codeberg's) has just Clone until it's cloned.
    private func hasGit(_ project: ProjectInfo) -> Bool {
        clone.map { CloneIndex.shared.isRepository($0) } ?? (project.webLink != nil)
    }

    /// Tap to edit; saved as you type, and the Code level follows it when it shows.
    private var filterRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(filter.isEmpty ? Color.secondary : Color.accentColor)
                .accessibilityHidden(true)
            TextField("Filter files", text: $filterText)
                .font(.body.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($isEditingFilter)
                .onSubmit { applyFilter() }
                .accessibilityLabel("Filter")
                .accessibilityHint("Space-separated patterns such as *.cs. Start one with ! to leave files out.")
            if !filterText.isEmpty {
                Button("Clear Filter", systemImage: "xmark.circle.fill") {
                    filterText = ""
                    applyFilter()
                }
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .buttonStyle(.borderless)  // only the button, not the whole row
            }
        }
        .onChange(of: isEditingFilter) { _, isEditing in
            if !isEditing { applyFilter() }
        }
        // Saved as you type: the Code level reads it when it shows (it's indexed again then, not
        // on each key), however you get there, even with the field still editing.
        .onChange(of: filterText) {
            if hasLoadedFilter { ProjectFilterStore.standard.save(filterText, for: projectID) }
        }
    }

    /// Saves the filter (the Code level follows it).
    private func applyFilter() {
        ProjectFilterStore.standard.save(filterText, for: projectID)
        let new = FileFilter(filterText.trimmingCharacters(in: .whitespaces))
        guard new != filter else { return }
        filter = new
        CloneChanges.shared.didChangeFilter(projectID)  // the Code level indexes again
    }

    // MARK: Review

    /// The project's review: the one in progress (tap to write, swipe to delete) and the last
    /// one shared (tap to read, copy or share again). Closing the composer with its X keeps it
    /// here. Always shown: with neither, how to start one.
    @ViewBuilder
    private func reviewRows(project: ProjectInfo) -> some View {
        if let review {
            let state = review.review(for: project.id)
            Group {
                if !state.hasDraft, state.shared == nil {
                    reviewRow(title: String(localized: "No Review Yet"), systemImage: "text.bubble", detail: nil)
                } else {
                    if state.hasDraft {
                        Button { review.open(projectID: project.id) } label: {
                            reviewRow(title: String(localized: "In Progress"), systemImage: "text.bubble",
                                      detail: Self.comments(state.commentCount))
                        }
                        .swipeActions {
                            Button(role: .destructive) { review.delete(projectID: project.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    if let shared = state.shared {
                        Button { shownSharedReview = shared } label: {
                            reviewRow(title: String(localized: "Last Shared"), systemImage: "checkmark.bubble",
                                      detail: Self.comments(shared.commentCount)
                                          + " · " + shared.date.formatted(.relative(presentation: .named)))
                        }
                        .swipeActions {
                            Button(role: .destructive) { review.deleteShared(projectID: project.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private static func comments(_ count: Int) -> String {
        count == 1 ? String(localized: "1 comment") : String(localized: "\(count) comments")
    }

    /// One line, as a project's in the list: the title, then the detail, smaller.
    private func reviewRow(title: String, systemImage: String, detail: String?) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
        }
    }

    // MARK: Failure

    /// A repository GitHub can't find may be private: say how to get in.
    private func failureMessage(for error: any Error) -> String {
        let message = error.localizedDescription
        guard error as? ProjectError == .notFound else { return message }
        return message + (isSignedIn
            ? " If it’s private, check that gitty’s GitHub app can read it."
            : " If it’s a private repository, sign in to GitHub.")
    }

    @ViewBuilder
    private func failureActions(for error: any Error) -> some View {
        if error as? ProjectError == .notFound {
            if isSignedIn {
                Button("Choose Repositories") { openURL(GitHubAppConfig.installURL) }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Sign In to GitHub") { isSigningIn = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        Button("Try Again") { Task { await load(refresh: true) } }
    }

    // MARK: Loading

    private func load(refresh: Bool) async {
        do {
            let (project, tree) = try await ProjectStore.shared.tree(for: projectID, refresh: refresh)
            clone = await CloneStore.shared.record(forProject: projectID)
            repositoryBytes = Self.bytes(of: tree)
            if refs == nil || refresh { Task { await loadRefs(refresh: refresh) } }
            if !hasLoadedFilter {  // the saved filter, once
                filterText = ProjectFilterStore.standard.text(for: projectID)
                filter = FileFilter(filterText)
                hasLoadedFilter = true
            }
            state = .loaded(project, tree)
        } catch {
            if case .loaded = state, refresh { return }  // keep the list; the pull just ends
            isSignedIn = await GitHubAuth.shared.isSignedIn
            state = .failed(error)
        }
    }

    // MARK: Git

    /// Clone before it's cloned, then Pull (saying when the remote has new commits), for a
    /// clone and your Git folder alike; swipe a clone's for Delete Clone (your folder is yours).
    /// A folder without Git: Refresh. While Git downloads, how far it's got (`progressRow`).
    @ViewBuilder
    private func pullRow(project: ProjectInfo) -> some View {
        if isBusy {
            progressRow
        } else if let clone, CloneIndex.shared.isRepository(clone) {
            Button { pullTapped() } label: {
                gitLabel("Pull", systemImage: "arrow.triangle.2.circlepath", 
                         detail: clone.hasNewCommits ? String(localized: "New commits") : nil)
            }
            .accessibilityHint("Downloads the branch’s latest commits and moves it forward to them")
        } else if clone != nil {
            refreshRow
        } else {
            Button { cloneTapped(project) } label: {
                gitLabel("Clone", systemImage: "arrow.down.circle",
                         detail: repositoryBytes > 0
                            ? String(localized: "up to \(repositoryBytes.formatted(.byteCount(style: .file)))")
                            : nil)
            }
            .accessibilityHint("Downloads the whole project with Git, its latest commit only, for offline reading and history.")
        }
    }

    /// Pull's or Clone's row while it goes on: what's come down so far, and Cancel once
    /// it has started.
    private var progressRow: some View {
        HStack(spacing: 10) {
            ProgressView()
                .frame(width: 24)  // where the row's symbol was
            Text(download?.title ?? preparing ?? "")
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if let download {
                Text(DownloadGuard.progressText(download.progress, estimate: download.estimate))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Cancel", systemImage: "xmark.circle.fill") { GitDownloads.shared.cancel(projectID: projectID) }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.borderless)  // only the button, not the whole row
            }
        }
    }

    /// A folder without Git: Refresh, read again, the edits made to it since too.
    private var refreshRow: some View {
        Button { Task { await refreshLocalFolder() } } label: {
            gitLabel("Refresh", systemImage: "arrow.clockwise", detail: nil)
        }
        .accessibilityHint("Reads the folder again, with the changes made to it")
    }

    /// Reads a local folder again: the Code level shows its files as they are now.
    private func refreshLocalFolder() async {
        do {
            if try await CloneStore.shared.refreshLocal(projectID: projectID) {
                CloneChanges.shared.didPull(projectID)
            }
            clone = await CloneStore.shared.record(forProject: projectID)
            await load(refresh: true)
            await loadRefs()
        } catch {
            errorTitle = String(localized: "Couldn’t Read the Folder")
            cloneError = error
        }
    }

    /// The branch's commits (cloning, if it isn't).
    private var historyRow: some View {
        Button {
            diffRequests?.showHistory(.branch(projectID: projectID))
        } label: {
            gitLabel("History", systemImage: "clock.arrow.circlepath", detail: nil)
                .newDot(UnseenCommits.shared.hasAny(in: projectID))
        }
        .disabled(isBusy)
        .accessibilityHint("Shows the branch’s commits")
    }

    /// A Git row: its symbol, its name, and a detail at the end.
    private func gitLabel(_ title: LocalizedStringKey, systemImage: String, detail: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    /// Starts a download with `action`, asking first on a mobile network when it's big. Its row
    /// shows it from the tap, while its size is asked for.
    private func prepareDownload(_ title: String,
                                 estimate: @escaping @MainActor () async -> Int64?,
                                 action: @escaping @MainActor (_ estimate: Int64?) -> Void) async {
        guard !isBusy else { return }
        autoTask?.cancel()  // Git does one thing at a time: what was asked for goes first
        preparing = title
        await downloads.run(estimate: estimate, action: action)
        preparing = nil
    }

    /// Runs a Git download, shown in its row with Cancel (`GitDownloads`: it goes on while
    /// another project shows). Cancelling isn't an error.
    private func startDownload(_ title: String, estimate: Int64? = nil,
                               _ work: @escaping @MainActor (_ progress: @escaping @Sendable (FetchProgress) -> Void) async throws -> Void) {
        GitDownloads.shared.start(projectID: projectID, title: title, estimate: estimate, work: work) { error in
            isSignedIn = await GitHubAuth.shared.isSignedIn
            errorTitle = String(localized: "Couldn’t Clone")
            cloneError = error
        }
    }

    /// Clone, asking first on a mobile network when it's big.
    private func cloneTapped(_ project: ProjectInfo) {
        let bytes = repositoryBytes
        Task {
            await downloads.run(estimate: { bytes > 0 ? bytes : nil }, isCheap: true) { estimate in
                startClone(project, estimate: estimate)
            }
        }
    }

    /// Clones the project (the latest commit). Its files then come from the clone, and the ones
    /// downloaded one by one are deleted.
    private func startClone(_ project: ProjectInfo, estimate: Int64?) {
        startDownload(String(localized: "Cloning…"), estimate: estimate) { progress in
            try await CloneStore.shared.clone(project, progress: progress)
            clone = await CloneStore.shared.record(forProject: projectID)
            await loadRefs()  // the clone's, from now on
        }
    }

    /// Pull, asking first on a mobile network when it's big.
    private func pullTapped() {
        guard let ref = clone?.ref else { return }
        Task {
            await prepareDownload(String(localized: "Pulling…"), estimate: {
                await CloneStore.shared.downloadEstimate(of: ref, projectID: projectID)
            }) { estimate in pull(estimate: estimate) }
        }
    }

    /// Pull: the branch's latest commit, checked out; the file list from the clone.
    private func pull(estimate: Int64?) {
        guard case .loaded(let project, _) = state, let ref = clone?.ref else { return }
        startDownload(String(localized: "Pulling…"), estimate: estimate) { progress in
            try await CloneStore.shared.pull(projectID: projectID, progress: progress)
            CloneChanges.shared.didPull(projectID)  // the Code level shows the new files
            clone = await CloneStore.shared.record(forProject: projectID)
            markPulled()
            if let tree = try? await CloneStore.shared.tree(projectID: projectID) {
                let (moved, tree) = try await ProjectStore.shared.setRef(ref.name, for: project.id, tree: tree)
                show(moved, tree)
            }
        }
    }

    /// The project at its (new) branch, with its file list.
    private func show(_ project: ProjectInfo, _ tree: ProjectTree) {
        repositoryBytes = Self.bytes(of: tree)
        state = .loaded(project, tree)
    }

    /// Clone failed: why, and signing in when GitHub turned it away.
    private var cloneErrorIsPresented: Binding<Bool> {
        Binding(get: { cloneError != nil }, set: { if !$0 { cloneError = nil } })
    }

    private var cloneNeedsSignIn: Bool {
        (cloneError as? GitError)?.isAuthentication == true && !isSignedIn
    }

    // MARK: Branch

    /// The branch or tag the project shows: tap it for the picker (searchable, recent first).
    /// Choosing another lists its files (and switches the clone, if there is one).
    private func branchRow(project: ProjectInfo) -> some View {
        Button {
            isPickingRef = true
            if refs == nil { Task { await loadRefs() } }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.branch")
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(verbatim: project.ref ?? "")
                    .font(.body.monospaced())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if isSwitchingRef {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(isSwitchingRef || isBusy)
        .accessibilityLabel("Branch")
        .accessibilityValue(Text(verbatim: project.ref ?? ""))
        .contextMenu {
            if let ref = project.ref {
                Button("Copy Branch Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = ref }
            }
        }
        .sheet(isPresented: $isPickingRef, onDismiss: pickerClosed) {
            branchPicker(current: project.ref)
        }
    }

    /// A picker's gone, perhaps with fewer dots. A side chosen in it: the checkout compared with
    /// it, as a diff page.
    private func pickerClosed() {
        updateBranches()
        guard let pending = pendingComparison else { return }
        pendingComparison = nil
        diffRequests?.showComparison(GitComparison(base: .checkedOut, head: pending.head))
    }

    /// Show All Branches: the same picker, but what's chosen is compared with the checkout (a
    /// branch, a tag, or a commit by its hash).
    private func comparisonPicker(current: String?) -> some View {
        BranchPicker(projectID: projectID, refs: refs, current: current, recent: RecentNamesStore.refs.names(for: projectID),
                     downloaded: clone == nil ? nil : fetchedRefs,
                     onChooseSide: { side in pendingComparison = Comparing(head: side) },
                     offersCheckedOut: false, title: "Compare Against",
                     onRefresh: { await refreshRefs()?.localizedDescription })
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
    }

    /// The branch row's picker. Comparing needs the clone.
    private func branchPicker(current: String?) -> some View {
        let downloaded: Set<String>? = clone == nil ? nil : fetchedRefs
        var onCompare: (@MainActor (GitRef) -> Void)?
        if clone != nil {
            onCompare = { ref in pendingComparison = Comparing(head: GitSide(ref)) }
        }
        return BranchPicker(projectID: projectID, refs: refs, current: current, recent: RecentNamesStore.refs.names(for: projectID),
                            downloaded: downloaded,
                            onChoose: { switchRef(to: $0) },
                            onCompare: onCompare,
                            // Not downloaded: asked in the picker itself, then pulled.
                            onPull: { ref in
                                RecentNamesStore.refs.add(ref.name, for: projectID)
                                pullRef(ref)
                            },
                            onRefresh: { await refreshRefs()?.localizedDescription })
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
    }

    /// The branches and tags listed again from the remote (a clone's gone ones deleted), nothing
    /// downloaded but the recent ones, if Settings says so. Returns why it failed, or `nil`.
    private func refreshRefs() async -> (any Error)? {
        do {
            try await listRefs()
            updateAutomatically(refreshing: false)
            return nil
        } catch {
            return error
        }
    }

    private func listRefs() async throws {
        if clone != nil {
            try await CloneStore.shared.refreshRefs(projectID: projectID)
            await loadRefs()
        } else {
            refs = try await ProjectStore.shared.refs(for: projectID, refresh: true)
            updateBranches()
        }
    }

    /// The branches and tags: a cloned project's from the clone (listed from the remote when
    /// cloning and on each pull or refresh), with which ones it has downloaded; otherwise GitHub's.
    private func loadRefs(refresh: Bool = false) async {
        clone = await CloneStore.shared.record(forProject: projectID)
        if let remote = clone?.remoteRefs {
            refs = remote
        } else {
            refs = (try? await ProjectStore.shared.refs(for: projectID, refresh: refresh)) ?? refs
        }
        // Whatever the list came from: a clone without the remote's list still knows what it has.
        if clone != nil {
            fetchedRefs = await CloneStore.shared.fetchedRefs(projectID: projectID)
            branchDates = await CloneStore.shared.branchDates(projectID: projectID)
        }
        updateBranches()
    }

    // MARK: Diffs

    /// The branches with the latest commits: tap one for its diff with the checkout, as a pull
    /// request shows it. A blue dot: something new since it was last opened.
    @ViewBuilder
    private func diffRows(project: ProjectInfo) -> some View {
        ForEach(recentBranches, id: \.self) { name in
            let isNew = newBranches.contains(name)
            Button { showDiff(of: name) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch")
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text(verbatim: name)
                        .font(.body.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    if downloadingBranch == name {
                        ProgressView()
                    } else if clone != nil, !fetchedRefs.contains(name) {
                        Image(systemName: "icloud.and.arrow.down")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Not downloaded")
                    } else if let date = branchDates[name] {
                        Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .newDot(isNew)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Shows its diff with the branch checked out")
            .contextMenu {
                Button("Switch to Branch", systemImage: "arrow.triangle.branch") { switchRef(to: .branch(name)) }
                    .disabled(isSwitchingRef || isBusy)
                Button("Copy Branch Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = name }
                if !newBranches.isEmpty {
                    Button("Mark All as Seen", systemImage: "checkmark.circle") {
                        RefDatesStore.standard.markAllOpened(for: projectID)
                        updateBranches()
                    }
                }
            }
        }
        Button {
            isPickingComparison = true
            if refs == nil { Task { await loadRefs() } }
        } label: {
            gitLabel("Show All Branches", systemImage: "list.bullet", detail: nil)
                // New ones that aren't among the rows above.
                .newDot(!newBranches.subtracting(recentBranches + [project.ref ?? ""]).isEmpty)
        }
        .sheet(isPresented: $isPickingComparison, onDismiss: pickerClosed) {
            comparisonPicker(current: project.ref)
        }
        // Another branch checked out: it leaves the list, and the one before comes in.
        .onChange(of: project.ref) { updateBranches() }
    }

    private func showDiff(of name: String) {
        RefDatesStore.standard.markOpened(name, for: projectID)
        updateBranches()
        diffRequests?.showComparison(GitComparison(base: .checkedOut, head: .branch(name)))
    }

    /// The rows, from the list as it is now.
    private func updateBranches() {
        guard let refs, case .loaded(let project, _) = state else { return }
        let store = RefDatesStore.standard
        store.note(refs, current: project.ref, for: projectID)
        recentBranches = Array(store.newestFirst(refs.branches.filter { $0 != project.ref },
                                                 commitDates: branchDates, for: projectID).prefix(5))
        newBranches = store.newNames(for: projectID)
    }

    // MARK: By itself

    /// As the app opens or is come back to (at most once a minute): lists the branches, then
    /// downloads the ones in Diffs, each if Settings says so on this network. Not your folder's:
    /// its repository changes only when you ask. Failing says nothing: it's tried again next time.
    private func updateAutomatically(refreshing: Bool) {
        guard autoTask == nil, !isBusy, case .loaded(let project, _) = state, hasGit(project), clone?.isLocal != true
        else { return }
        if refreshing {
            if let lastAutoRefresh, lastAutoRefresh.timeIntervalSinceNow > -60 { return }
            lastAutoRefresh = .now
        }
        autoTask = Task {
            if refreshing, await AutoUpdate.isAllowed(AutoUpdate.refreshKey) {
                try? await listRefs()
            } else if refs == nil {
                await loadRefs()
            }
            await downloadRecentBranches()
            autoTask = nil
        }
    }

    private func downloadRecentBranches() async {
        guard clone != nil, await AutoUpdate.isAllowed(AutoUpdate.downloadKey) else { return }
        let missing = recentBranches.filter { !fetchedRefs.contains($0) }
        guard !missing.isEmpty else { return }
        for name in missing where !Task.isCancelled {
            downloadingBranch = name
            try? await CloneStore.shared.downloadForDiff(branch: name, projectID: projectID)
        }
        downloadingBranch = nil
        ProjectSizes.shared.invalidate(projectID)
        await loadRefs()
    }

    // MARK: Switching

    /// Shows another branch or tag. A cloned project checks out one it has downloaded (offline,
    /// as it was fetched then: pull down for newer) and lists its files from the clone, with no
    /// network at all; one it hasn't downloaded asks to pull it (`refToPull`). A project that
    /// isn't cloned lists its files from GitHub.
    private func switchRef(to ref: GitRef) {
        guard case .loaded(let project, _) = state, ref.name != project.ref else { return }
        RecentNamesStore.refs.add(ref.name, for: projectID)
        if clone != nil, !fetchedRefs.contains(ref.name) {
            refToPull = ref
            return
        }
        isSwitchingRef = true
        Task {
            defer { isSwitchingRef = false }
            do {
                if clone != nil {
                    try await switchClone(to: ref, from: project, pulling: false)
                } else {
                    let (moved, tree) = try await ProjectStore.shared.setRef(ref.name, for: projectID)
                    show(moved, tree)
                    announceSwitch(from: project, to: moved)
                }
            } catch {
                errorTitle = String(localized: "Couldn’t Switch Branch")
                cloneError = error
            }
        }
    }

    /// Pull on a branch or tag the clone hasn't downloaded: its latest commit, checked out
    /// (asking first on a mobile network when it's big).
    private func pullRef(_ ref: GitRef) {
        guard case .loaded(let project, _) = state else { return }
        let title = String(localized: "Pulling \(ref.name)…")
        Task {
            await prepareDownload(title, estimate: {
                await CloneStore.shared.downloadEstimate(of: ref, projectID: projectID)
            }) { estimate in
                startDownload(title, estimate: estimate) { progress in
                    try await switchClone(to: ref, from: project, pulling: true, progress: progress)
                    markPulled()
                }
            }
        }
    }

    /// The branch just pulled has nothing new.
    private func markPulled() {
        guard let clone else { return }
        RefDatesStore.standard.markPulled(clone.ref.name, to: clone.commit, for: projectID)
    }

    private func switchClone(to ref: GitRef, from project: ProjectInfo, pulling: Bool,
                             progress: @escaping @Sendable (FetchProgress) -> Void = { _ in }) async throws {
        let name = ref.name
        var moved = project
        moved.ref = name
        guard let prefix = moved.rawURL(for: "")?.absoluteString else { return }
        let tree = try await CloneStore.shared.switchTo(ref, projectID: projectID,
                                                        rawPrefix: prefix, pulling: pulling, progress: progress)
        clone = await CloneStore.shared.record(forProject: projectID)
        // The branch checked out now (your folder's `origin/x` checks out as `x`; a tag, its name).
        let shownName = (clone?.ref.name).flatMap { $0.isEmpty ? nil : $0 } ?? name
        let (shown, shownTree) = try await ProjectStore.shared.setRef(shownName, for: projectID, tree: tree)
        show(shown, shownTree)
        announceSwitch(from: project, to: shown)
    }

    /// The open file follows the project to its new branch or tag (`BrowserView`).
    private func announceSwitch(from old: ProjectInfo, to new: ProjectInfo) {
        guard let oldPrefix = old.rawURL(for: "")?.absoluteString, let newPrefix = new.rawURL(for: "")?.absoluteString
        else { return }
        CloneChanges.shared.didSwitch(projectID, from: oldPrefix, to: newPrefix)
    }

    nonisolated private static func bytes(of tree: ProjectTree) -> Int64 {
        tree.entries.reduce(0) { $0 + Int64($1.size ?? 0) }
    }
}
