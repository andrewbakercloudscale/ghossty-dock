import XCTest
@testable import DockLogic

final class GoalCoachTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../Resources").standardized

    private func shipped() throws -> [DockGoal] {
        try XCTUnwrap(DockGoals.load(root.appendingPathComponent("goals/goals.json"))).goals
    }

    /// What newcomers actually type lands on the goal they meant.
    func testWhatPeopleSayFindsTheirGoal() throws {
        let goals = try shipped()
        let cases = [
            "I want to check this code for cyber issues": "security",
            "i want to develop and IOS app": "ios",
            "Android App": "android",
            ".Net project": "dotnet",
            "Help me with UI/UX designs": "design",
            "Help me optimise SQL": "sql",
            "Help me test and look for bugs": "tests",
            "convert this code into R2 and cloudflare worker": "cloudflare",
            "make my site accessible for screen readers": "accessibility",
            "build a React Native app": "mobile",
            "help me get found on google": "seo",
        ]
        for (said, id) in cases {
            XCTAssertEqual(DockGoals.match(said, goals: goals).first?.id, id, said)
        }
        XCTAssertTrue(DockGoals.match("   ", goals: goals).isEmpty)
    }

    func testEveryGoalHasAStarterWithTheirWords() throws {
        for g in try shipped() {
            XCTAssertTrue(g.starter?.contains("{what}") == true, g.id)
            XCTAssertFalse(g.keywords?.isEmpty ?? true, g.id)
            let s = DockGoals.starter(g, what: "my shop app\nfor Android.")
            XCTAssertTrue(s.contains("\"my shop app for Android\""), s)
            XCTAssertFalse(s.contains("\n"), g.id)
            XCTAssertTrue(s.contains("Use the \(g.agents[0]) agent"), g.id)
        }
        let g = try shipped()[0]
        XCTAssertEqual(DockGoals.starter(g, what: "  "), g.examples.first)
    }

    func testProjectFilesSuggestAndBreakTies() throws {
        let goals = try shipped()
        XCTAssertEqual(DockGoals.suggested(goals: goals, files: ["wrangler.toml"]).map(\.id), ["cloudflare"])
        XCTAssertTrue(DockGoals.suggested(goals: goals, files: ["App.xcodeproj"]).map(\.id).contains("ios"))
        XCTAssertTrue(DockGoals.marks("*.xcodeproj", ["Shop.XCODEPROJ"]))
        XCTAssertFalse(DockGoals.marks("Package.swift", ["Package.swift.bak"]))
    }

    func testAnswersFromClaudeParse() throws {
        let goals = try shipped()
        let fenced = "Sure!\n```json\n{\"goal\": \"sql\", \"prompt\": \"Use the sql-pro agent\\nto speed this up.\"}\n```"
        let a = try XCTUnwrap(DockGoals.parseAnswer(fenced, goals: goals))
        XCTAssertEqual(a.goal.id, "sql")
        XCTAssertEqual(a.prompt, "Use the sql-pro agent to speed this up.")
        let empty = try XCTUnwrap(DockGoals.parseAnswer("{\"goal\":\"ios\",\"prompt\":\"\"}", goals: goals))
        XCTAssertEqual(empty.prompt, empty.goal.examples.first)
        XCTAssertNil(DockGoals.parseAnswer("{\"goal\":\"nope\",\"prompt\":\"x\"}", goals: goals))
        XCTAssertNil(DockGoals.parseAnswer("I don't know", goals: goals))
        XCTAssertTrue(DockGoals.askPrompt("an app", goals: goals).contains("- cloudflare:"))
    }

    func testSessionGoalsKeepTheNewest300() throws {
        let saved = DockSessionGoal.url
        defer { DockSessionGoal.url = saved }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        DockSessionGoal.url = dir.appendingPathComponent("session-goals.json")
        XCTAssertTrue(DockSessionGoal.load().isEmpty)
        var map: [String: DockSessionGoal] = [:]
        for i in 0..<305 {
            map["s\(i)"] = DockSessionGoal(goal: "sql", what: "q\(i)", date: Date(timeIntervalSince1970: Double(i)))
        }
        DockSessionGoal.save(map)
        let back = DockSessionGoal.load()
        XCTAssertEqual(back.count, 300)
        XCTAssertNil(back["s4"])
        XCTAssertEqual(back["s304"], map["s304"])
    }
}
