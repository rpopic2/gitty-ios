import SwiftUI

/// The history of the branch (or tag) a project is on, newest first, from its clone (a Web
/// project's from GitHub). Tap a commit for its diff, a page of the stack (this closes).
struct BranchHistoryView: View {
    @State private var model: BranchHistoryModel
    /// A commit held: compared with the checkout.
    @State private var comparedCommit: GitCommit?
    /// Asks before a big download on a mobile network.
    @State private var downloads = DownloadGuard()
    @Environment(\.dismiss) private var dismiss
    /// A commit tapped: its diff shows (`CodeScreen.showDiff`).
    @Environment(AlbumNaming.self) private var albumNaming: AlbumNaming?

    init(projectID: String) {
        _model = State(initialValue: BranchHistoryModel(projectID: projectID))
    }

    var body: some View {
        NavigationStack {
            List {
                historySection
            }
            .listStyle(.insetGrouped)
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(item: $comparedCommit) { commit in
                CompareView(projectID: model.projectID, base: .commit(commit.id), head: .checkedOut)
            }
            .refreshable {
                guard let ref = model.clone?.ref else { return await model.pull() }  // a Web project: GitHub again
                let projectID = model.projectID
                await downloads.run(estimate: { await CloneStore.shared.downloadEstimate(of: ref, projectID: projectID) }) { _ in
                    Task { await model.pull() }
                }
            }
        }
        .downloadConfirmation(downloads)
        .task { await model.load() }
    }

    private var historySection: some View {
        Section {
            if model.isLoading && model.commits.isEmpty {
                HStack {
                    ProgressView()
                    Text("Loading history…").foregroundStyle(.secondary)
                }
            }
            ForEach(model.commits) { commit in
                Button { albumNaming?.showCommit(commit) } label: {
                    CommitRow(commit: commit)
                }
                .foregroundStyle(.primary)
                // Touch and hold: what's changed since this commit (change either side there).
                .contextMenu {
                    Button("Compare with Checked Out", systemImage: "arrow.left.arrow.right") {
                        comparedCommit = commit
                    }
                }
            }
            if model.hasMoreHere {
                // In the clone already: no download.
                Button("Show More") { Task { await model.showMore() } }
                    .disabled(model.isLoading)
            } else if model.canFetchOlder {
                OlderCommitsRow(fetch: model.olderFetch) { model.fetchOlder() }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if model.canFetchOlder, !model.hasMoreHere {
                    Text("The oldest commit here is where the downloaded history starts: Fetch Older downloads \(CloneStore.historyStep) older ones from GitHub.")
                }
                if let error = model.errorMessage ?? model.olderFetch.errorMessage { Text(error).foregroundStyle(.red) }
            }
        }
    }
}

/// What the branch history shows, loaded when it opens.
@MainActor @Observable
final class BranchHistoryModel {
    let projectID: String
    private(set) var project: ProjectInfo?
    private(set) var clone: CloneRecord?
    private(set) var commits: [GitCommit] = []
    /// More commits are in the clone than listed.
    private(set) var hasMoreHere = false
    /// The list reaches where the clone's history starts: older commits are on GitHub.
    private(set) var canFetchOlder = false
    let olderFetch = OlderCommitsFetch()
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// How many commits are listed; Show More raises it.
    private var limit = BranchHistoryModel.pageSize

    static let pageSize = 100

    init(projectID: String) {
        self.projectID = projectID
    }

    /// "main", or the project's name before it's known.
    var title: String {
        clone?.ref.name ?? project?.ref ?? String(localized: "History")
    }

    func load() async {
        project = await ProjectStore.shared.project(id: projectID)
        clone = await CloneStore.shared.record(forProject: projectID)
        await loadLog()
    }

    /// Pull to refresh: the branch's latest commit (a Web project's, listed again).
    func pull() async {
        guard clone != nil else {
            await GitHubHistory.shared.forget(projectID: projectID)
            return await loadLog()
        }
        do {
            try await CloneStore.shared.pull(projectID: projectID)
            clone = await CloneStore.shared.record(forProject: projectID)
        } catch {
            errorMessage = error.localizedDescription
        }
        await loadLog()
    }

    /// More of the commits already in the clone (no download).
    func showMore() async {
        limit += Self.pageSize
        await loadLog()
    }

    /// Fetch Older: older commits from GitHub, then listed.
    func fetchOlder() {
        errorMessage = nil
        olderFetch.start(projectID: projectID) { [weak self] in
            guard let self else { return }
            limit = max(limit, commits.count + CloneStore.historyStep)
            await loadLog()
        }
    }

    /// The commits in the clone, offline: nothing is fetched here (Fetch Older does that). A Web
    /// project's, from GitHub.
    private func loadLog() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await CloneStore.shared.log(projectID: projectID, limit: limit)
            commits = result.commits
            hasMoreHere = result.hasMoreHere
            canFetchOlder = result.reachedDownloadedStart
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// A changed file: what happened to it, its name and folder.
struct ChangeRow: View {
    let change: GitChange

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: change.kind.systemImage)
                .foregroundStyle(change.kind.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text((change.path as NSString).lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                let folder = (change.path as NSString).deletingLastPathComponent
                if let oldPath = change.oldPath {
                    Text("from \(oldPath)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                } else if !folder.isEmpty {
                    Text(folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(change.kind.title))
    }
}
