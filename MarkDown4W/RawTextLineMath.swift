import Foundation

/// Pure conversions between UTF-16 character offsets (NSTextView) and 0-based
/// source line indices (matching markdown-it `token.map` / `data-source-line`).
enum RawTextLineMath {
    static func lineIndex(forCharacterOffset offset: Int, in text: String) -> Int {
        let units = Array(text.utf16)
        let clamped = max(0, min(offset, units.count))
        var line = 0
        var i = 0
        while i < clamped { if units[i] == 0x000A { line += 1 }; i += 1 }
        return line
    }

    static func characterOffset(forLineIndex line: Int, in text: String) -> Int {
        if line <= 0 { return 0 }
        let units = Array(text.utf16)
        var seen = 0
        var i = 0
        while i < units.count {
            if units[i] == 0x000A {
                seen += 1
                if seen == line { return i + 1 }
            }
            i += 1
        }
        return units.count
    }
}
