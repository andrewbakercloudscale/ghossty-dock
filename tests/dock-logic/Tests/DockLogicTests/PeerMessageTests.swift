import XCTest
@testable import DockLogic

final class PeerMessageTests: XCTestCase {
    private func json(_ s: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any]
    }

    func testIncomingLearnsTheNameAndOutgoingUsesIt() {
        var names: [String: String] = [:]
        let inbound = json("""
        {"type":"user","timestamp":"2026-12-22T10:00:00.000Z","uuid":"u1","message":{"role":"user","content":"x"},
         "origin":{"kind":"peer","from":"uds:/tmp/cc-socks/56252.sock","name":"claude-burst","msg_id":"m1","body":"Bug report"}}
        """)
        let a = DockPeerMessage.parse(inbound, names: &names)
        XCTAssertEqual(a.count, 1)
        XCTAssertTrue(a[0].incoming)
        XCTAssertEqual(a[0].peer, "claude-burst")
        XCTAssertEqual(a[0].body, "Bug report")
        XCTAssertEqual(a[0].id, "m1")

        let outbound = json("""
        {"type":"assistant","timestamp":"2026-12-22T10:01:00.000Z","message":{"content":[
          {"type":"text","text":"hi"},
          {"type":"tool_use","id":"t1","name":"SendMessage","input":{"to":"uds:/tmp/cc-socks/56252.sock","message":"Fixed"}},
          {"type":"tool_use","id":"t2","name":"SendMessage","input":{"to":"uds:/tmp/cc-socks/99.sock","message":"Hello"}}]}}
        """)
        let b = DockPeerMessage.parse(outbound, names: &names)
        XCTAssertEqual(b.map(\.peer), ["claude-burst", "session 99"])
        XCTAssertEqual(b.map(\.incoming), [false, false])
    }

    func testOrdinaryLinesHaveNone() {
        var names: [String: String] = [:]
        XCTAssertTrue(DockPeerMessage.parse(json(#"{"type":"user","message":{"content":"hi"}}"#), names: &names).isEmpty)
        XCTAssertTrue(DockPeerMessage.parse(json(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"x","name":"Bash","input":{}}]}}"#), names: &names).isEmpty)
    }

    func testCentsKeptForTurns() {
        XCTAssertEqual(DockCost.formatCents(0.42), "$0.42")
        XCTAssertEqual(DockCost.formatCents(128.4), "$128")
    }

    func testCostMeterMarksTheLastMessageForTenMinutes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("peer-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = [
            #"{"type":"user","timestamp":"2026-12-22T10:00:00.000Z","uuid":"u1","message":{"content":"x"},"origin":{"kind":"peer","from":"uds:/tmp/cc-socks/56252.sock","name":"claude-burst","msg_id":"m1","body":"Bug report\nmore"}}"#,
            #"{"type":"user","timestamp":"2026-12-22T10:00:05.000Z","message":{"content":"plain"}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        let meter = DockCost()
        _ = meter.dollars(transcript: url)
        let at = DockUsage.date(iso: "2026-12-22T10:00:00.000Z")!
        let m = meter.peer(transcript: url, now: at.addingTimeInterval(60))
        XCTAssertEqual(m?.peer, "claude-burst")
        XCTAssertEqual(m?.incoming, true)
        XCTAssertNil(meter.peer(transcript: url, now: at.addingTimeInterval(601)))
    }

    func testAgentsAndSocketsGetNames() {
        var names: [String: String] = [:]
        _ = DockPeerMessage.parse(["type": "user", "toolUseResult": ["agentId": "a0c5c11cad2f25f25",
                                   "description": "iOS slice: overview"]], names: &names)
        let send: [String: Any] = ["type": "assistant", "message": ["content": [
            ["type": "tool_use", "id": "t1", "name": "SendMessage", "input": ["to": "a0c5c11cad2f25f25", "message": "hi"]],
            ["type": "tool_use", "id": "t2", "name": "SendMessage", "input": ["to": "uds:/tmp/cc-socks/74426.sock", "message": "yo"]],
        ]]]
        let ms = DockPeerMessage.parse(send, names: &names)
        XCTAssertEqual(ms.map(\.peer), ["agent: iOS slice: overview", "session 74426"])
        XCTAssertEqual(ms.map(\.pid), [nil, 74426])
    }
}
