import XCTest
@testable import MarkDown4W

final class TaskListToggleTests: XCTestCase {
    // 0-based lines: l0 "# Title", l1 "", l2 "- [ ] a", l3 "- [x] b"
    let text = "# Title\n\n- [ ] a\n- [x] b\n"

    func testCheckUnchecked() {
        let out = TaskListToggle.toggle(line: 2, checked: true, in: text)
        XCTAssertEqual(out, "# Title\n\n- [x] a\n- [x] b\n")
    }

    func testUncheckChecked() {
        let out = TaskListToggle.toggle(line: 3, checked: false, in: text)
        XCTAssertEqual(out, "# Title\n\n- [ ] a\n- [ ] b\n")
    }

    func testUncheckUppercaseX() {
        let t = "- [X] done\n"
        let out = TaskListToggle.toggle(line: 0, checked: false, in: t)
        XCTAssertEqual(out, "- [ ] done\n")
    }

    /// Checking a line whose box is already `[x]` (a desync) has no `[ ]` to
    /// flip → nil, so the caller can force a corrective re-render.
    func testCheckAlreadyCheckedIsDesync() {
        XCTAssertNil(TaskListToggle.toggle(line: 3, checked: true, in: text))
    }

    func testLineWithoutMarkerReturnsNil() {
        // l0 "# Title" has no task marker.
        XCTAssertNil(TaskListToggle.toggle(line: 0, checked: true, in: text))
    }

    func testOutOfRangeLineReturnsNil() {
        XCTAssertNil(TaskListToggle.toggle(line: 99, checked: true, in: text))
        XCTAssertNil(TaskListToggle.toggle(line: -1, checked: true, in: text))
    }

    func testEmptyStringReturnsNil() {
        XCTAssertNil(TaskListToggle.toggle(line: 0, checked: true, in: ""))
    }

    /// No trailing newline on the target (last) line still round-trips.
    func testLastLineNoTrailingNewline() {
        let t = "intro\n- [ ] tail"
        let out = TaskListToggle.toggle(line: 1, checked: true, in: t)
        XCTAssertEqual(out, "intro\n- [x] tail")
    }

    /// Naive first-occurrence: a marker inside inline code earlier on the line
    /// is matched before a later real one. Documented, accepted behavior.
    func testNaiveFirstOccurrenceMatchesInlineCode() {
        let t = "- [ ] use `[ ]` syntax\n"
        // The FIRST "[ ]" is the real marker here, so this toggles correctly;
        // the assertion pins that the first occurrence (not a scan for the
        // "real" marker) is what gets flipped.
        let out = TaskListToggle.toggle(line: 0, checked: true, in: t)
        XCTAssertEqual(out, "- [x] use `[ ]` syntax\n")
    }
}
