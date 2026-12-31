import CoreText
import Foundation
import UIKit

/// Immutable, so it can safely cross from the background thread that builds it.
nonisolated struct RenderedText: @unchecked Sendable {
    let attributedString: NSAttributedString
}

/// Safari's raw `text/plain` style, from WebKit's source:
/// - `SettingsBaseCocoa.mm`: Courier, 13.
/// - `TextDocumentParser.cpp`: `<pre style="word-wrap: break-word; white-space: pre-wrap">`,
///   `color-scheme: light dark`.
/// - Default CSS: body margin 8, `<pre>` margin 1em, collapsing to 13 top/bottom and 8 left/right;
///   `tab-size` 8.
nonisolated enum RawTextStyle {
    static var fontSize: CGFloat { CodeTextStyle.current.size }
    static let tabWidthInSpaces: CGFloat = 8
    static let insets = UIEdgeInsets(top: 13, left: 8, bottom: 13, right: 8)

    static var font: UIFont {
        CodeTextStyle.current.uiFont
    }

    static var textColor: UIColor { .label }
    static var backgroundColor: UIColor { .systemBackground }

    static func paragraphStyle(for font: UIFont) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        // Breaks a word that is longer than the line, like `break-word`.
        style.lineBreakMode = .byWordWrapping
        // No UIKit line-breaking rules (push-out, Hangul word priority), to match WebKit.
        style.lineBreakStrategy = []
        style.hyphenationFactor = 0
        style.tabStops = []
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        style.defaultTabInterval = spaceWidth * tabWidthInSpaces
        return style
    }

    /// TextKit 1 with contiguous layout, so every line's height is exact and nothing is re-estimated
    /// while scrolling. Create the view with `usingTextLayoutManager: false`.
    @MainActor
    static func configure(_ textView: UITextView) {
        textView.isEditable = false
        textView.isSelectable = true
        textView.dataDetectorTypes = []
        textView.adjustsFontForContentSizeCategory = false
        textView.backgroundColor = backgroundColor
        textView.textContainerInset = insets
        textView.textContainer.lineFragmentPadding = 0
        textView.layoutManager.allowsNonContiguousLayout = false
        textView.alwaysBounceVertical = true
        textView.showsHorizontalScrollIndicator = false
        textView.contentInsetAdjustmentBehavior = .automatic
        // No Writing Tools in the menu.
        textView.writingToolsBehavior = .none
        if #available(iOS 26.0, *) {
            // Like Safari 26.
            textView.topEdgeEffect.style = .soft
        }
    }

    /// Only Copy, Select All, Share and Search Web. Call it from
    /// `textView(_:editMenuForTextIn:suggestedActions:)`.
    @MainActor
    /// `extra` goes first.
    static func editMenu(from suggested: [UIMenuElement], adding extra: [UIMenuElement] = []) -> UIMenu {
        UIMenu(children: extra + keptMenuElements(suggested))
    }

    /// Adds a comment on the selection to the review.
    @MainActor
    static func commentItems(for range: NSRange, onComment: ((NSRange) -> Void)?) -> [UIMenuElement] {
        guard let onComment, range.length > 0 else { return [] }
        let action = UIAction(title: String(localized: "Comment"),
                              image: UIImage(systemName: "text.bubble")) { _ in onComment(range) }
        return [action]
    }

    /// Searches symbols for the selection. Empty when there's nothing to search with (`searchTerm`
    /// decides).
    @MainActor
    static func searchItems(
        for range: NSRange, in textView: UITextView,
        searchTerm: ((String) -> String?)?, onSearch: ((String) -> Void)?
    ) -> [UIMenuElement] {
        guard let searchTerm, let onSearch, range.length > 0,
              NSMaxRange(range) <= textView.textStorage.length
        else { return [] }
        // A long selection searches with its start.
        let head = NSRange(location: range.location, length: min(range.length, 500))
        guard let term = searchTerm(textView.textStorage.attributedSubstring(from: head).string)
        else { return [] }
        let action = UIAction(title: String(localized: "Definition"),
                              image: UIImage(systemName: "magnifyingglass")) { _ in onSearch(term) }
        return [action]
    }

    /// For a one-line selection: where it's used, as a whole word.
    @MainActor
    static func occurrencesItems(for range: NSRange, in textView: UITextView,
                                 onFind: ((String, NSRange) -> Void)?) -> [UIMenuElement] {
        guard let onFind, range.length > 0, range.length <= 500, NSMaxRange(range) <= textView.textStorage.length,
              let term = Occurrences.term(fromSelection: textView.textStorage.mutableString.substring(with: range))
        else { return [] }
        let action = UIAction(title: String(localized: "Occurrences"),
                              image: UIImage(systemName: "text.magnifyingglass")) { _ in onFind(term, range) }
        return [action]
    }

    @MainActor
    private static func keptMenuElements(_ elements: [UIMenuElement]) -> [UIMenuElement] {
        let keptActions: Set<Selector> = [
            #selector(UIResponderStandardEditActions.copy(_:)),
            #selector(UIResponderStandardEditActions.selectAll(_:)),
            NSSelectorFromString("_share:"),  // Share is a private command on some iOS versions
        ]
        return elements.compactMap { element -> UIMenuElement? in
            if let menu = element as? UIMenu {
                if menu.identifier == .share { return menu }
                let children = keptMenuElements(menu.children)
                return children.isEmpty ? nil : menu.replacingChildren(children)
            }
            if let command = element as? UICommand, keptActions.contains(command.action) {
                return command
            }
            return isSearchWeb(element) ? element : nil
        }
    }

    /// A private item, so it's matched by name: a command like `_searchWeb:`, or an action whose
    /// identifier contains "searchWeb", depending on the iOS version.
    @MainActor
    private static func isSearchWeb(_ element: UIMenuElement) -> Bool {
        let name: String
        if let command = element as? UICommand {
            name = NSStringFromSelector(command.action)
        } else if let action = element as? UIAction {
            name = action.identifier.rawValue
        } else {
            return false
        }
        return name.range(of: "searchweb", options: .caseInsensitive) != nil
    }

    /// Safe to call off the main thread.
    static func render(_ document: StoredDocument) -> RenderedText {
        let string = RawTextDecoder.decode(document.data, contentType: document.metadata.contentType)
        let style = CodeTextStyle.current
        let font = style.uiFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraphStyle(for: font),
        ]
        let text = NSMutableAttributedString(string: string, attributes: attributes)
        style.theme.color(text, fileExtension: document.url.pathExtension)
        return RenderedText(attributedString: text)
    }
}

