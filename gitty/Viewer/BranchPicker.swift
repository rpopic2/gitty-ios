import SwiftUI

/// Names used lately in each project, newest first: branches checked out, and searches.
nonisolated struct RecentNamesStore: @unchecked Sendable {
    static let refs = RecentNamesStore(prefix: "recentRefs:")
    /// For symbols; the others' are `FindKind.recent`.
    static let searches = RecentNamesStore(prefix: "recentSearches:")
    static let limit = 5

    private let defaults = UserDefaults.standard
    private let prefix: String

    init(prefix: String) {
        self.prefix = prefix
    }

    func names(for projectID: String) -> [String] {
        defaults.stringArray(forKey: prefix + projectID) ?? []
    }

    func add(_ name: String, for projectID: String) {
        let names = [name] + self.names(for: projectID).filter { $0 != name }
        defaults.set(Array(names.prefix(Self.limit)), forKey: prefix + projectID)
    }
}

extension View {
    /// Like Mail's unread one, left of the row's content. Its row has `newDotInsets`.
    func newDot(_ isNew: Bool) -> some View {
        overlay(alignment: .leading) {
            if isNew {
                Image(systemName: "circle.fill")
                    .resizable()
                    .frame(width: 8, height: 8)
                    .foregroundStyle(.blue)
                    .offset(x: -18)
                    .accessibilityLabel("New")
            }
        }
    }

    /// The dot, 8 wide, has 10 on both sides.
    func newDotInsets() -> some View {
        listRowInsets(EdgeInsets(top: 11, leading: 28, bottom: 11, trailing: 10))
    }
}

/// Chooses a side of a comparison: a branch or tag, the checkout, or a commit's hash. The ones used
/// lately come first, then the branches with the newest commits.
struct BranchPicker: View {
    let branches: ProjectBranches
    let onChoose: (GitSide) -> Void

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let refs = branches.refs {
                    list(refs)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Compare")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Branch, Tag or Commit Hash"))
            // Hidden, the field moved up under the sheet's handle.
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
    }

    private func list(_ refs: ProjectRefs) -> some View {
        let dates = self.branches.dates
        let newest = refs.branches.sorted { dates[$0] ?? .distantPast > dates[$1] ?? .distantPast }
        let branches = SymbolSearch.matchingNames(query, in: newest)
        let tags = SymbolSearch.matchingNames(query, in: refs.tags)
        let recent = RecentNamesStore.refs.names(for: self.branches.projectID)
        let recentShown = query.isEmpty ? recent.filter { refs.branches.contains($0) || refs.tags.contains($0) } : []
        return List {
            Section {
                if query.isEmpty { sideRow(.checkedOut) }
                if let hash = GitSide.commitHash(in: query) { sideRow(.commit(hash)) }
            }
            if !recentShown.isEmpty {
                Section("Recent") {
                    ForEach(recentShown, id: \.self) { name in
                        row(refs.branches.contains(name) ? .branch(name) : .tag(name))
                    }
                }
            }
            if !branches.isEmpty {
                Section("Branches") {
                    ForEach(branches, id: \.self) { row(.branch($0)) }
                }
            }
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags, id: \.self) { row(.tag($0)) }
                }
            }
            if branches.isEmpty && tags.isEmpty && !query.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            }
        }
    }

    private func sideRow(_ side: GitSide) -> some View {
        Button {
            dismiss()
            onChoose(side)
        } label: {
            Label(side == .checkedOut ? side.label : String(localized: "Commit \(side.label)"),
                  systemImage: side.systemImage)
                .foregroundStyle(.primary)
        }
    }

    private func row(_ ref: GitRef) -> some View {
        let name = ref.name
        let isCloned = branches.clone != nil
        let isDownloaded = !isCloned || branches.fetched.contains(name)
        return Button {
            dismiss()
            onChoose(GitSide(ref))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: GitSide(ref).systemImage)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.body.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if isCloned {
                    Image(systemName: isDownloaded ? "iphone" : "icloud.and.arrow.down")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(isDownloaded ? "Downloaded" : "Not downloaded")
                }
            }
            .opacity(isDownloaded ? 1 : 0.6)
            .contentShape(Rectangle())
        }
    }
}
