import SwiftUI

/// Names used lately, newest first, on this device, by project: the branches you
/// checked out (`refs`), and what you searched it for (`searches`, shown before you type).
nonisolated struct RecentNamesStore: @unchecked Sendable {
    static let refs = RecentNamesStore(prefix: "recentRefs:")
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
    /// A blue dot in a row's margin, like Mail's unread one.
    /// - Parameter distance: from the dot's left side to the row's content (the dot is 8 wide).
    func newDot(_ isNew: Bool, distance: CGFloat = 14) -> some View {
        overlay(alignment: .leading) {
            if isNew {
                Image(systemName: "circle.fill")
                    .resizable()
                    .frame(width: 8, height: 8)
                    .foregroundStyle(.blue)
                    .offset(x: -distance)
                    .accessibilityLabel("New")
            }
        }
    }
}

/// Choosing a side of a comparison (a diff's info, `DiffInfoView`): a branch or tag, the checkout, or
/// a commit (typed as its hash). Searched as symbols are (`SymbolSearch.matchingNames`, the part
/// after the last `/` counting most), the ones used lately first, then the branches with
/// the newest commits (tags as they're listed). On a cloned project, each says
/// whether the clone has it (an iPhone) or not (a cloud).
struct BranchPicker: View {
    let branches: ProjectBranches
    let onChoose: @MainActor (GitSide) -> Void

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
            // Searching, the bar stays: hidden, the field moved up to the top
            // of the sheet, under its handle.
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
                    // Like Files' iCloud items: on this iPhone, or only on GitHub.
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
