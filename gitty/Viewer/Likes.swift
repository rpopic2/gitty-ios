import Foundation
import Observation

/// The issues and pull requests you liked in gitty: a like is a ❤️ reaction. One from the forge's own
/// site isn't known until it's tapped here.
@MainActor @Observable
final class Likes {
    private static var all: [String: Likes] = [:]

    static func of(_ projectID: String) -> Likes {
        if let likes = all[projectID] { return likes }
        let likes = Likes(projectID: projectID)
        all[projectID] = likes
        return likes
    }

    var errorMessage: String?
    /// By issue: the reaction, to take it back.
    private var reactions: [String: Int]
    /// They show as if they were sent already.
    private var sending: Set<Int> = []
    /// Until the issue is loaded again with another count.
    private var counts: [Int: (loaded: Int?, now: Int)] = [:]
    @ObservationIgnored private let projectID: String

    private init(projectID: String) {
        self.projectID = projectID
        reactions = UserDefaults.standard.dictionary(forKey: "likes:" + projectID) as? [String: Int] ?? [:]
    }

    func isLiked(_ issue: Issue) -> Bool {
        (reactions[String(issue.id)] != nil) != sending.contains(issue.id)
    }

    func count(of issue: Issue) -> Int {
        let count = sentCount(of: issue)
        guard sending.contains(issue.id) else { return count }
        return max(0, count + (isLiked(issue) ? 1 : -1))
    }

    private func sentCount(of issue: Issue) -> Int {
        if let count = counts[issue.id], count.loaded == issue.likeCount { count.now } else { issue.likeCount ?? 0 }
    }

    func toggle(_ issue: Issue) {
        guard sending.insert(issue.id).inserted else { return }
        Task {
            defer { sending.remove(issue.id) }
            let link = await ProjectStore.shared.project(id: projectID)?.forgeLink
            guard let service = link.flatMap({ $0.forge.issues(of: $0) as? any IssueWriter }) else { return }
            let key = String(issue.id)
            let count = sentCount(of: issue)
            do {
                if let reaction = reactions[key] {
                    try await service.unlike(issue.id, reaction: reaction)
                    reactions[key] = nil
                    counts[issue.id] = (issue.likeCount, max(0, count - 1))
                } else {
                    let like = try await service.like(issue.id)
                    reactions[key] = like.reaction
                    counts[issue.id] = (issue.likeCount, like.isNew ? count + 1 : count)
                }
                UserDefaults.standard.set(reactions, forKey: "likes:" + projectID)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
