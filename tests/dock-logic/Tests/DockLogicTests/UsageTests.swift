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

    private func written(_ id: String, at: Date, ctx: Int, read: Int, write: Int, out: Int = 100) -> String {
        let usage = "{\"input_tokens\":\(ctx - read - write),\"cache_read_input_tokens\":\(read),\"cache_creation_input_tokens\":\(write),\"output_tokens\":\(out)}"
        let at = ISO8601DateFormatter().string(from: at)
        return "{\"type\":\"assistant\",\"isSidechain\":false,\"cwd\":\"/r/app\",\"timestamp\":\"\(at)\",\"requestId\":\"r\(id)\",\"message\":{\"id\":\"m\(id)\",\"model\":\"claude-opus-5-5\",\"usage\":\(usage)}}\n"
    }

    /// Today: pauses that cost a cache rewrite, the dearest turns and why,
    /// sessions (a subagent's in its session), the trend, the 5-hour block.
    func testSpendIndexToday() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("spend-\(UUID())")
        let dir = root.appendingPathComponent("p")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sess/subagents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cal = Calendar.current
        let now = cal.date(bySettingHour: 15, minute: 30, second: 0, of: Date())!
        // Turn 1 writes 100k (first turn); turn 2 reads it; a 2-hour pause,
        // then turn 3 writes it all again.
        let main = written("1", at: now.addingTimeInterval(-3 * 3600), ctx: 100_000, read: 0, write: 100_000)
            + written("2", at: now.addingTimeInterval(-3 * 3600 + 60), ctx: 110_000, read: 100_000, write: 10_000)
            + written("3", at: now.addingTimeInterval(-60 * 50), ctx: 115_000, read: 0, write: 115_000)
        try Data(main.utf8).write(to: dir.appendingPathComponent("sess.jsonl"))
        let sub = reply("9", at: ISO8601DateFormatter().string(from: now.addingTimeInterval(-600)), ctx: 1_000_000, read: 0, out: 0, side: true)
        try Data(sub.utf8).write(to: dir.appendingPathComponent("sess/subagents/agent-1.jsonl"))
        // 40 days ago: the 30 days before.
        let old = reply("8", at: ISO8601DateFormatter().string(from: now.addingTimeInterval(-40 * 86400)), ctx: 500_000, read: 0, out: 0)
        try Data(old.utf8).write(to: dir.appendingPathComponent("old.jsonl"))
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-40 * 86400)],
                                              ofItemAtPath: dir.appendingPathComponent("old.jsonl").path)
        let index = DockSpendIndex()
        index.update(projectsDir: root, now: now)
        let s = index.summary(now: now)
        XCTAssertEqual(s.prevMonth, 2, accuracy: 0.0001)
        XCTAssertEqual(s.repliesToday, 4)
        XCTAssertEqual(s.sessionsToday.map(\.id), ["sess"])
        XCTAssertEqual(s.lostTodayTurns, 1)
        // 110k written again (115k less the 5k it added), at $5 a million
        // written less $0.20 read.
        XCTAssertEqual(s.lostToday, 110_000 * 4.8 / 1e6, accuracy: 0.0001)
        XCTAssertEqual(s.dearToday.first?.n, 3)
        XCTAssertEqual(s.dearToday.first?.why, "cache lost after a 2h09m pause")
        XCTAssertEqual(s.dearToday.last?.why, "first turn: 100k written to cache")
        // The block began at 12:00, the hour of the first reply.
        let block = try XCTUnwrap(s.block)
        XCTAssertEqual(cal.component(.hour, from: block.start), 12)
        XCTAssertEqual(block.cost, s.today, accuracy: 0.0001)
    }

    func testWhyDear() {
        XCTAssertEqual(DockUsage.whyDear(context: 200_000, written: 150_000, output: 100, gap: 30, prev: 400_000),
                       "cache re-written after compaction")
        XCTAssertEqual(DockUsage.whyDear(context: 200_000, written: 150_000, output: 100, gap: 30, prev: 195_000),
                       "cache missed: 145k written again")
        XCTAssertEqual(DockUsage.whyDear(context: 200_000, written: 3_000, output: 5_000, gap: 30, prev: 197_000), "5k reply")
        XCTAssertEqual(DockUsage.whyDear(context: 200_000, written: 20_000, output: 100, gap: 30, prev: 180_000), "+20k context")
        XCTAssertEqual(DockUsage.pause(45 * 60), "45m")
        XCTAssertEqual(DockUsage.pause(170 * 60), "2h50m")
        XCTAssertEqual(DockUsage.session(ofPath: "/p/x/abc/subagents/agent-1.jsonl"), "abc")
        XCTAssertEqual(DockUsage.session(ofPath: "/p/x/abc.jsonl"), "abc")
    }

    func testCompactLimit() {
        let pct = Data(#"{"env":{"CLAUDE_AUTOCOMPACT_PCT_OVERRIDE":"60"}}"#.utf8)
        XCTAssertEqual(DockUsage.compactLimit(window: 1_000_000, settings: pct, history: []).tokens, 600_000)
        let seen = DockUsage.compactLimit(window: 200_000, settings: nil, history: [160_000, 170_000, 165_000, 400_000])
        XCTAssertEqual(seen.tokens, 165_000)
        XCTAssertFalse(seen.guess)
        let none = DockUsage.compactLimit(window: 200_000, settings: nil, history: [160_000])
        XCTAssertEqual(none.tokens, 190_000)
        XCTAssertTrue(none.guess)
    }

    func testEstimateSplitsByText() throws {
        let url = temp()
        defer { try? FileManager.default.removeItem(at: url) }
        // 4,000 characters of prompt: 1,000 tokens of the first reply's
        // 21,000 is conversation, so 20,000 is system prompt and tools.
        let prompt = String(repeating: "a", count: 4000)
        var text = "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"\(prompt)\"}}\n"
        text += reply("1", at: "2026-11-30T09:00:00Z", ctx: 21_000, read: 0)
        let result = String(repeating: "b", count: 12000)
        text += "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"content\":\"\(result)\"}]}}\n"
        text += reply("2", at: "2026-11-30T09:01:00Z", ctx: 25_000, read: 21_000)
        try Data(text.utf8).write(to: url)
        let r = DockTurnReader()
        _ = r.turns(url)
        let parts = try XCTUnwrap(r.estimate(url))
        XCTAssertEqual(parts.map(\.name), ["System prompt and tools", "Messages", "Tool results"])
        XCTAssertEqual(parts[0].tokens, 20_000)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.tokens }, 25_000)
        XCTAssertEqual(parts[2].tokens, 3_750)   // 12k of 16k characters
    }
}
