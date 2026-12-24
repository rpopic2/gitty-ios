import SwiftUI

/// Names used lately, newest first, on this device, by project: the branches and tags you
/// switched it to (`refs`), and what you searched it for (`searches`, shown before you type).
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

/// What each of a project's branches and tags was when the picker last showed, so the ones with
/// something new since (just made, or a branch with new commits) come first, with a blue dot.
nonisolated struct RefDatesStore: @unchecked Sendable {
    static let standard = RefDatesStore(defaults: .standard)

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// When each was last found new. The first list's are all the same.
    func dates(for projectID: String) -> [String: Double] {
        defaults.dictionary(forKey: key(projectID)) as? [String: Double] ?? [:]
    }

    /// The commit each branch was at.
    private func commits(for projectID: String) -> [String: String] {
        defaults.dictionary(forKey: commitsKey(projectID)) as? [String: String] ?? [:]
    }

    /// The ones in `refs` that weren't listed before, or have moved to another commit (not the
    /// branch checked out: Pull's row tells its new commits). None in a project's first list.
    private func found(in refs: ProjectRefs, current: String?, projectID: String) -> [String] {
        let known = dates(for: projectID)
        guard !known.isEmpty else { return [] }
        let commits = commits(for: projectID)
        return (refs.branches + refs.tags).filter { name in
            if known[name] == nil { return true }
            guard name != current, let old = commits[name], let new = refs.commits?[name] else { return false }
            return old != new
        }
    }

    /// The picker shows `refs`: the ones found new dated now, the ones gone forgotten.
    func note(_ refs: ProjectRefs, current: String?, for projectID: String) {
        let found = found(in: refs, current: current, projectID: projectID)
        let new = Set(found)
        let known = dates(for: projectID)
        let now = Date.now.timeIntervalSince1970
        let dates = Dictionary((refs.branches + refs.tags).map { ($0, new.contains($0) ? now : known[$0] ?? now) },
                               uniquingKeysWith: { first, _ in first })
        if dates != known { defaults.set(dates, forKey: key(projectID)) }
        if let commits = refs.commits { defaults.set(commits, forKey: commitsKey(projectID)) }
        if !found.isEmpty { defaults.set(found, forKey: newKey(projectID)) }
    }

    /// Whether a list just read has something new that the picker hasn't shown: a dot on the
    /// branch row. The project's first list is what later ones are compared with.
    func hasNew(_ refs: ProjectRefs, current: String?, for projectID: String) -> Bool {
        if dates(for: projectID).isEmpty {
            note(refs, current: current, for: projectID)
        } else if let commits = refs.commits, self.commits(for: projectID).isEmpty {
            defaults.set(commits, forKey: commitsKey(projectID))
        }
        return !found(in: refs, current: current, projectID: projectID).isEmpty
    }

    /// The ones the last list to have any new brought, not opened yet: a blue dot.
    func newNames(for projectID: String) -> Set<String> {
        Set(defaults.stringArray(forKey: newKey(projectID)) ?? [])
    }

    /// Chosen, pulled or compared: not new any more.
    func markOpened(_ name: String, for projectID: String) {
        defaults.set(newNames(for: projectID).subtracting([name]).sorted(), forKey: newKey(projectID))
    }

    /// Pulled, perhaps past the commit last listed: the next list isn't new for being there.
    func markPulled(_ name: String, to commit: String, for projectID: String) {
        var commits = commits(for: projectID)
        commits[name] = commit
        defaults.set(commits, forKey: commitsKey(projectID))
        markOpened(name, for: projectID)
    }

    private func key(_ projectID: String) -> String { "refDates:" + projectID }
    private func commitsKey(_ projectID: String) -> String { "refCommits:" + projectID }
    private func newKey(_ projectID: String) -> String { "newRefs:" + projectID }
}

extension View {
    /// A blue dot in a row's margin, like Mail's unread one.
    func newDot(_ isNew: Bool) -> some View {
        overlay(alignment: .leading) {
            if isNew {
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.blue)
                    .offset(x: -12)
                    .accessibilityLabel("New")
            }
        }
    }
}

/// Choosing a branch or tag: searched as symbols are (`SymbolSearch.matchingNames`, the part
/// after the last `/` counting most), the ones used lately first, then the newest (made,
/// or with new commits: `RefDatesStore`). On a cloned project, each says
/// whether the clone has it (an iPhone) or not (a cloud: choosing one asks to pull it).
struct BranchPicker: View {
    let projectID: String
    let refs: ProjectRefs?
    let current: String?
    let recent: [String]
    /// A cloned project's downloaded branches and tags (`nil`: not cloned, all of them can be
    /// shown).
    let downloaded: Set<String>?
    /// A branch or tag other than the current one chosen.
    var onChoose: @MainActor (GitRef) -> Void = { _ in }
    /// Choosing a comparison's side instead (a diff's info, `DiffInfoView`): the checkout and commits (typed
    /// as hashes) can be chosen too.
    var onChooseSide: (@MainActor (GitSide) -> Void)? = nil
    /// Choosing a side: the checkout is offered too (not when it's what's compared against).
    var offersCheckedOut = true
    /// Instead of "Branches and Tags" (or "Compare", choosing a side).
    var title: LocalizedStringKey? = nil
    /// Touch and hold a branch or tag: Compare with Checked Out (`nil`: not offered).
    var onCompare: (@MainActor (GitRef) -> Void)? = nil
    /// Choosing one the clone hasn't downloaded: asked right here (Pull downloads it and shows
    /// it), instead of once the picker has gone. `nil`: `onChoose` decides.
    var onPull: (@MainActor (GitRef) -> Void)? = nil
    /// Refresh, top right: the remote's branches and tags listed again (the ones it doesn't have
    /// any more go). Returns why it failed, or `nil`.
    var onRefresh: (@MainActor () async -> String?)? = nil

