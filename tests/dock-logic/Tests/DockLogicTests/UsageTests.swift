@testable import DockLogic
import XCTest

final class UsageTests: XCTestCase {
    private func reply(_ id: String, at: String, ctx: Int, read: Int, out: Int = 100,
                       model: String = "claude-opus-5-5", side: Bool = false, cwd: String = "/r/app") -> String {
        let usage = "{\"input_tokens\":\(ctx - read),\"cache_read_input_tokens\":\(read),\"cache_creation_input_tokens\":0,\"output_tokens\":\(out)}"
        return "{\"type\":\"assistant\",\"isSidechain\":\(side),\"cwd\":\"\(cwd)\",\"timestamp\":\"\(at)\",\"requestId\":\"r\(id)\",\"message\":{\"id\":\"m\(id)\",\"model\":\"\(model)\",\"usage\":\(usage)}}\n"
    }

    private func temp(_ name: String = UUID().uuidString) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(name).jsonl")
    }

    func testModelNames() {
        XCTAssertEqual(DockUsage.modelName("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(DockUsage.modelName("claude-haiku-4-5-20251001"), "Haiku 4.5")
        XCTAssertEqual(DockUsage.modelName("claude-sonnet-5"), "Sonnet 5")
        XCTAssertEqual(DockUsage.window(model: "claude-opus-5-5", seen: 10), 1_000_000)
        XCTAssertEqual(DockUsage.window(model: "claude-haiku-4-5", seen: 10), 200_000)
        XCTAssertEqual(DockUsage.window(model: "claude-haiku-4-5", seen: 300_000), 1_000_000)
    }

    func testIsoDate() {
        let d = DockUsage.date(iso: "2026-11-30T09:12:34.500Z")!
        XCTAssertEqual(d.timeIntervalSince1970, 1796029954.5, accuracy: 0.001)
        XCTAssertNil(DockUsage.date(iso: "nope"))
    }

    func testTurnsMainChainDedupAndCompaction() throws {
        let url = temp()
        defer { try? FileManager.default.removeItem(at: url) }
        var text = reply("1", at: "2026-11-30T09:00:00Z", ctx: 10_000, read: 0)
        text += reply("1", at: "2026-11-30T09:00:00Z", ctx: 10_000, read: 0)      // same message, second block
        text += reply("2", at: "2026-11-30T09:01:00Z", ctx: 12_000, read: 10_000)
        text += reply("s", at: "2026-11-30T09:01:30Z", ctx: 5_000, read: 0, side: true)
        text += "{\"type\":\"system\",\"subtype\":\"compact_boundary\"}\n"
        text += reply("3", at: "2026-11-30T09:02:00Z", ctx: 4_000, read: 0)
        try Data(text.utf8).write(to: url)
        let r = DockTurnReader()
        let turns = r.turns(url)
        XCTAssertEqual(turns.map(\.n), [1, 2, 3])
        XCTAssertEqual(turns.map(\.delta), [0, 2_000, -8_000])
        XCTAssertEqual(turns.map(\.compacted), [false, false, true])
        XCTAssertEqual(turns[1].cacheHit, 10.0 / 12.0, accuracy: 0.0001)
        // Read on from where it stopped.
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data(reply("4", at: "2026-11-30T09:03:00Z", ctx: 6_000, read: 4_000).utf8))
        try h.close()
        XCTAssertEqual(r.turns(url).map(\.n), [1, 2, 3, 4])
    }

    func testInsights() {
        var turns: [DockTurn] = []
        for i in 1...30 {
            turns.append(DockTurn(n: i, date: Date(), model: "m", cost: i == 25 ? 5 : 0.04,
                                  context: 100_000 + i * 2_000, cacheRead: 99_000 + i * 2_000, output: 10,
                                  delta: 2_000, compacted: false))
        }
        let ins = DockUsage.insights(turns, limit: 300_000)
        XCTAssertEqual(ins.growth, 2_000)
        XCTAssertEqual(ins.turnsToLimit, (300_000 - 160_000) / 2_000)
        XCTAssertEqual(ins.medianCost, 0.04)
        XCTAssertEqual(ins.outliers.map(\.n), [25])
    }

    func testLicense() {
        let j = #"{"oauthAccount":{"organizationType":"claude_max","organizationRateLimitTier":"default_claude_max_20x"}}"#
        XCTAssertEqual(DockUsage.license(Data(j.utf8)), "Max (20x)")
        XCTAssertNil(DockUsage.license(Data("{}".utf8)))
    }

    func testBurstParse() {
        let j = #"{"version":"0.20.73","route":"PRIMARY","today_usd":4.5,"session":{"context":85336,"raw":431870,"compact_at":300000,"parts":[{"name":"Messages","tokens":26112}]},"alerts":[{"title":"Network back","severity":"ok","ts":1796043097}]}"#
        let b = DockUsage.burst(Data(j.utf8))!
        XCTAssertEqual(b.compactAt, 300_000)
        XCTAssertEqual(b.raw, 431_870)
        XCTAssertEqual(b.parts, [.init(name: "Messages", tokens: 26_112)])
        XCTAssertEqual(b.alerts.first?.title, "Network back")
    }

    func testSpendIndexDaysProjectsAndForks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("spend-\(UUID())/p")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let now = Date()
        let iso = ISO8601DateFormatter()
        let today = iso.string(from: now)
        let earlier = iso.string(from: now.addingTimeInterval(-3 * 86400))
        // 1M input tokens of Opus 5.5 = $4.
        let a = reply("1", at: today, ctx: 1_000_000, read: 0, out: 0, cwd: "/r/app")
            + reply("2", at: earlier, ctx: 500_000, read: 0, out: 0, cwd: "/r/app")
        // A fork repeats message 1; its own message 3 counts.
        let b = reply("1", at: today, ctx: 1_000_000, read: 0, out: 0, cwd: "/r/web")
            + reply("3", at: today, ctx: 250_000, read: 0, out: 0, model: "claude-sonnet-5", cwd: "/r/web")
        try Data(a.utf8).write(to: dir.appendingPathComponent("a.jsonl"))
        try Data(b.utf8).write(to: dir.appendingPathComponent("b.jsonl"))
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)],
                                              ofItemAtPath: dir.appendingPathComponent("a.jsonl").path)
        let index = DockSpendIndex()
        index.update(projectsDir: dir.deletingLastPathComponent(), now: now)
        let s = index.summary(now: now)
        XCTAssertEqual(s.today, 4 + 0.5, accuracy: 0.0001)
        XCTAssertEqual(s.month, 4 + 2 + 0.5, accuracy: 0.0001)
        XCTAssertEqual(s.projects30.map(\.name), ["app", "web"])
        XCTAssertEqual(s.days.count, 30)
        XCTAssertEqual(s.activeDays, 2)
        // Saved and loaded, the fork's copy is still not counted again.
        let cache = dir.deletingLastPathComponent().appendingPathComponent("index.json")
        index.save(to: cache)
        let again = DockSpendIndex()
        again.load(from: cache)
        again.update(projectsDir: dir.deletingLastPathComponent(), now: now)
        XCTAssertEqual(again.summary(now: now).month, 6.5, accuracy: 0.0001)
    }
}
