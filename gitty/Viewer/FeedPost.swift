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
    private(set) var error: (any Error)?
    var errorMessage: String? { error?.localizedDescription }
    /// Some pages were skipped after this many.
    private var gapStart: Int?
    var hasGap: Bool { gapStart != nil }
    /// Those before the gap.
    var unbroken: [Item] { Array(loaded.prefix(gapStart ?? loaded.count)) }
    /// Each item's.
    @ObservationIgnored private(set) var pages: [Item.ID: Int] = [:]
    @ObservationIgnored private var page = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    private let pageSize: Int
    private let load: (Int) async throws -> [Item]

    /// - Parameter saved: listed until the first page is loaded. Nothing follows them.
    init(saved: [Item], pageSize: Int, load: @escaping (Int) async throws -> [Item]) {
        loaded = saved
        hasMore = saved.isEmpty
        self.pageSize = pageSize
        self.load = load
    }

    /// They aren't only the saved ones.
    var hasLoaded: Bool { page > 0 }

    func add(_ item: Item) { added.append(item) }

    /// It changed, but not its place.
    func replace(_ item: Item) {
        loaded = loaded.map { $0.id == item.id ? item : $0 }
        added = added.map { $0.id == item.id ? item : $0 }
    }

    /// The next page is this one, unless it's further already.
    func skip(to next: Int) {
        guard next > page + 1 else { return }
        page = next - 1
        gapStart = gapStart ?? loaded.count
    }

    /// The next page, or the first one again. What's loading already is waited for, and nothing more.
    func more(fromStart: Bool) async {
        guard loading != nil || hasMore || fromStart else { return }
        await once { await self.loadNext(fromStart: fromStart) }
    }

    private func once(_ work: @escaping () async -> Void) async {
        let task: Task<Void, Never> = loading ?? Task {
            await work()
            loading = nil
        }
        loading = task
        await task.value
    }

    private func loadNext(fromStart: Bool) async {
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
            error = nil
        } catch {
            hasMore = false
            self.error = error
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
        await once { await self.loadLatest() }
    }

    private func loadLatest() async {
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
            self.error = error
            return
        }
        let listed = Set(new.map(\.id))
        loaded = new + (after ?? []).filter { !listed.contains($0.id) }
        page = max(count, loaded.count / pageSize)
        gapStart = nil
        hasMore = isFull
        error = nil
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

struct Avatar: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { $0.resizable() } placeholder: { Color(uiColor: .quaternarySystemFill) }
            .clipShape(Circle())
    }
}

