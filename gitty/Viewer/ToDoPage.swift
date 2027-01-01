import SwiftUI

/// What waits for you in a project: reviews asked of you, your review in progress and the last one shared, your pull requests,
/// what's assigned to you and your bookmarks. Nothing is ticked off: each goes once it's done, or its bookmark is taken off.
struct ToDoPage: View {
    static let symbolName = "checklist"

    let branches: ProjectBranches
    let onOpenIssue: (Issue) -> Void
    /// Loaded once for each time the page is opened, not on coming back to it.
    @State private var hasLoaded = false
    @State private var bookmarks: [String: PostItem] = [:]
    @State private var bookmarksError: String?
    @State private var shownReview: SharedReview?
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
            let reviews = issues?.reviews ?? []
            if !reviews.isEmpty || draft?.hasDraft == true || draft?.shared != nil {
                Section {
                    ForEach(reviews) { row(.issue($0)) }
                    if let draft, draft.hasDraft {
                        PostRow(title: String(localized: "In Progress"), detail: comments(draft.commentCount),
                                symbolImage: "text.bubble", color: .accentColor) { review?.open(projectID: projectID) }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) { review?.delete(projectID: projectID) }
                            }
                    }
                    if let shared = draft?.shared {
                        PostRow(title: String(localized: "Last Shared"), detail: comments(shared.commentCount)
                                    + " · " + shared.date.formatted(.relative(presentation: .named)),
                                symbolImage: "checkmark.bubble") { shownReview = shared }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) { review?.deleteShared(projectID: projectID) }
                            }
                    }
                } header: {
                    header("Review")
                }
            }
            section("Pull Requests", issues?.pulls ?? [])
            section("Assigned to You", issues?.assigned ?? [])
            if !shownBookmarks.isEmpty {
                Section {
                    ForEach(shownBookmarks, id: \.id) { id, bookmark, _ in
                        row(bookmark)
                            .swipeActions {
                                Button("Remove Bookmark", systemImage: "bookmark.slash") { branches.toggleBookmark(id) }
                                    .tint(.orange)
                            }
                    }
                } header: {
                    header("Bookmarks")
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
        .sheet(item: $shownReview) { review in
            SharedReviewView(review: review)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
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
    private var shownBookmarks: [(id: String, bookmark: PostItem, date: Date)] {
        let ids = toDo.bookmarkIDs
        return bookmarks.filter { ids.contains($0.key) }
            .map { (id: $0.key, bookmark: $0.value, date: $0.value.date(in: branches) ?? .distantPast) }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Those not read yet, or all of them.
    private func loadBookmarks(again: Bool = false) async {
        var failure: String?
        for id in branches.bookmarked where again || bookmarks[id] == nil {
            do {
                bookmarks[id] = try await PostItem.read(id, projectID: projectID)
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
            Section {
                ForEach(issues) { row(.issue($0)) }
            } header: {
                header(title)
            }
        }
    }

    private func comments(_ count: Int) -> String {
        count == 1 ? String(localized: "1 comment") : String(localized: "\(count) comments")
    }

    /// Not in capitals.
    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title).textCase(nil)
    }

    private func row(_ item: PostItem) -> some View {
        PostRow(item, in: branches) {
            switch item {
            case .commit(let commit): diffRequests?.showCommit(commit)
            case .branch(let name): diffRequests?.showComparison(branches.comparison(for: name))
            case .issue(let issue): onOpenIssue(issue)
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
        let others = (issues?.all ?? []).map { "issue:\($0.id)" }
        return ProjectBranches.of(projectID).bookmarked.subtracting(others)
    }

    func count(_ review: ReviewDraft?) -> Int {
        (issues?.all.count ?? 0) + bookmarkIDs.count
            + (review?.review(for: projectID).hasDraft == true ? 1 : 0)
    }

    func load() async {
        do {
            let link = await ProjectStore.shared.project(id: projectID)?.forgeLink
            issues = try await link.flatMap { $0.forge.issues(of: $0) }?.toDo() ?? ToDoIssues()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
