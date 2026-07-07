# Raw Edit Mode — Design Spec

- **Date:** 2026-07-06
- **Status:** Approved design, ready for implementation plan
- **Scope:** Sub-project (1) of 3 — the editor core. See "Follow-up specs" for (0) and (2).

## Context & motivation

MarkDown4W is today a strictly read-only, offline markdown *viewer*: `DocumentGroup(viewing:)`,
a `read-only` sandbox entitlement, disabled task-list checkboxes, and a Swift→JS-only bridge.

The user wants to add a **write** capability, but explicitly *not* a rich-text/WYSIWYG editor with
Word-style formatting toolbars — that would betray the app's clean, minimal identity. Instead:

> A **raw** mode beside the rendered view. In raw mode the markdown source (`*`, `#`, `>` …) stays
> literal; the user just types plain text. No typography controls at all.

This keeps "feather-light" intact — "read-only" was an implementation detail, not the brand promise.
Once writing exists, quick in-place interactions in the rendered view (e.g. ticking a checkbox) become
possible too, but those are deferred to a later spec.

## Goals

- Toggle a document window between **Rendered** (current WKWebView) and **Raw** (plain-text editor).
- Raw mode is a genuine, native, fast plain-text editor for the markdown source.
- Edits **autosave in place**, debounced — never a disk write mid-word.
- Two ways to switch, at two speeds: a deliberate toggle (800ms reveal) and a quick-preview flip (250ms).
- Flipping is **lossless** (caret + scroll preserved) and **position-synced** (raw line ↔ rendered block).
- Preserve the app's minimal aesthetic: no formatting toolbar, no typography chrome in raw mode.

## Non-goals

- No rich-text / WYSIWYG editing (no bold/italic/alignment buttons; `*`/`#` stay literal).
- No live split preview (raw and rendered are never shown simultaneously).
- No per-paragraph cascade animation (simplified to a single whole-block transition).
- No continuous locked scroll-sync — position sync is one-shot, only at the moment of a flip.
- Copy-on-hover for code blocks and checkbox write-back are **out of scope** here (separate specs).

## Locked decisions

