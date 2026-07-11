import Foundation

/// The three ways a debounced filesystem change can resolve against the
/// in-memory document.
enum ExternalChangeDecision: Equatable {
    /// Disk already matches the in-memory text — most commonly our own write
    /// (autosave, close-time persist, a resolved conflict) landing back
    /// through the watcher. Nothing to reconcile beyond advancing the
    /// baseline.
    case ignore
    /// Disk changed, and the in-memory text hasn't diverged from the last
    /// known-synced baseline — safe to adopt the new disk content silently.
    case reload
    /// Disk changed AND the in-memory text has unsaved edits of its own —
    /// there's no automatic winner, so the conflict banner has to ask.
    case conflict
}

/// Decide what to do about a filesystem change. Pure and UI-free by design —
/// `ExternalChangeController` is the only caller, and this is what makes the
/// decision unit-testable without any filesystem or view-layer plumbing.
///
/// - Parameters:
///   - disk: the just-read file content.
///   - inMemory: the current in-memory document text.
///   - baseline: the last text known to agree with disk (see
///     `ExternalChangeController.baselineText`) — the pivot that tells
///     `.reload` (in-memory is stale but unedited) apart from `.conflict`
///     (in-memory has diverged from what was last on disk).
func classifyExternalChange(disk: String, inMemory: String, baseline: String) -> ExternalChangeDecision {
    if disk == inMemory { return .ignore }
    if inMemory == baseline { return .reload }
    return .conflict
}
