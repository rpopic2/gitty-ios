import Foundation

/// Asks a remote about commits that aren't downloaded: their dates, whether they're merged, which are
/// new. It asks for commits without their files (`--filter=tree:0`) over Git's own protocol. libgit2
/// can't leave the files out of a fetch, hence the request made here; it reads the pack in a temporary
/// repository (in the clone, the commits would look downloaded).
nonisolated enum RemoteCommits {
    /// - Parameter token: sent to github.com only.
    static func dates(of ids: [String], from remote: URL, token: String?) async throws -> [String: Date] {
        try await fetch(ids, options: ["deepen 1\n"], from: remote, token: token) { repository in
            ids.reduce(into: [:]) { dates, id in dates[id] = try? repository.commit(id).date }
        }
    }

    /// Those not in `base`'s history. Told that `base` is here already, the remote sends only what it
    /// doesn't have.
    static func unmerged(_ ids: [String], into base: String, from remote: URL, token: String?) async throws -> Set<String> {
        try await fetch(ids, options: ["have \(base)\n"], from: remote, token: token) { repository in
            Set(ids.filter { (try? repository.commit($0)) != nil })
        }
    }

    /// Newest first, 200 at most.
    static func new(upTo latest: String, since commit: String, from remote: URL, token: String?) async throws -> [GitCommit] {
        try await fetch([latest], options: ["have \(commit)\n", "deepen 200\n"], from: remote, token: token) { repository in
            repository.commitsHere(from: latest)
        }
    }

    /// Its branches and tags.
    static func refs(of remote: URL, token: String?) async throws -> ProjectRefs {
        try await Task.detached {
            try inTemporaryRepository(of: remote) { try $0.remoteRefs(token: token) }
        }.value
    }

    /// Nothing of it needs to be here.
    static func deleteBranch(_ name: String, on remote: URL, token: String?) async throws {
        try await Task.detached {
            try inTemporaryRepository(of: remote) { try $0.push(":refs/heads/" + name, token: token) }
        }.value
    }

    private static func inTemporaryRepository<Result>(of remote: URL,
                                                      _ read: (GitRepository) throws -> Result) throws -> Result {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try read(GitRepository.create(at: folder, remote: remote))
    }

    @concurrent
    private static func fetch<Result>(_ ids: [String], options: [String], from remote: URL, token: String?,
                                      read: (GitRepository) -> Result) async throws -> Result {
        var request = URLRequest(url: remote.appending(path: "git-upload-pack"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-git-upload-pack-request", forHTTPHeaderField: "Content-Type")
        request.setValue("version=2", forHTTPHeaderField: "Git-Protocol")
        if let token, remote.host() == "github.com" {
            let login = Data("x-access-token:\(token)".utf8).base64EncodedString()
            request.setValue("Basic \(login)", forHTTPHeaderField: "Authorization")
        }
        let wants = ids.map { packet("want \($0)\n") }.joined()
        request.httpBody = Data((packet("command=fetch\n") + "0001" + packet("no-progress\n") + packet("filter tree:0\n")
            + wants + options.map(packet).joined() + packet("done\n") + "0000").utf8)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: Usage.shared)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        return try inTemporaryRepository(of: remote) { repository in
            try repository.add(pack: pack(in: data))
            return read(repository)
        }
    }

    /// A line of Git's protocol: its length in 4 hex digits (these included), then the text.
    private static func packet(_ text: String) -> String {
        let length = String(text.utf8.count + 4, radix: 16)
        return String(repeating: "0", count: 4 - length.count) + length + text
    }

    /// What the lines on band 1 carry.
    private static func pack(in data: Data) -> Data {
        let bytes = [UInt8](data)
        var pack = Data()
        var index = 0
        while index + 4 <= bytes.count,
              let length = Int(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) {
            guard length > 4 else { index += 4; continue }  // between sections
            let end = min(index + length, bytes.count)
            if bytes[index + 4] == 1 { pack.append(contentsOf: bytes[(index + 5)..<end]) }
            index = end
        }
        return pack
    }
}
