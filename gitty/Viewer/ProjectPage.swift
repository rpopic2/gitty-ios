import SwiftUI
import UIKit

/// The Project page: Pull (or Clone), the default branch's latest commits, the other branches, then the
/// filter and the review. The branches are like an inbox: tap one for its diff with the default branch,
/// swipe left to flag it, right to mark it read or unread, hold it to check it out. With the filter on,
/// one just read stays until the page is pulled down or filtered again.
struct ProjectPage: View {
    /// Commits listed before All Commits.
    private static let latestCount = 3

    let branches: ProjectBranches
    /// The default branch's.
    let history: HistoryModel
    let title: String
    let stackDepth: Int
    let stackActions: StackActions?
    private var projectID: String { branches.projectID }
    private var clone: CloneRecord? { branches.clone }

    @State private var isMenuOpen = false
    @State private var project: ProjectInfo?
    /// The repository's files' size, roughly what Clone downloads (compressed, less). `nil` until the
    /// files are listed.
    @State private var repositoryBytes: Int64?
    @State private var loadError: (any Error)?
    @State private var isSignedIn = false
    @State private var downloads = DownloadGuard()

    /// In every project.
    @AppStorage("showsUnreadDiffsOnly") private var showsUnreadOnly = true
    /// Asks first, when Settings says so.
    @State private var toDownload: Request?
    /// Being downloaded to open, unless the page is left.
    @State private var opening: String?
    /// Its diff, or to check it out.
    private struct Request {
        let name: String
        var checksOut = false
    }
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack(alignment: .bottom) {
            List {
                Section {
                    if let loadError {
                        failureRow(loadError)
                    } else {
                        gitRows
                    }
                } header: {
                    Text(verbatim: title)
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if hasBranches {
                    defaultBranchSection
                    branchesSection
                }
                FilterSection(projectID: projectID)
                ReviewSection(projectID: projectID)
            }
            .listStyle(.insetGrouped)
            .contentMargins(.bottom, StackCaption<EmptyView>.height + 24, for: .scrollContent)
            .refreshable { await Task { await refresh() }.value }  // not cancelled as the list changes
            if isMenuOpen {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .onTapGesture { isMenuOpen = false }
                    .transition(.opacity)
            }
            StackCaption(depth: stackDepth, showsDepth: true, symbolImage: ProjectInfo.symbolImage(forID: projectID),
                         title: title, actions: stackActions, isMenuOpen: $isMenuOpen) {}
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
        }
        .animation(.smooth(duration: 0.25), value: isMenuOpen)
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar(.hidden, for: .navigationBar)
        // Not cancelled when a screen covers it right away.
        .task { await Task { await load(refresh: false) }.value }
        .onChange(of: CloneChanges.shared.changes[projectID]) { Task { await load(refresh: false) } }
        // Signed in, or not.
        .onChange(of: history.isSigningIn) { _, isSigningIn in
            if !isSigningIn, loadError != nil { Task { await load(refresh: true) } }
        }
        .onDisappear { opening = nil }
        .downloadConfirmation(downloads)
        .confirmationDialog(toDownload.map { String(localized: "“\($0.checksOut ? $0.name : branches.missing(for: $0.name) ?? $0.name)”’s latest commit isn’t downloaded") } ?? "",
                            isPresented: Binding(get: { toDownload != nil }, set: { if !$0 { toDownload = nil } }),
                            titleVisibility: .visible, presenting: toDownload) { request in
            Button("Download") { open(request, isAsked: true) }
        } message: { request in
            Text(request.checksOut ? "Downloads it into the clone and checks it out."
                                   : "Downloads it into the clone and shows its diff. The project stays on the branch checked out.")
        }
        .modifier(HistoryEvents(model: history))
    }

    // MARK: Git

    private var isBusy: Bool { GitDownloads.shared.active.contains(projectID) }

    /// Not a folder without Git, nor a Codeberg project not cloned yet.
    private var hasBranches: Bool {
        clone.map { CloneIndex.shared.isRepository($0) } ?? (project?.webLink != nil && loadError == nil)
    }

    /// Clone, then Pull; Refresh for a Web project or a folder without Git. While Git downloads, how far
    /// it's got (a branch's shows with it).
    @ViewBuilder
    private var gitRows: some View {
        if isBusy, branches.downloading == nil {
            DownloadProgressRow(projectID: projectID)
        } else if let clone, CloneIndex.shared.isRepository(clone) {
            Button { pull() } label: {
                gitLabel("Pull", systemImage: "arrow.triangle.2.circlepath",
                         detail: clone.hasNewCommits ? String(localized: "New commits") : nil)
            }
            .disabled(isBusy)
            .accessibilityHint("Downloads the branch’s latest commits and moves it forward to them")
        } else {
            if clone == nil, let project {
                Button { cloneTapped(project) } label: {
                    gitLabel("Clone", systemImage: "arrow.down.circle",
                             detail: repositoryBytes.flatMap {
                                 $0 > 0 ? String(localized: "up to \($0.formatted(.byteCount(style: .file)))") : nil
                             })
                }
                .disabled(isBusy)
                .accessibilityHint("Downloads the whole project with Git, its latest commit only, for offline reading and history.")
            }
            Button { Task { await refresh() } } label: {
                gitLabel("Refresh", systemImage: "arrow.clockwise", detail: nil)
            }
            .disabled(isBusy)
            .accessibilityHint("Lists the project’s files again")
        }
    }

