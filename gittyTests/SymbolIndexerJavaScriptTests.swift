import Foundation
import Testing
@testable import gitty

struct SymbolIndexerJavaScriptTests {
    let source = #"""
    // @ts-check
    import { readFile } from "node:fs";
    const path = require("path");

    /** The largest. */
    export const MAX = 10;
    let a = 1, b = 2;
    var legacy = true;

    /**
     * A shape.
     */
    export class Shape extends Base {
      sides = 0;
      static count = 0;
      #secret = 1;

      constructor(sides) {
        super();
        this.sides = sides;
      }

      // The area.
      get area() { return 0; }

      draw(ctx) {
        function helper() {}
        const local = 1;
      }

      static *ids() {}
    }

    export default function main() {
      const inner = () => {};
    }

    export const add = (x, y) => x + y;
    const sub = function (x, y) { return x - y; };
    async function* stream() {}

    for (let i = 0; i < 3; i++) {}

    const App = () => <div className="app">{MAX}</div>;
    """#

    private func symbols(_ source: String) -> [CodeSymbol] {
        guard case .symbols(let symbols) = SymbolIndexer.index(source, fileExtension: "js") else {
            Issue.record("expected symbols")
            return []
        }
        return symbols
    }

    private func category(of piece: String) throws -> SyntaxCategory? {
        let runs = try #require(SyntaxHighlighter.runs(in: source, fileExtension: "js"))
        let text = source as NSString
        return runs.first { text.substring(with: $0.range) == piece }?.category
    }

    @Test func classesFunctionsAndTopLevelVariables() {
        #expect(symbols(source).map { "\($0.kind.rawValue) \($0.name)" } == [
            "global MAX",
            "global a, b",
            "global legacy",
            "type Shape",
            "property Shape.sides",
            "property Shape.count",
            "property Shape.#secret",
            "method Shape.constructor",
            "method Shape.get area",
            "method Shape.draw",
            "method Shape.ids",
            "function main",
            "function add",
            "function sub",
            "function stream",
            "function App",
        ])
    }

    @Test func nothingFromInsideFunctionsOrLoopsAndNoRequires() {
        let names = symbols(source).map(\.name)
        #expect(!names.contains { $0.hasSuffix("helper") || $0.hasSuffix("local") || $0.hasSuffix("inner") })
        #expect(!names.contains("i"))
        #expect(!names.contains("path"))  // `require("path")` is an import
    }

    @Test func anExportsCardStartsAtItsComment() throws {
        let symbols = symbols(source)
        let shape = try #require(symbols.first { $0.name == "Shape" })
        #expect((source as NSString).substring(with: shape.range).hasPrefix("/**\n * A shape.\n */\nexport class Shape"))
        #expect(shape.line == 13)
        let max = try #require(symbols.first { $0.name == "MAX" })
        #expect((source as NSString).substring(with: max.range) == "/** The largest. */\nexport const MAX = 10;")
    }

    @Test func javaScriptAndJSXAreHighlighted() throws {
        #expect(try category(of: "class") == .keyword)
        #expect(try category(of: "// The area.") == .comment)
        #expect(try category(of: "MAX") == .constant)
        #expect(try category(of: "div") == .tag)
    }
}
