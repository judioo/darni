import XCTest
@testable import SidebarModel

/// The journal takes a real change only (t3/journal-real-changes). A page says its address and
/// title again whenever a load of its ends, and `updateTab` then journalled an `upsertItem` of a
/// tab that was as it had been, which saved the sidebar and went to sync, every few minutes on
/// an idle Mac. A title or address that is the tab's already is now nothing at all; any other
/// is journalled and saved exactly as before.
final class JournalRealChangeTests: XCTestCase {
    private struct Fixture {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        /// Every place a tab can be: (what, the tab).
        var tabs: [(String, Tab)] = []

        init() throws {
            let address = { (name: String) in URL(string: "https://\(name).example/page")! }
            let favorite = store.addTab(kind: .favorite, title: "Favorite", url: address("favorite"))
            let pinned = store.addTab(kind: .pinned, title: "Pinned", url: address("pinned"))
            let today = store.addTab(kind: .today, title: "Today", url: address("today"))
            let inFolder = store.addTab(kind: .pinned, title: "In a folder", url: address("folder"))
            _ = try XCTUnwrap(store.createFolder(title: "Folder", containing: [inFolder.id]))
            let left = store.addTab(kind: .today, title: "Left pane", url: address("left"))
            let right = store.addTab(kind: .today, title: "Right pane", url: address("right"))
            _ = try XCTUnwrap(store.createSplit(tabIDs: [left.id, right.id], orientation: .horizontal))
            let grouped = store.addTab(kind: .today, title: "In a group", url: address("group"))
            _ = try XCTUnwrap(store.createTabGroup(name: "Group", containing: [grouped.id]))
            tabs = [("a favorite", favorite), ("a pinned tab", pinned), ("a Today tab", today), ("a tab in a folder", inFolder),
                    ("a split's pane", left), ("a tab in a tab group", grouped)]
        }
    }

    /// The journal's entries and the times the store said it changed, over `body`.
    private func changes(_ store: SidebarStore, _ body: () -> Void) -> (journalled: [SidebarJournalMutation], mutations: Int) {
        let before = store.mutationJournal.allEntries().last?.sequence ?? 0
        var mutations = 0
        let was = store.onDidMutate
        store.onDidMutate = {
            mutations += 1
            was?()
        }
        defer { store.onDidMutate = was }
        body()
        return (store.mutationJournal.allEntries().filter { $0.sequence > before }.map(\.mutation), mutations)
    }

    /// The tab as the store has it now, wherever it is.
    private func saved(_ id: Tab.ID, in store: SidebarStore) -> Tab? {
        store.makeSnapshot().tabsByID[id] ?? store.makeSnapshot().splitsByID.values.lazy.flatMap(\.tabs).first { $0.id == id }
            ?? store.makeSnapshot().tabGroups.groups.lazy.flatMap(\.members).compactMap { member -> Tab? in
                if case .tab(let tab) = member { return tab }
                return nil
            }.first { $0.id == id }
    }

    func testTheTitleAndAddressATabAlreadyHasJournalNothing() throws {
        let fixture = try Fixture()
        for (what, tab) in fixture.tabs {
            let snapshot = fixture.store.makeSnapshot()
            for (title, url) in [(tab.title, tab.url), (tab.title, nil), (nil, tab.url), (nil, nil)] as [(String?, URL?)] {
                let result = changes(fixture.store) { fixture.store.updateTab(tab.id, title: title, url: url) }
                XCTAssertEqual(result.journalled, [], "\(what): its own title and address were journalled")
                XCTAssertEqual(result.mutations, 0, "\(what): the store said it changed, which saves the sidebar")
            }
            XCTAssertEqual(fixture.store.makeSnapshot(), snapshot, "\(what): the saved sidebar is another")
        }
    }

    /// As a page does on an idle Mac: the same commit every five minutes.
    func testManyCommitsOfTheSamePageLeaveTheJournalWhereItWas() throws {
        let fixture = try Fixture()
        let tab = fixture.tabs[2].1
        let result = changes(fixture.store) {
            for _ in 0..<12 { fixture.store.updateTab(tab.id, title: tab.title, url: tab.url) }
        }
        XCTAssertEqual(result.journalled, [])
        XCTAssertEqual(result.mutations, 0)
        XCTAssertEqual(fixture.store.mutationJournal.snapshotTail().tail.filter { $0.mutation == .upsertItem(id: tab.id) }, [])
    }

