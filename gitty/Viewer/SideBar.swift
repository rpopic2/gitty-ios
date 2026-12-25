import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The first screen: the open project, Code, its review, and Settings at the bottom.
struct SideBarView: View {
    let selectedID: String
    /// `nil`: no project.
    let onShowCode: (@MainActor () -> Void)?
    let onSelect: @MainActor (String) -> Void
    let onDelete: @MainActor (String) -> Void
    let onSettings: @MainActor () -> Void

    @State private var projects: [ProjectInfo] = []
    /// From the project's row.
    @State private var isChoosingProject = false
    @State private var refresh = ProjectRefresh()

    // Not the memberwise one, which warns about converting a `@MainActor` closure to `@Sendable`.
    init(selectedID: String, onShowCode: (@MainActor () -> Void)?,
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
            // Its row, Git, its filter, Code and its review.
            if !selectedID.isEmpty {
                ProjectSection(projectID: selectedID, project: selectedProject, pulledDown: refresh,
                               onShowCode: onShowCode) { isChoosingProject = true }
                    .id(selectedID)  // another project starts fresh
            } else {
                Section {
                    ProjectHeaderRow(project: nil) { isChoosingProject = true }
                }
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

    /// `nil` until the list is read.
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

/// What pulling the sidebar down does, set by the open project's section.
@MainActor
final class ProjectRefresh {
    var action: (@MainActor () async -> Void)?
}

/// As Safari's forward: `action` runs as it starts (it doesn't follow the finger). The list's scrolling
/// and its rows' swipes wait for it, and it fails at once anywhere else.
private struct RightEdgeSwipe: UIGestureRecognizerRepresentable {
    let action: (@MainActor () -> Void)?

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let swipe = UIScreenEdgePanGestureRecognizer()
        swipe.edges = .right
        swipe.delegate = context.coordinator
        return swipe
    }

    func handleUIGestureRecognizerAction(_ swipe: UIScreenEdgePanGestureRecognizer, context: Context) {
        if swipe.state == .began { action?() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}

/// As tall as the project's row.
struct CodeSection: View {
    let action: @MainActor () -> Void

    var body: some View {
        Section {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .foregroundStyle(.tint)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text("Code")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Shows the project’s code")
        }
        .environment(\.defaultMinListRowHeight, 53)  // the project's row's (`ProjectSection`)
    }
}

/// The open project's row (or Choose Project, with none open). Tap it for the projects' sheet.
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

/// Its icon, its name over whose it is, the space it takes on this device, and `trailing`.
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

/// Your projects: tap one to open it, swipe to delete it (or its clone), hold and drag to reorder.
private struct ProjectsSheet: View {
    @Binding var projects: [ProjectInfo]
    let selectedID: String
    let onSelect: @MainActor (String) -> Void
    let onDelete: @MainActor (String) -> Void

    @State private var isAddingProject = false
    @State private var newProjectAddress = ""
    @State private var isPickingFolder = false
    /// Asks first.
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
                            // Your own folder isn't the app's to delete.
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
                    .onMove { from, to in
                        projects.move(fromOffsets: from, toOffset: to)
                        saveOrder()
                    }
                    // A repository's link, or a folder on this device, read where it is.
                    Menu {
                        Button("Paste Link", systemImage: "link") {
                            newProjectAddress = ""
                            isAddingProject = true
                        }
                        Button("Add Local Folder", systemImage: "folder.badge.plus") { isPickingFolder = true }
                    } label: {
                        Label("Add Project", systemImage: "plus")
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

    private func addProject() {
        guard let link = RepoLink.typed(newProjectAddress) else { return }
        Task {
            let project = await ProjectStore.shared.add(link)
            projects = await ProjectStore.shared.projects()
            onSelect(project.id)
        }
    }

    /// Read where it is, edits included.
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

    /// While it's open.
    private func isSelected(_ id: String) -> Bool {
        id == selectedID
    }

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

    /// The project stays, its files downloading one by one again.
    private func deleteClone(of project: ProjectInfo) {
        GitDownloads.shared.cancel(projectID: project.id)  // a pull going on
        Task {
            await CloneStore.shared.delete(projectID: project.id)
            CloneChanges.shared.didChange(project.id)
        }
    }

    /// With its clone or downloaded files, of every branch.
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

/// Its size is measured again only once it's changed.
private struct SideBarProjectRow: View {
    let project: ProjectInfo
    /// Read here, so only the row redraws when it changes, not the whole sidebar.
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
