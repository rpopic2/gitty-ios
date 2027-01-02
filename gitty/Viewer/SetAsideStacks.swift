import SwiftUI

// MARK: - Kept

/// A page of a stack set aside, as kept across launches: enough to make it again. (While the app runs,
/// the pages themselves are kept; see `CodeScreen`.)
nonisolated struct SetAsidePage: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case card, search, occurrences, issue, image, find }

    var kind: Kind
    /// From where the project's files are, so it's the same on another branch. A file's history has
    /// it from the repository's root.
    var path: String? = nil
    /// The symbol a card was on (`nil`: the whole file).
    var symbol: SymbolRef? = nil
    var part: DiffPart? = nil
    /// A search's or Occurrences' text, a diff's name, an issue's number, or an image's `Reference`.
    var query: String? = nil
    /// What a search is for, but for symbols.
    var find: FindKind? = nil
    /// A diff's page: what it compares.
    var diff: DiffSpec? = nil
    /// Where a card's page was left.
    var anchor: PageAnchor? = nil
}

/// A card's, for those opened lately: wherever it was left.
nonisolated extension SetAsidePage: Identifiable {
    var id: [String?] { [path, symbol?.kind, symbol?.name] }
}

/// A symbol kept by name, as files change: the one of that kind and name in its file, nearest where it
/// was when several share the name.
nonisolated struct SymbolRef: Codable, Hashable, Sendable {
    let name: String
    /// `CodeSymbol.Kind`'s raw value.
    let kind: String
    /// Where it started in its file (UTF-16).
    let location: Int
}

/// To come back to from the bar's menu.
nonisolated struct SetAsideStack: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var pages: [SetAsidePage]
    var title: String
    var symbolImage: String
}

/// A project's, kept on this device.
@MainActor @Observable
final class SetAsideStore: PerProject {
    /// Oldest first.
    private(set) var stacks: [SetAsideStack] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(stacks), forKey: key) }
    }
    private let key: String

    init(projectID: String) {
        key = "setAsideStacks:" + projectID
        stacks = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([SetAsideStack].self, from: $0) } ?? []
    }

    func add(_ stack: SetAsideStack) {
        stacks.append(stack)
    }

    func remove(_ id: UUID) {
        stacks.removeAll { $0.id == id }
    }
}
