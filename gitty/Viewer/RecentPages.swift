import Foundation

/// The pages opened lately in a project, the one left last first: each search lists its own before
/// anything's typed.
@MainActor @Observable
final class RecentPages: PerProject {
    nonisolated private struct Saved: Codable {
        var posts: [FindKind: [PostItem]] = [:]
        var cards: [SetAsidePage] = []
    }

    private var saved: Saved {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: key) }
    }
    private let key: String

    init(projectID: String) {
        key = "recentPages:" + projectID
        saved = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    func posts(of kind: FindKind) -> [PostItem] { saved.posts[kind] ?? [] }
    /// Files and symbols.
    var cards: [SetAsidePage] { saved.cards }

    func add(_ post: PostItem) {
        let kind: FindKind = switch post {
        case .commit: .commit
        case .branch: .branch
        case .issue: .issue
        }
        saved.posts[kind] = Self.first(post, of: posts(of: kind))
    }

    func addCard(_ card: SetAsidePage) {
        saved.cards = Self.first(card, of: cards)
    }

    private static func first<Page: Identifiable>(_ page: Page, of pages: [Page]) -> [Page] {
        Array(([page] + pages.filter { $0.id != page.id }).prefix(5))
    }
}
