import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// Unloading the tab on screen leaves its window blank (owner, 2026-11-30).
/// Unload Tab and the Task Manager's Unload moved the selection to the next
/// tab, and selecting a tab loads it: each unload loaded the tab below, down
/// the list, and freed nothing. Now the window that shows the tab keeps its
/// space with nothing selected, no other tab is selected or loaded, the tab
/// stays in the sidebar as unloaded, and choosing it loads it again.
final class UnloadToBlankTests: XCTestCase {
    private typealias Made = (model: BrowserViewModel, tabs: [String: Tab], engines: [String: SleepEngine])

    private func makeBareModel(_ store: SidebarStore) -> BrowserViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-unload-blank-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-unload-blank-\(UUID().uuidString)")!
        return model
    }

    @discardableResult
    private func adopt(_ model: BrowserViewModel, _ tab: Tab) -> SleepEngine {
        let engine = SleepEngine(url: tab.url)
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        return engine
    }

    /// One space with the tabs `names` from the top of Today down. Each has a
    /// loaded page (a `SleepEngine`) but those in `notLoaded`. The first is
    /// selected: it is the tab on screen.
    private func makeModel(_ names: [String], notLoaded: Set<String> = []) -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = makeBareModel(store)
        var tabs: [String: Tab] = [:]
        var engines: [String: SleepEngine] = [:]
        // A new Today tab goes to the top.
        for name in names.reversed() {
            let tab = store.addTab(kind: .today, title: name, url: URL(string: "https://\(name).test/")!)
            tabs[name] = tab
            if !notLoaded.contains(name) { engines[name] = adopt(model, tab) }
        }
        model.selectTab(tabs[names[0]]!.id)
        for engine in engines.values { engine.calls = [] }
        XCTAssertEqual(store.displayTabs().map(\.title), names)
        return (model, tabs, engines)
    }

    private func engine(_ model: BrowserViewModel, _ tab: Tab) -> (any WebEngine)? {
        model.engineHost.engine(forTabID: tab.id, profileID: model.profileID(for: tab))
    }

    private func events(_ model: BrowserViewModel, _ tab: Tab) -> [String] {
        (model.taskManager.history[TaskManagerStack.historyKey(sidebarID: tab.id.uuidString)]?.events ?? [])
            .map { "\($0.kind.rawValue) \($0.cause.rawValue)" }
    }

    /// Spins the main queue until `condition` holds (a refused discard is tried again a moment later).
    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 5) {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    // MARK: The sidebar's Unload Tab and the Task Manager's Unload

    /// The owner's recording: the tab on screen, the tab below it (loaded), and one never loaded.
    private func checkUnloadingTheShownTabLeavesTheWindowBlank(cause: TaskManagerTabEvent.Cause?, file: StaticString = #filePath,
                                                               line: UInt = #line) {
        let (model, tabs, engines) = makeModel(["shown", "below", "third", "cold"], notLoaded: ["cold"])
        let store = model.store
        model.taskManager.startPolling()
        defer { model.taskManager.stopPolling() }
        let shown = tabs["shown"]!
        let unload = { (tab: Tab) in
            if let cause { model.unloadTab(tab.id, cause: cause) } else { model.unloadTab(tab.id) }
        }
        XCTAssertTrue(model.isTabShownOrRemembered(shown.id), file: file, line: line)

        unload(shown)
        XCTAssertNil(store.selectedItemID, "nothing is selected", file: file, line: line)
        XCTAssertNil(model.selectedTab(in: nil), "the window shows no tab", file: file, line: line)
        XCTAssertNil(model.focusedEngine(in: nil), file: file, line: line)
        XCTAssertFalse(store.isSelected(tabs["below"]!.id, inSpace: store.activeSpaceID), "the tab below is not selected", file: file, line: line)
        XCTAssertEqual(model.tabIDsShownOrRemembered, [], "no tab is on screen", file: file, line: line)

        // The page went, and the tab stayed where it was.
        XCTAssertEqual(engines["shown"]!.calls, ["discard"], file: file, line: line)
        XCTAssertTrue(model.isTabUnloaded(shown.id), "its row dims", file: file, line: line)
        XCTAssertFalse(model.canUnloadTab(shown.id), file: file, line: line)
        XCTAssertEqual(store.displayTabs().map(\.title), ["shown", "below", "third", "cold"], file: file, line: line)
        XCTAssertEqual(events(model, shown), ["unloaded \((cause ?? .sidebar).rawValue)"], file: file, line: line)

        // Nothing else loaded: no page asked to load, no engine made for a tab that had none.
        for name in ["below", "third"] { XCTAssertEqual(engines[name]!.calls, [], name, file: file, line: line) }
        XCTAssertNil(engine(model, tabs["cold"]!), "no engine was made for a tab that was not loaded", file: file, line: line)
        XCTAssertEqual(Set(model.engineHost.allTabEngines().map(\.0)), Set(["shown", "below", "third"].map { tabs[$0]!.id }),
                       file: file, line: line)

        // The recording went on: the next tab unloaded too, and still nothing loads.
        unload(tabs["below"]!)
        XCTAssertEqual(engines["below"]!.calls, ["discard"], file: file, line: line)
        XCTAssertNil(store.selectedItemID, file: file, line: line)
        XCTAssertEqual(engines["third"]!.calls, [], "the unloads do not go down the list", file: file, line: line)
        XCTAssertEqual(engines["shown"]!.calls, ["discard"], "and the first is not loaded again", file: file, line: line)
        XCTAssertNil(engine(model, tabs["cold"]!), file: file, line: line)
        XCTAssertTrue(model.canUnloadTab(tabs["third"]!.id), "the third tab's page is as it was", file: file, line: line)
    }

    func testTheSidebarsUnloadTabOnTheShownTabLeavesTheWindowBlankAndLoadsNoOtherTab() {
        checkUnloadingTheShownTabLeavesTheWindowBlank(cause: nil)
    }

    func testTheTaskManagersUnloadOnTheShownTabLeavesTheWindowBlankAndLoadsNoOtherTab() {
        checkUnloadingTheShownTabLeavesTheWindowBlank(cause: .taskManager)
    }

    func testUnloadingAHiddenTabChangesNoSelection() {
        for cause in [TaskManagerTabEvent.Cause.sidebar, .taskManager] {
            let (model, tabs, engines) = makeModel(["shown", "hidden", "cold"], notLoaded: ["cold"])
            model.unloadTab(tabs["hidden"]!.id, cause: cause)
            XCTAssertEqual(model.store.selectedItemID, tabs["shown"]!.id, "\(cause)")
            XCTAssertEqual(model.selectedTab(in: nil)?.id, tabs["shown"]!.id)
            XCTAssertEqual(model.tabIDsShownOrRemembered, [tabs["shown"]!.id])
            XCTAssertEqual(engines["shown"]!.calls, [], "the tab on screen is not touched")
            XCTAssertEqual(engines["hidden"]!.calls, ["discard"])
            XCTAssertTrue(model.isTabUnloaded(tabs["hidden"]!.id))
            XCTAssertNil(engine(model, tabs["cold"]!))
        }
    }

    // MARK: The discard

    /// The engine refuses to discard a page whose view is still in a window. The blank window
    /// drops the view on its next update, so the retry finds the tab off screen and the page goes.
    func testADiscardRefusedWhileThePageWasOnScreenSucceedsOnceTheWindowIsBlank() {
        let (model, tabs, engines) = makeModel(["shown", "below"])
        let shown = tabs["shown"]!, engine = engines["shown"]!
        engine.discardAnswer = .refusedForNow
        model.discardRetryDelays = [0.01, 0.01, 0.01]
        model.unloadTab(shown.id, cause: .taskManager)
        XCTAssertNil(model.store.selectedItemID, "the window is blank before the page goes")
        XCTAssertFalse(model.isTabInAWindow(shown.id), "so the retry is not held back as for a tab on screen")
        XCTAssertFalse(model.isTabShownOrRemembered(shown.id))
        XCTAssertEqual(engine.calls, ["discard"])
        XCTAssertFalse(model.isTabUnloaded(shown.id), "refused: the page is still there")

        // The view has left the window.
        engine.discardAnswer = .discarded
        waitUntil { engine.isDiscarded }
        XCTAssertEqual(engine.calls.last, "discard")
        XCTAssertGreaterThan(engine.count("discard"), 1, "tried again (\(BrowserViewModel.discardRetryDelays) s after a refusal)")
        XCTAssertTrue(model.isTabUnloaded(shown.id))
        XCTAssertTrue(self.engine(model, shown) === engine, "discarded in place: the engine is kept")
        XCTAssertNil(model.store.selectedItemID)
        XCTAssertEqual(engines["below"]!.calls, [], "nothing loaded meanwhile")
    }

    /// WebKit, and Chromium without the feature, cannot discard: the engine is dropped.
    func testAnEngineThatCannotDiscardIsDroppedAndTheWindowIsBlank() {
        let (model, tabs, engines) = makeModel(["shown", "below"], notLoaded: ["shown"])
        let shown = tabs["shown"]!
        model.engineHost.adopt(PlainEngine(url: shown.url), for: shown, profileID: model.profileID(for: shown))
        model.unloadTab(shown.id)
        XCTAssertNil(engine(model, shown), "the engine went")
        XCTAssertTrue(model.isTabUnloaded(shown.id))
        XCTAssertNil(model.store.selectedItemID)
        XCTAssertNotNil(model.store.tab(withID: shown.id))
        XCTAssertEqual(engines["below"]!.calls, [])
    }

    // MARK: Choosing the tab again

    func testChoosingTheUnloadedTabLoadsItAgainAndTheWindowShowsIt() throws {
        let (model, tabs, engines) = makeModel(["shown", "below"], notLoaded: ["shown"])
        let shown = tabs["shown"]!
        model.engineHost.adopt(PlainEngine(url: shown.url), for: shown, profileID: model.profileID(for: shown))
        model.unloadTab(shown.id, cause: .taskManager)
        XCTAssertNil(engine(model, shown))
        XCTAssertNil(model.store.selectedItemID)

        model.selectTab(shown.id)
        XCTAssertEqual(model.store.selectedItemID, shown.id)
        XCTAssertEqual(model.selectedTab(in: nil)?.id, shown.id)
        XCTAssertFalse(model.isTabUnloaded(shown.id), "shown, so loaded again")
        XCTAssertEqual(try XCTUnwrap(engine(model, shown)).currentURL, shown.url, "a new page at the tab's address")
        XCTAssertEqual(engines["below"]!.calls, [])
    }

    func testChoosingADiscardedTabShowsItAndItIsNoLongerHeldAsUnloaded() {
        let (model, tabs, engines) = makeModel(["shown", "below"])
        let shown = tabs["shown"]!
        model.taskManager.startPolling()
        defer { model.taskManager.stopPolling() }
        model.unloadTab(shown.id)
        XCTAssertEqual(engines["shown"]!.calls, ["discard"])
        model.selectTab(shown.id)
        XCTAssertEqual(model.store.selectedItemID, shown.id)
        XCTAssertTrue(model.isTabShownOrRemembered(shown.id), "on screen again: the engine loads a discarded page it shows")
        XCTAssertTrue(engine(model, shown) === engines["shown"]!, "the same engine, with its history")
        XCTAssertEqual(events(model, shown), ["unloaded sidebar", "loaded shown"])
    }

    // MARK: A split

    /// A pane of the split on screen: the split leaves the screen as a whole and the window is
    /// blank. The other pane keeps its page; no row outside the split is selected or loaded.
    func testUnloadingAPaneOfTheShownSplitLeavesTheWindowBlankAndKeepsTheOtherPanesPage() throws {
        let (model, tabs, engines) = makeModel(["left", "right", "outside", "cold"], notLoaded: ["cold"])
        let store = model.store
        let split = try XCTUnwrap(store.createSplit(tabIDs: [tabs["left"]!.id, tabs["right"]!.id], orientation: .horizontal))
        model.selectSplit(split.id, focusTabID: tabs["left"]!.id)
        for engine in engines.values { engine.calls = [] }
        XCTAssertEqual(model.tabIDsShownOrRemembered, [tabs["left"]!.id, tabs["right"]!.id])

        for cause in [TaskManagerTabEvent.Cause.taskManager, .sidebar] {
            model.unloadTab(tabs["right"]!.id, cause: cause)
            XCTAssertNil(store.selectedItemID, "\(cause): the window is blank, not on the next row outside the split")
            XCTAssertNil(model.activeSplit(in: nil))
            XCTAssertEqual(model.tabIDsShownOrRemembered, [])
            XCTAssertEqual(engines["right"]!.calls, ["discard"], "the pane's page went")
            XCTAssertTrue(model.isTabUnloaded(tabs["right"]!.id))
            XCTAssertEqual(engines["left"]!.calls, [], "the other pane's page is as it was")
            XCTAssertTrue(model.canUnloadTab(tabs["left"]!.id), "still loaded")
            XCTAssertEqual(engines["outside"]!.calls, [], "the row outside the split is not loaded")
            XCTAssertNil(engine(model, tabs["cold"]!))
            XCTAssertEqual(store.split(withID: split.id)?.tabs.map(\.id), [tabs["left"]!.id, tabs["right"]!.id], "the split is as it was")
            XCTAssertEqual(store.split(withID: split.id)?.focusTabID, tabs["left"]!.id)

            // Choosing the split's row shows both panes again.
            model.selectSplit(split.id)
            XCTAssertEqual(store.selectedItemID, split.id)
            XCTAssertEqual(model.tabIDsShownOrRemembered, [tabs["left"]!.id, tabs["right"]!.id])
            // The made-up engine stays discarded; a second unload has nothing to do, so put its page back.
            engines["right"]!.isDiscarded = false
            for engine in engines.values { engine.calls = [] }
        }
    }

    /// A split that is not on screen: a pane's unload changes nothing a window shows.
    func testUnloadingAPaneOfAHiddenSplitChangesNoSelection() throws {
        let (model, tabs, engines) = makeModel(["left", "right", "outside"])
        let store = model.store
        let split = try XCTUnwrap(store.createSplit(tabIDs: [tabs["left"]!.id, tabs["right"]!.id], orientation: .horizontal))
        model.selectTab(tabs["outside"]!.id)
        for engine in engines.values { engine.calls = [] }
        model.unloadTab(tabs["right"]!.id, cause: .taskManager)
        XCTAssertEqual(store.selectedItemID, tabs["outside"]!.id)
        XCTAssertEqual(engines["right"]!.calls, ["discard"])
        XCTAssertEqual(engines["outside"]!.calls, [])
        XCTAssertNotNil(store.split(withID: split.id))
    }

    // MARK: Several windows

    /// Home (the key window's space) and Work, where two more windows are. Both show Work's
    /// tab `shared`; `older` is Work's other loaded tab, the one a returning space would show.
    private func makeThreeWindows() -> (model: BrowserViewModel, key: SidebarWindowID, b: SidebarWindowID, c: SidebarWindowID,
                                        tabs: [String: Tab], engines: [String: SleepEngine]) {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
        let model = makeBareModel(store)
        let home = store.activeSpaceID
        let work = store.addSpace(name: "Work")
        var tabs: [String: Tab] = [:]
        var engines: [String: SleepEngine] = [:]
        for (name, space) in [("homeTab", home), ("older", work.id), ("shared", work.id)] {
            let tab = store.addTab(kind: .today, title: name, url: URL(string: "https://\(name).test/")!, in: space)
            tabs[name] = tab
            engines[name] = adopt(model, tab)
        }
        let key = SidebarWindowID(), b = SidebarWindowID(), c = SidebarWindowID()
        store.registerWindow(b, spaceID: work.id)
        store.windowBecameKey(b)
        model.selectTab(tabs["older"]!.id)
        model.selectTab(tabs["shared"]!.id)
        store.registerWindow(c, spaceID: work.id)
        store.registerWindow(key, spaceID: home)
        store.windowBecameKey(key)
        model.selectTab(tabs["homeTab"]!.id)
        for engine in engines.values { engine.calls = [] }
        return (model, key, b, c, tabs, engines)
    }

    func testEveryWindowThatShowsTheTabGoesBlankAndTheOthersKeepTheirs() {
        for cause in [TaskManagerTabEvent.Cause.taskManager, .sidebar] {
            let (model, key, b, c, tabs, engines) = makeThreeWindows()
            let shared = tabs["shared"]!
            XCTAssertEqual(model.selectedTab(in: b)?.id, shared.id)
            XCTAssertEqual(model.selectedTab(in: c)?.id, shared.id, "two windows show the same tab")
            XCTAssertTrue(model.isTabShownOrRemembered(shared.id))
            XCTAssertTrue(model.isTabInAWindow(shared.id))
            // As the engine answers while the page's view is still in the windows.
            engines["shared"]!.discardAnswer = .refusedForNow
            model.discardRetryDelays = [0.01, 0.01, 0.01]

            model.unloadTab(shared.id, cause: cause)
            XCTAssertFalse(model.isTabInAWindow(shared.id), "no window shows it")
            XCTAssertTrue(model.isTabShownOrRemembered(shared.id), "Work, off the key window's screen, would still show it: that does not hold the unload")
            engines["shared"]!.discardAnswer = .discarded
            waitUntil { engines["shared"]!.isDiscarded }
            XCTAssertNil(model.selectedItemID(in: b), "\(cause)")
            XCTAssertNil(model.selectedItemID(in: c), "not Work's other loaded tab")
            XCTAssertEqual(model.space(in: b).name, "Work", "each window keeps its space")
            XCTAssertEqual(model.space(in: c).name, "Work")
            XCTAssertEqual(model.selectedTab(in: key)?.id, tabs["homeTab"]!.id, "the key window keeps its tab")
            XCTAssertEqual(model.store.selectedItemID, tabs["homeTab"]!.id)
            XCTAssertFalse(model.isTabShownOrRemembered(shared.id))
            // Work, back on screen in a window of its own, would show its loaded tab focused last
            // (`older` counts as on screen for that); no window shows it now, and nothing loads it.
            XCTAssertEqual(model.tabIDsShownOrRemembered, [tabs["homeTab"]!.id, tabs["older"]!.id])

            XCTAssertEqual(Set(engines["shared"]!.calls), ["discard"])
            XCTAssertTrue(model.isTabUnloaded(shared.id), "discarded on a retry")
            XCTAssertEqual(engines["older"]!.calls, [], "nothing else loaded")
            XCTAssertEqual(engines["homeTab"]!.calls, [])

            // Made key, the window is still blank: the space does not fall back to its other tab.
            model.store.windowBecameKey(c)
            XCTAssertNil(model.store.selectedItemID)
            XCTAssertEqual(engines["older"]!.calls, [])
        }
    }

    func testAWindowThatIsNotKeyGoesBlankWhenItsTabIsUnloaded() {
        let (model, tabs, engines) = makeModel(["first", "second"])
        let store = model.store
        let a = SidebarWindowID(), b = SidebarWindowID()
        store.registerWindow(a)
        store.windowBecameKey(a)
        model.selectTab(tabs["first"]!.id)
        store.registerWindow(b)
        store.windowBecameKey(b)
        model.selectTab(tabs["second"]!.id)
        for engine in engines.values { engine.calls = [] }
        // b is key (the Task Manager's window is not a browser window: the last one stays key).
        model.unloadTab(tabs["first"]!.id, cause: .taskManager)
        XCTAssertNil(model.selectedItemID(in: a), "the window that showed it is blank")
        XCTAssertEqual(model.selectedItemID(in: b), tabs["second"]!.id, "the key window keeps its tab")
        XCTAssertEqual(engines["first"]!.calls, ["discard"])
        XCTAssertEqual(engines["second"]!.calls, [])
    }

    // MARK: A space off screen that would show the tab

    /// Two spaces, a favorite shown last in both, on screen in `A` (the window's space).
    private func makeFavoriteShownLastInTwoSpaces() -> (model: BrowserViewModel, favorite: Tab, engine: SleepEngine, other: SleepEngine) {
        let store = SidebarStore(spaces: [Space(name: "A", sortRank: "a")])
        let model = makeBareModel(store)
        let a = store.activeSpaceID
        let b = store.addSpace(name: "B")
        let favorite = store.addTab(kind: .favorite, title: "Favorite", url: URL(string: "https://favorite.test/")!)
        let engine = adopt(model, favorite)
        let other = adopt(model, store.addTab(kind: .today, title: "Other", url: URL(string: "https://other.test/")!, in: a))
        store.selectSpace(b.id)
        model.selectTab(favorite.id)
        store.selectSpace(a)
        model.selectTab(favorite.id)
        XCTAssertEqual(store.selectedItemID(inSpace: b.id), favorite.id, "B would show it too")
        engine.calls = []
        other.calls = []
        model.discardRetryDelays = [0.01, 0.01, 0.01]
        return (model, favorite, engine, other)
    }

    /// The retry of the person's unload waits for a window only. A space off screen that
    /// remembers the tab kept it "on screen", so the retry never ran: the window was blank
    /// and the page stayed loaded.
    func testATabAnotherSpaceWouldShowIsStillDiscardedOnceItsWindowIsBlank() {
        let (model, favorite, engine, other) = makeFavoriteShownLastInTwoSpaces()
        engine.discardAnswer = .refusedForNow
        model.unloadTab(favorite.id, cause: .taskManager)
        XCTAssertNil(model.store.selectedItemID)
        XCTAssertFalse(model.isTabInAWindow(favorite.id))
        XCTAssertTrue(model.isTabShownOrRemembered(favorite.id), "space B would show it")
        XCTAssertFalse(model.isTabUnloaded(favorite.id), "refused while its view was in the window")

        engine.discardAnswer = .discarded
        waitUntil { engine.isDiscarded }
        XCTAssertTrue(model.isTabUnloaded(favorite.id))
        XCTAssertNil(model.store.selectedItemID)
        XCTAssertEqual(other.calls, [], "nothing loaded")
    }

    /// A page the engine never lets go (it asks "Leave site?"): the person's unload drops its engine after the retries.
    func testAPageThatKeepsRefusingIsDroppedOnceItsWindowIsBlank() {
        let (model, favorite, engine, other) = makeFavoriteShownLastInTwoSpaces()
        engine.discardAnswer = .refusedForNow
        model.unloadTab(favorite.id)
        waitUntil { self.engine(model, favorite) == nil }
        XCTAssertNil(self.engine(model, favorite), "dropped after \(engine.count("discard")) refusals")
        XCTAssertEqual(engine.count("discard"), 4, "asked, and three more times")
        XCTAssertTrue(model.isTabUnloaded(favorite.id))
        XCTAssertNil(model.store.selectedItemID)
        XCTAssertNotNil(model.store.tab(withID: favorite.id))
        XCTAssertEqual(other.calls, [])
    }

    /// The window shows the tab again before the retry: the page stays.
    func testChoosingTheTabAgainBeforeTheRetryKeepsItsPage() {
        let (model, tabs, engines) = makeModel(["shown", "below"])
        let shown = tabs["shown"]!, engine = engines["shown"]!
        engine.discardAnswer = .refusedForNow
        model.discardRetryDelays = [0.05, 0.05, 0.05]
        model.unloadTab(shown.id)
        model.selectTab(shown.id)
        engine.discardAnswer = .discarded
        let waited = expectation(description: "the retries' time has passed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
        XCTAssertEqual(engine.count("discard"), 1, "not asked again while a window shows it")
        XCTAssertFalse(engine.isDiscarded)
        XCTAssertEqual(model.store.selectedItemID, shown.id)
    }

    /// The automatic unload's retry has the same rule since 2026-12-14: only a window that
    /// shows the tab keeps its page. A tab that became a space's own tab before the retry (an
    /// extension made it active there) is on no screen while no window shows that space; the
    /// wider rule kept one tab of every space nobody was looking at loaded for good.
    func testTheAutomaticUnloadsRetryGoesOnForATabOnlyASpaceOffScreenWouldShow() {
        let store = SidebarStore(spaces: [Space(name: "A", sortRank: "a")])
        let model = makeBareModel(store)
        model.tabUnloadThreshold = .fourHours
        let a = store.activeSpaceID
        let b = store.addSpace(name: "B")
        let front = store.addTab(kind: .today, title: "Front", url: URL(string: "https://front.test/")!, in: a)
        let shownInB = store.addTab(kind: .today, title: "Shown in B", url: URL(string: "https://b.test/")!, in: b.id)
        let idle = store.addTab(kind: .today, title: "Idle", url: URL(string: "https://idle.test/")!, in: b.id)
        let engines = [front, shownInB, idle].map { adopt(model, $0) }
        store.selectSpace(b.id)
        model.selectTab(shownInB.id)
        store.selectSpace(a)
        model.selectTab(front.id)
        let now = Date()
        model.tabLastShown[idle.id] = now.addingTimeInterval(-6 * 3600)
        engines[2].discardAnswer = .refusedForNow
        model.discardRetryDelays = [0.05, 0.05, 0.05]
        XCTAssertEqual(model.runAutoUnload(now: now), [idle.id])
        XCTAssertTrue(store.selectTabInItsSpace(idle.id), "now the tab B shows when it comes back")
        XCTAssertFalse(model.isTabInAWindow(idle.id))
        XCTAssertTrue(model.isTabShownOrRemembered(idle.id))
        engines[2].discardAnswer = .discarded
        waitUntil { engines[2].isDiscarded }
        XCTAssertTrue(engines[2].isDiscarded, "discarded on a retry")
        XCTAssertTrue(model.isTabUnloaded(idle.id))
        XCTAssertEqual(engines[1].count("discard"), 0, "the tab B showed before was seen a moment ago")
    }

    /// A window shows the tab again before the automatic unload's retry: the page stays.
    func testTheAutomaticUnloadsRetryLeavesATabAWindowShowsAgain() {
        let (model, tabs, engines) = makeModel(["shown", "idle"])
        model.tabUnloadThreshold = .fourHours
        let idle = tabs["idle"]!, engine = engines["idle"]!
        let now = Date()
        model.tabLastShown[idle.id] = now.addingTimeInterval(-6 * 3600)
        engine.discardAnswer = .refusedForNow
        model.discardRetryDelays = [0.05, 0.05, 0.05]
        XCTAssertEqual(model.runAutoUnload(now: now), [idle.id])
        model.selectTab(idle.id)
        engine.discardAnswer = .discarded
        let waited = expectation(description: "the retries' time has passed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
        XCTAssertEqual(engine.count("discard"), 1, "not asked again while a window shows it")
        XCTAssertFalse(engine.isDiscarded, "left loaded")
    }

    // MARK: What stays as it was

    /// Unload N Tabs never takes a tab off the screen: it skips it.
    func testUnloadNTabsStillSkipsTheTabOnScreen() {
        let (model, tabs, engines) = makeModel(["shown", "hidden"])
        model.tabLastShown[tabs["hidden"]!.id] = Date().addingTimeInterval(-3600)
        let result = model.unloadTabs([tabs["shown"]!.id, tabs["hidden"]!.id])
        XCTAssertEqual(result.done, 1)
        XCTAssertEqual(result.skipped, [.onScreen])
        XCTAssertEqual(model.store.selectedItemID, tabs["shown"]!.id, "the window is as it was")
        XCTAssertEqual(engines["shown"]!.calls, [])
        XCTAssertEqual(engines["hidden"]!.calls, ["discard"])
    }

    /// The automatic unload never unloads the tab on screen.
    func testTheAutomaticUnloadLeavesTheTabOnScreenAndItsWindow() {
        let (model, tabs, engines) = makeModel(["shown", "hidden"])
        model.tabUnloadThreshold = .fourHours
        let now = Date()
        for tab in tabs.values { model.tabLastShown[tab.id] = now.addingTimeInterval(-6 * 3600) }
        XCTAssertEqual(model.runAutoUnload(now: now), [tabs["hidden"]!.id])
        XCTAssertEqual(model.store.selectedItemID, tabs["shown"]!.id)
        XCTAssertEqual(engines["shown"]!.calls, [])
    }
}
