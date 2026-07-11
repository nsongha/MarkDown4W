import Foundation
import Darwin

/// Watches a single file `URL` on disk for external changes and reports each
/// resolved change as a `Snapshot`, on the main queue.
///
/// Built on a `DispatchSource` vnode monitor over an `O_EVTONLY` file
/// descriptor rather than `FSEvents`/`NSFilePresenter` — this is a
/// single-file, no-daemon watch with the fewest moving parts, and
/// `O_EVTONLY` is documented to open purely for notifications, without
/// requiring (or granting) read/write access.
///
/// Two hazards drive most of the shape here:
/// - **Atomic saves swap the inode.** Almost every well-behaved writer
///   (this app's own autosave included) "saves" by writing a sibling file and
///   renaming it over the target. The open fd keeps pointing at the *old*
///   inode, which the rename orphaned — it will never fire another event.
///   A `.rename`/`.delete` on that fd means "the path now refers to
///   something else (or nothing)", so we disarm and reopen the *path* fresh.
/// - **A delete may be followed by a recreate**, sometimes tens or hundreds
///   of ms later (some tools delete-then-write rather than write-then-swap).
///   Re-open attempts are retried on a short backoff so the recreate is
///   still caught; only after several failures — with the path confirmed
///   still missing — do we report the file as gone. Even then we keep a slow
///   re-arm poll going, so a recreate seconds or minutes later (git
///   checkout, restore from Trash) is still noticed for the life of the
///   watch instead of the watcher going permanently dead.
///
/// All of the state below (`source`, `reopenTries`, `pendingEmit`,
/// `stopped`, `reportedDeleted`) is confined to `q`, a private serial queue:
/// every access — including `stop()`'s cancellation — happens inside a
/// closure dispatched onto `q`, so there is no locking and no cross-thread
/// read of the non-atomic references (a torn read of which would be UB).
/// The one place that touches them off-queue is `deinit`, which is race-free
/// for a different reason: every closure this class puts on `q` captures
/// `self` weakly, so once `deinit` is running nothing can strongify `self`
/// (that would require a nonzero retain count) and no queued work can be
/// concurrently mutating the state. `deinit` cannot route through `stop()`'s
/// queue hop anyway — by the time a `[weak self]` closure enqueued from
/// `deinit` ran, `self` would already be gone, the source would never be
/// cancelled, and the cancel handler's `close(fd)` would leak the descriptor.
final class FileChangeMonitor {
    /// One resolved read of the watched file, or a report that it's gone.
    struct Snapshot {
        /// The URL this monitor watches. `stop()` hops through `q`, so an
        /// emit already executing there can still deliver to main *after*
        /// the owner stopped this monitor and retargeted to a new file — the
        /// tag lets the owner drop such stale deliveries instead of
        /// classifying old-file bytes against a new-file baseline (see
        /// `ExternalChangeController.handle`).
        let url: URL
        /// Decoded file contents, or `nil` when `exists` is `false`.
        let text: String?
        /// `false` once reopen retries are exhausted and the path is
        /// confirmed missing (see `scheduleReopen`).
        let exists: Bool
        /// The file's modification date at read time, if available.
        let modDate: Date?
    }

    private let url: URL
    private let debounce: TimeInterval
    private let onEvent: (Snapshot) -> Void

    private let q = DispatchQueue(label: "md4w.filewatch", qos: .utility)

    // MARK: State — touched only from closures running on `q` (plus `deinit`;
    // see the class comment for why that's race-free).
    private var source: DispatchSourceFileSystemObject?
    private var reopenTries = 0
    private var pendingEmit: DispatchWorkItem?
    private var stopped = true
    /// True once a `Snapshot(exists:false)` has been delivered for the
    /// current disappearance, so the slow re-arm poll doesn't repeat it every
    /// tick. Reset on the next successful `arm()`.
    private var reportedDeleted = false

    /// Fast reopen attempts, spaced `reopenDelay` apart, covering a
    /// realistic delete-then-recreate gap before the file is declared gone.
    private static let maxReopenTries = 5
    private static let reopenDelay: TimeInterval = 0.06
    /// After the file is declared gone, keep probing the path at this slower
    /// cadence — cheap (one failed `open` per tick) and it means a recreate
    /// arbitrarily later still re-arms the watch.
    private static let slowReopenDelay: TimeInterval = 1.0

    /// - Parameters:
    ///   - debounce: how long to wait, after the last raw filesystem event,
    ///     before reading the file and emitting a `Snapshot`. Coalesces
    ///     bursts (a formatter rewriting the file twice, etc.) into one read.
    ///   - onEvent: delivered on the main queue.
    init(url: URL, debounce: TimeInterval = 0.3, onEvent: @escaping (Snapshot) -> Void) {
        self.url = url
        self.debounce = debounce
        self.onEvent = onEvent
    }

