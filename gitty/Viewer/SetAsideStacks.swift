import SwiftUI
import UIKit

// MARK: - Kept

/// A page of a stack set aside, as it's kept across launches: enough to make it again. (While
/// the app runs, the pages themselves are kept, as they were; see `CodeScreen`.)
nonisolated struct SetAsidePage: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case card, search, occurrences, history, branches = "diffs" }

    var kind: Kind
    /// A card's or a History page's file, from where the project's files are (`collapseScope`): the
    /// same on another branch. A branch's History has none.
    var path: String? = nil
    /// A card's: the symbol it was on (`nil`: the whole file).
    var symbol: SymbolRef? = nil
    /// A diff's card: the file's changes.
    var part: DiffPart? = nil
    /// A search's or Occurrences' text (a diff's name).
    var query: String? = nil
    /// A diff's page (kept as a search's, named by its query): what it compares.
    var diff: DiffSpec? = nil
    /// A card's: where its page was left.
    var anchor: PageAnchor? = nil
}

/// A symbol, kept. Files change, so it's kept by name: it's the symbol of that kind and
/// name in its file, the one nearest where it was when several share the name (overloads).
nonisolated struct SymbolRef: Codable, Hashable, Sendable {
    let name: String
    /// `CodeSymbol.Kind`'s raw value.
    let kind: String
    /// Where it started in its file (UTF-16).
    let location: Int
}

/// A card stack set aside (swiped up from a card's caption), to come
/// back to from the chip over the bar.
nonisolated struct SetAsideStack: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var pages: [SetAsidePage]
    /// The top page's: the chip names it.
    var title: String
    var symbolImage: String
    /// How many cards (search and Occurrences pages don't count, as in the stack's icon).
    var cardCount: Int
}

/// The stacks set aside, for each place (a project), oldest first, kept
/// on this device.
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

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(stacks: stacks)) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
