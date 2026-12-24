import SwiftUI
import UIKit

/// The search's text field: a UIKit text field, like Safari's. It takes focus when it appears, has
/// the system clear button, and keeps its own selection valid as the text changes. (SwiftUI's
/// `TextField(selection:)` with a preset selection crashed on delete, because the selection still
/// pointed into the old, longer text.)
private struct BarTextField: UIViewRepresentable {
    @Binding var text: String
    let onSubmit: @MainActor () -> Void
    let placeholder: String
    /// Opening, the whole text is selected, so typing replaces it. `false`: the caret goes at its
    /// end (a search that's being typed, handed over from another field).
    let selectsAll: Bool

    // An explicit init (not the memberwise one) so passing in an existing `@MainActor` closure
    // doesn't warn about converting it to `@Sendable`.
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
        // Once it's in a window: bring up the keyboard and select the whole text, like Safari, so
        // typing replaces it.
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

/// Searching symbols: the bar becomes a search field above the keyboard, and the list filters as
/// you type. The keyboard's Search key or a swipe down closes it and keeps the filter (so does
/// a swipe on the cards, in Symbols); the field's clear button clears it.
struct SymbolSearchEditor: View {
    @Binding var query: String
    /// Results are still coming in: a small spinner at the end of the field.
    let isSearching: Bool
    let placeholder: String
    let onClose: @MainActor () -> Void
    /// Return on the keyboard.
    let onSubmit: @MainActor () -> Void
    /// Opening, its text is selected (`false`: the caret at its end, for a search being typed).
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
            // Swiping down on the search bar closes the search (what's typed stays).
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

/// A downward swipe on the bar: hides the keyboard, then runs `action`.
/// The lists above the bars hide the keyboard as soon as they scroll.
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

/// The field's shape: a glass capsule on iOS 26+, a rounded field on iOS 18.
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

/// iOS 18 draws the toolbar material behind the bar. iOS 26's glass field floats on its own.
struct EditorBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.background(.bar, ignoresSafeAreaEdges: .bottom)
        }
    }
}
