import XCTest
@testable import DockLogic

/// The star note: only after a week of use, and once.
final class StarAskTests: XCTestCase {
    private func fresh() -> UserDefaults {
        let name = "StarAskTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testNotOnFirstLaunchNorWithinAWeek() {
        let d = fresh(), start = Date()
        XCTAssertFalse(DockStarAsk.check(d, now: start))
        XCTAssertFalse(DockStarAsk.check(d, now: start.addingTimeInterval(6 * 24 * 3600)))
    }

    func testAfterAWeek() {
        let d = fresh(), start = Date()
        _ = DockStarAsk.check(d, now: start)
        XCTAssertTrue(DockStarAsk.check(d, now: start.addingTimeInterval(7 * 24 * 3600 + 1)))
    }

    func testNeverAgainOnceAnswered() {
        let d = fresh(), start = Date()
        _ = DockStarAsk.check(d, now: start)
        DockStarAsk.finish(d)
        XCTAssertFalse(DockStarAsk.check(d, now: start.addingTimeInterval(30 * 24 * 3600)))
    }

    func testFirstLaunchIsKeptNotMovedOn() {
        let d = fresh(), start = Date()
        _ = DockStarAsk.check(d, now: start)
        _ = DockStarAsk.check(d, now: start.addingTimeInterval(3 * 24 * 3600))
        XCTAssertTrue(DockStarAsk.check(d, now: start.addingTimeInterval(8 * 24 * 3600)))
    }
}
