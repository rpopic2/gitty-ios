import SwiftUI
import UIKit

// MARK: - Kept

/// A page of a stack set aside, as kept across launches: enough to make it again. (While the app runs,
/// the pages themselves are kept; see `CodeScreen`.)
nonisolated struct SetAsidePage: Codable, Hashable, Sendable {
    /// `project`: from before it was a level. Without it, none of the stacks kept could be read.
    enum Kind: String, Codable, Sendable { case card, search, occurrences, history, project = "diffs", issue, image, find }

    var kind: Kind
    /// From where the project's files are, so it's the same on another branch. `nil` for a branch's
    /// History.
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
    /// Search and Occurrences pages don't count, as in the stack's icon.
    var cardCount: Int
}

/// For each project, oldest first, kept on this device.
@MainActor @Observable
final class SetAsideStore {
    static let shared = SetAsideStore()

    private struct Saved: Codable {
        var stacks: [String: [SetAsideStack]] = [:]
    }

    private(set) var stacks: [String: [SetAsideStack]]
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "setAsideStacks"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        stacks = saved?.stacks ?? [:]
    }

    func stacks(at place: String) -> [SetAsideStack] {
        stacks[place] ?? []
    }

    func add(_ stack: SetAsideStack, at place: String) {
        stacks[place, default: []].append(stack)
        save()
    }

    func remove(_ id: UUID, at place: String) {
        stacks[place]?.removeAll { $0.id == id }
        if stacks[place]?.isEmpty == true { stacks[place] = nil }
        save()
    }

    func removeAll(at place: String) {
        stacks[place] = nil
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(stacks: stacks)) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
