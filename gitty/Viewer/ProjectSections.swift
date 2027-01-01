import SwiftUI

/// Which files the Code level lists. Saved as it changes, applied when editing ends.
struct FilterSection: View {
    let projectID: String
    @State private var filterText = ""
    @State private var filter = FileFilter.none
    @FocusState private var isEditingFilter: Bool

    var body: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(filter.isEmpty ? Color.secondary : Color.accentColor)
                    .accessibilityHidden(true)
                TextField("Filter files", text: $filterText)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($isEditingFilter)
                    .onSubmit { applyFilter() }
                    .accessibilityLabel("Filter")
                    .accessibilityHint("Space-separated patterns such as *.cs. Start one with ! to leave files out.")
                if !filterText.isEmpty {
                    Button("Clear Filter", systemImage: "xmark.circle.fill") {
                        filterText = ""
                        applyFilter()
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.borderless)  // only the button, not the whole row
                }
            }
            .onChange(of: isEditingFilter) { _, isEditing in
                if !isEditing { applyFilter() }
            }
            // The Code level reads it when it shows, even with the field still editing.
            .onChange(of: filterText) { ProjectFilterStore.standard.save(filterText, for: projectID) }
            .onAppear {
                filterText = ProjectFilterStore.standard.text(for: projectID)
                filter = FileFilter(filterText)
            }
            // Left while typing.
            .onDisappear { applyFilter() }
        }
    }

    private func applyFilter() {
        ProjectFilterStore.standard.save(filterText, for: projectID)
        let new = FileFilter(filterText.trimmingCharacters(in: .whitespaces))
        guard new != filter else { return }
        filter = new
        CloneChanges.shared.didChangeFilter(projectID)  // the Code level indexes again
    }
}

/// The same, from a menu.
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

/// The one in progress (closing the composer with its X keeps it here) and the last one shared.
struct ReviewSection: View {
    let projectID: String
    @Environment(ReviewDraft.self) private var review: ReviewDraft?
    @State private var shownSharedReview: SharedReview?

    var body: some View {
        if let review {
            let state = review.review(for: projectID)
            Section("Review") {
                if !state.hasDraft, state.shared == nil {
                    reviewRow(title: String(localized: "No Review Yet"), systemImage: "text.bubble", detail: nil)
                } else {
                    if state.hasDraft {
                        Button { review.open(projectID: projectID) } label: {
                            reviewRow(title: String(localized: "In Progress"), systemImage: "text.bubble",
                                      detail: Self.comments(state.commentCount))
                        }
                        .swipeActions {
                            Button(role: .destructive) { review.delete(projectID: projectID) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    if let shared = state.shared {
                        Button { shownSharedReview = shared } label: {
                            reviewRow(title: String(localized: "Last Shared"), systemImage: "checkmark.bubble",
                                      detail: Self.comments(shared.commentCount)
                                          + " · " + shared.date.formatted(.relative(presentation: .named)))
                        }
                        .sheet(item: $shownSharedReview) { shared in
                            SharedReviewView(review: shared)
                                .presentationDetents([.medium, .large])
                                .presentationDragIndicator(.visible)
                        }
                        .swipeActions {
                            Button(role: .destructive) { review.deleteShared(projectID: projectID) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    static func comments(_ count: Int) -> String {
        count == 1 ? String(localized: "1 comment") : String(localized: "\(count) comments")
    }

    /// The title, then the detail, smaller.
    private func reviewRow(title: String, systemImage: String, detail: String?) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
        }
    }
}
