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
        // edge where `.navigation` put it (T1). It shares the trailing cluster
        // with the gear, appearing just to its left by declaration order.
        ToolbarItem(placement: .automatic) {
            Button(action: onToggle) {
                Label(isRaw ? "Show Rendered" : "Edit Raw",
                      systemImage: isRaw ? "eye" : "square.and.pencil")
            }
            .help(isRaw ? "Show rendered view" : "Edit raw markdown")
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
