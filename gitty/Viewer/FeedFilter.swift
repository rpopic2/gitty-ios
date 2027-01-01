import SwiftUI

/// What the feed lists.
struct FeedFilter: Equatable {
    enum Kind: CaseIterable {
        case issues, pullRequests, commits, branches

        var title: String {
            switch self {
            case .issues: String(localized: "Issues")
            case .pullRequests: String(localized: "Pull Requests")
            case .commits: String(localized: "Commits")
            case .branches: String(localized: "Branches")
            }
        }

        var symbolImage: String {
            switch self {
            case .issues: "smallcircle.filled.circle"
            case .pullRequests: "arrow.triangle.pull"
            case .commits: "plusminus"
            case .branches: "arrow.triangle.branch"
            }
        }
    }

    /// The only one listed (`nil`: all are).
    var only: Kind?
    /// Seen or not. In every project.
    var showsAll = UserDefaults.standard.bool(forKey: "feedShowsAll") {
        didSet { UserDefaults.standard.set(showsAll, forKey: "feedShowsAll") }
    }

    private static let timelineImage = "calendar.day.timeline.left"
    /// The button's.
    var symbolImage: String { showsAll ? Self.timelineImage : "line.3.horizontal.decrease" }
    var isOn: Bool { showsAll || only != nil }

    func lists(_ kind: Kind) -> Bool { only == nil || only == kind }

    /// Its menu: the kinds from the top down, one at a time, a line, then the rest, nearest the button.
    static func menu(_ filter: Binding<FeedFilter>, projectID: String) -> [[FanItem]] {
        let kinds: [Kind?] = [nil] + Kind.allCases.map(Optional.some)
        return [[FanItem(id: "all", title: String(localized: "Full Timeline"), symbolImage: timelineImage,
                         isTicked: filter.wrappedValue.showsAll, action: { filter.wrappedValue.showsAll.toggle() }),
                 FanItem(id: "seen", title: String(localized: "Mark All as Seen"), symbolImage: "checkmark.circle",
                         action: {
                             FeedPlace.of(projectID).markAllSeen()
                             UnseenCommits.shared.markAllSeen(in: projectID)
                             let branches = ProjectBranches.of(projectID)
                             branches.markRead(Array(branches.unread))
                         })],
                kinds.reversed().map { kind in
                    let title = kind?.title ?? String(localized: "Everything")
                    return FanItem(id: title, title: title, symbolImage: kind?.symbolImage ?? "square.stack",
                                   isCurrent: filter.wrappedValue.only == kind, action: { filter.wrappedValue.only = kind })
                }]
    }
}
