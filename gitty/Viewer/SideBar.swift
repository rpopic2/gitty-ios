import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The sidebar, the first screen: the open project's row, which opens your projects' sheet, Git
/// and its filter; Code; then its review; Settings at the bottom (the code font and options are there).
struct SideBarView: View {
    /// The open project's id, or "" for none.
    let selectedID: String
    /// Code: the project's, over the sidebar.
    let onShowCode: @MainActor () -> Void
    let onSelect: @MainActor (String) -> Void
    let onDelete: @MainActor (String) -> Void
    let onSettings: @MainActor () -> Void

    @State private var projects: [ProjectInfo] = []
    /// The projects' sheet (the project's row at the top of the sidebar).
    @State private var isChoosingProject = false
    @State private var refresh = ProjectRefresh()

    // An explicit init (not the memberwise one) so passing in an existing `@MainActor` closure
    // doesn't warn about converting it to `@Sendable`.
    init(selectedID: String, onShowCode: @escaping @MainActor () -> Void,
         onSelect: @escaping @MainActor (String) -> Void,
         onDelete: @escaping @MainActor (String) -> Void,
         onSettings: @escaping @MainActor () -> Void) {
        self.selectedID = selectedID
        self.onShowCode = onShowCode
        self.onSelect = onSelect
        self.onDelete = onDelete
        self.onSettings = onSettings
    }

