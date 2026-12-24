import SwiftUI
import UIKit

/// A diff page's info (Show Info in its capsule's fan; up at once over a comparison just chosen).
/// A commit's: its message, author, date and hash, and Compare with Checked Out. A comparison's:
/// its two sides (tap one to change it, or swap them) and how they're compared, what's missing
/// to show it (Download), and the commits in between. Then how many files and lines it changes,
/// and its files: tap one for its card, on top of the diff's page. Changing the comparison
/// changes the page under it. (A file's own info, its card's, is just the file.)
struct DiffInfoView: View {
    let search: StackSearch
    /// It came up to download what's missing without asking (Settings): it starts at once, and
    /// this closes when it's done.
    var downloadsAtOnce = false
    /// A file tapped: its card opens (this closes).
    let onOpenFile: @MainActor (CodeSymbol) -> Void

    @State private var commit: GitCommit?
    @State private var totals: (added: Int, removed: Int)?
    /// A comparison's commits in between (`head`'s that `base` doesn't have).
    @State private var resolved: ResolvedComparison?
    /// A comparison's side being chosen.
    @State private var choosing: Which?
    /// For the side picker: the branches and tags, and which the clone has (`nil`: not cloned,
    /// all of them on GitHub).
    @State private var refs: ProjectRefs?
    @State private var fetched: Set<String>?
    /// While downloading what's missing.
    @State private var progress: FetchProgress?
    @State private var downloadTask: Task<Void, Never>?
    @State private var downloadError: String?
    @Environment(\.dismiss) private var dismiss
    /// A commit in between, or Compare with Checked Out: its diff, on top (this closes).
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    private enum Which: String, Identifiable {
        case base, head
        var id: String { rawValue }
    }

    private var source: DiffSpec.Source? { search.diff?.source }

    private var comparison: GitComparison? {
        guard case .comparison(let base, let head, let mode)? = source else { return nil }
        return GitComparison(base: base, head: head, mode: mode)
    }

