import SwiftUI
import UIKit

/// A diff page's info (Show Info in its capsule's fan): the commit (its message, author, date and
/// hash), or the two sides compared; how many files and lines it changes; and its files. Tap a
/// file for its card, on top of the diff's page. A file's own info (its card's) is just the file.
struct DiffInfoView: View {
    let search: StackSearch
    /// A file tapped: its card opens (this closes).
    let onOpenFile: @MainActor (CodeSymbol) -> Void

    @State private var commit: GitCommit?
    @State private var totals: (added: Int, removed: Int)?
    /// Compare with Checked Out (a commit's).
    @State private var isComparing = false
    @Environment(\.dismiss) private var dismiss

    private var source: AlbumDiff.Source? { search.diff?.source }

    var body: some View {
        NavigationStack {
            List {
                switch source {
                case .commit(let id)?: commitSection(id: id)
                case .comparison(let base, let head, let mode)?:
                    comparisonSection(GitComparison(base: base, head: head, mode: mode))
                case nil: EmptyView()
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
            .navigationDestination(isPresented: $isComparing) {
                if case .commit(let id)? = source, let projectID = search.diffProjectID {
                    CompareView(projectID: projectID, base: .commit(id), head: .checkedOut)
                }
            }
        }
        // Once its files are listed: the commit, then the totals (each file's patch read).
        .task(id: search.diffProjectID) {
            await search.diffLoaded()
            if case .commit(let id)? = source, let projectID = search.diffProjectID {
                commit = try? await CloneStore.shared.commit(projectID: projectID, id: id)
            }
            totals = await search.lineTotals()
        }
    }

    // MARK: Sections

    /// The commit's whole message, who and when, its hash; Copy Hash and Compare with Checked Out.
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
            Button("Copy Hash", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = commit?.id ?? id
            }
            Button("Compare with Checked Out", systemImage: "arrow.left.arrow.right") { isComparing = true }
                .disabled(search.diffProjectID == nil)
        }
    }

    /// The two sides, and how they're compared; Copy Names ("main...feature").
    private func comparisonSection(_ comparison: GitComparison) -> some View {
        Section {
            HStack(spacing: 8) {
                Label(comparison.base.label, systemImage: comparison.base.systemImage)
                Image(systemName: "arrow.left")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("compared with")
                Label(comparison.head.label, systemImage: comparison.head.systemImage)
            }
            .font(.body.monospaced())
            .lineLimit(1)
            .truncationMode(.middle)
            Button("Copy Names", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = comparison.title
            }
        } header: {
            Text("Compared")
        } footer: {
            Text(comparison.mode == .sinceSplit
                 ? "What \(comparison.head.label) changed since it split off \(comparison.base.label), like a pull request."
                 : "Everything that differs between them, \(comparison.base.label)’s own changes since they split included.")
        }
    }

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
                } else {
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
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
            }
        }
    }
}
