import Foundation
import Observation

/// The space each project takes on this device: its clone or downloaded files, and its saved symbols.
/// Measuring walks the clone's folder, so it's saved, and done again only once something changed it
/// (`invalidate`), when the project's row next shows.
@MainActor @Observable
final class ProjectSizes {
    static let shared = ProjectSizes()

    private(set) var bytes: [String: Int64]
    /// Changed since measured: the old size shows until then.
    private(set) var stale: Set<String> = []
    @ObservationIgnored private var measuring: Set<String> = []

    private static let key = "projectSizes"

    private init() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: NSNumber] ?? [:]
        bytes = saved.mapValues(\.int64Value)
    }

    func needsMeasuring(_ projectID: String) -> Bool {
        bytes[projectID] == nil || stale.contains(projectID)
    }

    /// Measured again when its row next shows.
    func invalidate(_ projectID: String?) {
        guard let projectID, !projectID.isEmpty else { return }
        stale.insert(projectID)
    }

    /// The project's gone.
    func forget(_ projectID: String) {
        bytes[projectID] = nil
        stale.remove(projectID)
        save()
    }

    /// If it needs it. A change while it measures marks it again.
    func measure(_ project: ProjectInfo) async {
        let projectID = project.id
        guard needsMeasuring(projectID), !measuring.contains(projectID) else { return }
        measuring.insert(projectID)
        defer { measuring.remove(projectID) }
        stale.remove(projectID)
        bytes[projectID] = await Self.storedBytes(of: project)
        save()
    }

    private func save() {
        UserDefaults.standard.set(bytes.mapValues { NSNumber(value: $0) }, forKey: Self.key)
    }

    private static func storedBytes(of project: ProjectInfo) async -> Int64 {
        let projectID = project.id
        let record = await CloneStore.shared.record(forProject: projectID)
        var bytes = await Task.detached(priority: .utility) {
            (record.map { CloneIndex.shared.bytes(of: $0) } ?? 0) + ProjectSymbolIndex.savedBytes(projectID: projectID)
        }.value
        if record == nil, let prefix = project.rawURL(for: "")?.absoluteString {
            bytes += await DocumentStore.shared.downloadedBytes(under: prefix)
        }
        return bytes
    }
}
