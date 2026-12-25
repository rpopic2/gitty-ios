import Foundation
import Observation

/// What a diff's page of the stack shows: the files it changes, and each one's hunks once its title
/// shows. A comparison's changes in place (`compare`), from its info. The page looks like a search's
/// results (`StackResultsView`), with the diff's name in the capsule.
@MainActor @Observable
final class DiffModel: ResultsPageSearch, StackPageContent {
    /// What its page zooms out of.
    let source: AnyHashable
    private(set) var spec: DiffSpec
    /// Its name.
    private(set) var query: String
    /// The files the project's filter lets through: each one's entry, then its hunks once they're
    /// read (`loadHunks`).
    private(set) var results: [CodeSymbol] = []
    /// The name `results` are for.
    private(set) var resultsQuery = ""
    /// Up with each set of files or hunks.
    private(set) var version = 0
    /// Its files aren't listed yet.
    private(set) var isPending = true
    /// Why it couldn't be shown (a side not downloaded, say: its info offers Download).
    private(set) var failure: (any Error)?
    /// What's collapsed on its page: its own, starting with nothing.
    @ObservationIgnored let collapsed = CollapsedCodeStore.temporary()

    /// How many files it changes in the whole repository, the project's folder and filter aside.
    @ObservationIgnored private var changeCount = 0
    /// All its cards: `results` are those the project's filter lets through.
    @ObservationIgnored private var cards: [CodeSymbol] = []
    /// What reading a file's hunks needs.
    @ObservationIgnored private var contents: (project: ProjectInfo, sides: DiffSides, changes: [String: GitChange])?
    /// The hunks being read, by file.
    @ObservationIgnored private var hunkLoads: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let model: CodeDocumentModel

    init(_ spec: DiffSpec, name: String, source: AnyHashable, model: CodeDocumentModel) {
        self.spec = spec
        self.source = source
        self.model = model
        query = name
        load()
    }

    /// No stack has its page anymore: stops reading.
    deinit { task?.cancel() }

    var symbolName: String { "plusminus" }
    var note: String? { failure?.localizedDescription }

    /// With no files shown: none changed, or none in the project's folder and filter.
    var emptyMessage: (title: String, detail: String)? {
        if let failure {
            return (String(localized: "Couldn’t Show the Diff"), failure.localizedDescription)
        }
        if changeCount == 0 {
            return (String(localized: "No Changes"), String(localized: "No files differ."))
        }
        let detail = changeCount == 1
            ? String(localized: "The file it changes is outside the project’s folder or filter.")
            : String(localized: "The \(changeCount.formatted()) files it changes are outside the project’s folder or filter.")
        return (String(localized: "No Files Shown"), detail)
    }

    /// Something to download first: its info has the button.
    var needsDownload: Bool {
        switch failure as? CloneError {
        case .notFetched?, .historyTooShort?: true
        default: false
        }
    }

    var projectID: String? { model.symbolsProjectID }

    /// The files shown (each one's entry), in its order.
    var files: [CodeSymbol] { results.filter { $0.kind == .file } }

    /// Another comparison on the same page (a side changed in its info, or swapped).
    func compare(_ comparison: GitComparison) {
        spec = DiffSpec(source: .comparison(base: comparison.base, head: comparison.head))
        query = DiffSpec.name(for: spec.source)
        load()
    }

    /// The files it changes, from the clone (or GitHub, for a Web project); each one's hunks when
    /// its title shows (`loadHunks`). Again, once what was missing is downloaded.
    func load() {
        task?.cancel()
        for load in hunkLoads.values { load.cancel() }  // the sides' before
        hunkLoads = [:]
        contents = nil  // the files still showing don't read theirs
        isPending = true
        let spec = spec, name = query, model = model
        task = Task { [weak self] in
            var cards: [CodeSymbol] = []
            var total = 0
            var failure: (any Error)?
            var contents: (project: ProjectInfo, sides: DiffSides, changes: [String: GitChange])?
            if let project = await model.findProject() {  // perhaps not known yet, as the app opens
                do {
                    let (sides, changes, all) = try await DiffContents.changes(spec, project: project)
                    total = all
                    cards = changes.compactMap { DiffContents.entry(for: $0, project: project, sides: sides) }
                    contents = (project, sides, Dictionary(changes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }))
                } catch {
                    failure = error
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.contents = contents
            self.cards = cards
            self.changeCount = total
            self.failure = failure
            self.results = model.filtered(diffCards: cards)
            self.resultsQuery = name
            self.version += 1
            self.isPending = false
        }
    }

    /// Once its files are listed (at once if they are).
    func loaded() async {
        while isPending, let task { await task.value }  // another one, if its sides changed meanwhile
    }

    /// A file's title showed: its hunks, read now (from the clone, or GitHub), after it.
    func loadHunks(of file: URL) {
        guard let contents, hunkLoads[file] == nil,
              let entry = cards.first(where: { $0.kind == .file && $0.fileURL == file && !$0.isIndexed }),
              let path = entry.diff?.path, let change = contents.changes[path]
        else { return }
        hunkLoads[file] = Task { [weak self] in
            let patch = try? await DiffContents.patch(of: path, sides: contents.sides, projectID: contents.project.id)
            guard !Task.isCancelled, let self else { return }
            hunkLoads[file] = nil
            guard let index = cards.firstIndex(where: { $0.kind == .file && $0.fileURL == file }) else { return }
            cards.replaceSubrange(index...index, with: DiffContents.cards(for: change, patch: patch ?? "",
                                                                          project: contents.project, sides: contents.sides))
            results = model.filtered(diffCards: cards)
            version += 1
        }
    }

    /// Once a file's hunks are read (at once if they are).
    func hunksLoaded(of file: URL) async {
        loadHunks(of: file)
        await hunkLoads[file]?.value
    }

    /// The project's filter may have changed: the files it lets through.
    func refilter() {
        let shown = model.filtered(diffCards: cards)
        guard shown != results else { return }
        results = shown
        version += 1
    }

    /// A line of a changed file (1-based, in its newer version) in the file's whole diff: the
    /// new file's lines before it, the lines removed before it, and the diff's header. Counted
    /// from the file's hunks read so far (`hunksLoaded`).
    func wholeDiffLine(ofNewLine target: Int, path: String) -> Int {
        var removed = 0
        for hunk in cards where hunk.kind == .hunk && hunk.diff?.path == path {
            var lastNew = (hunk.diff?.lines.first(where: { $0.newNumber != nil })?.newNumber ?? 1) - 1
            for line in hunk.diff?.lines ?? [] {
                if line.kind == .removed {
                    if lastNew < target { removed += 1 }
                } else if let new = line.newNumber {
                    lastNew = new
                }
            }
        }
        return (target - 1) + removed + 1
    }

    /// The lines it adds and removes in the files shown, from each one's patch (`nil`: its files
    /// aren't listed yet).
    func lineTotals() async -> (added: Int, removed: Int)? {
        guard let contents else { return nil }
        var added = 0, removed = 0
        for path in files.compactMap(\.diff?.path) {
            guard !Task.isCancelled else { return nil }
            guard let patch = try? await DiffContents.patch(of: path, sides: contents.sides,
                                                            projectID: contents.project.id) else { continue }
            for line in UnifiedDiff(patch).lines {
                if line.kind == .added { added += 1 } else if line.kind == .removed { removed += 1 }
            }
        }
        return (added, removed)
    }
}