| Decision | Choice |
|---|---|
| Raw ⟷ rendered relationship | Full-window **toggle**, one view at a time, inline replace |
| Editing surface | **Native `NSTextView`** (prioritize native speed/quality: undo, IME, native find) |
| Save model | **Autosave-in-place**, debounced ~1s + flush on boundaries (no Save button) |
| Deliberate toggle | Toolbar button **and ⌘/** → **800ms** fade+slide reveal |
| Quick-preview flip | **⌥Tab** → **250ms** fade+slide (⌘Tab is system, ⌃Tab is tab-switching) |
| Toggle robustness | Rapid presses **coalesced**; web view re-renders only when source changed |
| Toggle affordance | Toolbar button **next to the file name** (leading), icon `square.and.pencil` ⟷ `eye` |
| Position sync | **Source-line** mapping via markdown-it `token.map` → `data-source-line`, one-shot on flip |
| Find in raw mode | **Native `NSTextView` find** (⌘F). Evaluate; may later migrate the rendered find bar too |

## Architecture & components

Single source of truth: `MarkdownDocument.text`.

```
DocumentGroup(editing:)                      ← was viewing:
  └─ ContentView
       ├─ view mode state: .rendered | .raw  (@State, per window)
       ├─ pending transition speed: 800ms | 250ms
       ├─ MarkdownWebView (WKWebView)   — rendered, read-only  [existing, +sync JS]
       └─ RawEditorView (NSTextView)    — raw, editable         [new]
```

### Changed / new files

- **`MarkdownDocument.swift`** — add `writableContentTypes`; drop the "view-only, never saved" comment;
  `text` becomes the editable model. `fileWrapper` already round-trips UTF-8.
- **`MarkDown4WApp.swift`** — `DocumentGroup(viewing:)` → `DocumentGroup(editing:contentType:)`.
- **`MarkDown4W.entitlements` & `MkDn.entitlements`** — `…files.user-selected.read-only` → `…read-write`.
- **`ContentView.swift`** — hold view-mode + pending-speed state; swap web view ⟷ raw editor with the
  fade+slide transition at the requested duration; orchestrate flip (flush, sync, conditional re-render).
- **`MarkdownToolbar.swift`** — add the mode-toggle button in a **leading** placement (`.navigation`) so
  it sits next to the filename, not beside the trailing gear.
- **`KeyboardShortcuts.swift`** — add `ShortcutAction.toggleEdit` (default **⌘/**) and
  `ShortcutAction.quickPreview` (default **⌥Tab**). Both customizable in the shortcuts editor.
- **`ShortcutMonitor.swift`** — dispatch ⌘/ (800ms) and ⌥Tab (250ms); make ⌘F **mode-aware**
  (rendered → find bar; raw → native text find). In raw mode, **consume ⌥Tab** so it flips instead of
  inserting a tab into the text view.
- **`RawEditorView.swift`** *(new)* — `NSViewRepresentable` wrapping a plain-text `NSTextView` bound to
  `document.text`; exposes top-visible-line / scroll-to-line for position sync.
- **`index.html` (renderer)** — emit `data-source-line` on block elements; add `scrollToSourceLine(n)`
  and `topSourceLine()` JS functions.

### RawEditorView (new)

- `NSViewRepresentable` → `NSScrollView` hosting an `NSTextView`.
- `isRichText = false`, no ruler, no formatting; monospaced font (reuse `--font-code`: SF Mono).
- The `NSTextView` is the **live editing buffer**. Text changes commit to `$document.text` on a
  debounce (see Autosave). External binding changes (document reload) update the view without
  clobbering the caret/scroll.
- Theme-aware colors (see Theming), driven by the resolved theme string ContentView already passes.
- Helpers for sync: `topVisibleLine()` (line index at top of visible rect) and `scrollToLine(n)`.

## Data flow

### Autosave timing

- Keystrokes mutate the `NSTextView` buffer only.
- The buffer commits to `$document.text` on a **~1s idle debounce**, and immediately on boundaries:
  **flip to rendered, window resigns key, app resigns active, window close.**
- Committing to the binding marks the document changed; **disk persistence stays coalesced** by our
  debounce + macOS autosave (never per-keystroke). Window-close / app-background force a final persist.
- In-editor undo/redo served by `NSTextView`; commits keep the document model in step for autosave.

### Flip: raw → rendered

1. Commit buffer → `document.text` (so the preview is current).
2. Compute `RawEditorView.topVisibleLine()` = `L`.
3. Re-render the web view from `document.text` **only if it changed** since the web view last rendered
   (skip the reflow on a pure peek).
4. Animate the swap (800ms via ⌘/·button, 250ms via ⌥Tab).
5. After render/layout, call `webView.scrollToSourceLine(L)` to land on the matching block.

### Flip: rendered → raw

1. `webView.topSourceLine()` (via `evaluateJavaScript`, returns line `L`).
2. Restore the raw editor (caret preserved from last edit); `RawEditorView.scrollToLine(L)`.
3. Animate the swap at the requested speed.

### Toggle coalescing

- A single view-mode `@State` drives SwiftUI's interruptible transition, so rapid presses re-target
  rather than stack.
- Guard cross-surface work: skip the web-view re-render when source is unchanged; ensure only one
  `topSourceLine`/`scrollToSourceLine` round-trip is in flight (drop/replace stale ones).

## Animation spec

- One block at a time (asymmetric transition on the two child views).
- Enter: `opacity 0→1` + `offset y: +12 → 0` (rises into place). Exit: reverse.
- **Two durations**: **800ms** for the deliberate toggle (⌘/ / toolbar button), **250ms** for the
  quick-preview flip (⌥Tab). Both `timingCurve` ~ease-out cubic (fast start, decelerating). Exact
  control points tuned during implementation.

## Theming spec

Raw editor background is a subtle contrast against the page background (values approximate, tuned in
impl to match `theme.css`):

| Theme | Page bg | Raw editor bg | Border |
|---|---|---|---|
| light | `#faf9f7` | slightly darker `~#efeee9` | `rgba(0,0,0,.08)` |
| sepia | `#f4ecd8` | slightly darker warm `~#ece1c8` | warm subtle |
| dark  | `#1e1e1e` | slightly lighter `~#262626` | `rgba(255,255,255,.08)` |

Thin (~1px) border, monospace text, comfortable padding. Text/caret colors follow the theme.

## Position sync (source-line)

- markdown-it attaches source line ranges (`token.map = [startLine, endLine]`, 0-based) to block
  tokens. A small renderer rule emits `data-source-line="startLine"` on block-level open tokens.
- `window.scrollToSourceLine(n)`: pick the element with the greatest `data-source-line ≤ n` and scroll
  it to the top of the viewport.
- `window.topSourceLine()`: return the `data-source-line` of the block currently nearest the top of the
  viewport.
- Raw side computes/sets the top-visible source line natively in `RawEditorView`.
- One-shot per flip only — no continuous scroll locking. Correct even inside long heading-less sections
  (which nearest-heading matching would get wrong).

## Find behavior

- **Rendered:** unchanged — ⌘F drives the existing custom find bar (`window.mdFind*`).
- **Raw:** ⌘F invokes `NSTextView`'s native find bar (`performTextFinderAction`).
- `ShortcutMonitor`'s ⌘F handling becomes mode-aware. If native find feels worse we roll back (raw also
  uses the custom bar); if clearly better we may later migrate the rendered find bar to native too.
  Native-first is the chosen starting point.

## Entitlements & App Store impact

- Switch to `files.user-selected.read-write`. The file was user-selected (opened via open panel /
  `NSDocumentController`), so its security scope already permits read-write once the entitlement
  allows it — **no additional permission prompt**.
- Product framing shifts from "viewer" to "minimal viewer + editor". "Feather-light" still holds.
- App Store metadata/screenshots (demo files) may want a later refresh to show edit mode — tracked
  separately, not part of this implementation.

## Risks & validation

1. **Autosave ⇄ NSTextView undo wiring** — the main integration risk. Validate: debounced typing marks
   the document changed and autosaves; ⌘Z/⌘⇧Y work in-editor; undo never desyncs from the saved file;
   no disk write occurs mid-word. Prove this first.
2. **`DocumentGroup(editing:)` with mixed content types** — the app opens `.md`, `.markdown`, `.txt`,
   `.text`. Confirm editing/saving all of these writes back correctly (plain text for all).
3. **Caret/scroll preservation** — external binding updates must not reset the caret while typing.
4. **⌥Tab capture in raw mode** — must flip, not insert a tab; verify the monitor consumes it and that
   ⌃Tab (tab switching) / native Tab-indent are unaffected.
5. **Mode-aware ⌘F** — no double-dispatch/flash (the existing find handling already fought a menu-flash
   issue; keep that intact).
6. **Source-line sync accuracy across surfaces** — NSTextView top-line ↔ WKWebView block; verify on
   docs where raw and rendered heights diverge sharply (tables, mermaid). Round-trips must not race.
7. **Toggle coalescing** — mashing ⌥Tab/⌘/ must not stack animations, thrash re-renders, or leave the
   two surfaces out of sync.

## Out of scope / follow-up specs

- **(0) Copy-on-hover for code blocks** — pure renderer JS/CSS, independent of everything here; can ship
  anytime. Its own small spec.
- **(2) Rendered-view quick interactions (checkbox write-back)** — builds on this editor core. Click a
  rendered checkbox → map to source line via `token.map` → edit `[ ]`↔`[x]` in `document.text` →
  autosave + re-render. Needs a new JS→Swift channel (`WKScriptMessageHandler`). Its own spec, after
  this lands. (Note: the `data-source-line` work here is a stepping stone for it.)

## Open questions

None blocking. Ambiguous defaults (exact easing control points, exact theme bg values, debounce
interval) are intentionally left to implementation-time tuning and noted above.
