import SwiftUI

/// Per-window bridge the toolbar and shortcut monitor use to trigger a mode
/// flip (mirroring how `WebViewProxy` bridges find), and to hand `toggleMode`
/// a live handle to the raw editor's coordinator across the
/// `NSViewRepresentable` boundary.
final class EditorModeController: ObservableObject {
    /// Set by `ContentView` in `.onAppear`; invoked by `toggle(quick:)`.
    var onToggle: ((_ quick: Bool) -> Void)?
    /// Registered by `RawEditorView.makeNSView` so the flush (and Task 11's
    /// position sync) can reach the live editor coordinator.
    weak var rawCoordinator: RawEditorView.Coordinator?
    /// Mirrors `ContentView`'s `mode` (Task 12) so `ShortcutMonitor` — which is
    /// app-wide and has no SwiftUI environment access — can tell whether the
    /// key window's document is in raw mode without new notification plumbing.
    var isRaw: Bool = false
    func toggle(quick: Bool) { onToggle?(quick) }

    /// The controller for the current key (active) window's document, if any.
    /// `ContentView` keeps this in sync with `\.controlActiveState` the same
    /// way it already gates the find/toggle notifications on `== .key` —
    /// `ShortcutMonitor` reads it synchronously from its key-down monitor.
    static weak var keyController: EditorModeController?
}

