// Prints what DockCrashReport.swift makes of the reports in
// $GHOSTTY_DOCK_CRASH_REPORTS: one "== <file>" section each, newest first.
import Foundation
import OSLog

enum DockLog { static let restart = Logger(subsystem: "test", category: "test") }
enum DockUpdates { static let repo = "test/test" }
enum DockEscape { static func closes(_ w: AnyObject) {} }

for r in DockCrashReport.reports(since: .distantPast) {
    print("== \(r.id.lastPathComponent)")
    print(r.text)
}
