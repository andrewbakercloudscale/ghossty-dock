import XCTest
@testable import DockLogic

/// Telling a Codex tab from a shell, and reading Codex's login.
final class CodexTests: XCTestCase {
    func testCodexCommandLines() {
        XCTAssertTrue(DockCodex.isCodex("codex"))
        XCTAssertTrue(DockCodex.isCodex("codex resume --last"))
        XCTAssertTrue(DockCodex.isCodex("/opt/homebrew/bin/codex --full-auto "))
        XCTAssertTrue(DockCodex.isCodex("node /usr/local/lib/node_modules/@openai/codex/bin/codex.js"))
        XCTAssertTrue(DockCodex.isCodex("/Users/a/.nvm/versions/node/v22/bin/node /Users/a/.nvm/versions/node/v22/bin/codex exec hi"))
        XCTAssertTrue(DockCodex.isCodex("npx @openai/codex"))
    }

    func testNotCodex() {
        XCTAssertFalse(DockCodex.isCodex(""))
        XCTAssertFalse(DockCodex.isCodex("-zsh"))
        XCTAssertFalse(DockCodex.isCodex("vim codex.md"))
        XCTAssertFalse(DockCodex.isCodex("node server.js codex"))
        XCTAssertFalse(DockCodex.isCodex("claude --resume abc"))
        XCTAssertFalse(DockCodex.isCodex("git commit -m codex"))
        XCTAssertFalse(DockCodex.isCodex("/Users/a/codex-notes/run.sh"))
    }

    func testLogin() {
        XCTAssertEqual(DockCodex.parse("Logged in using ChatGPT\n"), .ready)
        XCTAssertEqual(DockCodex.parse("Logged in using an API key - sk-proj-***\n"), .ready)
        XCTAssertEqual(DockCodex.parse("Last login: Thu\nNot logged in\n"), .signedOut)
        XCTAssertEqual(DockCodex.parse("GHOSTTY_DOCK_NO_CODEX\n"), .missing)
        XCTAssertNil(DockCodex.parse(""))
        XCTAssertNil(DockCodex.parse("zsh: command not found: compdef"))
    }
}
