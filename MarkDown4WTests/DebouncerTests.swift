import XCTest
@testable import MarkDown4W

final class DebouncerTests: XCTestCase {
    func testRapidCallsCoalesceToOne() {
        let d = Debouncer(delay: 0.05)
        var count = 0
        for _ in 0..<5 { d.call { count += 1 } }
        let exp = expectation(description: "fires once")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            XCTAssertEqual(count, 1)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 1.0)
    }

    func testFlushRunsPendingImmediately() {
        let d = Debouncer(delay: 10)
        var ran = false
        d.call { ran = true }
        d.flush()
        XCTAssertTrue(ran)
    }
}
