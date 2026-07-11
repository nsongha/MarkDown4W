import AppKit
import Combine

/// Per-window authority over "did this file change on disk out from under
/// us, and if so what do we do about it."
///
/// One variable — `baselineText`, the text we last know agrees with disk —
/// unifies three otherwise-separate concerns: suppressing our own writes
/// (they read back as `disk == inMemory`, i.e. `.ignore`), telling a clean
/// reload apart from a real conflict (`classifyExternalChange`), and the
/// close-time clobber guard (`persistOnClose`).
///
/// Deliberately free of WebKit/SwiftUI imports so it stays a plain,
/// unit-test-friendly `ObservableObject`: everything it needs from the view
/// layer — the live document text, whether raw mode is showing, how to push
/// a reload into the view, how to read/drive the rendered webview's scroll
/// position — arrives through closures `ContentView` wires up once in
/// `.onAppear`, rather than the controller importing `WebViewProxy` or
/// knowing about `ContentView.ViewMode`. AppKit is still needed directly
/// (not injected) for `NSDocument`/`NSWindow`, which are the actual objects
/// this controller's job is defined in terms of.
final class ExternalChangeController: ObservableObject {
    /// Non-modal banner state; `nil` when no conflict is showing.
    struct Conflict: Equatable {
        var diskText: String
    }

    @Published private(set) var conflict: Conflict?

    /// The last text known to agree with disk. Updated at: initial resolve
    /// (`retarget`), every `.ignore`, a silent reload, both conflict
    /// resolutions, and a close-time persist.
    private(set) var baselineText: String = ""

    /// Held weakly — `ContentView`'s window/DocumentGroup owns the real
    /// lifetime; the controller never keeps a document alive past its
    /// window closing.
    private(set) weak var document: NSDocument?
    private(set) var url: URL?

    /// Set once a debounced `Snapshot(exists:false)` fires and no recreate
    /// has followed yet. While true we hold the in-memory buffer untouched
    /// and stay silent — no wipe, no banner — since a maybe-transient
    /// disappearance (some editors delete-then-rewrite) isn't a conflict.
    private(set) var fileVanished = false

    private var monitor: FileChangeMonitor?

    // MARK: - Injected by ContentView.onAppear

    /// The live in-memory document text.
    var currentText: () -> String = { "" }
    /// Flush any pending debounced edit (the raw editor's 1s commit) so a
    /// classification judges the *latest* keystrokes, not a stale snapshot.
    var beforeClassify: () -> Void = {}
    /// Push new text into the bound document. Only sets the text — the
    /// controller clears the document's change count itself right after
    /// calling this, so the view layer doesn't need an `NSDocument` handle.
    var applyReload: (String) -> Void = { _ in }
    /// Whether the raw editor (rather than the rendered preview) is showing.
    var isRaw: () -> Bool = { false }
    /// Read back the rendered view's topmost visible source line.
    var topSourceLine: (@escaping (Int) -> Void) -> Void = { completion in completion(0) }
    /// Scroll the rendered view to a source line.
    var scrollToSourceLine: (Int) -> Void = { _ in }

    deinit {
        monitor?.stop()
    }

    /// (Re)target the controller at `url`/`document`. Idempotent — safe to
    /// call from `FileWatchConfigurator` on every SwiftUI update — so only an
    /// actual URL change (the first resolve, or a Save As/Duplicate) restarts
    /// the monitor.
    func retarget(url newURL: URL, document newDocument: NSDocument?) {
        document = newDocument
        guard newURL != url else { return }
        url = newURL
        monitor?.stop()
        // The document was just loaded from disk (or just Save-As'd, which
        // writes this same text out), so in-memory and disk agree at this
        // instant by construction — that's the baseline.
        baselineText = currentText()
        fileVanished = false
        let m = FileChangeMonitor(url: newURL) { [weak self] snapshot in
            self?.handle(snapshot)
        }
        monitor = m
        m.start()
    }

    /// Stop the monitor without waiting for `deinit` — used by
    /// `FileWatchConfigurator` on `NSWindow.willCloseNotification` for a
    /// prompt stop, since a SwiftUI `@StateObject`'s deinit timing on window
    /// close isn't guaranteed to be immediate.
    func stopMonitoring() {
        monitor?.stop()
    }

    // MARK: - Decision flow

    private func handle(_ snapshot: FileChangeMonitor.Snapshot) {
        // Drop stale deliveries. `FileChangeMonitor.stop()` hops through its
        // private queue, so an emit already executing there when `retarget`
        // stopped the old monitor can still arrive here afterwards — bytes
        // from the OLD url that must not be classified against the NEW
        // file's baseline (a match would silently reload the wrong file's
        // content into this window).
        guard snapshot.url == url else { return }
        beforeClassify()
        guard snapshot.exists, let disk = snapshot.text else {
            // Hold the buffer, no wipe, no banner. If the file reappears the
            // next Snapshot resolves normally against the still-current
            // baseline.
            fileVanished = true
            return
        }
        fileVanished = false
        switch classifyExternalChange(disk: disk, inMemory: currentText(), baseline: baselineText) {
        case .ignore:
            baselineText = disk
            if let c = conflict, c.diskText == currentText() { dismissConflict() }
        case .reload:
            silentReload(disk)
        case .conflict:
            presentOrUpdateConflict(disk)
        }
    }