    func testAnotherTitleOrAddressIsJournalledAndSavedAsBefore() throws {
        let fixture = try Fixture()
        for (what, tab) in fixture.tabs {
            let elsewhere = URL(string: "https://elsewhere.example/\(tab.id.uuidString)")!
            let titled = changes(fixture.store) { fixture.store.updateTab(tab.id, title: tab.title + ", renamed") }
            XCTAssertEqual(titled.journalled, [.upsertItem(id: tab.id)], "\(what): another title")
            XCTAssertEqual(titled.mutations, 1, "\(what): another title")
            XCTAssertEqual(saved(tab.id, in: fixture.store)?.title, tab.title + ", renamed", what)

            let moved = changes(fixture.store) { fixture.store.updateTab(tab.id, url: elsewhere) }
            XCTAssertEqual(moved.journalled, [.upsertItem(id: tab.id)], "\(what): another address")
            XCTAssertEqual(moved.mutations, 1, "\(what): another address")
            XCTAssertEqual(saved(tab.id, in: fixture.store)?.url, elsewhere, what)
            XCTAssertEqual(saved(tab.id, in: fixture.store)?.faviconToken, "E", "\(what): the token follows the address")

            let both = changes(fixture.store) { fixture.store.updateTab(tab.id, title: tab.title, url: tab.url) }
            XCTAssertEqual(both.journalled, [.upsertItem(id: tab.id)], "\(what): back to the first title and address is a change too")
            XCTAssertEqual(saved(tab.id, in: fixture.store)?.title, tab.title, what)

            // The same title with another address, and the reverse: one field is enough.
            let oneField = changes(fixture.store) { fixture.store.updateTab(tab.id, title: tab.title, url: elsewhere) }
            XCTAssertEqual(oneField.journalled, [.upsertItem(id: tab.id)], what)
        }
    }

    func testATabThatIsNotThereIsStillNothing() throws {
        let fixture = try Fixture()
        let result = changes(fixture.store) { fixture.store.updateTab(UUID(), title: "Nobody", url: URL(string: "https://nobody.example/")!) }
        XCTAssertEqual(result.journalled, [])
        XCTAssertEqual(result.mutations, 0)
    }

    // MARK: Every other edit of a tab

    // `updateTabInStore` says whether a tab changed, and each function that edits a tab through
    // it journals and saves only then. One test for each of them: what the tab has already
    // writes nothing; anything else is journalled (or, for this Mac's own state, saved) as before.

    private func assertNothing(_ result: (journalled: [SidebarJournalMutation], mutations: Int), _ what: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(result.journalled, [], "\(what): journalled", file: file, line: line)
        XCTAssertEqual(result.mutations, 0, "\(what): the store said it changed, which saves the sidebar", file: file, line: line)
    }

    func testAnIconTheTabHasJournalsNothingAndAnotherIsJournalled() throws {
        let fixture = try Fixture()
        let store = fixture.store
        for (what, tab) in fixture.tabs {
            // A pane's icon is part of its split's record.
            let record = store.splitContaining(tabID: tab.id)?.split.id ?? tab.id
            assertNothing(changes(store) { XCTAssertTrue(store.setCustomIcon(nil, for: tab.id)) }, "\(what): no icon, and none set")
            let set = changes(store) { XCTAssertTrue(store.setCustomIcon(.emoji("😀"), for: tab.id)) }
            XCTAssertEqual(set.journalled, [.upsertItem(id: record)], what)
            XCTAssertEqual(set.mutations, 1, what)
            XCTAssertEqual(saved(tab.id, in: store)?.customIcon, .emoji("😀"), what)
            assertNothing(changes(store) { XCTAssertTrue(store.setCustomIcon(.emoji("😀"), for: tab.id)) }, "\(what): the icon it has")
            XCTAssertEqual(changes(store) { store.setCustomIcon(.emoji("🚀"), for: tab.id) }.journalled, [.upsertItem(id: record)], "\(what): another icon")
            XCTAssertEqual(changes(store) { store.setCustomIcon(nil, for: tab.id) }.journalled, [.upsertItem(id: record)], "\(what): the icon taken off")
            XCTAssertNil(saved(tab.id, in: store)?.customIcon, what)
            assertNothing(changes(store) { store.setCustomIcon(nil, for: tab.id) }, "\(what): taken off again")
        }
    }

