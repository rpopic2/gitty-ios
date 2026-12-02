import SwiftUI
import UIKit

/// Naming a new album (or renaming one), in an alert over the whole app: it's asked for from
/// menus anywhere, the pager's text menu included.
@MainActor @Observable
final class AlbumNaming {
    var isPresented = false
    var name = ""
    /// The album being renamed; `nil` for a new one.
    private(set) var renamingID: UUID?
    private(set) var projectID = ""
    /// What goes into the new album.
    private(set) var items: [AlbumItem] = []
    /// Show the new album once it's made (made from the sidebar).
    private(set) var opensAlbum = false
    /// The sheet that asks instead of the app (`AlbumNamingAlert.host`), while it's up: the
    /// app's alert can't show over a sheet, and trying closed the sheet.
    var host: String?

    var title: LocalizedStringKey { renamingID == nil ? "New Album" : "Rename Album" }

    /// A diff to show (Show Diff, in a commit's or a comparison's files), named after them: the
    /// Code level opens it as a page of its stack (then sets this back to `nil`).
    private(set) var diffToShow: DiffToShow?
    /// Goes up with each one shown: the project's sheets the diff was chosen in close.
    private(set) var madeDiffAlbumCount = 0

    struct DiffToShow: Identifiable {
        let id = UUID()
        let name: String
        let diff: AlbumDiff
        /// A file to open its card at, on top of the diff's page (its path in the repository).
        var path: String? = nil
        /// Where in that file (1-based, in the diff's newer version): its change on screen.
        var line: Int? = nil
        /// Its info comes up over it (a comparison just chosen: its sides and way of comparing
        /// can be changed there).
        var showsInfo = false
    }

    func showDiff(named name: String, diff: AlbumDiff, path: String? = nil, line: Int? = nil,
                  showsInfo: Bool = false) {
        diffToShow = DiffToShow(name: name, diff: diff, path: path, line: line, showsInfo: showsInfo)
        madeDiffAlbumCount += 1
    }

    /// A comparison's diff, as a page of the stack, its info up (where it can be changed).
    func showComparison(_ comparison: GitComparison) {
        let source = AlbumDiff.Source.comparison(base: comparison.base, head: comparison.head, mode: comparison.mode)
        showDiff(named: AlbumDiff.name(for: source), diff: AlbumDiff(source: source), showsInfo: true)
    }

    /// A commit's changes, as a page of the stack (a file's card on top, at a line, if given).
    func showCommit(_ commit: GitCommit, path: String? = nil, line: Int? = nil) {
        let source = AlbumDiff.Source.commit(commit.id)
        showDiff(named: AlbumDiff.name(for: source, commitSummary: commit.summary),
                 diff: AlbumDiff(source: source), path: path, line: line)
    }

    func didShowDiff() {
        diffToShow = nil
    }

    /// New Album: made at once with `items` in it, named after them (`AlbumStore.name(for:in:)`),
    /// without asking for a name (rename it on the albums page). `opensAlbum`: shown at the
    /// Code level then (`albumToShow`).
    @discardableResult
    func begin(in place: AlbumMenuContext, items: [AlbumItem] = [], opensAlbum: Bool = false) -> Album? {
        guard !place.projectID.isEmpty else { return nil }
        let album = AlbumStore.shared.createNamedAfter(items, in: place)
        if opensAlbum { albumToShow = album }
        return album
    }

    /// A new album to show at the Code level (the app shows it, then sets this back to `nil`).
    private(set) var albumToShow: Album?

    func didShowAlbum() {
        albumToShow = nil
    }

    func beginRenaming(_ album: Album) {
        renamingID = album.id
        projectID = album.projectID
        items = []
        opensAlbum = false
        name = album.name
        isPresented = true
    }

    /// Save: renames, or makes the album. Returns a new album that should be shown.
    func commit(in store: AlbumStore = .shared) -> Album? {
        defer {
            items = []
            renamingID = nil
        }
        if let renamingID {
            store.rename(renamingID, to: name)
            return nil
        }
        guard !projectID.isEmpty else { return nil }
        let album = store.create(named: name, projectID: projectID, items: items)
        return opensAlbum ? album : nil
    }
}

/// The alert `AlbumNaming` asks with.
struct AlbumNamingAlert: ViewModifier {
    @Bindable var naming: AlbumNaming
    /// Which alert this is: the app's (`nil`), or a sheet's (`AlbumNaming.host`). Only the one
    /// that matches shows.
    var host: String? = nil
    let onCreated: @MainActor (Album) -> Void

    private var isPresented: Binding<Bool> {
        Binding(get: { naming.isPresented && naming.host == host },
                set: { naming.isPresented = $0 })
    }

    func body(content: Content) -> some View {
        content.alert(naming.title, isPresented: isPresented) {
            TextField("Title", text: $naming.name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let album = naming.commit() { onCreated(album) }
            }
        } message: {
            if naming.renamingID == nil { Text("Enter a name for this album.") }
        }
    }
}

/// What the menus of a list need for albums: the project the list is of, and the album it
/// shows (if it shows one).
nonisolated struct AlbumMenuContext: Equatable, Sendable {
    let projectID: String
    let shownAlbumID: UUID?
    /// Where the project's files are (its address prefix), and its name: a new album made of a
    /// folder's files is named after the folder (`AlbumStore.name(for:in:)`).
    var scope = ""
    var projectTitle = ""
}

