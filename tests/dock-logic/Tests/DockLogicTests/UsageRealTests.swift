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

    /// The estimate against Burst's own breakdown, for each session Burst
    /// has not compacted (it sends what the transcript holds).
    func testEstimateAgainstBurst() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["USAGE_REAL"] == "1")
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let since = Date().addingTimeInterval(-6 * 3600)
        var checked = 0
        for dir in try FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) {
            for url in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where url.pathExtension == "jsonl" {
                guard let m = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m > since else { continue }
                let sid = url.deletingPathExtension().lastPathComponent
                guard let data = try? Data(contentsOf: URL(string: "http://127.0.0.1:7788/api/mod?session=\(sid)&since=0")!),
                      let b = DockUsage.burst(data), !b.parts.isEmpty else { continue }
                let r = DockTurnReader()
                let turns = r.turns(url)
                guard let est = r.estimate(url), let last = turns.last else { continue }
                func get(_ ps: [DockUsage.Burst.Part], _ n: [String]) -> Int { ps.filter { n.contains($0.name) }.reduce(0) { $0 + $1.tokens } }
                let sys = ["System prompt", "System tools", "MCP tools", "System prompt and tools"]
                print("\(sid.prefix(8)) state=\(b.state) burst ctx \(b.context) raw \(b.raw) | transcript ctx \(last.context)")
                print("   system  burst \(get(b.parts, sys))  est \(get(est, sys))")
                print("   messages burst \(get(b.parts, ["Messages"]))  est \(get(est, ["Messages"]))")
                print("   tools   burst \(get(b.parts, ["Tool results"]))  est \(get(est, ["Tool results"]))")
                checked += 1
            }
        }
        print("checked \(checked)")
    }
}
