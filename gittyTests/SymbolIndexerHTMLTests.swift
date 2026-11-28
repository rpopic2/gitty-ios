import Foundation
import Testing
@testable import gitty

struct SymbolIndexerHTMLTests {
    let source = #"""
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <title>Demo</title>
      <style>
        body { margin: 0; }
      </style>
    </head>
    <body>
      <!-- The header. -->
      <header id="top">
        <nav id=menu><a href="#about">About</a></nav>
      </header>
      <main>
        <section id="about" class="page">
          <h1>About</h1>
        </section>
      </main>
      <script src="app.js"></script>
      <script>
        console.log("hi");
      </script>
    </body>
    </html>
    """#

    private func symbols(_ source: String) -> [CodeSymbol] {
        guard case .symbols(let symbols) = SymbolIndexer.index(source, fileExtension: "html") else {
            Issue.record("expected symbols")
            return []
        }
        return symbols
    }

    private func category(of piece: String) throws -> SyntaxCategory? {
        let runs = try #require(SyntaxHighlighter.runs(in: source, fileExtension: "html"))
        let text = source as NSString
        return runs.first { text.substring(with: $0.range) == piece }?.category
    }

    @Test func elementsWithAnIdScriptsAndStyles() {
        #expect(symbols(source).map { "\($0.kind.rawValue) \($0.name)" } == [
            "element style",
            "element header#top",
            "element nav#menu",
            "element section#about",
            "element script",
            "element script",
        ])
    }

    @Test func anElementKeepsTheCommentAboveIt() throws {
        let header = try #require(symbols(source).first { $0.name == "header#top" })
        #expect((source as NSString).substring(with: header.range).hasPrefix("<!-- The header. -->\n  <header id=\"top\">"))
        #expect(header.line == 12)
    }

    @Test func htmlIsHighlighted() throws {
        #expect(try category(of: "section") == .tag)
        #expect(try category(of: "class") == .attribute)
        #expect(try category(of: "<!-- The header. -->") == .comment)
    }
}
