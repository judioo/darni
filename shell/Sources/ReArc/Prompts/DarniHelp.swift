import SwiftUI
import SidebarModel

/// A question of Darni's dims a window (`DarniConfirm`): no tooltip shows over the dimming,
/// as no hover card does (`SidebarHoverPreview.questionCovers`).
///
/// The window says it once, through `\.questionCoversWindow` (`coversHelpUnderQuestion`),
/// where it also gives its rows `\.sidebarWindow`: the browser window's root, each sidebar
/// list cell (an AppKit cell does not inherit SwiftUI's environment), and a private
/// window's root. A row or tile writes `darniHelp` where it would write `help`, and
/// `darniHelp` reads it (`DarniMenuPanel.swift`).
extension EnvironmentValues {
    /// A question of Darni's dims this window: its rows and tiles show no tooltip.
    @Entry var questionCoversWindow = false
}

extension View {
    /// Sets `questionCoversWindow` for sidebar `sidebar`'s window. Read in a view's body, so
    /// it follows a question going up and down (`DarniQuestions` is observed).
    func coversHelpUnderQuestion(_ model: BrowserViewModel, sidebar: SidebarWindowID?) -> some View {
        environment(\.questionCoversWindow, model.questionCovers(sidebar: sidebar))
    }
}
