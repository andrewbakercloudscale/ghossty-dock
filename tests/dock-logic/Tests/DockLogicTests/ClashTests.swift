@testable import DockLogic
import XCTest

final class ClashTests: XCTestCase {
    func testEditedFilesFromTranscript() {
        let lines = """
            {"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/r/a.swift"}}]}}
            {"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/r/b.swift"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","content":"Edit"}]}}
            {"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/r/./c.md"}}]}}
            """
        XCTAssertEqual(DockClash.editedFiles(in: Data(lines.utf8)), ["/r/a.swift", "/r/c.md"])
    }

    func testDirtyPathsSkipsRenameSource() {
        let data = Data(" M a.swift\0R  new.swift\0old.swift\0?? dir/x.txt\0".utf8)
        XCTAssertEqual(DockClash.dirtyPaths(data), ["a.swift", "new.swift", "dir/x.txt"])
    }

    func testClashOnlyOnSharedUncommittedFile() {
        let groups = [(keys: ["s1", "s2", "s3"], root: "/r", dirty: ["a.swift", "b.swift"])]
        let edited: [String: Set<String>] = [
            "s1": ["/r/a.swift", "/r/c.swift"],
            "s2": ["/r/a.swift", "/r/b.swift"],
            "s3": ["/r/b.swift2"],
        ]
        let c = DockClash.clashes(groups: groups, edited: edited)
        XCTAssertEqual(c["s1"], ["a.swift"])
        XCTAssertEqual(c["s2"], ["a.swift"])
        XCTAssertNil(c["s3"])
    }

    func testNoClashWhenSharedFileCommitted() {
        let c = DockClash.clashes(groups: [(keys: ["s1", "s2"], root: "/r", dirty: [])],
                                  edited: ["s1": ["/r/a"], "s2": ["/r/a"]])
        XCTAssertTrue(c.isEmpty)
    }

    func testIncrementalRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clash-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let line = { (p: String) in
            "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Edit\",\"input\":{\"file_path\":\"\(p)\"}}]}}\n"
        }
        try Data(line("/r/a").utf8).write(to: url)
        let e = DockEditedFiles()
        XCTAssertEqual(e.files(url), ["/r/a"])
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        // Half a line: not read until it ends.
        let second = line("/r/b")
        try h.write(contentsOf: Data(second.prefix(20).utf8))
        XCTAssertEqual(e.files(url), ["/r/a"])
        try h.write(contentsOf: Data(second.dropFirst(20).utf8))
        try h.close()
        XCTAssertEqual(e.files(url), ["/r/a", "/r/b"])
    }
}
