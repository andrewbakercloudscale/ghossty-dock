import XCTest
@testable import DockLogic

final class GoalsTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../Resources").standardized

    /// Every goal names skills the app ships and agents the catalogue has,
    /// so Set Up never half-works.
    func testShippedGoalsAreComplete() throws {
        let goals = try XCTUnwrap(DockGoals.load(root.appendingPathComponent("goals/goals.json")))
        let catalog = try XCTUnwrap(DockAgentCatalog.load(root.appendingPathComponent("agent-catalog/catalog.json.deflate")))
        let slugs = Set(catalog.agents.map(\.slug))
        XCTAssertGreaterThanOrEqual(goals.goals.count, 2)
        XCTAssertEqual(Set(goals.goals.map(\.id)).count, goals.goals.count)
        for g in goals.goals {
            XCTAssertFalse(g.examples.isEmpty, g.id)
            for a in g.agents { XCTAssertTrue(slugs.contains(a), "\(g.id): no agent \(a)") }
            for s in g.skills {
                XCTAssertNotNil(goals.skills[s], "\(g.id): \(s) not described")
                let dir = root.appendingPathComponent("goals/skills/\(s)")
                XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("SKILL.md").path), s)
                XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("LICENSE.md").path), s)
            }
            XCTAssertEqual(Set(g.checks.map(\.id)).count, g.checks.count, g.id)
            for c in g.checks { XCTAssertFalse(c.id.contains(where: { !$0.isLetter && !$0.isNumber }), c.id) }
        }
    }

    func testChecksRunAndParse() throws {
        let checks = [DockGoal.Check(id: "yes", label: "", test: "true", fix: ""),
                      DockGoal.Check(id: "no", label: "", test: "command -v no-such-tool-gd", fix: "")]
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", DockGoals.checkScript(checks)]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(DockGoals.parse("greeting\n" + text), ["yes": true, "no": false])
        XCTAssertEqual(DockGoals.parse("GD_OK:a\nnoise"), ["a": true])
    }

    func testSkillInstallAndRemove() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("goals-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        DockSkillInstall.ledgerURL = tmp.appendingPathComponent("added-skills.json")
        let source = tmp.appendingPathComponent("src"), dir = tmp.appendingPathComponent("skills")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("s/scripts"), withIntermediateDirectories: true)
        try "---\nname: s\n---\n".write(to: source.appendingPathComponent("s/SKILL.md"), atomically: true, encoding: .utf8)
        let script = source.appendingPathComponent("s/scripts/run.sh")
        try "#!/bin/sh\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        XCTAssertEqual(DockSkillInstall.state("s", in: dir), .notAdded)
        try DockSkillInstall.add("s", from: source, in: dir)
        XCTAssertEqual(DockSkillInstall.state("s", in: dir), .added)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: dir.appendingPathComponent("s/scripts/run.sh").path))
        // A skill of yours by that name is not ours to replace or remove.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("mine"), withIntermediateDirectories: true)
        XCTAssertEqual(DockSkillInstall.state("mine", in: dir), .clash)
        try DockSkillInstall.remove("s", in: dir)
        XCTAssertEqual(DockSkillInstall.state("s", in: dir), .notAdded)
    }
}
