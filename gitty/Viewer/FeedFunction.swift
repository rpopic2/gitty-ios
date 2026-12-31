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
            // The first starts at the function, the others at the left of the file.
            let lines: [String] = found.code.components(separatedBy: "\n").prefix(Self.maxLines).map { line in
                String(line.dropFirst(min(found.indent, line.prefix { $0 == " " }.count)))
            }
            return theme.attributed(lines.joined(separator: "\n"), fileExtension: file.pathExtension)
        }.value
    }
}

/// A function of the project, for its post.
struct FeedFunction: View {
    let symbol: CodeSymbol
    let functions: FeedFunctions
    let onTap: () -> Void
    @Environment(\.codeTextStyle) private var codeTextStyle

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 12) {
                PostHeader(title: AttributedString(symbol.name), isNew: false,
                           detail: symbol.fileURL.displayFileName + " · " + symbol.lineLabel, date: nil,
                           symbolImage: symbol.kind.systemImage)
                CutText(text: functions.read[symbol.id] ?? AttributedString(symbol.preview), lineLimit: 20,
                        background: Color(uiColor: .secondarySystemBackground))
                    .font(codeTextStyle.previewFont)
                    .multilineTextAlignment(.leading)
                    .modifier(CodeLines())
                    .padding(6)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task { await functions.load(symbol, theme: codeTextStyle.theme) }
    }
}
