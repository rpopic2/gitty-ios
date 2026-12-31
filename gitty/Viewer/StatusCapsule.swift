import SwiftUI

/// What's going on behind the open project's pages, at the top of each: the Git operation, or else what's
/// being refreshed. What a page waits for itself shows in the page.
struct StatusCapsule: View {
    let projectID: String

    var body: some View {
        let isShown = GitDownloads.shared.isShowing(projectID)
        ZStack {
            if isShown {
                Status(projectID: projectID)
                    .transition(.scale(scale: 0.5, anchor: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: isShown)
    }

    private struct Status: View {
        let projectID: String
        /// Only a spinner at first: what's quick doesn't flash its name.
        @State private var isGrown = false

        var body: some View {
            let download = GitDownloads.shared.download(for: projectID)
            let title = download?.title ?? refreshing
            let progress = download.map { DownloadGuard.progressText($0.progress, estimate: $0.estimate) } ?? ""
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if isGrown {
                    Text(verbatim: title)
                        .truncationMode(.middle)
                    if download != nil {
                        Text(progress)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Button("Cancel", systemImage: "xmark.circle.fill") { GitDownloads.shared.cancel(projectID: projectID) }
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .buttonStyle(.plain)
                    }
                }
            }
            .lineLimit(1)
            .font(.subheadline)
            .padding(.horizontal, isGrown ? 16 : 8)
            .padding(.vertical, 8)
            .barGlass()
            .padding(.horizontal, 16)
            // Not each time the progress changes, ten times a second: only as it takes more or less room.
            .animation(.smooth(duration: 0.3), value: title.count + progress.count)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                withAnimation(.smooth(duration: 0.3)) { isGrown = true }
            }
        }

        /// "Refreshing Branches and Issues…"
        private var refreshing: String {
            let names = Set(GitDownloads.shared.refreshes[projectID] ?? []).sorted()
            return String(localized: "Refreshing \(names.formatted(.list(type: .and)))…")
        }
    }
}

/// The one alert for a Git operation that failed, whichever page shows.
struct GitProblemAlert: ViewModifier {
    @State private var isSigningIn = false

    func body(content: Content) -> some View {
        let problem = GitDownloads.shared.problem
        content
            .alert(problem?.title ?? "",
                   isPresented: Binding(get: { GitDownloads.shared.problem != nil },
                                        set: { if !$0 { GitDownloads.shared.problem = nil } }),
                   presenting: problem) { problem in
                if problem.needsSignIn {
                    Button("Sign In to GitHub") { isSigningIn = true }
                }
                Button("OK", role: .cancel) {}
            } message: { problem in
                Text(problem.message)
            }
            .sheet(isPresented: $isSigningIn) {
                GitHubSignInView { isSigningIn = false }
            }
    }
}
