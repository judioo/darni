#if REARC_CHROMIUM
import Foundation
import ReArcEngine
import SidebarModel

/// DB-01 (tab/112, ABI 1.78 `debugger_sessions`): the engine tells the shell of
/// every chrome.debugger session, from attach to detach; the model marks the
/// tab and the shell's Stop is the engine's ReArcDebuggerStop (Chrome's
/// Cancel). The engine's tab is mapped to the shell's by its engine's shell
/// ID: a sidebar tab (a container's too), a Little Darni window or a private
/// window. A target with no tab, or one the shell does not show, is said at the
/// app level. Main thread only.
@MainActor
final class ChromiumDebuggerSessions {
    private static weak var current: ChromiumDebuggerSessions?
    private weak var model: BrowserViewModel?
    private let runtime: ChromiumRuntime

    init(model: BrowserViewModel, runtime: ChromiumRuntime) {
        self.model = model
        self.runtime = runtime
    }

    func install() {
        guard runtime.capabilities.debuggerSessions, let model else { return }
        Self.current = self
        model.stopDebuggerSession = { ReArcDebuggerStop($0) }
        model.debuggerLog = { RotatingLog.append($0, to: RotatingLog.debuggerURL) }
        // tab/115: Turn Off through the engine, in the session's profile (only from the strip's button).
        if runtime.capabilities.extensionDisable {
            model.turnOffExtension = { extensionID, profileID in
                switch ReArcProfileDisableExtension(profileID, extensionID) {
                case ReArcStatus(REARC_OK): return .turnedOff
                case ReArcStatus(REARC_INVALID_STATE), ReArcStatus(REARC_INVALID_ARGUMENT): return .managed
                default: return .unavailable
                }
            }
        }
        ReArcEngineSetDebuggerCallback({ _, event in
            guard let event else { return }
            let copy = event.pointee
            let extensionID = copy.extension_id.map { String(cString: $0) } ?? ""
            let name = copy.extension_name.map { String(cString: $0) } ?? ""
            MainActor.assumeIsolated { ChromiumDebuggerSessions.current?.handle(copy, extensionID: extensionID, name: name) }
        }, nil)
        // Sessions already open when the shell starts or reattaches (security PRE §1).
        _ = ReArcDebuggerGetSessions({ _, event in
            guard let event else { return }
            let copy = event.pointee
            let extensionID = copy.extension_id.map { String(cString: $0) } ?? ""
            let name = copy.extension_name.map { String(cString: $0) } ?? ""
            MainActor.assumeIsolated { ChromiumDebuggerSessions.current?.handle(copy, extensionID: extensionID, name: name) }
        }, nil)
    }

    private func handle(_ event: ReArcDebuggerEvent, extensionID: String, name: String) {
        guard let model else { return }
        if event.kind == 1 {
            model.debuggerSessionDetached(event.session_id, reason: event.detach_reason)
            return
        }
        let tabID = event.tab_id == 0 ? nil : runtime.engine(forTab: event.tab_id)?.shellID
        model.debuggerSessionAttached(DebuggerSession(id: event.session_id, tabID: tabID, extensionID: extensionID,
                                                      extensionName: name.isEmpty ? (model.extensions.name(of: extensionID) ?? "") : name,
                                                      engineProfileID: event.profile_id))
    }
}
#endif
