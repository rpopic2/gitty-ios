import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The first screen: your projects, and Settings at the bottom. Tap one for its feed, swipe to delete it
/// (or its clone), hold and drag to reorder.
struct SideBarView: View {
    let onSelect: (String) -> Void
    /// Looking for the repository.
    let isAdding: Bool
    let onAdd: (RepoLink) async -> ProjectInfo?
    let onDelete: (String) -> Void
    let onSettings: () -> Void

    @State private var projects: [ProjectInfo] = []
    @State private var isChoosingSource = false
    @State private var isAddingProject = false
    @State private var newProjectAddress = ""
    /// Yours on GitHub: the owner, if none is typed. `nil`: signed out.
    @State private var login: String?
    @State private var isPickingFolder = false
    /// Asks first, on a mobile network.
    @State private var toClone: ProjectInfo?
    /// Asks first.
    @State private var toDelete: ProjectInfo?
    @State private var folderError: String?
    @Environment(ReviewDraft.self) private var review

    var body: some View {
        List {
            Section {
                ForEach(projects) { row($0) }
                    .onMove { from, to in
                        projects.move(fromOffsets: from, toOffset: to)
                        saveOrder()
                    }
                // A repository's link, or a folder on this device, read where it is.
                Button { isChoosingSource = true } label: {
                    HStack {
                        Label("Add Project", systemImage: "plus")
                        Spacer()
                        if isAdding { ProgressView() }
                    }
                }
                    .disabled(isAdding)
                    .confirmationDialog("Add Project", isPresented: $isChoosingSource) {
                        Button("Add Remote Repository") {
                            newProjectAddress = ""
                            Task {
                                login = await GitHubAuth.shared.login
                                isAddingProject = true
                            }
                        }
                        Button("Add Local Folder") { isPickingFolder = true }
                    }
            }
            .environment(\.defaultMinListRowHeight, 53)  // a fifth taller than a list's usual rows
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom, spacing: 0) { settingsButton }
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar(.hidden, for: .navigationBar)
        .task(id: ProjectListVersion.shared.value) {
            projects = await ProjectStore.shared.projects()
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): addLocalFolder(url)
            case .failure(let error): folderError = error.localizedDescription
            }
        }
        .confirmationDialog(toDelete.map { String(localized: "Delete “\($0.title)”?") } ?? "",
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                            titleVisibility: .visible, presenting: toDelete) { project in
            if hasAppClone(project) {
                Button("Delete Clone Only", role: .destructive) { deleteClone(of: project) }
            }
            Button("Delete Project", role: .destructive) { delete(project) }
        } message: { project in
            if CloneIndex.shared.record(forProject: project.id)?.isLocal == true {
                Text("Its stacks, review and reading positions are deleted. The folder and its files stay on this device.")
            } else if hasAppClone(project) {
                Text("Its files, stacks, review and reading positions are deleted. Delete Clone Only deletes just the files.")
            } else {
                Text("Its files, stacks, review and reading positions are deleted.")
            }
        }
        .confirmationDialog("Clone on a Mobile Network?",
                            isPresented: Binding(get: { toClone != nil }, set: { if !$0 { toClone = nil } }),
                            titleVisibility: .visible, presenting: toClone) { project in
            Button("Clone") { GitDownloads.shared.clone(project) }
        } message: { _ in
            Text("It downloads the whole project.")
        }
        .alert("Couldn’t Add Folder", isPresented: Binding(get: { folderError != nil },
                                                           set: { if !$0 { folderError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(folderError ?? "")
        }
        .alert("Add Remote Repository", isPresented: $isAddingProject) {
            TextField("owner/repository", text: $newProjectAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            let link = RepoLink.typed(newProjectAddress, owner: login)
            Button("Clone") { add(link, clones: true) }
                .keyboardShortcut(.defaultAction)
                .disabled(link == nil)
            Button("Add Without Cloning") { add(link, clones: false) }
                .disabled(link?.forge.hasWebAPI != true)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a GitHub repository, like apple/swift, or a link to one (or to a folder of one), or to a repository on Codeberg.\(login == nil ? "" : " For one of yours, just its name.")\n\nA clone has every file, so search finds everything, and it works offline.")
        }
    }

    private func row(_ project: ProjectInfo) -> some View {
        Button { onSelect(project.id) } label: {
            SideBarProjectRow(project: project) { clone(project) }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
        }
        .swipeActions {
            // Not `.destructive`: the row would go before it's confirmed.
            Button("Delete", systemImage: "trash") { toDelete = project }
                .tint(.red)
        }
        .accessibilityAction(named: "Move Up") { move(project, by: -1) }
        .accessibilityAction(named: "Move Down") { move(project, by: 1) }
    }

    /// Your own folder isn't the app's to delete.
    private func hasAppClone(_ project: ProjectInfo) -> Bool {
        CloneIndex.shared.record(forProject: project.id)?.isLocal == false
    }

    private var settingsButton: some View {
        Button { onSettings() } label: {
            Label("Settings", systemImage: "gearshape")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func move(_ project: ProjectInfo, by step: Int) {
        guard let from = projects.firstIndex(of: project) else { return }
        let to = from + step
        guard projects.indices.contains(to) else { return }
        projects.swapAt(from, to)
        saveOrder()
    }

    private func saveOrder() {
        let ids = projects.map(\.id)
        Task { await ProjectStore.shared.setOrder(ids) }
    }

    private func add(_ link: RepoLink?, clones: Bool) {
        guard let link else { return }
        Task {
            if let project = await onAdd(link), clones { clone(project) }
        }
    }

    private func clone(_ project: ProjectInfo) {
        guard CloneIndex.shared.record(forProject: project.id) == nil else { return }  // added before
        Task {
            if await NetworkCost.shared.isKnownCheap() { GitDownloads.shared.clone(project) } else { toClone = project }
        }
    }

    /// Read where it is, edits included.
    private func addLocalFolder(_ url: URL) {
        Task {
            do {
                let folder = try LocalFolderAccess.folder(picked: url)
                let project = await ProjectStore.shared.addLocal(folder)
                do {
                    try await CloneStore.shared.addLocal(project)
                    CloneChanges.shared.didChange(project.id)  // its branch is known
                } catch {
                    await ProjectStore.shared.remove(id: project.id)
                    throw error
                }
            } catch {
                folderError = error.localizedDescription
            }
        }
    }

    /// The project stays, its files downloading one by one again.
    private func deleteClone(of project: ProjectInfo) {
        GitDownloads.shared.cancel(projectID: project.id)  // a pull going on
        Task {
            let ref = await CloneStore.shared.record(forProject: project.id)?.ref.name
            await GitDownloads.shared.deleting(project.title) { await CloneStore.shared.delete(projectID: project.id) }
            if let ref { await ProjectStore.shared.cloneDeleted(on: ref, for: project.id) }
            CloneChanges.shared.didChange(project.id)
        }
    }

    /// With all that's kept about it.
    private func delete(_ project: ProjectInfo) {
        projects.removeAll { $0.id == project.id }
        GitDownloads.shared.cancel(projectID: project.id)  // a clone going on
        ProjectSizes.shared.forget(project.id)
        onDelete(project.id)
        // Another project may be a folder of the same repository: what's kept by file stays for it.
        let isShared = projects.contains { $0.filesPrefix == project.filesPrefix }
        let prefix = isShared ? nil : project.filesPrefix
        let bookmarks = ProjectBranches.bookmarksKey(of: project.id)
        let sharesBookmarks = projects.contains { ProjectBranches.bookmarksKey(of: $0.id) == bookmarks }
        Task {
            await GitDownloads.shared.deleting(project.title) { await CloneStore.shared.delete(projectID: project.id) }
            await ProjectStore.shared.remove(id: project.id)
            if let prefix {
                await DocumentStore.shared.deleteDownloads(under: prefix)
                CollapsedCodeStore.shared.forget(under: prefix)
            }
            ProjectSymbolIndex.deleteSaved(projectID: project.id)
            SetAsideStore.shared.removeAll(at: "project:" + project.id)
            review.delete(projectID: project.id)
            review.deleteShared(projectID: project.id)
            FeedIssues.deleteSaved(projectID: project.id)
            forgetObjects(of: project.id)
            if !sharesBookmarks { CloudSync.remove(bookmarks) }
            // Every other setting kept by project ends with its id.
            let defaults = UserDefaults.standard
            for key in defaults.dictionaryRepresentation().keys
            where key.hasSuffix(":" + project.id) || prefix.map({ key.hasPrefix("readingPosition:" + $0) }) == true {
                CloudSync.remove(key)
            }
        }
    }
}

/// At the end of a button's row that goes to another screen, as a navigation link has.
struct NavigationChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// Its icon, its name over whose it is, and the space it takes on this device, measured again only once
/// it's changed, or a button to clone it. Its own view, so only it redraws as they change.
private struct SideBarProjectRow: View {
    let project: ProjectInfo
    let onClone: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: project.symbolImage)
                .font(.body)
                .foregroundStyle(.tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: project.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !project.subtitle.isEmpty {
                    Text(verbatim: project.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if GitDownloads.shared.downloads[project.id] != nil {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Downloading")
            } else if ProjectBranches.of(project.id).clone == nil {
                Button(action: onClone) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle().inset(by: -5))  // easier to hit, but not by accident
                }
                .buttonStyle(.borderless)  // only the button, not the whole row
                .accessibilityLabel("Clone")
            } else if let bytes = ProjectSizes.shared.bytes[project.id], bytes > 0 {
                Text(bytes, format: .byteCount(style: .file))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(bytes.formatted(.byteCount(style: .file))) on this device")
            }
            NavigationChevron()
        }
        .task(id: ProjectSizes.shared.needsMeasuring(project.id)) {
            await ProjectSizes.shared.measure(project)
        }
    }
}
