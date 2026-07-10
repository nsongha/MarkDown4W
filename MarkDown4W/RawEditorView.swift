import SwiftUI
import AppKit

/// Native plain-text editor for the raw markdown source. No rich text, no
/// formatting UI. Edits commit to the bound `text` on a debounce so we never
/// write on every keystroke; `flushPendingCommit()` forces a commit at flip /
/// blur / close boundaries.
struct RawEditorView: NSViewRepresentable {
    @Binding var text: String
    let theme: String
    let codeFontSizePx: Int
    /// The rendered view's body-font key ("system"/"newyork"/"georgia"/
    /// "helvetica") — used to mirror its column width (76ch of THAT font), so
    /// both surfaces share the same left margin at any window size.
    let bodyFont: String
    /// Per-window controller; `makeNSView` registers this view's coordinator on
    /// it so the toggle path can flush pending edits (and Task 11 can sync
    /// scroll position) across the `NSViewRepresentable` boundary.
    let controller: EditorModeController

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.allowsUndo = true
        // Horizontal inset is dynamic — a centered column mirroring the
        // rendered view's reading measure (see updateHorizontalInset).
        tv.textContainerInset = NSSize(width: 48, height: 16)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        // Start off stage: mode is always .rendered at window open, and a
        // transparent-but-present text view would register cursor rects that
        // flicker-fight the webview (see setSurfaceHidden). ContentView
        // unhides this surface when flipping to raw.
        scroll.isHidden = true
        // Native find: Task 12 routes ⌘F/⌘G/⇧⌘G here (instead of the custom
        // find bar) whenever the raw editor is showing.
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        context.coordinator.textView = tv
        controller.rawCoordinator = context.coordinator
        // Keep the editor's text in a centered column like the rendered view
        // (76ch measure, ≥48px side margins): recompute the symmetric inset on
        // every resize instead of hugging the window edge.
        scroll.postsFrameChangedNotifications = true
        context.coordinator.maxMeasure = Self.renderedColumnMeasure(bodyFont: bodyFont,
                                                                    sizePx: codeFontSizePx)
        context.coordinator.installInsetObserver(for: scroll)
        context.coordinator.updateHorizontalInset(tv, in: scroll)
        applyTheme(tv, scroll)
        tv.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        // Adopt external text changes (e.g. document reload) without stomping the
        // caret while the user is typing into this same view.
        if tv.string != text && !context.coordinator.isEditing {
            let sel = tv.selectedRange()
            tv.string = text
            tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
        }
        // Body font / size may have changed in settings — keep the mirrored
        // column measure (and thus the shared left margin) in step.
        context.coordinator.maxMeasure = Self.renderedColumnMeasure(bodyFont: bodyFont,
                                                                    sizePx: codeFontSizePx)
        context.coordinator.updateHorizontalInset(tv, in: scroll)
        applyTheme(tv, scroll)
    }

    /// Width of the rendered view's reading column: CSS `max-width: 76ch`,
    /// where `ch` is the width of "0" in the body font at the current size.
    /// Measuring the real font keeps both surfaces' margins identical for any
    /// font/size the user picks (a fixed constant drifts — New York's digits
    /// are wider than SF's).
    static func renderedColumnMeasure(bodyFont: String, sizePx: Int) -> CGFloat {
        let size = CGFloat(sizePx)
        let font: NSFont
        switch bodyFont {
        case "newyork":
            if let desc = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif),
               let serif = NSFont(descriptor: desc, size: size) {
                font = serif
            } else {
                font = .systemFont(ofSize: size)
            }
        case "georgia":
            font = NSFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
        case "helvetica":
            font = NSFont(name: "Helvetica Neue", size: size) ?? .systemFont(ofSize: size)
        default:
            font = .systemFont(ofSize: size)
        }
        let zeroWidth = NSAttributedString(string: "0", attributes: [.font: font]).size().width
        return zeroWidth * 76
    }

    private func applyTheme(_ tv: NSTextView, _ scroll: NSScrollView) {
        let palette = RawEditorPalette.forTheme(theme)
        tv.backgroundColor = palette.background
        tv.textColor = palette.text
        tv.insertionPointColor = palette.caret
        scroll.backgroundColor = palette.background
        scroll.scrollerKnobStyle = theme == "dark" ? .light : .dark
        tv.font = NSFont.monospacedSystemFont(ofSize: CGFloat(codeFontSizePx), weight: .regular)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let text: Binding<String>
        private let commitDebouncer = Debouncer(delay: 1.0)
        weak var textView: NSTextView? {
            didSet { installBoundaryObserversIfNeeded() }
        }
        var isEditing = false
        /// True once the user has actually typed in this window. Gates the
        /// close-time persist: an untouched document must NEVER be rewritten —
        /// files with non-UTF-8 bytes are opened via a lossy decode, and writing
        /// that decode back would corrupt the original bytes.
        private var didEditThisSession = false

        /// Block-based observer tokens for the three flush boundaries (window
        /// resigns key, app resigns active, window closes). Torn down in
        /// `deinit` — see `removeBoundaryObservers()`.
        private var boundaryObservers: [NSObjectProtocol] = []

        init(text: Binding<String>) { self.text = text }

        deinit {
            removeBoundaryObservers()
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            isEditing = true
            didEditThisSession = true
            let snapshot = tv.string
            commitDebouncer.call { [weak self] in
                self?.text.wrappedValue = snapshot
                self?.isEditing = false
            }
        }

        /// Force any pending edit into the binding now (flip / blur / close).
        func flushPendingCommit() {
            if let tv = textView { text.wrappedValue = tv.string }
            commitDebouncer.flush()
            isEditing = false
        }

        /// Make the text view first responder so keystrokes (and ⌘Z/⇧⌘Z via the
        /// responder chain's undoManager) reach it. Called by `ContentView` when
        /// the raw surface becomes visible — both surfaces stay mounted under the
        /// ZStack, so SwiftUI no longer auto-focuses a freshly-inserted editor.
        func focusEditor() {
            guard let tv = textView else { return }
            tv.window?.makeFirstResponder(tv)
        }

        /// Truly hide/show the editor (AppKit `isHidden`, not SwiftUI opacity).
        /// A transparent-but-present NSTextView still registers cursor rects and
        /// tracking areas, which fight the webview's cursor (arrow ⟷ I-beam
        /// flicker). Layout keeps working while hidden, so pre-positioning via
        /// `scroll(toLineIndex:)` before the reveal is fine.
        func setSurfaceHidden(_ hidden: Bool) {
            textView?.enclosingScrollView?.isHidden = hidden
        }

        /// Registers the boundary-flush observers once the text view (and thus
        /// its eventual window) is known. `textView` is nil at `makeNSView`
        /// construction time and the view isn't in a window yet, so we can't
        /// scope `NSWindow` notifications to a specific window object up front.
        /// Instead we observe with `object: nil` (all windows/app-wide) and
        /// filter by identity (`notification.object === textView?.window`) —
        /// the simplest reliable option available from a plain
        /// `NSTextViewDelegate` coordinator with no `viewDidMoveToWindow` hook
        /// to hang a just-in-time, window-scoped registration off of. The
        /// filter re-reads `textView?.window` at notification time, so it
        /// stays correct even though the window didn't exist when we
        /// subscribed.
        ///
        /// All three notifications (`NSWindow.didResignKeyNotification`,
        /// `NSApplication.willResignActiveNotification`,
        /// `NSWindow.willCloseNotification`) are posted on the main thread by
        /// AppKit, matching `Debouncer`'s main-thread-only contract
        /// (`call`/`flush` assert `Thread.isMainThread`), so no dispatch hop
        /// is needed before calling `flushPendingCommit()`.
        private func installBoundaryObserversIfNeeded() {
            guard boundaryObservers.isEmpty, textView != nil else { return }
            let center = NotificationCenter.default

            let resignKey = center.addObserver(forName: NSWindow.didResignKeyNotification,
                                                object: nil, queue: .main) { [weak self] note in
                guard let self, note.object as AnyObject? === self.textView?.window else { return }
                self.flushPendingCommit()
            }
            let resignActive = center.addObserver(forName: NSApplication.willResignActiveNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
                self?.flushPendingCommit()
            }
            let willClose = center.addObserver(forName: NSWindow.willCloseNotification,
                                                object: nil, queue: .main) { [weak self] note in
                guard let self, let window = note.object as? NSWindow,
                      window === self.textView?.window else { return }
                self.flushPendingCommit()
                self.persistOnCloseIfNeeded(window: window)
            }
            // ⌘Q inside the debounce window: on app termination the pending
            // asyncAfter commit never runs, the document still looks clean to
            // the terminate review, and per-window willClose isn't reliably
            // posted — so the last ~1s of typing would be lost. Persist
            // directly here, same gated path as window close.
            let willTerminate = center.addObserver(forName: NSApplication.willTerminateNotification,
                                                    object: nil, queue: .main) { [weak self] _ in
                guard let self, let window = self.textView?.window else { return }
                self.flushPendingCommit()
                self.persistOnCloseIfNeeded(window: window)
            }
            boundaryObservers = [resignKey, resignActive, willClose, willTerminate]
        }

        /// Guarantee the latest keystrokes are on disk before this window's
        /// document tears down (B3 — data loss on an immediate ⌘W).
        ///
        /// Why the ordinary autosave path misses the edit: keystrokes commit to
        /// the SwiftUI `@Binding` on a 1s debounce, and only *that* write marks
        /// the DocumentGroup-backing `NSDocument` dirty. A ⌘W (or close-button)
        /// close runs `NSDocument.canClose` — which is where autosave-in-place
        /// happens — *before* `willCloseNotification` fires. If the user closes
        /// inside the debounce window the document still looks clean at
        /// `canClose`, so AppKit closes it without saving; by the time this
        /// notification arrives the save decision is already past. Flushing the
        /// binding here (done by the caller) fixes the in-memory model but is
        /// too late for the automatic disk write.
        ///
        /// So we persist synchronously and directly. This runs on the main
        /// thread during `-[NSWindow close]`, while the window still knows its
        /// document's URL and the file is still reachable, and it completes
        /// before the run loop returns — no async save that could be cut short
        /// by deallocation, and no user-visible dialog.
        ///
        /// The target URL is taken from the backing `NSDocument` when reachable,
        /// else from `window.representedURL` — which AppKit sets on every
        /// document window (it drives the title-bar proxy icon) independently of
        /// SwiftUI's private window-controller wiring, so the fix still lands
        /// even if that private plumbing changes. The `NSDocument` is only
        /// needed to clear the change count, so it stays optional.
        ///
        /// Correctness / no double-save: we compare the current editor text
        /// against what is on disk and write only when they differ, so an
        /// already-saved document is untouched. When we do write, we write the
        /// exact current text atomically and clear the change count so the
        /// backing `NSDocument` won't also flush stale content on the way out.
        /// Any residual write from the normal path would be byte-identical
        /// (the binding was just flushed to this same text), so there is no
        /// interleaving that can corrupt the file.
        private func persistOnCloseIfNeeded(window: NSWindow) {
            guard let tv = textView else { return }
            // Only ever write if the user actually edited in this window.
            // Without this gate, closing an untouched non-UTF-8 file would
            // rewrite it from the lossy decode and corrupt the original bytes.
            guard didEditThisSession else { return }
            let doc = window.windowController?.document as? NSDocument
            guard let url = doc?.fileURL ?? window.representedURL else { return }
            let current = tv.string
            // Skip the write when disk already matches (the common case: the
            // debounce or an earlier flush already persisted this text).
            if let onDisk = try? String(contentsOf: url, encoding: .utf8),
               onDisk == current { return }
            do {
                try Data(current.utf8).write(to: url, options: .atomic)
                doc?.updateChangeCount(.changeCleared)
            } catch {
                // If the direct write fails there is no remaining save path
                // (canClose is already past) — log so the failure is diagnosable.
                NSLog("MarkDown4W: close-time persist failed for %@: %@",
                      url.path, String(describing: error))
            }
        }

        private func removeBoundaryObservers() {
            let center = NotificationCenter.default
            boundaryObservers.forEach { center.removeObserver($0) }
            boundaryObservers.removeAll()
        }

        /// The rendered column's measure (76ch of the body font) — kept current
        /// by makeNSView/updateNSView so margins track font/size changes.
        var maxMeasure: CGFloat = 650

        /// Re-center the text column whenever the scroll view resizes, so the
        /// raw editor keeps the same reading measure as the rendered view
        /// (which is a centered `max-width: 76ch` column with ≥48px margins).
        func installInsetObserver(for scroll: NSScrollView) {
            let token = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scroll, queue: .main) { [weak self, weak scroll] _ in
                guard let self, let tv = self.textView, let scroll else { return }
                self.updateHorizontalInset(tv, in: scroll)
            }
            boundaryObservers.append(token)
        }

        /// Mirror the rendered view's centered column: symmetric side inset of
        /// `(width - measure) / 2`, clamped to ≥48px (the CSS side padding).
        func updateHorizontalInset(_ tv: NSTextView, in scroll: NSScrollView) {
            let width = scroll.contentSize.width
            let inset = max(48, (width - maxMeasure) / 2)
            if abs(tv.textContainerInset.width - inset) > 0.5 {
                tv.textContainerInset = NSSize(width: inset, height: tv.textContainerInset.height)
            }
        }

        /// Drive the raw editor's native find bar directly (Task 12). There is
        /// no Find menu item in this app (see `MarkDown4WApp`'s
        /// `CommandGroup(replacing: .textEditing)`), so a bare ⌘F key event
        /// never reaches `performTextFinderAction:` through the normal
        /// menu-key-equivalent path — `ShortcutMonitor` calls this directly
        /// instead. `performTextFinderAction(_:)` reads `sender.tag` for the
        /// `NSTextFinder.Action`, so a throwaway `NSMenuItem` carries it.
        func performFind(_ action: NSTextFinder.Action) {
            guard let tv = textView else { return }
            let item = NSMenuItem()
            item.tag = action.rawValue
            tv.performTextFinderAction(item)
        }

        func topVisibleLineIndex() -> Int {
            guard let tv = textView, let lm = tv.layoutManager, let container = tv.textContainer,
                  let scroll = tv.enclosingScrollView else { return 0 }
            let visibleRect = scroll.contentView.bounds
            let glyphRange = lm.glyphRange(forBoundingRect: visibleRect, in: container)
            let charIndex = lm.characterIndexForGlyph(at: glyphRange.location)
            return RawTextLineMath.lineIndex(forCharacterOffset: charIndex, in: tv.string)
        }

        func scroll(toLineIndex line: Int) {
            guard let tv = textView, let lm = tv.layoutManager, tv.textContainer != nil,
                  let scroll = tv.enclosingScrollView else { return }
            let offset = RawTextLineMath.characterOffset(forLineIndex: line, in: tv.string)
            let glyphIndex = lm.glyphIndexForCharacter(at: min(offset, (tv.string as NSString).length))
            let rect = lm.lineFragmentRect(forGlyphAt: min(glyphIndex, max(0, lm.numberOfGlyphs - 1)),
                                           effectiveRange: nil)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: rect.minY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

/// Raw-editor colors per theme (subtle contrast vs the rendered page bg).
enum RawEditorPalette {
    static func forTheme(_ theme: String) -> (background: NSColor, text: NSColor, caret: NSColor) {
        switch theme {
        case "dark":
            return (NSColor(srgbRed: 0x26/255, green: 0x26/255, blue: 0x26/255, alpha: 1),
                    NSColor(srgbRed: 0xe6/255, green: 0xe6/255, blue: 0xe6/255, alpha: 1),
                    NSColor(srgbRed: 0xe6/255, green: 0xe6/255, blue: 0xe6/255, alpha: 1))
        case "sepia":
            return (NSColor(srgbRed: 0xec/255, green: 0xe1/255, blue: 0xc8/255, alpha: 1),
                    NSColor(srgbRed: 0x3a/255, green: 0x33/255, blue: 0x25/255, alpha: 1),
                    NSColor(srgbRed: 0x3a/255, green: 0x33/255, blue: 0x25/255, alpha: 1))
        default: // light
            return (NSColor(srgbRed: 0xef/255, green: 0xee/255, blue: 0xe9/255, alpha: 1),
                    NSColor(srgbRed: 0x1c/255, green: 0x1c/255, blue: 0x1c/255, alpha: 1),
                    NSColor(srgbRed: 0x1c/255, green: 0x1c/255, blue: 0x1c/255, alpha: 1))
        }
    }
}
