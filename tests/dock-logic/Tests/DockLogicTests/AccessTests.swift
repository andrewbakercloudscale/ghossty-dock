import XCTest
@testable import DockLogic

/// How the app reads `claude auth status` from your login shell: it decides
/// whether a new user sees "Install and Log In…", "Log In…" or nothing.
final class AccessTests: XCTestCase {
    func testNotInstalled() {
        XCTAssertEqual(DockAccess.parse("Last login: Thu\nGHOSTTY_DOCK_NO_CLAUDE\n"), .missing)
    }

    func testLoggedIn() {
        XCTAssertEqual(DockAccess.parse(#"{"loggedIn":true,"email":"a@b.c","apiProvider":"firstParty"}"#), .ready)
    }

    func testLoggedOut() {
        XCTAssertEqual(DockAccess.parse(#"{"loggedIn":false,"apiProvider":"firstParty"}"#), .signedOut)
        XCTAssertEqual(DockAccess.parse(#"{"loggedIn":false}"#), .signedOut)
    }

    func testCloudProviderAndApiKeyCount() {
        XCTAssertEqual(DockAccess.parse(#"{"loggedIn":false,"apiProvider":"bedrock"}"#), .ready)
        XCTAssertEqual(DockAccess.parse(#"{"loggedIn":false,"apiProvider":"vertex"}"#), .ready)
    }

    func testShellGreetingsAroundTheJSON() {
        let text = "Welcome to zsh {not json yet\n"
        XCTAssertNil(DockAccess.parse(text))
        XCTAssertEqual(DockAccess.parse("motd here\n" + #"{"loggedIn":true}"# + "\nbye\n"), .ready)
    }

    func testNothingUsefulKeepsWhatWasKnown() {
        XCTAssertNil(DockAccess.parse(""))
        XCTAssertNil(DockAccess.parse("zsh: command not found: compdef\n"))
        XCTAssertNil(DockAccess.parse(#"{"loggedIn": tru"#))
    }

    func testSetupCommandInstallsOnlyWhenMissing() {
        XCTAssertTrue(DockAccess.setupCommand(.missing).hasPrefix("curl -fsSL https://claude.ai/install.sh | bash && "))
        XCTAssertTrue(DockAccess.setupCommand(.missing).hasSuffix("claude auth login\n"))
        XCTAssertEqual(DockAccess.setupCommand(.signedOut), "claude auth login\n")
    }

    /// The real login shell, when this Mac has claude: the script runs and
    /// gives an answer, not nil.
    func testScriptRunsInZsh() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", DockAccess.script]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertNotNil(DockAccess.parse(text), text)
    }
}