/// New Album and the project's albums (with a checkmark at the albums that have it already:
/// choosing one of those takes it out), and in an album, "Remove from Album". For an Add to
/// Album button's menu.
struct AlbumMenuItems: View {
    let items: [AlbumItem]
    let context: AlbumMenuContext
    /// After adding to an album (or making one): which.
    var onAdd: (@MainActor (UUID) -> Void)? = nil

    @Environment(AlbumNaming.self) private var naming: AlbumNaming?

    private var store: AlbumStore { .shared }

    var body: some View {
        if let album = store.album(id: context.shownAlbumID) {
            removeButton(album)
        }
        Button("New Album", systemImage: "plus") {
            if let album = naming?.begin(in: context, items: items) { onAdd?(album.id) }
        }
        .disabled(items.isEmpty)
        Section {
            ForEach(store.albums(inProject: context.projectID)) { album in
                let hasAll = !items.isEmpty && items.allSatisfy { album.contains($0) }
                Button {
                    if hasAll {
                        store.remove(items, from: album.id)
                    } else {
                        store.add(items, to: album.id)
                        onAdd?(album.id)
                    }
                } label: {
                    if hasAll { Label(album.name, systemImage: "checkmark") } else { Text(album.name) }
                }
                .disabled(items.isEmpty)
            }
        }
    }

    /// Takes it out of the album on screen; a symbol that's there through its whole file takes
    /// the file out (the button says so).
    @ViewBuilder
    private func removeButton(_ album: Album) -> some View {
        let direct = items.filter { album.contains($0) }
        if !direct.isEmpty {
            Button("Remove from Album", systemImage: "minus.circle", role: .destructive) {
                store.remove(direct, from: album.id)
            }
        } else if items.count == 1, let file = items.first?.file, album.containsFile(file) {
            Button("Remove \(file.displayFileName) from Album", systemImage: "minus.circle", role: .destructive) {
                store.remove([.file(file)], from: album.id)
            }
        }
    }
}

/// `AlbumMenuItems` for UIKit's touch-and-hold menus (the Code level's table): Remove from
/// Album in the album shown, then Add to Album, with New Album and the project's albums (a
/// checkmark at those that have it all already: choosing one takes it out). Made when the menu
/// opens, so the albums are as they are then.
enum AlbumUIMenu {
    /// - Parameter download: a file to download first, so its symbols can be listed.
    @MainActor
    static func elements(for items: [AlbumItem], context: AlbumMenuContext, download: URL? = nil,
                         naming: AlbumNaming?) -> [UIMenuElement] {
        guard !items.isEmpty else { return [] }
        let store = AlbumStore.shared
        var result: [UIMenuElement] = []
        if let album = store.album(id: context.shownAlbumID) {
            let direct = items.filter { album.contains($0) }
            if !direct.isEmpty {
                result.append(UIAction(title: String(localized: "Remove from Album"), image: UIImage(systemName: "minus.circle"),
                                       attributes: .destructive) { _ in store.remove(direct, from: album.id) })
            } else if items.count == 1, let file = items.first?.file, album.containsFile(file) {
                result.append(UIAction(title: String(localized: "Remove \(file.displayFileName) from Album"),
                                       image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in
                    store.remove([.file(file)], from: album.id)
                })
            }
        }
        let new = UIAction(title: String(localized: "New Album"), image: UIImage(systemName: "plus")) { _ in
            startDownload(download)
            naming?.begin(in: context, items: items)
        }
        let albums = store.albums(inProject: context.projectID).map { album in
            let hasAll = items.allSatisfy { album.contains($0) }
            return UIAction(title: album.name, state: hasAll ? .on : .off) { _ in
                if hasAll {
                    store.remove(items, from: album.id)
                } else {
                    startDownload(download)
                    store.add(items, to: album.id)
                }
            }
        }
        result.append(UIMenu(title: String(localized: "Add to Album"), image: UIImage(systemName: "rectangle.stack.badge.plus"),
                             children: [new] + (albums.isEmpty ? [] : [UIMenu(options: .displayInline, children: albums)])))
        return result
    }

    @MainActor
    private static func startDownload(_ file: URL?) {
        guard let file else { return }
        Task {
            if await DocumentStore.shared.cached(file) == nil,
               (try? await DocumentStore.shared.fetch(file)) != nil {
                AlbumStore.shared.fileDownloaded()
            }
        }
    }
}

/// The text menu's "Add to Album" on a page, for the selected lines (UIKit's edit menu).
enum AlbumTextMenu {
    @MainActor
    static func menu(for item: AlbumItem, context: AlbumMenuContext, store: AlbumStore = .shared,
                     naming: AlbumNaming?) -> UIMenu {
        let new = UIAction(title: String(localized: "New Album"), image: UIImage(systemName: "plus")) { _ in
            naming?.begin(in: context, items: [item])
        }
        let albums = store.albums(inProject: context.projectID).map { album in
            let has = album.contains(item)
            return UIAction(title: album.name, state: has ? .on : .off) { _ in
                if has { store.remove([item], from: album.id) } else { store.add([item], to: album.id) }
            }
        }
        return UIMenu(title: String(localized: "Add to Album"), image: UIImage(systemName: "rectangle.stack.badge.plus"),
                      children: [new] + (albums.isEmpty ? [] : [UIMenu(options: .displayInline, children: albums)]))
    }
}
