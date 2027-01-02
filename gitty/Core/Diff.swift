import Foundation

/// The changes of a commit, or between two sides.
nonisolated struct DiffSpec: Codable, Hashable, Sendable {
    enum Source: Codable, Hashable, Sendable {
        /// Against its first parent.
        case commit(String)
        /// As the clone has them now: nothing is fetched to show it.
        case comparison(base: GitSide, head: GitSide)
    }

    let source: Source

    /// "Commit 1a2b3c4", or the comparison's "main...feature".
    var name: String {
        switch source {
        case .commit(let id): String(localized: "Commit \(String(id.prefix(7)))")
        case .comparison(let base, let head): GitComparison(base: base, head: head).title
        }
    }
}

/// A changed file's entry, or one of its hunks.
nonisolated struct DiffPart: Codable, Hashable, Sendable {
    let change: GitChange.Kind
    let path: String
    /// Before a rename or copy.
    var oldPath: String? = nil
    /// Without its `@@` header.
    var lines: [UnifiedDiff.Line] = []
    /// The commits it's between.
    var sides: DiffSides? = nil

    var file: GitChange { GitChange(path: path, oldPath: oldPath, kind: change) }

    /// A hunk's first changed line (0-based, in `lines`), where its page opens.
    var firstChange: Int {
        lines.firstIndex { $0.kind == .added || $0.kind == .removed } ?? 0
    }
}

/// The commits a diff's changes are between, as the clone has them now.
nonisolated struct DiffSides: Codable, Hashable, Sendable {
    let commit: String?
    let before: String
    let after: String
}

/// A diff's cards: each changed file's entry, then its hunks.
nonisolated enum DiffContents {
    /// The sides, and the files changed in the whole repository, without their patches.
    static func changes(_ diff: DiffSpec, project: ProjectInfo) async throws -> (sides: DiffSides, changes: [GitChange]) {
        let store = CloneStore.shared
        let projectID = project.id
        let sides: DiffSides
        switch diff.source {
        case .commit(var id):
            // A link's hash may be short, or not here. (GitHub takes a short one.)
            if CloneIndex.shared.record(forProject: projectID) != nil {
                id = try await store.commit(projectID: projectID, id: id).id
            }
            sides = DiffSides(commit: id, before: id, after: id)
        case .comparison(let base, let head):
            let resolved = try await store.compare(GitComparison(base: base, head: head), projectID: projectID)
            sides = DiffSides(commit: nil, before: resolved.before, after: resolved.after)
        }
        return (sides, try await store.changes(sides, projectID: projectID))
    }

    /// Whether a changed file's path is in the project's folder, and its filter lets it through.
    static func filter(of project: ProjectInfo) -> (String) -> Bool {
        let filter = ProjectFilterStore.filter(for: project.id)
        let folder = project.folder.map { $0.isEmpty ? "" : $0 + "/" } ?? ""
        return { $0.hasPrefix(folder) && filter.matches(String($0.dropFirst(folder.count))) }
    }

    /// What a changed file's page shows: the whole file, or only its hunks in a Web project.
    static func page(of part: DiffPart, projectID: String) async -> UnifiedDiff? {
        guard let sides = part.sides else { return nil }
        return (try? await CloneStore.shared.patch(of: part.file, sides, projectID: projectID, wholeFile: true))
            .map(UnifiedDiff.init)
    }

    /// Before its hunks are read (`isIndexed` false): showing it asks for them.
    static func entry(for change: GitChange, project: ProjectInfo, sides: DiffSides) -> CodeSymbol? {
        var entry = cards(for: change, patch: "", project: project, sides: sides).first
        entry?.isIndexed = false
        return entry
    }

    static func cards(for change: GitChange, patch: String, project: ProjectInfo, sides: DiffSides) -> [CodeSymbol] {
        guard let url = project.rawURL(for: change.path) else { return [] }
        let fileHash = CodeSymbol.fileHash("diff:" + change.path)
        let name = (change.path as NSString).lastPathComponent
        var cards = [CodeSymbol(id: CodeSymbol.stableID(fileHash: fileHash, index: 0), name: name, kind: .file,
                                range: NSRange(location: 0, length: 0), line: 1, preview: "", fileURL: url,
                                diff: DiffPart(change: change.kind, path: change.path, oldPath: change.oldPath,
                                               sides: sides))]
        for (index, hunk) in hunks(of: UnifiedDiff(patch)).enumerated() {
            let part = DiffPart(change: change.kind, path: change.path, oldPath: change.oldPath, lines: hunk.lines,
                                sides: sides)
            let first = hunk.lines.first { $0.kind == .added || $0.kind == .removed } ?? hunk.lines.first
            let line = first?.newNumber ?? first?.oldNumber ?? 1
            cards.append(CodeSymbol(id: CodeSymbol.stableID(fileHash: fileHash, index: index + 1),
                                    name: title(of: hunk), kind: .hunk,
                                    range: NSRange(location: 0, length: 0), line: line,
                                    preview: preview(of: hunk.lines), fileURL: url, diff: part))
        }
        return cards
    }

    static func hunks(of diff: UnifiedDiff) -> [(header: String, lines: [UnifiedDiff.Line])] {
        var hunks: [(header: String, lines: [UnifiedDiff.Line])] = []
        for line in diff.lines {
            if line.kind == .hunk {
                hunks.append((line.text, []))
            } else if !hunks.isEmpty, line.kind != .note {
                hunks[hunks.count - 1].lines.append(line)
            }
        }
        return hunks.filter { !$0.lines.isEmpty }
    }

    /// The code it's in, from its header (Git's guess at the enclosing function), or its lines.
    static func title(of hunk: (header: String, lines: [UnifiedDiff.Line])) -> String {
        let header = hunk.header
        if header.hasPrefix("@@"), let close = header.dropFirst(2).range(of: "@@") {
            let context = header[close.upperBound...].trimmingCharacters(in: .whitespaces)
            if !context.isEmpty { return context }
        }
        let numbers = hunk.lines.compactMap { $0.newNumber }
        let lines = numbers.isEmpty ? hunk.lines.compactMap(\.oldNumber) : numbers
        guard let first = lines.min(), let last = lines.max() else { return String(localized: "Change") }
        return CodeSymbol.linesLabel(first, last)
    }

    /// As a unified diff again, its title first.
    static func unified(_ lines: [UnifiedDiff.Line], header: String) -> String {
        ([header] + lines.map(\.marked)).joined(separator: "\n")
    }

    /// For its hold menu.
    static func preview(of lines: [UnifiedDiff.Line]) -> String {
        TabExpansion.expand(lines.prefix(SymbolIndexer.previewLineCount).map(\.marked).joined(separator: "\n"))
    }
}
