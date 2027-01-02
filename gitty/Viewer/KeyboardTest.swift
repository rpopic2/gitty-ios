import SwiftUI
import UIKit

/// TEST, to be taken back: what opens and closes the keyboard, and which gestures are going on then.
@MainActor @Observable
final class KeyboardTest: NSObject {
    static let shared = KeyboardTest()
    private(set) var lines: [String] = []
    /// Of what last began editing.
    private(set) var callers = ""
    @ObservationIgnored private let start = Date.now

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(note(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        center.addObserver(self, selector: #selector(note(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(note(_:)), name: UITextView.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(note(_:)), name: UITextView.textDidEndEditingNotification, object: nil)
    }

    @objc private func note(_ notification: Notification) {
        let name = notification.name.rawValue.replacingOccurrences(of: "Notification", with: "")
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        let gestures = windows.flatMap { going(in: $0) }
        let seconds = String(format: "%.2f", Date.now.timeIntervalSince(start))
        lines.append("\(seconds) \(name): \(gestures.isEmpty ? "no gesture" : gestures.joined(separator: ", "))")
        if notification.name == UITextView.textDidBeginEditingNotification {
            callers = Thread.callStackSymbols.dropFirst().prefix(45).joined(separator: "\n")
        }
    }

    private func going(in view: UIView) -> [String] {
        let here = (view.gestureRecognizers ?? []).filter { [.began, .changed, .ended].contains($0.state) }.map {
            "\(NSStringFromClass(type(of: $0))) \($0.state.rawValue) on \(NSStringFromClass(type(of: view)))"
        }
        return here + view.subviews.flatMap { going(in: $0) }
    }
}

/// Tapped, it copies all of it.
struct KeyboardTestView: View {
    var body: some View {
        let lines = KeyboardTest.shared.lines
        Text(verbatim: lines.isEmpty ? "Keyboard test" : lines.suffix(6).joined(separator: "\n"))
            .font(.system(size: 9, design: .monospaced))
            .foregroundStyle(.black)
            .padding(4)
            .background(.yellow)
            .onTapGesture { UIPasteboard.general.string = lines.suffix(8).joined(separator: "\n") + "\n\n" + KeyboardTest.shared.callers }
    }
}
