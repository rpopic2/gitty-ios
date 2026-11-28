import Foundation
import Testing
@testable import gitty

struct SymbolIndexerCSSTests {
    let source = #"""
    @import url("base.css");
    :root { --gap: 4px; }

    /* Buttons. */
    .button,
    .button:hover {
      color: #fff;
      margin: calc(var(--gap) * 2);
    }

    #main > nav a { display: flex; }

    @media (max-width: 600px) {
      .button { width: 100%; }
    }

    @keyframes fade {
      from { opacity: 0; }
      to { opacity: 1; }
    }

    .card {
      & .title { font-weight: bold; }
    }
    """#

    private func symbols(_ source: String) -> [CodeSymbol] {
        guard case .symbols(let symbols) = SymbolIndexer.index(source, fileExtension: "css") else {
            Issue.record("expected symbols")
            return []
        }
        return symbols
    }

    private func category(of piece: String) throws -> SyntaxCategory? {
        let runs = try #require(SyntaxHighlighter.runs(in: source, fileExtension: "css"))
        let text = source as NSString
        return runs.first { text.substring(with: $0.range) == piece }?.category
    }

    @Test func ruleSetsBySelector() {
        #expect(symbols(source).map { "\($0.kind.rawValue) \($0.name)" } == [
            "rule :root",
            "rule .button, .button:hover",
            "rule #main > nav a",
            "rule .button",
            "rule @keyframes fade",
            "rule .card",
        ])
    }

    @Test func aRuleSetKeepsTheCommentAboveIt() throws {
        let button = try #require(symbols(source).first { $0.name == ".button, .button:hover" })
        #expect((source as NSString).substring(with: button.range).hasPrefix("/* Buttons. */\n.button,"))
        #expect(button.line == 5)
    }

    @Test func cssIsHighlighted() throws {
        #expect(try category(of: "@media") == .keyword)
        #expect(try category(of: "/* Buttons. */") == .comment)
        #expect(try category(of: "color") == .property)
        #expect(try category(of: "nav") == .tag)
    }
}
