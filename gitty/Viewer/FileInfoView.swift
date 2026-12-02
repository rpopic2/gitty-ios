import SwiftUI
import UIKit

/// A file's info, like a photo's in Photos: tap a page's caption (or a file in Project) to see it.
/// Its path, size and lines, its last change and its history (from the project's clone, or
/// GitHub's for a Web project), and a link to it on github.com. Tap a commit for its diff, a page
/// of the stack with this file's card on top (this closes).
struct FileInfoView: View {
    @State private var model: FileInfoModel
    @Environment(\.dismiss) private var dismiss
    /// A commit tapped: its diff shows (`CodeScreen.showDiff`).
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    @Environment(\.openURL) private var openURL

    /// Open, in place of Done: from the Project tab, where a tap on a file shows this first.
    private let onOpen: (@MainActor () -> Void)?
    /// Open Whole File: the file's card, stacked, at the symbol this was opened from.
    private let onOpenWholeFile: (@MainActor () -> Void)?
    /// Show in Code Level: the page's symbol, at the Code level.
    private let onShowInCodeLevel: (@MainActor () -> Void)?
    /// A diff's file: what happened to it (the diff itself has its own info, on its page).
    private let diff: DiffPart?

    /// - Parameters:
    ///   - knownSize: its size from the project's file list, for a file that isn't downloaded.
    ///   - onOpen: shows an Open button that opens the file's code.
    ///   - onOpenWholeFile: shows Open Whole File (from a symbol: its file, stacked).
    ///   - onShowInCodeLevel: shows Show in Code Level (a card's symbol, where it is there).
    ///   - diff: a diff's file (its card): what happened to it, first.
    init(url: URL, knownSize: Int? = nil, diff: DiffPart? = nil,
         onOpen: (@MainActor () -> Void)? = nil, onOpenWholeFile: (@MainActor () -> Void)? = nil,
         onShowInCodeLevel: (@MainActor () -> Void)? = nil) {
        _model = State(initialValue: FileInfoModel(url: url, knownSize: knownSize))
        self.diff = diff
        self.onOpen = onOpen
        self.onOpenWholeFile = onOpenWholeFile
        self.onShowInCodeLevel = onShowInCodeLevel
    }