/// Safari's Courier, or JetBrains Mono (bundled).
nonisolated enum CodeFont: String, CaseIterable, Sendable {
    case jetBrainsMono, courier  // the default first, as Settings lists them

    static let `default` = CodeFont.jetBrainsMono

    var title: String {
        switch self {
        case .courier: "Courier"
        case .jetBrainsMono: "JetBrains Mono"
        }
    }

    var postScriptName: String {
        switch self {
        case .courier: "Courier"
        case .jetBrainsMono: "JetBrainsMono-Regular"
        }
    }
}

/// Saved in `UserDefaults`.
nonisolated struct CodeTextStyle: Equatable, Hashable, Sendable {
    var font: CodeFont
    var size: CGFloat
    var theme: SyntaxTheme
    /// Off, a page scrolls sideways, and anywhere else long lines are cut.
    var wrapsLines: Bool

    static let fontKey = "codeFont"
    static let sizeKey = "codeFontSize"
    static let themeKey = "syntaxTheme"
    static let wrapsLinesKey = "wrapsLines"
    static let defaultSize: CGFloat = 13
    static let sizes: ClosedRange<Double> = 9...24

    /// JetBrains Mono 13 and GitHub colors until something is chosen.
    static var current: CodeTextStyle {
        let defaults = UserDefaults.standard
        let font = defaults.string(forKey: fontKey).flatMap(CodeFont.init(rawValue:)) ?? .default
        let size = defaults.object(forKey: sizeKey) as? Double ?? Double(defaultSize)
        let theme = defaults.string(forKey: themeKey).flatMap(SyntaxTheme.init(rawValue:)) ?? .default
        return CodeTextStyle(font: font, size: CGFloat(min(max(size, sizes.lowerBound), sizes.upperBound)),
                             theme: theme, wrapsLines: defaults.object(forKey: wrapsLinesKey) as? Bool ?? true)
    }

    var uiFont: UIFont {
        uiFont(size: size)
    }

    /// `uiFont`'s.
    var lineHeight: CGFloat {
        uiFont.lineHeight
    }

    /// Without ligatures or contextual alternates: JetBrains Mono's are hundreds of substitutions that
    /// Core Text runs on every glyph, almost all of the main thread's time in hang reports from
    /// scrolling the Code level.
    func uiFont(size: CGFloat) -> UIFont {
        let key = FontCache.Key(font: font, size: size)
        if let known = FontCache.shared.font(for: key) { return known }
        let made = makeFont(size: size)
        FontCache.shared.keep(made, for: key)
        return made
    }

    private func makeFont(size: CGFloat) -> UIFont {
        guard let base = UIFont(name: font.postScriptName, size: size) else {
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        let plain = base.fontDescriptor.addingAttributes([
            .featureSettings: [
                [UIFontDescriptor.FeatureKey.type: kLigaturesType,
                 UIFontDescriptor.FeatureKey.selector: kCommonLigaturesOffSelector],
                [UIFontDescriptor.FeatureKey.type: kContextualAlternatesType,
                 UIFontDescriptor.FeatureKey.selector: kContextualAlternatesOffSelector],
            ],
        ])
        return UIFont(descriptor: plain, size: size)
    }

    /// At launch. SwiftUI may make the app more than once: registering again only logs "already
    /// exists".
    static func registerBundledFonts() {
        guard UIFont(name: CodeFont.jetBrainsMono.postScriptName, size: 12) == nil else { return }
        let urls = (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// The code fonts made so far: making one each time a title or block was drawn showed as hitches. Used
/// from any thread.
nonisolated final class FontCache: @unchecked Sendable {
    static let shared = FontCache()

    struct Key: Hashable {
        let font: CodeFont
        let size: CGFloat
    }

    private let lock = NSLock()
    private var fonts: [Key: UIFont] = [:]

    func font(for key: Key) -> UIFont? {
        lock.withLock { fonts[key] }
    }

    func keep(_ font: UIFont, for key: Key) {
        lock.withLock { fonts[key] = font }
    }
}
