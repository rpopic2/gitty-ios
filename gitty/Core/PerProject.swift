import Foundation

/// One for each project, for the whole app, until the project is deleted.
@MainActor
protocol PerProject: AnyObject {
    init(projectID: String)
}

/// Each project's, by their type.
@MainActor private var made: [String: [ObjectIdentifier: any PerProject]] = [:]

extension PerProject {
    static func of(_ projectID: String) -> Self {
        if let known = made[projectID]?[ObjectIdentifier(self)] as? Self { return known }
        let new = Self(projectID: projectID)
        made[projectID, default: [:]][ObjectIdentifier(self)] = new
        return new
    }

    /// Those made so far.
    static var all: [Self] { made.values.compactMap { $0[ObjectIdentifier(self)] as? Self } }
}

/// The project's gone.
@MainActor
func forgetObjects(of projectID: String) {
    made[projectID] = nil
}