    var body: some View {
        NavigationStack {
            List {
                if let diff { changeSection(diff) }
                fileSection
                if let location = model.location {
                    lastChangeSection(location)
                    historySection(location)
                } else if model.hasLoaded {
                    Section {
                        Text("History is shown for files in a project, at the branch the project is on.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(model.url.displayFileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    // From Project, Open takes Done's place (a swipe down still closes it).
                    if let onOpen {
                        Button("Open") { onOpen() }
                    } else {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .task { await model.load() }

    }

    // MARK: Sections

    private var path: String { model.location?.path ?? model.url.absoluteString }

    /// The file's path, and its size and lines.
    private var fileName: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(path)
                .font(.callout.monospaced())
            if let summary = model.sizeSummary {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    /// A diff's file: what happened to it (and its old name).
    private func changeSection(_ diff: DiffPart) -> some View {
        Section("Change") {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(diff.change.title)
                    if let oldPath = diff.oldPath {
                        Text("from \(oldPath)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            } icon: {
                Image(systemName: diff.change.systemImage)
                    .foregroundStyle(diff.change.tint)
            }
        }
    }

    private var fileSection: some View {
        Section {
            // From a symbol: tap the file's name for the whole file, stacked (hold it to copy).
            if let onOpenWholeFile {
                Button {
                    dismiss()
                    onOpenWholeFile()
                } label: {
                    HStack(spacing: 8) {
                        fileName
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .contextMenu {
                    Button("Copy Path", systemImage: "doc.on.doc") { UIPasteboard.general.string = path }
                }
                .accessibilityHint("Opens the whole file")
            } else {
                fileName
                    .textSelection(.enabled)
            }
            if let onShowInCodeLevel {
                Button {
                    dismiss()
                    onShowInCodeLevel()
                } label: {
                    Label("Show in Code Level", systemImage: "list.bullet.indent")
                }
            }
            // Not for a diff's file: the link is to the file on its branch, not to this change.
            if diff == nil, let webURL = model.location?.webURL, let forge = model.location?.project.link?.forge {
                Button {
                    openURL(webURL)
                } label: {
                    Label("Open on \(forge.name)", systemImage: "arrow.up.right.square")
                }
            }
        }
    }

    @ViewBuilder
    private func lastChangeSection(_ location: ProjectFileLocation) -> some View {
        if let last = model.history.first {
            Section("Last Change") {
                commitLink(last, location: location)
            }
        }
    }

    private func historySection(_ location: ProjectFileLocation) -> some View {
        Section {
            if model.isLoading && model.history.isEmpty {
                HStack {
                    ProgressView()
                    Text("Loading history…").foregroundStyle(.secondary)
                }
            }
            ForEach(model.history.dropFirst()) { commit in
                commitLink(commit, location: location)
            }
            if model.hasMoreHere {
                // In the clone already: no download.
                Button("Show More") { Task { await model.showMore() } }
                    .disabled(model.isLoading)
            } else if model.canFetchOlder {
                OlderCommitsRow(fetch: model.olderFetch) { model.fetchOlder() }
            }
        } header: {
            Text("History")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if model.history.last?.isBoundary == true {
                    Text("The oldest commit here is where the downloaded history starts: the file may have changed in it or before. Fetch Older downloads \(CloneStore.historyStep) older commits from GitHub.")
                }
                if let error = model.errorMessage ?? model.olderFetch.errorMessage { Text(error).foregroundStyle(.red) }
            }
        }
    }

    /// A commit: tap for its diff, this file's card on top.
    private func commitLink(_ commit: GitCommit, location: ProjectFileLocation) -> some View {
        Button {
            dismiss()
            diffRequests?.showCommit(commit, path: location.path)
        } label: {
            HStack {
                CommitRow(commit: commit)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}

/// The commit's first line, then its author, when and its short hash.
struct CommitRow: View {
    let commit: GitCommit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(commit.summary.isEmpty ? String(localized: "No message") : commit.summary)
                .lineLimit(2)
            HStack(spacing: 4) {
                Text(commit.author)
                Text("·")
                Text(commit.date, format: .relative(presentation: .named))
                Text("·")
                Text(commit.shortID).monospaced()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What the info panel shows, loaded when it opens.
@MainActor @Observable
final class FileInfoModel {
    let url: URL
    private(set) var location: ProjectFileLocation?
    private(set) var hasLoaded = false
    private(set) var sizeSummary: String?
    private(set) var history: [GitCommit] = []
    /// More of the clone's commits to look through.
    private(set) var hasMoreHere = false
    /// The walk reached where the clone's history starts: older commits are on GitHub.
    private(set) var canFetchOlder = false
    let olderFetch = OlderCommitsFetch()
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// How many commits the history walk looks at; Show More raises it.
    private var limit = 300

    /// From the project's file list, until the file is downloaded.
    private let knownSize: Int?

    init(url: URL, knownSize: Int? = nil) {
        self.url = url
        self.knownSize = knownSize
    }

    func load() async {
        let projects = await ProjectStore.shared.projects()
        location = ProjectFileLocation.locate(url, in: projects)
        if let document = await DocumentStore.shared.cached(url) {
            let bytes = document.data.count
            let lines = document.data.reduce(into: 0) { count, byte in if byte == 0x0A { count += 1 } }
                + (document.data.last == 0x0A || document.data.isEmpty ? 0 : 1)
            sizeSummary = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                + " · " + String(localized: "\(lines) lines")
        } else if let knownSize {
            // Not downloaded: the size GitHub listed; its lines are counted once it's saved.
            sizeSummary = ByteCountFormatter.string(fromByteCount: Int64(knownSize), countStyle: .file)
                + " · " + String(localized: "Not downloaded")
        }
        hasLoaded = true
        await loadHistory()
    }

    /// Looks further back through the commits already in the clone (no download).
    func showMore() async {
        limit += 300
        await loadHistory()
    }

    /// Fetch Older: older commits from GitHub, then looked through.
    func fetchOlder() {
        guard let projectID = location?.project.id else { return }
        errorMessage = nil
        olderFetch.start(projectID: projectID) { [weak self] in
            guard let self else { return }
            limit += CloneStore.historyStep
            await loadHistory()
        }
    }

    /// The file's commits in the clone, offline: nothing is fetched here (Fetch Older does that,
    /// when asked; a fresh shallow clone only knows the file is there). A Web project's, from
    /// GitHub.
    private func loadHistory() async {
        guard let location else { return }
        let projectID = location.project.id
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await CloneStore.shared.history(projectID: projectID, path: location.path, limit: limit)
            history = result.commits
            hasMoreHere = result.hasMoreHere
            canFetchOlder = result.reachedDownloadedStart
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
