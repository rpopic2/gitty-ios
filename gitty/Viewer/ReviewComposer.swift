import SwiftUI
import UIKit

/// The one being written, and the last one shared.
nonisolated struct ProjectReview: Codable, Equatable, Sendable {
    var text = ""
    var commentCount = 0
    var shared: SharedReview?

    var hasDraft: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

nonisolated struct SharedReview: Codable, Equatable, Sendable, Identifiable {
    var id: Date { date }
    let text: String
    let commentCount: Int
    let date: Date
}

/// The reviews being written, one per project, kept across launches.
@MainActor @Observable
final class ReviewDraft {
    /// The review in the composer.
    private var projectID = ""
    private var reviews: [String: ProjectReview] {
        didSet { save() }
    }

    var text: String {
        get { reviews[projectID]?.text ?? "" }
        set { reviews[projectID, default: ProjectReview()].text = newValue }
    }

    /// Swiped down, the draft is kept: Review in the bar's menu, or To Do, opens it again.
    var isComposing = false
    /// Changes whenever the cursor should go to the end of the text.
    private(set) var cursorRequest = UUID()

    private static let reviewsKey = "projectReviews"

    init() {
        reviews = UserDefaults.standard.data(forKey: Self.reviewsKey)
            .flatMap { try? JSONDecoder().decode([String: ProjectReview].self, from: $0) } ?? [:]
    }

    var hasDraft: Bool { reviews[projectID]?.hasDraft ?? false }

    func review(for projectID: String) -> ProjectReview {
        reviews[projectID] ?? ProjectReview()
    }

    /// Added at the end of its project's review; the composer opens, cursor ready.
    /// - Parameter block: `ReviewText`'s.
    func add(_ block: String, projectID: String) {
        self.projectID = projectID
        var review = reviews[projectID] ?? ProjectReview()
        if !review.hasDraft { review.commentCount = 0 }
        review.text = ReviewText.appending(block, to: review.text)
        review.commentCount += 1
        reviews[projectID] = review
        cursorRequest = UUID()
        isComposing = true
    }

    func open(projectID: String) {
        self.projectID = projectID
        cursorRequest = UUID()
        isComposing = true
    }

    /// It becomes the last shared review; the next comment starts a new one.
    func didShare() {
        var review = reviews[projectID] ?? ProjectReview()
        review.shared = SharedReview(text: review.text, commentCount: review.commentCount, date: .now)
        review.text = ""
        review.commentCount = 0
        reviews[projectID] = review
        isComposing = false
    }

    /// The one in progress.
    func delete(projectID: String) {
        reviews[projectID]?.text = ""
        reviews[projectID]?.commentCount = 0
        if projectID == self.projectID {
            isComposing = false
        }
        clean(projectID)
    }

    func deleteShared(projectID: String) {
        reviews[projectID]?.shared = nil
        clean(projectID)
    }

    /// A project with nothing left goes from the saved reviews.
    private func clean(_ projectID: String) {
        if let review = reviews[projectID], !review.hasDraft, review.shared == nil { reviews[projectID] = nil }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(reviews) { UserDefaults.standard.set(data, forKey: Self.reviewsKey) }
    }
}

/// The review, as a sheet like Mail's compose window: Share when done, or swipe down to go on with it later.
struct ReviewComposer: View {
    let draft: ReviewDraft

    var body: some View {
        @Bindable var draft = draft
        NavigationStack {
            ReviewTextView(text: $draft.text, cursorRequest: draft.cursorRequest)
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle("Review")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Share", systemImage: "square.and.arrow.up") { share() }
                            .disabled(!draft.hasDraft)
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }

    /// Once it's shared (not cancelled), the review is done.
    private func share() {
        let draft = draft
        TextSharer.share(draft.text) { completed in
            if completed { draft.didShare() }
        }
    }
}

/// Monospaced, with smart quotes and dashes off so code stays code.
private struct ReviewTextView: UIViewRepresentable {
    @Binding var text: String
    let cursorRequest: UUID

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.font = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular))
        textView.adjustsFontForContentSizeCategory = true
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.autocapitalizationType = .sentences
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.delegate = context.coordinator
        textView.text = text
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.text = $text
        if textView.text != text { textView.text = text }
        guard context.coordinator.cursorRequest != cursorRequest else { return }
        context.coordinator.cursorRequest = cursorRequest
        // After the sheet has appeared: the cursor at the end, scrolled into view, keyboard up.
        DispatchQueue.main.async {
            let end = (textView.text as NSString).length
            textView.selectedRange = NSRange(location: end, length: 0)
            textView.becomeFirstResponder()
            textView.scrollRangeToVisible(textView.selectedRange)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var cursorRequest: UUID?

        init(text: Binding<String>) {
            self.text = text
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
        }
    }
}

/// Presented over whatever is on screen.
@MainActor
enum TextSharer {
    /// - Parameter completion: `true` once it was shared (or copied), `false` if cancelled.
    static func share(_ text: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard let top = topViewController() else { return }
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            Task { @MainActor in completion(completed) }
        }
        if let popover = controller.popoverPresentationController {
            // iPad: point at where the Share button is.
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.maxX - 40, y: top.view.safeAreaInsets.top + 22,
                                        width: 1, height: 1)
            popover.permittedArrowDirections = .up
        }
        top.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

/// Read it or share it again.
struct SharedReviewView: View {
    let review: SharedReview

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(review.text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .navigationTitle("Last Shared Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Share", systemImage: "square.and.arrow.up") {
                        TextSharer.share(review.text) { _ in }
                    }
                }
            }
        }
    }
}
