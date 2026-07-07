import Foundation

/// Coalesces rapid calls into a single delayed execution on the main queue.
/// Used to commit editor keystrokes to the document model without writing on
/// every keystroke.
final class Debouncer {
    private let delay: TimeInterval
    private var pending: DispatchWorkItem?
    private var lastAction: (() -> Void)?

    init(delay: TimeInterval) { self.delay = delay }

    func call(_ action: @escaping () -> Void) {
        pending?.cancel()
        lastAction = action
        let work = DispatchWorkItem { [weak self] in
            action()
            self?.lastAction = nil
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Run the pending action now (used at flush boundaries: flip, blur, close).
    func flush() {
        pending?.cancel()
        pending = nil
        let action = lastAction
        lastAction = nil
        action?()
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        lastAction = nil
    }
}