/// The main document view: a full-window markdown renderer, a native toolbar
/// (single gear button), and an overlay find bar.
struct ContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    /// The document being viewed/edited. A two-way binding so raw-editor edits
    /// flow back through the DocumentGroup for autosave — a `@State` copy would
    /// silently break that path.
    @Binding var document: MarkdownDocument

    /// Bridge to drive the web view's native find from the find bar.
    @StateObject private var webProxy = WebViewProxy()

    /// Per-window controller the toolbar/shortcuts call to flip modes.
    @StateObject private var controller = EditorModeController()

    /// Per-window authority over external (on-disk) changes to this
    /// document. `@StateObject` so its `deinit` — which stops the filesystem
    /// watcher — is tied to this view's lifetime rather than a tab's
    /// `onDisappear`, which isn't reliably called (see `ExternalChangeController`).
    @StateObject private var externalChanges = ExternalChangeController()

    @State private var showFind = false

    /// Which surface is showing: the rendered preview or the raw editor.
    enum ViewMode { case rendered, raw }
    @State private var mode: ViewMode = .rendered

    /// Duration of the flip transition: 0.8s deliberate (button) / 0.25s quick
    /// (keyboard). Set by `toggleMode(quick:)` just before the animation.
    @State private var flipDuration: Double = 0.8

    /// Vertical travel (points) of the raw editor's slide — about one text
    /// line. Only the editor animates: it rises from `+flipSlide` to 0 while
    /// fading in over the stationary rendered view, and sinks back on exit.
    private let flipSlide: CGFloat = 20

    /// Monotonic flip token (Hazard 3, mash guard). Bumped at the start of every
    /// `toggleMode`; an async completion that reads a stale token is a flip the
    /// user has already superseded and must not act on. Deterministic — no polling.
    @State private var flipEpoch: Int = 0

    /// Snapshot of `document.text` taken when flipping rendered→raw. Fed to the
    /// hidden webview while the raw editor is showing so debounce commits don't
    /// re-render invisible content (see the ZStack comment in `body`).
    @State private var frozenMarkdown: String = ""

    /// The chosen shade ("light"/"sepia"/"dark"); "auto" resolves to light/dark
    /// against the live system appearance.
    private var resolvedTheme: String {
        settings.resolvedTheme(systemIsDark: colorScheme == .dark)
    }

    /// The title-bar background per shade (matches the renderer's `--bg`), so the
    /// toolbar takes on each theme's color and SwiftUI cross-fades it on change.
    private var titlebarColor: Color {
        switch resolvedTheme {
        case "dark":  return Color(red: 0x1e/255, green: 0x1e/255, blue: 0x1e/255)
        case "sepia": return Color(red: 0xf4/255, green: 0xec/255, blue: 0xd8/255)
        default:      return Color(red: 0xfa/255, green: 0xf9/255, blue: 0xf7/255)
        }
    }

    /// A thin 1px stroke around the raw editor — mirrors `titlebarColor` but a
    /// hair darker on light/sepia and a hair lighter on dark, so the editor
    /// reads as a distinct, slightly recessed surface without a harsh line.
    private var borderColor: Color {
        switch resolvedTheme {
        case "dark":  return Color(red: 0x3a/255, green: 0x3a/255, blue: 0x3a/255)
        case "sepia": return Color(red: 0xd9/255, green: 0xcf/255, blue: 0xb6/255)
        default:      return Color(red: 0xe2/255, green: 0xe0/255, blue: 0xda/255)
        }
    }

    var body: some View {
        // Both surfaces stay mounted (B1/B2): a ZStack cross-fades them via
        // opacity + a small vertical slide instead of a structural
        // insertion/removal. Keeping the WKWebView and NSTextView alive across
        // flips stops the window frame from snapping to a re-mounted view's
        // intrinsic size (B1) and preserves the editor's NSUndoManager history
        // (B2). Visibility is driven purely by modifiers; `allowsHitTesting`
        // and `accessibilityHidden` keep the hidden surface from stealing
        // mouse, VoiceOver, or hit-tested scroll events, and explicit
        // first-responder management (see `onChange(of: mode)`) keeps key
        // events — including ⌘Z — routed to whichever surface is showing.
        ZStack {
            // While the raw editor is showing, the webview's input is FROZEN at
            // the flip-time snapshot. Both surfaces staying mounted means every
            // 1s debounce commit would otherwise reach the hidden webview and
            // trigger a full re-render (markdown parse + KaTeX/mermaid) of
            // content nobody can see. Feeding it `frozenMarkdown` while hidden
            // keeps updateNSView's change-detection a no-op; the fresh
            // `document.text` flows in exactly once, at the raw→rendered flip.
            // The rendered surface stays put — no fade, no slide. The raw
            // editor animates in over it (below in this ZStack), which reads
            // as "the editor arrives / departs" rather than two views swapping.
            MarkdownWebView(markdown: mode == .rendered ? document.text : frozenMarkdown,
                            bodyFont: settings.bodyFont,
                            fontSizePx: settings.fontSizePx,
                            theme: resolvedTheme,
                            proxy: webProxy,
                            // Quick edit: toggle line N of the source when a
                            // rendered checkbox is clicked. Only the rendered
                            // surface can fire this (the raw editor has
                            // hit-testing off), so no mode gate is needed. On a
                            // desync (line no longer holds a marker — e.g. the
                            // raw text was edited meanwhile) we return nil, which
                            // the Coordinator turns into a corrective re-render.
                            onCheckboxToggle: { line, checked in
                                guard let newText = TaskListToggle.toggle(
                                    line: line, checked: checked, in: document.text
                                ) else { return nil }
                                // Binding write → autosave flows through the
                                // DocumentGroup as with any edit. The Coordinator
                                // records newText as already-pushed so this write
                                // does NOT trigger a scroll-resetting re-render.
                                document.text = newText
                                return newText
                            })
                // iOS-sheet depth cue: the page recedes to 90% while the editor
                // slides in over it, and springs back to 100% on return.
                .scaleEffect(mode == .rendered ? 1.0 : 0.9)
                .allowsHitTesting(mode == .rendered)
                .accessibilityHidden(mode != .rendered)

            RawEditorView(text: $document.text,
                          theme: resolvedTheme,
                          codeFontSizePx: settings.fontSizePx,
                          bodyFont: settings.bodyFont,
                          controller: controller,
                          externalController: externalChanges)
                .overlay(Rectangle().stroke(borderColor, lineWidth: 1))
                .opacity(mode == .raw ? 1 : 0)
                .offset(y: mode == .raw ? 0 : flipSlide)
                .allowsHitTesting(mode == .raw)
                .accessibilityHidden(mode != .raw)
        }
            // Respect the top safe area so content sits below the (opaque,
            // themed) toolbar; extend to the other edges.
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            // Find bar lives in the top safe-area inset, so toggling it pushes
            // the content without the full-window relayout that caused flicker.
            .safeAreaInset(edge: .top, spacing: 0) {
                if showFind {
                    FindBar(proxy: webProxy, isPresented: $showFind,
                            barColor: titlebarColor, isDark: resolvedTheme == "dark")
                        // Slide down from under the title bar (and fade) on show,
                        // slide back up on hide — like the native find bar.
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            // Sits above the find bar (this inset is added second) so both
            // can show at once without overlapping.
            .safeAreaInset(edge: .top, spacing: 0) {
                if externalChanges.conflict != nil {
                    ConflictBanner(barColor: titlebarColor, borderColor: borderColor,
                                   isDark: resolvedTheme == "dark", resolvedTheme: resolvedTheme,
                                   onLoadDisk: { externalChanges.resolveLoadFromDisk() },
                                   onKeepMine: { externalChanges.resolveKeepMine() },
                                   onDismiss: { externalChanges.dismissConflict() })
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.timingCurve(0.05, 0.95, 0.15, 1, duration: 0.35),
                       value: externalChanges.conflict != nil)
            .background(WindowConfigurator(resolvedTheme: resolvedTheme))
            .background(FileWatchConfigurator(controller: externalChanges))
            .toolbar {
                MarkdownToolbar(isRaw: mode == .raw, onToggle: { controller.toggle(quick: false) })
            }
            // Themed, opaque toolbar background that SwiftUI cross-fades when the
            // shade changes — so the title bar matches each theme without snapping.
            .toolbarBackground(titlebarColor, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            // Drive the whole window's appearance from the chosen shade (not the
            // system), so the system title text + gear render dark on light/sepia
            // and light on dark.
            .preferredColorScheme(resolvedTheme == "dark" ? .dark : .light)
            .animation(.easeInOut(duration: 0.6), value: resolvedTheme)
        .onReceive(NotificationCenter.default.publisher(for: .mdShowFind)) { _ in
            // Only the active (key) window/tab should reveal its find bar.
            guard controlActiveState == .key else { return }
            // Animate so the bar slides in (paired with FindBar's .transition).
            withAnimation(.easeOut(duration: 0.22)) { showFind = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mdToggleEdit)) { _ in
            // Only the active (key) window/tab should flip modes.
            guard controlActiveState == .key else { return }
            controller.toggle(quick: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mdQuickPreview)) { _ in
            // Only the active (key) window/tab should flip modes.
            guard controlActiveState == .key else { return }
            controller.toggle(quick: true)
        }
        .onAppear {
            // Route controller toggles into `toggleMode`. `mode`/`flipDuration`
            // (@State) and `document` (@Binding) are property-wrapper–backed, so
            // the captured view reads their *current* values through SwiftUI's
            // storage on every invocation — nothing is snapshotted here, so no
            // stale-capture of the document binding.
            controller.onToggle = { quick in toggleMode(quick: quick) }
            controller.isRaw = mode == .raw
            if controlActiveState == .key { EditorModeController.keyController = controller }

            // Wire the external-change controller's view-layer closures —
            // same "reads current values through SwiftUI's storage on every
            // call, nothing snapshotted" reasoning as `controller.onToggle`
            // above applies to `document`/`mode` here too.
            externalChanges.currentText = { document.text }
            // Flush the raw editor's pending 1s debounce first, so a
            // classification judges the latest keystrokes rather than
            // whatever was last committed to the binding.
            externalChanges.beforeClassify = { controller.rawCoordinator?.flushPendingCommit() }
            externalChanges.applyReload = { newText in document.text = newText }
            externalChanges.isRaw = { mode == .raw }
            externalChanges.topSourceLine = { completion in webProxy.topSourceLine(completion) }
            externalChanges.scrollToSourceLine = { line in webProxy.scrollToSourceLine(line) }
        }
        // Keep the static key-window registry current (Task 12) — mirrors the
        // `== .key` gating already used above for the find/toggle notifications,
        // just also recorded for `ShortcutMonitor`'s synchronous read.
        .onChange(of: controlActiveState) { _, newValue in
            if newValue == .key {
                EditorModeController.keyController = controller
            } else if EditorModeController.keyController === controller {
                EditorModeController.keyController = nil
            }
        }
        // Window/tab close teardown: SwiftUI doesn't guarantee a `notKey`
        // transition fires on a closing view, so clear the registry here too —
        // otherwise ⌘F routes to a dead controller until the next key change.
        .onDisappear {
            if EditorModeController.keyController === controller {
                EditorModeController.keyController = nil
            }
        }
        .onChange(of: mode) { _, newValue in
            controller.isRaw = newValue == .raw
            switch newValue {
            case .raw:
                // Stale-bar hygiene: entering raw must not leave the custom
                // find bar showing over the editor.
                if showFind { withAnimation(.easeIn(duration: 0.2)) { showFind = false } }
                // Both surfaces are always mounted now (ZStack), so SwiftUI no
                // longer auto-focuses a freshly-inserted editor. Make the text
                // view first responder so keystrokes — and ⌘Z/⇧⌘Z, which route
                // through the responder chain's undoManager — reach it (B2).
                // Deferred a tick so it lands after SwiftUI's own update
                // transaction rather than being overridden inside it.
                DispatchQueue.main.async { controller.rawCoordinator?.focusEditor() }
            case .rendered:
                // Stale-bar hygiene: leaving raw must not leave the native
                // find bar showing behind the rendered view.
                controller.rawCoordinator?.performFind(.hideFindInterface)
                // Move first responder off the (now-hidden) editor to the web
                // view so the hidden NSTextView can't keep eating key events.
                DispatchQueue.main.async {
                    if let web = webProxy.webView { web.window?.makeFirstResponder(web) }
                }
            }
        }
    }

    /// Flip between rendered and raw. Sets the transition duration first, then
    /// animates. Both directions map the outgoing surface's top source line into
    /// the incoming surface. Raw→rendered flushes any pending debounced edit so
    /// the preview (and the scroll target) reflects the latest keystrokes.
    func toggleMode(quick: Bool) {
        flipDuration = quick ? 0.25 : 0.8
        // Hazard 3 (mash guard): claim a token for this flip. Any async
        // continuation below runs only while it still owns the latest token, so
        // a stale round-trip can't flip or scroll after the user flipped again.
        flipEpoch += 1
        let epoch = flipEpoch
        // Aggressive ease-out: ~95% of the travel lands in the first ~10% of
        // the duration, then a long gentle settle into place — "snap there,
        // land softly". (Plain cubic felt too evenly paced.)
        let curve = Animation.timingCurve(0.05, 0.95, 0.15, 1, duration: flipDuration)

        switch mode {
        case .rendered:
            // rendered → raw: read the rendered top block's source line, then flip
            // and land the editor on it. topSourceLine is async (evaluateJavaScript);
            // the completion may outlive a subsequent flip — hence the epoch guard.
            webProxy.topSourceLine { line in
                // Bail if superseded, or if we somehow aren't heading to raw anymore.
                guard epoch == self.flipEpoch, self.mode == .rendered else { return }
                // Freeze the webview's input at this snapshot for the duration of
                // raw mode (it currently equals document.text, so no re-render).
                self.frozenMarkdown = self.document.text
                // Really unhide the editor (AppKit isHidden, not just opacity):
                // a merely-transparent NSTextView still registers cursor rects
                // and tracking areas, which fight the webview's cursor and cause
                // arrow ⟷ I-beam flicker. The hidden surface is therefore kept
                // isHidden and only revealed for its turn on stage.
                self.controller.rawCoordinator?.setSurfaceHidden(false)
                withAnimation(curve) { self.mode = .raw }
                // Hazard 1: `rawCoordinator` may be nil on the first tick after
                // materialization; retry once. Two bounded hops, epoch-guarded.
                self.scrollRawWhenReady(toLine: line, epoch: epoch, attempt: 0)
                // Once the editor fully covers it, take the webview off stage so
                // its tracking areas can't fight the editor's cursor either.
                DispatchQueue.main.asyncAfter(deadline: .now() + self.flipDuration + 0.05) {
                    guard epoch == self.flipEpoch, self.mode == .raw else { return }
                    self.webProxy.setSurfaceHidden(true)
                }
            }
        case .raw:
            // Flush pending edits so the preview — and its source-line stamps —
            // reflect the latest keystrokes before we read the target line.
            controller.rawCoordinator?.flushPendingCommit()
            let line = controller.rawCoordinator?.topVisibleLineIndex() ?? 0
            // Pre-render + pre-scroll the webview WHILE THE EDITOR STILL COVERS
            // IT, so the reveal shows the right place from the first frame (the
            // reverse direction already worked this way — the editor is
            // positioned before it appears). Pushing `frozenMarkdown` while
            // still in raw mode routes the fresh text through updateNSView →
            // renderMarkdownB64; evaluateJavaScript calls execute in submission
            // order, so a scroll submitted on a later tick runs against the
            // freshly rendered, restamped DOM.
            webProxy.setSurfaceHidden(false)
            frozenMarkdown = document.text
            DispatchQueue.main.async {
                guard epoch == self.flipEpoch, self.mode == .raw else { return }
                self.webProxy.scrollToSourceLine(line)
                DispatchQueue.main.async {
                    guard epoch == self.flipEpoch, self.mode == .raw else { return }
                    withAnimation(curve) { self.mode = .rendered }
                    // Settle pass for very large documents whose KaTeX/mermaid
                    // work may land late — an idempotent re-scroll at animation
                    // end tightens the landing. Epoch-guarded.
                    DispatchQueue.main.asyncAfter(deadline: .now() + self.flipDuration + 0.05) {
                        guard epoch == self.flipEpoch, self.mode == .rendered else { return }
                        self.webProxy.scrollToSourceLine(line)
                        // Editor has fully faded out — take it off stage (see
                        // cursor-rect note above).
                        self.controller.rawCoordinator?.setSurfaceHidden(true)
                    }
                }
            }
        }
    }

    /// Scroll the raw editor to `line` once its coordinator has registered
    /// (Hazard 1). Retries a single runloop hop if the coordinator isn't up yet;
    /// bounded to two attempts, epoch-guarded, no polling.
    private func scrollRawWhenReady(toLine line: Int, epoch: Int, attempt: Int) {
        DispatchQueue.main.async {
            guard epoch == self.flipEpoch, self.mode == .raw else { return }
            if let coordinator = self.controller.rawCoordinator {
                coordinator.scroll(toLineIndex: line)
            } else if attempt < 1 {
                self.scrollRawWhenReady(toLine: line, epoch: epoch, attempt: attempt + 1)
            }
        }
    }
}
