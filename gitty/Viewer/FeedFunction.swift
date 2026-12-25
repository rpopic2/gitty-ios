import SwiftUI

/// Functions' code, read since the feed opened.
@MainActor @Observable
final class FeedFunctions {
    private(set) var read: [Int: AttributedString] = [:]
    @ObservationIgnored private var started: Set<Int> = []
    /// More than fits on a screen.
    private nonisolated static let maxLines = 80

    func load(_ symbol: CodeSymbol, theme: SyntaxTheme) async {
        guard started.insert(symbol.id).inserted else { return }
        let file = symbol.fileURL
        guard let found = await FileTextCache.shared.code(of: symbol.range, in: file, priority: .utility) else { return }
        read[symbol.id] = await Task.detached(priority: .utility) {
            let lines = found.code.split(separator: "\n", maxSplits: Self.maxLines, omittingEmptySubsequences: false)
                .prefix(Self.maxLines)
                // The first starts at the function, the others at the left of the file.
                .map { line in line.dropFirst(min(found.indent, line.prefix { $0 == " " }.count)) }
            return theme.attributed(lines.joined(separator: "\n"), fileExtension: file.pathExtension)
        }.value
    }
}

/// A function of the project, for its post.
struct FeedFunction: View {
    let symbol: CodeSymbol
    let functions: FeedFunctions
    let lineLimit: Int
    let onTap: () -> Void
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 12) {
                PostHeader(name: symbol.name, detail: symbol.fileURL.displayFileName + " · " + symbol.lineLabel, date: nil,
                           symbolImage: symbol.kind.systemImage) {}
                Text(functions.read[symbol.id] ?? AttributedString(symbol.preview))
                    .font(codeTextStyle.previewFont)
                    .lineLimit(lineLimit)
                    .multilineTextAlignment(.leading)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task { await functions.load(symbol, theme: codeTextStyle.theme) }
    }
}
