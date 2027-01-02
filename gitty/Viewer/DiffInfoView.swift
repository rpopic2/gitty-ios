import SwiftUI
import UIKit

/// A diff page's info. A commit's: its message, author and date. A comparison's: its two sides and the
/// commits in between.
struct DiffInfoView: View {
    let diff: DiffModel

    @State private var commit: GitCommit?
    @State private var hasCopiedHash = false
    @State private var totals: (added: Int, removed: Int)?
    /// The commits in between.
    @State private var resolved: ResolvedComparison?
    /// Another diff, on top (this closes).
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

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
                                : Reference.linked(AttributedString(message), in: RepoLink.ofProject(diff.projectID)),
                            subtitle: commit.map { "\($0.author) · \($0.date.formatted(date: .abbreviated, time: .shortened))" } ?? "")
            }
        } numbers: {
            totalsLine
        } rows: {
            if case .commit(let id) = source {
                commitRows(id: id)
            } else {
                commitsRow
            }
        }
        // Each time the diff's read.
        .task(id: diff.version) {
            await diff.loaded()
            let projectID = diff.projectID
            totals = nil
            if case .commit(let id) = source {
                commit = try? await CloneStore.shared.commit(projectID: projectID, id: id)
            } else if let comparison {
                resolved = try? await CloneStore.shared.compare(comparison, projectID: projectID)
            }
            totals = await diff.lineTotals()
        }
    }

    // MARK: A commit

    @ViewBuilder
    private func commitRows(id: String) -> some View {
        InfoRow(title: "Copy Hash", systemImage: hasCopiedHash ? "checkmark" : "doc.on.doc", detail: String(id.prefix(7))) {
            UIPasteboard.general.string = commit?.id ?? id
            hasCopiedHash = true
        }
        InfoRow(title: "Compare with Checked Out", systemImage: "arrow.left.arrow.right", detail: nil) {
            diffRequests?.showComparison(GitComparison(base: .commit(id), head: .checkedOut))
        }
    }

    // MARK: A comparison

    private func sides(_ comparison: GitComparison) -> some View {
        HStack(spacing: 8) {
            sideLabel(comparison.base)
            Image(systemName: "arrow.left")
                .foregroundStyle(.secondary)
                .accessibilityLabel("compared with")
            sideLabel(comparison.head)
        }
    }

    private func sideLabel(_ side: GitSide) -> some View {
        Label(side.label, systemImage: side.systemImage)
            .font(.body.monospaced())
            .lineLimit(1)
            .truncationMode(.middle)
    }

    /// Folded: tap one for its own diff.
    @ViewBuilder
    private var commitsRow: some View {
        if let resolved, !resolved.commits.isEmpty {
            DisclosureGroup {
                ForEach(resolved.commits) { commit in
                    Button { diffRequests?.showCommit(commit, showsInfo: false) } label: {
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
}
