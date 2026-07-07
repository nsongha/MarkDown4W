import SwiftUI

/// Toolbar content for the document window: a leading button that toggles
/// between the rendered preview and raw editor, and a trailing gear button at
/// the trailing edge that opens a popover with all display controls. The
/// window keeps its native (system) title.
struct MarkdownToolbar: ToolbarContent {
    @EnvironmentObject private var settings: AppSettings
    @State private var showPopover = false

    /// Whether the raw editor is currently showing (vs. the rendered preview).
    var isRaw: Bool
    /// Invoked when the leading toggle button is pressed.
    var onToggle: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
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