    func testANameTheTabHasJournalsNothingAndAnotherIsJournalled() throws {
        let fixture = try Fixture()
        let store = fixture.store
        for (what, tab) in fixture.tabs {
            assertNothing(changes(store) { XCTAssertTrue(store.renameTab(tab.id, to: nil)) }, "\(what): no name of its own, and none given")
            assertNothing(changes(store) { XCTAssertTrue(store.renameTab(tab.id, to: "  ")) }, "\(what): a blank name is none")
            let named = changes(store) { XCTAssertTrue(store.renameTab(tab.id, to: "Mine")) }
            XCTAssertEqual(named.journalled, [.upsertItem(id: tab.id)], what)
            XCTAssertEqual(named.mutations, 1, what)
            XCTAssertEqual(saved(tab.id, in: store)?.customTitle, "Mine", what)
            assertNothing(changes(store) { XCTAssertTrue(store.renameTab(tab.id, to: "Mine")) }, "\(what): the name it has")
            assertNothing(changes(store) { XCTAssertTrue(store.renameTab(tab.id, to: " Mine\n")) }, "\(what): the name it has, with spaces around it")
            // Tidy Tab Titles giving the same title is a change once (the name is now its own to replace), and then none.
            XCTAssertEqual(changes(store) { store.renameTab(tab.id, to: "Mine", automatic: true) }.journalled, [.upsertItem(id: tab.id)], what)
            XCTAssertEqual(saved(tab.id, in: store)?.customTitleIsAutomatic, true, what)
            assertNothing(changes(store) { store.renameTab(tab.id, to: "Mine", automatic: true) }, "\(what): the same tidy title again")
            XCTAssertEqual(changes(store) { store.renameTab(tab.id, to: "Other") }.journalled, [.upsertItem(id: tab.id)], "\(what): another name")
            XCTAssertEqual(changes(store) { store.renameTab(tab.id, to: nil) }.journalled, [.upsertItem(id: tab.id)], "\(what): the name taken off")
            XCTAssertNil(saved(tab.id, in: store)?.customTitle, what)
            assertNothing(changes(store) { store.renameTab(tab.id, to: nil) }, "\(what): taken off again")
        }
        assertNothing(changes(store) { XCTAssertFalse(store.renameTab(UUID(), to: "Nobody")) }, "a tab that is not there")
    }

    /// Read and unread are this Mac's own: saved, never journalled. A state the tab has saves nothing.
    func testAReadStateTheTabHasSavesNothingAndAnotherIsSaved() throws {
        let fixture = try Fixture()
        let store = fixture.store
        for (what, tab) in fixture.tabs {
            XCTAssertEqual(saved(tab.id, in: store)?.isUnread, false, what)
            assertNothing(changes(store) { store.setUnread(false, for: tab.id) }, "\(what): read, and marked read")
            let marked = changes(store) { store.setUnread(true, for: tab.id) }
            XCTAssertEqual(marked.journalled, [], "\(what): this Mac's state is not for sync")
            XCTAssertEqual(marked.mutations, 1, "\(what): and it is saved")
            XCTAssertEqual(saved(tab.id, in: store)?.isUnread, true, what)
            assertNothing(changes(store) { store.setUnread(true, for: tab.id) }, "\(what): unread, and marked unread")
            XCTAssertEqual(changes(store) { store.setUnread(false, for: tab.id) }.mutations, 1, what)
        }
        assertNothing(changes(store) { store.setUnread(true, for: UUID()) }, "a tab that is not there")
    }

