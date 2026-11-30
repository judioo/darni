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
        XCTAssertEqual(names, ["Helper (aaaaaa)", "Helper (bbbbbb)"])
        XCTAssertEqual(DebuggerSessionText.names([session(1, tab, "x", "")]), ["An extension"])
    }
}
