// The recorder the golden tests use: where it finds a value in a file's text, and how it writes a new one.

import Foundation
import Testing
@testable import GoldenRecorder
@testable import LumoraCore

@Suite("Golden recorder")
struct GoldenRecorderTests {
    /// Numbers as JavaScript prints them, since that is how the goldens' numbers were first written.
    @Test(arguments: [
        (0, "0"), (-0.0, "0"), (120, "120"), (-3, "-3"), (0.012, "0.012"), (0.1 + 0.2, "0.30000000000000004"),
        (1e-6, "0.000001"), (1e-7, "1e-7"), (1.5e-7, "1.5e-7"), (5e-324, "5e-324"), (123456.789, "123456.789"),
        (1e20, "100000000000000000000"), (1e21, "1e+21"), (1.2345e22, "1.2345e+22"), (-82.40002653212323, "-82.40002653212323"),
        (9007199254740993, "9007199254740992"), (Double.nan, "null"), (Double.infinity, "null"),
    ])
    func numbers(_ c: (Double, String)) {
        #expect(JavaScriptJSON.number(c.0) == c.1)
    }

    @Test func strings() {
        #expect(JavaScriptJSON.string("a \"b\" \\ /\n\t\u{08}\u{0C}\u{01} é 🎹") == #""a \"b\" \\ /\n\t\b\f\u0001 é 🎹""#)
    }

    private static let text = """
    {
    "cases": [
    {"name":"a \\"quoted\\" ]} name","in":[1,2],"out":{"x":1e-7,"y":[true,null]}},
    {"name":"b","in":[],"out":null}
    ],
    "last": 12
    }

    """

    /// A file with the given text, in a Golden folder of its own.
    private func file(_ text: String, layout: GoldenFile.Layout = .compact) throws -> GoldenFile {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Golden"), withIntermediateDirectories: true)
        let file = GoldenFile("g.json", layout: layout, beside: folder.appendingPathComponent("Tests.swift").path)
        try Data(text.utf8).write(to: file.url)
        return file
    }

    @Test func findsEachValueInTheText() throws {
        var spans = Spans(bytes: Array(Self.text.utf8))
        let url = URL(fileURLWithPath: "g.json")
        func at(_ path: GoldenStep...) throws -> String {
            String(decoding: spans.bytes[try spans.range(of: path, in: url)], as: UTF8.self)
        }
        #expect(try at("cases", 0, "name") == #""a \"quoted\" ]} name""#)
        #expect(try at("cases", 0, "in") == "[1,2]")
        #expect(try at("cases", 0, "in", 1) == "2")
        #expect(try at("cases", 0, "out", "x") == "1e-7")
        #expect(try at("cases", 0, "out", "y", 1) == "null")
        #expect(try at("cases", 1, "in") == "[]")
        #expect(try at("cases", 1, "out") == "null")
        #expect(try at("last") == "12")
        #expect(try at() == Self.text.trimmingCharacters(in: .newlines))
        #expect(throws: GoldenPathError.self) { try at("cases", 2) }
        #expect(throws: GoldenPathError.self) { try at("cases", "name") }
        #expect(throws: GoldenPathError.self) { try at("nope") }
    }

    /// Saving changes the recorded values and nothing else. (`record` is what `expect` does on a mismatch in a
    /// record run.)
    @Test func savingRewritesOnlyWhatWasRecorded() throws {
        let file = try file(Self.text)
        try file.save()
        #expect(try String(contentsOf: file.url, encoding: .utf8) == Self.text)

        file.record(.number(0.5), at: ["cases", 0, "in", 1])
        file.record(.object([JSONMember("z", .array([.number(3), .string("é")]))]), at: ["cases", 0, "out"])
        // Inside a value that's recorded whole: the whole value wins.
        file.record(.number(9), at: ["cases", 0, "out", "x"])
        file.record(.number(13), at: ["last"])
        file.record(.number(13), at: ["last"])
        try file.save()
        let expected = Self.text
            .replacingOccurrences(of: "[1,2]", with: "[1,0.5]")
            .replacingOccurrences(of: #"{"x":1e-7,"y":[true,null]}"#, with: #"{"z":[3,"é"]}"#)
            .replacingOccurrences(of: "12", with: "13")
        #expect(try String(contentsOf: file.url, encoding: .utf8) == expected)
    }

    @Test func anIndentedFileKeepsItsLayout() throws {
        let text = """
        [
          {
            "sent": {
              "model": "a",
              "schema": {}
            }
          }
        ]

        """
        let file = try file(text, layout: .indented)
        file.record(.object([JSONMember("type", .string("object")), JSONMember("enum", .array([.string("x"), .number(1)])), JSONMember("none", .array([]))]), at: [0, "sent", "schema"])
        file.record(.string("b"), at: [0, "sent", "model"])
        try file.save()
        #expect(try String(contentsOf: file.url, encoding: .utf8) == """
        [
          {
            "sent": {
              "model": "b",
              "schema": {
                "type": "object",
                "enum": [
                  "x",
                  1
                ],
                "none": []
              }
            }
          }
        ]

        """)
    }

    @Test func aRecordedValueKeepsTheOldKeyOrder() {
        let old = JSONValue.object([JSONMember("b", .number(1)), JSONMember("a", .array([.object([JSONMember("y", .null), JSONMember("x", .null)])]))])
        let new = JSONValue.object([
            JSONMember("a", .array([.object([JSONMember("x", .number(1)), JSONMember("w", .number(2)), JSONMember("y", .number(3))]), .object([JSONMember("x", .null)])])),
            JSONMember("c", .number(4)),
            JSONMember("b", .number(5)),
        ])
        #expect(new.ordered(like: old).text == #"{"b":5,"a":[{"y":3,"x":1,"w":2},{"x":null}],"c":4}"#)
    }
}
