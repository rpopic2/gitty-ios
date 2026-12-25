import SwiftUI
import UIKit

/// The Branches page of the stack (Branches, holding the capsule): the project's branches, like an
/// inbox. Tap one for its diff with the default branch, as a pull request shows it, on top; swipe
/// back to the list. One not read since it last changed has a blue dot. With the filter on, one
/// that's been read stays, without its dot, until the list is pulled down or filtered again. Swipe
/// left to flag one (it stays in the list), right to mark it read or unread. Hold one to check it
/// out (the default one: tap its name on top).
struct BranchesPage: View {
    static let symbolName = "arrow.triangle.branch"
    static var title: String { String(localized: "Branches") }

    let branches: ProjectBranches
    /// How many cards are under it (0: the stack's icon alone).
    let stackDepth: Int
    let stackActions: StackActions?
    /// Only the unread ones, as Mail's filter does (in every project).
    @AppStorage("showsUnreadDiffsOnly") private var showsUnreadOnly = true
    /// The capsule's actions are fanned out (the page blurs behind them).
    @State private var isMenuOpen = false
    @State private var projectTitle: String?
    @State private var errorMessage: String?
    /// Tapped, but the clone hasn't downloaded it: asks to, when Settings says so.
    @State private var toDownload: Request?
    /// Being downloaded to open: not once the page is left.
    @State private var opening: String?
    @State private var problem: (title: String, message: String)?
    /// A branch asked for: its diff, or to check it out.
    private struct Request {
        let name: String
        var checksOut = false
    }
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        let names = branches.diffs(unreadOnly: showsUnreadOnly)
        ZStack(alignment: .bottom) {
            List {
                Section {
                    if branches.refs == nil, errorMessage == nil {
                        HStack {
                            ProgressView()
                            Text("Loading branches…").foregroundStyle(.secondary)
                        }
                    } else if branches.refs != nil, names.isEmpty {
                        Text(showsUnreadOnly ? "No Unread Branches" : "No Other Branches")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(names, id: \.self) { row($0) }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: projectTitle ?? " ")  // its room kept until it's known
                            .font(.title2.bold())
                            .foregroundStyle(.primary)
                            .textCase(nil)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        header
                    }
                } footer: {
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                }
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
            StackCaption(depth: stackDepth, showsDepth: true, symbolImage: Self.symbolName,
                         title: Self.title, actions: stackActions, isMenuOpen: $isMenuOpen) {
                Text(verbatim: "· \(names.count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .animation(.smooth(duration: 0.25), value: isMenuOpen)
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar(.hidden, for: .navigationBar)
        // As last listed (a clone's needs no network): pull down for newer.
        .task {
            projectTitle = await ProjectStore.shared.project(id: branches.projectID)?.title
            guard branches.refs == nil else { return }
            await branches.load()
            if branches.refs == nil { errorMessage = String(localized: "Couldn’t list the branches. Pull down to try again.") }
        }
        .onDisappear { opening = nil }
        .confirmationDialog(toDownload.map { String(localized: "“\($0.checksOut ? $0.name : branches.missing(for: $0.name) ?? $0.name)”’s latest commit isn’t downloaded") } ?? "",
                            isPresented: Binding(get: { toDownload != nil }, set: { if !$0 { toDownload = nil } }),
                            titleVisibility: .visible, presenting: toDownload) { request in
            Button("Download") { open(request, isAsked: true) }
        } message: { request in
            Text(request.checksOut ? "Downloads it into the clone and checks it out."
                                   : "Downloads it into the clone and shows its diff. The project stays on the branch checked out.")
        }
        .alert(problem?.title ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
               presenting: problem) { _ in
            Button("OK", role: .cancel) {}
        } message: { problem in
            Text(problem.message)
        }
    }

    /// Check Out, or that it is.
    @ViewBuilder
    private func checkOutButton(_ name: String) -> some View {
        if branches.current == name {
            Button("Checked Out", systemImage: "checkmark") {}.disabled(true)
        } else {
            Button("Check Out", systemImage: BranchesPage.symbolName) { open(Request(name: name, checksOut: true)) }
                .disabled(GitDownloads.shared.active.contains(branches.projectID))
        }
    }

    private var checkmark: some View {
        Image(systemName: "checkmark")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tint)
            .accessibilityLabel("Checked Out")
    }

    /// What they're compared with (tap it to check that out), and Mail's filter button: only the
    /// unread ones, or all.
    private var header: some View {
        HStack {
            if let base = branches.defaultBranch {
                Menu {
                    checkOutButton(base)
                } label: {
                    HStack(spacing: 4) {
                        Text("Compared with \(base)").lineLimit(1)
                        if branches.current == base { checkmark }
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .textCase(nil)
                if branches.downloading == base { BranchDownloadProgress(projectID: branches.projectID) }
            }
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
                // It has to be downloaded, and a pull is going on: that first.
                .disabled(branches.missing(for: name) != nil
                    && !GitDownloads.shared.canStartBranch(in: branches.projectID))
            }
        }
        .foregroundStyle(.primary)
        // The dot, 8 wide, with 10 on both its sides; and 10 after the date.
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
            checkOutButton(name)
            Button("Copy Branch Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = name }
            if !branches.unread.isEmpty {
                Button("Mark All as Read", systemImage: "envelope.open") {
                    branches.markRead(Array(branches.unread))
                }
            }
        }
    }

    /// Its diff, or checked out (the page closes and the code is at that branch, where files'
    /// addresses have it in them); downloaded first if it has to be, asking when Settings says so.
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
                    // Its page marks it read (`CodeScreen.showDiff`).
                    if opening == name { diffRequests?.showComparison(branches.comparison(for: name)) }
                }
            } catch is CancellationError {
            } catch {
                problem = (request.checksOut ? String(localized: "Couldn’t Check Out") : String(localized: "Couldn’t Download"),
                           error.localizedDescription)
            }
        }
    }

    private func refresh() async {
        do {
            try await branches.refresh()
            branches.forgetJustRead()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// How far a row's download has got, worded as Pull's, and Cancel. (Its own view: only it is drawn again as
/// that changes.)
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
