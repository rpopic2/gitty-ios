import Foundation

/// Downloaded files' decoded text, the recently used ones kept. Decoded as when the symbols were
/// indexed, so their ranges match.
actor FileTextCache {
    static let shared = FileTextCache()

    static let capacity = 64

    private var texts: [URL: String] = [:]
    private var order: [URL] = []

    /// Tabs expanded, with its first line and indentation. `nil` if the file isn't saved.
    nonisolated func code(of range: NSRange, in file: URL,
                          priority: TaskPriority) async -> (code: String, firstLine: Int, indent: Int)? {
        guard let text = await text(of: file) else { return nil }
        return await Task.detached(priority: priority) {
            let utf16 = text as NSString
            guard NSMaxRange(range) <= utf16.length else { return nil }
            return (TabExpansion.expand(utf16.substring(with: range)), ReviewText.lineNumber(at: range.location, in: utf16),
                    CodePieces.indentation(before: range.location, in: utf16))
        }.value
    }

    /// A clone's or folder's files changed.
    func forgetAll() {
        texts = [:]
        reading = [:]
        order = []
    }

    func forget(_ file: URL) {
        texts[file] = nil
        reading[file] = nil
        order.removeAll { $0 == file }
    }

    /// Requests that arrive while it's being read share that read.
    func text(of file: URL) async -> String? {
        if let text = texts[file] {
            touch(file)
            return text
        }
        if let reading = reading[file] { return await reading.value }
        let read = Task.detached(priority: .userInitiated) { () -> String? in
            guard let document = await DocumentStore.shared.cached(file) else { return nil }
            return document.data.text
        }
        reading[file] = read
        let text = await read.value
        guard reading[file] == read else { return text }  // forgotten meanwhile: not kept
        reading[file] = nil
        if let text {
            texts[file] = text
            touch(file)
            while order.count > Self.capacity { texts[order.removeFirst()] = nil }
        }
        return text
    }

    private var reading: [URL: Task<String?, Never>] = [:]

    private func touch(_ file: URL) {
        order.removeAll { $0 == file }
        order.append(file)
    }
}

nonisolated extension Data {
    /// As UTF-8, whatever it is, without the byte-order mark Visual Studio puts first.
    var text: String {
        String(decoding: starts(with: [0xEF, 0xBB, 0xBF]) ? dropFirst(3) : self, as: UTF8.self)
    }
}
