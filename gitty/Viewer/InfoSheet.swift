import SwiftUI

/// What every Show Info looks like, a file's (`FileInfoView`), a commit's or a comparison's
/// (`DiffInfoView`): what it is in the first box, a line of numbers under it (text, nothing to
/// tap), then what can be done with it (`InfoRow`).
struct InfoSheet<Subject: View, Numbers: View, Rows: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let subject: () -> Subject
    @ViewBuilder let numbers: () -> Numbers
    @ViewBuilder let rows: () -> Rows
    @Environment(\.dismiss) private var dismiss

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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// The first box's text: a file's name over its folder, a commit's message over who and when.
struct InfoSubject: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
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

/// Something to do: with a › when it opens something else, or `detail` in its place.
struct InfoRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    var detail: String? = nil
    let action: @MainActor () -> Void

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
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}
