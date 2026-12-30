import SwiftUI

/// What the feed lists.
struct FeedFilter: Equatable {
    enum Kind: String, CaseIterable {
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

    var hidden: Set<Kind> = []
    var showsOnlyBookmarks = false
    /// Seen or not. In every project.
    var showsAll = UserDefaults.standard.bool(forKey: "feedShowsAll") {
        didSet { UserDefaults.standard.set(showsAll, forKey: "feedShowsAll") }
    }

    private static let timelineImage = "calendar.day.timeline.left"
    /// The button's.
    var symbolImage: String { showsAll ? Self.timelineImage : "line.3.horizontal.decrease" }
    var isOn: Bool { showsOnlyBookmarks || showsAll || !hidden.isEmpty }

    /// Its menu: the kinds from the top down, a line, then the rest, nearest the button.
    static func menu(_ filter: Binding<FeedFilter>, projectID: String) -> [FanItem] {
        [FanItem(id: "bookmarks", title: String(localized: "Only Bookmarks"), symbolImage: "bookmark",
                 isTicked: filter.wrappedValue.showsOnlyBookmarks,
                 action: { filter.wrappedValue.showsOnlyBookmarks.toggle() }),
         FanItem(id: "all", title: String(localized: "Full Timeline"), symbolImage: timelineImage,
                 isTicked: filter.wrappedValue.showsAll, action: { filter.wrappedValue.showsAll.toggle() }),
         FanItem(id: "seen", title: String(localized: "Mark All as Seen"), symbolImage: "checkmark.circle",
                 action: { FeedPlace.of(projectID).markAllSeen() })]
            + Kind.allCases.reversed().map { kind in
                FanItem(id: kind.title, title: kind.title, symbolImage: kind.symbolImage,
                        isTicked: !filter.wrappedValue.hidden.contains(kind),
                        action: { filter.wrappedValue.hidden.formSymmetricDifference([kind]) })
            }
    }
}
