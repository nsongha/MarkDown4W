import XCTest
@testable import MarkDown4W

final class FileChangeMonitorTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        // Unique subdir per test so parallel/rerun test invocations never
        // collide on the same path.
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("md4w-filewatch-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        super.tearDown()
    }

    private func fileURL(_ name: String = "note.md") -> URL {
        tempDir.appendingPathComponent(name)
    }

    // MARK: - Plain in-place overwrite

    func testPlainOverwriteFires() {
        let url = fileURL()
        try! Data("one".utf8).write(to: url)

        var received: FileChangeMonitor.Snapshot?
        let exp = expectation(description: "snapshot fires")
        let monitor = FileChangeMonitor(url: url, debounce: 0.1) { snapshot in
            received = snapshot
            exp.fulfill()
        }
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            // Direct write (no `.atomic`): open/truncate/write in place on the
            // same inode — triggers `.write`/`.extend`, not `.delete`/`.rename`.
            try? Data("two".utf8).write(to: url)
        }

        wait(for: [exp], timeout: 5.0)
        monitor.stop()

        XCTAssertEqual(received?.exists, true)
        XCTAssertEqual(received?.text, "two")
    }

    // MARK: - Atomic replace (write-sibling-then-rename)

    func testAtomicReplaceFires() {
        let url = fileURL()
        try! Data("one".utf8).write(to: url)

        var received: FileChangeMonitor.Snapshot?
        let exp = expectation(description: "snapshot fires after atomic replace")
        let monitor = FileChangeMonitor(url: url, debounce: 0.1) { snapshot in
            received = snapshot
            exp.fulfill()
        }
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            let sibling = self.fileURL("note-tmp.md")
            try? Data("two".utf8).write(to: sibling)
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: sibling)
        }

        wait(for: [exp], timeout: 5.0)
        monitor.stop()

        XCTAssertEqual(received?.exists, true)
        XCTAssertEqual(received?.text, "two")
    }

    // MARK: - Delete then recreate within the retry window

    func testDeleteThenRecreateFires() {
        let url = fileURL()
        try! Data("one".utf8).write(to: url)

        var received: FileChangeMonitor.Snapshot?
        let exp = expectation(description: "snapshot fires after delete+recreate")
        let monitor = FileChangeMonitor(url: url, debounce: 0.1) { snapshot in
            received = snapshot
            exp.fulfill()
        }
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            try? FileManager.default.removeItem(at: url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                try? Data("two".utf8).write(to: url)
            }
        }

        wait(for: [exp], timeout: 5.0)
        monitor.stop()

        XCTAssertEqual(received?.exists, true)
        XCTAssertEqual(received?.text, "two")
    }

    // MARK: - Delete, then recreate AFTER the fast-retry window (slow poll)

    func testDeleteThenSlowRecreateFires() {
        let url = fileURL()
        try! Data("one".utf8).write(to: url)

        var received: FileChangeMonitor.Snapshot?
        let exp = expectation(description: "snapshot fires after slow recreate")
        let monitor = FileChangeMonitor(url: url, debounce: 0.1) { snapshot in
            // The confirmed deletion legitimately emits Snapshot(exists:false)
            // first; this test is about the watcher NOT going permanently
            // dead afterwards, so wait for the exists:true snapshot that must
            // follow the recreate.
            guard snapshot.exists else { return }
            received = snapshot
            exp.fulfill()
        }
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            try? FileManager.default.removeItem(at: url)
            // Recreate well past the fast reopen retries (5 × ~0.06s), so
            // only the slow ~1s re-arm poll can pick it up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                try? Data("two".utf8).write(to: url)
            }
        }

        // Generous: 1.5s recreate delay + up to a full ~1s poll tick + the
        // debounce, with plenty of slack for slow CI — widen further rather
        // than delete this test if it ever proves flaky.
        wait(for: [exp], timeout: 10.0)
        monitor.stop()

        XCTAssertEqual(received?.exists, true)
        XCTAssertEqual(received?.text, "two")
    }

    // MARK: - Deleted, no recreate

    func testDeletedWithoutRecreateEmitsDeleted() {
        let url = fileURL()
        try! Data("one".utf8).write(to: url)

        var received: FileChangeMonitor.Snapshot?
        let exp = expectation(description: "deleted snapshot fires")
        let monitor = FileChangeMonitor(url: url, debounce: 0.1) { snapshot in
            received = snapshot
            exp.fulfill()
        }
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            try? FileManager.default.removeItem(at: url)
        }

        // No recreate follows — the monitor must exhaust its reopen retries
        // (5 tries, ~0.06s apart) and report the file as gone.
        wait(for: [exp], timeout: 5.0)
        monitor.stop()

        XCTAssertEqual(received?.exists, false)
        XCTAssertNil(received?.text)
    }

    // MARK: - Burst of rapid writes coalesces to one emission

    func testBurstDebouncesToOne() {
        let url = fileURL()
        try! Data("one".utf8).write(to: url)

        var callCount = 0
        var lastText: String?
        let monitor = FileChangeMonitor(url: url, debounce: 0.2) { snapshot in
            callCount += 1
            lastText = snapshot.text
        }
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            for i in 0..<5 {
                try? Data("burst-\(i)".utf8).write(to: url)
            }
        }

        // Generous settle wait past the debounce window before asserting —
        // widen further rather than delete this test if it ever proves flaky.
        let settle = expectation(description: "settle after debounce window")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { settle.fulfill() }
        wait(for: [settle], timeout: 5.0)
        monitor.stop()

        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(lastText, "burst-4")
    }

    // MARK: - Unreadable file: no crash, no spurious emission

    func testUnreadableFileNoCrash() throws {
        // chmod 000 does not block reads for euid 0 — on a root CI runner
        // the post-.attrib read would succeed and legitimately emit once.
        try XCTSkipIf(geteuid() == 0, "chmod 000 does not block root reads")
        let url = fileURL()
        try! Data("one".utf8).write(to: url)

        var callCount = 0
        let monitor = FileChangeMonitor(url: url, debounce: 0.1) { _ in callCount += 1 }
        monitor.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        }

        let settle = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { settle.fulfill() }
        wait(for: [settle], timeout: 5.0)
        monitor.stop()

        XCTAssertEqual(callCount, 0)

        // Restore permissions so tearDown can clean up the temp directory.
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }
}
