import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// Closing a tab loads no page (owner, 2026-12-14). In the 12-14 build closing
/// the tab on screen loaded the tab below it: a Today tab took the selection
/// whether its page was loaded or not, and selecting a tab loads it. Now the
/// selection goes to the nearest tab below with a live page, else the nearest
/// above, else nothing: the window is blank, as after Unload Tab
/// (`UnloadToBlankTests`). An unloaded tab is never asked to load.
final class CloseLoadsNoPageShellTests: XCTestCase {
    private typealias Made = (model: BrowserViewModel, tabs: [String: Tab], engines: [String: SleepEngine])

    private func makeBareModel(_ store: SidebarStore) -> BrowserViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-close-no-load-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-close-no-load-\(UUID().uuidString)")!
        return model
    }

    /// One space with the Today tabs `names` from the top down, each with a
    /// loaded page (a `SleepEngine`). Then those in `discarded` are unloaded as
    /// the automatic unload does it (the page discarded, the engine kept), and
    /// those in `never` lose their engine (never loaded, or a WebKit unload).
    /// `shown` is selected: it is the tab on screen.
    private func makeModel(_ names: [String], shown: String = "shown", discarded: Set<String> = [],
                           never: Set<String> = [], favorite: String? = nil) -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = makeBareModel(store)
        var tabs: [String: Tab] = [:]
        var engines: [String: SleepEngine] = [:]
        for name in names.reversed() {
            let tab = store.addTab(kind: .today, title: name, url: URL(string: "https://\(name).test/")!)
            tabs[name] = tab
            if !never.contains(name) {
                let engine = SleepEngine(url: tab.url)
                model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
                engines[name] = engine
            }
        }
        if let favorite {
            let tab = store.addTab(kind: .favorite, title: favorite, url: URL(string: "https://\(favorite).test/")!)
            tabs[favorite] = tab
            let engine = SleepEngine(url: tab.url)
            model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
            engines[favorite] = engine
        }
        model.selectTab(tabs[shown]!.id)
        for name in discarded { model.unloadTab(tabs[name]!.id, cause: .automatic) }
        model.selectTab(tabs[shown]!.id)
        for name in discarded { XCTAssertTrue(model.isTabUnloaded(tabs[name]!.id), name) }
        for engine in engines.values { engine.calls = [] }
        XCTAssertEqual(store.selectedItemID, tabs[shown]!.id)
        return (model, tabs, engines)
    }

    private func engine(_ model: BrowserViewModel, _ tab: Tab) -> (any WebEngine)? {
        model.engineHost.engine(forTabID: tab.id, profileID: model.profileID(for: tab))
    }

    /// Nothing loaded: no call to a discarded page, no engine for a tab that had none.
    private func checkNothingLoaded(_ made: Made, discarded: [String], never: [String],
                                    file: StaticString = #filePath, line: UInt = #line) {
        for name in discarded {
            XCTAssertEqual(made.engines[name]!.calls, [], "\(name): its page is not asked to load", file: file, line: line)
            XCTAssertTrue(made.model.isTabUnloaded(made.tabs[name]!.id), "\(name) stays unloaded", file: file, line: line)
            XCTAssertFalse(made.model.store.isSelected(made.tabs[name]!.id, inSpace: made.model.store.activeSpaceID),
                           "\(name) is not selected", file: file, line: line)
        }
        for name in never {
            XCTAssertNil(engine(made.model, made.tabs[name]!), "\(name): no engine is made", file: file, line: line)
        }
    }

    // MARK: The owner's report: the tab below is unloaded

    /// ⌘W, the row's ✕ and a page that closes itself all close the tab the same way.
    private func checkClosingTheShownTabPassesUnloadedTabsBelow(_ close: (BrowserViewModel, Tab) -> Void,
                                                                file: StaticString = #filePath, line: UInt = #line) {
        let made = makeModel(["shown", "below", "cold", "third"], discarded: ["below"], never: ["cold"])
        let (model, tabs, engines) = made

        close(model, tabs["shown"]!)
        XCTAssertNil(model.store.tab(withID: tabs["shown"]!.id), "the tab closed", file: file, line: line)
        XCTAssertEqual(model.store.selectedItemID, tabs["third"]!.id, "the nearest tab below with a live page", file: file, line: line)
        XCTAssertEqual(model.selectedTab(in: nil)?.id, tabs["third"]!.id, file: file, line: line)
        XCTAssertEqual(engines["third"]!.calls.filter { $0 == "load" || $0 == "reload" }, [],
                       "its page was loaded already", file: file, line: line)
        checkNothingLoaded(made, discarded: ["below"], never: ["cold"], file: file, line: line)
    }

    func testCommandWClosingTheShownTabLoadsNoUnloadedTabBelow() {
        checkClosingTheShownTabPassesUnloadedTabsBelow { model, _ in model.closeSelectedTab() }
    }

    func testTheRowsCloseButtonClosingTheShownTabLoadsNoUnloadedTabBelow() {
        checkClosingTheShownTabPassesUnloadedTabsBelow { model, tab in model.closeTabFromRow(tab.id) }
    }

    func testAShownPageThatClosesItselfLoadsNoUnloadedTabBelow() {
        checkClosingTheShownTabPassesUnloadedTabsBelow { model, tab in
            XCTAssertEqual(model.tabPageClosed(tab.id), .tabClosed)
        }
    }

    // MARK: Nothing loaded below; nothing loaded at all

    func testWithEveryTabBelowUnloadedTheNearestLoadedTabAboveIsShown() {
        let made = makeModel(["top", "above", "shown", "below", "cold"], discarded: ["below"], never: ["cold"])
        let (model, tabs, engines) = made

        model.closeSelectedTab()
        XCTAssertEqual(model.store.selectedItemID, tabs["above"]!.id, "the nearest tab above with a live page")
        XCTAssertEqual(model.selectedTab(in: nil)?.id, tabs["above"]!.id)
        XCTAssertEqual(engines["above"]!.calls.filter { $0 == "load" || $0 == "reload" }, [])
        XCTAssertEqual(engines["top"]!.calls, [])
        checkNothingLoaded(made, discarded: ["below"], never: ["cold"])
    }

    func testWithNoTabLoadedAnywhereTheWindowIsBlank() {
        let made = makeModel(["above", "shown", "below", "cold"], discarded: ["above", "below"], never: ["cold"])
        let (model, tabs, _) = made

        model.closeSelectedTab()
        XCTAssertNil(model.store.tab(withID: tabs["shown"]!.id))
        XCTAssertNil(model.store.selectedItemID, "nothing is selected")
        XCTAssertNil(model.selectedTab(in: nil), "the window shows no tab")
        XCTAssertNil(model.focusedEngine(in: nil))
        XCTAssertEqual(model.tabIDsShownOrRemembered, [], "no tab is on screen")
        checkNothingLoaded(made, discarded: ["above", "below"], never: ["cold"])
    }

    // MARK: The other ways a shown tab goes

    /// ⌘W on a Favourite unloads it and keeps it in the strip.
    func testUnloadingTheShownFavoriteLoadsNoUnloadedTabBelow() {
        let made = makeModel(["below", "third"], shown: "fav", discarded: ["below"], favorite: "fav")
        let (model, tabs, engines) = made

        model.closeSelectedTab()
        XCTAssertNotNil(model.store.tab(withID: tabs["fav"]!.id), "the Favourite stays")
        XCTAssertEqual(model.store.selectedItemID, tabs["third"]!.id)
        XCTAssertEqual(engines["third"]!.calls.filter { $0 == "load" || $0 == "reload" }, [])
        checkNothingLoaded(made, discarded: ["below"], never: [])
    }

    /// A sign-in tab that closes itself goes back to the tab that opened it: not
    /// when that tab was unloaded meanwhile, as that would load it.
    func testAPageThatClosesItselfDoesNotLoadItsUnloadedOpener() {
        let made = makeModel(["shown", "below", "third", "opener"], discarded: ["below", "opener"])
        let (model, tabs, engines) = made
        model.tabOpeners.record(tabs["shown"]!.id, openedBy: tabs["opener"]!.id)

        XCTAssertEqual(model.tabPageClosed(tabs["shown"]!.id), .tabClosed)
        XCTAssertEqual(model.store.selectedItemID, tabs["third"]!.id, "the usual rule, as when the opener has gone")
        XCTAssertEqual(engines["third"]!.calls.filter { $0 == "load" || $0 == "reload" }, [])
        checkNothingLoaded(made, discarded: ["below", "opener"], never: [])
    }
}
