import AppKit
import SidebarModel

/// Where a new window opens beside the window it was opened from: one rule
/// for a new browser window (⌘N) and a new private window (⇧⌘N). The owner
/// reported both on 2026-11-30: each opened small beside a browser window
/// that filled the screen, because each was made at a fixed size.
///
/// The new window takes the frame of the window it was opened from: the same
/// size, on the same screen, stepped a little so both show. From a window in
/// macOS full screen it opens in full screen too. With no window to take a
/// frame from it fills the screen's visible frame.
///
/// Not placed by this rule: a window that is restored (its saved placement),
/// the first browser window when none is open (`BrowserWindowOpening`), and a
/// popup a private page opened (`PrivateWindowPlacement`).
enum NewWindowPlacement {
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
    /// A window just ordered in takes a moment before it can go to full screen.
    static let fullScreenDelay: TimeInterval = 0.3

    /// The new window's placement; nil only with no source and no screen.
    /// `mainScreen`: the main screen's visible frame, for when there is no source.
    static func placement(source: Source?, mainScreen: NSRect?) -> Placement? {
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

    /// The window a new one is opened from: the key window when it is a
    /// browser window (or `alsoFromKey` takes it), else the browser window
    /// nearest the front, else any browser window. A window that is small on
    /// purpose (a Little Darni, a popup, a panel) gives no frame.
    static func sourceWindow(key: NSWindow?, ordered: [NSWindow], browserWindows: [NSWindow],
                             alsoFromKey: (NSWindow) -> Bool = { _ in false }) -> NSWindow? {
        func isBrowser(_ window: NSWindow) -> Bool { browserWindows.contains { $0 === window } }
        if let key, isBrowser(key) || alsoFromKey(key) { return key }
        return ordered.first(where: isBrowser) ?? browserWindows.first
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
}

/// What places a browser window the shell is about to open.
enum BrowserWindowOpening: Equatable {
    /// It has a saved placement (a restored window; the first window at
    /// launch or after the last one closed): put back where it was.
    case restored
    /// None is open and nothing is saved: centred at the shell's default size.
    case first
    /// File › New Window and every other new one: `NewWindowPlacement`.
    case beside(NewWindowPlacement.Placement)
    /// A new one with no screen to place it on: the shell's old cascade.
    case cascade

    /// `isFirst`: no browser window is open. `source`: the browser window the
    /// new one is opened from (read only for a new one).
    static func resolve(hasSavedPlacement: Bool, isFirst: Bool, source: @autoclosure () -> NewWindowPlacement.Source?,
                        mainScreen: NSRect?) -> BrowserWindowOpening {
        if hasSavedPlacement { return .restored }
        if isFirst { return .first }
        return NewWindowPlacement.placement(source: source(), mainScreen: mainScreen).map { .beside($0) } ?? .cascade
    }
}
