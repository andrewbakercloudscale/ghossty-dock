import XCTest
@testable import DockLogic

/// The sidebar searches every idle tab's screen and each session's child
/// command lines twice a second, on the main thread.
final class ScriptsTests: XCTestCase {
    func testHas() {
        XCTAssertTrue(DockScripts.has("a Waiting for 2 background agents", "Waiting for "))
        XCTAssertFalse(DockScripts.has("nothing here", "Waiting for "))
        XCTAssertTrue(DockScripts.has("é… still running", " still running"))
        XCTAssertFalse(DockScripts.has("", "x"))
        XCTAssertFalse(DockScripts.has("ab", "abc"))
        XCTAssertTrue(DockScripts.isClaudeShell("/bin/zsh -c source /Users/x/.claude/shell-snapshots/s.sh && eval 'ls'"))
    }

    /// The budget: 20 screens of 200 KB, searched for two phrases, in well
    /// under a frame. Foundation's range(of:) took ~300 ms for this.
    func testSearchingScreensIsCheap() {
        let screen = String(repeating: "│ some terminal output with ünïcode ─ and more text here\n", count: 3600)
        let start = Date()
        var found = 0
        for _ in 0..<20 {
            if DockScripts.has(screen, " still running") || DockScripts.has(screen, "Waiting for ") { found += 1 }
        }
        XCTAssertEqual(found, 0)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)
    }

    /// Counting a session's background commands reads only their arguments,
    /// not their environment, and stays cheap: this test's own process.
    func testCountIsCheap() {
        let start = Date()
        for _ in 0..<50 { _ = DockScripts.count(getpid()) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)
    }

    // MARK: The Scripts page

    let shell = "/bin/zsh -c source /Users/a/.claude/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null || true && eval 'cd /tmp\\012echo '\\''hi'\\''\\012bash deploy.sh' < /dev/null && pwd -P >| /tmp/claude-fa94-cwd"

    func testCommand() {
        XCTAssertEqual(DockScripts.command(of: shell), "cd /tmp; echo 'hi'; bash deploy.sh")
    }

    func testEtime() {
        XCTAssertEqual(DockScripts.seconds(etime: "02:13"), 133)
        XCTAssertEqual(DockScripts.seconds(etime: "01:02:03"), 3723)
        XCTAssertEqual(DockScripts.seconds(etime: "2-01:00:00"), 2 * 86400 + 3600)
    }

    func testTree() {
        let ps = """
          100     1   5.0 200000 10:00 claude --resume x
          200   100   0.0   2768 02:13 \(shell)
          300   200  40.5  50000 02:10 bash deploy.sh
          400   300  50,0  10000 01:00 /usr/bin/rsync -a x y
          500   200   0.0   1000 00:05 \(shell)
          600   100   0.0   1000 00:01 node mcp-server.js
        """
        let lines = DockScripts.parse(ps: ps)
        XCTAssertEqual(lines.count, 6)
        let s = DockScripts.scripts(lines)
        XCTAssertEqual(s.count, 1, "a Claude shell under another is part of it, not its own")
        XCTAssertEqual(s[0].owner, 100)
        XCTAssertEqual(Set(s[0].pids), [200, 300, 400, 500])
        XCTAssertEqual(s[0].cpu, 90.5, accuracy: 0.01)
        XCTAssertEqual(s[0].busiest, "rsync")
        XCTAssertEqual(s[0].rss, (2768 + 50000 + 10000 + 1000) * 1024)
    }

    func testRealPS() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axww", "-o", "pid=,ppid=,%cpu=,rss=,etime=,args="]
        p.environment = ["LC_ALL": "C"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let lines = DockScripts.parse(ps: String(decoding: data, as: UTF8.self))
        XCTAssertGreaterThan(lines.count, 50)
        let found = DockScripts.scripts(lines)
        XCTAssertFalse(found.isEmpty, "this test runs inside a Claude shell")
        for f in found { print("SCRIPT", f.owner, f.cpu, f.rss / 1_048_576, "MB", f.command.prefix(100)) }
    }
}