extension Text {
    /// Like Mail's unread one, in a line of text.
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
    /// Unread. Asked here: as it changes, only this is drawn again, not the feed.
    let isNew: () -> Bool
    /// What's before the date.
    let detail: String
    let date: Date
    let symbolImage: String
    let color: Color
    /// In the symbol's place, which goes in its corner.
    let avatar: URL?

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
                (isNew() ? Text("\(Text.newDot) \(Text(title))") : Text(title))
                    .font(.headline)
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
        Text("\(detail) \(Text(date, format: .relative(presentation: .named)))")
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
    /// `nil`: all of it.
    let lineLimit: Int?
    let background: Color
    /// "read more" was tapped.
    let onExpand: () -> Void
    /// Not cut.
    @State private var fullLayout: Text.Layout?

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
                                .onTapGesture(perform: onExpand)
                                // Over the rest of the line, with the "…" the system puts there.
                                .frame(maxWidth: .infinity, minHeight: line.typographicBounds.rect.height, alignment: .bottomLeading)
                                .background(background)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .background {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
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
    let lineLimit: Int?
    /// In the feed. `nil`: all of it, to select from.
    let onExpand: (() -> Void)?

    var body: some View {
        PullBranchLine(issue: issue, branches: branches)
        if !issue.text.characters.isEmpty {
            if let onExpand, lineLimit == 0 {
                Button(action: onExpand) {
                    Text("… read more")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle().inset(by: -12))
                }
                .buttonStyle(.borderless)  // only the button, not the whole post
            } else if let onExpand {
                CutText(text: issue.text, lineLimit: lineLimit, background: Color(uiColor: .systemBackground), onExpand: onExpand)
                    .font(.subheadline)
            } else {
                SelectableText(text: issue.text, onEdit: nil)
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
    let isNew: () -> Bool

    var body: some View {
        PostHeader(title: AttributedString(issue.title), isNew: isNew,
                   detail: "\(issue.author) · \(kind) #\(issue.id) · \(state)", date: issue.stateDate,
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

/// What holding a post's title brings up: the menu a held text has.
struct PostMenu: ViewModifier {
    let post: PostItem
    let link: RepoLink?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(EditMenu(actions: actions))
    }

    private var actions: [UIAction] {
        let copyTitle = String(localized: "Copy Title")
        var actions: [UIAction]
        let url: URL?
        switch post {
        case .commit(let commit):
            actions = [copy(commit.summary, name: copyTitle), copy(commit.id, name: String(localized: "Copy Commit Hash"))]
            url = link?.webURL(ofCommit: commit.id)
        case .branch:
            return []  // it has no post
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

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer { UILongPressGestureRecognizer() }

    func handleUIGestureRecognizerAction(_ gesture: UILongPressGestureRecognizer, context: Context) {
        guard gesture.state == .began, let view = gesture.view else { return }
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
    /// `nil` for a commit: it has no likes or comments.
    let issue: Issue?
    let onComments: () -> Void

    var body: some View {
        let isBookmarked = branches.bookmarked.contains(id)
        HStack(spacing: 20) {
            if let issue {
                if let count = issue.likeCount {
                    LikeButton(post: .issue(issue.id), loaded: Likes.Like(isOn: issue.isLiked, count: count),
                               projectID: branches.projectID, isNumberFirst: false)
                }
                Button { onComments() } label: {
                    CountLabel(count: issue.commentCount, symbolImage: "bubble.right", isNumberFirst: false)
                }
                    .accessibilityLabel("\(issue.commentCount) comments")
            }
            Spacer()
            PopButton(isOn: isBookmarked, isHeld: false, action: { branches.toggleBookmark(id) }) {
                Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(isBookmarked ? Color.orange : Color.primary)
            }
            .accessibilityLabel(isBookmarked ? "Remove Bookmark" : "Bookmark")
        }
        .font(.title3)
        .foregroundStyle(.primary)
        .buttonStyle(.borderless)  // each button, not the whole row
    }
}

private struct CountLabel: View {
    /// None for 0.
    let count: Int
    let symbolImage: String
    /// At the right edge: the symbols line up.
    let isNumberFirst: Bool

    var body: some View {
        HStack(spacing: 5) {
            if isNumberFirst { number }
            Image(systemName: symbolImage)
            if !isNumberFirst { number }
        }
    }

    @ViewBuilder private var number: some View {
        if count > 0 {
            Text(count, format: .number)
                .font(.subheadline)
                .monospacedDigit()
        }
    }
}

/// An issue's or a comment's. Held, it lists who reacted.
private struct LikeButton: View {
    let post: Likable
    let loaded: Likes.Like
    let projectID: String
    let isNumberFirst: Bool

    var body: some View {
        let likes = Likes.of(projectID)
        let like = likes.like(of: post, loaded: loaded)
        PopButton(isOn: like.isOn, isHeld: likes.listed != nil, action: { likes.toggle(post, loaded: loaded) }) {
            CountLabel(count: like.count, symbolImage: like.isOn ? "heart.fill" : "heart", isNumberFirst: isNumberFirst)
                .foregroundStyle(like.isOn ? Color.red : Color.primary)
                .contentShape(Rectangle().inset(by: -10))  // a comment's is small
        }
        .simultaneousGesture(LongPressGesture().onEnded { _ in
            if like.count > 0 { likes.listed = post }
        })
        .accessibilityAction(named: "Show Reactions") { if like.count > 0 { likes.listed = post } }
        .accessibilityLabel(like.isOn ? "Unlike" : "Like")
        .accessibilityValue("\(like.count) reactions")
    }
}

/// Its icon bounces as it's turned on, not off.
private struct PopButton<Label: View>: View {
    let isOn: Bool
    /// Letting go isn't a tap then.
    let isHeld: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pops = 0

    var body: some View {
        Button {
            if isHeld { return }
            if !isOn { pops += 1 }
            action()
        } label: {
            label().symbolEffect(.bounce, value: pops)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: pops)
    }
}

/// As you get to it, its green check is drawn. Its own view, as `ReadCheck`.
struct CaughtUpLabel: View {
    let place: FeedPlace

    var body: some View {
        let isDrawn = place.isCelebrated
        Label {
            Text("You’re All Caught Up")
        } icon: {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.green)
                .modifier(DrawnOn(isHidden: !isDrawn))
        }
        // Not if there was nothing to read.
        .sensoryFeedback(.success, trigger: isDrawn) { _, isDrawn in isDrawn && !place.read.isEmpty }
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

/// As its end gets near the top of the screen, a new post goes, and `ReadCheck` comes up in its place.
/// Scrolled back, it's just there again.
struct TurnsIntoCheck: ViewModifier {
    /// Asked as it's passed, before `onPassed` reads it: only the first time.
    let isOn: () -> Bool
    let onPassed: () -> Void
    @State private var isChecked = false

    func body(content: Content) -> some View {
        content
            .opacity(isChecked ? 0 : 1)
            .animation(isChecked ? .linear(duration: 0.2) : nil, value: isChecked)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 110 } action: { was, isNow in
                isChecked = isNow && isOn()
                if isNow, !was { onPassed() }
            }
    }
}

/// What's left of a new post that was scrolled past (`TurnsIntoCheck`) turns green, then into a check. Over
/// the feed, so it stays in place as the posts scroll on. Its own view, so the feed isn't drawn again for it.
struct ReadCheck: View {
    let place: FeedPlace
    let feedWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private struct Look {
        /// From 1, as the post, to 0, a circle.
        var stretch: CGFloat = 0
        var tick: CGFloat = 0
        var opacity = 0.0
    }

    var body: some View {
        KeyframeAnimator(initialValue: Look(), trigger: place.checks) { look in
            let stretch = reducesMotion ? 0 : look.stretch
            RoundedRectangle(cornerRadius: 17 * (1 - stretch))
                .fill(.green)
                .frame(width: 34 + (feedWidth - 34) * stretch, height: 34 + 17 * stretch)
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .scaleEffect(look.tick)
                }
                .opacity(look.opacity)
        } keyframes: { _ in
            KeyframeTrack(\.stretch) {
                MoveKeyframe(1)
                LinearKeyframe(1, duration: 0.1)
                LinearKeyframe(0, duration: 0.3, timingCurve: .easeInOut)
            }
            KeyframeTrack(\.tick) {
                MoveKeyframe(0)
                LinearKeyframe(0, duration: 0.25)
                SpringKeyframe(1, duration: 0.35, spring: .bouncy)
            }
            KeyframeTrack(\.opacity) {
                MoveKeyframe(0)
                LinearKeyframe(1, duration: 0.4)  // all green only once it's a circle
                LinearKeyframe(1, duration: 0.4)
                LinearKeyframe(0, duration: 0.25)
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: place.checks)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// "12 Unread". Its own view, as `ReadCheck`.
struct UnreadCapsule: View {
    let place: FeedPlace
    let isShown: Bool

    var body: some View {
        let count = place.unreadCount
        ZStack {
            if isShown, count > 0 {
                Text("\(Text.newDot) \(count) Unread")
                    .modifier(BlurIn())
                    .id(count)
                    .padding(.horizontal, 16)
                    .modifier(Floating())
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.floating, value: isShown && count > 0)
        .onChange(of: count > 0, initial: true) { if $1 { place.isCelebrated = false } }
    }
}

/// Over an issue's capsules, as one of them: it opens the field, and has what's written already.
struct CommentButton: View {
    static let height = StackCaption<EmptyView>.height
    let model: IssueModel
    @AppStorage private var draft: String

    init(model: IssueModel) {
        self.model = model
        _draft = AppStorage(wrappedValue: "", model.draftKey)
    }

    var body: some View {
        Button { model.isWriting = true } label: {
            Text(draft.isEmpty ? String(localized: "Add a comment…") : draft)
                .lineLimit(1)
                .foregroundStyle(draft.isEmpty ? .secondary : .primary)
                .font(.subheadline)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
                .contentShape(Capsule())
                .barGlass()
        }
        .buttonStyle(.plain)
    }
}

/// To add a comment to an issue, or to change one: on top of the keyboard, until it's sent or closed.
struct CommentField: View {
    let model: IssueModel
    let service: any IssueWriter
    /// A new one.
    let onSent: () -> Void
    @AppStorage private var draft: String
    @State private var isSending = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    init(model: IssueModel, service: any IssueWriter, onSent: @escaping () -> Void) {
        self.model = model
        self.service = service
        self.onSent = onSent
        _draft = AppStorage(wrappedValue: "", model.draftKey)
    }

    var body: some View {
        let isEditing = model.editing != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(isEditing ? "Editing Your Comment" : "New Comment")
                Spacer()
                Button("Close", systemImage: "xmark.circle.fill") { model.stopWriting() }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .disabled(isSending)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .buttonStyle(.borderless)
            .padding(.leading, 14)
            .padding(.trailing, 8)
            field(isEditing: isEditing)
        }
        .padding(10)
        .background(.bar, in: RoundedRectangle(cornerRadius: 28))
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .alert(isEditing ? "Couldn’t Edit the Comment" : "Couldn’t Send the Comment",
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
               presenting: errorMessage) { _ in
            Button("OK", role: .cancel) { isFocused = true }
        } message: { message in
            Text(message)
        }
    }

    private func field(isEditing: Bool) -> some View {
        let isLoading = isEditing && model.editing?.text == nil
        return HStack(alignment: .bottom, spacing: 10) {
            Group {
                if isLoading {
                    Text("Loading…")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField("Add a comment…", text: written, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($isFocused)
                        .disabled(isSending)
                        .id(isEditing)  // another field: autocorrect may still change the old one's text
                        .task { isFocused = true }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
            Button(action: send) {
                Group {
                    if isSending || isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: isEditing ? "checkmark.circle.fill" : "arrow.up.circle.fill").font(.title)
                    }
                }
                .frame(width: 36, height: 36)
            }
            .disabled(isSending || text.isEmpty)
            .accessibilityLabel(isEditing ? "Save" : "Send")
        }
    }

    /// The draft waits while a comment is changed.
    private var written: Binding<String> {
        guard model.editing != nil else { return $draft }
        return Binding { model.editing?.text ?? "" } set: { model.editing?.text = $0 }
    }

    private var text: String { written.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        isFocused = false  // or the keyboard comes back once the field is on again
        isSending = true
        Task {
            defer { isSending = false }
            do {
                if let editing = model.editing {
                    model.replace(try await service.edit(editing.number, on: model.id, text: text))
                } else {
                    model.add(try await service.comment(on: model.id, text: text))
                    draft = ""
                    onSent()
                }
                model.stopWriting()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Something that happened to an issue: with a small header, or a comment looks like the next post.
struct EventRow: View {
    let event: IssueEvent
    let projectID: String
    /// The last thing: highlighted.
    let isNew: Bool
    let lineLimit: Int?
    /// In the feed. `nil`: all of it, to select from.
    let onExpand: (() -> Void)?
    /// In the menu of a comment's text. `nil`: not there.
    let onEdit: (() -> Void)?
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
                    Group {
                        if let number = comment.number {
                            LikeButton(post: .comment(number), loaded: Likes.Like(isOn: comment.isLiked, count: comment.likeCount),
                                       projectID: projectID, isNumberFirst: true)
                        } else if comment.likeCount > 0 {
                            CountLabel(count: comment.likeCount, symbolImage: "heart", isNumberFirst: true)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.borderless)
                }
                if let onExpand {
                    CutText(text: comment.text, lineLimit: lineLimit, background: background, onExpand: onExpand)
                        .font(.subheadline)
                } else {
                    SelectableText(text: comment.text, onEdit: onEdit)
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
