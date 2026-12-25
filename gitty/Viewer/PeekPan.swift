import UIKit

/// The line-number peek's drag, with a finger or two on a trackpad. Scrolling and going back wait for
/// its first move to tell that a drag isn't one.
@MainActor
final class PeekPan: NSObject, UIGestureRecognizerDelegate {
    let recognizer = UIPanGestureRecognizer()
    /// From where in the window the drag started and which way it's going.
    var shouldBegin: @MainActor (_ startX: CGFloat, _ velocity: CGPoint) -> Bool = { _, _ in false }
    /// Left is below 0.
    var onChange: @MainActor (CGFloat) -> Void = { _ in }
    var onEnd: @MainActor () -> Void = {}

    override init() {
        super.init()
        recognizer.allowedScrollTypesMask = .continuous
        recognizer.addTarget(self, action: #selector(panned(_:)))
        recognizer.delegate = self
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed: onChange(recognizer.translation(in: recognizer.view?.window).x)
        case .ended, .cancelled: onEnd()
        default: break
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // In the window: the list itself moves while the blame is open.
        guard let window = recognizer.view?.window else { return false }
        return shouldBegin(recognizer.location(in: window).x - recognizer.translation(in: window).x,
                           recognizer.velocity(in: window))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer
    }
}
