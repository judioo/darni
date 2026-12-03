import XCTest
@testable import SidebarModel

/// A drag of several selected rows (owner, 2026-12-02, after Finder): the
/// rows it carries, how they land together, what each place takes from a
/// mixed set, and ⌃⇧-click's deselect.
final class SidebarMultiDragTests: XCTestCase {

    private func url(_ string: String) -> URL { URL(string: string)! }

    private let window = SidebarWindowID()

    /// Pinned: Mail, then the folder Work holding Docs and Wiki (open).
    /// Today: Google 1…4, top to bottom.
    private struct Fixture {
        let store: SidebarStore
        let mail: Tab, docs: Tab, wiki: Tab, folder: SidebarFolder
        let google: [Tab]
        var space: Space.ID { store.activeSpaceID }
        var g: [UUID] { google.map(\.id) }
        var today: [UUID] { store.outline(for: space).today.map(\.id) }
        var pinned: [UUID] { store.outline(for: space).pinned.map(\.id) }
    }

    private func makeFixture() -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        store.registerWindow(window)
        store.windowBecameKey(window)
        let mail = store.addTab(kind: .pinned, title: "Mail", url: url("https://mail.test"))
        let docs = store.addTab(kind: .pinned, title: "Docs", url: url("https://docs.test"))
        let wiki = store.addTab(kind: .pinned, title: "Wiki", url: url("https://wiki.test"))
        let folder = store.createFolder(title: "Work", containing: [docs.id, wiki.id])!
        var google = (1 ... 4).map { store.addTab(kind: .today, title: "Google \($0)", url: url("https://www.google.com/?q=\($0)")) }
        let order = store.outlineOrder(in: store.activeSpaceID)
        google.sort { order.firstIndex(of: $0.id)! < order.firstIndex(of: $1.id)! }
        let f = Fixture(store: store, mail: mail, docs: docs, wiki: wiki, folder: folder, google: google)
        XCTAssertEqual(f.pinned, [mail.id, folder.id])
        XCTAssertEqual(f.today, f.g)
        return f
    }

    // MARK: - The session

    func testTheDragCarriesItsRowsInTheOrderGiven() {
        let a = UUID(), b = UUID(), c = UUID()
        let drag = SidebarDragSession(itemID: b, sourceWindow: window, itemIDs: [a, b, c])
        XCTAssertEqual(drag.itemIDs, [a, b, c])
        XCTAssertTrue(drag.carriesSeveral)
        XCTAssertEqual(drag.carriedRows(draggedFrom: b), [a, b, c])
        XCTAssertNil(drag.carriedRows(draggedFrom: a), "another row's drop is not this drag's")

        XCTAssertEqual(SidebarDragSession(itemID: b, sourceWindow: nil, itemIDs: [a, c]).itemIDs, [b],
                       "rows without the dragged one are not its drag")
        XCTAssertEqual(SidebarDragSession(itemID: b, sourceWindow: nil, itemIDs: [a, b, a]).itemIDs, [b], "each row once")
        let one = SidebarDragSession(itemID: b, sourceWindow: nil)
        XCTAssertEqual(one, SidebarDragSession(itemID: b, sourceWindow: nil, itemIDs: [b]))
        XCTAssertFalse(one.carriesSeveral)
        XCTAssertNil(one.carriedRows(draggedFrom: b), "one row drops as it always did")
    }

    // MARK: - The gaps close

    func testRowsApartLandTogetherBesideAnotherRow() {
        let f = makeFixture()
        // Google 1 and 3, with 2 between them, dropped after Google 4.
        XCTAssertTrue(f.store.canDropEntries([f.g[0], f.g[2]], beside: f.g[3]))
        XCTAssertEqual(f.store.moveEntries([f.g[0], f.g[2]], relativeTo: f.g[3], after: true), [f.g[0], f.g[2]])
        XCTAssertEqual(f.today, [f.g[1], f.g[3], f.g[0], f.g[2]])
        // Before Mail: both pin, together and in order.
        XCTAssertEqual(f.store.moveEntries([f.g[0], f.g[2]], relativeTo: f.mail.id, after: false), [f.g[0], f.g[2]])
        XCTAssertEqual(f.pinned, [f.g[0], f.g[2], f.mail.id, f.folder.id])
        XCTAssertEqual(f.store.kind(of: f.g[2]), .pinned)
    }

    func testRowsGatherAroundOneOfThemDroppedBesideIt() {
        let f = makeFixture()
        // Google 1, 3 and 4 dropped beside Google 3: 1 comes down to it, 4 stays after it.
        XCTAssertTrue(f.store.canDropEntries([f.g[0], f.g[2], f.g[3]], beside: f.g[2]))
        XCTAssertEqual(f.store.moveEntries([f.g[0], f.g[2], f.g[3]], relativeTo: f.g[2], after: false), [f.g[0], f.g[3]])
        XCTAssertEqual(f.today, [f.g[1], f.g[0], f.g[2], f.g[3]])
        // Before or after it is the same place: they are together already.
        f.store.moveEntries([f.g[0], f.g[2], f.g[3]], relativeTo: f.g[2], after: true)
        XCTAssertEqual(f.today, [f.g[1], f.g[0], f.g[2], f.g[3]])
        XCTAssertFalse(f.store.canDropEntries([f.g[2]], beside: f.g[2]), "a row alone beside itself goes nowhere")
    }

    func testADropAmongADraggedFoldersOwnRowsIsRefused() {
        let f = makeFixture()
        XCTAssertTrue(f.store.isFolderExpanded(f.folder.id))
        XCTAssertFalse(f.store.canDropEntries([f.folder.id, f.g[0]], beside: f.docs.id))
        XCTAssertNil(f.store.moveEntries([f.folder.id, f.g[0]], relativeTo: f.docs.id, after: true))
        XCTAssertEqual(f.today, f.g, "nothing moved")
        XCTAssertEqual(f.store.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id, f.wiki.id])
    }

    // MARK: - A mixed set: each place takes what it can

    func testBesideATodayRowTheFolderStaysAndTheTabsGo() {
        let f = makeFixture()
        let rows = [f.mail.id, f.folder.id, f.g[0]]
        XCTAssertTrue(f.store.canDropEntries(rows, beside: f.g[2]))
        XCTAssertFalse(f.store.canDropEntries([f.folder.id], beside: f.g[2]), "Today holds no folders")
        XCTAssertEqual(f.store.entriesThatCanGo(rows, into: .section(spaceID: f.space, section: .unpinned)), [f.mail.id, f.g[0]])
        XCTAssertEqual(f.store.moveEntries(rows, relativeTo: f.g[2], after: true), [f.mail.id, f.g[0]])
        XCTAssertEqual(f.today, [f.g[1], f.g[2], f.mail.id, f.g[0], f.g[3]])
        XCTAssertEqual(f.pinned, [f.folder.id], "the folder stayed where it was")
    }

    /// A split goes in with them since 2026-12-03 (the owner's report on Darni
    /// Preview 1953; `SplitInFolderTests`).
    func testIntoAFolderTabsFoldersAndASplitGo() throws {
        let f = makeFixture()
        let split = try XCTUnwrap(f.store.split(selection: [f.g[2], f.g[3]]))
        let inbox = try XCTUnwrap(f.store.createFolder(title: "Inbox", in: f.space))
        let rows = [f.mail.id, f.folder.id, f.g[0], split.id]
        XCTAssertTrue(f.store.canDropEntries(rows, intoFolder: inbox.id))
        XCTAssertTrue(f.store.canDropEntries([split.id], intoFolder: inbox.id), "a split goes into a folder, as in Arc")
        XCTAssertFalse(f.store.canDropEntries([inbox.id, f.g[0]], intoFolder: inbox.id), "a dragged folder takes no drop of its own")
        XCTAssertFalse(f.store.canDropEntries([f.docs.id, f.wiki.id], intoFolder: f.folder.id), "they are in it already")
        XCTAssertFalse(f.store.canDropEntries([inbox.id, f.folder.id], intoFolder: f.docs.id), "a tab is not a folder")

        XCTAssertEqual(f.store.moveEntries(rows, intoFolder: inbox.id), [f.mail.id, f.folder.id, f.g[0], split.id])
        XCTAssertEqual(f.store.folder(withID: inbox.id)?.children.map(\.id), [f.mail.id, f.folder.id, f.g[0], split.id])
        XCTAssertEqual(f.today, [f.g[1]], "the split went with them")
    }

    func testFavoritesTakeThePlainTabsOnly() throws {
        let f = makeFixture()
        let split = try XCTUnwrap(f.store.split(selection: [f.g[2], f.g[3]]))
        let profile = f.store.activeProfileID
        XCTAssertEqual(f.store.entriesThatCanGo([f.mail.id, f.folder.id, f.g[0], split.id], toFavoritesOf: profile), [f.mail.id, f.g[0]])
        XCTAssertEqual(f.store.entriesThatCanGo([f.folder.id, split.id], toFavoritesOf: profile), [])
        XCTAssertEqual(f.store.moveEntries([f.mail.id, f.folder.id, f.g[0], split.id], appendingTo: .favorites(profile)), [f.mail.id, f.g[0]])
        XCTAssertEqual(f.store.favorites(in: profile).map(\.id), [f.mail.id, f.g[0]])
        XCTAssertEqual(f.pinned, [f.folder.id])
    }

    func testTabGroupsTakeTheirProfilesPlainTabs() throws {
        let f = makeFixture()
        let group = try XCTUnwrap(f.store.createTabGroup(name: "Reading", in: f.space, containing: [f.g[3]])).groupID
        XCTAssertTrue(f.store.canDropEntries([f.folder.id, f.g[0]], intoTabGroup: group))
        XCTAssertFalse(f.store.canDropEntries([f.folder.id], intoTabGroup: group))
    }

    // MARK: - Several tabs stacked on a row's middle

    func testSeveralTabsStackWithATab() {
        let f = makeFixture()
        XCTAssertTrue(f.store.canStackEntries([f.g[0], f.g[1]], onto: f.g[3]))
        XCTAssertFalse(f.store.canStackEntries([f.g[0]], onto: f.g[3]), "one tab stacks as it always did")
        XCTAssertFalse(f.store.canStackEntries([f.g[0], f.folder.id], onto: f.g[3]), "all of them or none: a folder does not split")
        XCTAssertFalse(f.store.canStackEntries([f.g[0], f.g[1], f.g[2], f.mail.id], onto: f.g[3]), "five panes")
        XCTAssertTrue(f.store.canStackEntries([f.g[0], f.g[1]], onto: f.docs.id),
                      "a tab in a folder takes a stack since 2026-12-03 (`SplitInFolderTests`)")
        let split = f.store.stackEntries([f.g[0], f.g[1]], onto: f.g[3]).flatMap { f.store.split(withID: $0) }
        XCTAssertEqual(split?.tabs.map(\.id), [f.g[3], f.g[0], f.g[1]], "the target first, then the rows in order")
    }

    func testSeveralTabsJoinASplitAllOrNone() throws {
        let f = makeFixture()
        let split = try XCTUnwrap(f.store.split(selection: [f.g[2], f.g[3]]))
        XCTAssertFalse(f.store.canStackEntries([f.g[0], f.g[1], f.mail.id], onto: split.id), "five panes: none joins")
        XCTAssertNil(f.store.stackEntries([f.g[0], f.g[1], f.mail.id], onto: split.id))
        XCTAssertEqual(f.store.split(withID: split.id)?.tabs.count, 2)
        XCTAssertTrue(f.store.canStackEntries([f.g[0], f.g[1]], onto: split.id))
        XCTAssertEqual(f.store.stackEntries([f.g[0], f.g[1]], onto: split.id), split.id)
        XCTAssertEqual(f.store.split(withID: split.id)?.tabs.map(\.id), [f.g[2], f.g[3], f.g[0], f.g[1]])
    }

    // MARK: - ⌃⇧-click

    func testControlShiftClickTakesOneRowOutAndKeepsTheRest() {
        let ids = (0 ..< 5).map { _ in UUID() }
        var selection = SidebarMultiSelection(spaceID: UUID(), activeID: ids[0], others: [ids[1], ids[2], ids[3]], anchor: ids[2])
        selection.remove(ids[2])
        XCTAssertEqual(selection.members, [ids[0], ids[1], ids[3]], "the middle row leaves, the rows around it stay")
        XCTAssertNil(selection.anchor, "the next ⇧-click starts from the active row")
        selection.remove(ids[0])
        XCTAssertEqual(selection.members, [ids[0], ids[1], ids[3]], "the active row is the page on show: it stays")
        selection.remove(ids[4])
        XCTAssertEqual(selection.members, [ids[0], ids[1], ids[3]], "a row outside changes nothing")
        selection.remove(ids[1])
        selection.remove(ids[3])
        XCTAssertTrue(selection.isEmpty)
    }

    func testTheStoresDeselectEndsTheSelectionWithItsLastOtherRow() {
        let f = makeFixture()
        f.store.selectTab(f.g[0])
        f.store.toggleMultiSelection(f.g[1], inSpace: f.space, in: window)
        f.store.toggleMultiSelection(f.g[3], inSpace: f.space, in: window)
        XCTAssertEqual(f.store.multiSelectedIDs(in: window), [f.g[0], f.g[1], f.g[3]])
        f.store.deselectFromMultiSelection(f.g[2], in: window)
        XCTAssertEqual(f.store.multiSelectedIDs(in: window), [f.g[0], f.g[1], f.g[3]])
        f.store.deselectFromMultiSelection(f.g[1], in: window)
        XCTAssertEqual(f.store.multiSelectedIDs(in: window), [f.g[0], f.g[3]])
        XCTAssertEqual(f.store.selectedItemID, f.g[0], "no page changed")
        f.store.deselectFromMultiSelection(f.g[3], in: window)
        XCTAssertNil(f.store.multiSelection(in: window), "the active row alone is no selection")
    }
}