    var body: some View {
        List {
            // The open project (its row opens the projects' sheet): Git, its filter, Code and its review.
            if !selectedID.isEmpty {
                ProjectSection(projectID: selectedID, project: selectedProject, pulledDown: refresh,
                               onShowCode: onShowCode) { isChoosingProject = true }
                    .id(selectedID)  // another project starts fresh
            } else {
                Section {
                    ProjectHeaderRow(project: nil) { isChoosingProject = true }
                }
                CodeSection(action: onShowCode)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .refreshable { await refresh.action?() }
        .sheet(isPresented: $isChoosingProject) {
            ProjectsSheet(projects: $projects, selectedID: selectedID,
                          onSelect: { id in
                              isChoosingProject = false
                              onSelect(id)
                          },
                          onDelete: onDelete)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { settingsButton }
        .background(Color(uiColor: .systemGroupedBackground))
        .gesture(RightEdgeSwipe(action: onShowCode))
        .toolbar(.hidden, for: .navigationBar)
        .task(id: ProjectListVersion.shared.value) {
            projects = await ProjectStore.shared.projects()
        }
    }

    /// The open project, for its row on top (`nil` until the list is read).
    private var selectedProject: ProjectInfo? {
        projects.first { $0.id == selectedID }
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
}

/// What pulling the sidebar down does: the open project's section sets it.
@MainActor
final class ProjectRefresh {
    var action: (@MainActor () async -> Void)?
}

/// A swipe from the right edge, as Safari's forward: `action` as it starts (it doesn't follow the
/// finger). The list's scrolling and its rows' swipes wait for it, and it fails at once anywhere else.
private struct RightEdgeSwipe: UIGestureRecognizerRepresentable {
    let action: @MainActor () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let swipe = UIScreenEdgePanGestureRecognizer()
        swipe.edges = .right
        swipe.delegate = context.coordinator
        return swipe
    }

    func handleUIGestureRecognizerAction(_ swipe: UIScreenEdgePanGestureRecognizer, context: Context) {
        if swipe.state == .began { action() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}

/// Code, a section of its own, larger than the other rows: on to the code.
struct CodeSection: View {
    let action: @MainActor () -> Void

    var body: some View {
        Section {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .foregroundStyle(.tint)
                        .frame(width: 32)
                        .accessibilityHidden(true)
                    Text("Code")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Shows the project’s code")
        }
        .environment(\.defaultMinListRowHeight, 72)
    }
}

/// The open project's row, at the top of the sidebar: its icon, name, where it's from, its branch and the
/// space it takes on this device (or Choose Project, with none open). Tap it for the projects'
/// sheet.
struct ProjectHeaderRow: View {
    let project: ProjectInfo?
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            ProjectLabel(symbolImage: project?.symbolImage ?? "folder",
                         title: project?.title ?? String(localized: "Choose Project"),
                         subtitle: project?.subtitle ?? "", bytes: project.flatMap { ProjectSizes.shared.bytes[$0.id] }) {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Chooses another project")
    }
}

/// A project, in the sidebar and in the projects' sheet: its icon, its name over whose it is, the
/// space it takes on this device, and `trailing`.
private struct ProjectLabel<Trailing: View>: View {
    let symbolImage: String
    let title: String
    let subtitle: String
    let bytes: Int64?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbolImage)
                .font(.body)
                .foregroundStyle(.tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let bytes, bytes > 0 {
                Text(bytes, format: .byteCount(style: .file))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(bytes.formatted(.byteCount(style: .file))) on this device")
            }
            trailing()
        }
    }
}

/// Your projects, from the sidebar's title: tap one to open it; swipe to delete it (or its
/// clone), hold and drag to reorder; Add Project.
private struct ProjectsSheet: View {
    @Binding var projects: [ProjectInfo]
    let selectedID: String
    let onSelect: @MainActor (String) -> Void
    let onDelete: @MainActor (String) -> Void

    /// Add Project's alert, and what's typed in it.
    @State private var isAddingProject = false
    @State private var newProjectAddress = ""
    /// Add Local Folder's picker, and why a folder couldn't be added.
    @State private var isPickingFolder = false
    /// Delete Clone swiped on a project: asks first.
    @State private var cloneToDelete: ProjectInfo?
    @State private var folderError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(projects) { project in
                        item(isSelected: isSelected(project.id)) { onSelect(project.id) } label: {
                            SideBarProjectRow(project: project)
                        }
                        .swipeActions {
                            Button(role: .destructive) { delete(project) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            // A clone downloaded here (your own folder isn't the app's to delete):
                            // its files go, the project stays.
                            if let record = CloneIndex.shared.record(forProject: project.id), !record.isLocal {
                                Button { cloneToDelete = project } label: {
                                    Label("Delete Clone", systemImage: "externaldrive.badge.minus")
                                }
                                .tint(.orange)
                            }
                        }
                        .accessibilityAction(named: "Move Up") { move(project, by: -1) }
                        .accessibilityAction(named: "Move Down") { move(project, by: 1) }
                    }
                    // Hold a project and drag it.
                    .onMove { from, to in
                        projects.move(fromOffsets: from, toOffset: to)
                        saveOrder()
                    }
                    // A repository's link (GitHub, Codeberg), or a folder on this device (in Files, or in Finder on a Mac): read
                    // where it is.
                    Menu {
                        Button("Paste Link", systemImage: "link") {
                            newProjectAddress = ""
                            isAddingProject = true
                        }
                        Button("Add Local Folder", systemImage: "folder.badge.plus") { isPickingFolder = true }
                    } label: {
                        Label("Add Project", systemImage: "plus")
                    }
                } footer: {
                    if projects.isEmpty {
                        Text("A project is a repository on GitHub or Codeberg, a folder of one on GitHub, or a folder on this device.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): addLocalFolder(url)
            case .failure(let error): folderError = error.localizedDescription
            }
        }
        .confirmationDialog("Delete the clone?",
                            isPresented: Binding(get: { cloneToDelete != nil }, set: { if !$0 { cloneToDelete = nil } }),
                            titleVisibility: .visible, presenting: cloneToDelete) { project in
            Button("Delete Clone", role: .destructive) { deleteClone(of: project) }
        } message: { _ in
            Text("Its files are removed from this device. They download one by one again when you open them.")
        }
        .alert("Couldn’t Add Folder", isPresented: Binding(get: { folderError != nil },
                                                           set: { if !$0 { folderError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(folderError ?? "")
        }
        .alert("Add Project", isPresented: $isAddingProject) {
            TextField("owner/repository", text: $newProjectAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Cancel", role: .cancel) {}
            Button("Add") { addProject() }
                .disabled(RepoLink.typed(newProjectAddress) == nil)
        } message: {
            Text("Enter a GitHub repository, like apple/swift, or a link to one (or to a folder of one), or to a repository on Codeberg.")
        }
    }

    /// VoiceOver's Move Up and Move Down.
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

    /// Adds the project typed in Add Project's alert, and opens it.
    private func addProject() {
        guard let link = RepoLink.typed(newProjectAddress) else { return }
        Task {
            let project = await ProjectStore.shared.add(link)
            projects = await ProjectStore.shared.projects()
            onSelect(project.id)
        }
    }

    /// Adds the folder picked as a project (read where it is, edits included), and opens it.
    private func addLocalFolder(_ url: URL) {
        Task {
            do {
                let folder = try LocalFolderAccess.folder(picked: url)
                let project = await ProjectStore.shared.add(local: folder)
                do {
                    try await CloneStore.shared.addLocal(project)
                } catch {
                    await ProjectStore.shared.remove(id: project.id)
                    throw error
                }
                projects = await ProjectStore.shared.projects()
                onSelect(project.id)
            } catch {
                folderError = error.localizedDescription
            }
        }
    }

    /// A project looks selected while it's open.
    private func isSelected(_ id: String) -> Bool {
        id == selectedID
    }

    /// A row that's tapped to choose it, gray while it's the open one.
    private func item<RowLabel: View>(isSelected: Bool, action: @escaping @MainActor () -> Void,
                                      @ViewBuilder label: () -> RowLabel) -> some View {
        return Button { action() } label: {
            label()
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .listRowBackground(isSelected
            ? Color(uiColor: .systemGray4)
            : Color(uiColor: .secondarySystemGroupedBackground))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Deletes the project's clone: it stays, its files downloading one by one again.
    private func deleteClone(of project: ProjectInfo) {
        GitDownloads.shared.cancel(projectID: project.id)  // a pull going on
        Task {
            await CloneStore.shared.delete(projectID: project.id)
            CloneChanges.shared.didDeleteClone(project.id)
        }
    }

    /// Removes the project from the list, with its clone or the files downloaded one by one (of
    /// every branch).
    private func delete(_ project: ProjectInfo) {
        projects.removeAll { $0.id == project.id }
        GitDownloads.shared.cancel(projectID: project.id)  // a clone going on
        ProjectFilterStore.standard.remove(for: project.id)
        ProjectSizes.shared.forget(project.id)
        onDelete(project.id)
        Task {
            await CloneStore.shared.delete(projectID: project.id)
            await ProjectStore.shared.remove(id: project.id)
            if let link = project.webLink {
                await DocumentStore.shared.deleteDownloads(under: "https://raw.githubusercontent.com/\(link.owner)/\(link.repo)/")
            }
            ProjectSymbolIndex.deleteSaved(projectID: project.id)
        }
    }
}

/// A project in the sheet, as large as the sidebar's: owner · branch (and folder) under its name.
/// Its size is measured again only once it's changed.
private struct SideBarProjectRow: View {
    let project: ProjectInfo
    /// Cloning or pulling, perhaps while another project shows. Read here, so only the row
    /// redraws when it changes, not the whole sidebar.
    private var isDownloading: Bool { GitDownloads.shared.active.contains(project.id) }

    var body: some View {
        ProjectLabel(symbolImage: project.symbolImage, title: project.title,
                     subtitle: project.subtitle,
                     bytes: isDownloading ? nil : ProjectSizes.shared.bytes[project.id]) {
            if isDownloading {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Downloading")
            }
        }
        .task(id: ProjectSizes.shared.needsMeasuring(project.id)) {
            await ProjectSizes.shared.measure(project)
        }
    }
}
