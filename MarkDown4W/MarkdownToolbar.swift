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
            }
            .help(isRaw ? "Show rendered view" : "Edit raw markdown")
        }
        // Fixed gap so the mode button and the gear read as two separate
        // controls instead of one merged cluster.
        ToolbarItem(placement: .automatic) {
            Color.clear.frame(width: 12, height: 1)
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
