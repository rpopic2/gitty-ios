import SwiftUI
import UIKit

/// What a `BranchRow` does.
@MainActor @Observable
final class BranchActions {
    let branches: ProjectBranches
    /// When Settings says to ask.
    fileprivate var toDownload: String?
    fileprivate var toDelete: BranchDeletion?
    /// Being downloaded to open, unless the page is left.
    @ObservationIgnored fileprivate var opening: String?

    init(branches: ProjectBranches) {
        self.branches = branches
    }

    /// With the default branch, downloading it first if needed.
    func showDiff(of name: String, in diffRequests: DiffRequests?) {
        if AutoUpdate.asksToDownload, branches.missing(for: name) != nil {
            toDownload = name
        } else {
            run(name, in: diffRequests)
        }
    }

    fileprivate func run(_ name: String, in diffRequests: DiffRequests?) {
        opening = name
        Task {
            do {
                if branches.missing(for: name) != nil { try await branches.download(name) }
                if opening == name { diffRequests?.showComparison(branches.comparison(for: name)) }
            } catch is CancellationError {
            } catch {
                await GitDownloads.shared.failed(String(localized: "Couldn’t Download"), error)
            }
        }
    }
}

/// In a list of branches, like a mail in an inbox: swipe left to bookmark or delete it, hold
/// it to check it out.
struct BranchRow: View {
    let name: String
    let actions: BranchActions
    let onTap: () -> Void
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    private var branches: ProjectBranches { actions.branches }

    var body: some View {
        let isBookmarked = branches.bookmarked.contains(name)
        Button(action: onTap) { label(isBookmarked: isBookmarked) }
            .accessibilityHint("Shows its diff with the default branch")
            // It has to be downloaded, but a pull is going on.
            .disabled(branches.missing(for: name) != nil && !GitDownloads.shared.canStartBranch(in: branches.projectID)
                || GitDownloads.shared.branches[branches.projectID] == name)  // or it'd start over
            .foregroundStyle(.primary)
            .swipeActions(edge: .trailing) {
                Button(isBookmarked ? "Remove Bookmark" : "Bookmark", systemImage: isBookmarked ? "bookmark.slash" : "bookmark") {
                    branches.toggleBookmark(name)
                }
                .tint(.orange)
                if branches.canDelete(name) {
                    // Not `.destructive`: the row would go before it's confirmed.
                    Button("Delete", systemImage: "trash") {
                        Task { actions.toDelete = await branches.deletion(of: name) }
                    }
                    .tint(.red)
                }
            }
            .contextMenu {
                if branches.current == name {
                    Button("Checked Out", systemImage: "checkmark") {}.disabled(true)
                } else {
                    Button("Check Out", systemImage: "arrow.triangle.branch") {
                        branches.checkOut(name)
                    }
                    .disabled(GitDownloads.shared.active.contains(branches.projectID))
                }
                Button("Copy Branch Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = name }
            }
    }

    private func label(isBookmarked: Bool) -> some View {
        HStack(spacing: 3) {
            Text(verbatim: name)
                .font(.body.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            if branches.current == name {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Checked Out")
            }
            Spacer(minLength: 4)
            if isBookmarked {
                Image(systemName: "bookmark.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Bookmarked")
            }
            if branches.clone != nil, !branches.fetched.contains(name) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Not downloaded")
            }
            if branches.merged.contains(name) {
                Image(systemName: "arrow.triangle.merge")
                    .font(.footnote)
                    .foregroundStyle(.purple)
                    .accessibilityLabel("Merged")
            }
            if let date = branches.dates[name] {
                Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// For a page with `BranchRow`s.
struct BranchDialogs: ViewModifier {
    @Bindable var actions: BranchActions
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    private var branches: ProjectBranches { actions.branches }

    func body(content: Content) -> some View {
        content
            .onDisappear { actions.opening = nil }
            .confirmationDialog(actions.toDownload.map { String(localized: "“\(branches.missing(for: $0) ?? $0)”’s latest commit isn’t downloaded") } ?? "",
                                isPresented: Binding(get: { actions.toDownload != nil }, set: { if !$0 { actions.toDownload = nil } }),
                                titleVisibility: .visible, presenting: actions.toDownload) { name in
                Button("Download") { actions.run(name, in: diffRequests) }
            } message: { _ in
                Text("Downloads it into the clone and shows its diff. The project stays on the branch checked out.")
            }
            .modifier(DeleteBranchDialog(deletion: $actions.toDelete, branches: branches))
    }
}
