import Foundation
import Testing
@testable import gitty

struct SymbolIndexerZigTests {
    let source = """
    const std = @import("std");

    /// A point.
    pub const Point = struct {
        x: i32,
        y: i32 = 0,

        const Self = @This();

        /// Makes one.
        pub fn init(x: i32) Point {
            const local = 1;
            return .{ .x = x + local };
        }
    };

    const Color = enum(u8) { red, green, blue = 5, pub fn warm(c: Color) bool { return c == .red; } };
    const Value = union(enum) { int: i64, float: f64 };
    const Err = error{ OutOfMemory, Bad };
    var counter: u32 = 0;
    pub extern "c" fn puts(s: [*:0]const u8) c_int;
    export fn add(a: i32, b: i32) i32 { return a + b; }
    fn List(comptime T: type) type {
        return struct { items: []T };
    }
    test "adds" {
        try std.testing.expect(add(1, 2) == 3);
    }
    usingnamespace @import("other.zig");
    comptime { _ = 1; }
    pub const Opaque = opaque {};
    const Allocator = std.mem.Allocator;
    test Point {}
    """

    private func symbols(_ source: String) -> [CodeSymbol] {
        guard case .symbols(let symbols) = SymbolIndexer.index(source, fileExtension: "zig") else {
            Issue.record("expected symbols")
            return []
        }
        return symbols
    }

    @Test func declarationsThenTheirMembersInFileOrder() {
        // `const std = @import("std");` isn't one: imports are hidden.
        #expect(symbols(source).map { "\($0.kind.rawValue) \($0.name)" } == [
            "type Point",
            "field Point.x",
            "field Point.y",
            "property Point.Self",
            "method Point.init",
            "type Color",
            "enumMember Color.red",
            "enumMember Color.green",
            "enumMember Color.blue",
            "method Color.warm",
            "type Value",
            "field Value.int",
            "field Value.float",
            "type Err",
            "enumMember Err.OutOfMemory",
            "enumMember Err.Bad",
            "global counter",
            "function puts",
            "function add",
            "function List",
            "function test \"adds\"",
            "type Opaque",
            "global Allocator",
            "function test Point",
        ])
    }

    @Test func nothingFromInsideFunctionBodies() {
        let names = symbols(source).map(\.name)
        #expect(!names.contains { $0.hasSuffix("local") || $0.hasSuffix("items") })
    }

    @Test func aDeclarationKeepsTheDocCommentAboveIt() throws {
        let point = try #require(symbols(source).first)
        #expect((source as NSString).substring(with: point.range).hasPrefix("/// A point.\npub const Point = struct {"))
        #expect(point.line == 4)
    }

    @Test func zigFilesAreHighlighted() throws {
        let runs = try #require(SyntaxHighlighter.runs(in: source, fileExtension: "zig"))
        let text = source as NSString
        func category(of piece: String) -> SyntaxCategory? {
            runs.first { text.substring(with: $0.range) == piece }?.category
        }
        #expect(category(of: "fn") == .keyword)
        #expect(category(of: "/// A point.") == .comment)
        #expect(category(of: "Point") == .type)
    }
}
