import SwiftUI
import UIKit

/// The open project, at the top of the sidebar: its row (tap it for the projects' sheet), Clone or
/// Pull, the filter, then Code and its review. The sheets and alerts hang on the filter's row, which is
/// always there.
struct ProjectSection: View {
    let projectID: String
    let project: ProjectInfo?
    /// Set to this section's: the list around it is what's pulled down.
    let pulledDown: ProjectRefresh
    let onShowCode: (@MainActor () -> Void)?
    let onChooseProject: @MainActor () -> Void
    @Environment(ReviewDraft.self) private var review: ReviewDraft?
    @State private var shownSharedReview: SharedReview?

    @State private var state: LoadState = .loading
    private var branches: ProjectBranches { ProjectBranches.of(projectID) }
    private var clone: CloneRecord? { branches.clone }
    /// A Git download is going on, perhaps started from another view.
    private var isBusy: Bool { GitDownloads.shared.active.contains(projectID) }
    @State private var downloads = DownloadGuard()
    @State private var gitError: (any Error)?
    /// What the error alert is about.
    @State private var errorTitle = ""
    /// The repository's files' size, roughly what Clone downloads (compressed, less).
    @State private var repositoryBytes: Int64 = 0
    @State private var isSignedIn = false
    @State private var isSigningIn = false
    /// Saved as it changes; `filter` when editing ends.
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
            if case .loaded(let project, _) = state {
                pullRow(project: project)
                webRefreshRow
            }
            presentations(on: filterOrStateRow)
        }
        .environment(\.defaultMinListRowHeight, 53)  // a fifth taller than a list's usual rows
        if let onShowCode { CodeSection(action: onShowCode) }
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

    /// On the filter's row (see the type's comment).
    private func presentations<Content: View>(on content: Content) -> some View {
        content
            // Not cancelled when a screen covers it right away.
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
            .onChange(of: loadedProject?.ref) {
                if let loadedProject { branches.current = loadedProject.ref }
            }
            .sheet(item: $shownSharedReview) { shared in
                SharedReviewView(review: shared)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .alert(errorTitle, isPresented: gitErrorIsPresented, presenting: gitError) { _ in
                if gitNeedsSignIn {
                    Button("Sign In to GitHub") { isSigningIn = true }
                }
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.localizedDescription)
            }
            .downloadConfirmation(downloads)
            // Perhaps started from another view: show what it did.
            .onChange(of: CloneChanges.shared.changes[projectID]) {
                Task { await load(refresh: false) }
            }
            // Left while typing.
            .onDisappear { if hasLoadedFilter { applyFilter() } }
    }

    /// Lists the remote's branches again. A folder without Git is read again; a Web project's files and
    /// branches come from GitHub again.
    private func refresh() async {
        if let clone, CloneIndex.shared.isRepository(clone) {
            do {
                try await branches.refresh()
            } catch {
                await failed(String(localized: "Couldn’t Refresh"), error)
            }
        } else if clone != nil {
            await refreshLocalFolder()
        } else {
            await load(refresh: true)
        }
    }

    // MARK: Content

    /// While loading, a spinner; failing, why.
    @ViewBuilder
    private var filterOrStateRow: some View {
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

    /// A Web project's only: a clone has Pull.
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

    /// The Code level follows it when it shows.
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
        // The Code level reads it when it shows, however you get there, even with the field still
        // editing.
        .onChange(of: filterText) {
            if hasLoadedFilter { ProjectFilterStore.standard.save(filterText, for: projectID) }
        }
    }

    private func applyFilter() {
        ProjectFilterStore.standard.save(filterText, for: projectID)
        let new = FileFilter(filterText.trimmingCharacters(in: .whitespaces))
        guard new != filter else { return }
        filter = new
        CloneChanges.shared.didChangeFilter(projectID)  // the Code level indexes again
    }

    // MARK: Review

    /// The one in progress (closing the composer with its X keeps it here) and the last one shared.
    /// With neither, how to start one.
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

    /// The title, then the detail, smaller.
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

    /// Clone, then Pull (a local folder with Git has Pull too, one without has Refresh); while Git
    /// downloads, how far it's got.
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

    private var refreshRow: some View {
        Button { Task { await refreshLocalFolder() } } label: {
            gitLabel("Refresh", systemImage: "arrow.clockwise", detail: nil)
        }
        .accessibilityHint("Reads the folder again, with the changes made to it")
    }

    /// Its files as they are now, edits included.
    private func refreshLocalFolder() async {
        do {
            try await CloneStore.shared.refreshLocal(projectID: projectID)
            _ = try await ProjectStore.shared.tree(for: projectID, refresh: true)
            CloneChanges.shared.didChange(projectID)
        } catch {
            await failed(String(localized: "Couldn’t Read the Folder"), error)
        }
    }

    /// Its symbol, its name, and a detail at the end.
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

    private func cloneTapped(_ project: ProjectInfo) {
        downloads.run(estimate: repositoryBytes > 0 ? repositoryBytes : nil) { estimate in
            startClone(project, estimate: estimate)
        }
    }

    /// The files then come from the clone, and the ones downloaded one by one are deleted.
    private func startClone(_ project: ProjectInfo, estimate: Int64?) {
        GitDownloads.shared.start(projectID: projectID, title: String(localized: "Cloning…"), estimate: estimate) { progress in
            try await CloneStore.shared.clone(project, progress: progress)
        } onError: { error in
            await failed(String(localized: "Couldn’t Clone"), error)
        }
    }

    private func pull() {
        GitDownloads.shared.pull(projectID: projectID, onError: { error in
            await failed(String(localized: "Couldn’t Pull"), error)
        })
    }

    private func failed(_ title: String, _ error: any Error) async {
        isSignedIn = await GitHubAuth.shared.isSignedIn
        errorTitle = title
        gitError = error
    }

    /// Why Git failed, and signing in when GitHub turned it away.
    private var gitErrorIsPresented: Binding<Bool> {
        Binding(get: { gitError != nil }, set: { if !$0 { gitError = nil } })
    }

    private var gitNeedsSignIn: Bool {
        (gitError as? GitError)?.isAuthentication == true && !isSignedIn
    }

    nonisolated private static func bytes(of tree: ProjectTree) -> Int64 {
        tree.entries.reduce(0) { $0 + Int64($1.size ?? 0) }
    }
}
