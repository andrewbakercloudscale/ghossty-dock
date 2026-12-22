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
}
