import AppKit

/// Installs a single app-wide local key-down monitor that dispatches the
/// customizable actions (`ShortcutAction`). One instance lives for the app's
/// lifetime; the recorder temporarily suspends it via `isSuspended` while it
/// captures a new key combination.
final class ShortcutMonitor {
    /// When true, the global monitor ignores events (set by the recorder while capturing).
    static var isSuspended = false

    private let settings: AppSettings
    private let onNewTab: () -> Void
    private var monitor: Any?

    init(settings: AppSettings, onNewTab: @escaping () -> Void) {
        self.settings = settings
        self.onNewTab = onNewTab
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, !ShortcutMonitor.isSuspended else { return event }
            let mods = event.modifierFlags.intersection(KeyShortcut.relevantModifiers).rawValue
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
            let like = NSEventLike(charsLower: chars, modifiersRaw: mods)
            guard let action = self.settings.action(matching: like) else { return event }
            // Mode-aware find (Task 12): in raw mode, drive the NSTextView's
            // native find bar directly rather than the custom one. There is no
            // Find menu item in this app (`CommandGroup(replacing: .textEditing)`
            // removed them — see `MarkDown4WApp`), so a bare ⌘F/⌘G/⇧⌘G key event
            // never reaches `performTextFinderAction:` on its own; we call it
            // ourselves via the raw editor's coordinator. Still consumed either
            // way, so the menu-flash avoidance is unaffected.
            if let rawCoordinator = EditorModeController.keyController.flatMap({ $0.isRaw ? $0.rawCoordinator : nil }) {
                switch action {
                case .find:         rawCoordinator.performFind(.showFindInterface)
                case .findNext:     rawCoordinator.performFind(.nextMatch)
                case .findPrevious: rawCoordinator.performFind(.previousMatch)
                case .increaseSize: self.settings.increaseFont()
                case .decreaseSize: self.settings.decreaseFont()
                case .newTab:       self.onNewTab()
                case .toggleEdit:   NotificationCenter.default.post(name: .mdToggleEdit, object: nil)
                case .quickPreview: NotificationCenter.default.post(name: .mdQuickPreview, object: nil)
                }
                return nil
            }
            switch action {
            case .increaseSize: self.settings.increaseFont()
            case .decreaseSize: self.settings.decreaseFont()
            case .newTab:       self.onNewTab()
            case .find:         NotificationCenter.default.post(name: .mdShowFind, object: nil)
            case .findNext:     NotificationCenter.default.post(name: .mdFindNext, object: nil)
            case .findPrevious: NotificationCenter.default.post(name: .mdFindPrevious, object: nil)
            case .toggleEdit:   NotificationCenter.default.post(name: .mdToggleEdit, object: nil)
            case .quickPreview: NotificationCenter.default.post(name: .mdQuickPreview, object: nil)
            }
            return nil   // consume matched events
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}