    /// Keep from Auto-Archive, also this Mac's own: saved, never journalled.
    func testAKeepMarkTheTabHasSavesNothingAndAnotherIsSaved() throws {
        let fixture = try Fixture()
        let store = fixture.store
        let today = fixture.tabs[2].1
        assertNothing(changes(store) { XCTAssertEqual(store.setKeptFromAutoArchive(false, for: [today.id]), []) }, "not kept, and let go")
        let kept = changes(store) { XCTAssertEqual(store.setKeptFromAutoArchive(true, for: [today.id]), [today.id]) }
        XCTAssertEqual(kept.journalled, [])
        XCTAssertEqual(kept.mutations, 1)
        XCTAssertEqual(saved(today.id, in: store)?.isKeptFromAutoArchive, true)
        assertNothing(changes(store) { XCTAssertEqual(store.setKeptFromAutoArchive(true, for: [today.id]), []) }, "kept, and kept again")
        XCTAssertEqual(changes(store) { XCTAssertEqual(store.setKeptFromAutoArchive(false, for: [today.id]), [today.id]) }.mutations, 1)
        // A pinned tab has no such mark.
        assertNothing(changes(store) { XCTAssertEqual(store.setKeptFromAutoArchive(true, for: [fixture.tabs[1].1.id]), []) }, "a pinned tab")
    }

    func testAPinnedTabOnItsOwnAddressResetsNothingAndOneThatLeftIsJournalled() throws {
        let fixture = try Fixture()
        let store = fixture.store
        for index in [1, 3] {      // the pinned tab, and the one in a folder
            let (what, tab) = fixture.tabs[index]
            let home = try XCTUnwrap(saved(tab.id, in: store)?.savedURL, "\(what) was pinned with its address")
            assertNothing(changes(store) { XCTAssertFalse(store.resetTabToSavedURL(tab.id)) }, "\(what): on its pinned address, and reset")
            assertNothing(changes(store) { XCTAssertFalse(store.updateSavedURLToCurrent(tab.id)) }, "\(what): on its pinned address, and that made the pinned one")
            store.updateTab(tab.id, title: "Elsewhere", url: URL(string: "https://elsewhere.example/\(index)")!)

            let reset = changes(store) { XCTAssertTrue(store.resetTabToSavedURL(tab.id)) }
            XCTAssertEqual(reset.journalled, [.upsertItem(id: tab.id)], what)
            XCTAssertEqual(reset.mutations, 1, what)
            XCTAssertEqual(saved(tab.id, in: store)?.url, home, what)
            assertNothing(changes(store) { XCTAssertFalse(store.resetTabToSavedURL(tab.id)) }, "\(what): reset again")

            let away = URL(string: "https://elsewhere.example/again/\(index)")!
            store.updateTab(tab.id, url: away)
            let made = changes(store) { XCTAssertTrue(store.updateSavedURLToCurrent(tab.id)) }
            XCTAssertEqual(made.journalled, [.upsertItem(id: tab.id)], what)
            XCTAssertEqual(made.mutations, 1, what)
            XCTAssertEqual(saved(tab.id, in: store)?.savedURL, away, what)
            assertNothing(changes(store) { XCTAssertFalse(store.updateSavedURLToCurrent(tab.id)) }, "\(what): made the pinned one again")
        }
        // A Today tab has no pinned address.
        assertNothing(changes(store) { XCTAssertFalse(store.resetTabToSavedURL(fixture.tabs[2].1.id)) }, "a Today tab")
    }