    // MARK: - Silent reload

    func silentReload(_ disk: String) {
        if !isRaw() {
            topSourceLine { [weak self] line in
                guard let self else { return }
                self.performReload(disk)
                DispatchQueue.main.async { self.scrollToSourceLine(line) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    self.scrollToSourceLine(line)
                }
            }
        } else {
            // Raw mode feeds the webview `frozenMarkdown`, never `document.text`
            // directly (see ContentView), so pushing the reload here triggers
            // no hidden re-render; RawEditorView.updateNSView adopts the new
            // string on its own next pass (it isn't the editing session, so
            // `didEditThisSession` never gets set), and the eventual flip back
            // to rendered pushes fresh content since `frozenMarkdown` is
            // untouched by a reload.
            performReload(disk)
        }
    }

    /// Push the reload and clear the document's change count so the reload
    /// itself is never mistaken for an unsaved edit. Cleared twice: once
    /// synchronously, and once a runloop tick later, because the `@Binding`
    /// write `applyReload` performs round-trips through SwiftUI/DocumentGroup
    /// asynchronously and can re-mark the document dirty after the first
    /// clear.
    ///
    /// `baselineText` advances HERE, right after `applyReload`, so baseline
    /// and in-memory move together. The rendered branch of `silentReload`
    /// reaches this only inside an async `topSourceLine` completion —
    /// advancing the baseline back at the call site would open a gap where
    /// (a) an edit landing meanwhile (e.g. a checkbox toggle) gets silently
    /// overwritten by the late `applyReload` without ever being classified
    /// as a divergence, and (b) a second external change classifies against
    /// the not-yet-reloaded in-memory text and raises a false conflict.
    private func performReload(_ text: String) {
        applyReload(text)
        baselineText = text
        document?.updateChangeCount(.changeCleared)
        DispatchQueue.main.async { [weak self] in
            self?.document?.updateChangeCount(.changeCleared)
        }
    }

    // MARK: - Conflict banner

    private func presentOrUpdateConflict(_ disk: String) {
        // Another external change can land while the banner is already
        // showing; refresh against it, and auto-dismiss if it now happens to
        // match what's already on screen.
        if disk == currentText() {
            dismissConflict()
            return
        }
        conflict = Conflict(diskText: disk)
    }

    func dismissConflict() {
        conflict = nil
    }

    func resolveLoadFromDisk() {
        let disk = conflict?.diskText ?? currentText()
        silentReload(disk)
        dismissConflict()
    }

    func resolveKeepMine() {
        guard let url else { return }
        let text = currentText()
        try? Data(text.utf8).write(to: url, options: .atomic)
        baselineText = text
        document?.updateChangeCount(.changeCleared)
        dismissConflict()
    }

    // MARK: - Close-time persist guard

    /// Called by `RawEditorView.Coordinator.persistOnCloseIfNeeded`, gated
    /// there on `didEditThisSession` so an untouched (possibly non-UTF-8)
    /// document is never rewritten from a lossy decode.
    func persistOnClose(currentText current: String, window: NSWindow) {
        guard let url = url ?? window.representedURL else { return }
        let onDisk = try? String(contentsOf: url, encoding: .utf8)
        if onDisk == current { return }
        if onDisk == nil || onDisk == baselineText {
            try? Data(current.utf8).write(to: url, options: .atomic)
            document?.updateChangeCount(.changeCleared)
            baselineText = current
        } else {
            // A third party changed disk since our last sync AND we have
            // unsaved edits of our own. Close is synchronous — no dialog is
            // possible here — so neither side is ever clobbered: the user's
            // edits go to a recovery file, and disk is left exactly as the
            // third party left it.
            writeRecoveryFile(current, originalURL: url)
            NSLog("MarkDown4W: external change at close for %@ — kept disk, saved edits to recovery.",
                  url.path)
        }
    }

    private func writeRecoveryFile(_ text: String, originalURL: URL) {
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let dir = support.appendingPathComponent("MarkDown4W/Recovered", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            NSLog("MarkDown4W: could not create recovery directory: %@", String(describing: error))
            return
        }
        let basename = originalURL.deletingPathExtension().lastPathComponent
        let ext = originalURL.pathExtension.isEmpty ? "md" : originalURL.pathExtension
        let stamp = Self.recoveryTimestampFormatter.string(from: Date())
        let dest = dir.appendingPathComponent("\(basename)-\(stamp).\(ext)")
        do {
            try Data(text.utf8).write(to: dest, options: .atomic)
        } catch {
            NSLog("MarkDown4W: failed to write recovery file %@: %@", dest.path, String(describing: error))
        }
    }

    /// ISO8601-ish but filesystem-safe (no colons) timestamp for recovery
    /// filenames, e.g. "note-2026-07-11T153045.md".
    private static let recoveryTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        return f
    }()
}
