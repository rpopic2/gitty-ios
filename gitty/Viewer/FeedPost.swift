import Foundation
import SwiftUI
import UIKit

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
    /// Some pages were skipped after this many.
    private var gapStart: Int?
    var hasGap: Bool { gapStart != nil }
    /// Those before the gap.
    var unbroken: [Item] { Array(loaded.prefix(gapStart ?? loaded.count)) }
    /// Each item's.
    @ObservationIgnored private(set) var pages: [Item.ID: Int] = [:]
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var isLoading = false
    private let pageSize: Int
    private let load: (Int) async throws -> [Item]

    /// - Parameter saved: listed until the first page is loaded. Nothing follows them.
    init(saved: [Item] = [], pageSize: Int = issuePageSize, load: @escaping (Int) async throws -> [Item]) {
        loaded = saved
        hasMore = saved.isEmpty
        self.pageSize = pageSize
        self.load = load
    }

    /// They aren't only the saved ones.
    var hasLoaded: Bool { page > 0 }

    func add(_ item: Item) { added.append(item) }

    /// The next page is this one, unless it's further already.
    func skip(to next: Int) {
        guard next > page + 1 else { return }
        page = next - 1
        gapStart = gapStart ?? loaded.count
    }

    /// The next page, or the first one again.
    func more(fromStart: Bool = false) async {
        guard !isLoading, hasMore || fromStart else { return }
        isLoading = true
        defer { isLoading = false }
        if fromStart { page = 0 }
        do {
            let new = try await load(page + 1)
            page += 1
            if page == 1 {
                loaded = []
                added = []
                gapStart = nil
            }
            let known = Set(loaded.map(\.id))  // one that changed meanwhile moves the others a place
            loaded += new.filter { !known.contains($0.id) }
            for item in new { pages[item.id] = page }
            hasMore = new.count == pageSize
            errorMessage = nil
        } catch {
            hasMore = false
            errorMessage = error.localizedDescription
        }
    }
}

extension PagedList<Issue> {
    /// At its date's place: the last one says how far back they're listed.
    func put(_ issue: Issue) {
        let old = loaded.firstIndex { $0.id == issue.id }
        guard old != nil || loaded.contains(where: { $0.date < issue.date }) else { return }  // from further back
        if let old { loaded.remove(at: old) }
        loaded.insert(issue, at: loaded.firstIndex { $0.date < issue.date } ?? loaded.endIndex)
    }

    /// The latest again. What was listed after them stays, or its unread posts would count as seen: up to
    /// three more pages are loaded to get there. With more than that missing in between, it goes.
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let old = unbroken
        var new: [Issue] = []
        var after: ArraySlice<Issue>?
        var count = 0, isFull = true
        do {
            while isFull, after == nil, count == 0 || !old.isEmpty && count < 4 {
                let found = try await load(count + 1)
                count += 1
                isFull = found.count == pageSize
                let known = Set(new.map(\.id))  // one that changed meanwhile moves the others a place
                new += found.filter { !known.contains($0.id) }
                for issue in found { pages[issue.id] = count }
                if let last = new.last, let place = old.firstIndex(where: { $0.id == last.id && $0.date == last.date }) {
                    after = old[(place + 1)...]
                }
            }
        } catch {
            page = 0
            hasMore = false
            errorMessage = error.localizedDescription
            return
        }
        let listed = Set(new.map(\.id))
        loaded = new + (after ?? []).filter { !listed.contains($0.id) }
        page = max(count, loaded.count / pageSize)
        gapStart = nil
        hasMore = isFull
        errorMessage = nil
    }
}

extension View {
    /// A list's row, with the feed's margins.
    func postRow(vertical: CGFloat = 12) -> some View {
        // The lines are as wide as the posts: by themselves they start at the text.
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            .listRowInsets(EdgeInsets(top: vertical, leading: FeedPage.margin, bottom: vertical, trailing: FeedPage.margin))
    }
}

private struct Avatar: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { $0.resizable() } placeholder: { Color(uiColor: .quaternarySystemFill) }
            .clipShape(Circle())
    }
}

extension Text {
    /// In a line of text: as `newDot(_:distance:)`.
    static var newDot: Text {
        Text(Image(systemName: "circle.fill"))
            .font(.system(size: 8))
            .foregroundStyle(.blue)
            .baselineOffset(3)
            .accessibilityLabel(Text("New"))
    }
}

