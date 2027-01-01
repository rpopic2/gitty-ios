import SwiftUI

/// In Settings. The numbers are from when it appears.
struct UsageView: View {
    @State private var isOn = Usage.shared.isOn
    @State private var report = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Toggle("Count Usage", isOn: $isOn)
                Text(verbatim: report).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Usage")
        .toolbar {
            Button("Reset", role: .destructive) {
                Usage.shared.reset()
                report = Self.report()
            }
            Button("Copy") { UIPasteboard.general.string = report }
        }
        .onAppear { report = Self.report() }
        .onChange(of: isOn) { Usage.shared.isOn = isOn }
    }

    private static func report() -> String {
        let counts = Usage.shared.current(), kinds = counts.kinds.sorted { $0.value.bytes > $1.value.bytes }
        let total = Usage.Count(requests: kinds.reduce(0) { $0 + $1.value.requests },
                                bytes: kinds.reduce(0) { $0 + $1.value.bytes })
        let times = [("open", counts.openTime), ("processor", counts.processorTime),
                     ("reading symbols", counts.symbolsTime ?? 0)]
        let requests = kinds.map { ($0.key.rawValue, $0.value) } + [("total", total)]
        return (["gitty usage since \(counts.since.formatted(date: .abbreviated, time: .shortened))"]
            + times.map { "\($0): \(text($1))" }
            + requests.map { "\($0): \($1.requests) requests, \($1.bytes.formatted(.byteCount(style: .file)))" })
            .joined(separator: "\n")
    }

    private static func text(_ time: TimeInterval) -> String {
        Duration.seconds(time).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated,
                                                maximumUnitCount: 2))
    }
}
