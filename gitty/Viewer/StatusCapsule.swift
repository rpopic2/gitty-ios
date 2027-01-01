import SwiftUI

/// What's going on behind the open project's pages, at the top of each: the Git operation, or else the
/// pull request being merged or closed, a project being deleted, what's being refreshed, or why that
/// failed, or the symbols being read. What a page waits for itself shows in the page.
struct StatusCapsule: View {
    let projectID: String

    var body: some View {
        let download = GitDownloads.shared.download(for: projectID)
        let title = download?.title ?? GitDownloads.shared.activity(in: projectID)
        let failure = title == nil ? GitDownloads.shared.failures[projectID] : nil
        let isReading = title == nil && failure == nil && GitDownloads.shared.readingSymbols == projectID
        ZStack {
            // It gets what it shows from here, so it still has it as it goes.
            if let title {
                let isCanceling = download?.isCanceling ?? true
                Status(title: title, progress: isCanceling ? nil : download?.progress.text,
                       onCancel: isCanceling ? nil : { GitDownloads.shared.cancel(projectID: projectID) })
                    .transition(.opacity)
            }
            if isReading {
                Status(title: String(localized: "Reading Symbols…"),
                       progress: GitDownloads.shared.symbolsRead.formatted(.percent.precision(.fractionLength(0))),
                       onCancel: nil)
                    .transition(.opacity)
            }
            if let failure {
                Failure(projectID: projectID, problem: failure)
                    .transition(.opacity)
            }
        }
        .animation(.floating, value: [title != nil, failure != nil, isReading])
    }

    /// Tap it for the whole message.
    private struct Failure: View {
        let projectID: String
        let problem: GitDownloads.Problem

        var body: some View {
            Button { GitDownloads.shared.problem = problem } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(problem.title)
                    NavigationChevron()
                }
                .padding(.horizontal, 16)
                .modifier(Floating())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the whole message")
            .task(id: problem.id) {
                // Cancelled as something else shows instead: it's still to be seen.
                guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
                GitDownloads.shared.forgetFailure(problem.id, projectID: projectID)
            }
        }
    }

    private struct Status: View {
        let title: String
        let progress: String?
        let onCancel: (() -> Void)?
        /// Only a spinner at first: what's quick doesn't flash its name.
        @State private var isGrown = false

        var body: some View {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                    .animation(.floating, value: isGrown ? title : "")  // slides to its place
                if isGrown {
                    Text(verbatim: title)
                        .truncationMode(.middle)
                        .modifier(BlurIn())
                        .id(title)
                    if let progress {
                        Text(progress)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    if let onCancel {
                        Button("Cancel", systemImage: "xmark.circle.fill", action: onCancel)
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .buttonStyle(.plain)
                    }
                }
            }
            .lineLimit(1)
            .padding(.horizontal, isGrown ? 16 : 8)
            .modifier(Floating())
            .padding(.horizontal, 16)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                isGrown = true
            }
        }
    }
}

private extension FetchProgress {
    /// "Connecting…", "3.2 MB · 40%", then "Unpacking 40%", "Writing files 80%".
    var text: String {
        let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
        switch phase {
        case .resolving: return String(localized: "Unpacking \(percent)")
        case .checkingOut: return String(localized: "Writing files \(percent)")
        case .receiving: break
        }
        guard receivedBytes > 0 else { return String(localized: "Connecting…") }
        let size = ByteCountFormatter()
        size.countStyle = .file
        size.zeroPadsFractionDigits = true  // "3.0 MB", not "3 MB": the capsule would shrink and grow
        return size.string(fromByteCount: Int64(receivedBytes)) + " · " + percent
    }
}

/// The look of a capsule at the top of a page. What's in it is at its final place at once, in a frame as
/// wide as the page, which never moves: only the capsule grows or shrinks around it, and cuts it off.
struct Floating: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .padding(.vertical, 8)
            .contentShape(Capsule())
            // Only as it takes more or less room: a download's progress changes ten times a second.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
                withAnimation(width == 0 ? nil : .floating) { width = new }
            }
            .frame(maxWidth: .infinity)
            .mask { Capsule().frame(width: width) }
            .background { Color.clear.frame(width: width).barGlass() }
    }
}

/// Text that comes in from a blur. It's another one each time its `id` changes.
struct BlurIn: ViewModifier {
    @State private var isSharp = false

    func body(content: Content) -> some View {
        content
            .animation(.floating) { $0.blur(radius: isSharp ? 0 : 6).opacity(isSharp ? 1 : 0) }  // not its place
            .onAppear { isSharp = true }
    }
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
