import XCTest
@testable import MarkDown4W

final class ExternalChangeClassifierTests: XCTestCase {
    func testSelfWriteIgnored() {
        // disk == inMemory (both "B"), baseline "A" — our own write landed
        // back through the watcher; nothing left to reconcile.
        XCTAssertEqual(classifyExternalChange(disk: "B", inMemory: "B", baseline: "A"), .ignore)
    }

    func testCleanExternalChangeReloads() {
        // disk changed to "B"; in-memory ("A") hasn't diverged from the
        // baseline ("A") — safe to adopt the new disk content silently.
        XCTAssertEqual(classifyExternalChange(disk: "B", inMemory: "A", baseline: "A"), .reload)
    }

    func testDirtyExternalChangeConflicts() {
        // disk changed to "C"; in-memory ("B") has its own unsaved edit away
        // from the baseline ("A") — no automatic winner.
        XCTAssertEqual(classifyExternalChange(disk: "C", inMemory: "B", baseline: "A"), .conflict)
    }

    func testNoopIgnored() {
        XCTAssertEqual(classifyExternalChange(disk: "A", inMemory: "A", baseline: "A"), .ignore)
    }
}
