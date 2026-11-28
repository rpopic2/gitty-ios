import Foundation
import Testing
@testable import gitty

struct SymbolIndexerTypeScriptTests {
    let source = #"""
    import { readFile } from "node:fs";
    import path = require("path");

    /** The largest. */
    export const MAX: number = 10;
    let a = 1, b = 2;

    export interface Shape {
      readonly sides: number;
      area(): number;
      name?: string;
    }

    export type Pair<T> = [T, T];

    export enum Color {
      Red,
      Green = "green",
    }

    /**
     * A circle.
     */
    @sealed
    export abstract class Circle<T> implements Shape {
      readonly sides = 0;
      private static count: number = 0;
      #secret = 1;

      constructor(private radius: number) {
        super();
      }

      // The area.
      get area(): number { return 0; }

      abstract draw(): void;
      move(x: number): void;
      move(x: number, y?: number): void {
        function helper() {}
        const local = 1;
      }
    }

    export function add(x: number, y: number): number;
    export function add(x: any, y: any) { return x + y; }

    export const sub = (x: number, y: number): number => x - y;

    declare function external(): void;
    declare const VERSION: string;

    namespace Geometry {
      export function area() {}
    }

    declare module "lib" {
      export const value: number;
    }

    for (let i = 0; i < 3; i++) {}
    """#

    private func symbols(_ source: String) -> [CodeSymbol] {
        guard case .symbols(let symbols) = SymbolIndexer.index(source, fileExtension: "ts") else {
            Issue.record("expected symbols")
            return []
        }
        return symbols
    }

    private func category(of piece: String) throws -> SyntaxCategory? {
        let runs = try #require(SyntaxHighlighter.runs(in: source, fileExtension: "ts"))
        let text = source as NSString
        return runs.first { text.substring(with: $0.range) == piece }?.category
    }

    @Test func typesFunctionsAndTheirMembers() {
        #expect(symbols(source).map { "\($0.kind.rawValue) \($0.name)" } == [
            "global MAX",
            "global a, b",
            "type Shape",
            "property Shape.sides",
            "method Shape.area",
            "property Shape.name",
            "type Pair",
            "type Color",
            "enumMember Color.Red",
            "enumMember Color.Green",
            "type Circle",
            "property Circle.sides",
            "property Circle.count",
            "property Circle.#secret",
            "method Circle.constructor",
            "method Circle.get area",
            "method Circle.draw",
            "method Circle.move",
            "method Circle.move",
            "function add",
            "function add",
            "function sub",
            "function external",
            "global VERSION",
            "module Geometry",
            "function Geometry.area",
            "module \"lib\"",
            "global \"lib\".value",
        ])
    }

    @Test func nothingFromInsideFunctionsOrLoops() {
        let names = symbols(source).map(\.name)
        #expect(!names.contains { $0.hasSuffix("helper") || $0.hasSuffix("local") })
        #expect(!names.contains("i"))
    }

    @Test func aCardStartsAtItsCommentAndDecorators() throws {
        let circle = try #require(symbols(source).first { $0.name == "Circle" })
        #expect((source as NSString).substring(with: circle.range)
            .hasPrefix("/**\n * A circle.\n */\n@sealed\nexport abstract class Circle<T>"))
        #expect(circle.line == 24)
    }

    @Test func typeScriptIsHighlighted() throws {
        #expect(try category(of: "interface") == .keyword)
        #expect(try category(of: "// The area.") == .comment)
        #expect(try category(of: "number") == .type)
    }

    @Test func tsxHasTheSameSymbolsAndJSXIsHighlighted() throws {
        let tsx = source + "\nconst App = () => <div className=\"app\">{MAX}</div>;"
        guard case .symbols(let symbols) = SymbolIndexer.index(tsx, fileExtension: "tsx") else {
            Issue.record("expected symbols")
            return
        }
        #expect(symbols.map(\.name) == self.symbols(source).map(\.name) + ["App"])
        let runs = try #require(SyntaxHighlighter.runs(in: tsx, fileExtension: "tsx"))
        #expect(runs.first { (tsx as NSString).substring(with: $0.range) == "div" }?.category == .tag)
    }
}
