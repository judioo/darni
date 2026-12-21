import XCTest
@testable import SidebarModel

/// A close never loads a page (owner, 2026-12-14). Closing the tab on screen
/// loaded the tab below it: a Today tab took the selection from a closed row
/// whether its page was loaded or not, and selecting a tab loads it. Once the
/// automatic unload worked (merge eab760b68), the tab below was often unloaded.
/// Now the selection goes to the nearest row below with a live page, else the
/// nearest above, else nothing (the window is blank, as Arc's empty state).
final class CloseLoadsNoPageTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(string: "https://\(name).test/")! }

    /// One space with the Today tabs `names` from the top down. A tab in
    /// `unloaded` has no live page (`isTabOpen` says no).
    private func makeStore(_ names: [String], unloaded: Set<String>) -> (SidebarStore, [String: Tab]) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        var tabs: [String: Tab] = [:]
        // A new Today tab goes to the top.
        for name in names.reversed() {
            tabs[name] = store.addTab(kind: .today, title: name, url: url(name))
        }
        let unloadedIDs = Set(unloaded.compactMap { tabs[$0]?.id })
        store.isTabOpen = { !unloadedIDs.contains($0) }
        XCTAssertEqual(store.displayTabs().map(\.title), names)
        return (store, tabs)
    }

    /// The owner's report: the tab below the closed one was unloaded.
    func testClosingTheShownTabPassesAnUnloadedTodayTabBelowIt() {
        let (store, tabs) = makeStore(["shown", "below", "third"], unloaded: ["below"])
        store.selectTab(tabs["shown"]!.id)

        store.closeTab(tabs["shown"]!.id)
        XCTAssertNotEqual(store.selectedItemID, tabs["below"]!.id, "selecting the unloaded tab would load it")
        XCTAssertEqual(store.selectedItemID, tabs["third"]!.id, "the nearest row below with a live page")
    }

    func testWithNothingLoadedBelowTheNearestLoadedRowAboveTakesTheSelection() {
        let (store, tabs) = makeStore(["top", "above", "shown", "below", "last"], unloaded: ["below", "last"])
        store.selectTab(tabs["shown"]!.id)

        store.closeTab(tabs["shown"]!.id)
        XCTAssertEqual(store.selectedItemID, tabs["above"]!.id, "the nearest loaded row above, not the top one")
    }

    func testWithNothingLoadedAnywhereTheWindowIsBlank() {
        let (store, tabs) = makeStore(["above", "shown", "below"], unloaded: ["above", "below"])
        store.selectTab(tabs["shown"]!.id)

        store.closeTab(tabs["shown"]!.id)
        XCTAssertNil(store.selectedItemID, "no row loads by itself")
        XCTAssertNil(store.selectedTab)
    }

    /// A split shows every pane: selecting one with no live pane would load them.
    func testASplitWithNoLivePaneIsPassedAndOneWithALivePaneTakesTheSelection() throws {
        let (store, tabs) = makeStore(["shown", "left", "right", "third"], unloaded: ["left", "right"])
        let split = try XCTUnwrap(store.createSplit(tabIDs: [tabs["left"]!.id, tabs["right"]!.id], orientation: .horizontal))
        XCTAssertEqual(store.displayEntries().map(\.id), [tabs["shown"]!.id, split.id, tabs["third"]!.id])
        store.selectTab(tabs["shown"]!.id)

        store.closeTab(tabs["shown"]!.id)
        XCTAssertEqual(store.selectedItemID, tabs["third"]!.id, "the split's panes are both unloaded")

        // With a live pane the split is a row with a live page.
        let open = tabs["left"]!.id
        store.isTabOpen = { $0 == open }
        store.closeTab(tabs["third"]!.id)
        XCTAssertEqual(store.selectedItemID, split.id)
    }

    /// ⌘W on a Favourite unloads it: the same rule picks what is shown next.
    func testUnloadingAFavoritePassesAnUnloadedTodayTab() {
        let (store, tabs) = makeStore(["below", "third"], unloaded: ["below"])
        let favorite = store.addTab(kind: .favorite, title: "Fav", url: url("fav"))
        store.selectTab(favorite.id)

        XCTAssertTrue(store.unloadFavorite(favorite.id))
        XCTAssertEqual(store.selectedItemID, tabs["third"]!.id)
    }

    /// ⌘W on a top-level pin unloads it and Arc shows the first Today tab: the
    /// first one with a live page here, else nothing.
    func testUnloadingATopLevelPinSelectsTheFirstLoadedTodayTabElseNothing() {
        let (store, tabs) = makeStore(["first", "second"], unloaded: ["first"])
        let pin = store.addTab(kind: .pinned, title: "Pin", url: url("pin"))
        store.selectTab(pin.id)

        XCTAssertTrue(store.unloadPinnedTab(pin.id))
        XCTAssertEqual(store.selectedItemID, tabs["second"]!.id, "not the unloaded first Today tab")

        store.isTabOpen = { _ in false }
        store.selectTab(pin.id)
        XCTAssertTrue(store.unloadPinnedTab(pin.id))
        XCTAssertNil(store.selectedItemID, "no Today tab has a live page")
    }
}
