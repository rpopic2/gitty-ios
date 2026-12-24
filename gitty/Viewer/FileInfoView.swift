import SwiftUI
import UIKit

/// A file's info (Show Info in a card's capsule): its name, folder, size and lines; then its whole
/// file, the card's symbol at the Code level, and its History, a page of the stack (this closes).
struct FileInfoView: View {
    let url: URL
    /// Whole File: the file's card, stacked, at the symbol this was opened from.
    let onOpenWholeFile: (@MainActor () -> Void)?
    /// Show in Code Level: the page's symbol, at the Code level.
    let onShowInCodeLevel: (@MainActor () -> Void)?

    /// Where it is in its project (`nil`: a lone file, with no History).
    @State private var location: ProjectFileLocation?
    @State private var sizeSummary: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(DiffRequests.self) private var diffRequests: DiffRequests?

    var body: some View {
        InfoSheet(title: "File") {
            InfoSubject(title: url.displayFileName,
                        subtitle: location.map { ($0.path as NSString).deletingLastPathComponent } ?? "")
                .contextMenu {
                    Button("Copy Path", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = location?.path ?? url.absoluteString
                    }
                }
        } numbers: {
            if let sizeSummary { Text(sizeSummary) }
        } rows: {
            if let onOpenWholeFile {
                InfoRow(title: "Whole File", systemImage: "doc.text") {
                    dismiss()
                    onOpenWholeFile()
                }
            }
            if let onShowInCodeLevel {
                InfoRow(title: "Show in Code Level", systemImage: "list.bullet.indent") {
                    dismiss()
                    onShowInCodeLevel()
                }
            }
            if location != nil {
                InfoRow(title: "History", systemImage: "clock.arrow.circlepath") {
                    dismiss()
                    diffRequests?.showHistory(.file(url))
                }
            }
        }
        .task {
            location = ProjectFileLocation.locate(url, in: await ProjectStore.shared.projects())
            guard let data = await DocumentStore.shared.cached(url)?.data else { return }
            let lines = data.reduce(into: 0) { count, byte in if byte == 0x0A { count += 1 } }
                + (data.last == 0x0A || data.isEmpty ? 0 : 1)
            sizeSummary = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
                + " · " + String(localized: "\(lines) lines")
        }
    }
}
