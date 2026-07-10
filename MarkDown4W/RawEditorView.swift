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
        tv.textContainerInset = NSSize(width: 16, height: 16)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        // Native find: Task 12 routes ⌘F/⌘G/⇧⌘G here (instead of the custom
        // find bar) whenever the raw editor is showing.
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        context.coordinator.textView = tv
        controller.rawCoordinator = context.coordinator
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
        applyTheme(tv, scroll)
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
                guard let self, note.object as AnyObject? === self.textView?.window else { return }
                self.flushPendingCommit()
            }
            boundaryObservers = [resignKey, resignActive, willClose]
        }

        private func removeBoundaryObservers() {
            let center = NotificationCenter.default
            boundaryObservers.forEach { center.removeObserver($0) }
            boundaryObservers.removeAll()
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
