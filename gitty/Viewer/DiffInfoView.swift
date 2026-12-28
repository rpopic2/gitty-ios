import SwiftUI
import UIKit

/// A diff page's info. A commit's: its message, author and date, or Fetch when it isn't here. A
/// comparison's: its two sides (tap one to change it, which changes the page under it), what's missing
/// to show it (Download), and the commits in between.
struct DiffInfoView: View {
    let diff: DiffModel
    /// It came up only for the download.
    var closesOnceDownloaded = false
    /// By itself, as Settings says not to ask: not again when it's cancelled or fails.
    @State private var downloadedAtOnce: DiffSpec.Source?

    @State private var commit: GitCommit?
    @State private var link: RepoLink?
    @State private var hasCopiedHash = false
    @State private var totals: (added: Int, removed: Int)?
    /// The commits in between.
    @State private var resolved: ResolvedComparison?
    @State private var choosing: Which?
    @State private var downloadError: String?
    @Environment(\.dismiss) private var dismiss
    /// Another diff, on top (this closes).
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    private enum Which: String, Identifiable {
        case base, head
        var id: String { rawValue }
    }

    private var source: DiffSpec.Source { diff.spec.source }

    private var comparison: GitComparison? {
        guard case .comparison(let base, let head) = source else { return nil }
        return GitComparison(base: base, head: head)
    }

    var body: some View {
        InfoSheet(title: comparison == nil ? "Commit" : "Comparison") {
            if let comparison {
                sides(comparison)
            } else {
                // The page's title until it's read.
                let message = commit?.message.trimmingCharacters(in: .whitespacesAndNewlines) ?? diff.query
                InfoSubject(title: message.isEmpty ? AttributedString(localized: "No message")
                                : Reference.linked(AttributedString(message), in: link),
                            subtitle: commit.map { "\($0.author) · \($0.date.formatted(date: .abbreviated, time: .shortened))" } ?? "")
            }
        } numbers: {
            totalsLine
        } rows: {
            problemRows
            if case .commit(let id) = source {
                commitRows(id: id)
            } else {
                commitsRow
            }
        }
        .sheet(item: $choosing) { which in
            if let comparison {
                BranchPicker(branches: ProjectBranches.of(diff.projectID),
                             onChoose: { side in
                                 var changed = comparison
                                 if which == .base { changed.base = side } else { changed.head = side }
                                 diff.compare(changed)
                             })
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        // Each time the diff's read.
        .task(id: diff.version) {
            await diff.loaded()
            if diff.needsDownload, !AutoUpdate.asksToDownload, source != downloadedAtOnce {
                downloadedAtOnce = source
                download()
            }
            let projectID = diff.projectID
            totals = nil
            if case .commit(let id) = source {
                link = await ProjectStore.shared.project(id: projectID)?.forgeLink
                commit = try? await CloneStore.shared.commit(projectID: projectID, id: id)
            } else if let comparison {
                resolved = try? await CloneStore.shared.compare(comparison, projectID: projectID)
            }
            totals = await diff.lineTotals()
        }
        .alert("Couldn’t Download", isPresented: Binding(get: { downloadError != nil }, set: { if !$0 { downloadError = nil } }),
               presenting: downloadError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    // MARK: A commit

    @ViewBuilder
    private func commitRows(id: String) -> some View {
        InfoRow(title: "Copy Hash", systemImage: hasCopiedHash ? "checkmark" : "doc.on.doc", detail: String(id.prefix(7))) {
            UIPasteboard.general.string = commit?.id ?? id
            hasCopiedHash = true
        }
        InfoRow(title: "Compare with Checked Out", systemImage: "arrow.left.arrow.right") {
            diffRequests?.showComparison(GitComparison(base: .commit(id), head: .checkedOut), showsInfo: true)
        }
    }

    // MARK: A comparison

    /// Tap one to change it; and Swap.
    private func sides(_ comparison: GitComparison) -> some View {
        HStack(spacing: 8) {
            sideButton(comparison.base, .base)
            Image(systemName: "arrow.left")
                .foregroundStyle(.secondary)
                .accessibilityLabel("compared with")
            sideButton(comparison.head, .head)
            Spacer(minLength: 4)
            Button("Swap", systemImage: "arrow.left.arrow.right") {
                diff.compare(GitComparison(base: comparison.head, head: comparison.base))
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    private func sideButton(_ side: GitSide, _ which: Which) -> some View {
        Button { choosing = which } label: {
            Label(side.label, systemImage: side.systemImage)
                .font(.body.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityHint(which == .base ? Text("Changes the base") : Text("Changes what’s compared"))
    }

    /// A side isn't downloaded, or where they split isn't; or the commit isn't.
    @ViewBuilder
    private var problemRows: some View {
        if diff.needsDownload {
            VStack(alignment: .leading, spacing: 4) {
                Text(diff.failure?.localizedDescription ?? "")
                Text(comparison == nil ? "Fetch downloads every branch’s new commits. The first time, it can be big."
                     : "Downloads what’s missing: the branches’ latest commits, and older history until where they split is found.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if GitDownloads.shared.active.contains(diff.projectID) {
                DownloadProgressRow(projectID: diff.projectID)
            } else {
                Button(comparison == nil ? "Fetch" : "Download", systemImage: "arrow.down.circle") { download() }
            }
        }
    }

    /// Folded: tap one for its own diff.
    @ViewBuilder
    private var commitsRow: some View {
        if let resolved, !resolved.commits.isEmpty {
            DisclosureGroup {
                ForEach(resolved.commits) { commit in
                    Button { diffRequests?.showCommit(commit) } label: {
                        CommitRow(commit: commit)
                    }
                    .foregroundStyle(.primary)
                }
            } label: {
                Text(resolved.hasMoreCommits
                     ? String(localized: "More than \(resolved.commits.count) commits")
                     : resolved.commits.count == 1 ? String(localized: "1 commit")
                     : String(localized: "\(resolved.commits.count) commits"))
            }
        }
    }

    // MARK: Any diff

    /// Nothing until there's a diff.
    @ViewBuilder
    private var totalsLine: some View {
        if diff.failure == nil {
            HStack(spacing: 8) {
                let count = diff.files.count
                Text(count == 1 ? String(localized: "1 file changed") : String(localized: "\(count) files changed"))
                if let totals {
                    Text(verbatim: "+\(totals.added)").foregroundStyle(.green)
                    Text(verbatim: "−\(totals.removed)").foregroundStyle(.red)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Loading

    /// Fetches what's missing (nothing is checked out); then the page reads the diff again.
    private func download() {
        let projectID = diff.projectID, source = source, comparison = comparison
        let title = comparison == nil ? String(localized: "Fetching…") : String(localized: "Downloading…")
        Task {
            do {
                try await GitDownloads.shared.run(projectID: projectID, title: title) { progress in
                    if let comparison {
                        try await CloneStore.shared.download(for: comparison, projectID: projectID, progress: progress)
                    } else if case .commit(let id) = source {
                        try await CloneStore.shared.fetchAll(projectID: projectID, progress: progress)
                        _ = try await CloneStore.shared.commit(projectID: projectID, id: id)
                    }
                }
                if closesOnceDownloaded { dismiss() }
            } catch is CancellationError {
            } catch CloneError.missingCommit(_) {
                downloadError = String(localized: "Fetched, but the commit isn’t there. It may be older than the downloaded history, or its branch was deleted.")
            } catch {
                downloadError = error.localizedDescription
            }
            diff.load()
        }
    }
}
