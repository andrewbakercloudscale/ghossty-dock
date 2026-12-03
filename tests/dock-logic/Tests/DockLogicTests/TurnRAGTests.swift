@testable import DockLogic
import XCTest

/// The old cost panel's Turns colours (claude-panel-setup.sh).
final class TurnRAGTests: XCTestCase {
    private func turn(_ n: Int, ctx: Int, read: Int, written: Int, compacted: Bool = false) -> DockTurn {
        DockTurn(n: n, date: Date(), model: "claude-opus-5-5", cost: 0.05, context: ctx, cacheRead: read,
                 output: 100, delta: 0, compacted: compacted, written: written)
    }

    func testQuietRowColoursOnlyItsCells() {
        let t = turn(2, ctx: 218_000, read: 217_000, written: 1000)
        let r = DockTurnRAG.of(t, prev: turn(1, ctx: 217_000, read: 216_000, written: 1000),
                               averageWritten: 1000, window: 1_000_000)
        XCTAssertNil(r.row)
        XCTAssertEqual(r.context, .green)
        XCTAssertEqual(r.cache, .green)
    }

    func testContextBands() {
        func ctx(_ c: Int) -> DockTurnRAG {
            DockTurnRAG.of(turn(2, ctx: c, read: c, written: 0), prev: nil, averageWritten: 1000, window: 1_000_000)
        }
        XCTAssertEqual(ctx(310_000).context, .yellow)
        XCTAssertNil(ctx(310_000).row, "yellow context stays in its cell")
        XCTAssertEqual(ctx(510_000).row, .red, "from red up the whole row")
        XCTAssertEqual(ctx(710_000).row, .purple)
    }

    func testCacheBands() {
        func hit(_ read: Int) -> DockTurnRAG.Level {
            DockTurnRAG.of(turn(2, ctx: 100_000, read: read, written: 0), prev: nil, averageWritten: 0, window: 1_000_000).cache
        }
        XCTAssertEqual(hit(96_000), .green)
        XCTAssertEqual(hit(92_000), .red)
        XCTAssertEqual(hit(80_000), .purple)
    }

    func testWrittenAgainstAverage() {
        let prev = turn(1, ctx: 100_000, read: 99_000, written: 1000)
        func w(_ written: Int) -> DockTurnRAG.Level? {
            DockTurnRAG.of(turn(2, ctx: 100_000 + written, read: 100_000, written: written), prev: prev,
                           averageWritten: 4000, window: 1_000_000).row
        }
        XCTAssertNil(w(5000))
        XCTAssertEqual(w(7000), .yellow)
        XCTAssertEqual(w(9000), .red)
        // Under the floor: never coloured, however small the average.
        XCTAssertNil(DockTurnRAG.of(turn(2, ctx: 100_900, read: 100_000, written: 900), prev: prev,
                                    averageWritten: 100, window: 1_000_000).row)
    }

    func testCompactionAndReplay() {
        let prev = turn(1, ctx: 400_000, read: 399_000, written: 1000)
        let c = DockTurnRAG.of(turn(2, ctx: 60_000, read: 0, written: 60_000, compacted: true), prev: prev,
                               averageWritten: 1000, window: 1_000_000)
        XCTAssertTrue(c.compaction)
        XCTAssertNil(c.row)
        // Up 140k with only 5k written: sent again in full.
        let r = DockTurnRAG.of(turn(2, ctx: 240_000, read: 235_000, written: 5000),
                               prev: turn(1, ctx: 100_000, read: 99_000, written: 1000),
                               averageWritten: 4000, window: 1_000_000)
        XCTAssertEqual(r.replayed, 140_000)
        XCTAssertEqual(r.row, .yellow)
    }
}
