import SwiftUI

/// Toolbar content for the document window: a mode-toggle button that sits to
/// the trailing side of the document title (rendered ⟷ raw), and a gear button
/// at the trailing edge that opens a popover with all display controls. The
/// window keeps its native (system) title.
struct MarkdownToolbar: ToolbarContent {
    @EnvironmentObject private var settings: AppSettings
    @State private var showPopover = false

    /// Whether the raw editor is currently showing (vs. the rendered preview).
    var isRaw: Bool
    /// Invoked when the toggle button is pressed.
    var onToggle: () -> Void

    var body: some ToolbarContent {
        // `.automatic` places the item after the title (which sits at the
        // leading edge on macOS) and before `.primaryAction`, so the toggle
        // reads to the RIGHT of the filename rather than at the far leading
        // edge where `.navigation` put it (T1). `.titleAndIcon` keeps the text
        // visible so the button reads as its own control, distinct from the
        // icon-only gear beside it.
        ToolbarItem(placement: .automatic) {
            Button(action: onToggle) {
                Label(isRaw ? "Done" : "Edit",
                      systemImage: isRaw ? "eye" : "square.and.pencil")
                    .labelStyle(.titleAndIcon)
                    // Breathing room: icon+text sit snug against the capsule
                    // edges by default; match the horizontal inset to the
                    // vertical so the button reads balanced.
                    .padding(.horizontal, 8)
            }
            .help(isRaw ? "Show rendered view" : "Edit raw markdown")
        }
        // Break the shared "glass" capsule so the mode button and the gear
        // read as two separate controls. On modern macOS adjacent toolbar
        // items are visually merged into one group; ToolbarSpacer is the
        // supported way to split them. (A transparent filler item does NOT
        // split the group — it just widens it.)
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .automatic)
        } else {
            ToolbarItem(placement: .automatic) {
                Color.clear.frame(width: 12, height: 1)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                showPopover.toggle()
            } label: {
                Label("Display Settings", systemImage: "gearshape")
            }
            .help("Display settings")
            .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                DisplaySettingsView()
                    .environmentObject(settings)
            }
        }
    }
}
