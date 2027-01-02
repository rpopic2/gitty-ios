import Foundation
import Observation

/// A diff's page: the files it changes, and each one's hunks once its title shows. It looks like a
/// search's results, with the diff's name in the capsule.
@MainActor @Observable
final class DiffModel: ResultsPageSearch, StackPageContent {
    let spec: DiffSpec
    let query: String
    /// The files the filter lets through: each one's entry, then its hunks once read (`loadHunks`).
    private(set) var results: [CodeSymbol] = []
    private(set) var resultsQuery = ""
    private(set) var version = 0
    /// Its files aren't listed yet.
    private(set) var isPending = true
    /// A side not downloaded, say: its info offers Download.
    private(set) var failure: (any Error)?
    /// Its own, starting with nothing.
    @ObservationIgnored let collapsed = CollapsedCodeStore.temporary()

    /// Of every file it changes, the project's folder and filter aside.
    @ObservationIgnored private var cards: [CodeSymbol] = []
    /// For reading a file's hunks.
    @ObservationIgnored private var contents: (project: ProjectInfo, sides: DiffSides, changes: [String: GitChange])?
    @ObservationIgnored private var hunkLoads: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let model: CodeDocumentModel

    init(_ spec: DiffSpec, name: String, model: CodeDocumentModel) {
        self.spec = spec
        self.model = model
        query = name
        load()
    }

    /// No stack has its page anymore.
    deinit { task?.cancel() }

    var symbolName: String { "plusminus" }
    var note: String? { failure?.localizedDescription }

    /// None changed, or none in the project's folder and filter.
    var emptyMessage: (title: String, detail: String)? {
        if let failure {
            return (String(localized: "Couldn’t Show the Diff"), failure.localizedDescription)
        }
        let changeCount = contents?.changes.count ?? 0
        if changeCount == 0 {
            return (String(localized: "No Changes"), String(localized: "No files differ."))
        }
        let detail = changeCount == 1
            ? String(localized: "The file it changes is outside the project’s folder or filter.")
            : String(localized: "The \(changeCount.formatted()) files it changes are outside the project’s folder or filter.")
        return (String(localized: "No Files Shown"), detail)
    }

    /// Its info has the button.
    var needsDownload: Bool {
        switch failure as? CloneError {
        case .notFetched?, .historyTooShort?, .missingCommit?: true
        default: false
        }
    }

    /// Settings allows it. Not again when it's cancelled or fails.
    func downloadsAtOnce() async -> Bool {
        guard needsDownload, !hasDownloaded, await AutoUpdate.download.isAllowed() else { return false }
        return canStartDownload
    }

    var canStartDownload: Bool { GitDownloads.shared.canStart(branch: branch, in: projectID) }
    @ObservationIgnored private var hasDownloaded = false

    /// What it's compared, downloaded in another's place.
    private var branch: String? {
        if case .comparison(_, let head) = spec.source { head.label } else { nil }
    }

    /// Fetches what's missing (nothing is checked out), then reads the diff again.
    func download() {
        let source = spec.source, projectID = projectID
        hasDownloaded = true
        var comparison: GitComparison?
        if case .comparison(let base, let head) = source { comparison = GitComparison(base: base, head: head) }
        let branch = branch
        let title = branch.map { String(localized: "Downloading \($0)…") } ?? String(localized: "Fetching…")
        Task { [comparison] in
            let failure = String(localized: "Couldn’t Download")
            do {
                try await GitDownloads.shared.run(projectID: projectID, title: title, branch: branch) { progress in
                    if let comparison {
                        try await CloneStore.shared.download(for: comparison, projectID: projectID, progress: progress)
                    } else if case .commit(let id) = source {
                        try await CloneStore.shared.fetchAll(projectID: projectID, progress: progress)
                        _ = try await CloneStore.shared.commit(projectID: projectID, id: id)
                    }
                }
            } catch is CancellationError {
            } catch CloneError.missingCommit(_) {
                let message = String(localized: "Fetched, but the commit isn’t there. It may be older than the downloaded history, or its branch was deleted.")
                GitDownloads.shared.problem = GitDownloads.Problem(title: failure, message: message, needsSignIn: false)
            } catch {
                await GitDownloads.shared.failed(failure, error)
            }
            load()
        }
    }

    var projectID: String { model.projectID }

    var files: [CodeSymbol] { results.filter { $0.kind == .file } }

    /// The files it changes, from the clone (or GitHub); each one's hunks when its title shows.
    func load() {
        task?.cancel()
        for load in hunkLoads.values { load.cancel() }
        hunkLoads = [:]
        contents = nil  // the files still showing don't read theirs
        isPending = true
        let spec = spec, name = query, model = model
        task = Task { [weak self] in
            var cards: [CodeSymbol] = []
            var failure: (any Error)?
            var contents: (project: ProjectInfo, sides: DiffSides, changes: [String: GitChange])?
            if let project = await model.findProject() {
                do {
                    let (sides, changes) = try await DiffContents.changes(spec, project: project)
                    cards = changes.compactMap { DiffContents.entry(for: $0, project: project, sides: sides) }
                    contents = (project, sides, Dictionary(changes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }))
                } catch {
                    failure = error
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.contents = contents
            self.cards = cards
            self.failure = failure
            self.results = shownCards()
            self.resultsQuery = name
            self.version += 1
            self.isPending = false
        }
    }

    /// Once its files are listed.
    func loaded() async {
        while isPending, let task { await task.value }  // another one, if it was downloaded meanwhile
    }

    /// A file's title showed.
    func loadHunks(of file: URL) {
        guard let contents, hunkLoads[file] == nil,
              let entry = cards.first(where: { $0.kind == .file && $0.fileURL == file && !$0.isIndexed }),
              let path = entry.diff?.path, let change = contents.changes[path]
        else { return }
        hunkLoads[file] = Task { [weak self] in
            let patch = try? await CloneStore.shared.patch(of: change, contents.sides, projectID: contents.project.id, wholeFile: false)
            guard !Task.isCancelled, let self else { return }
            hunkLoads[file] = nil
            guard let index = cards.firstIndex(where: { $0.kind == .file && $0.fileURL == file }) else { return }
            cards.replaceSubrange(index...index, with: DiffContents.cards(for: change, patch: patch ?? "",
                                                                          project: contents.project, sides: contents.sides))
            results = shownCards()
            version += 1
        }
    }

    /// Once a file's hunks are read.
    func hunksLoaded(of file: URL) async {
        loadHunks(of: file)
        await hunkLoads[file]?.value
    }

    private func shownCards() -> [CodeSymbol] {
        guard let contents else { return [] }
        let isShown = DiffContents.filter(of: contents.project)
        return cards.filter { card in isShown(card.diff?.path ?? "") }
    }

    /// The project's filter may have changed.
    func refilter() {
        let shown = shownCards()
        guard shown != results else { return }
        results = shown
        version += 1
    }

    /// A line of a changed file (1-based, in its newer version) in the file's whole diff, counted from
    /// its hunks (`hunksLoaded`).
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

    /// In the files shown (`nil`: they aren't listed yet).
    func lineTotals() async -> (added: Int, removed: Int)? {
        guard let contents else { return nil }
        var added = 0, removed = 0
        for file in files.compactMap(\.diff?.file) {
            guard !Task.isCancelled else { return nil }
            guard let patch = try? await CloneStore.shared.patch(of: file, contents.sides, projectID: contents.project.id,
                                                                wholeFile: false) else { continue }
            let diff = UnifiedDiff(patch)
            added += diff.added
            removed += diff.removed
        }
        return (added, removed)
    }
}
