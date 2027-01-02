import SwiftUI

/// Who liked something, or reacted in another way: a heart's number counts all of them.
struct ReactionList: View {
    let post: Likable
    let projectID: String
    @State private var reactions: [Reaction] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List(reactions) { reaction in
                HStack(spacing: 12) {
                    Avatar(url: reaction.avatar)
                        .frame(width: 32, height: 32)
                    Text(verbatim: reaction.author)
                    Spacer()
                    Text(verbatim: reaction.emoji)
                }
                .accessibilityElement(children: .combine)
            }
            .overlay {
                if isLoading {
                    ProgressView()
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).padding()
                }
            }
            .navigationTitle("Reactions")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            do {
                let service = RepoLink.ofProject(projectID)?.issues as? any IssueWriter
                reactions = try await service?.reactions(to: post) ?? []
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}
