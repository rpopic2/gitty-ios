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
                    .transition(.floating)
            }
        }
        .animation(.floating, value: isShown)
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
            .padding(.horizontal, isGrown ? 16 : 8)
            .floating(length: title.count + progress.count)
            .padding(.horizontal, 16)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                withAnimation(.floating) { isGrown = true }
            }
        }

        /// "Refreshing Branches and Issues…"
        private var refreshing: String {
            let names = Set(GitDownloads.shared.refreshes[projectID] ?? []).sorted()
            return String(localized: "Refreshing \(names.formatted(.list(type: .and)))…")
        }
    }
}

extension View {
    /// The look of a capsule at the top of a page.
    /// - Parameter length: of its text. It's animated only as it takes more or less room: a download's
    ///   progress changes ten times a second.
    func floating(length: Int) -> some View {
        font(.subheadline)
            .padding(.vertical, 8)
            .contentShape(Capsule())
            .barGlass()
            .animation(.floating, value: length)
    }
}

extension AnyTransition {
    /// One shrinks as the next one, in its place, grows.
    static var floating: AnyTransition { .scale(scale: 0.5, anchor: .top).combined(with: .opacity) }
}

extension Animation {
    static var floating: Animation { .smooth(duration: 0.3) }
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
