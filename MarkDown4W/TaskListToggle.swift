import Foundation

/// Pure line-level toggle for GitHub task-list checkboxes, used by the rendered
/// preview's "quick edit" write-back. Given a 0-based source line (matching
/// markdown-it `token.map` / `data-source-line`) and the checkbox's NEW state,
/// it rewrites the FIRST task marker on that line and returns the new full text.
///
/// Semantics:
///   - `checked == true`  → the box was just ticked, so the source must hold an
///     unchecked `[ ]`; replace its first occurrence with `[x]`.
///   - `checked == false` → the box was just cleared, so the source holds a
///     `[x]` or `[X]`; replace its first occurrence with `[ ]`.
///
/// Returns `nil` when the target line has no matching marker (a desync — e.g.
/// the user edited the raw text since the preview was stamped, or the line
/// index is out of range). The caller uses `nil` to trigger a corrective
/// re-render so the DOM checkbox snaps back to the source's truth.
///
/// Naive first-occurrence: a marker-shaped token inside inline code on the same
/// line (`` `[ ]` ``) would be matched before a later real one. This is an
/// accepted edge — task markers must be the leading item text to render as a
/// checkbox at all, so the real marker is almost always the first on the line.
enum TaskListToggle {
    static func toggle(line: Int, checked: Bool, in text: String) -> String? {
        guard line >= 0 else { return nil }

        let units = Array(text.utf16)
        let start = RawTextLineMath.characterOffset(forLineIndex: line, in: text)
        let nextStart = RawTextLineMath.characterOffset(forLineIndex: line + 1, in: text)

        // Line index past the end of the text: nothing to toggle.
        guard start < units.count, start <= nextStart else { return nil }

        let lineUnits = Array(units[start..<nextStart])
        let lineStr = String(utf16CodeUnits: lineUnits, count: lineUnits.count)

        var newLine = lineStr
        if checked {
            guard let r = lineStr.range(of: "[ ]") else { return nil }
            newLine.replaceSubrange(r, with: "[x]")
        } else {
            // First of "[x]" or "[X]", whichever appears earliest on the line.
            let candidates = [lineStr.range(of: "[x]"), lineStr.range(of: "[X]")]
                .compactMap { $0 }
            guard let r = candidates.min(by: { $0.lowerBound < $1.lowerBound }) else {
                return nil
            }
            newLine.replaceSubrange(r, with: "[ ]")
        }

        var result = Array(units[0..<start])
        result.append(contentsOf: Array(newLine.utf16))
        if nextStart < units.count {
            result.append(contentsOf: Array(units[nextStart..<units.count]))
        }
        return String(utf16CodeUnits: result, count: result.count)
    }
}
