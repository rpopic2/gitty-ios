import SwiftUI
import UIKit

/// The Code level's line-number peek: swipe right and hold, and the whole list slides right
/// with the line numbers beside the code (`CodePieceLayout` draws them). The slide is one offset
/// on the list (`PeekShift`), and the blocks on screen only show or hide their numbers when the
/// peek starts and ends.
@MainActor @Observable
final class CodePeek {
    /// How far the code has slid right (0 to `fullWidth`).
    var offset: CGFloat = 0
    /// Peeking: the blocks draw with their numbers (each line numbered from its file).
    private(set) var isActive = false
    /// Pulled past the numbers (`blameThreshold`): who last changed each line shows left of
    /// them (`CodeBlameView`).
    private(set) var isBlameShown = false
    /// Let go with the blame showing: it stays until a tap on the code, or a swipe left.
    private(set) var isLocked = false
    /// Whether there's a blame to pull out to (`BlameStore.isAvailable`). Without one, the peek
    /// stops at the line numbers.
    var isBlameAvailable = true
    /// Room for the numbers.
    static let width: CGFloat = 56
    /// Between a number and its line.
    static let numberGap: CGFloat = 14
    /// Room for the blame, left of the numbers.
    static let blameWidth: CGFloat = 132
    static var fullWidth: CGFloat { width + blameWidth }
    /// Pulled this far, the blame shows (with a tap of feedback).
    static let blameThreshold: CGFloat = width + 40

    /// A drag starting this close to the screen's left edge goes back instead.
    static let edgeWidth: CGFloat = 28

    /// Follows a drag (`PeekPan`): this far right (left, below 0).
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

    /// Let go: with the blame showing, it opens all the way and stays; otherwise the code slides
    /// back, and the numbers go once it's there (unless a new peek has started meanwhile).
    func end() {
        if isBlameShown {
            isLocked = true
            withAnimation(.smooth(duration: 0.2)) { offset = Self.fullWidth }
        } else {
            close()
        }
    }

    /// Back to the code alone.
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

/// Who last changed the lines of the files at the Code level, from the project's clone, loaded
/// when the blame first shows for a file and kept.
@MainActor @Observable
final class BlameStore {
    /// A file's blame, and the project (for the commits).
    struct FileBlame: Equatable {
        let projectID: String
        let hunks: [GitBlameHunk]
        /// The file's path in the repository.
        var path: String = ""
    }

    enum State: Equatable {
        case loading
        case loaded(FileBlame)
        /// In a project that isn't cloned (blame needs the clone).
        case notCloned
        /// Not in a project, or it failed.
        case unavailable
    }

    /// A file as its text is now: changed (by a pull, say), it's blamed again.
    private struct Key: Hashable {
        let file: URL
        let version: Int
    }

    private var states: [Key: State] = [:]
    /// Some file on screen is in a project that isn't cloned: the blame offers Clone.
    private(set) var needsClone = false

    /// Some file's blame is being worked out (a big file's takes a moment): the strip says so.
    var isLoading: Bool {
        states.values.contains(.loading)
    }

    /// - Parameter version: the file's text's (`CodeSymbol.fileVersion`).
    func blame(for file: URL, version: Int) -> FileBlame? {
        if case .loaded(let blame) = states[Key(file: file, version: version)] { blame } else { nil }
    }

    /// Whether a file's blame can show: it's in a GitHub project (cloned, or Clone for Blame
    /// clones it) or in a local folder that's a Git repository. Not for a file outside projects,
    /// or a plain folder.
    static func isAvailable(for file: URL) async -> Bool {
        let projects = await ProjectStore.shared.projects()
        guard let location = ProjectFileLocation.locate(file, in: projects) else { return false }
        if let record = await CloneStore.shared.record(forProject: location.project.id) {
            return CloneIndex.shared.isRepository(record)
        }
        return location.project.link != nil
    }

    /// For a block on screen, until it scrolls away (cancelled): a file only passed by isn't
    /// blamed. They're blamed one at a time, each through its whole history, so the file being
    /// read would wait for them all.
    func load(_ file: URL, version: Int) async {
        let key = Key(file: file, version: version)
        do {
            try await Task.sleep(for: .milliseconds(150))
            // Another block of the file asked first. If that one scrolls away, this one asks.
            while states[key] == .loading { try await Task.sleep(for: .milliseconds(150)) }
        } catch {
            return
        }
        // Not cloned last time: it may be now.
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

/// Slides the Code level's list while peeking. Only this redraws as the finger moves.
struct PeekShift: ViewModifier {
    let peek: CodePeek

    func body(content: Content) -> some View {
        content.offset(x: peek.offset)
    }
}
