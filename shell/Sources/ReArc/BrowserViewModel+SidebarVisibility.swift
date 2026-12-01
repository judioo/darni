import SwiftUI
import SidebarModel

/// ⌘S per window (`SidebarVisibility`): each browser window, and each
/// private window, shows or hides its own sidebar. A view asks about the
/// window it is in. Commands (⌘S, the View menu, the command bar) act on the
/// window that has the keyboard (`sidebarCommandTarget`). There is no form
/// without a window, as for the mini sidebar (`isMiniSidebar(in:)`): the key
/// window's state drawn in every window is the bug this file fixes.
extension BrowserViewModel {

    /// Whose sidebar a command with no window of its own acts on.
    enum SidebarCommandTarget: Equatable {
        /// The key browser window's (nil: a model with no window, in tests).
        case browserWindow(SidebarWindowID?)
        /// The private window that has the keyboard.
        case privateWindow(SidebarWindowID)
        /// The window with the keyboard has no sidebar (a private popup): the command does nothing.
        case none

        var hasSidebar: Bool { self != .none }

        /// The sidebar's key in `SidebarVisibility` (nil with `hasSidebar`: a model with no window).
        var window: SidebarWindowID? {
            switch self {
            case .browserWindow(let id): return id
            case .privateWindow(let id): return id
            case .none: return nil
            }
        }
    }

    /// ⌘S and Show/Hide Sidebar act here: the private window that has the
    /// keyboard, else the key browser window. `store.keyWindowID` alone is the
    /// last browser window that was key, so ⌘S in a private window hid and
    /// showed the sidebar of the browser window beside it.
    var sidebarCommandTarget: SidebarCommandTarget {
        guard let window = keyPrivateWindow else { return .browserWindow(store.keyWindowID) }
        return window.hasSidebar ? .privateWindow(window.sidebarID) : .none
    }

    func isSidebarVisible(in window: SidebarWindowID?) -> Bool {
        sidebarVisibility.isVisible(in: window)
    }

    /// `window`'s page is laid out beside its sidebar (wide from the start
    /// of a hide, narrow from the end of a show).
    func isSidebarLaidOut(in window: SidebarWindowID?) -> Bool {
        sidebarVisibility.isLaidOut(in: window)
    }

    /// 1 shown, 0 hidden; animated by ⌘S in `window`.
    func sidebarReveal(in window: SidebarWindowID?) -> Double {
        sidebarVisibility.reveal(in: window)
    }

    func isSidebarSliding(in window: SidebarWindowID?) -> Bool {
        sidebarVisibility.isSliding(in: window)
    }

    /// `window`'s hidden sidebar floats at its edge.
    func isSidebarPeeking(in window: SidebarWindowID?) -> Bool {
        sidebarVisibility.isPeeking(in: window)
    }

    /// A browser window comes up as the window it was opened from is (the
    /// key window), else with its sidebar shown. Registered before its
    /// first frame, with `openSidebarMode`.
    func openSidebarVisibility(for window: SidebarWindowID) {
        sidebarVisibility.open(window, openedFrom: store.keyWindowID == window ? nil : store.keyWindowID)
    }

    func forgetSidebarVisibility(for window: SidebarWindowID) {
        sidebarVisibility.forget(window)
    }

    /// The View menu's title for ⌘S: it follows the window that has the keyboard.
    var sidebarMenuTitle: String {
        isSidebarVisible(in: sidebarCommandTarget.window) ? "Hide Sidebar" : "Show Sidebar"
    }

    /// Off in a window with no sidebar (a private popup).
    var canToggleSidebar: Bool { sidebarCommandTarget.hasSidebar }

    /// ⌘S (Arc's Show/Hide Sidebar) in `window`, or the key window, as the
    /// user's recording shows it (ARC-RECORDING-ANALYSIS.md §3): one quick
    /// push with no overshoot. The sidebar slides with the page's leading
    /// edge. A hide lays the page out wide at once and the receding sidebar
    /// uncovers it; a show slides the wide page right with the sidebar and
    /// lays it out narrow at the end. The page keeps keyboard focus. While
    /// hidden, the window's leading edge floats the sidebar. Every other
    /// window keeps its sidebar as it is.
    func toggleSidebar(in window: SidebarWindowID? = nil) {
        let target: SidebarWindowID?
        if let window {
            target = window
        } else {
            // No window named: the one that has the keyboard, a private window included.
            let key = sidebarCommandTarget
            guard key.hasSidebar else { return }
            target = key.window
        }
        PerfSignposts.interaction(.sidebarToggle, isSidebarVisible(in: target) ? "hide" : "show")
        let showing = sidebarVisibility.beginToggle(in: target)
        withAnimation(Self.sidebarAnimation, completionCriteria: .logicallyComplete) {
            sidebarVisibility.setReveal(showing ? 1 : 0, in: target)
        } completion: { [weak self] in
            guard let self else { return }
            self.sidebarVisibility.endToggle(showing: showing, in: target)
            self.onShellAnimationComplete?(.sidebarToggle)
        }
    }

    // MARK: - Floating sidebar

    func setSidebarPeeking(_ peeking: Bool, in window: SidebarWindowID? = nil) {
        let target = window ?? store.keyWindowID
        let state = sidebarVisibility.state(in: target)
        guard !state.isVisible || !peeking, state.isPeeking != peeking else { return }
        PerfSignposts.interaction(.sidebarPeek, peeking ? "reveal" : "dismiss")
        withAnimation(.easeOut(duration: 0.16), completionCriteria: .logicallyComplete) {
            _ = sidebarVisibility.setPeeking(peeking, in: target)
        } completion: { [weak self] in
            self?.onShellAnimationComplete?(.sidebarPeek)
        }
    }
}
