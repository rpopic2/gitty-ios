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

/// When each of a project's branches and tags was last found changed, for the most recent ones
/// first, and the commit each branch was read at: one that's elsewhere now is unread (a blue dot,
/// and in Branches).
nonisolated struct RefDatesStore: @unchecked Sendable {
    static let standard = RefDatesStore(defaults: .standard)

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Names, the most recent first (equally recent ones as listed): when each was found changed, or
    /// when its latest commit was made (`commitDates`, the known ones'), the later.
    func newestFirst(_ names: [String], commitDates: [String: Date], for projectID: String) -> [String] {
        let found = foundDates(for: projectID)
        let dates = names.map { max(found[$0] ?? 0, commitDates[$0]?.timeIntervalSince1970 ?? 0) }
        return names.indices
            .sorted { dates[$0] != dates[$1] ? dates[$0] > dates[$1] : $0 < $1 }
            .map { names[$0] }
    }

    /// When each was last found changed (0: not since the project's first list).
    private func foundDates(for projectID: String) -> [String: Double] {
        defaults.dictionary(forKey: key(projectID)) as? [String: Double] ?? [:]
    }

    /// The commit each branch was at.
    private func commits(for projectID: String) -> [String: String] {
        defaults.dictionary(forKey: commitsKey(projectID)) as? [String: String] ?? [:]
    }

    /// `refs` was listed: the ones that weren't before, or have moved to another commit, are dated
    /// now. The branch checked out counts as read (Pull's row tells its new commits).
    func note(_ refs: ProjectRefs, current: String?, for projectID: String) {
        let known = foundDates(for: projectID)
        let oldCommits = commits(for: projectID)
        let listed = refs.commits ?? [:]
        let now = Date.now.timeIntervalSince1970
        let dates = Dictionary((refs.branches + refs.tags).map { name -> (String, Double) in
            guard !known.isEmpty else { return (name, 0) }
            let isMoved = oldCommits[name] != nil && listed[name] != nil && oldCommits[name] != listed[name]
            return (name, isMoved ? now : known[name] ?? now)
        }, uniquingKeysWith: { first, _ in first })
        if dates != known { defaults.set(dates, forKey: key(projectID)) }
        if listed != oldCommits { defaults.set(listed, forKey: commitsKey(projectID)) }
        if let current { markRead([current], for: projectID) }
    }

    /// The branches not read since they last changed, as last listed.
    func unread(in refs: ProjectRefs, for projectID: String) -> Set<String> {
        let read = readCommits(for: projectID)
        return Set(refs.branches.filter { read[$0] != refs.commits?[$0] ?? "" })
    }

    /// Their diffs opened, or they were chosen, compared or checked out.
    func markRead(_ names: [String], for projectID: String) {
        let listed = commits(for: projectID)
        let old = readCommits(for: projectID)
        var read = old
        for name in names { read[name] = listed[name] ?? "" }
        if read != old { defaults.set(read, forKey: readKey(projectID)) }
    }

    func markUnread(_ name: String, for projectID: String) {
        var read = readCommits(for: projectID)
        read[name] = nil
        defaults.set(read, forKey: readKey(projectID))
    }

    /// The commit each branch was at when it was read ("" when the list had none).
    private func readCommits(for projectID: String) -> [String: String] {
        defaults.dictionary(forKey: readKey(projectID)) as? [String: String] ?? [:]
    }

    private func key(_ projectID: String) -> String { "refDates:" + projectID }
    private func commitsKey(_ projectID: String) -> String { "refCommits:" + projectID }
    private func readKey(_ projectID: String) -> String { "readRefs:" + projectID }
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
/// after the last `/` counting most), the ones used lately first, then the newest (made,
/// or with new commits: `RefDatesStore`). On a cloned project, each says
/// whether the clone has it (an iPhone) or not (a cloud).
struct BranchPicker: View {
    let projectID: String
    let refs: ProjectRefs?
    let recent: [String]
    /// A cloned project's downloaded branches and tags (`nil`: not cloned, all of them can be
    /// shown).
    let downloaded: Set<String>?
    let onChoose: @MainActor (GitSide) -> Void

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let refs {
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
        let branches = SymbolSearch.matchingNames(query, in: newestFirst(refs.branches))
        let tags = SymbolSearch.matchingNames(query, in: newestFirst(refs.tags))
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

    /// The most recent first. Searching ranks them, these first among equal matches.
    private func newestFirst(_ names: [String]) -> [String] {
        RefDatesStore.standard.newestFirst(names, commitDates: ProjectBranches.of(projectID).dates, for: projectID)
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
        let isDownloaded = downloaded?.contains(name) ?? true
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
                if downloaded != nil {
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
