import AppKit
import SidebarModel

/// Where a new private window opens (owner, 2026-11-30: ⇧⌘N gave a small
/// window beside a browser window that filled the screen). A private window
/// with a sidebar takes the frame of the window it was opened from: the same size, on the
/// same screen, stepped a little so both show. From a browser window in
/// macOS full screen it opens in full screen too. With no window to take a
/// frame from it fills the screen's visible frame.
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

    /// The window the new one is opened from.
    struct Source: Equatable {
        var frame: NSRect
        /// Its screen's visible frame; nil when it is on no screen.
        var screen: NSRect?
        /// It is in macOS full screen (its frame is the whole screen then).
        var isFullScreen = false
    }

    struct Placement: Equatable {
        var frame: NSRect
        /// The window goes to full screen once it is up; `frame` is where it is when it leaves it.
        var entersFullScreen = false
    }

    /// How far the new window's top left corner is from its source's.
    static let cascadeStep: CGFloat = 30
    /// A popup's size, as before: the shell cascades it off the key window.
    static let popupSize = NSSize(width: 1100, height: 760)

    /// The new window's frame, or nil for the shell's popup placement.
    /// `mainScreen`: the main screen's visible frame, for when there is no source.
    static func placement(opening: Opening, source: Source?, mainScreen: NSRect?) -> Placement? {
        guard opening == .page else { return nil }
        guard let source, source.frame.width > 0, source.frame.height > 0 else {
            return mainScreen.map { Placement(frame: $0) }
        }
        if source.isFullScreen {
            // Its frame is the whole screen: out of full screen the new window fills what is visible of it.
            return Placement(frame: source.screen ?? mainScreen ?? source.frame, entersFullScreen: true)
        }
        return Placement(frame: cascaded(source.frame, within: source.screen))
    }

    /// `frame` stepped right and down, its size kept. Where that would leave
    /// the screen it steps the other way, and where there is no room either
    /// way (the source is as wide or as tall as the screen) it stays put on
    /// that axis: the size comes first.
    static func cascaded(_ frame: NSRect, within screen: NSRect?) -> NSRect {
        var result = frame
        guard let screen else {
            result.origin.x += cascadeStep
            result.origin.y -= cascadeStep
            return result
        }
        if frame.maxX + cascadeStep <= screen.maxX {
            result.origin.x += cascadeStep
        } else if frame.minX - cascadeStep >= screen.minX {
            result.origin.x -= cascadeStep
        }
        if frame.minY - cascadeStep >= screen.minY {
            result.origin.y -= cascadeStep
        } else if frame.maxY + cascadeStep <= screen.maxY {
            result.origin.y += cascadeStep
        }
        return result
    }

    /// What `window` is as a source.
    @MainActor
    static func source(_ window: NSWindow) -> Source {
        Source(frame: window.frame, screen: window.screen?.visibleFrame, isFullScreen: window.styleMask.contains(.fullScreen))
    }

    /// Puts `window` where `placement` says. Full screen is the caller's, once the window is on screen (`enterFullScreen`).
    @MainActor
    static func apply(_ placement: Placement, to window: NSWindow) {
        window.setFrame(placement.frame, display: false)
    }

    /// Full screen for a window that is up, unless it is in it or on its way already.
    @MainActor
    static func enterFullScreen(_ window: NSWindow) {
        guard window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }

    /// A window its own view finds itself in (the WebKit scene's, which
    /// SwiftUI made and sized): moved to the model's placement, if nobody took
    /// it. After SwiftUI's own first placement, so on the next turn.
    @MainActor
    static func place(_ host: NSWindow, for window: PrivateWindowModel) {
        guard let placement = window.takePlacement() else { return }
        DispatchQueue.main.async { [weak host] in
            guard let host else { return }
            apply(placement, to: host)
            guard placement.entersFullScreen else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + fullScreenDelay) { [weak host] in
                if let host { enterFullScreen(host) }
            }
        }
    }

    /// A window just ordered in takes a moment before it can go to full screen.
    static let fullScreenDelay: TimeInterval = 0.3
}

extension BrowserViewModel {
    /// The window a new private page takes its frame from: the key window when
    /// it is a browser window or a private page, else the browser window
    /// nearest the front. A private popup or a Little Darni window that is key
    /// gives no frame (they are small on purpose).
    func privateWindowSource(key: NSWindow?, ordered: [NSWindow]) -> NSWindow? {
        func isSource(_ window: NSWindow) -> Bool {
            sidebarWindowID(of: window) != nil
                || privateWindows.values.contains { $0.hostWindow === window && $0.opening == .page }
        }
        if let key, isSource(key) { return key }
        return ordered.first { sidebarWindowID(of: $0) != nil }
            ?? browserWindowRefs.lazy.compactMap(\.window).first
    }

    /// Where a private window that opens now goes (`PrivateWindowPlacement`).
    @MainActor
    func privateWindowPlacement(opening: PrivateWindowPlacement.Opening, key: NSWindow?, ordered: [NSWindow],
                                mainScreen: NSRect?) -> PrivateWindowPlacement.Placement? {
        // A popup is placed by the shell: no window is read for it.
        guard opening == .page else { return nil }
        let source = privateWindowSource(key: key, ordered: ordered).map(PrivateWindowPlacement.source)
        return PrivateWindowPlacement.placement(opening: opening, source: source, mainScreen: mainScreen)
    }
}
