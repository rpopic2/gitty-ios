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
                report = Self.report()
            }
            .tint(.red)
        }
        .onAppear { report = Self.report() }
    }

    private static func report() -> String {
        let counts = Usage.shared.current()
        let kinds = Usage.Kind.allCases.map { ($0.rawValue, counts.kinds[$0] ?? Usage.Count()) }
            .sorted { $0.1.bytes > $1.1.bytes }
        let total = Usage.Count(requests: kinds.reduce(0) { $0 + $1.1.requests },
                                bytes: kinds.reduce(0) { $0 + $1.1.bytes })
        let units = Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .abbreviated,
                                              maximumUnitCount: 2)
        let times = [("open", counts.openTime), ("processor", counts.processorTime)]
            .map { "\($0): \(Duration.seconds($1).formatted(units))" }
            + ["reading symbols: \(Int(counts.symbolsTime * 1_000).formatted()) ms"]
        let requests = (kinds + [("total", total)])
            .map { "\($0): \($1.requests) requests, \($1.bytes.formatted(.byteCount(style: .file)))" }
        return (["gitty usage since \(counts.since.formatted(date: .abbreviated, time: .shortened))"] + times + requests)
            .joined(separator: "\n")
    }
}
