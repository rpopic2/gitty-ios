import SwiftUI

/// What every Show Info looks like: the subject in a box, a line of numbers under it, then what can be
/// done with it (`InfoRow`).
struct InfoSheet<Subject: View, Numbers: View, Rows: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let subject: () -> Subject
    @ViewBuilder let numbers: () -> Numbers
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        NavigationStack {
            List {
                Section {
                    subject()
                } footer: {
                    numbers()
                        .font(.footnote)
                        .monospacedDigit()
                }
                Section { rows() }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// A file's name over its folder, a commit's message over who and when.
struct InfoSubject: View {
    let title: AttributedString
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .textSelection(.enabled)
            if !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// With a › when it opens something else, or `detail` in its place.
struct InfoRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    var detail: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: systemImage).foregroundStyle(.tint)
                }
                Spacer(minLength: 8)
                if let detail {
                    Text(verbatim: detail)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    NavigationChevron()
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}
