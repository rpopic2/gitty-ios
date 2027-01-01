import SwiftUI

/// A branch about to be deleted, once it's confirmed.
struct BranchDeletion {
    let name: String
    /// What's lost by it.
    let warning: String
}

/// Asks first.
struct DeleteBranchDialog: ViewModifier {
    @Binding var deletion: BranchDeletion?
    let branches: ProjectBranches

    func body(content: Content) -> some View {
        content
            .confirmationDialog(deletion.map { String(localized: "Delete “\($0.name)”?") } ?? "",
                                isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                                titleVisibility: .visible, presenting: deletion) { deletion in
                Button("Delete Branch", role: .destructive) { branches.delete(deletion.name) }
            } message: { deletion in
                Text(verbatim: deletion.warning)
            }
    }
}
