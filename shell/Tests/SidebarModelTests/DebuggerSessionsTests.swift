import XCTest
@testable import SidebarModel

/// DB-01: what the shell keeps of the engine's debugger sessions, and what it says.
final class DebuggerSessionsTests: XCTestCase {
    private let tab = UUID(), other = UUID()
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func session(_ id: UInt64, _ tabID: UUID?, _ extensionID: String = "fcoeoabgfenejglbffodgkkbkcdhcgfn",
                         _ name: String = "Claude", at offset: TimeInterval = 0) -> DebuggerSession {
        DebuggerSession(id: id, tabID: tabID, extensionID: extensionID, extensionName: name, startedAt: t0.addingTimeInterval(offset))
    }

    func testAttachShowsAndDetachHides() {
        var sessions = DebuggerSessions()
        XCTAssertFalse(sessions.isDebugged(tab))
        sessions.attached(session(1, tab))
        XCTAssertTrue(sessions.isDebugged(tab))
        XCTAssertEqual(sessions.debuggedTabIDs, [tab])
        XCTAssertEqual(sessions.detached(1)?.id, 1)
        XCTAssertFalse(sessions.isDebugged(tab))
        XCTAssertTrue(sessions.isEmpty)
        XCTAssertNil(sessions.detached(1), "a second detach of the same session does nothing")
    }

    func testTwoExtensionsOnOneTabAreTwoSessionsOldestFirst() {
        var sessions = DebuggerSessions()
        sessions.attached(session(2, tab, "hehggadaopoacecdllhhajmbjkdcmajg", "ChatGPT", at: 5))
        sessions.attached(session(1, tab, at: 0))
        XCTAssertEqual(sessions.sessions(onTab: tab).map(\.id), [1, 2])
        sessions.detached(1)
        XCTAssertEqual(sessions.sessions(onTab: tab).map(\.extensionName), ["ChatGPT"], "the other session keeps the mark")
    }

    func testAClosedTabTakesItsSessionsAndNoOthers() {
        var sessions = DebuggerSessions()
        sessions.attached(session(1, tab))
        sessions.attached(session(2, other))
        sessions.tabClosed(tab)
        XCTAssertEqual(sessions.debuggedTabIDs, [other])
    }

    func testASessionWithNoTabIsSaidAtTheAppLevel() {
        var sessions = DebuggerSessions()
        sessions.attached(session(7, nil))
        XCTAssertTrue(sessions.debuggedTabIDs.isEmpty)
        XCTAssertEqual(sessions.withoutTab.map(\.id), [7])
        XCTAssertEqual(DebuggerSessionText.appNotice(sessions.withoutTab), "Claude is using the debugger outside your tabs")
    }

    func testTheStripNamesTheExtensions() {
        XCTAssertNil(DebuggerSessionText.strip([]))
        XCTAssertEqual(DebuggerSessionText.strip([session(1, tab)]), "Claude is controlling this tab")
        XCTAssertEqual(DebuggerSessionText.strip([session(1, tab), session(2, tab, "hehggadaopoacecdllhhajmbjkdcmajg", "ChatGPT", at: 1)]),
                       "Claude and ChatGPT are controlling this tab")
        XCTAssertEqual(DebuggerSessionText.strip([session(1, tab), session(2, tab, "b", "B", at: 1), session(3, tab, "c", "C", at: 2)]),
                       "Claude and 2 other extensions are controlling this tab")
        // One extension with two sessions (a tab and its frame) is named once.
        XCTAssertEqual(DebuggerSessionText.strip([session(1, tab), session(2, tab, at: 1)]), "Claude is controlling this tab")
        XCTAssertEqual(DebuggerSessionText.rowHelp([session(1, tab)]), "Claude is controlling this tab. Open the tab to stop it.")
    }

    func testTwoExtensionsWithOneNameAreToldApartAndANamelessOneIsAnExtension() {
        let names = DebuggerSessionText.names([session(1, tab, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "Helper"),
                                               session(2, tab, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "Helper", at: 1)])
        XCTAssertEqual(names, ["Helper (aaaaaaaaaaaa)", "Helper (bbbbbbbbbbbb)"])
        // Two IDs that share their first 6 characters are still told apart (security: at least 12).
        let close = DebuggerSessionText.names([session(1, tab, "fcoeoaxxxxxxxxxxxxxxxxxxxxxxxxxx", "Claude"),
                                               session(2, tab, "fcoeoabgfenejglbffodgkkbkcdhcgfn", "Claude", at: 1)])
        XCTAssertEqual(close, ["Claude (fcoeoaxxxxxx)", "Claude (fcoeoabgfene)"])
        XCTAssertGreaterThanOrEqual(DebuggerSessionText.inlineIDLength, 12)
        XCTAssertEqual(DebuggerSessionText.names([session(1, tab, "x", "")]), ["An extension"])
    }

    /// Security PRE §1: Stop ends one session; a reattach shows again at once and offers Turn Off.
    func testAReattachAfterStopIsShownAtOnceWithTurnOff() {
        var sessions = DebuggerSessions()
        sessions.attached(session(1, tab))
        XCTAssertTrue(sessions.reattachedAfterStop(onTab: tab).isEmpty, "no Turn Off before a Stop")
        sessions.noteStopped(["fcoeoabgfenejglbffodgkkbkcdhcgfn"])
        sessions.detached(1)
        sessions.attached(session(2, tab, at: 1))
        XCTAssertTrue(sessions.isDebugged(tab), "no cool-down: the mark is back at once")
        XCTAssertEqual(sessions.reattachedAfterStop(onTab: tab).map(\.id), [2])
        XCTAssertEqual(DebuggerSessionText.turnOffLabel(session(2, tab)), "Turn Off Claude")
    }

    func testTheDetailsAlwaysGiveTheIDAndTheLogHasNoAddress() {
        let details = DebuggerSessionText.details([session(1, tab)])
        XCTAssertTrue(details.contains("Claude (fcoeoabgfenejglbffodgkkbkcdhcgfn)"))
        let line = DebuggerSessionText.logLine(.detach, session(1, tab), reason: 1)
        XCTAssertEqual(line, "debugger detach extension=fcoeoabgfenejglbffodgkkbkcdhcgfn tab=\(tab.uuidString) session=1 reason=stopped")
        XCTAssertFalse(line.contains("http"))
        XCTAssertEqual(DebuggerSessionText.logLine(.attach, session(3, nil)),
                       "debugger attach extension=fcoeoabgfenejglbffodgkkbkcdhcgfn tab=none session=3")
    }
}
