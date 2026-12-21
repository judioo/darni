import XCTest
@testable import ReArc
@testable import SidebarModel

/// What holds each live page's engine, as the Task Manager lists the page
/// (`BrowserViewModel.taskManagerPageHolders`): a tab of a space with tab
/// sleep's State, the open Peek, a Little Darni window, a private window, a
/// spare page. A page held by none of these is a leftover in Darni's stack.
/// Pre-flight of 2026-11-28: a Peek and a Little Darni window in use were
/// "Tab: <title>" with no State. Engines here are WebKit's (no Chromium in swift test).
final class TaskManagerPageHoldersTests: XCTestCase {
    private func makeModel() -> (model: BrowserViewModel, front: Tab, back: Tab) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-holders-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        let front = store.addTab(kind: .today, title: "Front", url: URL(string: "https://front.test/")!)
        let back = store.addTab(kind: .today, title: "Back", url: URL(string: "https://back.test/")!)
        for tab in [front, back] { _ = model.engineHost.engine(for: tab, profileID: model.profileID(for: tab)) }
        model.selectTab(front.id)
        return (model, front, back)
    }

    private func key(_ engine: any WebEngine) -> ObjectIdentifier { ObjectIdentifier(engine as AnyObject) }

    private func holders(_ model: BrowserViewModel) -> [ObjectIdentifier: TaskManagerPageHolder] {
        model.taskManagerPageHolders(sleep: model.taskManagerTabSleep().byTab)
    }

    private func engine(_ model: BrowserViewModel, _ tab: Tab) throws -> any WebEngine {
        try XCTUnwrap(model.engineHost.engine(forTabID: tab.id, profileID: model.profileID(for: tab)))
    }

    // MARK: Every page the shell holds has a holder

    func testATabOfASpaceHasTabSleepsState() throws {
        let (model, front, back) = makeModel()
        let all = holders(model)
        let sleep = model.taskManagerTabSleep().byTab
        XCTAssertEqual(all[key(try engine(model, front))], .sidebarTab(try XCTUnwrap(sleep[front.id])))
        XCTAssertEqual(all[key(try engine(model, back))], .sidebarTab(try XCTUnwrap(sleep[back.id])))
    }

    func testBothPanesOfASplitHaveTabSleepsState() throws {
        let (model, front, back) = makeModel()
        let split = try XCTUnwrap(model.store.splitTab(back.id, with: front.id))
        model.selectSplit(split.id, focusTabID: front.id)
        let sleep = model.taskManagerTabSleep().byTab
        let all = holders(model)
        for tab in [front, back] {
            guard case .sidebarTab(let state)? = all[key(try engine(model, tab))] else {
                return XCTFail("\(tab.title): \(String(describing: all[key(try engine(model, tab))]))")
            }
            XCTAssertEqual(state, sleep[tab.id], tab.title)
        }
    }

    func testAPeekInUseIsAPeek() throws {
        let (model, _, _) = makeModel()
        model.showPeek(url: URL(string: "https://peek.test/page")!)
        let peek = try XCTUnwrap(model.peekEngine)
        XCTAssertEqual(holders(model)[key(peek)], .page(.peek))
    }

    func testALittleDarniWindowInUseIsALittleDarniWindow() {
        let (model, _, _) = makeModel()
        let record = model.openLittleArc(url: URL(string: "https://little.test/")!)
        let little = model.littleArcEngine(for: record.id)
        XCTAssertEqual(holders(model)[key(little)], .page(.littleDarni))
    }

    func testAPrivateWindowsPageIsAPrivateWindowsPage() {
        let (model, _, _) = makeModel()
        let window = model.openPrivateWindow(url: URL(string: "https://private.test/")!)
        XCTAssertEqual(holders(model)[key(window.engine)], .page(.privateWindow))
    }

    func testTheSparePagesAreSpares() throws {
        let (model, _, _) = makeModel()
        model.engineHost.prepareTransientEngines(profileID: model.store.activeProfileID)
        let all = holders(model)
        let spares = model.engineHost.spareEngines
        XCTAssertEqual(spares.map(\.name).sorted(), ["Little Darni", "Peek"])
        for spare in spares { XCTAssertEqual(all[key(spare.engine)], .spare(spare.name)) }
        // A spare that a Peek takes is the Peek from then on.
        model.showPeek(url: URL(string: "https://peek.test/")!)
        let peek = try XCTUnwrap(model.peekEngine)
        XCTAssertEqual(holders(model)[key(peek)], .page(.peek))
    }

    // MARK: A page nothing holds

    func testATabsEngineOfAnotherProfileIsNotTheTab() throws {
        let (model, _, back) = makeModel()
        // As after a move to another profile, before the next reconcile drops it.
        let stale = model.engineHost.engine(for: back, profileID: UUID())
        XCTAssertNil(holders(model)[key(stale)], "never the State of the tab's current page")
        XCTAssertNotNil(holders(model)[key(try engine(model, back))])
    }

    /// A page Darni closed is let go at once: its engine goes (the Chromium tab closes with
    /// it), so no leftover stays behind. Only something outside the shell (the self-test's
    /// own references) can keep one alive, and it is then a leftover, never a tab.
    func testAClosedPeekLittleDarniWindowPrivateWindowOrTabLeavesNoPageBehind() throws {
        let (model, _, back) = makeModel()
        weak var peek: AnyObject?
        weak var little: AnyObject?
        weak var privatePage: AnyObject?
        weak var closedTab: AnyObject?
        var held: [ObjectIdentifier] = []
        try autoreleasepool {
            model.showPeek(url: URL(string: "https://peek.test/")!)
            let peekEngine = try XCTUnwrap(model.peekEngine)
            peek = peekEngine as AnyObject
            let record = model.openLittleArc(url: URL(string: "https://little.test/")!)
            let littleEngine = model.littleArcEngine(for: record.id)
            little = littleEngine as AnyObject
            let window = model.openPrivateWindow(url: URL(string: "https://private.test/")!)
            privatePage = window.engine as AnyObject
            closedTab = try engine(model, back) as AnyObject
            held = [key(peekEngine), key(littleEngine), key(window.engine), key(try engine(model, back))]

            model.dismissPeek(animated: false)
            model.closeLittleArcWindow(record.id)
            model.privateWindowClosed(window.id)
            model.closeTab(back.id)
            let all = holders(model)
            XCTAssertTrue(held.allSatisfy { all[$0] == nil }, "a closed page is held by nothing of Darni's")
        }
        XCTAssertNil(peek, "the dismissed Peek's engine is gone")
        XCTAssertNil(little, "the closed Little Darni window's engine is gone")
        XCTAssertNil(privatePage, "the closed private window's engine is gone")
        XCTAssertNil(closedTab, "the closed tab's engine is gone")
    }

    // MARK: The inspector's words

    func testTheInspectorSaysWhyAPageInUseCannotSleepOrUnload() {
        let stack = TaskManagerStack(id: "tab/9", kind: .tab, title: "Peek: Wikipedia", name: "Wikipedia", icon: .tab(9), profile: "",
                                     members: [], sleep: TaskManagerTabSleep(state: .inUse(.peek)), tab: .engine(9))
        let why = TaskManagerTabState.inUse(.peek).explanation
        XCTAssertEqual(TaskManagerTabControlsCard.unavailable(stack, action: "sleep"), why)
        XCTAssertEqual(TaskManagerTabControlsCard.unavailable(stack, action: "unload"), why)
        XCTAssertEqual(TaskManagerTabControlsCard.sleepUnavailable(TaskManagerTabSleep(state: .inUse(.littleDarni))), .notNow)
        XCTAssertEqual(TaskManagerTabControlsCard.symbol(.inUse(.privateWindow)), "macwindow")
    }

    /// A tab the automatic unload leaves for its unsaved input: the inspector's Unload says
    /// what the person's own unload costs, and a refusal names the hold, not "can't now".
    func testTheInspectorSaysWhatAnUnloadHoldMeans() {
        func stack(_ sleep: TaskManagerTabSleep) -> TaskManagerStack {
            TaskManagerStack(id: "tab/7", kind: .tab, title: "Mail", name: "Mail", icon: .tab(7), profile: "",
                             members: [], sleep: sleep, tab: .engine(7))
        }
        let base = "Takes the page out of memory now. It loads again when you show it."
        let unsaved = stack(TaskManagerTabSleep(state: .sleeping, idle: 7200, unloadHold: .unsavedChanges))
        XCTAssertEqual(TaskManagerTabControlsCard.unloadHelp(unsaved), base + " The page has something unsaved: unloading it here loses it.")
        XCTAssertEqual(TaskManagerTabControlsCard.unavailable(unsaved, action: "unload"), TabUnloadHold.unsavedChanges.explanation)
        let kept = stack(TaskManagerTabSleep(state: .active, idle: 7200, unloadHold: .keptFromAutoArchive))
        XCTAssertEqual(TaskManagerTabControlsCard.unloadHelp(kept), base)
        XCTAssertEqual(TaskManagerTabControlsCard.unavailable(kept, action: "unload"), TabUnloadHold.keptFromAutoArchive.explanation)
        let plain = stack(TaskManagerTabSleep(state: .sleeping, idle: 7200))
        XCTAssertEqual(TaskManagerTabControlsCard.unloadHelp(plain), base)
        XCTAssertEqual(TaskManagerTabControlsCard.unavailable(plain, action: "unload"), "Can't unload this tab now.")
        // The State column's cell is the same words.
        XCTAssertEqual(TaskManagerRows.rows([unsaved]).first?.text(for: .state), "Sleeping: unsaved changes")
    }
}
