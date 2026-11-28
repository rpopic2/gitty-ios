import Foundation
import Testing
@testable import gitty

struct SymbolIndexerRustTests {
    let source = """
    //! Crate docs.
    use std::fmt;

    /// The largest.
    pub const MAX: u32 = 10;
    static mut COUNTER: u32 = 0;

    /// A point.
    #[derive(Debug, Clone)]
    pub struct Point<T> {
        /// X.
        pub x: T,
        #[serde(default)]
        y: T,
    }

    pub struct Unit;
    struct Pair(i32, i32);

    pub enum Shape {
        Circle { radius: f64 },
        Square(f64),
        Empty,
    }

    union Bits { i: u32, f: f32 }

    pub type Result<T> = std::result::Result<T, Error>;

    pub trait Draw {
        type Output;
        const SIDES: u32;
        fn draw(&self) -> Self::Output;
        fn name(&self) -> &str { "shape" }
    }

    impl<T> Point<T> {
        pub const ORIGIN: i32 = 0;
        pub fn new(x: T, y: T) -> Self {
            fn helper() {}
            let local = 1;
            Point { x, y }
        }
    }

    impl fmt::Display for Point<i32> {
        fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result { Ok(()) }
    }

    impl Draw for Shape {
        type Output = ();
        const SIDES: u32 = 0;
        fn draw(&self) {}
    }

    macro_rules! square {
        ($x:expr) => { $x * $x };
    }

    extern "C" {
        fn abs(input: i32) -> i32;
    }

    pub fn free(a: i32) -> i32 {
        let closure = |x: i32| x;
        a
    }

    mod inner;

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn it_works() {}
    }
    """

    private func symbols(_ source: String) -> [CodeSymbol] {
        guard case .symbols(let symbols) = SymbolIndexer.index(source, fileExtension: "rs") else {
            Issue.record("expected symbols")
            return []
        }
        return symbols
    }

    @Test func itemsThenTheirMembersInFileOrder() {
        #expect(symbols(source).map { "\($0.kind.rawValue) \($0.name)" } == [
            "global MAX",
            "global COUNTER",
            "type Point",
            "field Point.x",
            "field Point.y",
            "type Unit",
            "type Pair",
            "type Shape",
            "enumMember Shape.Circle",
            "enumMember Shape.Square",
            "enumMember Shape.Empty",
            "type Bits",
            "field Bits.i",
            "field Bits.f",
            "type Result",
            "type Draw",
            "type Draw.Output",
            "property Draw.SIDES",
            "method Draw.draw",
            "method Draw.name",
            "type impl Point",
            "property Point.ORIGIN",
            "method Point.new",
            "type impl fmt::Display for Point",
            "method Point.fmt",
            "type impl Draw for Shape",
            "type Shape.Output",
            "property Shape.SIDES",
            "method Shape.draw",
            "macro square",
            "function abs",
            "function free",
            "module tests",
            "function tests.it_works",
        ])
    }

    @Test func nothingFromInsideFunctionBodies() {
        let names = symbols(source).map(\.name)
        #expect(!names.contains { $0.hasSuffix("helper") || $0.hasSuffix("local") || $0.hasSuffix("closure") })
    }

    @Test func docCommentsAndAttributesArePartOfTheRange() throws {
        let symbols = symbols(source)
        let point = try #require(symbols.first { $0.name == "Point" })
        #expect((source as NSString).substring(with: point.range)
            .hasPrefix("/// A point.\n#[derive(Debug, Clone)]\npub struct Point<T> {"))
        #expect(point.line == 10)
        let test = try #require(symbols.first { $0.name == "tests.it_works" })
        #expect((source as NSString).substring(with: test.range).hasPrefix("#[test]\n"))
    }

    @Test func aCommentAfterABlankLineIsntTheItems() throws {
        let source = """
        // header

        fn a() {}
        fn b() {} // trailing
        fn c() {}
        """
        let symbols = symbols(source)
        #expect(symbols.map(\.name) == ["a", "b", "c"])
        #expect((source as NSString).substring(with: symbols[0].range) == "fn a() {}")
        #expect((source as NSString).substring(with: symbols[2].range) == "fn c() {}")
    }

    @Test func rustFilesAreHighlighted() throws {
        let runs = try #require(SyntaxHighlighter.runs(in: source, fileExtension: "rs"))
        let text = source as NSString
        func category(of piece: String) -> SyntaxCategory? {
            runs.first { text.substring(with: $0.range) == piece }?.category
        }
        #expect(category(of: "struct") == .keyword)
        #expect(category(of: "/// A point.") == .comment)
        #expect(category(of: "MAX") == .constant)
        #expect(category(of: "\"shape\"") == .string)
    }
}
