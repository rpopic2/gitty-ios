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
                LabeledContent("Reading Symbols", value: Self.text(counts.symbolsTime ?? 0))
            } footer: {
                Text("iOS doesn’t tell apps how much battery they use. The processor’s time shows how hard gitty worked. Reading symbols is part of it.")
            }
            if !kinds.isEmpty {
                Section {
                    ForEach(sorted, id: \.self) { kind in
                        row(kinds[kind]!) { Self.label(of: kind) }
                    }
                    row(Usage.Count(requests: kinds.values.reduce(0) { $0 + $1.requests },
                                    bytes: kinds.values.reduce(0) { $0 + $1.bytes })) { Text("Total") }
                        .fontWeight(.semibold)
                } footer: {
                    Text("Profile pictures aren’t counted.")
                }
            }
            Button("Copy Usage") { UIPasteboard.general.string = report }
            Button("Reset", role: .destructive) {
                Usage.shared.reset()
                counts = Usage.shared.current()
            }
        }
        .navigationTitle("Usage")
        .onAppear { counts = Usage.shared.current() }
        .onChange(of: isOn) { Usage.shared.isOn = isOn }
    }

    /// To paste somewhere: what's shown, as plain text.
    private var report: String {
        let kinds = counts.kinds.sorted { $0.value.bytes > $1.value.bytes }.map { kind, count in
            "\(kind.rawValue): \(count.requests) requests, \(count.bytes.formatted(.byteCount(style: .file)))"
        }
        return (["gitty usage since \(counts.since.formatted(date: .abbreviated, time: .shortened))",
                 "open: \(Self.text(counts.openTime))", "processor: \(Self.text(counts.processorTime))",
                 "reading symbols: \(Self.text(counts.symbolsTime ?? 0))"] + kinds)
            .joined(separator: "\n")
    }

    private func row(_ count: Usage.Count, @ViewBuilder label: () -> some View) -> some View {
        LabeledContent {
            Text("^[\(count.requests) request](inflect: true) · \(count.bytes.formatted(.byteCount(style: .file)))")
                .monospacedDigit()
        } label: {
            label()
        }
    }

    @ViewBuilder
    private static func label(of kind: Usage.Kind) -> some View {
        switch kind {
        case .issues:
            Text("Issues & PRs")
            Text("Their lists, comments and changes")
        case .git:
            Text("Git")
            Text("Clone, pull and fetch")
        case .files:
            Text("Files")
            Text("Projects that aren’t cloned")
        case .commits:
            Text("Commits")
            Text("History and diffs of projects that aren’t cloned")
        case .images:
            Text("Images")
            Text("Opened from posts")
        case .signIn:
            Text("Sign-In")
            Text("Signing in to GitHub, and staying signed in")
        }
    }

    private static func text(_ time: TimeInterval) -> String {
        Duration.seconds(time).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated,
                                                maximumUnitCount: 2))
    }
}
