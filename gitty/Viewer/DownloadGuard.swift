import SwiftUI

/// Clone asks first, when Settings says so, with an estimate of its size: Git can't say beforehand, so
/// it's the files', before compression.
@MainActor @Observable
final class DownloadGuard {
    struct Pending: Identifiable {
        let id = UUID()
        /// `nil`: couldn't be told.
        let bytes: Int64?
        let action: @MainActor (_ estimate: Int64?) -> Void
    }

    var pending: Pending?

    /// Passes `action` the estimate.
    func run(estimate: Int64?, action: @escaping @MainActor (_ estimate: Int64?) -> Void) {
        if DownloadPrompt.asks {
            pending = Pending(bytes: estimate, action: action)
        } else {
            action(estimate)
        }
    }

    /// "Connecting…", "3.2 MB" (or "3.2 MB / ~48 MB" with an estimate), then "Unpacking 40%", "Writing
    /// files 80%".
    static func progressText(_ progress: FetchProgress, estimate: Int64?) -> String {
        let percent = progress.fraction.formatted(.percent.precision(.fractionLength(0)))
        switch progress.phase {
        case .resolving: return String(localized: "Unpacking \(percent)")
        case .checkingOut: return String(localized: "Writing files \(percent)")
        case .receiving: break
        }
        guard progress.receivedBytes > 0 else { return String(localized: "Connecting…") }
        let received = Int64(progress.receivedBytes).formatted(.byteCount(style: .file))
        guard let estimate, estimate > 0 else { return received }
        return received + " / ~" + estimate.formatted(.byteCount(style: .file))
    }
}

/// In place of a Git download's row while it goes on: how far it's got, and Cancel.
struct DownloadProgressRow: View {
    let projectID: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .frame(width: 24)  // where the row's symbol was
            if let download = GitDownloads.shared.download(for: projectID) {
                Text(download.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(DownloadGuard.progressText(download.progress, estimate: download.estimate))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                CancelDownloadButton { GitDownloads.shared.cancel(projectID: projectID) }
            }
        }
    }
}

/// At the end of a row that shows a download's progress.
struct CancelDownloadButton: View {
    var font = Font.title3
    let action: @MainActor () -> Void

    var body: some View {
        Button("Cancel", systemImage: "xmark.circle.fill", action: action)
            .labelStyle(.iconOnly)
            .font(font)
            .foregroundStyle(.secondary)
            .buttonStyle(.borderless)  // only the button, not the whole row
    }
}

extension View {
    func downloadConfirmation(_ downloads: DownloadGuard) -> some View {
        modifier(DownloadConfirmation(downloads: downloads))
    }
}

private struct DownloadConfirmation: ViewModifier {
    let downloads: DownloadGuard

    func body(content: Content) -> some View {
        content.confirmationDialog(
            NetworkCost.shared.isExpensive ? "Download on a mobile network?" : "Download the project?",
            isPresented: Binding(get: { downloads.pending != nil }, set: { if !$0 { downloads.pending = nil } }),
            titleVisibility: .visible, presenting: downloads.pending
        ) { pending in
            Button("Download") { pending.action(pending.bytes) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            if let bytes = pending.bytes {
                Text("This downloads up to \(bytes.formatted(.byteCount(style: .file))) (usually less: Git compresses it).")
            } else {
                Text("How much this downloads couldn’t be told.")
            }
        }
    }
}
