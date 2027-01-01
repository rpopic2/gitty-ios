import SwiftUI
import UIKit

/// The checked-out branch's commits, newest first, for the feed: from the project's clone (or GitHub).
@MainActor @Observable
final class HistoryModel {
    private let projectID: String
    var clone: CloneRecord? { ProjectBranches.of(projectID).clone }
    private(set) var commits: [GitCommit] = []
    /// The remote's, not pulled yet.
    private(set) var newCommits: [GitCommit] = []
    /// In the clone, without a download.
    private(set) var hasMoreHere = false
    /// Older commits aren't in the clone.
    private(set) var canFetchOlder = false
    @ObservationIgnored private var firstLoad: Task<Void, Never>?
    private(set) var error: (any Error)?
    var errorMessage: String? { error?.localizedDescription }

    /// A local folder's may have no Git.
    private var isRepository: Bool { clone.map { CloneIndex.shared.isRepository($0) } ?? false }

    private static let step = 100
    private var limit = HistoryModel.step

    init(projectID: String) {
        self.projectID = projectID
    }

    /// Not each time it's gone back to.
    func loadOnce() async {
        if firstLoad == nil { firstLoad = Task { await reload() } }
        await firstLoad?.value
    }

    /// Lists what's new on the remote, its branches too. Nothing is downloaded: that's Pull.
    /// - Returns: whether it could.
    func refresh() async -> Bool {
        var failure: (any Error)?
        if clone == nil || isRepository {
            do {
                try await ProjectBranches.of(projectID).refresh()
            } catch {
                failure = error
            }
        }
        await reload()
        if let failure { await GitDownloads.shared.refreshFailed(failure, projectID: projectID) }
        return failure == nil
    }

    func reload() async {
        await loadLog()
        await findNewCommits()
    }

    /// What Pull would bring, asked over Git's own protocol.
    private func findNewCommits() async {
        guard let clone, clone.hasNewCommits,
              case .branch(let name) = clone.ref, let latest = clone.remoteRefs?.commits?[name],
              let remote = await ProjectStore.shared.project(id: projectID)?.link?.cloneURL
        else { return newCommits = [] }
        newCommits = (try? await GitDownloads.shared.refreshing(String(localized: "Commits"), projectID: projectID) {
            try await RemoteCommits.new(upTo: latest, since: clone.commit, from: remote, token: GitHubAuth.shared.token())
        }) ?? []
    }

    /// Those already in the clone.
    func showMore() async {
        limit += Self.step
        await loadLog()
    }

    /// Nothing is fetched here. A Web project's come from GitHub.
    private func loadLog() async {
        error = nil
        do {
            func read() async throws -> GitFileHistory {
                try await CloneStore.shared.log(projectID: projectID, path: nil, limit: limit)
            }
            // The first ones, the feed waits for itself.
            let result = try await clone != nil || commits.isEmpty ? read()
                : GitDownloads.shared.refreshing(String(localized: "Commits"), projectID: projectID) { try await read() }
            commits = result.commits
            hasMoreHere = result.hasMoreHere
            canFetchOlder = result.reachedDownloadedStart
        } catch {
            self.error = error
        }
    }
}

/// A commit in a list. Hold it for its hash or its info.
struct CommitButton: View {
    let commit: GitCommit
    let projectID: String
    let onTap: () -> Void
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        Button(action: onTap) {
            CommitRow(commit: commit).newDot(UnseenCommits.shared.contains(commit.id, in: projectID))
        }
            .foregroundStyle(.primary)
            .newDotInsets()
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
