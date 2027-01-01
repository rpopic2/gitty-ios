import SwiftUI

/// Which files the Code level lists, and whose changes the feed shows.
struct FilterAlert: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var text: String
    let projectID: String

    func body(content: Content) -> some View {
        content
            .alert("Filter Files", isPresented: $isPresented) {
                TextField("*.cs !*Test.cs", text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Clear", role: .destructive) { apply("") }
                Button("Done") { apply(text) }
            } message: {
                Text("Patterns with spaces between them. Start one with ! to leave files out. It’s for Code and the changes in the feed.")
            }
    }

    private func apply(_ text: String) {
        let old = ProjectFilterStore.standard.filter(for: projectID)
        ProjectFilterStore.standard.save(text, for: projectID)
        guard ProjectFilterStore.standard.filter(for: projectID) != old else { return }
        CloneChanges.shared.didChangeFilter(projectID)
    }
}
