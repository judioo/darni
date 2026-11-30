import Foundation
import SidebarModel

/// DB-01: what the person sees while an extension debugs a tab. The engine says
/// when each chrome.debugger session starts and ends; the shell marks the page
/// (an edge and a strip with Stop), the tab's sidebar row, and the icon of a
/// space that is not on screen, so a session in a hidden space can be seen.
extension BrowserViewModel {
    func debuggerSessionAttached(_ session: DebuggerSession) {
        debuggerSessions.attached(session)
    }

    func debuggerSessionDetached(_ id: UInt64) {
        debuggerSessions.detached(id)
    }

    /// The sessions on a tab (a sidebar tab or a Little Darni window, by its ID), oldest first.
    func controllingSessions(onTab id: UUID) -> [DebuggerSession] {
        debuggerSessions.sessions(onTab: id)
    }

    /// Stop on the strip: every session on that tab ends, as Chrome's Cancel does.
    func stopDebugging(tab id: UUID) {
        for session in debuggerSessions.sessions(onTab: id) { stopDebuggerSession(session.id) }
    }

    /// Stop on the app-level notice: the sessions with no tab.
    func stopDebuggingWithoutTab() {
        for session in debuggerSessions.withoutTab { stopDebuggerSession(session.id) }
    }

    /// Spaces holding a controlled tab: their icon is marked in the space switcher.
    var debuggedSpaceIDs: Set<Space.ID> {
        Set(debuggerSessions.debuggedTabIDs.compactMap { store.spaceContaining(tabID: $0) })
    }
}
