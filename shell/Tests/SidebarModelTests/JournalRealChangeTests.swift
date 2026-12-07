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
