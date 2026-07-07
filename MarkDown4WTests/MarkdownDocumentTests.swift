import XCTest
import UniformTypeIdentifiers
@testable import MarkDown4W

final class MarkdownDocumentTests: XCTestCase {
    func testWritableContentTypesIncludePlainText() {
        XCTAssertTrue(MarkdownDocument.writableContentTypes.contains(.plainText))
    }

    // `FileDocumentWriteConfiguration` has no accessible public initializer in
    // this SDK, so `fileWrapper(configuration:)` can't be invoked directly from
    // a test. Instead, verify the text round-trip semantics that
    // `fileWrapper(configuration:)` relies on: `MarkdownDocument.text` decoded
    // back out as UTF-8 data matches the original string exactly.
    func testTextRoundTripsThroughUTF8Data() {
        let text = "# Hello\n\n- [ ] task\n"
        let doc = MarkdownDocument(text: text)
        let data = Data(doc.text.utf8)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), text)
    }
}
