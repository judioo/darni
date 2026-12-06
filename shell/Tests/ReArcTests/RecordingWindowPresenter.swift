import AppKit
@testable import ReArc
import SidebarModel

/// The window presenter tests give the model (`BrowserViewModel.windowPresenter`):
/// it opens nothing and records every call, so a test reads what was asked.
/// A new requirement of `BrowserWindowPresenting` is added here once.
final class RecordingWindowPresenter: BrowserWindowPresenting {
    /// A Little Darni window asked for, and whether in front and key.
    struct Shown: Equatable {
        var id: LittleArcWindow.ID
        var inFront: Bool
    }

    var shown: [Shown] = []
    /// The Little Darni windows asked for, in order.
    var littleArc: [LittleArcWindow.ID] { shown.map(\.id) }
    var dismissed: [LittleArcWindow.ID] = []
    var privateWindows: [PrivateWindowModel] = []
    /// "present" and "dismiss", one for each DevTools window call.
    var devTools: [String] = []
    var focused: [SidebarWindowID] = []
    var browserWindows = 0
    /// Browser windows asked to close, in order (nil: the key one, or the only one).
    var closedBrowserWindows: [SidebarWindowID?] = []
    /// What `frontWindow()` answers. Nil: this presenter cannot say, as under SwiftUI's scenes.
    var front: FrontWindow?
    /// A Little Darni window shown in front, and a browser window brought forward, becomes
    /// `front`, as on screen.
    var followsFront = false
    /// The NSWindows of Little Darni windows, for a test that has some.
    var littleArcWindows: [LittleArcWindow.ID: NSWindow] = [:]

    func presentLittleArcWindow(_ id: LittleArcWindow.ID, inFront: Bool) {
        shown.append(Shown(id: id, inFront: inFront))
        if followsFront, inFront { front = .littleArc(id) }
    }
    func dismissLittleArcWindow(_ id: LittleArcWindow.ID) { dismissed.append(id) }
    func presentPrivateWindow(_ window: PrivateWindowModel) { privateWindows.append(window) }
    func presentDevToolsWindow(for tabID: Tab.ID) { devTools.append("present") }
    func dismissDevToolsWindow(for tabID: Tab.ID) { devTools.append("dismiss") }
    func focusBrowserWindow(_ id: SidebarWindowID) {
        focused.append(id)
        if followsFront { front = .browser(id) }
    }
    func frontWindow() -> FrontWindow? { front }
    func window(forLittleArc id: LittleArcWindow.ID) -> NSWindow? { littleArcWindows[id] }
    func presentBrowserWindow() { browserWindows += 1 }
    func closeBrowserWindow(_ id: SidebarWindowID?) { closedBrowserWindows.append(id) }
}
