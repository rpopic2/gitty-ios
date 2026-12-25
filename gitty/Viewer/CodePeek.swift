import SwiftUI
import UIKit

/// The line-number peek: swipe right, and the whole list slides (`PeekShift`) with the numbers beside
/// the code. The blocks only show or hide their numbers as it starts and ends.
@MainActor @Observable
final class CodePeek {
    /// 0 to `fullWidth`.
    var offset: CGFloat = 0
    /// The blocks draw with their numbers.
    private(set) var isActive = false
    /// Pulled past `blameThreshold`: the blame shows left of the numbers.
    private(set) var isBlameShown = false
    /// Let go with the blame showing: it stays until a tap on the code, or a swipe left.
    private(set) var isLocked = false
    /// Without one, the peek stops at the line numbers.
    var isBlameAvailable = true
    static let width: CGFloat = 56
    static let numberGap: CGFloat = 14
    static let blameWidth: CGFloat = 132
    static var fullWidth: CGFloat { width + blameWidth }
    /// With a tap of feedback.
    static let blameThreshold: CGFloat = width + 40

    /// A drag starting this close to the screen's left edge goes back instead.
    static let edgeWidth: CGFloat = 28

    /// Left is below 0.
    func follow(_ translation: CGFloat) {
        isActive = true
        let start = isLocked ? Self.fullWidth : 0
        // No blame: no further than the numbers.
        offset = min(max(start + translation, 0), isBlameAvailable ? Self.fullWidth : Self.width)
        let shows = isBlameAvailable && offset >= Self.blameThreshold
        guard shows != isBlameShown else { return }
        isBlameShown = shows
        if shows { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    /// With the blame showing, it opens all the way; otherwise it closes, and the numbers go once it
    /// has (unless a new peek has started).
    func end() {
        if isBlameShown {
            isLocked = true
            withAnimation(.smooth(duration: 0.2)) { offset = Self.fullWidth }
        } else {
            close()
        }
    }

    func close() {
        isLocked = false
        withAnimation(.smooth(duration: 0.2)) {
            offset = 0
        } completion: { [weak self] in
            guard let self, self.offset == 0 else { return }
            self.isActive = false
            self.isBlameShown = false
        }
    }
}

/// The files' blame, from the project's clone, loaded when it first shows and kept.
@MainActor @Observable
final class BlameStore {
    struct FileBlame: Equatable {
        let projectID: String
        let hunks: [GitBlameHunk]
        var path: String = ""
    }

    enum State: Equatable {
        case loading
        case loaded(FileBlame)
        /// Blame needs the clone.
        case notCloned
        /// Not in a project, or it failed.
        case unavailable
    }

    /// A changed file is blamed again.
    private struct Key: Hashable {
        let file: URL
        let version: Int
    }

    private var states: [Key: State] = [:]
    /// The blame offers Clone.
    private(set) var needsClone = false

    /// A big file's takes a moment.
    var isLoading: Bool {
        states.values.contains(.loading)
    }

    /// - Parameter version: `CodeSymbol.fileVersion`.
    func blame(for file: URL, version: Int) -> FileBlame? {
        if case .loaded(let blame) = states[Key(file: file, version: version)] { blame } else { nil }
    }

    /// A repository, cloned or not (Clone for Blame clones it), not a plain folder.
    static func isAvailable(in projectID: String) async -> Bool {
        if let record = CloneIndex.shared.record(forProject: projectID) {
            return CloneIndex.shared.isRepository(record)
        }
        return await ProjectStore.shared.project(id: projectID)?.link != nil
    }

    /// For a block on screen; cancelled when it scrolls away. Files are blamed one at a time, so one
    /// only passed by shouldn't hold up the others.
    func load(_ file: URL, version: Int) async {
        let key = Key(file: file, version: version)
        do {
            try await Task.sleep(for: .milliseconds(150))
            // Another block of the file asked first. If it scrolls away, this one asks.
            while states[key] == .loading { try await Task.sleep(for: .milliseconds(150)) }
        } catch {
            return
        }
        // It may be cloned now.
        if let state = states[key], state != .notCloned { return }
        states[key] = .loading
        let projects = await ProjectStore.shared.projects()
        guard let location = ProjectFileLocation.locate(file, in: projects) else {
            states[key] = .unavailable
            return
        }
        let projectID = location.project.id
        guard await CloneStore.shared.record(forProject: projectID) != nil else {
            states[key] = .notCloned
            needsClone = true
            return
        }
        needsClone = false
        do {
            let hunks = try await CloneStore.shared.blame(projectID: projectID, path: location.path)
            states[key] = .loaded(FileBlame(projectID: projectID, hunks: hunks, path: location.path))
        } catch is CancellationError {
            states[key] = nil
        } catch {
            states[key] = .unavailable
        }
    }
}

/// Only this redraws as the finger moves.
struct PeekShift: ViewModifier {
    let peek: CodePeek

    func body(content: Content) -> some View {
        content.offset(x: peek.offset)
    }
}
