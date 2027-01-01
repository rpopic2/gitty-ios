import SwiftUI
import UIKit

/// A file's info: its name, folder, size and lines, then its whole file.
struct FileInfoView: View {
    let url: URL
    /// The file's card, at the symbol this was opened from.
    let onOpenWholeFile: (() -> Void)?

    /// `nil`: a lone file.
    @State private var location: ProjectFileLocation?
    @State private var sizeSummary: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        InfoSheet(title: "File") {
            InfoSubject(title: AttributedString(url.displayFileName),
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
                InfoRow(title: "Whole File", systemImage: "doc.text", detail: nil) {
                    dismiss()
                    onOpenWholeFile()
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
