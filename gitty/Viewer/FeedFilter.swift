import SwiftUI

/// What the feed lists.
struct FeedFilter {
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

    var hidden: Set<Kind> = []
    var showsOnlyBookmarks = false

    var isOn: Bool { showsOnlyBookmarks || !hidden.isEmpty }

    /// Its menu: the kinds from the top down, the bookmarks nearest the button.
    static func menu(_ filter: Binding<FeedFilter>) -> [FanItem] {
        [FanItem(id: "bookmarks", title: String(localized: "Only Bookmarks"), symbolImage: "bookmark",
                 isTicked: filter.wrappedValue.showsOnlyBookmarks,
                 action: { filter.wrappedValue.showsOnlyBookmarks.toggle() })]
            + Kind.allCases.reversed().map { kind in
                FanItem(id: kind.title, title: kind.title, symbolImage: kind.symbolImage,
                        isTicked: !filter.wrappedValue.hidden.contains(kind),
                        action: { filter.wrappedValue.hidden.formSymmetricDifference([kind]) })
            }
    }
}