/// What a post is about; under it who, which and when.
struct PostHeader: View {
    let title: AttributedString
    /// Just fetched.
    let isNew: Bool
    var font = Font.headline
    let detail: String
    /// `nil`: not known.
    let date: Date?
    var dateSeparator = " · "
    let symbolImage: String
    var color = Color.accentColor
    /// In the symbol's place, which goes in its corner.
    var avatar: URL? = nil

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
                        .font(.system(size: 17))  // the circle doesn't grow
                        .foregroundStyle(color)
                        .frame(width: 36, height: 36)
                        .background(.quaternary, in: Circle())
                }
            }
            .frame(width: 36, height: 36)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                (isNew ? Text("\(Text.newDot) \(Text(title))") : Text(title))
                    .font(font)
                    .fixedSize(horizontal: false, vertical: true)
                times
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One text, so that it wraps as one.
    private var times: Text {
        guard let date else { return Text(verbatim: detail) }
        return Text("\(detail)\(dateSeparator)\(Text(date, format: .relative(presentation: .named)))")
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

/// On the last line, after the last letter that leaves it room, up to the line's end.
private nonisolated struct AfterLetter: Layout {
    /// Where each letter of the line ends.
    let ends: [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let room = bounds.width - view.sizeThatFits(.unspecified).width
        let x = ends.filter { $0 <= room }.max() ?? 0
        view.place(at: CGPoint(x: bounds.minX + x, y: bounds.maxY), anchor: .bottomLeading,
                   proposal: ProposedViewSize(width: bounds.width - x, height: nil))
    }
}

/// With "… read more" where its last line ends, when there's more.
struct CutText: View {
    let text: AttributedString
    /// `nil`: cut only by the height it's given.
    var lineLimit: Int? = nil
    var background = Color(uiColor: .systemBackground)
    /// "read more" was tapped: with how much taller all of it is. `nil`: the text around takes the tap.
    var onExpand: ((CGFloat) -> Void)? = nil
    /// Not cut.
    @State private var fullLayout: Text.Layout?
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        Text(text)
            .lineLimit(lineLimit)
            // Before the copy behind is measured: at the text's own width, it could wrap once more.
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlayPreferenceValue(Text.LayoutKey.self) { texts in
                // Not `isTruncated`: it can miss a cut at a paragraph's end.
                if let text = texts.first, let fullLayout, !text.layout.isEmpty, fullLayout.count > text.layout.count {
                    let line = fullLayout[text.layout.count - 1]
                    GeometryReader { place in
                        let start = place[text.origin].x
                        AfterLetter(ends: line.flatMap { run in run.map { start + $0.typographicBounds.rect.maxX } }) {
                            Text("… read more")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .padding(.leading, 4)
                                .contentShape(Rectangle().inset(by: -12))
                                .onTapGesture { onExpand?(fullHeight - place.size.height + 1) }  // for rounding
                                // Over the rest of the line, with the "…" the system puts there.
                                .frame(maxWidth: .infinity, minHeight: line.typographicBounds.rect.height, alignment: .bottomLeading)
                                .background(background)
                        }
                    }
                    .allowsHitTesting(onExpand != nil)
                    .accessibilityHidden(true)
                }
            }
            .background {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    .onPreferenceChange(Text.LayoutKey.self) { [$fullLayout] texts in
                        $fullLayout.wrappedValue = texts.first?.layout
                    }
                    .hidden()
            }
    }
}

/// An issue's text, and a pull request's branch.
struct IssueContent: View {
    let issue: Issue
    let branches: ProjectBranches
    /// 0: only "read more".
    var lineLimit: Int? = nil
    /// In the feed: cut to the height it's given. `nil`: all of it, to select from.
    var onExpand: ((CGFloat) -> Void)? = nil

    var body: some View {
        PullBranchLine(issue: issue, branches: branches)
        if !issue.text.characters.isEmpty {
            if let onExpand, lineLimit == 0 {
                Button { onExpand(.infinity) } label: {  // however tall it is
                    Text("… read more")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle().inset(by: -12))
                }
                .buttonStyle(.borderless)  // only the button, not the whole post
            } else if let onExpand {
                CutText(text: issue.text, lineLimit: lineLimit, onExpand: onExpand)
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
    let isNew: Bool

    var body: some View {
        PostHeader(title: AttributedString(issue.title), isNew: isNew,
                   detail: "\(issue.author) · \(kind) #\(issue.id) · \(state)", date: issue.stateDate, dateSeparator: " ",
                   symbolImage: issue.symbolImage, color: issue.color, avatar: issue.avatar)
    }

    private var kind: String { issue.isPullRequest ? String(localized: "PR") : String(localized: "Issue") }

    private var state: String {
        switch issue.state {
        case .open: String(localized: "Open")
        case .draft: String(localized: "Draft")
        case .merged: String(localized: "Merged")
        case .closed: String(localized: "Closed")
        }
    }
}

/// What tapping or holding a post's title brings up: the menu a held text has.
struct PostMenu: ViewModifier {
    let post: PostItem
    let link: RepoLink?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(EditMenu(actions: actions, recognizer: { UITapGestureRecognizer() }))
            .gesture(EditMenu(actions: actions, recognizer: { UILongPressGestureRecognizer() }))
    }

    private var actions: [UIAction] {
        let copyTitle = String(localized: "Copy Title")
        var actions: [UIAction]
        let url: URL?
        switch post {
        case .commit(let commit):
            actions = [copy(commit.summary, name: copyTitle), copy(commit.id, name: String(localized: "Copy Commit Hash"))]
            url = link?.webURL(ofCommit: commit.id)
        case .branch(let name):
            actions = [copy(name, name: copyTitle)]
            url = link?.webURL(ofBranch: name)
        case .issue(let issue):
            actions = [copy(issue.title, name: copyTitle), copy("#\(issue.id)", name: String(localized: "Copy Number"))]
            url = issue.url
        }
        if let link, let url {
            actions.append(UIAction(title: String(localized: "Open on \(link.forge.name)")) { _ in openURL(url) })
        }
        return actions
    }

    private func copy(_ text: String, name: String) -> UIAction {
        UIAction(title: name) { _ in UIPasteboard.general.string = text }
    }
}

/// SwiftUI has no edit menu but a selected text's.
private struct EditMenu: UIGestureRecognizerRepresentable {
    let actions: [UIAction]
    let recognizer: () -> UIGestureRecognizer

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIGestureRecognizer { recognizer() }

