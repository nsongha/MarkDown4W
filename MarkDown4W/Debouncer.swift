import Foundation

/// Coalesces rapid calls into a single delayed execution on the main queue.
/// Used to commit editor keystrokes to the document model without writing on
/// every keystroke.
///
/// Not thread-safe: `call`, `flush`, and `cancel` must be invoked from the
/// main thread. The pending state (`pending`/`lastAction`) is unsynchronized
/// and is only consistent because both the callers and the delayed work item
/// run on the main queue.
final class Debouncer {
    private let delay: TimeInterval
    private var pending: DispatchWorkItem?
    private var lastAction: (() -> Void)?

    init(delay: TimeInterval) { self.delay = delay }

    func call(_ action: @escaping () -> Void) {
        assert(Thread.isMainThread, "Debouncer.call must run on the main thread")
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
        assert(Thread.isMainThread, "Debouncer.flush must run on the main thread")
        pending?.cancel()
        pending = nil
        let action = lastAction
        lastAction = nil
        action?()
    }

    func cancel() {
        assert(Thread.isMainThread, "Debouncer.cancel must run on the main thread")
        pending?.cancel()
        pending = nil
        lastAction = nil
    }
}