    var body: some View {
        NavigationStack {
            List {
                if case .commit(let id)? = source {
                    commitSection(id: id)
                } else if let comparison {
                    sidesSection(comparison)
                    problemSection
                    commitsSection
                }
                totalsSection
                filesSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle(search.query)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(item: $choosing) { which in
            if let comparison, let projectID = search.projectID {
                BranchPicker(projectID: projectID, refs: refs, current: nil,
                             recent: RecentNamesStore.refs.names(for: projectID), downloaded: fetched,
                             onChooseSide: { side in
                                 var changed = comparison
                                 if which == .base { changed.base = side } else { changed.head = side }
                                 search.compare(changed)
                             })
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        // Each time the diff's read (again, for another comparison): the commit, the commits in
        // between, then the totals (each file's patch read).
        .task(id: search.version) {
            await search.diffLoaded()
            guard let projectID = search.projectID else { return }
            totals = nil
            if case .commit(let id)? = source {
                commit = try? await CloneStore.shared.commit(projectID: projectID, id: id)
            } else if let comparison {
                resolved = try? await CloneStore.shared.compare(comparison, projectID: projectID)
            }
            totals = await search.lineTotals()
        }
        .task {
            if downloadsAtOnce, let comparison { download(comparison) }
            await loadRefs()
        }
        .alert("Couldn’t Download", isPresented: Binding(get: { downloadError != nil }, set: { if !$0 { downloadError = nil } }),
               presenting: downloadError) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }

    // MARK: A commit

    /// The commit's whole message, who and when, its hash (hold it to copy); Compare with
    /// Checked Out.
    private func commitSection(id: String) -> some View {
        Section("Commit") {
            if let commit {
                VStack(alignment: .leading, spacing: 6) {
                    let message = commit.message.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(message.isEmpty ? String(localized: "No message") : message)
                        .textSelection(.enabled)
                    Text("\(commit.author) · \(commit.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            Text(verbatim: commit?.id ?? id)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Button("Compare with Checked Out", systemImage: "arrow.left.arrow.right") {
                diffRequests?.showComparison(GitComparison(base: .commit(id), head: .checkedOut), showsInfo: true)
            }
        }
    }

    // MARK: A comparison

    /// The two sides (tap one to change it), Swap, and how they're compared.
    private func sidesSection(_ comparison: GitComparison) -> some View {
        Section {
            HStack(spacing: 8) {
                sideButton(comparison.base, .base)
                Image(systemName: "arrow.left")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("compared with")
                sideButton(comparison.head, .head)
                Spacer(minLength: 4)
                Button("Swap", systemImage: "arrow.left.arrow.right") {
                    search.compare(GitComparison(base: comparison.head, head: comparison.base, mode: comparison.mode))
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            Picker("Compare", selection: Binding(get: { comparison.mode }, set: { mode in
                var changed = comparison
                changed.mode = mode
                search.compare(changed)
            })) {
                Text("Since They Split").tag(GitComparison.Mode.sinceSplit)
                Text("Direct").tag(GitComparison.Mode.direct)
            }
            .pickerStyle(.segmented)
        } footer: {
            Text(comparison.mode == .sinceSplit
                 ? "What \(comparison.head.label) changed since it split off \(comparison.base.label), like a pull request."
                 : "Everything that differs between them, \(comparison.base.label)’s own changes since they split included.")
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

    /// A side the clone hasn't downloaded, or history too short to find where they split:
    /// Download fetches what's missing, then the page shows the diff.
    @ViewBuilder
    private var problemSection: some View {
        if let comparison, let error = search.diffFailure as? CloneError {
            switch error {
            case .notFetched, .historyTooShort:
                Section {
                    Text(error.localizedDescription)
                    if let progress {
                        HStack {
                            ProgressView()
                            Text(DownloadGuard.progressText(progress, estimate: nil))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            CancelDownloadButton { downloadTask?.cancel() }
                        }
                    } else {
                        Button("Download", systemImage: "arrow.down.circle") { download(comparison) }
                    }
                } footer: {
                    Text("Downloads what’s missing: the branches’ latest commits, and older history until where they split is found.")
                }
            default:
                EmptyView()
            }
        }
    }

    /// The commits in between, folded: tap one for its own diff.
    @ViewBuilder
    private var commitsSection: some View {
        if let resolved, !resolved.commits.isEmpty {
            Section {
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
    }

    // MARK: Any diff

    /// How many files, and lines added and removed across them.
    private var totalsSection: some View {
        Section {
            HStack(spacing: 12) {
                let count = search.diffFiles.count
                Text(count == 1 ? String(localized: "1 file changed") : String(localized: "\(count) files changed"))
                Spacer(minLength: 8)
                if let totals {
                    Text(verbatim: "+\(totals.added)").foregroundStyle(.green)
                    Text(verbatim: "−\(totals.removed)").foregroundStyle(.red)
                } else if search.diffFailure == nil {
                    ProgressView()
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
        }
    }

    /// Its files: tap one for its card.
    private var filesSection: some View {
        Section("Files") {
            ForEach(search.diffFiles) { file in
                Button {
                    onOpenFile(file)
                } label: {
                    HStack(spacing: 10) {
                        if let change = file.diff?.change {
                            Image(systemName: change.systemImage)
                                .foregroundStyle(change.tint)
                                .accessibilityLabel(Text(change.title))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            let path = file.diff?.path ?? file.name
                            Text(verbatim: (path as NSString).lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let oldPath = file.diff?.oldPath {
                                Text("from \(oldPath)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            } else {
                                let folder = (path as NSString).deletingLastPathComponent
                                if !folder.isEmpty {
                                    Text(verbatim: folder)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
            }
        }
    }

    // MARK: Loading

    private func loadRefs() async {
        guard let projectID = search.projectID else { return }
        // A clone's from the clone only; a Web project's from GitHub.
        if let clone = await CloneStore.shared.record(forProject: projectID) {
            refs = clone.remoteRefs
            fetched = await CloneStore.shared.fetchedRefs(projectID: projectID)
        } else {
            refs = try? await ProjectStore.shared.refs(for: projectID)
            fetched = nil
        }
    }

    /// Download: a side that isn't downloaded is fetched (not checked out), and older history
    /// until where they split; then the page reads the diff again.
    private func download(_ comparison: GitComparison) {
        guard let projectID = search.projectID else { return }
        progress = .start
        downloadTask = Task {
            do {
                try await FetchProgress.reporting(to: { if progress != nil { progress = $0 } }) {
                    try await CloneStore.shared.download(for: comparison, projectID: projectID, progress: $0)
                }
                if downloadsAtOnce { dismiss() }
            } catch {
                if !Task.isCancelled { downloadError = error.localizedDescription }
            }
            progress = nil
            CloneChanges.shared.didFetch(projectID)
            await loadRefs()
            search.reload()
        }
    }
}
