import XCTest
@testable import DockLogic

final class RecentReposTests: XCTestCase {
    func testEncodeMatchesClaudeProjects() {
        XCTAssertEqual(DockRecentRepos.encode("/Users/me/Desktop/github/pg-proxy"), "-Users-me-Desktop-github-pg-proxy")
        XCTAssertEqual(DockRecentRepos.encode("/Users/me/a.b_c"), "-Users-me-a-b-c")
    }

    func testRecentSortsSkipsAndDedupes() {
        let home = "/Users/me"
        let dates: [String: Date] = [
            "/Users/me/old": Date(timeIntervalSince1970: 100),
            "/Users/me/new": Date(timeIntervalSince1970: 300),
            "/Users/me/mid": Date(timeIntervalSince1970: 200),
        ]
        let paths = ["/Users/me/old", "/Users/me/new/", "/Users/me/new", "/Users/me", "/private/tmp/x",
                     "/Users/me/gone", "/Users/me/mid", "/Users/me/r/.claude/worktrees/fix"]
        let out = DockRecentRepos.recent(paths: paths, limit: 10, home: home) { dates[$0] }
        XCTAssertEqual(out.map(\.path), ["/Users/me/new", "/Users/me/mid", "/Users/me/old"])
        XCTAssertEqual(out.first?.name, "new")
        XCTAssertEqual(DockRecentRepos.recent(paths: paths, limit: 1, home: home) { dates[$0] }.count, 1)
    }

    func testValidRemote() {
        XCTAssertTrue(DockRecentRepos.validRemote("https://github.com/capitec/pg-proxy"))
        XCTAssertTrue(DockRecentRepos.validRemote("git@github.com:org/repo.git"))
        XCTAssertTrue(DockRecentRepos.validRemote("ssh://git@host:22/org/repo.git"))
        XCTAssertFalse(DockRecentRepos.validRemote("https://x/y; rm -rf ~"))
        XCTAssertFalse(DockRecentRepos.validRemote("https://x/$(id)"))
        XCTAssertFalse(DockRecentRepos.validRemote("file:///etc"))
        XCTAssertFalse(DockRecentRepos.validRemote("--upload-pack=evil"))
        XCTAssertFalse(DockRecentRepos.validRemote(""))
    }

    func testFolderName() {
        XCTAssertEqual(DockRecentRepos.folderName("https://github.com/capitec/pg-proxy"), "pg-proxy")
        XCTAssertEqual(DockRecentRepos.folderName("https://github.com/capitec/pg-proxy.git/"), "pg-proxy")
        XCTAssertEqual(DockRecentRepos.folderName("git@github.com:org/repo.git"), "repo")
        XCTAssertNil(DockRecentRepos.folderName("https://github.com/.."))
    }

    func testFreeFolderAndCommand() {
        let taken: Set<String> = ["/p/repo", "/p/repo-2"]
        XCTAssertEqual(DockRecentRepos.freeFolder("repo", in: "/p") { taken.contains($0) }, "/p/repo-3")
        XCTAssertEqual(DockRecentRepos.freeFolder("other", in: "/p") { taken.contains($0) }, "/p/other")
        XCTAssertEqual(DockRecentRepos.cloneCommand("https://h/o/r", folder: "/p/it's", claude: "claude"),
                       "git clone 'https://h/o/r' '/p/it'\\''s' && cd '/p/it'\\''s' && claude")
    }
}
