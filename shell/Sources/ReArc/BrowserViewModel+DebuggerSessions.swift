import CoreGraphics
import Foundation
import SidebarModel

/// DB-01: what the person sees while an extension debugs a tab. The engine says
/// when each chrome.debugger session starts and ends; the shell marks the page
/// (an edge and a strip with Stop), the tab's sidebar row, and the icon of a
/// space that is not on screen, so a session in a hidden space can be seen.
extension BrowserViewModel {
    func debuggerSessionAttached(_ session: DebuggerSession) {
        debuggerSessions.attached(session)
        // What the page shows from now on (Claude's cursor) is the tab's, not its site's icon.
        if let tabID = session.tabID { faviconStore.tabControlled(tabID) }
        debuggerLog?(DebuggerSessionText.logLine(.attach, session))
        noteExtensionUse(session)
    }

    /// Security's ruling of 2026-12-22 (d83037db7): an installed extension's
    /// attach is use of the tab for tab sleep. Its idle time restarts
    /// (`tabExtensionUse`); it is no hold and needs no detach, so a tab whose
    /// extension died sleeps after one idle period. Only the engine's
    /// debugger_sessions event comes here, with the extension's ID: a page
    /// cannot attach chrome.debugger. A tab asleep is woken, as any use
    /// wakes it: the extension's commands need a running page. Private
    /// windows' tabs have no tab sleep, so nothing is noted for them.
    private func noteExtensionUse(_ session: DebuggerSession) {
        guard let tabID = session.tabID, !session.extensionID.isEmpty, store.tab(withID: tabID) != nil else { return }
        // A time in the future counts as now: it can't hold a tab awake (security, 5b77aa3ff).
        let used = min(session.startedAt, Date())
        tabExtensionUse[tabID] = max(tabExtensionUse[tabID] ?? used, used)
        if isTabFrozen(tabID) { thawTab(tabID, reason: .due) }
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

    /// Turn Off <Extension>: offered only after a Stop, when the extension attached again, and
    /// reached only from the person's click on the strip (security: no script, AppleScript or
    /// extension path). Disable only, in the session's profile; never uninstall.
    func turnOffDebuggingExtension(_ session: DebuggerSession) {
        debuggerLog?(DebuggerSessionText.logLine(.turnOff, session))
        switch turnOffExtension?(session.extensionID, session.engineProfileID) ?? .unavailable {
        case .turnedOff:
            return
        case .managed:
            let name = session.extensionName.isEmpty ? extensionToastName(session.extensionID) : session.extensionName
            showToast(DebuggerSessionText.managed(name), systemImage: "lock.fill")
        case .unavailable:
            // An engine without the call: the extension's own page, whose switch turns it off.
            if let url = URL(string: "chrome://extensions/?id=\(session.extensionID)") { _ = openInNewTab(url) }
        }
    }

    /// The room the strip over `tabs` takes above a notice drawn under it: none without a
    /// session on them, one row, and the Turn Off row too while it is offered.
    func debuggerStripRoom(overTabs tabs: [UUID]) -> CGFloat {
        guard tabs.contains(where: debuggerSessions.isDebugged) else { return 0 }
        return DebuggerStripMetrics.room(offersTurnOff: tabs.contains { !debuggerSessions.reattachedAfterStop(onTab: $0).isEmpty })
    }

    /// Spaces holding a controlled tab: their icon is marked in the space switcher.
    var debuggedSpaceIDs: Set<Space.ID> {
        Set(debuggerSessions.debuggedTabIDs.compactMap { store.spaceContaining(tabID: $0) })
    }
}

/// What the engine said to Turn Off (tab/115).
enum ExtensionTurnOffResult: Equatable {
    case turnedOff
    /// The management policy keeps it on (a policy install), or it is Darni's own component.
    case managed
    /// No such call in this engine, or the extension or profile is gone.
    case unavailable
}
