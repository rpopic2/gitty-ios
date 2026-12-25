import Foundation
import Observation

/// How far a project's feed has been seen: the new posts are read oldest first, so one date tells.
@MainActor @Observable
final class FeedPlace {
    private static var all: [String: FeedPlace] = [:]

    static func of(_ projectID: String) -> FeedPlace {
        if let place = all[projectID] { return place }
        let place = FeedPlace(key: "feedPlace:" + projectID)
        all[projectID] = place
        return place
    }

    /// Later posts are listed as new. It stays as they're seen, so nothing moves while reading.
    var start = Date.distantPast
    @ObservationIgnored private let key: String

    private init(key: String) {
        self.key = key
    }

    /// The last post seen's. `nil` in a new project.
    private(set) var saved: Date? {
        get { UserDefaults.standard.object(forKey: key) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    func seen(_ date: Date) {
        if date > saved ?? .distantPast { saved = date }
    }

    func markAllSeen() {
        seen(.now)
        start = .now
    }
}
