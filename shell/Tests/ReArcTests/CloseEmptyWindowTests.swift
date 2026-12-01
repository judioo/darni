import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// ⌘W in a browser window that shows nothing closes the window, as in Arc
/// (1615 clips, point 8: in a new window from ⌘N it did nothing, and only ⇧⌘W
/// closed the window). With something selected ⌘W is the selection's, as before.
@MainActor
final class CloseEmptyWindowTests: XCTestCase {
    private func makeModel() -> (model: BrowserViewModel, presenter: RecordingWindowPresenter) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-close-empty-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-close-empty-\(UUID().uuidString)")!
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        return (model, presenter)
    }

    private func addTab(_ model: BrowserViewModel, _ name: String) -> Tab {
        let tab = model.store.addTab(kind: .today, title: name, url: URL(string: "https://\(name).test/")!)
        model.engineHost.adopt(SleepEngine(url: tab.url), for: tab, profileID: model.profileID(for: tab))
        return tab
    }

    /// Two browser windows on one space: the first shows `tab`, the second is new and key.
    private func twoWindows() -> (model: BrowserViewModel, presenter: RecordingWindowPresenter, tab: Tab, first: SidebarWindowID, second: SidebarWindowID) {
        let (model, presenter) = makeModel()
        let first = SidebarWindowID(), second = SidebarWindowID()
        model.store.registerWindow(first)
        model.store.windowBecameKey(first)
        let tab = addTab(model, "shown")
        model.selectTab(tab.id)
        // File › New Window: a second window on the same space, key, with nothing selected.
        model.store.registerWindow(second)
        model.store.windowBecameKey(second)
        XCTAssertEqual(model.store.keyWindowID, second)
        XCTAssertNil(model.selectedItemID(in: second), "a new window starts with nothing selected")
        XCTAssertEqual(model.selectedItemID(in: first), tab.id)
        return (model, presenter, tab, first, second)
    }

    func testCommandWInANewEmptyWindowClosesTheWindow() {
        let (model, presenter, tab, first, second) = twoWindows()
        XCTAssertTrue(model.closeShortcutClosesWindow(in: second))
        XCTAssertEqual(model.closeTabMenuTitle, "Close Window", "the menu says what ⌘W will do")
        model.closeSelectedTab()
        XCTAssertEqual(presenter.closedBrowserWindows, [second])
        XCTAssertNotNil(model.store.tab(withID: tab.id), "the tab in the other window was closed")
        XCTAssertEqual(model.selectedItemID(in: first), tab.id)
        XCTAssertTrue(model.store.archivedTabs.isEmpty)
    }

    /// The menu's ⌘W in the SwiftUI app and a private window's route come through the same place.
    func testThePrivateWindowRouteClosesAnEmptyBrowserWindowToo() {
        let (model, presenter, _, _, second) = twoWindows()
        model.closeSelectedTabOrPrivateWindow()
        XCTAssertEqual(presenter.closedBrowserWindows, [second])
    }

    func testCommandWInAWindowThatShowsATabClosesTheTabAndKeepsTheWindow() {
        let (model, presenter, tab, first, _) = twoWindows()
        model.store.windowBecameKey(first)
        XCTAssertFalse(model.closeShortcutClosesWindow(in: first))
        XCTAssertNotEqual(model.closeTabMenuTitle, "Close Window")
        model.closeSelectedTab()
        XCTAssertNil(model.store.tab(withID: tab.id), "⌘W did not archive the selected tab")
        XCTAssertEqual(presenter.closedBrowserWindows, [], "the window closed with its tab")
    }

    /// The tab closed, its window shows nothing: ⌘W again closes the window, as in Arc.
    func testASecondCommandWAfterTheLastShownTabClosesTheWindow() {
        let (model, presenter) = makeModel()
        let window = SidebarWindowID()
        model.store.registerWindow(window)
        model.store.windowBecameKey(window)
        let tab = addTab(model, "only")
        model.selectTab(tab.id)
        model.closeSelectedTab()
        XCTAssertEqual(presenter.closedBrowserWindows, [])
        XCTAssertNil(model.selectedItemID(in: window))
        model.closeSelectedTab()
        // The last browser window closes too: Darni keeps running, as with ⇧⌘W.
        XCTAssertEqual(presenter.closedBrowserWindows, [window])
    }

    /// A window left blank by an unload shows nothing either.
    func testCommandWInAWindowLeftBlankByAnUnloadClosesIt() {
        let (model, presenter, tab, first, _) = twoWindows()
        model.store.windowBecameKey(first)
        model.unloadTab(tab.id)
        XCTAssertNil(model.selectedItemID(in: first))
        model.closeSelectedTab()
        XCTAssertEqual(presenter.closedBrowserWindows, [first])
        XCTAssertNotNil(model.store.tab(withID: tab.id), "the unloaded tab stays in the sidebar")
    }

    func testAWindowThatShowsAPeekOrASelectionOfRowsIsNotEmpty() {
        let (model, presenter, tab, _, second) = twoWindows()
        // A Peek on the empty window's card: ⌘W is not the window's.
        model.showPeek(url: URL(string: "https://peek.test/")!)
        XCTAssertTrue(model.showsPeek(in: second))
        XCTAssertFalse(model.closeShortcutClosesWindow(in: second))
        model.closeSelectedTab()
        XCTAssertEqual(presenter.closedBrowserWindows, [])
        model.dismissPeek(animated: false)
        XCTAssertTrue(model.closeShortcutClosesWindow(in: second))

        // Rows chosen with ⌘-click in the empty window: ⌘W closes them, not the window.
        let other = addTab(model, "other")
        XCTAssertTrue(model.handleSelectionClick(on: tab.id, in: second, modifiers: .command))
        XCTAssertTrue(model.handleSelectionClick(on: other.id, in: second, modifiers: .command))
        if model.keySelectionIDs != nil {
            XCTAssertFalse(model.closeShortcutClosesWindow(in: second))
            model.closeSelectedTab()
            XCTAssertEqual(presenter.closedBrowserWindows, [])
        }
    }

    /// The command bar's Close Tab is about a tab: with none selected it says so and closes no window.
    func testTheCommandBarsCloseTabNeverClosesAWindow() {
        let (model, presenter, _, _, _) = twoWindows()
        XCTAssertEqual(model.executeCommand(.closeTab, commandID: nil), "No tab selected")
        XCTAssertEqual(presenter.closedBrowserWindows, [])
    }

    /// Without windows of its own to tell apart (one window, never registered), nothing selected still closes it.
    func testASingleUnregisteredWindowWithNothingSelectedCloses() {
        let (model, presenter) = makeModel()
        XCTAssertNil(model.store.keyWindowID)
        XCTAssertNil(model.store.selectedItemID)
        model.closeSelectedTab()
        XCTAssertEqual(presenter.closedBrowserWindows, [nil])
    }
}
