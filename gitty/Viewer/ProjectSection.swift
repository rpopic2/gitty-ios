import SwiftUI
import UIKit

/// The open project, at the top of the sidebar: its row (where it's from, the space it takes;
/// tap it for the projects' sheet), the filter (`Scripts`, `*.cs *.md`, see `FileFilter`) that narrows the project's files
/// at the Code level, Git (Clone, Pull)
/// and its review. Pull the sidebar down to list the branches again.
///
/// The first section of the sidebar's list. Its sheets and alerts hang on its first row (always
/// there), not on the section: modifiers on a section can go to each of its rows.
struct ProjectSection: View {
    let projectID: String
    /// Its row on top (as listed, until it's read here): tap it for the projects' sheet.
    let project: ProjectInfo?
    /// Set to this section's (the list around it is what's pulled down).
    let pulledDown: ProjectRefresh
    let onShowCode: @MainActor () -> Void
    let onChooseProject: @MainActor () -> Void
    /// The project's review, in progress and last shared.
    @Environment(ReviewDraft.self) private var review: ReviewDraft?
    @State private var shownSharedReview: SharedReview?

    @State private var state: LoadState = .loading
    /// Its branches and clone, shared with the Branches page.
    private var branches: ProjectBranches { ProjectBranches.of(projectID) }
    private var clone: CloneRecord? {
        get { branches.clone }
        nonmutating set { branches.clone = newValue }
    }
    /// A Git download going on (Clone, Pull, a branch), in the Pull row with Cancel.
    /// Kept for the whole app: it goes on while another project shows.
    private var download: GitDownloads.Download? { GitDownloads.shared.download(for: projectID) }
    private var isBusy: Bool { download != nil }
    /// Asks before cloning, when Settings says so.
    @State private var downloads = DownloadGuard()
    @State private var cloneError: (any Error)?
    /// What the error alert is about (cloning, or a local folder's checkout or refresh).
    @State private var errorTitle = String(localized: "Couldn’t Clone")
    /// The whole repository's files' size, roughly what Clone downloads (compressed, less).
    @State private var repositoryBytes: Int64 = 0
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
            CodeRow(action: onShowCode)
            presentations(on: firstRow)
            if case .loaded(let project, _) = state {
                rows(project: project)
            }
        }
        .environment(\.defaultMinListRowHeight, 53)  // a fifth taller than a list's usual rows
        if case .loaded(let project, _) = state {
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
            // Each time it shows. Not cancelled when a screen covers it right away.
            .task {
                pulledDown.action = { await refresh() }
                await Task { await load(refresh: false) }.value
            }
            .sheet(isPresented: $isSigningIn) {
                GitHubSignInView {
                    isSigningIn = false
                    Task { await load(refresh: true) }
                }
            }
            // Another branch checked out: it counts as read.
            .onChange(of: loadedProject?.ref) {
                if let loadedProject { branches.current = loadedProject.ref }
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
            .downloadConfirmation(downloads)
            // A download ended, perhaps started by this project's view before it was left: show
            // what it did (the clone, the branch, the space taken).
            .onChange(of: GitDownloads.shared.finished[projectID]) {
                Task { await load(refresh: false) }
            }
            // Left while typing: the filter is what was typed.
            .onDisappear { if hasLoadedFilter { applyFilter() } }
    }

    /// Pull down on the sidebar: the remote's branches listed again (nothing of the branch checked
    /// out changes: that's Pull); a folder without Git is read again; a Web project's files and
    /// branches come from GitHub again.
    private func refresh() async {
        if let clone, CloneIndex.shared.isRepository(clone) {
            do {
                try await branches.refresh()
            } catch {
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
        pullRow(project: project)
        webRefreshRow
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
            if loadedProject == nil || branches.refs == nil || refresh { Task { await branches.load(refresh: refresh) } }
            if !hasLoadedFilter {  // the saved filter, once
                filterText = ProjectFilterStore.standard.text(for: projectID)
                filter = FileFilter(filterText)
                hasLoadedFilter = true
            }
            state = .loaded(project, tree)
        } catch {
            if case .loaded = state { return }  // keep the list
            isSignedIn = await GitHubAuth.shared.isSignedIn
            state = .failed(error)
        }
    }

    // MARK: Git

    /// Clone before it's cloned, then Pull (saying when the remote has new commits), for a
    /// clone and your Git folder alike; swipe a clone's for Delete Clone (your folder is yours).
    /// A folder without Git: Refresh. While Git downloads, how far it's got (`DownloadProgressRow`).
    @ViewBuilder
    private func pullRow(project: ProjectInfo) -> some View {
        if isBusy {
            DownloadProgressRow(projectID: projectID)
        } else if let clone, CloneIndex.shared.isRepository(clone) {
            Button { pull() } label: {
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
            await branches.load()
        } catch {
            errorTitle = String(localized: "Couldn’t Read the Folder")
            cloneError = error
        }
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

    /// Runs a Git download, shown in its row with Cancel (`GitDownloads`: it goes on while
    /// another project shows). Cancelling isn't an error.
    private func startDownload(_ title: String, estimate: Int64? = nil,
                               _ work: @escaping @MainActor (_ progress: @escaping @Sendable (FetchProgress) -> Void) async throws -> Void) {
        branches.stopUpdating()
        GitDownloads.shared.start(projectID: projectID, title: title, estimate: estimate, work: work) { error in
            isSignedIn = await GitHubAuth.shared.isSignedIn
            errorTitle = String(localized: "Couldn’t Clone")
            cloneError = error
        }
    }

    /// Clone, asking first when Settings says so.
    private func cloneTapped(_ project: ProjectInfo) {
        downloads.run(estimate: repositoryBytes > 0 ? repositoryBytes : nil) { estimate in
            startClone(project, estimate: estimate)
        }
    }

    /// Clones the project (the latest commit). Its files then come from the clone, and the ones
    /// downloaded one by one are deleted.
    private func startClone(_ project: ProjectInfo, estimate: Int64?) {
        startDownload(String(localized: "Cloning…"), estimate: estimate) { progress in
            try await CloneStore.shared.clone(project, progress: progress)
            clone = await CloneStore.shared.record(forProject: projectID)
            await branches.load()  // the clone's, from now on
        }
    }

    /// Pull: the branch's latest commit, checked out; the file list from the clone.
    private func pull() {
        guard !isBusy, case .loaded(let project, _) = state, let ref = clone?.ref else { return }
        startDownload(String(localized: "Pulling…")) { progress in
            try await CloneStore.shared.pull(projectID: projectID, progress: progress)
            CloneChanges.shared.didPull(projectID)  // the Code level shows the new files
            clone = await CloneStore.shared.record(forProject: projectID)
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

    nonisolated private static func bytes(of tree: ProjectTree) -> Int64 {
        tree.entries.reduce(0) { $0 + Int64($1.size ?? 0) }
    }
}
