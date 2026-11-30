@testable import DockLogic
import XCTest

/// Against this Mac's own transcripts, only with USAGE_REAL=1: how long the
/// first 30-day scan takes, and what it finds.
final class UsageRealTests: XCTestCase {
    func testRealScan() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["USAGE_REAL"] == "1")
        let index = DockSpendIndex()
        let t0 = Date()
        index.update()
        let first = Date().timeIntervalSince(t0)
        let t1 = Date()
        index.update()
        let second = Date().timeIntervalSince(t1)
        let s = index.summary()
        print(String(format: "first scan %.1fs, second %.2fs; today $%.2f, 7d $%.2f, 30d $%.2f, active days %d",
                     first, second, s.today, s.week, s.month, s.activeDays))
        print(s.projects30.prefix(5).map { "\($0.name) $\(Int($0.dollars))" })
    }
}
