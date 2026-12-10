import XCTest
@testable import DockLogic

final class SpendMilestoneTests: XCTestCase {
    func testLevels() {
        XCTAssertEqual(DockSpendMilestones.level(0), 0)
        XCTAssertEqual(DockSpendMilestones.level(99.99), 0)
        XCTAssertEqual(DockSpendMilestones.level(100), 1)
        XCTAssertEqual(DockSpendMilestones.level(1776), 3)
        XCTAssertEqual(DockSpendMilestones.level(25_000), 6)
    }

    func testPassedOnlyWhenRisingFromAKnownLevel() {
        XCTAssertNil(DockSpendMilestones.passed(known: nil, dollars: 1776))   // first seen
        XCTAssertNil(DockSpendMilestones.passed(known: 3, dollars: 1999))
        XCTAssertEqual(DockSpendMilestones.passed(known: 0, dollars: 100.5), 1)
        XCTAssertEqual(DockSpendMilestones.passed(known: 3, dollars: 2000), 4)
        XCTAssertEqual(DockSpendMilestones.passed(known: 1, dollars: 6000), 5)   // the highest one
        XCTAssertNil(DockSpendMilestones.passed(known: 4, dollars: 150))         // a smaller file: never down
    }

    func testLabels() {
        XCTAssertEqual((1...6).map(DockSpendMilestones.label), ["$100", "$500", "$1k", "$2k", "$5k", "$10k"])
    }
}
