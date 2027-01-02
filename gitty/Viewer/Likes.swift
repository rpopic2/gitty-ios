import Foundation
import Observation

/// The likes changed here, shown at once: what was loaded before doesn't have them.
@MainActor @Observable
final class Likes: PerProject {
    struct Like: Equatable {
        let isOn: Bool
        let count: Int
    }

    var errorMessage: String?
    /// Whose reactions are listed.
    var listed: Likable?
    /// Until it's loaded again with another one.
    private var changed: [Likable: (loaded: Like, now: Like)] = [:]
    @ObservationIgnored private var sending: Set<Likable> = []
    @ObservationIgnored private let projectID: String

    init(projectID: String) {
        self.projectID = projectID
    }

    func like(of post: Likable, loaded: Like) -> Like {
        if let change = changed[post], change.loaded == loaded { return change.now }
        return loaded
    }

    func toggle(_ post: Likable, loaded: Like) {
        guard let service = RepoLink.ofProject(projectID)?.issues as? any IssueWriter,
              sending.insert(post).inserted else { return }
        let old = like(of: post, loaded: loaded)
        let new = Like(isOn: !old.isOn, count: max(0, old.count + (old.isOn ? -1 : 1)))
        changed[post] = (loaded, new)
        Task {
            do {
                try await service.like(post, isOn: new.isOn)
            } catch {
                changed[post] = (loaded, old)
                errorMessage = error.localizedDescription
            }
            sending.remove(post)
        }
    }
}