    func testAPaneMovedToItsOwnPlaceJournalsNothingAndAMoveIsJournalled() throws {
        let fixture = try Fixture()
        let store = fixture.store
        let left = fixture.tabs[4].1
        let split = try XCTUnwrap(store.splitContaining(tabID: left.id)?.split)
        let right = try XCTUnwrap(split.tabs.first { $0.id != left.id })
        XCTAssertEqual(split.tabs.map(\.id), [left.id, right.id])
        assertNothing(changes(store) { XCTAssertFalse(store.moveSplitPane(splitID: split.id, tabID: left.id, to: 0)) }, "a pane moved to where it is")
        assertNothing(changes(store) { XCTAssertFalse(store.moveSplitPane(splitID: split.id, tabID: UUID(), to: 1)) }, "a tab that is no pane of it")

        // The split is on screen and its right pane unread: moving that pane shows it, which reads it.
        store.selectSplit(split.id, focusTabID: left.id)
        store.setUnread(true, for: right.id)
        let moved = changes(store) { XCTAssertTrue(store.moveSplitPane(splitID: split.id, tabID: right.id, to: 0)) }
        XCTAssertEqual(moved.journalled, [.upsertItem(id: split.id)])
        XCTAssertGreaterThanOrEqual(moved.mutations, 1)
        XCTAssertEqual(store.splitContaining(tabID: left.id)?.split.tabs.map(\.id), [right.id, left.id])
        XCTAssertEqual(saved(right.id, in: store)?.isUnread, false)
        assertNothing(changes(store) { XCTAssertFalse(store.moveSplitPane(splitID: split.id, tabID: right.id, to: 0)) }, "moved there again")
    }

    /// Selecting stamps the tab's last-active time (the auto-archive clock) through the same
    /// function. A time is always another: this was never journalled, and is not now.
    func testSelectingStampsTheClockAndJournalsNothing() throws {
        let fixture = try Fixture()
        let store = fixture.store
        let today = fixture.tabs[2].1
        let first = Date(timeIntervalSince1970: 1_796_000_000)
        store.now = { first }
        let selected = changes(store) { store.selectTab(today.id) }
        XCTAssertEqual(selected.journalled, [])
        XCTAssertGreaterThanOrEqual(selected.mutations, 1, "the selection is saved")
        XCTAssertEqual(saved(today.id, in: store)?.lastActiveAt, first)
        store.now = { first.addingTimeInterval(600) }
        XCTAssertEqual(changes(store) { store.selectTab(today.id) }.journalled, [])
        XCTAssertEqual(saved(today.id, in: store)?.lastActiveAt, first.addingTimeInterval(600))
    }

    /// The rule itself: told of no change, nothing is written, wherever the tab is.
    func testTheStoresEditSaysWhetherTheTabChanged() throws {
        let fixture = try Fixture()
        let store = fixture.store
        for (what, tab) in fixture.tabs {
            let snapshot = store.makeSnapshot()
            XCTAssertFalse(store.updateTabInStore(tab.id) { $0.title = tab.title }, "\(what): the title it has")
            XCTAssertFalse(store.updateTabInStore(tab.id) { _ in }, "\(what): nothing asked")
            XCTAssertEqual(store.makeSnapshot(), snapshot, what)
            XCTAssertTrue(store.updateTabInStore(tab.id) { $0.title = "Another" }, what)
            XCTAssertEqual(saved(tab.id, in: store)?.title, "Another", what)
            XCTAssertFalse(store.updateTabInStore(tab.id) { $0.title = "Another" }, what)
        }
        XCTAssertFalse(store.updateTabInStore(UUID()) { $0.title = "Nobody" }, "a tab that is not there")
    }

    /// The history's half: a title that is the visit's already is not a change to save.
    func testAHistoryTitleThatIsTheSameIsNoChange() {
        var history = VisitHistory()
        let page = URL(string: "https://example.test/page")!
        XCTAssertFalse(history.updateTitle(url: page, title: "Page"), "no visit to give a title")
        history.recordVisit(url: page, title: "Page", at: Date(timeIntervalSince1970: 1_796_000_000))
        XCTAssertFalse(history.updateTitle(url: page, title: "Page"), "the title it has")
        XCTAssertFalse(history.updateTitle(url: page, title: ""), "an empty title never replaces one")
        XCTAssertTrue(history.updateTitle(url: page, title: "Page, loaded"))
        XCTAssertEqual(history.record(for: page)?.title, "Page, loaded")
        XCTAssertEqual(history.record(for: page)?.visitCount, 1)
        XCTAssertFalse(history.updateTitle(url: page, title: "Page, loaded"))
        XCTAssertFalse(history.updateTitle(url: URL(string: "https://other.test/")!, title: "Other"), "another page has no visit")
    }
}
