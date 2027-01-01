import SwiftUI
import UIKit

/// What a `BranchRow` does; `BranchDialogs` asks first.
@MainActor @Observable
final class BranchActions {
    let branches: ProjectBranches
    /// When Settings says to ask.
    fileprivate var toDownload: Request?
    fileprivate var toDelete: BranchDeletion?
    /// Being downloaded to open, unless the page is left.
    @ObservationIgnored fileprivate var opening: String?

    /// Its diff, or to check it out.
    fileprivate struct Request {
        let name: String
        let checksOut: Bool
    }

    init(branches: ProjectBranches) {
        self.branches = branches
    }

    /// With the default branch, downloading it first if needed.
    func showDiff(of name: String, in diffRequests: DiffRequests?) {
        ask(Request(name: name, checksOut: false), in: diffRequests)
    }

    fileprivate func ask(_ request: Request, in diffRequests: DiffRequests?) {
        if AutoUpdate.asksToDownload, !isHere(request) {
            toDownload = request
        } else {
            run(request, in: diffRequests)
        }
    }

    private func isHere(_ request: Request) -> Bool {
        request.checksOut ? branches.clone == nil || branches.fetched.contains(request.name)
                          : branches.missing(for: request.name) == nil
    }

    fileprivate func run(_ request: Request, in diffRequests: DiffRequests?) {
        let name = request.name
        let needsDownload = !isHere(request)
        if !request.checksOut { opening = name }
        Task {
            do {
                if request.checksOut {
                    try await branches.checkOut(name)
                } else {
                    if needsDownload { try await branches.download(name) }
                    // That page marks it read (`CodeScreen.showDiff`).
                    if opening == name { diffRequests?.showComparison(branches.comparison(for: name)) }
                }
            } catch is CancellationError {
            } catch {
                await GitDownloads.shared.failed(request.checksOut ? String(localized: "Couldn’t Check Out")
                                                                   : String(localized: "Couldn’t Download"), error)
            }
        }
    }
}

/// In a list of branches, like a mail in an inbox: swipe left to bookmark or delete it, right to mark it
/// read or unread, hold it to check it out.
struct BranchRow: View {
    let name: String
    let actions: BranchActions
    let onTap: () -> Void
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    private var branches: ProjectBranches { actions.branches }

    var body: some View {
        let isUnread = branches.unread.contains(name)
        let isBookmarked = branches.bookmarked.contains(name)
        Button(action: onTap) { label(isUnread: isUnread, isBookmarked: isBookmarked) }
            .accessibilityHint("Shows its diff with the default branch")
            // It has to be downloaded, but a pull is going on.
            .disabled(branches.missing(for: name) != nil && !GitDownloads.shared.canStartBranch(in: branches.projectID)
                || GitDownloads.shared.branches[branches.projectID] == name)  // or it'd start over
            .foregroundStyle(.primary)
            // The dot, 8 wide, has 10 on both sides.
            .listRowInsets(EdgeInsets(top: 11, leading: 28, bottom: 11, trailing: 10))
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
            .swipeActions(edge: .leading) {
                Button(isUnread ? "Read" : "Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge") {
                    if isUnread { branches.markRead([name]) } else { branches.markUnread(name) }
                }
                .tint(.blue)
            }
            .contextMenu {
                if branches.current == name {
                    Button("Checked Out", systemImage: "checkmark") {}.disabled(true)
                } else {
                    Button("Check Out", systemImage: "arrow.triangle.branch") {
                        actions.ask(.init(name: name, checksOut: true), in: diffRequests)
                    }
                    .disabled(GitDownloads.shared.active.contains(branches.projectID))
                }
                Button("Copy Branch Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = name }
                if !branches.unread.isEmpty {
                    Button("Mark All as Read", systemImage: "envelope.open") {
                        branches.markRead(Array(branches.unread))
                    }
                }
            }
    }

    private func label(isUnread: Bool, isBookmarked: Bool) -> some View {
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
        .newDot(isUnread, distance: 18)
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
            .confirmationDialog(actions.toDownload.map { String(localized: "“\($0.checksOut ? $0.name : branches.missing(for: $0.name) ?? $0.name)”’s latest commit isn’t downloaded") } ?? "",
                                isPresented: Binding(get: { actions.toDownload != nil }, set: { if !$0 { actions.toDownload = nil } }),
                                titleVisibility: .visible, presenting: actions.toDownload) { request in
                Button("Download") { actions.run(request, in: diffRequests) }
            } message: { request in
                Text(request.checksOut ? "Downloads it into the clone and checks it out."
                                       : "Downloads it into the clone and shows its diff. The project stays on the branch checked out.")
            }
            .modifier(DeleteBranchDialog(deletion: $actions.toDelete, branches: branches))
    }
}
