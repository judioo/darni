import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// DB-01 on the shell side: the engine's attach and detach reach the model;
/// the tab's row, its space's icon and the page strip read it; Stop asks the
/// engine to end each session on the tab. The engine glue is in
/// ChromiumExtensionHost (not compiled here); these are the model's calls.
@MainActor
final class DebuggerMarkerShellTests: XCTestCase {
    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a"), Space(name: "Work", sortRank: "b")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-db01-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-db01-\(UUID().uuidString)")!
        return model
    }

    private func claude(_ id: UInt64, on tab: UUID?) -> DebuggerSession {
        DebuggerSession(id: id, tabID: tab, extensionID: "fcoeoabgfenejglbffodgkkbkcdhcgfn", extensionName: "Claude")
    }

    func testAttachMarksTheTabAndItsSpaceAndDetachClearsBoth() throws {
        let model = makeModel()
        let store = model.store
        let work = try XCTUnwrap(store.spaces.first { $0.name == "Work" })
        let tab = store.addTab(kind: .today, title: "Plan", url: URL(string: "https://example.com/plan")!, in: work.id)

        model.debuggerSessionAttached(claude(1, on: tab.id))
        XCTAssertEqual(model.controllingSessions(onTab: tab.id).map(\.id), [1])
        XCTAssertEqual(model.debuggedSpaceIDs, [work.id], "the hidden space's icon is marked")
        XCTAssertEqual(DebuggerSessionText.rowHelp(model.controllingSessions(onTab: tab.id)),
                       "Claude is controlling this tab. Open the tab to stop it.")

        model.debuggerSessionDetached(1)
        XCTAssertTrue(model.controllingSessions(onTab: tab.id).isEmpty)
        XCTAssertTrue(model.debuggedSpaceIDs.isEmpty)
    }

    func testStopAsksTheEngineToEndEverySessionOnTheTabAndNoOther() throws {
        let model = makeModel()
        let store = model.store
        let tab = store.addTab(kind: .today, title: "A", url: URL(string: "https://example.com/a")!, in: store.activeSpaceID)
        let other = store.addTab(kind: .today, title: "B", url: URL(string: "https://example.com/b")!, in: store.activeSpaceID)
        var stopped: [UInt64] = []
        model.stopDebuggerSession = { stopped.append($0) }
        model.debuggerSessionAttached(claude(1, on: tab.id))
        model.debuggerSessionAttached(DebuggerSession(id: 2, tabID: tab.id, extensionID: "hehggadaopoacecdllhhajmbjkdcmajg",
                                                      extensionName: "ChatGPT"))
        model.debuggerSessionAttached(claude(3, on: other.id))

        model.stopDebugging(tab: tab.id)
        XCTAssertEqual(Set(stopped), [1, 2])
        XCTAssertEqual(model.controllingSessions(onTab: tab.id).count, 2, "the marks go when the engine's detach arrives, not before")
        model.debuggerSessionDetached(1)
        model.debuggerSessionDetached(2)
        XCTAssertTrue(model.controllingSessions(onTab: tab.id).isEmpty)
        XCTAssertEqual(model.controllingSessions(onTab: other.id).map(\.id), [3])
    }

    func testASessionWithNoTabIsStoppedFromTheAppNotice() {
        let model = makeModel()
        var stopped: [UInt64] = []
        model.stopDebuggerSession = { stopped.append($0) }
        model.debuggerSessionAttached(claude(9, on: nil))
        XCTAssertTrue(model.debuggedSpaceIDs.isEmpty)
        model.stopDebuggingWithoutTab()
        XCTAssertEqual(stopped, [9])
    }

    func testADebuggedRowIsDrawnByTheSwiftUIRowWithItsMark() throws {
        let model = makeModel()
        let store = model.store
        let tab = store.addTab(kind: .today, title: "A", url: URL(string: "https://example.com/a")!, in: store.activeSpaceID)
        let chrome = ThemeChromeColors(theme: .default, dark: false)
        XCTAssertFalse(PlainRowState.read(id: tab.id, model: model, spaceID: store.activeSpaceID, chrome: chrome).needsHosting)
        model.debuggerSessionAttached(claude(1, on: tab.id))
        XCTAssertTrue(PlainRowState.read(id: tab.id, model: model, spaceID: store.activeSpaceID, chrome: chrome).needsHosting,
                      "the plain AppKit row hands over to the SwiftUI row, which draws the debugger mark")
    }

    func testTheStripReadsTheShownPanes() throws {
        let model = makeModel()
        let store = model.store
        let tab = store.addTab(kind: .today, title: "A", url: URL(string: "https://example.com/a")!, in: store.activeSpaceID)
        store.selectTab(tab.id)
        model.debuggerSessionAttached(claude(1, on: tab.id))
        let shown = Array(model.visibleTabIDs(in: store.keyWindowID))
        XCTAssertEqual(shown, [tab.id])
        XCTAssertEqual(DebuggerSessionText.strip(shown.flatMap { model.controllingSessions(onTab: $0) }), "Claude is controlling this tab")
    }

    /// tab/115 (security MERGE-DB-01-shell-159): Turn Off calls the engine with the session's own
    /// profile (a container is its own), disable only; a managed extension is said; no engine call,
    /// the extension's page.
    func testTurnOffCallsTheEngineWithTheSessionsProfile() throws {
        let model = makeModel()
        let store = model.store
        let tab = store.addTab(kind: .today, title: "A", url: URL(string: "https://example.com/a")!, in: store.activeSpaceID)
        let session = DebuggerSession(id: 4, tabID: tab.id, extensionID: "fcoeoabgfenejglbffodgkkbkcdhcgfn",
                                      extensionName: "Claude", engineProfileID: 7)
        model.debuggerSessionAttached(session)
        var calls: [(String, UInt64)] = []
        var answer = ExtensionTurnOffResult.turnedOff
        model.turnOffExtension = { id, profile in calls.append((id, profile)); return answer }
        model.turnOffDebuggingExtension(session)
        XCTAssertEqual(calls.map(\.0), ["fcoeoabgfenejglbffodgkkbkcdhcgfn"])
        XCTAssertEqual(calls.map(\.1), [7], "the session's profile, not the active one")
        XCTAssertNil(model.toast)

        answer = .managed
        model.turnOffDebuggingExtension(session)
        XCTAssertEqual(model.toast?.message, "Claude is managed by your organisation and can\u{2019}t be turned off here")

        // No engine call: the extension's own page opens instead.
        model.turnOffExtension = nil
        model.turnOffDebuggingExtension(session)
        XCTAssertEqual(store.selectedTab?.url.absoluteString, "chrome://extensions/?id=fcoeoabgfenejglbffodgkkbkcdhcgfn")
    }
}
