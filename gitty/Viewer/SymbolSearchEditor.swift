import SwiftUI
import UIKit

/// A UIKit text field, like Safari's: focused when it appears, with the system clear button. (SwiftUI's
/// `TextField(selection:)` with a preset selection crashed on delete: it still pointed into the old,
/// longer text.)
private struct BarTextField: UIViewRepresentable {
    @Binding var text: String
    let onClose: () -> Void
    let onSubmit: () -> Void
    let placeholder: String
    /// Names in code. `false`: any language's keyboard.
    let isCode: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onClose: onClose, onSubmit: onSubmit)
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
        field.keyboardType = isCode ? .asciiCapable : .default
        field.returnKeyType = .search
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        // Fill the width it's given instead of sizing to its text.
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The keyboard comes up only once it's in a window.
        Task { @MainActor in
            field.becomeFirstResponder()
            field.selectAll(nil)  // typing replaces it
        }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onClose = onClose
        context.coordinator.onSubmit = onSubmit
        if field.text != text { field.text = text }
        if field.placeholder != placeholder { field.placeholder = placeholder }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        var onClose: () -> Void
        var onSubmit: () -> Void

        init(text: Binding<String>, onClose: @escaping () -> Void, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onClose = onClose
            self.onSubmit = onSubmit
        }

        @objc func textChanged(_ field: UITextField) {
            text.wrappedValue = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            onSubmit()
            return false
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            onClose()
        }
    }
}

/// The search field above the keyboard. Return or a swipe down closes it and keeps what's typed.
struct SymbolSearchEditor: View {
    @Binding var query: String
    /// A small spinner at the end of the field.
    let isSearching: Bool
    let placeholder: String
    let isCode: Bool
    let onClose: () -> Void
    let onSubmit: () -> Void
    /// Typing ends only a moment after a swipe has closed the keyboard.
    @State private var isLeaving = false

    // UIKit's keyboard guide places the field: SwiftUI's own keyboard room, on a pushed page, left it floating.
    var body: some View {
        KeyboardDocked(lift: 0, menuItem: { nil }) {
            field
                .modifier(FieldBar())
                // What's typed stays.
                .gesture(SwipeDown())
                .accessibilityAction(.escape) { onClose() }
                .offset(y: isLeaving ? 120 : 0)
                .animation(.smooth(duration: 0.25), value: isLeaving)
        }
        .ignoresSafeArea(.keyboard)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in isLeaving = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in isLeaving = false }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            BarTextField(text: $query, onClose: onClose, onSubmit: onSubmit, placeholder: placeholder, isCode: isCode)
            if isSearching {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Searching")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .modifier(FieldBackground())
    }
}

/// Hides the keyboard. The swipe that closes the page waits for it: given up halfway,
/// that one brings the keyboard back.
struct SwipeDown: UIGestureRecognizerRepresentable {
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let drag = UIPanGestureRecognizer()
        drag.delegate = context.coordinator
        return drag
    }

    func handleUIGestureRecognizerAction(_ drag: UIPanGestureRecognizer, context: Context) {
        guard drag.state == .began else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let drag = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let speed = drag.velocity(in: drag.view)
            return speed.y > abs(speed.x)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // Not the field's own, like scrolling a long text.
            guard let field = gestureRecognizer.view, let view = other.view else { return false }
            return !view.isDescendant(of: field)
        }
    }
}

/// Around what's typed in.
struct FieldBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

/// Across the page, behind a field on top of the keyboard.
struct FieldBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, FeedPage.margin)
            .padding(.vertical, 8)
            .background {
                Color(uiColor: .systemBackground)
                    .overlay(alignment: .top) { Divider() }
                    .padding(.bottom, -200)  // behind the capsules too, to the screen's bottom
            }
    }
}
