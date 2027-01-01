import SwiftUI
import UIKit

/// In a list of branches, like a mail in an inbox: swipe left to bookmark or delete it, hold
/// it to check it out.
struct BranchRow: View {
    let name: String
    let branches: ProjectBranches
    /// Asked about first (`DeleteBranchDialog`).
    @Binding var toDelete: BranchDeletion?
    let onTap: () -> Void

    var body: some View {
        let isBookmarked = branches.bookmarked.contains(name)
        Button(action: onTap) { label(isBookmarked: isBookmarked) }
            .accessibilityHint("Shows its diff with the default branch")
            // Being downloaded: it'd start over.
            .disabled(GitDownloads.shared.downloads[branches.projectID]?.branch == name)
            .foregroundStyle(.primary)
            .swipeActions(edge: .trailing) {
                Button(isBookmarked ? "Remove Bookmark" : "Bookmark", systemImage: isBookmarked ? "bookmark.slash" : "bookmark") {
                    branches.toggleBookmark(name)
                }
                .tint(.orange)
                if branches.canDelete(name) {
                    // Not `.destructive`: the row would go before it's confirmed.
                    Button("Delete", systemImage: "trash") {
                        Task { toDelete = await branches.deletion(of: name) }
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
                    .disabled(GitDownloads.shared.downloads[branches.projectID] != nil)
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
