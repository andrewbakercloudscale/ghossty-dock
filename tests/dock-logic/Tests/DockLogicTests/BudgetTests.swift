@testable import DockLogic
import XCTest

final class BudgetTests: XCTestCase {
    private let limits = DockBudget.Limits(sessionWarn: 25, sessionStop: 50, dayWarn: 100)
    private let noon = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!

    func testFirstSightIsSilent() {
        let b = DockBudget()
        // Already over everything at launch: nothing said, nothing stopped.
        XCTAssertEqual(b.check(costs: ["a": 120], running: ["a"], today: 300, limits: limits, now: noon), [])
        // Then the next multiples are.
        XCTAssertEqual(b.check(costs: ["a": 126], running: ["a"], today: 300, limits: limits, now: noon),
                       [.warn(sid: "a", dollars: 126, limit: 125)])
    }

    func testWarnsAtEachMultipleOnce() {
        let b = DockBudget()
        _ = b.check(costs: ["a": 10], running: [], today: 10, limits: limits, now: noon)
        XCTAssertEqual(b.check(costs: ["a": 26], running: [], today: 26, limits: limits, now: noon),
                       [.warn(sid: "a", dollars: 26, limit: 25)])
        XCTAssertEqual(b.check(costs: ["a": 30], running: [], today: 30, limits: limits, now: noon), [])
        // Jumping two steps at once is one warning, at the higher mark.
        XCTAssertEqual(b.check(costs: ["a": 77], running: [], today: 77, limits: limits, now: noon),
                       [.warn(sid: "a", dollars: 77, limit: 75)])
    }

    func testStopsOnlyRunning() {
        let b = DockBudget()
        _ = b.check(costs: ["a": 40, "b": 40], running: [], today: 80, limits: limits, now: noon)
        let acts = b.check(costs: ["a": 51, "b": 51], running: ["a"], today: 80, limits: limits, now: noon)
        XCTAssertTrue(acts.contains(.stop(sid: "a", dollars: 51, limit: 50)))
        XCTAssertFalse(acts.contains(.stop(sid: "b", dollars: 51, limit: 50)))
        // b passed it with its last reply, already idle: no stop when it
        // starts again under the next multiple.
        XCTAssertFalse(b.check(costs: ["a": 52, "b": 60], running: ["a", "b"], today: 80, limits: limits, now: noon)
            .contains { if case .stop = $0 { return true } else { return false } })
        // Carrying on after a stop: the next stop is at 100.
        XCTAssertEqual(b.check(costs: ["a": 101, "b": 60], running: ["a"], today: 80, limits: limits, now: noon)
            .filter { if case .stop = $0 { return true } else { return false } },
                       [.stop(sid: "a", dollars: 101, limit: 100)])
    }

    func testOffIsOff() {
        let b = DockBudget()
        let off = DockBudget.Limits()
        _ = b.check(costs: ["a": 1], running: ["a"], today: 1, limits: off, now: noon)
        XCTAssertEqual(b.check(costs: ["a": 5000], running: ["a"], today: 9000, limits: off, now: noon), [])
    }

    func testDayAndMidnight() {
        let b = DockBudget()
        _ = b.check(costs: [:], running: [], today: 90, limits: limits, now: noon)
        XCTAssertEqual(b.check(costs: [:], running: [], today: 105, limits: limits, now: noon),
                       [.day(dollars: 105, limit: 100)])
        // The next day starts from nothing, and tells its first $100.
        let tomorrow = noon.addingTimeInterval(86400)
        XCTAssertEqual(b.check(costs: [:], running: [], today: 5, limits: limits, now: tomorrow), [])
        XCTAssertEqual(b.check(costs: [:], running: [], today: 100, limits: limits, now: tomorrow),
                       [.day(dollars: 100, limit: 100)])
    }

    func testChangingALimitStartsAfresh() {
        let b = DockBudget()
        _ = b.check(costs: ["a": 30], running: [], today: 30, limits: limits, now: noon)
        var lower = limits
        lower.sessionWarn = 10
        // Over the new mark already: not news.
        XCTAssertEqual(b.check(costs: ["a": 31], running: [], today: 31, limits: lower, now: noon), [])
        XCTAssertEqual(b.check(costs: ["a": 40], running: [], today: 40, limits: lower, now: noon),
                       [.warn(sid: "a", dollars: 40, limit: 40)])
    }

    func testClosedSessionsForgotten() {
        let b = DockBudget()
        _ = b.check(costs: ["a": 30], running: [], today: 30, limits: limits, now: noon)
        _ = b.check(costs: [:], running: [], today: 30, limits: limits, now: noon)
        // Back (reopened): first sight again, silent.
        XCTAssertEqual(b.check(costs: ["a": 60], running: ["a"], today: 60, limits: limits, now: noon), [])
    }
}
