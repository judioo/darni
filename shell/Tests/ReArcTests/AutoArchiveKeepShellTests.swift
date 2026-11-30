import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// "Keep from Auto-Archive" and "Archive after: Never" in the app: the timer's
/// run, the Tab menu, the command bar and the Little Darni setting.
@MainActor
final class AutoArchiveKeepShellTests: XCTestCase {
    private typealias Tab = SidebarModel.Tab

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-keep-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-keep-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-keep-links-\(UUID().uuidString)")!
        return model
    }

    private func today(_ model: BrowserViewModel, _ title: String) -> Tab {
        model.store.addTab(kind: .today, title: title, url: URL(string: "https://\(title.lowercased()).test")!)
    }

    private func keepItem(_ model: BrowserViewModel) throws -> ShellMenuItem {
        try XCTUnwrap(ShellMenus.sidebarItems(model).flatMap { $0 }.first { $0.title == "Keep from Auto-Archive" })
    }

    func testTheTimersRunSparesAKeptTabAndTakesTheIdleOneBesideIt() {
        let model = makeModel()
        var clock = Date()
        model.store.now = { clock }
        let kept = today(model, "Kept"), idle = today(model, "Idle")
        model.selectTab(today(model, "Selected").id)
        model.toggleKeepFromAutoArchive([kept.id])
        clock = clock.addingTimeInterval(13 * 3600)
        model.runAutoArchive()
        XCTAssertNotNil(model.store.tab(withID: kept.id))
        XCTAssertNil(model.store.tab(withID: idle.id))
        XCTAssertEqual(model.store.archivedTabs.map(\.id), [idle.id])
    }

    func testNeverLeavesEveryTodayTabOnTheTimersRun() {
        let model = makeModel()
        var clock = Date()
        model.store.now = { clock }
        let idle = today(model, "Idle")
        model.selectTab(today(model, "Selected").id)
        model.setAutoArchiveThreshold(.never)
        clock = clock.addingTimeInterval(400 * 86_400)
        model.runAutoArchive()
        XCTAssertNotNil(model.store.tab(withID: idle.id))
        // The Archive's menu and Settings set the same value; a time archives at once.
        model.setAutoArchiveThreshold(.thirtyDays)
        XCTAssertNil(model.store.tab(withID: idle.id))
    }

    func testArchiveTabCloseTabAndClearStillTakeAKeptTab() {
        let model = makeModel()
        let archived = today(model, "Archived"), closed = today(model, "Closed"), cleared = today(model, "Cleared")
        model.toggleKeepFromAutoArchive([archived.id, closed.id, cleared.id])
        XCTAssertEqual([archived, closed, cleared].map { model.store.isKeptFromAutoArchive($0.id) }, [true, true, true])

        model.archiveTab(archived.id)
        XCTAssertNil(model.store.tab(withID: archived.id))
        XCTAssertEqual(model.store.archivedTabs.last?.reason, .manual)
        model.closeTab(closed.id)
        XCTAssertNil(model.store.tab(withID: closed.id))
        model.clearTodayTabs()
        XCTAssertNil(model.store.tab(withID: cleared.id))

        // Restore from the Archive: under the clock again. Undo Clear: as it was.
        model.restoreArchivedTab(archived.id)
        XCTAssertFalse(model.store.isKeptFromAutoArchive(archived.id))
    }

    func testTheTabMenuItemNamesWhatItDoesAndIsOffForAPinnedTab() throws {
        let model = makeModel()
        let tab = today(model, "Page")
        model.selectTab(tab.id)
        var item = try keepItem(model)
        XCTAssertEqual(item.liveTitle?(), "Keep from Auto-Archive")
        XCTAssertEqual(item.isEnabled?(), true)
        XCTAssertNil(item.key, "no shortcut of its own")

        item.action()
        XCTAssertTrue(model.store.isKeptFromAutoArchive(tab.id))
        item = try keepItem(model)
        XCTAssertEqual(item.liveTitle?(), "Allow Auto-Archive")
        item.action()
        XCTAssertFalse(model.store.isKeptFromAutoArchive(tab.id))

        model.togglePin(tab.id)
        item = try keepItem(model)
        XCTAssertEqual(item.liveTitle?(), "Keep from Auto-Archive", "shown, and off")
        XCTAssertEqual(item.isEnabled?(), false)
        item.action()
        XCTAssertEqual(model.store.tab(withID: tab.id)?.isKeptFromAutoArchive, false)
    }

    func testARowMenuActsOnItsRowsNotTheSelectedTab() {
        let model = makeModel()
        let a = today(model, "A"), b = today(model, "B"), selected = today(model, "Selected")
        model.selectTab(selected.id)
        XCTAssertEqual(model.keepFromAutoArchiveChoice([a.id, b.id])?.title, "Keep 2 Tabs from Auto-Archive")
        XCTAssertEqual(model.toggleKeepFromAutoArchive([a.id, b.id])?.tabIDs, [a.id, b.id])
        XCTAssertEqual([a, b, selected].map { model.store.isKeptFromAutoArchive($0.id) }, [true, true, false])
        XCTAssertEqual(model.keepFromAutoArchiveChoice([a.id, b.id])?.title, "Allow Auto-Archive for 2 Tabs")
        XCTAssertEqual(model.keepFromAutoArchiveChoice()?.tabIDs, [selected.id], "none given: the selected tab")
    }

    func testTheCommandBarRowsKeepAndAllow() {
        let model = makeModel()
        let tab = today(model, "Page")
        model.selectTab(tab.id)
        XCTAssertEqual(model.executeCommand(.allowAutoArchive, commandID: "allow-auto-archive"), "This tab is not kept from Auto-Archive")
        XCTAssertNil(model.executeCommand(.keepFromAutoArchive, commandID: "keep-from-auto-archive"))
        XCTAssertTrue(model.store.isKeptFromAutoArchive(tab.id))
        XCTAssertNil(model.executeCommand(.allowAutoArchive, commandID: "allow-auto-archive"))
        XCTAssertFalse(model.store.isKeptFromAutoArchive(tab.id))

        model.togglePin(tab.id)
        XCTAssertEqual(model.executeCommand(.keepFromAutoArchive, commandID: "keep-from-auto-archive"),
                       "Only a Today tab can be kept from Auto-Archive")
        XCTAssertEqual(model.store.tab(withID: tab.id)?.isKeptFromAutoArchive, false)
    }

    func testLittleDarniNeverKeepsTheWindowsOnTheTimerAndAtQuit() {
        let model = makeModel()
        let start = Date(timeIntervalSince1970: 2_000_000)
        let idle = model.store.createLittleArcWindow(url: URL(string: "https://a.test")!, at: start)
        model.littleArcArchiveAfter = .never
        XCTAssertEqual(LittleArcArchivePreference.load(from: model.externalLinkDefaults), .never, "the choice is saved")
        model.runLittleArcAutoArchive(now: start.addingTimeInterval(400 * 86_400))
        XCTAssertNotNil(model.store.littleArcWindow(withID: idle.id))
        XCTAssertTrue(model.store.littleArcArchivedWindows.isEmpty)

        model.littleArcArchiveAfter = .twelveHours
        model.runLittleArcAutoArchive(now: start.addingTimeInterval(13 * 3600))
        XCTAssertNil(model.store.littleArcWindow(withID: idle.id), "a time still archives")
    }

    /// The row's mark is a system symbol this macOS has: a missing one draws nothing.
    func testTheRowsMarkIsARealSymbol() {
        XCTAssertNotNil(NSImage(systemSymbolName: AutoArchiveKeepChoice.indicatorSymbol, accessibilityDescription: nil))
    }
}
