import Foundation
import Observation

/// How far a project's feed has been seen, both ways. Forward: everything up to a date, and a few posts
/// after it (the date moves up to the oldest post that's still new, so there are few). Back, under You're
/// All Caught Up: down to a date for each kind of post, as a filter may leave some out.
@MainActor @Observable
final class FeedPlace {
    private static var all: [String: FeedPlace] = [:]

    static func of(_ projectID: String) -> FeedPlace {
        if let place = all[projectID] { return place }
        let place = FeedPlace(projectID: projectID)
        all[projectID] = place
        return place
    }

    struct Post {
        let id: String
        let date: Date

        /// A branch or an issue that changes is another one.
        var key: String { "\(id)@\(Int(date.timeIntervalSince1970))" }
    }

    /// As the list was last arranged. They stay as posts are seen, so nothing moves while reading.
    private var date = Date.distantPast
    private var seen: Set<String> = []
    private var explored: [String: Date] = [:]
    /// Scrolled past since then.
    @ObservationIgnored var passed: Set<String> = []
    @ObservationIgnored private let projectID: String

    private init(projectID: String) {
        self.projectID = projectID
    }

    private var savedDate: Date? {
        get { UserDefaults.standard.object(forKey: "feedPlace:" + projectID) as? Date }
        set { CloudSync.save(newValue, forKey: "feedPlace:" + projectID) }
    }

    private var savedSeen: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "feedSeen:" + projectID) ?? []) }
        set { CloudSync.save(Array(newValue), forKey: "feedSeen:" + projectID) }
    }

    private var savedExplored: [String: Date] {
        get { UserDefaults.standard.dictionary(forKey: "feedExplored:" + projectID) as? [String: Date] ?? [:] }
        set { CloudSync.save(newValue, forKey: "feedExplored:" + projectID) }
    }

    /// The page of the last one explored, for issues and pull requests.
    private var savedPages: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "feedPages:" + projectID) as? [String: Int] ?? [:] }
        set { CloudSync.save(newValue, forKey: "feedPages:" + projectID) }
    }

    /// Suggested issues, each once unless it changes.
    private(set) var suggested: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "feedSuggested:" + projectID) ?? []) }
        set { CloudSync.save(Array(newValue), forKey: "feedSuggested:" + projectID) }
    }

    func sawSuggested(_ post: Post) { suggested.insert(post.key) }

    func isNew(_ post: Post) -> Bool {
        post.date > date && !seen.contains(post.key)
    }

    func see(_ post: Post) {
        if isNew(post) { savedSeen.insert(post.key) }
    }

    func isToExplore(_ post: Post, _ kind: FeedFilter.Kind) -> Bool {
        !isNew(post) && post.date < explored[kind.rawValue] ?? .distantFuture
    }

    /// Nothing from here on is to explore.
    func exploredEnd(of kinds: [FeedFilter.Kind]) -> Date {
        kinds.compactMap { explored[$0.rawValue] }.max() ?? .distantFuture
    }

    /// Where to go on listing them from.
    func page(of kinds: [FeedFilter.Kind]) -> Int {
        kinds.filter { $0 == .issues || $0 == .pullRequests }.map { savedPages[$0.rawValue] ?? 1 }.min() ?? 1
    }

    /// - Parameters:
    ///   - kinds: those listed down to the post.
    ///   - page: an issue's.
    func explore(_ post: Post, kinds: [FeedFilter.Kind], page: Int?) {
        var explored = savedExplored, pages = savedPages
        for kind in kinds {
            explored[kind.rawValue] = min(explored[kind.rawValue] ?? .distantFuture, post.date)
            if let page { pages[kind.rawValue] = max(pages[kind.rawValue] ?? 1, page) }
        }
        savedExplored = explored
        savedPages = pages
    }

    func markAllSeen() {
        savedDate = .now
        savedSeen = []
        date = .now
        seen = []
    }

    /// - Parameters:
    ///   - end: how far back they're all listed: older ones count as seen.
    ///   - newCount: of the latest, new in a new project.
    ///   - isComplete: some may be missing if not, so the date stays.
    func arrange(_ posts: [Post], end: Date, newCount: Int, isComplete: Bool) {
        let dates = posts.map(\.date).sorted(by: >)
        date = max(savedDate ?? dates.dropFirst(newCount).first ?? .distantPast, end)
        seen = savedSeen
        passed = []
        explored = savedExplored
        guard isComplete else { return }
        if explored.isEmpty {
            let start = date.addingTimeInterval(1)  // from the one at the date on
            explored = Dictionary(uniqueKeysWithValues: FeedFilter.Kind.allCases.map { ($0.rawValue, start) })
            savedExplored = explored
        }
        let oldestNew = posts.filter { isNew($0) }.map(\.date).min() ?? .distantFuture
        date = max(date, dates.first { $0 < oldestNew } ?? .distantPast)
        seen.formIntersection(posts.filter { $0.date > date }.map(\.key))
        savedDate = date
        savedSeen = seen
    }
}
