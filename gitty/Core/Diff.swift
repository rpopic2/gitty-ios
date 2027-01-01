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

    /// Its name: the commit's message, or the comparison's "main...feature".
    static func name(for source: Source, commitSummary: String? = nil) -> String {
        switch source {
        case .commit(let id):
            let summary = (commitSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return summary.isEmpty ? String(localized: "Commit \(String(id.prefix(7)))") : String(summary.prefix(60))
        case .comparison(let base, let head):
            return GitComparison(base: base, head: head).title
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
    /// By the file's hunks before this one.
    var addedBefore = 0
    var removedBefore = 0
    /// The commits it's between.
    var sides: DiffSides? = nil

    /// Where a hunk's line (0-based) is in the file's whole diff. Only the unchanged lines around the
    /// changes differ, so it's counted from the line's own number and the changes before it.
    func wholeDiffLine(of index: Int) -> Int {
        guard !lines.isEmpty else { return 0 }
        let index = min(max(index, 0), lines.count - 1)
        var added = addedBefore, removed = removedBefore
        for line in lines[..<index] {
            if line.kind == .added { added += 1 } else if line.kind == .removed { removed += 1 }
        }
        let line = lines[index]
        let before: Int
        if line.kind != .removed, let new = line.newNumber {
            before = (new - 1) + removed  // the new file's lines before it, and what was removed
        } else if let old = line.oldNumber {
            before = (old - 1) + added  // the old file's lines before it, and what was added
        } else {
            before = 0
        }
        return before + 1  // after the hunk's header
    }

    /// A comment on the whole hunk.
    var reviewSelection: ReviewDiffSelection {
        let text = lines.map { line in
            switch line.kind {
            case .added: "+" + line.text
            case .removed: "-" + line.text
            case .context: " " + line.text
            case .hunk, .note: line.text
            }
        }.joined(separator: "\n")
        return ReviewDiffSelection(path: path, oldLine: lines.lazy.compactMap(\.oldNumber).first,
                                   newLine: lines.lazy.compactMap(\.newNumber).first, diff: text,
                                   isSelected: false)
    }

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
    /// The sides, and the changed files in the project's folder (`total`: in the whole repository),
    /// without their patches.
    static func changes(_ diff: DiffSpec, project: ProjectInfo) async throws -> (sides: DiffSides, changes: [GitChange], total: Int) {
        let store = CloneStore.shared
        let projectID = project.id
        let sides: DiffSides
        let changes: [GitChange]
        switch diff.source {
        case .commit(var id):
            // A link's hash may be short, or not here. (GitHub takes a short one.)
            if CloneIndex.shared.record(forProject: projectID) != nil {
                id = try await store.commit(projectID: projectID, id: id).id
            }
            sides = DiffSides(commit: id, before: id, after: id)
            changes = try await store.changes(projectID: projectID, commit: id)
        case .comparison(let base, let head):
            let resolved = try await store.compare(GitComparison(base: base, head: head), projectID: projectID)
            sides = DiffSides(commit: nil, before: resolved.before, after: resolved.after)
            changes = try await store.changes(projectID: projectID, from: resolved.before, to: resolved.after)
        }
        let folder = project.folder.map { $0.isEmpty ? "" : $0 + "/" } ?? ""
        return (sides, changes.filter { folder.isEmpty || $0.path.hasPrefix(folder) }, changes.count)
    }

    /// Before its hunks are read (`isIndexed` false): showing it asks for them.
    static func entry(for change: GitChange, project: ProjectInfo, sides: DiffSides) -> CodeSymbol? {
        var entry = cards(for: change, patch: "", project: project, sides: sides).first
        entry?.isIndexed = false
        return entry
    }

    static func patch(of path: String, sides: DiffSides, projectID: String, wholeFile: Bool = false) async throws -> String {
        if let commit = sides.commit {
            return try await CloneStore.shared.patch(projectID: projectID, commit: commit, path: path, wholeFile: wholeFile)
        }
        return try await CloneStore.shared.patch(projectID: projectID, from: sides.before, to: sides.after,
                                                 path: path, wholeFile: wholeFile)
    }

    static func cards(for change: GitChange, patch: String, project: ProjectInfo, sides: DiffSides) -> [CodeSymbol] {
        guard let url = project.rawURL(for: change.path) else { return [] }
        let fileHash = CodeSymbol.fileHash("diff:" + change.path)
        let name = (change.path as NSString).lastPathComponent
        var cards = [CodeSymbol(id: CodeSymbol.stableID(fileHash: fileHash, index: 0), name: name, kind: .file,
                                range: NSRange(location: 0, length: 0), line: 1, preview: "", fileURL: url,
                                diff: DiffPart(change: change.kind, path: change.path, oldPath: change.oldPath,
                                               sides: sides))]
        var added = 0, removed = 0
        for (index, hunk) in hunks(of: UnifiedDiff(patch)).enumerated() {
            let part = DiffPart(change: change.kind, path: change.path, oldPath: change.oldPath, lines: hunk.lines,
                                addedBefore: added, removedBefore: removed, sides: sides)
            added += hunk.lines.filter { $0.kind == .added }.count
            removed += hunk.lines.filter { $0.kind == .removed }.count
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
        ([header] + lines.map { line in
            switch line.kind {
            case .added: "+" + line.text
            case .removed: "-" + line.text
            case .context: " " + line.text
            case .hunk, .note: line.text
            }
        }).joined(separator: "\n")
    }

    /// What stands in until its code is laid out.
    static func preview(of lines: [UnifiedDiff.Line]) -> String {
        lines.prefix(SymbolIndexer.previewLineCount).map { line in
            switch line.kind {
            case .added: "+" + line.text
            case .removed: "-" + line.text
            default: " " + line.text
            }
        }.joined(separator: "\n")
    }
}
