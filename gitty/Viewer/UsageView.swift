import SwiftUI

/// In Settings. The numbers are from when it appears.
struct UsageView: View {
    @State private var isOn = Usage.shared.isOn
    @State private var counts = Usage.Counts()

    var body: some View {
        let kinds = counts.kinds, sorted = kinds.keys.sorted { kinds[$0]!.bytes > kinds[$1]!.bytes }
        List {
            Toggle("Count Usage", isOn: $isOn)
            Section {
                LabeledContent("Since", value: counts.since.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Open", value: Self.text(counts.openTime))
                LabeledContent("Processor", value: Self.text(counts.processorTime))
            } footer: {
                Text("iOS doesn’t tell apps how much battery they use. The processor’s time shows how hard gitty worked.")
            }
            if !kinds.isEmpty {
                Section {
                    ForEach(sorted, id: \.self) { row(Self.name(of: $0), kinds[$0]!) }
                    row("Total", Usage.Count(requests: kinds.values.reduce(0) { $0 + $1.requests },
                                             bytes: kinds.values.reduce(0) { $0 + $1.bytes }))
                        .fontWeight(.semibold)
                }
            }
            Button("Reset", role: .destructive) {
                Usage.shared.reset()
                counts = Usage.shared.current()
            }
        }
        .navigationTitle("Usage")
        .onAppear { counts = Usage.shared.current() }
        .onChange(of: isOn) { Usage.shared.isOn = isOn }
    }

    private func row(_ title: LocalizedStringKey, _ count: Usage.Count) -> some View {
        LabeledContent(title) {
            Text("^[\(count.requests) request](inflect: true) · \(count.bytes.formatted(.byteCount(style: .file)))")
                .monospacedDigit()
        }
    }

    private static func name(of kind: Usage.Kind) -> LocalizedStringKey {
        switch kind {
        case .issues: "Issues & PRs"
        case .git: "Git"
        case .files: "Files"
        case .commits: "Commits"
        case .other: "Other"
        }
    }

    private static func text(_ time: TimeInterval) -> String {
        Duration.seconds(time).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated,
                                                maximumUnitCount: 2))
    }
}