    func handleUIGestureRecognizerAction(_ gesture: UIGestureRecognizer, context: Context) {
        // A tap has no beginning.
        guard gesture.state == (gesture is UITapGestureRecognizer ? .ended : .began), let view = gesture.view else { return }
        context.coordinator.actions = actions
        let menu = UIEditMenuInteraction(delegate: context.coordinator)
        view.addInteraction(menu)
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: gesture.location(in: view)))
    }

    final class Coordinator: NSObject, UIEditMenuInteractionDelegate {
        var actions: [UIAction] = []

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            UIMenu(children: actions)
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                                 animator: any UIEditMenuInteractionAnimating) {
            animator.addCompletion { interaction.view?.removeInteraction(interaction) }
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
                if issue.likeCount != nil {
                    let likes = Likes.of(branches.projectID)
                    let isLiked = likes.isLiked(issue)
                    PopButton(isOn: isLiked, action: { likes.toggle(issue) }) {
                        count(likes.count(of: issue), symbolImage: isLiked ? "heart.fill" : "heart")
                            .foregroundStyle(isLiked ? Color.red : Color.primary)
                    }
                    .accessibilityLabel(isLiked ? "Unlike" : "Like")
                    .accessibilityValue("\(likes.count(of: issue)) reactions")
                }
                Button { onComments?() } label: { count(issue.commentCount, symbolImage: "bubble.right") }
                    .accessibilityLabel("\(issue.commentCount) comments")
            }
            Spacer()
            PopButton(isOn: isBookmarked, action: { branches.toggleBookmark(id) }) {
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

/// Its icon bounces as it's turned on, not off.
private struct PopButton<Label: View>: View {
    let isOn: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pops = 0

    var body: some View {
        Button {
            if !isOn { pops += 1 }
            action()
        } label: {
            label().symbolEffect(.bounce, value: pops)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: pops)
    }
}

/// Turns green as you get to it, its check drawn over the gray one. Its own view, as `ReadCheck`.
struct CaughtUpLabel: View {
    let place: FeedPlace

    var body: some View {
        let isGreen = place.isCelebrated
        Label {
            Text("You’re All Caught Up")
                .foregroundStyle(isGreen ? .green : .primary)
                .animation(.smooth(duration: 0.8), value: isGreen)
        } icon: {
            let check = Image(systemName: "checkmark.circle")
            check.overlay {
                check
                    .foregroundStyle(.green)
                    .modifier(DrawnOn(isHidden: !isGreen))
            }
        }
        // Not if there was nothing to read.
        .sensoryFeedback(.success, trigger: isGreen) { _, isGreen in isGreen && !place.read.isEmpty }
    }
}

/// Drawn like with a pen, or faded in on iOS 18.
private struct DrawnOn: ViewModifier {
    let isHidden: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.symbolEffect(.drawOn, isActive: isHidden)
        } else {
            content
                .opacity(isHidden ? 0 : 1)
                .animation(.smooth(duration: 0.8), value: isHidden)
        }
    }
}

/// Pops up where a post went off the screen, the first time. Its own view, so the feed isn't drawn again for it.
struct ReadCheck: View {
    let place: FeedPlace

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.title)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .green)
            .phaseAnimator([false, true], trigger: place.checks) { check, isShown in
                check
                    .scaleEffect(isShown ? 1 : 0.3)
                    .opacity(isShown ? 1 : 0)
            } animation: { isShown in
                isShown ? .bouncy(duration: 0.3) : .easeOut(duration: 0.25).delay(0.25)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: place.checks)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Opens the `CommentField`, and shows what's typed there.
