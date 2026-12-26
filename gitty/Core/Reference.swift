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

    /// The page of one on `link`'s own site.
    private init?(_ url: URL, of link: RepoLink) {
        let path = url.pathComponents.dropFirst()  // "/"
        guard url.host()?.lowercased() == link.forge.host, path.count == 4,
              path[1].lowercased() == link.owner.lowercased(), path[2].lowercased() == link.repo.lowercased()
        else { return nil }
        switch path[3] {
        case "issues", "pull":
            guard link.forge.issues(of: link) != nil, let id = Int(path[4]) else { return nil }
            self = .issue(id)
        case "commit": self = .commit(path[4])
        default: return nil
        }
    }

    private var url: URL? {
        switch self {
        case .issue(let id): URL(string: "\(Self.scheme):issue/\(id)")
        case .commit(let hash): URL(string: "\(Self.scheme):commit/\(hash)")
        }
    }

    /// - Parameter link: the project's; its pages' addresses open here too.
    static func linked(_ text: AttributedString, in link: RepoLink?) -> AttributedString {
        var result = text
        if let link {
            for run in text.runs {
                if let url = run.link, let reference = Reference(url, of: link) { result[run.range].link = reference.url }
            }
        }
        let plain = String(text.characters)
        func mark(_ pattern: String, inCode: Bool, _ reference: (Substring) -> Reference?) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for match in regex.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let range = Range(match.range, in: result), let name = Range(match.range(at: 1), in: plain)
                else { continue }
                let run = result.runs[range.lowerBound]
                let isCode = run.inlinePresentationIntent?.contains(.code) == true
                // Code that's nothing else.
                guard run.link == nil, !isCode || inCode && run.range == range else { continue }
                result[range].link = reference(plain[name])?.url
            }
        }
        // Not `\w` or `\b`: a Korean particle comes right after what it's about ("#1826은").
        // A hash has both digits and letters, so that a number or a word isn't one.
        mark(#"(?<![0-9A-Za-z_/#.@-])(?=[a-f]*[0-9])(?=[0-9]*[a-f])([0-9a-f]{7,40})(?![0-9A-Za-z_/-])"#, inCode: true) {
            .commit(String($0))
        }
        guard let link else { return result }
        // Addresses by themselves: a commit's message isn't Markdown.
        mark(#"(https://[^\s<>()]+/[0-9a-f]+)(?![0-9A-Za-z_/])"#, inCode: false) {
            URL(string: String($0)).flatMap { Reference($0, of: link) }
        }
        if link.forge.issues(of: link) != nil {
            mark(#"(?<![0-9A-Za-z_/#&])#([1-9][0-9]*)(?![0-9A-Za-z_])"#, inCode: false) { Int($0).map { .issue($0) } }
        }
        return result
    }
}
