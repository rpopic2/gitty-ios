import SwiftUI
import UIKit

/// Project mode, and the start page: the project chosen in the sidebar (before any, how to get
/// one).
///
/// Equatable, so the screen around it can redraw (while Symbols scrolls, say) without its list
/// of every file in the project redrawing too: use `.equatable()`.
struct ProjectView: View, Equatable {
    /// The open project's id, or "" for none yet.
    let projectID: String
    /// The file on screen, marked in the list.
    let currentURL: URL?
    /// False while another mode covers it: it stays alive (and keeps its place) without
    /// loading anything, and catches up on saved files when it shows again.
    let isActive: Bool
    /// The album shown (marked among the project's albums).
    let currentAlbumID: UUID?
    let onOpenAlbum: @MainActor (UUID) -> Void
    let onShowProject: @MainActor () -> Void
    let onOpen: @MainActor (URL) -> Void

    // An explicit init (not the memberwise one) so passing in an existing `@MainActor` closure
    // doesn't warn about converting it to `@Sendable`.
    init(projectID: String, currentURL: URL? = nil, isActive: Bool = true,
         currentAlbumID: UUID? = nil,
         onOpenAlbum: @escaping @MainActor (UUID) -> Void = { _ in },
         onShowProject: @escaping @MainActor () -> Void = {},
         onOpen: @escaping @MainActor (URL) -> Void) {
        self.projectID = projectID
        self.currentURL = currentURL
        self.isActive = isActive
        self.currentAlbumID = currentAlbumID
        self.onOpenAlbum = onOpenAlbum
        self.onShowProject = onShowProject
        self.onOpen = onOpen
    }

    /// `onOpen` and `onOpenAlbum` aren't compared: what they do never changes.
    nonisolated static func == (lhs: ProjectView, rhs: ProjectView) -> Bool {
        lhs.projectID == rhs.projectID && lhs.currentURL == rhs.currentURL
            && lhs.isActive == rhs.isActive
            && lhs.currentAlbumID == rhs.currentAlbumID
    }

    var body: some View {
        Group {
            if projectID.isEmpty {
                NoProjectView()
            } else {
                ProjectFilesView(projectID: projectID, isActive: isActive,
                                 currentAlbumID: currentAlbumID, onOpenAlbum: onOpenAlbum,
                                 onShowProject: onShowProject, onOpen: onOpen)
                    .id(projectID)  // another project starts fresh
            }
        }
        // Out to the screen's edges (in landscape, under the notch): over the Code level, its
        // code showed in the strips beside it.
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

/// No project chosen yet: how to get one.
private struct NoProjectView: View {
    var body: some View {
        ContentUnavailableView(
            "Start with a Repository",
            systemImage: "folder.badge.plus",
            description: Text("Paste a link to a repository on GitHub or Codeberg into the bar below to open it as a project, like https://github.com/apple/swift. Folders on this device are added from the sidebar.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}
