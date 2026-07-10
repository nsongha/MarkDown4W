import XCTest
import AppKit
@testable import MarkDown4W

final class KeyboardShortcutsTests: XCTestCase {
    func testToggleEditDefaultIsCommandSlash() {
        let s = ShortcutAction.toggleEdit.defaultShortcut
        XCTAssertEqual(s.key, "/")
        XCTAssertTrue(s.modifiers.contains(.command))
        XCTAssertFalse(s.modifiers.contains(.shift))
    }

    func testQuickPreviewDefaultIsOptionTab() {
        let s = ShortcutAction.quickPreview.defaultShortcut
        XCTAssertEqual(s.key, "\t")
        XCTAssertTrue(s.modifiers.contains(.option))
    }

    func testAllActionsHaveValidDefaults() {
        for action in ShortcutAction.allCases {
            XCTAssertTrue(action.defaultShortcut.isValid, "\(action.rawValue) default invalid")
        }
    }
}