    @State private var query = ""
    /// A branch or tag that isn't downloaded, chosen: Pull it?
    @State private var toPull: GitRef?
    @State private var isRefreshing = false
    @State private var refreshError: String?
    /// When each was last found new (`RefDatesStore`), noted as the list comes and changes.
    @State private var dates: [String: Double]?
    /// The ones with a blue dot, noted then too.
    @State private var newNames: Set<String> = []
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
            .navigationTitle(title ?? (onChooseSide == nil ? "Branches and Tags" : "Compare"))
            .confirmationDialog(toPull.map { String(localized: "“\($0.name)” isn’t downloaded") } ?? "",
                                isPresented: Binding(get: { toPull != nil }, set: { if !$0 { toPull = nil } }),
                                titleVisibility: .visible, presenting: toPull) { ref in
                Button("Pull \(ref.name)") {
                    close(choosing: ref)
                    onPull?(ref)
                }
            } message: { _ in
                Text("Pull downloads its latest commit into the clone and shows its files.")
            }
            .alert("Couldn’t Refresh", isPresented: Binding(get: { refreshError != nil }, set: { if !$0 { refreshError = nil } }),
                   presenting: refreshError) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
            .navigationBarTitleDisplayMode(.inline)
            // A refresh's new branches and tags, dated now: they come first.
            .task(id: refs) {
                guard let refs else { return }
                let current = current ?? CloneIndex.shared.record(forProject: projectID)?.ref.name
                RefDatesStore.standard.note(refs, current: current, for: projectID)
                dates = RefDatesStore.standard.dates(for: projectID)
                newNames = RefDatesStore.standard.newNames(for: projectID)
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: onChooseSide == nil ? Text("Search Branches and Tags")
                                                    : Text("Branch, Tag or Commit Hash"))
            // Searching, the bar stays (its title and Refresh): hidden, the field moved up to the
            // top of the sheet, under its handle.
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                // Swipe the sheet down to close it. Refresh lists GitHub's branches and tags again.
                if let onRefresh {
                    ToolbarItem(placement: .topBarTrailing) {
                        if isRefreshing {
                            ProgressView()
                        } else {
                            Button("Refresh") {
                                isRefreshing = true
                                Task {
                                    refreshError = await onRefresh()
                                    isRefreshing = false
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func list(_ refs: ProjectRefs) -> some View {
        let branches = SymbolSearch.matchingNames(query, in: newestFirst(refs.branches))
        let tags = SymbolSearch.matchingNames(query, in: newestFirst(refs.tags))
        let recentShown = query.isEmpty ? recent.filter { refs.branches.contains($0) || refs.tags.contains($0) } : []
        return List {
            if let onChooseSide {
                // A comparison's side: the checkout, or the commit a typed hash names.
                Section {
                    if query.isEmpty, offersCheckedOut {
                        sideRow(.checkedOut, onChooseSide)
                    }
                    if let hash = GitSide.commitHash(in: query) {
                        sideRow(.commit(hash), onChooseSide)
                    }
                }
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

    /// The newest first (equally new ones as listed). Searching ranks them, these first among
    /// equal matches.
    private func newestFirst(_ names: [String]) -> [String] {
        let dates = dates ?? RefDatesStore.standard.dates(for: projectID)  // before the first note
        return names.enumerated()
            .sorted { a, b in
                let (da, db) = (dates[a.element] ?? .infinity, dates[b.element] ?? .infinity)
                return da != db ? da > db : a.offset < b.offset
            }
            .map(\.element)
    }

    private func sideRow(_ side: GitSide, _ choose: @escaping @MainActor (GitSide) -> Void) -> some View {
        Button {
            dismiss()
            choose(side)
        } label: {
            Label(side == .checkedOut ? side.label : String(localized: "Commit \(side.label)"),
                  systemImage: side.systemImage)
                .foregroundStyle(.primary)
        }
    }

    /// One was chosen: the picker goes, and so does its dot.
    private func close(choosing ref: GitRef) {
        RefDatesStore.standard.markOpened(ref.name, for: projectID)
        dismiss()
    }

    private func row(_ ref: GitRef) -> some View {
        let name = ref.name
        let isTag = if case .tag = ref { true } else { false }
        let isDownloaded = downloaded?.contains(name) ?? true
        return Button {
            if onChooseSide == nil, !isDownloaded, name != current, onPull != nil {
                toPull = ref
                return
            }
            close(choosing: ref)
            if let onChooseSide {
                onChooseSide(GitSide(ref))
            } else if name != current {
                onChoose(ref)
            }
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
                if name == current {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityLabel("Current")
                }
                if downloaded != nil {
                    // Like Files' iCloud items: on this iPhone, or only on GitHub.
                    Image(systemName: isDownloaded ? "iphone" : "icloud.and.arrow.down")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(isDownloaded ? "Downloaded" : "Not downloaded")
                }
            }
            .opacity(isDownloaded ? 1 : 0.6)
            .newDot(newNames.contains(name))
            .contentShape(Rectangle())
        }
        .contextMenu {
            Button(isTag ? "Copy Tag Name" : "Copy Branch Name", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = name
            }
            if let onCompare, name != current {
                Button("Compare with Checked Out", systemImage: "arrow.left.arrow.right") {
                    close(choosing: ref)
                    onCompare(ref)
                }
            }
        }
    }
}