    /// Its symbol, its name, and a detail at the end.
    private func gitLabel(_ title: LocalizedStringKey, systemImage: String, detail: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private func cloneTapped(_ project: ProjectInfo) {
        downloads.run(estimate: repositoryBytes.flatMap { $0 > 0 ? $0 : nil }) { estimate in
            GitDownloads.shared.start(projectID: projectID, title: String(localized: "Cloning…"), estimate: estimate) { progress in
                try await CloneStore.shared.clone(project, progress: progress)
            } onError: { error in
                await history.failed(String(localized: "Couldn’t Clone"), error)
            }
        }
    }

    private func pull() {
        GitDownloads.shared.pull(projectID: projectID, onError: { error in
            await history.failed(String(localized: "Couldn’t Pull"), error)
        })
    }

    // MARK: Failure

    private func failureRow(_ error: any Error) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Couldn’t Load Project", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(failureMessage(for: error))
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                failureActions(for: error)
            }
            .buttonStyle(.borderless)  // each button, not the whole row
        }
        .padding(.vertical, 4)
    }

    /// A repository GitHub can't find may be private: say how to get in.
    private func failureMessage(for error: any Error) -> String {
        let message = error.localizedDescription
        guard error as? ProjectError == .notFound else { return message }
        return message + (isSignedIn
            ? " If it’s private, check that gitty’s GitHub app can read it."
            : " If it’s a private repository, sign in to GitHub.")
    }

    @ViewBuilder
    private func failureActions(for error: any Error) -> some View {
        if error as? ProjectError == .notFound {
            if isSignedIn {
                Button("Choose Repositories") { openURL(GitHubAppConfig.installURL) }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Sign In to GitHub") { history.isSigningIn = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        Button("Try Again") { Task { await load(refresh: true) } }
    }

    // MARK: Loading

    private func load(refresh: Bool) async {
        project = await ProjectStore.shared.project(id: projectID)
        if let project { branches.current = project.ref }
        do {
            let (_, tree) = try await ProjectStore.shared.tree(for: projectID, refresh: refresh)
            repositoryBytes = tree.entries.reduce(0) { $0 + Int64($1.size ?? 0) }
            guard loadError != nil else { return }
            loadError = nil
            CloneChanges.shared.didChange(projectID)  // the Code level couldn't list them either
        } catch {
            guard repositoryBytes == nil else { return }  // keep what's listed
            isSignedIn = await GitHubAuth.shared.isSignedIn
            loadError = error
        }
    }

    /// Lists the branches and commits again; Pull downloads them. A Web project's files come from GitHub
    /// again too, and a folder without Git is read again, edits included.
    private func refresh() async {
        if let clone, !CloneIndex.shared.isRepository(clone) {
            do {
                try await CloneStore.shared.refreshLocal(projectID: projectID)
                _ = try await ProjectStore.shared.tree(for: projectID, refresh: true)
                CloneChanges.shared.didChange(projectID)
            } catch {
                await history.failed(String(localized: "Couldn’t Read the Folder"), error)
            }
            return
        }
        if clone == nil { await load(refresh: true) }
        if hasBranches { await history.refresh() }
        branches.forgetJustRead()
    }

    // MARK: Branches

    private var checkmark: some View {
        Image(systemName: "checkmark")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tint)
            .accessibilityLabel("Checked Out")
    }

    /// Its latest commits. They're the default branch's whichever is checked out.
    private var defaultBranchSection: some View {
        Section {
            if !history.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
            CommitRows(model: history, limit: Self.latestCount)
            Button { diffRequests?.showHistory(.branch(projectID: projectID)) } label: {
                HStack {
                    Text("All Commits")
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
        } header: {
            HStack(spacing: 4) {
                Text(verbatim: history.title)
                if let base = branches.defaultBranch {
                    if branches.current == base { checkmark }
                    Spacer()
                    if branches.downloading == base {
                        BranchDownloadProgress(projectID: projectID)
                    } else if branches.current != base {
                        Button("Check Out") { open(Request(name: base, checksOut: true)) }
                            .font(.footnote)
                            .disabled(isBusy)
                    }
                }
            }
            .textCase(nil)
        } footer: {
            if let message = history.errorMessage { Text(message).foregroundStyle(.red) }
        }
    }

    private var branchesSection: some View {
        let names = branches.diffs(unreadOnly: showsUnreadOnly)
        return Section {
            if branches.refs == nil {
                Text(history.hasLoaded ? "Couldn’t list the branches. Pull down to try again." : "Loading branches…")
                    .foregroundStyle(.secondary)
            } else if names.isEmpty {
                Text(showsUnreadOnly ? "No Unread Branches" : "No Other Branches")
                    .foregroundStyle(.secondary)
            }
            ForEach(names, id: \.self) { row($0) }
        } header: {
            HStack {
                Text("Branches")
                Spacer()
                Button {
                    withAnimation {
                        branches.forgetJustRead()
                        showsUnreadOnly.toggle()
                    }
                } label: {
                    Image(systemName: showsUnreadOnly ? "line.3.horizontal.decrease.circle.fill"
                                                      : "line.3.horizontal.decrease.circle")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: 44, height: 32, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show Only Unread")
                .accessibilityAddTraits(showsUnreadOnly ? .isSelected : [])
            }
            .textCase(nil)
        }
    }

    private func row(_ name: String) -> some View {
        let isUnread = branches.unread.contains(name)
        let isFlagged = branches.flagged.contains(name)
        let label = HStack(spacing: 3) {
            Text(verbatim: name)
                .font(.body.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            if branches.current == name { checkmark }
            Spacer(minLength: 4)
            if isFlagged {
                Image(systemName: "flag.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Flagged")
            }
            if branches.downloading == name {
                BranchDownloadProgress(projectID: branches.projectID)
            } else if branches.clone != nil, !branches.fetched.contains(name) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Not downloaded")
            }
            if branches.merged.contains(name) {
                Image(systemName: "arrow.triangle.merge")
                    .font(.footnote)
                    .foregroundStyle(.purple)
                    .accessibilityLabel("Merged")
            }
            if let date = branches.dates[name] {
                Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .newDot(isUnread, distance: 18)
        .contentShape(Rectangle())
        return Group {
            if branches.downloading == name {
                label  // not a button: its Cancel is one
            } else {
                Button { open(Request(name: name)) } label: { label }
                .accessibilityHint("Shows its diff with the default branch")
                // It has to be downloaded, but a pull is going on.
                .disabled(branches.missing(for: name) != nil
                    && !GitDownloads.shared.canStartBranch(in: branches.projectID))
            }
        }
        .foregroundStyle(.primary)
        // The dot, 8 wide, has 10 on both sides.
        .listRowInsets(EdgeInsets(top: 11, leading: 28, bottom: 11, trailing: 10))
        .swipeActions(edge: .trailing) {
            Button(isFlagged ? "Unflag" : "Flag", systemImage: isFlagged ? "flag.slash" : "flag") {
                branches.toggleFlag(name)
            }
            .tint(.orange)
        }
        .swipeActions(edge: .leading) {
            Button(isUnread ? "Read" : "Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge") {
                if isUnread { branches.markRead([name]) } else { branches.markUnread(name) }
            }
            .tint(.blue)
        }
        .contextMenu {
            if branches.current == name {
                Button("Checked Out", systemImage: "checkmark") {}.disabled(true)
            } else {
                Button("Check Out", systemImage: "arrow.triangle.branch") { open(Request(name: name, checksOut: true)) }
                    .disabled(isBusy)
            }
            Button("Copy Branch Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = name }
            if !branches.unread.isEmpty {
                Button("Mark All as Read", systemImage: "envelope.open") {
                    branches.markRead(Array(branches.unread))
                }
            }
        }
    }

    /// Shows its diff, or checks it out, downloading it first if needed. A checkout closes the page:
    /// files' addresses have the branch in them.
    private func open(_ request: Request, isAsked: Bool = false) {
        let name = request.name
        let isHere = request.checksOut ? branches.clone == nil || branches.fetched.contains(name)
                                       : branches.missing(for: name) == nil
        if !isHere, !isAsked, DownloadPrompt.asks { return toDownload = request }
        if !request.checksOut { opening = name }
        Task {
            do {
                if request.checksOut {
                    try await branches.checkOut(name)
                } else {
                    if !isHere { try await branches.download(name) }
                    // That page marks it read (`CodeScreen.showDiff`).
                    if opening == name { diffRequests?.showComparison(branches.comparison(for: name)) }
                }
            } catch is CancellationError {
            } catch {
                await history.failed(request.checksOut ? String(localized: "Couldn’t Check Out")
                                                       : String(localized: "Couldn’t Download"), error)
            }
        }
    }
}

/// Its own view, so only it is drawn again as the progress changes.
private struct BranchDownloadProgress: View {
    let projectID: String

    var body: some View {
        HStack(spacing: 4) {
            ProgressView().controlSize(.small)
            Text(DownloadGuard.progressText(GitDownloads.shared.download(for: projectID)?.progress ?? .start, estimate: nil))
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            CancelDownloadButton(font: .body) { GitDownloads.shared.cancel(projectID: projectID) }
        }
        .fixedSize()
    }
}
