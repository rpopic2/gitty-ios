import SwiftUI
import UIKit

/// The Project page: Pull (or Clone), the checked-out branch's latest commits, the branches, then
/// the filter and the review. The branches are like an inbox: tap one for its diff with the default branch.
/// With the filter on, one just read stays until the page is pulled down or filtered again.
struct ProjectPage: View {
    /// Commits listed before All Commits.
    private static let latestCount = 3

    let branches: ProjectBranches
    let title: String
    /// The checked-out branch's.
    @State private var history: HistoryModel
    @State private var actions: BranchActions
    private var projectID: String { branches.projectID }
    private var clone: CloneRecord? { branches.clone }

    @State private var project: ProjectInfo?
    @State private var downloads = DownloadGuard()

    /// In every project.
    @AppStorage("showsUnreadDiffsOnly") private var showsUnreadOnly = true
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    init(branches: ProjectBranches, title: String) {
        self.branches = branches
        self.title = title
        _actions = State(initialValue: BranchActions(branches: branches))
        _history = State(initialValue: HistoryModel(scope: .branch(projectID: branches.projectID), source: "project"))
    }

    var body: some View {
        List {
            Section {} header: {
                header
            }
            .listSectionSpacing(.compact)
            if hasBranches {
                commitsSection
                branchesSection
            }
            FilterSection(projectID: projectID)
            ReviewSection(projectID: projectID)
        }
        .listStyle(.insetGrouped)
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .refreshable { await Task { await refresh() }.value }  // not cancelled as the list changes
        // Not cancelled when a screen covers it right away.
        .task { await Task { await load() }.value }
        .onChange(of: CloneChanges.shared.changes[projectID]) { Task { await load() } }
        .modifier(BranchDialogs(actions: actions))
        .downloadConfirmation(downloads)
        .modifier(HistoryEvents(model: history))
    }

    // MARK: Git

    private var isBusy: Bool { GitDownloads.shared.active.contains(projectID) }

    /// Not a folder without Git, nor a Codeberg project not cloned yet.
    private var hasBranches: Bool {
        clone.map { CloneIndex.shared.isRepository($0) } ?? (project?.webLink != nil)
    }

    /// As the App Store's: the name, and Pull (or Clone).
    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .truncationMode(.middle)
                Text(verbatim: project?.subtitle ?? " ")  // its room kept until it's known
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            gitButton
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(isBusy)
        }
        .textCase(nil)
    }

    /// None for a folder without Git: pulling the page down reads it again.
    @ViewBuilder
    private var gitButton: some View {
        if let clone {
            if CloneIndex.shared.isRepository(clone) {
                Button("Pull") { GitDownloads.shared.pull(projectID: projectID) }
                    .accessibilityHint("Downloads the branch’s latest commits and moves it forward to them")
            }
        } else if project != nil {
            Button("Clone") { downloads.clone(projectID) }
                .accessibilityHint("Downloads the whole project with Git, its latest commit only, for offline reading and history.")
        }
    }

    // MARK: Loading

    private func load() async {
        project = await ProjectStore.shared.project(id: projectID)
        if let project { branches.current = project.ref }
    }

    /// Lists the branches and commits again; Pull downloads them. A Web project's files come from GitHub
    /// again too, and a folder without Git is read again, edits included.
    private func refresh() async {
        if let clone, !CloneIndex.shared.isRepository(clone) {
            do {
                try await CloneStore.shared.refreshLocal(projectID: projectID)
                _ = try await ProjectStore.shared.tree(for: projectID, refresh: true)
                CloneChanges.shared.didChange(projectID)
            } catch {
                await GitDownloads.shared.failed(String(localized: "Couldn’t Read the Folder"), error)
            }
            return
        }
        if clone == nil { _ = try? await ProjectStore.shared.tree(for: projectID, refresh: true) }
        if hasBranches { await history.refresh() }
        branches.forgetJustRead()
    }

    // MARK: Branches

    /// The latest of the branch checked out.
    private var commitsSection: some View {
        Section {
            if !history.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
            CommitRows(model: history, limit: Self.latestCount)
            Button { diffRequests?.showHistory(.branch(projectID: projectID)) } label: {
                HStack {
                    Text("All Commits")
                    Spacer()
                    NavigationChevron()
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
        } header: {
            Text("History")
                .textCase(nil)
        } footer: {
            if let message = history.errorMessage { Text(message).foregroundStyle(.red) }
        }
    }

    private var branchesSection: some View {
        let names = branches.diffs(unreadOnly: showsUnreadOnly)
        return Section {
            if branches.refs == nil {
                Text("Not listed yet. Pull down to list them.")
                    .foregroundStyle(.secondary)
            } else if names.isEmpty {
                Text(showsUnreadOnly ? "No Unread Branches" : "No Branches")
                    .foregroundStyle(.secondary)
            }
            ForEach(names, id: \.self) { name in
                BranchRow(name: name, actions: actions) { actions.showDiff(of: name, in: diffRequests) }
            }
        } header: {
            HStack {
                Text("Branches")
                Spacer()
                Button {
                    withAnimation {
                        branches.forgetJustRead()
                        showsUnreadOnly.toggle()
                    }
                } label: {
                    Image(systemName: showsUnreadOnly ? "line.3.horizontal.decrease.circle.fill"
                                                      : "line.3.horizontal.decrease.circle")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 44, height: 32, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Only Unread")
                .accessibilityAddTraits(showsUnreadOnly ? .isSelected : [])
            }
            .textCase(nil)
        }
    }
}
