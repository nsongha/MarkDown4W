import SwiftUI

/// Non-modal banner shown when the file changed on disk while this window
/// has unsaved edits (see `ExternalChangeController`/`classifyExternalChange`).
/// Visually mirrors `FindBar`: a themed strip anchored below the title bar
/// via `.safeAreaInset`, with the same control density.
struct ConflictBanner: View {
    /// Theme background so the bar matches the current shade (not a fixed material).
    var barColor: Color
    /// A hair darker/lighter than `barColor` (mirrors the raw editor's border).
    var borderColor: Color
    /// Whether the current shade is dark (drives control contrast).
    var isDark: Bool
    /// The chosen shade ("light"/"sepia"/"dark") — drives the warning icon's
    /// tint, which needs a third color for sepia that `isDark` alone can't
    /// express.
    var resolvedTheme: String

    var onLoadDisk: () -> Void
    var onKeepMine: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(iconColor)

                Text("This file changed on disk, and you have unsaved changes.")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)

                Spacer()

                Button("Load from Disk") { onLoadDisk() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                Button("Keep My Version") { onKeepMine() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button { onDismiss() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(barColor)

            Divider().overlay(borderColor)
        }
        // Resolve SwiftUI control colors against the chosen shade, not the
        // system appearance — same reasoning as FindBar.
        .environment(\.colorScheme, isDark ? .dark : .light)
    }

    private var iconColor: Color {
        switch resolvedTheme {
        case "dark":  return Color(red: 0xE0 / 255, green: 0xA4 / 255, blue: 0x58 / 255)
        case "sepia": return Color(red: 0x9C / 255, green: 0x4E / 255, blue: 0x12 / 255)
        default:      return Color(red: 0xB2 / 255, green: 0x5A / 255, blue: 0x00 / 255) // light
        }
    }
}
