import SwiftUI
import AppKit

/// Resolves this window's backing `NSDocument`/file URL and hands them to the
/// per-window `ExternalChangeController` so it can (re)target its filesystem
/// watcher. Mirrors `WindowConfigurator`'s pattern of reaching through the
/// `NSViewRepresentable` boundary to the AppKit window once it exists.
struct FileWatchConfigurator: NSViewRepresentable {
    let controller: ExternalChangeController

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in Self.sync(view, controller, context.coordinator) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        Self.sync(nsView, controller, context.coordinator)
    }

    /// Retarget the controller at the window's document URL. `retarget` is
    /// idempotent (a no-op unless the URL actually changed), so calling this
    /// on every SwiftUI update — including ones unrelated to the file — is
    /// harmless, and is what catches Save As / Duplicate producing a new URL.
    private static func sync(_ nsView: NSView?, _ controller: ExternalChangeController,
                              _ coordinator: Coordinator) {
        guard let window = nsView?.window else { return }
        let doc = window.windowController?.document as? NSDocument
        guard let url = doc?.fileURL ?? window.representedURL else { return }
        controller.retarget(url: url, document: doc)
        coordinator.observeCloseIfNeeded(window: window, controller: controller)
    }

    /// Registers a single `NSWindow.willCloseNotification` observer (per
    /// window) so the monitor stops promptly on close rather than waiting on
    /// the `@StateObject` controller's `deinit` timing — mirrors the guard
    /// flag `WindowConfigurator.Coordinator` uses for its one-time setup, and
    /// the object-identity-filtered notification pattern in
    /// `RawEditorView.Coordinator`'s boundary observers.
    final class Coordinator {
        private var didObserve = false
        private var closeToken: NSObjectProtocol?

        func observeCloseIfNeeded(window: NSWindow, controller: ExternalChangeController) {
            guard !didObserve else { return }
            didObserve = true
            closeToken = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak controller] _ in
                controller?.stopMonitoring()
            }
        }

        deinit {
            if let closeToken { NotificationCenter.default.removeObserver(closeToken) }
        }
    }
}
