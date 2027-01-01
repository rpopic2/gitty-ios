import Foundation

/// What a text mentions, made a link: an issue or a pull request ("#1558"), or a commit by its hash.
/// Its images are too.
nonisolated enum Reference: Equatable, Sendable {
    /// GitHub numbers issues and pull requests together.
    case issue(Int)
    case commit(String)
    /// `post`: where it is, as the forge's API has it (`IssueService.image`).
    case image(URL, post: String)

    private static let scheme = "gitty-reference"
    // Not `\w` or `\b`: a Korean particle comes right after what it's about ("#1826은").
    private static let issuePattern = #"(?<![0-9A-Za-z_/#&])#([1-9][0-9]*)(?![0-9A-Za-z_])"#

    // Made once: the feed looks for them as it's drawn.
    // A hash has both digits and letters, so that a number or a word isn't one.
    private static let hashes = try? NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z_/#.@-])(?=[a-f]*[0-9])(?=[0-9]*[a-f])([0-9a-f]{7,40})(?![0-9A-Za-z_/-])"#)
    private static let addresses = try? NSRegularExpression(pattern: #"(https://[^\s<>()]+/[0-9a-f]+)(?![0-9A-Za-z_/])"#)
    private static let issueNumbers = try? NSRegularExpression(pattern: issuePattern)

    init?(_ url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        let text = url.absoluteString.dropFirst(Self.scheme.count + 1)
        if text.hasPrefix("issue/"), let id = Int(text.dropFirst("issue/".count)) {
            self = .issue(id)
        } else if text.hasPrefix("commit/") {
            self = .commit(String(text.dropFirst("commit/".count)))
        } else if text.hasPrefix("image/") {
            let parts = text.dropFirst("image/".count).split(separator: "?", maxSplits: 1)
            guard parts.count == 2, let image = URL(string: String(parts[1])), image.scheme?.hasPrefix("http") == true
            else { return nil }
            self = .image(image, post: String(parts[0]))
        } else {
            return nil
        }
    }

    /// The page of one on `link`'s own site.
    private init?(_ url: URL, of link: RepoLink) {
        let path = url.pathComponents.dropFirst()  // "/"
        guard url.host()?.lowercased() == link.forge.host, path.count >= 4,
              path[1].lowercased() == link.owner.lowercased(), path[2].lowercased() == link.repo.lowercased()
        else { return nil }
        // A pull request's commit: /pull/1/commits/<hash>, or /changes/ from its Files tab.
        if path.count == 6, ["pull", "pulls"].contains(path[3]), ["commits", "changes"].contains(path[5]),
           let hash = GitSide.commitHash(in: path[6]) {
            self = .commit(hash)
            return
        }
        guard path.count == 4 else { return nil }
        switch path[3] {
        case "issues", "pull", "pulls":
            guard let id = Int(path[4]) else { return nil }
            self = .issue(id)
        case "commit": self = .commit(path[4])
        default: return nil
        }
    }

    /// A commit's, an issue's or a pull request's page on a forge, and its repository.
    static func page(_ url: URL) -> (repository: RepoLink, reference: Reference)? {
        let path = url.pathComponents.dropFirst()
        guard path.count >= 4, let forge = url.host().flatMap(Forge.at(host:)) else { return nil }
        let repository = RepoLink(forge: forge, owner: path[1], repo: path[2], treePath: [])
        return Reference(url, of: repository).map { (repository, $0) }
    }

    /// Before the image's address.
    static func imagePrefix(post: String) -> String { "\(scheme):image/\(post)?" }

    var url: URL? {
        switch self {
        case .issue(let id): URL(string: "\(Self.scheme):issue/\(id)")
        case .commit(let hash): URL(string: "\(Self.scheme):commit/\(hash)")
        case .image(let image, let post): URL(string: Self.imagePrefix(post: post) + image.absoluteString)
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
        func mark(_ regex: NSRegularExpression?, inCode: Bool, _ reference: (Substring) -> Reference?) {
            for match in regex?.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) ?? [] {
                guard let range = Range(match.range, in: result), let name = Range(match.range(at: 1), in: plain)
                else { continue }
                let run = result.runs[range.lowerBound]
                let isCode = run.inlinePresentationIntent?.contains(.code) == true
                // Code that's nothing else.
                guard run.link == nil, !isCode || inCode && run.range == range else { continue }
                result[range].link = reference(plain[name])?.url
            }
        }
        mark(hashes, inCode: true) { .commit(String($0)) }
        guard let link else { return result }
        // Addresses by themselves: a commit's message isn't Markdown.
        mark(addresses, inCode: false) {
            URL(string: String($0)).flatMap { Reference($0, of: link) }
        }
        mark(issueNumbers, inCode: false) { Int($0).map { .issue($0) } }
        return result
    }

    /// The numbers of those it mentions ("#1558").
    /// - Parameter closing: only those it closes ("Closes #1558"), as the forges read it.
    static func issues(in text: String, closing: Bool) -> [Int] {
        let pattern = (closing ? #"(?i)(?<![a-z])(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?\s+"# : "") + issuePattern
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) }
        }
    }
}
