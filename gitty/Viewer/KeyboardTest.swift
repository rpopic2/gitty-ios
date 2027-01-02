import SwiftUI
import UIKit

/// TEST, to be taken back: which views end or start where the keyboard's top is, as the page is swiped.
@MainActor
enum KeyboardTest {
    static var report = "Nothing yet"

    static func note(_ table: UIView, keyboardTop: CGFloat) {
        var lines = ["keyboard top \(Int(keyboardTop))", "", "Around the table:"]
        var view: UIView? = table
        while let here = view {
            lines.append(line(for: here))
            view = here.superview
        }
        lines += ["", "At the keyboard's top:"]
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows {
            lines.append("- \(NSStringFromClass(type(of: window)))")
            lines += edges(in: window, at: keyboardTop)
        }
        report = lines.joined(separator: "\n")
    }

    private static func edges(in view: UIView, at y: CGFloat) -> [String] {
        let frame = view.convert(view.bounds, to: nil)
        let isThere = abs(frame.minY - y) < 4 || abs(frame.maxY - y) < 4
        return (isThere ? [line(for: view)] : []) + view.subviews.flatMap { edges(in: $0, at: y) }
    }

    private static func line(for view: UIView) -> String {
        let frame = view.convert(view.bounds, to: nil)
        var line = "\(NSStringFromClass(type(of: view)).suffix(60)) \(Int(frame.minY)) to \(Int(frame.maxY))"
        if view.clipsToBounds { line += ", clips" }
        if view.layer.mask != nil { line += ", mask" }
        if view.isHidden || view.alpha < 1 { line += ", alpha \(view.isHidden ? 0 : view.alpha)" }
        if let color = view.backgroundColor, color.cgColor.alpha > 0 { line += ", colored" }
        return line
    }
}
