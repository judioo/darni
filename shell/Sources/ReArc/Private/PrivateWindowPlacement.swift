import AppKit
import SidebarModel

/// Where a new private window opens. A private window with a sidebar is
/// placed as a new browser window is (`NewWindowPlacement`): the frame of the
/// window it was opened from, stepped; full screen when that window is; the
/// screen's visible frame with no window to open from.
///
/// A popup a private page opened keeps the shell's own popup size: a
/// `window.open()` should not cover the screen.
enum PrivateWindowPlacement {
    /// What the new window is.
    enum Opening: Equatable {
        /// A private browser window with its sidebar of tabs: ⇧⌘N, Open Link in Private Window.
        case page
        /// Contents the engine made for a private page as a popup (`window.open()` with features): one page.
        case popup
    }

    typealias Source = NewWindowPlacement.Source
    typealias Placement = NewWindowPlacement.Placement

    static var cascadeStep: CGFloat { NewWindowPlacement.cascadeStep }
    /// A popup's size, as before: the shell cascades it off the key window.
    static let popupSize = NSSize(width: 1100, height: 760)

    /// The new window's frame, or nil for the shell's popup placement.
    /// `mainScreen`: the main screen's visible frame, for when there is no source.
    static func placement(opening: Opening, source: Source?, mainScreen: NSRect?) -> Placement? {
        opening == .page ? NewWindowPlacement.placement(source: source, mainScreen: mainScreen) : nil
    }

    /// A window its own view finds itself in (the WebKit scene's, which
    /// SwiftUI made and sized): moved to the model's placement, if nobody took
    /// it. After SwiftUI's own first placement, so on the next turn.
    @MainActor
    static func place(_ host: NSWindow, for window: PrivateWindowModel) {
        guard let placement = window.takePlacement() else { return }
        DispatchQueue.main.async { [weak host] in
            guard let host else { return }
            NewWindowPlacement.apply(placement, to: host)
            guard placement.entersFullScreen else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + NewWindowPlacement.fullScreenDelay) { [weak host] in
                if let host { NewWindowPlacement.enterFullScreen(host) }
            }
        }
    }
}

extension BrowserViewModel {
    /// The window a new private page takes its frame from: as a new browser
    /// window's (`NewWindowPlacement.sourceWindow`), and a private window
    /// with a sidebar that is key gives its own. A private popup or a Little
    /// Darni window that is key gives no frame (they are small on purpose).
    func privateWindowSource(key: NSWindow?, ordered: [NSWindow]) -> NSWindow? {
        NewWindowPlacement.sourceWindow(key: key, ordered: ordered, browserWindows: browserWindowRefs.compactMap(\.window)) { key in
            privateWindows.values.contains { $0.hostWindow === key && $0.opening == .page }
        }
    }

    /// Where a private window that opens now goes (`PrivateWindowPlacement`).
    @MainActor
    func privateWindowPlacement(opening: PrivateWindowPlacement.Opening, key: NSWindow?, ordered: [NSWindow],
                                mainScreen: NSRect?) -> PrivateWindowPlacement.Placement? {
        // A popup is placed by the shell: no window is read for it.
        guard opening == .page else { return nil }
        let source = privateWindowSource(key: key, ordered: ordered).map(NewWindowPlacement.source)
        return PrivateWindowPlacement.placement(opening: opening, source: source, mainScreen: mainScreen)
    }
}
