import SwiftUI

/// Which files the Code level lists, and whose changes the feed shows. Saved however it's closed.
struct FilterSheet: View {
    let projectID: String
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(projectID: String) {
        self.projectID = projectID
        // A pattern on each line, also if it was saved as one line.
        _text = State(initialValue: FileFilter.patterns(in: ProjectFilterStore.text(for: projectID)).joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text("A pattern on each line, like *.swift or Sources/. Start one with ! to leave files out. It’s for Code and the changes in the feed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)  // as the text in the editor
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 12)
            .navigationTitle("Filter Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .onDisappear { save() }
    }

    private func save() {
        let patterns = FileFilter.patterns(in: text)
        guard patterns != FileFilter.patterns(in: ProjectFilterStore.text(for: projectID)) else { return }
        ProjectFilterStore.save(patterns.joined(separator: "\n"), for: projectID)
        CloneChanges.shared.didChangeFilter(projectID)
    }
}
