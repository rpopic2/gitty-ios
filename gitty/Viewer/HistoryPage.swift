import SwiftUI
import UIKit

/// What a History page lists: the branch (or tag) the project is on, or one file's commits.
enum HistoryScope: Hashable {
    case branch(projectID: String)
    case file(URL)
}

/// A History page of the stack, newest first, from the project's clone (a Web project's from
/// GitHub): the branch's commits (History in the sidebar) or a file's (Show History). Tap a
/// commit for its diff, on top (a file's card on top of that); swipe back to the list, as it
/// was left.
struct HistoryPage: View {
    static let symbolName = "clock.arrow.circlepath"

    let model: HistoryModel
    /// How many cards are under it (0: the stack's icon alone).
    let stackDepth: Int
    let stackActions: StackActions?
    /// Asks before a big download on a mobile network.
    @State private var downloads = DownloadGuard()
    /// The capsule's actions are fanned out (the page blurs behind them).
    @State private var isMenuOpen = false
    /// A commit tapped: its diff shows (`CodeScreen.showDiff`).
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        ZStack(alignment: .bottom) {
            List {
                historySection
            }
            .listStyle(.insetGrouped)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
            .refreshable {
                guard let ref = model.clone?.ref else { return await model.pull() }  // a Web project: GitHub again
                let projectID = model.projectID ?? ""
                await downloads.run(estimate: { await CloneStore.shared.downloadEstimate(of: ref, projectID: projectID) }) { _ in
                    Task { await model.pull() }
                }
            }
            if isMenuOpen {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { isMenuOpen = false }
                    .transition(.opacity)
            }
            StackCaption(depth: stackDepth, showsDepth: true, symbolImage: Self.symbolName,
                         title: model.title, actions: stackActions, isMenuOpen: $isMenuOpen) {
                if model.isLoading && model.commits.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    Text(verbatim: "· \(model.commits.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .animation(.smooth(duration: 0.25), value: isMenuOpen)
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar(.hidden, for: .navigationBar)
        .downloadConfirmation(downloads)
        .task { await model.loadOnce() }
    }

    private var historySection: some View {
        Section {
            if model.isLoading && model.commits.isEmpty {
                HStack {
                    ProgressView()
                    Text("Loading history…").foregroundStyle(.secondary)
                }
            } else if model.hasLoaded && model.projectID == nil {
                Text("History is shown for files in a project, at the branch the project is on.")
                    .foregroundStyle(.secondary)
            }
            let unseen = model.projectID.map { UnseenCommits.shared.ids(for: $0) } ?? []
            ForEach(model.commits) { commit in
                Button { diffRequests?.showCommit(commit, path: model.filePath) } label: {
                    CommitRow(commit: commit)
                        .newDot(unseen.contains(commit.id))
                }
                .foregroundStyle(.primary)
                // Touch and hold: its hash, its info (over its diff), or what's changed since it
                // (change either side there).
                .contextMenu {
                    Button("Copy Commit Hash", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = commit.id
                    }
                    Button("Copy Short Hash", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = commit.shortID
                    }
                    Button("Show Info", systemImage: "info.circle") {
                        diffRequests?.showCommit(commit, showsInfo: true)
                    }
                    Button("Compare with Checked Out", systemImage: "arrow.left.arrow.right") {
                        diffRequests?.showComparison(GitComparison(base: .commit(commit.id), head: .checkedOut),
                                                     showsInfo: true)
                    }
                    if let projectID = model.projectID, unseen.contains(commit.id) {
                        Button("Mark All as Seen", systemImage: "checkmark.circle") {
                            UnseenCommits.shared.markAllSeen(in: projectID)
                        }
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
                    if model.filePath != nil {
                        Text("The oldest commit here is where the downloaded history starts: the file may have changed in it or before. Fetch Older downloads \(CloneStore.historyStep) older commits from GitHub.")
                    } else {
                        Text("The oldest commit here is where the downloaded history starts: Fetch Older downloads \(CloneStore.historyStep) older ones from GitHub.")
                    }
                }
                if let error = model.errorMessage ?? model.olderFetch.errorMessage { Text(error).foregroundStyle(.red) }
            }
        }
    }
}

/// What a History page shows, loaded when it first appears. Kept with its page, so going back
/// to it finds the list as it was (and how far it was scrolled).
@MainActor @Observable
final class HistoryModel {
    let id = UUID()
    let scope: HistoryScope
    /// What its page zooms out of.
    let source: AnyHashable
    private(set) var projectID: String?
    /// A file's path in the repository (`nil`: the branch's history, or a file outside projects).
    private(set) var filePath: String?
    private(set) var project: ProjectInfo?
    private(set) var clone: CloneRecord?
    private(set) var commits: [GitCommit] = []
    /// More commits are in the clone than listed (a file's: than looked through).
    private(set) var hasMoreHere = false
    /// The list reaches where the clone's history starts: older commits are on GitHub.
    private(set) var canFetchOlder = false
    let olderFetch = OlderCommitsFetch()
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var errorMessage: String?
    /// How many commits are listed (a file's: looked through); Show More raises it.
    private var limit: Int

    /// A branch's commits listed at a time, and a file's looked through.
    private var step: Int {
        if case .file = scope { 300 } else { 100 }
    }

    init(scope: HistoryScope, source: AnyHashable) {
        self.scope = scope
        self.source = source
        if case .file = scope { limit = 300 } else { limit = 100 }
    }

    /// "main", or a file's name.
    var title: String {
        switch scope {
        case .file(let url): url.displayFileName
        case .branch: clone?.ref.name ?? project?.ref ?? String(localized: "History")
        }
    }

    /// The first time its page shows (not each time it's gone back to).
    func loadOnce() async {
        guard !hasLoaded, !isLoading else { return }
        switch scope {
        case .branch(let id):
            projectID = id
        case .file(let url):
            let location = ProjectFileLocation.locate(url, in: await ProjectStore.shared.projects())
            projectID = location?.project.id
            filePath = location?.path
        }
        if let projectID {
            project = await ProjectStore.shared.project(id: projectID)
            clone = await CloneStore.shared.record(forProject: projectID)
            await loadLog()
        }
        hasLoaded = true
    }

    /// Pull to refresh: the branch's latest commit (a Web project's, listed again).
    func pull() async {
        guard let projectID else { return }
        if clone == nil {
            await GitHubHistory.shared.forget(projectID: projectID)
            return await loadLog()
        }
        do {
            try await CloneStore.shared.pull(projectID: projectID)
            clone = await CloneStore.shared.record(forProject: projectID)
            CloneChanges.shared.didPull(projectID)  // the Code level and the sidebar follow
        } catch {
            errorMessage = error.localizedDescription
        }
        await loadLog()
    }

    /// More of the commits already in the clone (no download).
    func showMore() async {
        limit += step
        await loadLog()
    }

    /// Fetch Older: older commits from GitHub, then listed.
    func fetchOlder() {
        guard let projectID else { return }
        errorMessage = nil
        olderFetch.start(projectID: projectID) { [weak self] in
            guard let self else { return }
            limit += CloneStore.historyStep
            await loadLog()
        }
    }

    /// The commits in the clone, offline: nothing is fetched here (Fetch Older does that). A Web
    /// project's, from GitHub.
    private func loadLog() async {
        guard let projectID else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result: GitFileHistory
            if let filePath {
                result = try await CloneStore.shared.history(projectID: projectID, path: filePath, limit: limit)
            } else {
                result = try await CloneStore.shared.log(projectID: projectID, limit: limit)
            }
            commits = result.commits
            hasMoreHere = result.hasMoreHere
            canFetchOlder = result.reachedDownloadedStart
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
