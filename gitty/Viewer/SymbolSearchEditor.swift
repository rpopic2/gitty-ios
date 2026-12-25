import SwiftUI
import UIKit

/// A UIKit text field, like Safari's: focused when it appears, with the system clear button. (SwiftUI's
/// `TextField(selection:)` with a preset selection crashed on delete: it still pointed into the old,
/// longer text.)
private struct BarTextField: UIViewRepresentable {
    @Binding var text: String
    let onSubmit: @MainActor () -> Void
    let placeholder: String
    /// So typing replaces the text. `false`: the caret goes at its end (a search that's being typed).
    let selectsAll: Bool

    // Not the memberwise one, which warns about converting a `@MainActor` closure to `@Sendable`.
    init(text: Binding<String>, onSubmit: @escaping @MainActor () -> Void, placeholder: String, selectsAll: Bool) {
        _text = text
        self.onSubmit = onSubmit
        self.placeholder = placeholder
        self.selectsAll = selectsAll
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.text = text
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.clearButtonMode = .whileEditing
        field.placeholder = placeholder
        field.keyboardType = .asciiCapable  // symbol names
        field.returnKeyType = .search
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        // Fill the width it's given instead of sizing to its text.
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The keyboard comes up only once it's in a window.
        let selectsAll = selectsAll
        Task { @MainActor in
            field.becomeFirstResponder()
            if selectsAll { field.selectAll(nil) }
        }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSubmit = onSubmit
        if field.text != text { field.text = text }
        if field.placeholder != placeholder { field.placeholder = placeholder }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        var onSubmit: @MainActor () -> Void

        init(text: Binding<String>, onSubmit: @escaping @MainActor () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        @objc func textChanged(_ field: UITextField) {
            text.wrappedValue = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            onSubmit()
            return false
        }
    }
}

/// The search field above the keyboard. Return or a swipe down closes it and keeps what's typed.
struct SymbolSearchEditor: View {
    @Binding var query: String
    /// A small spinner at the end of the field.
    let isSearching: Bool
    let placeholder: String
    let onClose: @MainActor () -> Void
    let onSubmit: @MainActor () -> Void
    /// See `BarTextField.selectsAll`.
    let selectsAll: Bool

    init(query: Binding<String>, isSearching: Bool, placeholder: String, onClose: @escaping @MainActor () -> Void,
         onSubmit: @escaping @MainActor () -> Void, selectsAll: Bool) {
        _query = query
        self.isSearching = isSearching
        self.placeholder = placeholder
        self.onClose = onClose
        self.onSubmit = onSubmit
        self.selectsAll = selectsAll
    }

    var body: some View {
        field
            .padding(.horizontal, FieldMetrics.margin)
            .padding(.vertical, 8)
            .modifier(EditorBarBackground())
            // What's typed stays.
            .modifier(OnSwipeDown { onClose() })
            .accessibilityAction(.escape) { onClose() }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            BarTextField(text: $query, onSubmit: onSubmit, placeholder: placeholder, selectsAll: selectsAll)
            if isSearching {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Searching")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: FieldMetrics.height)
        .modifier(FieldBackground())
    }
}

/// Hides the keyboard, then runs `action`.
private struct OnSwipeDown: ViewModifier {
    let action: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 12).onEnded { drag in
                let down = drag.translation.height
                guard down > 20, down > abs(drag.translation.width) else { return }
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
                action()
            }
        )
    }
}

enum FieldMetrics {
    static let height: CGFloat = 44
    static let cornerRadius: CGFloat = 12
    static let margin: CGFloat = 12
}

/// A glass capsule on iOS 26+, a rounded field on iOS 18.
struct FieldBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(
                Color(uiColor: .tertiarySystemFill),
                in: RoundedRectangle(cornerRadius: FieldMetrics.cornerRadius, style: .continuous)
            )
        }
    }
}

/// iOS 18 draws the toolbar material behind the bar; iOS 26's glass field floats on its own.
struct EditorBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.background(.bar, ignoresSafeAreaEdges: .bottom)
        }
    }
}