    deinit {
        pendingEmit?.cancel()
        source?.cancel()
    }

    /// Begin watching. Call once; retargeting to a different URL is done by
    /// replacing the monitor instance (see `ExternalChangeController.retarget`),
    /// not by re-pointing this one.
    func start() {
        q.async { [weak self] in
            guard let self else { return }
            self.stopped = false
            self.reopenTries = 0
            self.arm()
        }
    }

    /// Stop watching. Hops onto `q` so the cancellation reads
    /// `pendingEmit`/`source` on the same queue that mutates them — reading
    /// those non-atomic references from the caller's thread would race
    /// `arm()`/`disarm()`/`scheduleEmit()`. An emit that is *already
    /// executing* on `q` when this is called can still deliver one stale
    /// snapshot to main afterwards; the owner filters those by
    /// `Snapshot.url` (and `stopped` blocks everything enqueued later).
    func stop() {
        q.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.pendingEmit?.cancel()
            self.pendingEmit = nil
            self.source?.cancel()
            self.source = nil
        }
    }

    // MARK: - Private — everything below runs on `q`.

    private func arm() {
        guard !stopped else { return }
        // If this attempt follows one or more failed reopens, the file may
        // already hold content written while nothing was watching it (a
        // delete+recreate can finish entirely inside the reopen backoff
        // window, with no event ever reaching a fd that didn't exist yet at
        // the time). Treat a successful reopen after such a gap as itself a
        // change worth reading.
        let resumingAfterGap = reopenTries > 0

        let opened = open(url.path, O_EVTONLY)
        guard opened >= 0 else {
            scheduleReopen()
            return
        }
        reopenTries = 0
        reportedDeleted = false

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: opened,
            eventMask: [.write, .extend, .delete, .rename, .attrib, .link, .revoke],
            queue: q)
        src.setEventHandler { [weak self] in
            guard let self, let live = self.source else { return }
            let flags = live.data
            // The fd now watches a dead vnode (unlinked, or swapped out from
            // under it by a rename) — reopen the path so we keep watching
            // whatever lives there next.
            if flags.contains(.delete) || flags.contains(.rename) || flags.contains(.revoke) {
                self.disarm()
                self.scheduleReopen()
            }
            self.scheduleEmit()
        }
        src.setCancelHandler {
            close(opened)
        }
        source = src
        src.resume()

        if resumingAfterGap {
            scheduleEmit()
        }
    }

    private func disarm() {
        source?.cancel()
        source = nil
    }

    private func scheduleReopen() {
        guard !stopped else { return }
        reopenTries += 1
        if reopenTries > Self.maxReopenTries {
            // Fast retries exhausted. If the path is confirmed missing right
            // now (not just mid-replace) report the file as gone — once per
            // disappearance — but do NOT give up the watch: drop to a slow
            // poll so a recreate seconds or minutes later (git checkout,
            // restore from Trash) still re-arms and emits, instead of the
            // watcher staying permanently dead for the life of the window.
            if !reportedDeleted && !FileManager.default.fileExists(atPath: url.path) {
                reportedDeleted = true
                emitDeleted()
            }
            q.asyncAfter(deadline: .now() + Self.slowReopenDelay) { [weak self] in self?.arm() }
            return
        }
        q.asyncAfter(deadline: .now() + Self.reopenDelay) { [weak self] in self?.arm() }
    }

    private func scheduleEmit() {
        pendingEmit?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.emitCurrentState() }
        pendingEmit = work
        q.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func emitCurrentState() {
        guard !stopped else { return }
        // Unreadable — permissions, or genuinely gone at this exact instant
        // — emit nothing. A confirmed deletion is reported separately, once
        // reopen retries are exhausted (`scheduleReopen`), so an in-flight
        // atomic replace or delete+recreate that resolves before this read
        // fires never gets misreported as vanished.
        guard let data = try? Data(contentsOf: url) else { return }
        let text = MarkdownDocument.decode(data)
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        deliver(Snapshot(url: url, text: text, exists: true,
                         modDate: values?.contentModificationDate))
    }

    private func emitDeleted() {
        guard !stopped else { return }
        deliver(Snapshot(url: url, text: nil, exists: false, modDate: nil))
    }

    private func deliver(_ snapshot: Snapshot) {
        let onEvent = self.onEvent
        DispatchQueue.main.async { onEvent(snapshot) }
    }
}
