import Foundation
import SidebarModel

/// DB-01: what the person sees while an extension debugs a tab. The engine says
/// when each chrome.debugger session starts and ends; the shell marks the page
/// (an edge and a strip with Stop), the tab's sidebar row, and the icon of a
/// space that is not on screen, so a session in a hidden space can be seen.
extension BrowserViewModel {
    func debuggerSessionAttached(_ session: DebuggerSession) {
        debuggerSessions.attached(session)
        debuggerLog?(DebuggerSessionText.logLine(.attach, session))
    }

    /// `reason`: the engine's (0 ended, 1 stopped).
    func debuggerSessionDetached(_ id: UInt64, reason: UInt32 = 0) {
        guard let session = debuggerSessions.detached(id) else { return }
        debuggerLog?(DebuggerSessionText.logLine(.detach, session, reason: reason))
    }

    /// The sessions on a tab (a sidebar tab or a Little Darni window, by its ID), oldest first.
    func controllingSessions(onTab id: UUID) -> [DebuggerSession] {
        debuggerSessions.sessions(onTab: id)
    }

    /// Stop on the strip: every session on that tab ends, as Chrome's Cancel does. Only these
    /// sessions: an extension may attach again, and then the strip also offers Turn Off.
    func stopDebugging(tab id: UUID) {
        stop(debuggerSessions.sessions(onTab: id))
    }

    /// Stop on the app-level notice: the sessions with no tab.
    func stopDebuggingWithoutTab() {
        stop(debuggerSessions.withoutTab)
    }

    private func stop(_ sessions: [DebuggerSession]) {
        debuggerSessions.noteStopped(sessions.map(\.extensionID))
        for session in sessions {
            debuggerLog?(DebuggerSessionText.logLine(.stop, session))
            stopDebuggerSession(session.id)
        }
    }

    /// Turn Off <Extension>: offered only after a Stop, when the extension attached again.
    func turnOffDebuggingExtension(_ extensionID: String) {
        if let turnOffExtension {
            turnOffExtension(extensionID)
        } else if let url = URL(string: "chrome://extensions/?id=\(extensionID)") {
            // No engine switch yet: the extension's own page, whose switch turns it off.
            _ = openInNewTab(url)
        }
    }

    /// Spaces holding a controlled tab: their icon is marked in the space switcher.
    var debuggedSpaceIDs: Set<Space.ID> {
        Set(debuggerSessions.debuggedTabIDs.compactMap { store.spaceContaining(tabID: $0) })
    }
}
