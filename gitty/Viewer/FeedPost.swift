import Foundation
import SwiftUI

/// A list read a page at a time.
@MainActor @Observable
final class PagedList<Item: Identifiable & Sendable> {
    private var loaded: [Item] = []
    /// Put at the end by hand, until its page is loaded.
    private var added: [Item] = []
    var items: [Item] {
        guard !added.isEmpty else { return loaded }
        let known = Set(loaded.map(\.id))
        return loaded + added.filter { !known.contains($0.id) }
    }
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

    func add(_ item: Item) { added.append(item) }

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
            if page == 1 {
                loaded = []
                added = []
            }
            let known = Set(loaded.map(\.id))  // one that changed meanwhile moves the others a place
            loaded += new.filter { !known.contains($0.id) }
            for item in new { pages[item.id] = page }
            hasMore = new.count == issuePageSize
            errorMessage = nil
        } catch {
            hasMore = false
            errorMessage = error.localizedDescription
        }
    }
}

extension View {
    /// A list's row, with the feed's margins.
    func postRow() -> some View {
        // The lines are as wide as the posts: by themselves they start at the text.
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            .listRowInsets(EdgeInsets(top: 12, leading: FeedPage.margin, bottom: 12, trailing: FeedPage.margin))
    }
}

private struct Avatar: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { $0.resizable() } placeholder: { Color(uiColor: .quaternarySystemFill) }
            .clipShape(Circle())
    }
}

/// What a post is about, or who a comment is from; under it the rest, and when.
struct PostHeader<Icons: View>: View {
    let title: AttributedString
    var font = Font.headline
    /// The title: as `SelectableText`, in its own font.
    var isSelectable = false
    let detail: String
    /// `nil`: not known.
    let date: Date?
    let symbolImage: String
    var color = Color.accentColor
    /// In the symbol's place, which goes in its corner.
    var avatar: URL? = nil
    @ViewBuilder let icons: () -> Icons

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let avatar {
                    Avatar(url: avatar)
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
                if isSelectable {
                    SelectableText(text: title, textStyle: .headline)
                } else {
                    Text(title)
                        .font(font)
                        .fixedSize(horizontal: false, vertical: true)
                }
                times
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            icons()
                .font(.footnote)
        }
    }

    /// One text, so that it wraps as one.
    private var times: Text {
        guard let date else { return Text(verbatim: detail) }
        return Text("\(detail) · \(Text(date, format: .relative(presentation: .named)))")
    }
}

/// Its content, cut to a height only if it's taller: a list asks for no height, and a `frame` with a
/// maximum would then pass on none.
nonisolated struct HeightLimit: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        return view.sizeThatFits(proposed(to: view, width: proposal.width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        view.place(at: bounds.origin, proposal: proposed(to: view, width: bounds.width))
    }

    private func proposed(to view: LayoutSubview, width: CGFloat?) -> ProposedViewSize {
        let whole = ProposedViewSize(width: width, height: nil)
        return view.sizeThatFits(whole).height > height ? ProposedViewSize(width: width, height: height) : whole
    }
}

