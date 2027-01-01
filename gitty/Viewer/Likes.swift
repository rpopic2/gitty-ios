import Foundation
import Observation

/// The likes changed here, shown at once: the issues loaded before don't have them.
@MainActor @Observable
final class Likes {
    private static var all: [String: Likes] = [:]

    static func of(_ projectID: String) -> Likes {
        if let likes = all[projectID] { return likes }
        let likes = Likes(projectID: projectID)
        all[projectID] = likes
        return likes
    }

    struct Like: Equatable {
        let isOn: Bool
        let count: Int
    }

    var errorMessage: String?
    /// By issue, until it's loaded again with another one.
    private var changed: [Int: (loaded: Like, now: Like)] = [:]
    @ObservationIgnored private var sending: Set<Int> = []
    @ObservationIgnored private let projectID: String

    private init(projectID: String) {
        self.projectID = projectID
    }

    func like(of issue: Issue) -> Like {
        let loaded = Like(isOn: issue.isLiked, count: issue.likeCount ?? 0)
        if let change = changed[issue.id], change.loaded == loaded { return change.now }
        return loaded
    }

    func toggle(_ issue: Issue) {
        guard let service = RepoLink.ofProject(projectID)?.issues as? any IssueWriter,
              sending.insert(issue.id).inserted else { return }
        let loaded = Like(isOn: issue.isLiked, count: issue.likeCount ?? 0)
        let old = like(of: issue)
        let new = Like(isOn: !old.isOn, count: max(0, old.count + (old.isOn ? -1 : 1)))
        changed[issue.id] = (loaded, new)
        Task {
            do {
                try await service.like(issue.id, isOn: new.isOn)
            } catch {
                changed[issue.id] = (loaded, old)
                errorMessage = error.localizedDescription
            }
            sending.remove(issue.id)
        }
    }
}
