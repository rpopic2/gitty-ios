import SwiftUI

/// What waits for you in a project: reviews asked of you, your review in progress, what's assigned to you
/// and your bookmarks. Nothing is ticked off: each goes once it's done, or its bookmark is taken off.
struct ToDoPage: View {
    static let symbolName = "checklist"

    let branches: ProjectBranches
    let onOpenIssue: (Issue) -> Void
    /// Loaded once for each time the page is opened, not on coming back to it.
    @State private var hasLoaded = false
    @State private var bookmarks: [String: Bookmark] = [:]
    @State private var bookmarksError: String?
    @Environment(ReviewDraft.self) private var review: ReviewDraft?
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    private var projectID: String { branches.projectID }
    private var toDo: ToDoList { ToDoList.of(projectID) }

    var body: some View {
        let issues = toDo.issues
        let draft = review?.review(for: projectID)
        let shownBookmarks = self.shownBookmarks
        List {
            ForEach([toDo.errorMessage, bookmarksError].compactMap { $0 }, id: \.self) {
                Text($0).foregroundStyle(.red)
            }
            section("Waiting for Your Review", issues?.reviews ?? [])
            if let draft, draft.hasDraft {
                Section("Your Review") {
                    row(String(localized: "In Progress"), detail: ReviewSection.comments(draft.commentCount),
                        symbolImage: "text.bubble", color: .accentColor) { review?.open(projectID: projectID) }
                }
            }
            section("Assigned to You", issues?.assigned ?? [])
            if !shownBookmarks.isEmpty {
                Section("Bookmarks") {
                    ForEach(shownBookmarks, id: \.id) { id, bookmark, _ in
                        row(bookmark)
                            .swipeActions {
                                Button("Remove Bookmark", systemImage: "bookmark.slash") { branches.toggleBookmark(id) }
                                    .tint(.orange)
                            }
                    }
                }
            }
            if issues == nil, toDo.errorMessage == nil {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else if toDo.errorMessage == nil, toDo.count(review) == 0 {
                ContentUnavailableView("Nothing to Do", systemImage: "checkmark.circle")
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
        .refreshable {
            // Not cancelled as the list changes.
            let toDo = self.toDo
            await Task {
                async let issues: Void = toDo.load()
                await loadBookmarks(again: true)
                await issues
            }.value
        }
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await Task { await toDo.load() }.value
        }
        .task(id: branches.bookmarked) { await loadBookmarks() }
    }

    /// The latest first.
    private var shownBookmarks: [(id: String, bookmark: Bookmark, date: Date)] {
        let ids = toDo.bookmarkIDs
        return bookmarks.filter { ids.contains($0.key) }
            .map { (id: $0.key, bookmark: $0.value, date: date(of: $0.value) ?? .distantPast) }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    private func date(of bookmark: Bookmark) -> Date? {
        switch bookmark {
        case .commit(let commit): commit.date
        case .branch(let name): branches.dates[name]
        case .issue(let issue): issue.date
        }
    }

    /// Those not read yet, or all of them.
    private func loadBookmarks(again: Bool = false) async {
        var failure: String?
        for id in branches.bookmarked where again || bookmarks[id] == nil {
            do {
                bookmarks[id] = try await Bookmark.read(id, projectID: projectID)
            } catch {
                failure = error.localizedDescription
            }
        }
        if !Task.isCancelled { bookmarksError = failure }
    }

    // MARK: Rows

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ issues: [Issue]) -> some View {
        if !issues.isEmpty {
            Section(title) {
                ForEach(issues) { row($0) }
            }
        }
    }

    private func row(_ issue: Issue) -> some View {
        row(issue.title, detail: "#\(issue.id) · " + Self.ago(issue.date), symbolImage: issue.symbolImage,
            color: issue.color) { onOpenIssue(issue) }
    }

    @ViewBuilder
    private func row(_ bookmark: Bookmark) -> some View {
        switch bookmark {
        case .commit(let commit):
            row(commit.summary, detail: commit.shortID + " · " + Self.ago(commit.date), symbolImage: "plusminus",
                color: .secondary) { diffRequests?.showCommit(commit) }
        case .branch(let name):
            row(name, detail: branches.dates[name].map { Self.ago($0) } ?? String(localized: "Branch"),
                symbolImage: "arrow.triangle.branch", color: .secondary) {
                diffRequests?.showComparison(branches.comparison(for: name))
            }
        case .issue(let issue): row(issue)
        }
    }

    private static func ago(_ date: Date) -> String { date.formatted(.relative(presentation: .named)) }

    private func row(_ title: String, detail: String, symbolImage: String, color: Color,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbolImage)
                    .foregroundStyle(color)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.subheadline)
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                Spacer(minLength: 8)
                NavigationChevron()
            }
        }
    }
}

/// A project's, for its page and the feed's You're All Caught Up. One for each project.
@MainActor @Observable
final class ToDoList {
    private static var all: [String: ToDoList] = [:]

    static func of(_ projectID: String) -> ToDoList {
        if let list = all[projectID] { return list }
        let list = ToDoList(projectID: projectID)
        all[projectID] = list
        return list
    }

    private let projectID: String
    /// `nil` until they're loaded.
    private(set) var issues: ToDoIssues?
    private(set) var errorMessage: String?

    private init(projectID: String) {
        self.projectID = projectID
    }

    /// Without those there for another reason.
    var bookmarkIDs: Set<String> {
        let others = ((issues?.reviews ?? []) + (issues?.assigned ?? [])).map { "issue:\($0.id)" }
        return ProjectBranches.of(projectID).bookmarked.subtracting(others)
    }

    func count(_ review: ReviewDraft?) -> Int {
        (issues?.reviews.count ?? 0) + (issues?.assigned.count ?? 0) + bookmarkIDs.count
            + (review?.review(for: projectID).hasDraft == true ? 1 : 0)
    }

    func load() async {
        do {
            let link = await ProjectStore.shared.project(id: projectID)?.link
            issues = try await link.flatMap { $0.forge.issues(of: $0) }?.toDo() ?? ToDoIssues()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// What a bookmark's id is of (`ProjectBranches.bookmarked`).
enum Bookmark {
    case commit(GitCommit)
    case branch(String)
    case issue(Issue)

    static func read(_ id: String, projectID: String) async throws -> Bookmark? {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return .branch(id) }
        if parts[0] == "commit" {
            return .commit(try await CloneStore.shared.commit(projectID: projectID, id: parts[1]))
        }
        guard parts[0] == "issue", let number = Int(parts[1]),
              let link = await ProjectStore.shared.project(id: projectID)?.link,
              let service = link.forge.issues(of: link) else { return nil }
        return .issue(try await service.issue(number))
    }
}
