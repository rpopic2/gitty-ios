import SwiftUI
import UIKit

/// What happened to a file in a diff: its name, symbol and colour.
extension GitChange.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .added: "Added"
        case .deleted: "Deleted"
        case .modified: "Modified"
        case .renamed: "Renamed"
        case .copied: "Copied"
        case .typeChanged: "Type Changed"
        }
    }

    var systemImage: String {
        switch self {
        case .added: "plus.circle.fill"
        case .deleted: "minus.circle.fill"
        case .modified: "pencil.circle.fill"
        case .renamed: "arrow.right.circle.fill"
        case .copied: "doc.on.doc.fill"
        case .typeChanged: "arrow.triangle.2.circlepath.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .added: .green
        case .deleted: .red
        case .modified: .orange
        case .renamed, .copied, .typeChanged: .blue
        }
    }
}

/// A unified diff styled like a raw-text page. Safe off the main thread.
nonisolated enum DiffText {
    /// `nil` when there are no lines to show.
    static func render(_ diff: UnifiedDiff, fileExtension: String, style: CodeTextStyle) -> RenderedText? {
        guard !diff.lines.isEmpty else { return nil }
        let font = style.uiFont
        let text = NSMutableAttributedString(string: diff.lines.map(\.text).joined(separator: "\n"), attributes: [
            .font: font,
            .foregroundColor: RawTextStyle.textColor,
            .paragraphStyle: RawTextStyle.paragraphStyle(for: font),
        ])
        // Code colors over the code lines; the headers are blanked out of what's parsed (same
        // length, so the ranges line up), then dimmed.
        var code = ""
        var location = 0
        var headers: [NSRange] = []
        for (index, line) in diff.lines.enumerated() {
            let length = (line.text as NSString).length
            let range = NSRange(location: location, length: length)
            switch line.kind {
            case .hunk, .note:
                headers.append(range)
                code += String(repeating: " ", count: length)
            case .added, .removed, .context:
                code += line.text
            }
            let decorated = NSRange(location: location, length: length + (index < diff.lines.count - 1 ? 1 : 0))
            if let number = line.newNumber ?? line.oldNumber, line.kind != .hunk {
                text.addAttribute(.lineNumber, value: number, range: decorated)
            }
            if let background = background(for: line.kind) {
                text.addAttribute(.lineBackground, value: background, range: decorated)
            }
            if index < diff.lines.count - 1 { code += "\n" }
            location += length + 1
        }
        if style.theme != .none, let runs = SyntaxHighlighter.runs(in: code, fileExtension: fileExtension) {
            for run in runs {
                guard let category = run.category, let color = style.theme.color(for: category) else { continue }
                text.addAttribute(.foregroundColor, value: color, range: run.range)
            }
        }
        for header in headers {
            text.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: header)
        }
        return RenderedText(attributedString: text)
    }

    private static func background(for kind: UnifiedDiff.Line.Kind) -> UIColor? {
        switch kind {
        case .added: UIColor.systemGreen.withAlphaComponent(0.16)
        case .removed: UIColor.systemRed.withAlphaComponent(0.16)
        case .hunk: UIColor.systemBlue.withAlphaComponent(0.08)
        case .context, .note: nil
        }
    }
}
