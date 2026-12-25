import Foundation
import Observation

/// How far a project's feed has been seen: everything up to a date, and a few posts after it. The date
/// moves up to the oldest post that's still new, so there are few.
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
    @ObservationIgnored private let projectID: String

    private init(projectID: String) {
        self.projectID = projectID
    }

    private var savedDate: Date? {
        get { UserDefaults.standard.object(forKey: "feedPlace:" + projectID) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "feedPlace:" + projectID) }
    }

    private var savedSeen: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "feedSeen:" + projectID) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "feedSeen:" + projectID) }
    }

    func isNew(_ post: Post) -> Bool {
        post.date > date && !seen.contains(post.key)
    }

    func see(_ post: Post) {
        if isNew(post) { savedSeen.insert(post.key) }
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
        guard isComplete else { return }
        let oldestNew = posts.filter { isNew($0) }.map(\.date).min() ?? .distantFuture
        date = max(date, dates.first { $0 < oldestNew } ?? .distantPast)
        seen.formIntersection(posts.filter { $0.date > date }.map(\.key))
        savedDate = date
        savedSeen = seen
    }
}
