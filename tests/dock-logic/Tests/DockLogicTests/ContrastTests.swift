import XCTest
@testable import DockLogic

final class ContrastTests: XCTestCase {
    typealias C = DockContrast

    /// Every bundled theme, after its fixes, reads: text 7:1, colours 3:1,
    /// selected text 4.5:1.
    func testEveryBundledThemeReadsAfterItsFixes() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../vendor/ghostty/zig-out/share/ghostty/themes").standardized
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        try XCTSkipIf(names.isEmpty, "no built themes")
        for name in names {
            let text = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            let fixed = text + "\n" + C.fixes(text).joined(separator: "\n")
            var keys: [String: C.RGB] = [:], pal: [Int: C.RGB] = [:]
            for raw in fixed.split(separator: "\n") {
                let p = raw.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard p.count == 2 else { continue }
                if p[0] == "palette" {
                    let kv = p[1].split(separator: "=").map(String.init)
                    if kv.count == 2, let i = Int(kv[0]), let c = C.RGB(hex: kv[1]) { pal[i] = c }
                } else if let c = C.RGB(hex: p[1]) { keys[p[0]] = c }
            }
            guard let bg = keys["background"], let fg = keys["foreground"] else { continue }
            XCTAssertGreaterThanOrEqual(C.ratio(fg, bg), C.reachable(C.text, against: bg) - 0.01, "\(name) text")
            let skip: Set<Int> = bg.luminance > 0.18 ? [7, 15] : [0]
            for i in 1...15 where !skip.contains(i) {
                if let c = pal[i] { XCTAssertGreaterThanOrEqual(C.ratio(c, bg), C.reachable(C.colour, against: bg) - 0.01, "\(name) \(i)") }
            }
            if let hl = keys["selection-background"], let sf = keys["selection-foreground"] {
                XCTAssertGreaterThanOrEqual(C.ratio(sf, hl), C.reachable(C.selection, against: hl) - 0.01, "\(name) selection")
            }
        }
    }

    func testAReadableThemeIsLeftAlone() {
        let theme = """
        background = #000000
        foreground = #ffffff
        palette = 1=#ff5555
        selection-background = #ffffff
        selection-foreground = #000000
        """
        XCTAssertEqual(C.fixes(theme), [])
    }

    func testDimColoursAreLiftedKeepingTheirSide() {
        let theme = """
        background = #000000
        foreground = #444444
        palette = 0=#000000
        palette = 4=#0000aa
        selection-background = #19cde6
        """
        let lines = C.fixes(theme)
        XCTAssertTrue(lines.contains { $0.hasPrefix("foreground = ") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("palette = 4=") })
        XCTAssertFalse(lines.contains { $0.hasPrefix("palette = 0=") }, "black on dark is the background's shade")
        XCTAssertTrue(lines.contains { $0.hasPrefix("selection-foreground = ") }, "named when the theme has none")
    }

    func testLightThemesDarken() {
        let bg = C.RGB(hex: "#fdf6e3")!
        let pale = C.RGB(hex: "#eee8a0")!
        let fixed = C.lift(pale, against: bg, to: 3)
        XCTAssertLessThan(fixed.luminance, pale.luminance)
        XCTAssertGreaterThanOrEqual(C.ratio(fixed, bg), 3)
    }
}

final class ClaudeThemeTests: XCTestCase {
    func testGhosttyDocksOwnPairSwaps() {
        let t = #"{"theme": "custom:ghostty-dock-light", "x": 1}"#
        XCTAssertEqual(DockClaudeTheme.settings(t, dark: true), #"{"theme": "custom:ghostty-dock-dark", "x": 1}"#)
        XCTAssertNil(DockClaudeTheme.settings(#"{"theme": "custom:ghostty-dock-dark"}"#, dark: true))
    }

    func testClaudesOwnKeepItsVariant() {
        XCTAssertEqual(DockClaudeTheme.settings(#"{"theme": "dark-daltonized"}"#, dark: false),
                       #"{"theme": "light-daltonized"}"#)
    }

    func testOtherCustomThemesAreLeft() {
        XCTAssertNil(DockClaudeTheme.settings(#"{"theme": "custom:mine"}"#, dark: true))
    }

    func testSelectionIsAddedOnceAndAUsersIsKept() throws {
        let old = Data(#"{"name":"Ghostty Dock dark","base":"dark","overrides":{"userMessageBackground":"ansi256(237)"}}"#.utf8)
        let new = try XCTUnwrap(DockClaudeTheme.withSelection(old, dark: true))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: new) as? [String: Any])
        let o = try XCTUnwrap(json["overrides"] as? [String: String])
        XCTAssertEqual(o["selectionBg"], "#264f78")
        XCTAssertEqual(o["userMessageBackground"], "ansi256(237)")
        XCTAssertNil(DockClaudeTheme.withSelection(new, dark: true))
    }

    func testSelectionReadsWithEachSidesText() {
        let C = DockContrast.self
        // Claude's dim grey and its text on dark; its dark text on light.
        XCTAssertGreaterThanOrEqual(C.ratio(C.RGB(hex: DockClaudeTheme.selection(dark: true))!, C.RGB(hex: "#ffffff")!), 7)
        XCTAssertGreaterThanOrEqual(C.ratio(C.RGB(hex: DockClaudeTheme.selection(dark: false))!, C.RGB(hex: "#000000")!), 7)
    }
}
