import Foundation
import Testing
@testable import gitty

struct SymbolIndexerPythonTests {
    let source = #"""
    """Module docs."""
    import os
    from typing import Protocol

    # The largest.
    MAX = 10
    a, b = 1, 2
    counter: int = 0
    type Vector = list[float]


    # A shape.
    class Shape(Protocol):
        """A shape."""
        sides: int
        name = "shape"

        def area(self) -> float:
            def helper():
                pass
            local = 1
            return 0.0

        # Draws it.
        @property
        def size(self):
            return 1

        class Inner:
            value = 0


    @dataclass
    class Point:
        x: int
        y: int = 0

        @staticmethod
        def origin():
            return Point(0, 0)


    def free(a, b):
        """Adds."""
        inner = lambda x: x
        return a + b


    @cache
    async def fetch(url):
        pass


    if __name__ == "__main__":
        def main():
            pass
        main()

    try:
        import fast
    except ImportError:
        def fallback():
            pass
    """#

    private func symbols(_ source: String) -> [CodeSymbol] {
        guard case .symbols(let symbols) = SymbolIndexer.index(source, fileExtension: "py") else {
            Issue.record("expected symbols")
            return []
        }
        return symbols
    }

    @Test func classesFunctionsAndMembersInFileOrder() {
        #expect(symbols(source).map { "\($0.kind.rawValue) \($0.name)" } == [
            "global MAX",
            "global a, b",
            "global counter",
            "type Vector",
            "type Shape",
            "property Shape.sides",
            "property Shape.name",
            "method Shape.area",
            "method Shape.size",
            "type Shape.Inner",
            "property Shape.Inner.value",
            "type Point",
            "property Point.x",
            "property Point.y",
            "method Point.origin",
            "function free",
            "function fetch",
            "function main",
            "function fallback",
        ])
    }

    @Test func nothingFromInsideFunctions() {
        let names = symbols(source).map(\.name)
        #expect(!names.contains { $0.hasSuffix("helper") || $0.hasSuffix("local") || $0.hasSuffix("inner") })
    }

    @Test func decoratorsAndTheCommentAboveArePartOfTheRange() throws {
        let symbols = symbols(source)
        let point = try #require(symbols.first { $0.name == "Point" })
        #expect((source as NSString).substring(with: point.range).hasPrefix("@dataclass\nclass Point:"))
        #expect(point.line == 33)
        let size = try #require(symbols.first { $0.name == "Shape.size" })
        #expect((source as NSString).substring(with: size.range).hasPrefix("# Draws it.\n    @property\n    def size"))
        let shape = try #require(symbols.first { $0.name == "Shape" })
        #expect((source as NSString).substring(with: shape.range).hasPrefix("# A shape.\nclass Shape"))
    }

    @Test func pythonFilesAreHighlighted() throws {
        let runs = try #require(SyntaxHighlighter.runs(in: source, fileExtension: "py"))
        let text = source as NSString
        func category(of piece: String) -> SyntaxCategory? {
            runs.first { text.substring(with: $0.range) == piece }?.category
        }
        #expect(category(of: "class") == .keyword)
        #expect(category(of: "# A shape.") == .comment)
        #expect(category(of: "\"\"\"Module docs.\"\"\"") == .string)
    }
}
