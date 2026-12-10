import XCTest
@testable import DockLogic

final class EachLineTests: XCTestCase {
    private func file(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("eachline-\(UUID().uuidString).jsonl")
        try Data(text.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func read(_ url: URL, from offset: UInt64 = 0, chunk: Int) -> ([String], Int, UInt64)? {
        var lines: [String] = []
        guard let (used, size) = DockUsage.eachLine(url, from: offset, chunk: chunk, { lines.append(String(decoding: $0, as: UTF8.self)) })
        else { return nil }
        return (lines, used, size)
    }

    func testLinesAcrossChunksMatchOneRead() throws {
        let text = (1...200).map { "{\"n\":\($0),\"pad\":\"\(String(repeating: "x", count: $0 % 37))\"}" }.joined(separator: "\n") + "\n"
        let url = try file(text)
        let whole = try XCTUnwrap(read(url, chunk: 1 << 20))
        for chunk in [1, 3, 7, 64, 1000] {
            let r = try XCTUnwrap(read(url, chunk: chunk))
            XCTAssertEqual(r.0, whole.0, "chunk \(chunk)")
            XCTAssertEqual(r.1, text.utf8.count)
        }
        XCTAssertEqual(whole.0.count, 200)
    }

    func testHalfWrittenLastLineWaits() throws {
        let url = try file("{\"a\":1}\n\n{\"b\":2}\n{\"c\":")
        let r = try XCTUnwrap(read(url, chunk: 4))
        XCTAssertEqual(r.0, ["{\"a\":1}", "{\"b\":2}"])
        XCTAssertEqual(r.1, 17)
        XCTAssertEqual(r.2, 22)
        // Carrying on from there reads nothing new until the line ends.
        let again = try XCTUnwrap(read(url, from: UInt64(r.1), chunk: 4))
        XCTAssertEqual(again.0, [])
        XCTAssertEqual(again.1, 0)
    }

    func testFromOffsetAndPastEnd() throws {
        let url = try file("one\ntwo\nthree\n")
        XCTAssertEqual(try XCTUnwrap(read(url, from: 4, chunk: 2)).0, ["two", "three"])
        let past = try XCTUnwrap(read(url, from: 99, chunk: 2))
        XCTAssertEqual(past.0, [])
        XCTAssertEqual(past.1, 0)
        XCTAssertNil(read(URL(fileURLWithPath: "/nonexistent/x.jsonl"), chunk: 2))
    }
}
