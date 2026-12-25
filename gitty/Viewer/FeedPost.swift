import Foundation
import SwiftUI

/// A list read a page at a time.
@MainActor @Observable
final class PagedList<Item: Identifiable & Sendable> {
    private(set) var items: [Item] = []
    private(set) var hasMore = true
    private(set) var errorMessage: String?
    /// Some pages were skipped.
    private(set) var hasGap = false
    /// Each item's.
    @ObservationIgnored private(set) var pages: [Item.ID: Int] = [:]
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var isLoading = false
    private let load: (Int) async throws -> [Item]

    init(load: @escaping (Int) async throws -> [Item]) {
        self.load = load
    }

    /// The next page is this one, unless it's further already.
    func skip(to next: Int) {
        guard next > page + 1 else { return }
        page = next - 1
        hasGap = true
    }

    /// The next page, or the first one again.
    func more(fromStart: Bool = false) async {
        guard !isLoading, hasMore || fromStart else { return }
        isLoading = true
        defer { isLoading = false }
        if fromStart {
            page = 0
            hasGap = false
        }
        do {
            let new = try await load(page + 1)
            page += 1
            if page == 1 { items = [] }
            let known = Set(items.map(\.id))  // one that changed meanwhile moves the others a place
            items += new.filter { !known.contains($0.id) }
            for item in new { pages[item.id] = page }
            hasMore = new.count == issuePageSize
            errorMessage = nil
        } catch {
            hasMore = false
            errorMessage = error.localizedDescription
        }
    }
}

/// Who or what a post is from, and when, as over a photo.
struct PostHeader<Icons: View>: View {
    let name: String
    let detail: String
    /// `nil`: not known.
    let date: Date?
    let symbolImage: String
    var color = Color.accentColor
    /// In the symbol's place, which goes in its corner.
    var avatar: URL? = nil
    @ViewBuilder let icons: () -> Icons

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let avatar {
                    AsyncImage(url: avatar) { $0.resizable() } placeholder: { Color(uiColor: .quaternarySystemFill) }
                        .clipShape(Circle())
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: symbolImage)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(color)
                                .frame(width: 17, height: 17)
                                .background(Color(uiColor: .systemBackground), in: Circle())
                                .offset(x: 4, y: 4)
                        }
                } else {
                    Image(systemName: symbolImage)
                        .foregroundStyle(color)
                        .frame(width: 36, height: 36)
                        .background(.quaternary, in: Circle())
                }
            }
            .frame(width: 36, height: 36)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 4) {
                    Text(verbatim: detail)
                    if let date {
                        Text(verbatim: "·")
                        Text(date, format: .relative(presentation: .named))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            icons()
                .font(.footnote)
        }
    }
}

/// An issue's title and text: in the feed, no taller than the screen.
struct IssueContent: View {
    let issue: Issue
    /// `nil`: all of it.
    var lineLimit: Int? = nil

    var body: some View {
        Text(verbatim: issue.title)
            .font(.headline)
        if !issue.text.characters.isEmpty {
            Text(issue.text)
                .font(.subheadline)
                .lineLimit(lineLimit)
        }
    }
}

struct IssueHeader: View {
    let issue: Issue

    var body: some View {
        PostHeader(name: issue.author, detail: "\(kind) #\(issue.id) · \(state)", date: issue.date,
                   symbolImage: symbolImage, color: color, avatar: issue.avatar) {}
    }

    private var kind: String { issue.isPullRequest ? String(localized: "Pull Request") : String(localized: "Issue") }

    private var state: String {
        switch issue.state {
        case .open: String(localized: "Open")
        case .draft: String(localized: "Draft")
        case .merged: String(localized: "Merged")
        case .closed: String(localized: "Closed")
        }
    }

    private var symbolImage: String {
        switch issue.state {
        case .merged: "arrow.triangle.merge"
        case .open, .draft, .closed: issue.isPullRequest ? "arrow.triangle.pull" : "smallcircle.filled.circle"
        }
    }

    /// GitHub's.
    private var color: Color {
        switch issue.state {
        case .open: .green
        case .draft: .gray
        case .merged: .purple
        case .closed: issue.isPullRequest ? .red : .purple
        }
    }
}

/// At a post's top right: its page on the forge's site. Nothing without one.
struct OpenOnForge: View {
    let link: RepoLink?
    let url: URL?
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let link, let url {
            Button { openURL(url) } label: {
                Image(systemName: "arrow.up.forward.square")
                    .frame(width: 36, height: 36, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Open on \(link.forge.name)")
        }
    }
}

/// Under a post: an issue's likes and comments, and the bookmark.
struct PostActions: View {
    let id: String
    let branches: ProjectBranches
    let link: RepoLink?
    /// `nil` for a commit or a branch: they have no likes or comments.
    var issue: Issue? = nil
    @State private var isShowingComments = false

    var body: some View {
        let isBookmarked = branches.bookmarked.contains(id)
        HStack(spacing: 20) {
            if let issue {
                count(issue.likeCount, symbolImage: "heart")
                    .accessibilityLabel("\(issue.likeCount) reactions")
                Button { isShowingComments = true } label: { count(issue.commentCount, symbolImage: "bubble.right") }
                    .accessibilityLabel("\(issue.commentCount) comments")
            }
            Spacer()
            Button { branches.toggleBookmark(id) } label: {
                Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(isBookmarked ? Color.orange : Color.primary)
            }
            .accessibilityLabel(isBookmarked ? "Remove Bookmark" : "Bookmark")
        }
        .font(.title3)
        .foregroundStyle(.primary)
        .buttonStyle(.borderless)  // each button, not the whole row
        .sheet(isPresented: $isShowingComments) {
            if let issue, let service = link.flatMap({ $0.forge.issues(of: $0) }) {
                CommentsView(comments: PagedList { try await service.comments(on: issue, page: $0) })
            }
        }
    }

    private func count(_ count: Int, symbolImage: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbolImage)
            if count > 0 {
                Text(count, format: .number)
                    .font(.subheadline)
                    .monospacedDigit()
            }
        }
    }
}

/// An issue's comments, in a sheet over it.
private struct CommentsView: View {
    @State var comments: PagedList<IssueComment>

    var body: some View {
        NavigationStack {
            List {
                ForEach(comments.items) { comment in
                    VStack(alignment: .leading, spacing: 8) {
                        PostHeader(name: comment.author, detail: String(localized: "Comment"), date: comment.date,
                                   symbolImage: "bubble.right.fill", avatar: comment.avatar) {
                            if comment.likeCount > 0 {
                                Label("\(comment.likeCount)", systemImage: "heart")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(comment.text)
                            .font(.subheadline)
                    }
                }
                if let message = comments.errorMessage {
                    Text(message).foregroundStyle(.red)
                } else if comments.hasMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .onAppear { Task { await comments.more() } }
                        .id(comments.items.count)  // a new one for each page
                        .listRowSeparator(.hidden)
                } else if comments.items.isEmpty {
                    ContentUnavailableView("No Comments", systemImage: "bubble.right")
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Comments")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// All of an issue, in a sheet over the feed.
struct IssueView: View {
    let issue: Issue
    let actions: PostActions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    IssueHeader(issue: issue)
                    OpenOnForge(link: actions.link, url: issue.url)
                }
                VStack(alignment: .leading, spacing: 10) { IssueContent(issue: issue) }
                    .textSelection(.enabled)
                actions
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .presentationDragIndicator(.visible)
    }
}
