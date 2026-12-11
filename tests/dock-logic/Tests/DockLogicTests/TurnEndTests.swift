import XCTest
@testable import DockLogic

final class TurnEndTests: XCTestCase {
    private func tail(_ lines: [[String: Any]]) -> Data {
        Data(lines.map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
            .joined(separator: "\n").utf8)
    }
    private let since = 1_796_900_000   // 2026-12-10T11:33:20Z
    private let after = "2026-12-10T13:37:04.089Z"
    private let before = "2026-12-10T10:00:00.000Z"

    func testAnAPIErrorEndsTheTurn() {
        let t = tail([
            ["type": "user", "timestamp": after, "message": ["content": "go"]],
            ["type": "assistant", "timestamp": after, "isApiErrorMessage": true, "error": "server_error",
             "message": ["model": "<synthetic>", "content": [["type": "text", "text": "API Error: 502"]]]],
            ["type": "api-request", "timestamp": after],
        ])
        XCTAssertTrue(DockTurnEnd.ended(t, since: since))
    }

    func testAnOldAPIErrorDoesNot() {
        let t = tail([["type": "assistant", "timestamp": before, "isApiErrorMessage": true, "message": ["content": []]]])
        XCTAssertFalse(DockTurnEnd.ended(t, since: since))
    }

    func testAnOrdinaryReplyIsStillBusy() {
        let t = tail([["type": "assistant", "timestamp": after, "message": ["content": [["type": "text", "text": "hi"]]]]])
        XCTAssertFalse(DockTurnEnd.ended(t, since: since))
    }

    func testInterruptAndTurnEnd() {
        XCTAssertTrue(DockTurnEnd.ended(tail([["type": "user", "timestamp": after,
            "message": ["content": [["type": "text", "text": "[Request interrupted by user]"]]]]]), since: since))
        XCTAssertTrue(DockTurnEnd.ended(tail([["type": "system", "subtype": "turn_duration", "timestamp": after]]), since: since))
        XCTAssertFalse(DockTurnEnd.ended(tail([["type": "assistant", "timestamp": after, "isSidechain": true,
            "isApiErrorMessage": true, "message": ["content": []]]]), since: since))
    }
}