struct CommentRow: View {
    let action: () -> Void
    @AppStorage private var draft: String

    init(issue: Int, projectID: String, action: @escaping () -> Void) {
        self.action = action
        _draft = AppStorage(wrappedValue: "", CommentField.draftKey(issue: issue, projectID: projectID))
    }

    var body: some View {
        Button(action: action) {
            (draft.isEmpty ? Text("Add a comment…") : Text(verbatim: draft))
                .foregroundStyle(draft.isEmpty ? .secondary : .primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(CommentBox())
        }
        .buttonStyle(.plain)
    }
}

private struct CommentBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

/// To add a comment to an issue, on top of the keyboard (`KeyboardDocked`).
struct CommentField: View {
    let issue: Int
    let service: any IssueWriter
    /// The keyboard was put away.
    let onClose: () -> Void
    let onSent: (IssueEvent) -> Void
    /// Kept until it's sent.
    @AppStorage private var draft: String
    @State private var isSending = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    init(issue: Int, projectID: String, service: any IssueWriter, onClose: @escaping () -> Void,
         onSent: @escaping (IssueEvent) -> Void) {
        self.issue = issue
        self.service = service
        self.onClose = onClose
        self.onSent = onSent
        _draft = AppStorage(wrappedValue: "", Self.draftKey(issue: issue, projectID: projectID))
    }

    static func draftKey(issue: Int, projectID: String) -> String { "commentDraft:\(issue):" + projectID }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Add a comment…", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($isFocused)
                .disabled(isSending)
                .modifier(CommentBox())
            Button(action: send) {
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
        .padding(.horizontal, FeedPage.margin)
        .padding(.vertical, 8)
        .background(.bar)
        .task { isFocused = true }
        .onChange(of: isFocused) { if !isFocused, !isSending { onClose() } }
        .alert("Couldn’t Send the Comment", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
               presenting: errorMessage) { _ in
            Button("OK", role: .cancel) { isFocused = true }
        } message: { message in
            Text(message)
        }
    }

    private var text: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        isSending = true
        isFocused = false
        Task {
            defer { isSending = false }
            do {
                let sent = try await service.comment(on: issue, text: text)
                draft = ""
                onSent(sent)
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
            EventRow(event: event, isNew: !events.hasMore && event.id == listed.last?.id)
                .postRow(vertical: 2)
                .listRowSeparator(.hidden)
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
}

/// Something that happened to an issue: with a small header, or a comment looks like the next post.
struct EventRow: View {
    let event: IssueEvent
    /// The last thing: highlighted.
    let isNew: Bool
    var lineLimit: Int? = nil
    /// In the feed: cut to the height it's given. `nil`: all of it, to select from.
    var onExpand: ((CGFloat) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Not see-through: it covers the text under the "…".
        let background = isNew ? Color(uiColor: .secondarySystemBackground).mix(with: .accentColor, by: colorScheme == .dark ? 0 : 0.2)
            : Color(uiColor: .systemBackground)
        VStack(alignment: .leading, spacing: 6) {
            switch event.content {
            case .comment(let comment):
                // Among the others, it stands where it was written.
                let editedAt = onExpand == nil ? nil : comment.editedAt
                let title = editedAt == nil ? comment.title : String(localized: "Edited")
                HStack {
                    header(Text("\(Text(verbatim: comment.author).fontWeight(.semibold).foregroundStyle(.primary))\(title.map { " · " + $0 } ?? "")"),
                           date: editedAt ?? comment.date) { Avatar(url: comment.avatar) }
                        .lineLimit(1)
                    Spacer()
                    if comment.likeCount > 0 {
                        Label("\(comment.likeCount)", systemImage: "heart")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if let onExpand {
                    CutText(text: comment.text, lineLimit: lineLimit, background: background, onExpand: onExpand)
                        .font(.subheadline)
                } else {
                    SelectableText(text: comment.text)
                }
            case .action(let text, let symbolImage, let date):
                header(Text(text), date: date) { Image(systemName: symbolImage) }
                    .fixedSize(horizontal: false, vertical: true)
            case .other: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(isNew ? background : .clear, in: RoundedRectangle(cornerRadius: 12))
    }

    private func header(_ text: Text, date: Date?, @ViewBuilder picture: () -> some View) -> some View {
        (date.map { Text("\(text) · \(Text($0, format: .relative(presentation: .named)))") } ?? text)
            .padding(.vertical, 2)
            // Not an `HStack`: to share out the width, it'd lay out the text at no width first, which is slow.
            .padding(.leading, 26)
            .overlay(alignment: .topLeading) {
                picture()
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
