import Foundation

/// What a text mentions, made a link: an issue or a pull request ("#1558"), or a commit by its hash.
nonisolated enum Reference: Equatable, Sendable {
    /// GitHub numbers issues and pull requests together.
    case issue(Int)
    case commit(String)

    private static let scheme = "gitty-reference"

    init?(_ url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        let text = url.absoluteString.dropFirst(Self.scheme.count + 1)
        if text.hasPrefix("issue/"), let id = Int(text.dropFirst("issue/".count)) {
            self = .issue(id)
        } else if text.hasPrefix("commit/") {
            self = .commit(String(text.dropFirst("commit/".count)))
        } else {
            return nil
        }
    }

    /// Code and what's a link already stay as they are.
    static func linked(_ text: AttributedString, issues: Bool = true) -> AttributedString {
        var result = text
        let plain = String(text.characters)
        // A hash has both digits and letters, so that a number or a word isn't one.
        var patterns = [("commit/", #"(?<![\w/#.@-])(?=[a-f]*[0-9])(?=[0-9]*[a-f])([0-9a-f]{7,40})(?![\w/-])"#)]
        if issues { patterns.append(("issue/", #"(?<![\w/#&])#([1-9][0-9]*)\b"#)) }
        for (kind, pattern) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let range = Range(match.range, in: result), let name = Range(match.range(at: 1), in: plain),
                      result[range].runs.allSatisfy({ run in
                          run.link == nil && run.inlinePresentationIntent?.contains(.code) != true
                      })
                else { continue }
                result[range].link = URL(string: scheme + ":" + kind + plain[name])
            }
        }
        return result
    }
}
