import Foundation
import Observation

/// How far a project's feed has been seen, both ways. Forward: everything up to a date, and a few posts
/// after it (the date moves up to the oldest post that's still new, so there are few). Back, under You're
/// All Caught Up: down to a date.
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
    private(set) var explored = Date.distantFuture
    /// Another one each time it's arranged.
    private(set) var arrangement = 0
    /// Scrolled past since then.
    @ObservationIgnored var passed: Set<String> = []
    /// Seen since then (`Post.key`).
    private(set) var read: Set<String> = []
    /// The new ones the feed lists, read or not.
    var listedNew: Set<String> = []
    var unreadCount: Int { listedNew.subtracting(read).count }
    /// How many times `ReadCheck` came up.
    var checks = 0
    /// What was read when You're All Caught Up last bounced: only once for each time.
    @ObservationIgnored var celebrated: Set<String> = []
    @ObservationIgnored private let projectID: String

    private init(projectID: String) {
        self.projectID = projectID
    }

    private(set) var savedDate: Date? {
        get { UserDefaults.standard.object(forKey: "feedPlace:" + projectID) as? Date }
        set { CloudSync.save(newValue, forKey: "feedPlace:" + projectID) }
    }

    /// It was read before.
    var isStarted: Bool { savedDate != nil }

    private var savedSeen: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "feedSeen:" + projectID) ?? []) }
        set { CloudSync.save(Array(newValue), forKey: "feedSeen:" + projectID) }
    }

    /// With the page of the last issue explored.
    private var savedExplored: (date: Date, page: Int)? {
        get {
            let saved = UserDefaults.standard.dictionary(forKey: "feedExplored:" + projectID)
            guard let date = saved?["date"] as? Date, let page = saved?["page"] as? Int else { return nil }
            return (date, page)
        }
        set {
            let value: [String: Any]? = newValue.map { ["date": $0.date, "page": $0.page] }
            CloudSync.save(value, forKey: "feedExplored:" + projectID)
        }
    }

    /// Where to go on listing issues from.
    var page: Int { savedExplored?.page ?? 1 }

    func isNew(_ post: Post) -> Bool {
        post.date > date && !seen.contains(post.key)
    }

    func see(_ post: Post) {
        guard isNew(post) else { return }
        savedSeen.insert(post.key)
        read.insert(post.key)
    }

    /// Its date changed, but nothing in it: if it was seen, it isn't new.
    func keepSeen(_ id: String, from old: Date, to date: Date) {
        guard old <= savedDate ?? .distantPast || savedSeen.contains(Post(id: id, date: old).key) else { return }
        let key = Post(id: id, date: date).key
        savedSeen.insert(key)
        seen.insert(key)
    }

    func isToExplore(_ post: Post) -> Bool {
        !isNew(post) && post.date < explored
    }

    /// - Parameter page: an issue's.
    func explore(_ post: Post, page: Int?) {
        savedExplored = (min(savedExplored?.date ?? .distantFuture, post.date), max(self.page, page ?? 1))
    }

    func markAllSeen() {
        savedDate = .now
        savedSeen = []
        date = .now
        seen = []
        read = []
        arrangement += 1
    }

    /// Nothing is new in a new project.
    /// - Parameter end: how far back they're all listed.
    func arrange(end: Date) {
        date = savedDate ?? .now
        seen = savedSeen
        passed = []
        read = []
        explored = savedExplored?.date ?? .distantFuture
        cut(at: end)
        arrangement += 1
    }

    /// The new posts may go back further than what's listed. The rest of them count as seen, and are
    /// explored: from there on, all are again. The first time too.
    private func cut(at end: Date) {
        guard end > date || savedExplored == nil else { return }
        date = max(date, end)
        explored = date.addingTimeInterval(1)  // from the one at the date on
        savedExplored = (explored, 1)
    }

    /// For the next time, once they're all here: what's listed now stays as it is.
    func save(_ posts: [Post], end: Date) {
        cut(at: end)
        // It may have been saved since the list was arranged: those before that aren't in `savedSeen` anymore.
        let start = max(date, savedDate ?? date), read = savedSeen
        let oldestNew = posts.filter { $0.date > start && !read.contains($0.key) }.map(\.date).min() ?? .distantFuture
        let last = max(start, posts.map(\.date).filter { $0 < oldestNew }.max() ?? .distantPast)
        savedDate = last
        savedSeen = read.intersection(posts.filter { $0.date > last }.map(\.key))
    }
}
