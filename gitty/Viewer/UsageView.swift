import SwiftUI

/// In Settings. The numbers are from when it appears.
struct UsageView: View {
    @State private var report = ""

    var body: some View {
        ScrollView {
            Text(verbatim: report)
                .monospaced()
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Usage")
        .toolbar {
            Button("Reset") {
                Usage.shared.reset()
                Task { report = await Self.report() }
            }
            .tint(.red)
        }
        .task { report = await Self.report() }
    }

    private static func report() async -> String {
        let counts = Usage.shared.current()
        let kinds = Usage.Kind.allCases.map { ($0.rawValue, counts.kinds[$0] ?? Usage.Count()) }
            .sorted { $0.1.bytes > $1.1.bytes }
        let total = Usage.Count(requests: kinds.reduce(0) { $0 + $1.1.requests },
                                bytes: kinds.reduce(0) { $0 + $1.1.bytes })
        let units = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .abbreviated,
                                              maximumUnitCount: 2)
        let memory = await Int64(ProjectSymbolIndex.shared.memory())
        let times = [("open", counts.openTime), ("processor", counts.processorTime)]
            .map { line($0, "", Duration.seconds($1).formatted(units)) }
            + [line("symbols", "", "\(Int(counts.symbolsTime * 1_000).formatted()) ms"),
               line("  memory", "", memory.formatted(.byteCount(style: .memory)))]
        let requests = (kinds + [("total", total)])
            .map { line($0, $1.requests.formatted(), $1.bytes.formatted(.byteCount(style: .file))) }
        let since = "gitty usage since \(counts.since.formatted(date: .abbreviated, time: .shortened))"
        return ([since, ""] + times + ["", line("", "requests", "data")] + requests).joined(separator: "\n")
    }

    /// Lined up with spaces, as tabs stop elsewhere in other apps. It fits a phone's width.
    private static func line(_ name: String, _ requests: String, _ value: String) -> String {
        func right(_ text: String, _ width: Int) -> String { String(repeating: " ", count: max(1, width - text.count)) + text }
        return name.padding(toLength: 9, withPad: " ", startingAt: 0) + right(requests, 9) + right(value, 14)
    }
}
