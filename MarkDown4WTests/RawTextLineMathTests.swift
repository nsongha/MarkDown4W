import XCTest
@testable import MarkDown4W

final class RawTextLineMathTests: XCTestCase {
    let text = "line0\nline1\nline2\n"   // offsets: l0@0, l1@6, l2@12

    func testLineIndexForOffset() {
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 0, in: text), 0)
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 3, in: text), 0)
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 6, in: text), 1)
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 13, in: text), 2)
    }

    func testCharacterOffsetForLine() {
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 0, in: text), 0)
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 1, in: text), 6)
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 2, in: text), 12)
    }

    func testClampsOutOfRange() {
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 99, in: text), text.utf16.count)
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 999, in: text), 3)
    }

    /// Caret sitting exactly ON a newline character still belongs to the line
    /// that newline terminates (the `\n` hasn't been "passed" yet).
    func testOffsetExactlyAtNewlineStaysOnCurrentLine() {
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 5, in: text), 0)   // on l0's \n
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 11, in: text), 1)  // on l1's \n
    }

    func testEmptyString() {
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 0, in: ""), 0)
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 0, in: ""), 0)
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 5, in: ""), 0)
    }

    func testTextWithoutTrailingNewline() {
        let t = "alpha\nbeta"  // no trailing \n
        XCTAssertEqual(RawTextLineMath.lineIndex(forCharacterOffset: 10, in: t), 1)  // end of "beta"
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 1, in: t), 6)
        XCTAssertEqual(RawTextLineMath.characterOffset(forLineIndex: 2, in: t), t.utf16.count)  // clamps
    }
}
