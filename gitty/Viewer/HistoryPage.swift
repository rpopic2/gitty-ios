import SwiftUI
import UIKit

enum HistoryScope: Hashable {
    case branch(projectID: String)
    case file(URL)
}

/// The branch's commits or a file's, newest first, from the project's clone (or GitHub). Tap one for
/// its diff, on top.
struct HistoryPage: View {
    static let symbolName = "clock.arrow.circlepath"

    let model: HistoryModel
    let stackDepth: Int
    let stackActions: StackActions?
    @State private var isMenuOpen = false
    /// A new commit tapped: asks to pull, for its diff.
    @State private var toPull: GitCommit?
    /// The one whose diff opens once it's pulled, unless you've left.
    @State private var opening: String?
    /// A commit's diff shows by `CodeScreen.showDiff`.
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        ZStack(alignment: .bottom) {
            List {
                historySection
            }
            .listStyle(.insetGrouped)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
            .refreshable { await Task { await model.refresh() }.value }  // not cancelled as the list changes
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
                    Text(verbatim: "· \(model.newCommits.count + model.commits.count)")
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
        .task { await model.loadOnce() }
        .onChange(of: CloneChanges.shared.changes[model.projectID ?? ""]) { Task { await model.reload() } }
        .onDisappear { opening = nil }
        .confirmationDialog("This commit isn’t downloaded",
                            isPresented: Binding(get: { toPull != nil }, set: { if !$0 { toPull = nil } }),
                            titleVisibility: .visible, presenting: toPull) { commit in
            Button("Pull") { pull(opening: commit) }
        } message: { _ in
            Text("Pull downloads the branch’s new commits and moves your files forward to them. Then its diff opens.")
        }
        .alert(model.problem?.title ?? "",
               isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }),
               presenting: model.problem) { _ in
            Button("OK", role: .cancel) {}
        } message: { problem in
            Text(problem.message)
        }
    }

    private func pull(opening commit: GitCommit? = nil) {
        opening = commit?.id
        model.pull {
            if let commit, opening == commit.id { diffRequests?.showCommit(commit) }
        }
    }

    /// And the commits it would bring. A local folder's always shows: its remote's commits aren't
    /// known.
    @ViewBuilder
    private var newRows: some View {
        if let projectID = model.projectID, model.isRepository {
            if GitDownloads.shared.active.contains(projectID) {
                DownloadProgressRow(projectID: projectID)
            } else if let clone = model.clone, clone.hasNewCommits || clone.isLocal {
                Button { pull() } label: {
                    HStack {
                        Label("Pull", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if clone.hasNewCommits { Text("New commits").foregroundStyle(.secondary) }
                    }
                }
            }
        }
        ForEach(model.newCommits) { commit in
            Button { toPull = commit } label: {
                HStack {
                    CommitRow(commit: commit)
                        .newDot(true)  // not read: its diff needs Pull
                    Spacer(minLength: 8)
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Not downloaded")
                }
            }
            .foregroundStyle(.primary)
        }
    }

    /// A shallow clone's older commits, fetched only when asked.
    @ViewBuilder
    private var olderRow: some View {
        if let projectID = model.projectID, GitDownloads.shared.active.contains(projectID) {
            DownloadProgressRow(projectID: projectID)
        } else {
            Button { model.fetchOlder() } label: {
                HStack {
                    Label("Fetch Older", systemImage: "arrow.down.circle")
                    Spacer()
                    Text("\(CloneStore.historyStep) commits")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityHint(Text("Downloads \(CloneStore.historyStep) older commits from GitHub"))
        }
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
            newRows
            let unseen = model.projectID.map { UnseenCommits.shared.ids(for: $0) } ?? []
            ForEach(model.commits) { commit in
                Button { diffRequests?.showCommit(commit, path: model.filePath) } label: {
                    CommitRow(commit: commit)
                        .newDot(unseen.contains(commit.id))
                }
                .foregroundStyle(.primary)
                // Its hash, its info, or what's changed since it.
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
                olderRow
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
                if let error = model.errorMessage { Text(error).foregroundStyle(.red) }
            }
        }
    }
}

/// Loaded when the page first appears and kept with it, so going back finds the list as it was.
@MainActor @Observable
final class HistoryModel: StackPageContent {
    let scope: HistoryScope
    let source: AnyHashable
    private(set) var projectID: String?
    /// In the repository (`nil`: the branch's history, or a file outside projects).
    private(set) var filePath: String?
    private(set) var project: ProjectInfo?
    var clone: CloneRecord? { projectID.flatMap { ProjectBranches.of($0).clone } }
    private(set) var commits: [GitCommit] = []
    /// The remote's, not pulled yet.
    private(set) var newCommits: [GitCommit] = []
    /// Refreshing or pulling failed.
    var problem: Problem?
    /// In the clone, without a download.
    private(set) var hasMoreHere = false
    /// Older commits aren't in the clone.
    private(set) var canFetchOlder = false
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var errorMessage: String?
    struct Problem {
        let title: String
        let message: String
    }

    /// A local folder's may have no Git.
    var isRepository: Bool { clone.map { CloneIndex.shared.isRepository($0) } ?? false }

    /// Commits listed (a file's: looked through); Show More raises it.
    private var limit: Int

    /// What Show More adds.
    private var step: Int {
        if case .file = scope { 300 } else { 100 }
    }

    init(scope: HistoryScope, source: AnyHashable) {
        self.scope = scope
        self.source = source
        if case .file = scope { limit = 300 } else { limit = 100 }
    }

    var title: String {
        switch scope {
        case .file(let url): url.displayFileName
        case .branch: clone?.ref.name ?? project?.ref ?? String(localized: "History")
        }
    }

    /// Not each time it's gone back to.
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
        }
        await reload()
        hasLoaded = true
    }

    /// Lists what's new on the remote. Nothing is downloaded: that's Pull.
    func refresh() async {
        guard let projectID else { return }
        if clone == nil {
            await GitHubHistory.shared.forget(projectID: projectID)
        } else if isRepository {
            do {
                try await CloneStore.shared.refreshRefs(projectID: projectID)
                Task { await ProjectBranches.of(projectID).load() }  // Branches follows
            } catch {
                problem = Problem(title: String(localized: "Couldn’t Refresh"), message: error.localizedDescription)
            }
        }
        await reload()
    }

    func reload() async {
        await loadLog()
        await findNewCommits()
    }

    /// `then` once it's done.
    func pull(then done: @escaping @MainActor () -> Void) {
        guard let projectID else { return }
        GitDownloads.shared.pull(projectID: projectID, then: done) { error in
            self.problem = Problem(title: String(localized: "Couldn’t Pull"), message: error.localizedDescription)
        }
    }

    /// What Pull would bring, asked over Git's own protocol. Not for a file: which commits changed it
    /// takes their files.
    private func findNewCommits() async {
        guard case .branch = scope, let clone, clone.hasNewCommits,
              case .branch(let name) = clone.ref, let latest = clone.remoteRefs?.commits?[name],
              let link = project?.link, let remote = link.forge.cloneURL(owner: link.owner, repo: link.repo)
        else { return newCommits = [] }
        newCommits = (try? await RemoteCommits.new(upTo: latest, since: clone.commit, from: remote,
                                                   token: GitHubAuth.shared.token())) ?? []
    }

    /// Those already in the clone.
    func showMore() async {
        limit += step
        await loadLog()
    }

    /// Fetches older commits, then lists them.
    func fetchOlder() {
        guard let projectID else { return }
        GitDownloads.shared.start(projectID: projectID, title: String(localized: "Fetching Older…")) { progress in
            try await CloneStore.shared.loadMoreHistory(projectID: projectID, progress: progress)
            self.limit += CloneStore.historyStep
            await self.loadLog()
        } onError: { error in
            self.problem = Problem(title: String(localized: "Couldn’t Download"), message: error.localizedDescription)
        }
    }

    /// Nothing is fetched here. A Web project's come from GitHub.
    private func loadLog() async {
        guard let projectID else { return }
        isLoading = true
        errorMessage = nil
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

struct CommitRow: View {
    let commit: GitCommit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(commit.summary.isEmpty ? String(localized: "No message") : commit.summary)
                .lineLimit(2)
            HStack(spacing: 4) {
                Text(commit.author)
                Text("·")
                Text(commit.date, format: .relative(presentation: .named))
                Text("·")
                Text(commit.shortID).monospaced()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