/// With "…" at the end of its last line when there's more: a `Text` cut where a line ends anyway shows
/// none.
struct CutText: View {
    let text: AttributedString
    /// `nil`: cut only by the height it's given.
    var lineLimit: Int? = nil
    var background = Color(uiColor: .systemBackground)
    @State private var height: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        Text(text)
            .lineLimit(lineLimit)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    .hidden()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomTrailing) {
                if fullHeight > height + 1 {
                    Text(verbatim: "…")
                        .padding(.leading, 16)  // over the `Text`'s own
                        .background(background)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// An issue's text, and a pull request's branch.
struct IssueContent: View {
    let issue: Issue
    let branches: ProjectBranches
    /// To the height it's given, as in the feed; else all of it, to select from.
    var isCut = false

    var body: some View {
        PullBranchLine(issue: issue, branches: branches)
        if !issue.text.characters.isEmpty {
            if isCut {
                CutText(text: issue.text)
                    .font(.subheadline)
            } else {
                SelectableText(text: issue.text)
            }
        }
    }
}

extension Issue {
    var symbolImage: String {
        switch state {
        case .merged: "arrow.triangle.merge"
        case .open, .draft, .closed: isPullRequest ? "arrow.triangle.pull" : "smallcircle.filled.circle"
        }
    }

    /// GitHub's.
    var color: Color {
        switch state {
        case .open: .green
        case .draft: .gray
        case .merged: .purple
        case .closed: isPullRequest ? .red : .purple
        }
    }
}

extension Issue {
    var isUpdated: Bool { date.timeIntervalSince(openedAt) > 60 }
}

struct IssueHeader: View {
    let issue: Issue
    /// What updated it shows, with its date.
    var isExplained = false
    /// On its page: the title can be selected, and the date is always the one it was opened.
    var isWhole = false

    var body: some View {
        let showsUpdate = issue.isUpdated && !isWhole
        let update = showsUpdate && !isExplained ? " · " + String(localized: "Updated") : ""
        PostHeader(title: AttributedString(issue.title), isSelectable: isWhole,
                   detail: "\(issue.author) · #\(issue.id) · \(state)" + update,
                   date: !showsUpdate ? issue.openedAt : isExplained ? nil : issue.date,
                   symbolImage: issue.symbolImage, color: issue.color, avatar: issue.avatar) {}
            .accessibilityElement(children: .contain)
            .accessibilityLabel(kind)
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
    /// `nil` for a commit or a branch: they have no likes or comments.
    var issue: Issue? = nil
    var onComments: (() -> Void)? = nil

    var body: some View {
        let isBookmarked = branches.bookmarked.contains(id)
        HStack(spacing: 20) {
            if let issue {
                let likes = Likes.of(branches.projectID)
                let isLiked = likes.isLiked(issue)
                Button { likes.toggle(issue) } label: {
                    count(likes.count(of: issue), symbolImage: isLiked ? "heart.fill" : "heart")
                        .foregroundStyle(isLiked ? Color.red : Color.primary)
                }
                .accessibilityLabel(isLiked ? "Unlike" : "Like")
                .accessibilityValue("\(likes.count(of: issue)) reactions")
                Button { onComments?() } label: { count(issue.commentCount, symbolImage: "bubble.right") }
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

/// An issue's comments and what else happened to it, in a sheet, and a field to add a comment.
struct CommentsView: View {
    let issue: Int
    let projectID: String
    let service: any IssueService
    @State private var events: PagedList<IssueEvent>
    /// Kept until it's sent.
    @AppStorage private var draft: String
    @State private var isSending = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    /// - Parameter events: the issue's page's.
    init(issue: Int, projectID: String, service: any IssueService, events: PagedList<IssueEvent>? = nil) {
        self.issue = issue
        self.projectID = projectID
        self.service = service
        _events = State(initialValue: events ?? PagedList { try await service.events(of: issue, page: $0) })
        _draft = AppStorage(wrappedValue: "", "commentDraft:\(issue):" + projectID)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { list in
                List {
                    EventRows(events: events)
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom) { field(in: list) }
            }
            .navigationTitle("Comments")
            .navigationBarTitleDisplayMode(.inline)
        }
        .environment(\.openURL, OpenURLAction { url in
            if Reference(url) != nil { dismiss() }  // it opens under the sheet
            openURL(url)
            return .handled
        })
        .alert("Couldn’t Send the Comment", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
               presenting: errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func field(in list: ScrollViewProxy) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Add a comment…", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .disabled(isSending)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            Button { send(in: list) } label: {
                Group {
                    if isSending {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.up.circle.fill").font(.title)
                    }
                }
                .frame(width: 36, height: 36)
            }
            .disabled(isSending || text.isEmpty)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var text: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send(in list: ScrollViewProxy) {
        isSending = true
        Task {
            defer { isSending = false }
            do {
                let sent = try await service.comment(on: issue, text: text)
                draft = ""
                events.add(sent)
                // Your own comment doesn't make the issue new.
                if case .comment(let comment) = sent.content {
                    FeedPlace.of(projectID).see(FeedPlace.Post(id: "issue:\(issue)", date: comment.date))
                }
                try? await Task.sleep(for: .milliseconds(100))  // until it's in the list
                withAnimation { list.scrollTo(sent.id, anchor: .bottom) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// A list's: the next page loads as its end is reached.
struct EventRows: View {
    let events: PagedList<IssueEvent>

    var body: some View {
        let listed = events.items.filter { if case .other = $0.content { false } else { true } }
        ForEach(listed) { event in
            Group {
                switch event.content {
                case .comment(let comment): row(comment)
                case .action(let text, let symbolImage, let date): row(text, symbolImage: symbolImage, date: date)
                case .other: EmptyView()
                }
            }
            .postRow()
        }
        if let message = events.errorMessage {
            Text(message).foregroundStyle(.red)
        } else if events.hasMore {
            ProgressView()
                .frame(maxWidth: .infinity)
                .onAppear { Task { await events.more() } }
                .id(events.items.count)  // a new one for each page
                .listRowSeparator(.hidden)
        } else if listed.isEmpty {
            ContentUnavailableView("No Comments", systemImage: "bubble.right")
                .listRowSeparator(.hidden)
        }
    }

    private func row(_ comment: IssueComment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PostHeader(title: AttributedString(comment.author), font: .subheadline.weight(.semibold), detail: comment.title,
                       date: comment.date, symbolImage: "bubble.right.fill", avatar: comment.avatar) {
                if comment.likeCount > 0 {
                    Label("\(comment.likeCount)", systemImage: "heart")
                        .foregroundStyle(.secondary)
                }
            }
            SelectableText(text: comment.text)
        }
    }

    private func row(_ text: AttributedString, symbolImage: String, date: Date?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbolImage)
                .frame(width: 36)  // under the pictures
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                if let date {
                    Text(date, format: .relative(presentation: .named))
                        .font(.caption)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

/// Something that last happened to an issue, under its post: with a small header, or a comment looks like
/// the next post.
struct FeedEvent: View {
    let event: IssueEvent
    /// It's what brought the post back.
    let isNew: Bool
    /// Tapped: all of it, not only what the height it's given has room for.
    @State private var isExpanded = false

    var body: some View {
        let background = Color(uiColor: isNew ? .secondarySystemBackground : .systemBackground)
        VStack(alignment: .leading, spacing: 6) {
            switch event.content {
            case .comment(let comment):
                header(Text(verbatim: comment.author).fontWeight(.semibold).foregroundStyle(.primary), date: comment.date) {
                    Avatar(url: comment.avatar)
                }
                .lineLimit(1)
                CutText(text: comment.text, background: background)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: isExpanded)
            case .action(let text, let symbolImage, let date):
                header(Text(text), date: date) { Image(systemName: symbolImage) }
                    .fixedSize(horizontal: false, vertical: true)
            case .other: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(background, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture { isExpanded = true }
    }

    private func header(_ text: Text, date: Date?, @ViewBuilder picture: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 6) {
            picture()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text("\(text) · \(Text(date ?? .now, format: .relative(presentation: .named)))")
                .padding(.vertical, 2)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}
