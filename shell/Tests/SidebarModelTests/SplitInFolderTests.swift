import XCTest
@testable import SidebarModel

/// A split (and an easel) inside a folder (owner, 2026-12-03, Darni Preview
/// 1953: a split's row dragged onto the folder "foo" snapped back; Arc's
/// folders take splits). Where it can go, and that everything a split does
/// still works there: focus, panes closing, separating, ⇧⌘T, the folder's
/// own actions, the file, and sync.
final class SplitInFolderTests: XCTestCase {

    private func url(_ host: String) -> URL { URL(string: "https://\(host).test/")! }

    /// Pinned: Mail, then the folder "foo" holding Docs (open).
    /// Today: a split of A, B and C, and the tab Other.
    private struct Fixture {
        let store: SidebarStore
        let mail: Tab, docs: Tab, other: Tab
        let folder: SidebarFolder
        let a: Tab, b: Tab, c: Tab
        let split: SplitViewItem
        var space: Space.ID { store.activeSpaceID }
        var pinned: [UUID] { store.outline(for: space).pinned.map(\.id) }
        var today: [UUID] { store.outline(for: space).today.map(\.id) }
        var inFolder: [UUID] { store.folder(withID: folder.id)?.children.map(\.id) ?? [] }
        var panes: [UUID] { store.split(withID: split.id)?.tabs.map(\.id) ?? [] }

        /// The split goes into "foo", after Docs.
        @discardableResult
        func putSplitInFolder() -> Bool {
            store.moveItem(split.id, to: .folder(folder.id), index: 1)
        }
    }

    private func makeFixture() throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let mail = store.addTab(kind: .pinned, title: "Mail", url: url("mail"))
        let docs = store.addTab(kind: .pinned, title: "Docs", url: url("docs"))
        let folder = try XCTUnwrap(store.createFolder(title: "foo", containing: [docs.id]))
        let other = store.addTab(kind: .today, title: "Other", url: url("other"))
        let a = store.addTab(kind: .today, title: "A", url: url("a"))
        let b = store.addTab(kind: .today, title: "B", url: url("b"))
        let c = store.addTab(kind: .today, title: "C", url: url("c"))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [a.id, b.id, c.id], orientation: .horizontal))
        let f = Fixture(store: store, mail: mail, docs: docs, other: other, folder: folder, a: a, b: b, c: c, split: split)
        XCTAssertEqual(f.pinned, [mail.id, folder.id])
        XCTAssertEqual(Set(f.today), [split.id, other.id])
        XCTAssertEqual(f.inFolder, [docs.id])
        return f
    }

    private func isSplit(_ entry: SidebarEntry?) -> Bool {
        if case .split = entry { return true }
        return false
    }

    // MARK: - Where a split can go

    /// The owner's drag: a row of three panes onto the folder.
    func testASplitGoesIntoAFolder() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.canMove(f.split.id, intoFolder: f.folder.id))
        XCTAssertTrue(f.store.canDropEntries([f.split.id], intoFolder: f.folder.id))
        XCTAssertTrue(f.putSplitInFolder(), "it snapped back (Darni Preview 1953)")

        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id])
        XCTAssertEqual(f.today, [f.other.id])
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id], "in the folder, not beside it")
        XCTAssertEqual(f.store.parent(of: f.split.id), .folder(f.folder.id))
        XCTAssertEqual(f.store.parentFolderID(of: f.split.id), f.folder.id)
        XCTAssertEqual(f.panes, [f.a.id, f.b.id, f.c.id], "the same three panes")
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.kind), [.pinned, .pinned, .pinned], "a folder's rows are pinned")
        XCTAssertEqual(f.store.locateSplit(f.split.id)?.section, .pinned)
        XCTAssertEqual(f.store.locateSplit(f.split.id)?.spaceID, f.space)
        XCTAssertEqual(f.store.splitContaining(tabID: f.b.id)?.split.id, f.split.id)
        XCTAssertEqual(f.store.spaceContaining(tabID: f.b.id), f.space)
        XCTAssertEqual(f.store.spaceContaining(entryID: f.split.id), f.space)
        XCTAssertTrue(f.store.displayEntries().contains { $0.id == f.split.id }, "one row among the space's rows")
    }

    func testASplitDroppedBesideARowInAFolderLandsInTheFolder() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.canDropEntries([f.split.id], beside: f.docs.id))
        XCTAssertTrue(f.store.moveItem(f.split.id, relativeTo: f.docs.id, after: false))
        XCTAssertEqual(f.inFolder, [f.split.id, f.docs.id])
        XCTAssertTrue(f.store.moveItem(f.split.id, relativeTo: f.docs.id, after: true))
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id])
        XCTAssertEqual(f.today, [f.other.id])
    }

    func testAPinnedSplitGoesIntoAFolderToo() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .section(spaceID: f.space, section: .pinned), index: 0))
        XCTAssertEqual(f.pinned, [f.split.id, f.mail.id, f.folder.id])
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .folder(f.folder.id), index: 0))
        XCTAssertEqual(f.inFolder, [f.split.id, f.docs.id])
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])
    }

    func testASplitGoesIntoANestedFolder() throws {
        let f = try makeFixture()
        let inner = try XCTUnwrap(f.store.createFolder(title: "bar", parentFolderID: f.folder.id))
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .folder(inner.id), index: 0))
        XCTAssertEqual(f.store.folder(withID: inner.id)?.children.map(\.id), [f.split.id])
        XCTAssertEqual(f.store.locateSplit(f.split.id)?.section, .pinned)
        f.store.selectSplit(f.split.id, focusTabID: f.c.id)
        XCTAssertEqual(f.store.split(withID: f.split.id)?.focusTabID, f.c.id, "a split two folders deep still changes")
    }

    /// Move to Folder, and a drag of several rows: the split goes with the tabs.
    func testMoveToFolderAndADragOfSeveralRowsTakeTheSplit() throws {
        let f = try makeFixture()
        let rows = [f.split.id, f.other.id, f.mail.id]
        XCTAssertTrue(f.store.canDropEntries(rows, intoFolder: f.folder.id))
        XCTAssertEqual(Set(f.store.entriesThatCanGo(rows, into: .folder(f.folder.id))), Set(rows))
        XCTAssertEqual(Set(f.store.moveEntries(rows, intoFolder: f.folder.id)), Set(rows))
        XCTAssertEqual(Set(f.inFolder), [f.docs.id, f.split.id, f.other.id, f.mail.id])
        XCTAssertEqual(f.inFolder.first, f.docs.id, "appended after what was there")
        XCTAssertEqual(f.today, [])
        XCTAssertEqual(f.pinned, [f.folder.id])
        XCTAssertFalse(f.store.canDropEntries([f.split.id], intoFolder: f.folder.id), "it is in it already")
    }

    func testADragOfSeveralRowsBesideARowInAFolderTakesTheSplit() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.canDropEntries([f.split.id, f.mail.id], beside: f.docs.id))
        // In sidebar order: Mail (Pinned) before the split (Today).
        XCTAssertEqual(f.store.moveEntries([f.mail.id, f.split.id], relativeTo: f.docs.id, after: true), [f.mail.id, f.split.id])
        XCTAssertEqual(f.inFolder, [f.docs.id, f.mail.id, f.split.id])
    }

    func testATabGroupsRowStillStaysOutOfFolders() throws {
        let f = try makeFixture()
        let row = try XCTUnwrap(f.store.createTabGroup(name: "Trip", in: f.space, containing: [f.other.id]))
        XCTAssertFalse(f.store.canMove(row.id, intoFolder: f.folder.id))
        XCTAssertFalse(f.store.canDropEntries([row.id], intoFolder: f.folder.id))
        XCTAssertFalse(f.store.moveItem(row.id, to: .folder(f.folder.id), index: 0))
        XCTAssertEqual(f.inFolder, [f.docs.id])
        XCTAssertFalse(f.store.canDropEntries([row.id], beside: f.docs.id), "nor beside a row inside one")
        // With a split and a tab group's row dragged together, the split goes and the row stays.
        XCTAssertEqual(f.store.moveEntries([row.id, f.split.id], intoFolder: f.folder.id), [f.split.id])
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id])
    }

    func testAFolderStillRefusesItselfAndASplitRefusesAFolder() throws {
        let f = try makeFixture()
        XCTAssertFalse(f.store.canMove(f.folder.id, intoFolder: f.folder.id))
        XCTAssertFalse(f.store.canMove(UUID(), intoFolder: f.folder.id), "no such row")
        XCTAssertFalse(f.store.canMove(f.split.id, intoFolder: f.docs.id), "a tab is not a folder")
        XCTAssertFalse(f.store.moveItem(f.split.id, to: .favorites(nil), index: 0), "favourites still take plain tabs only")
    }

    // MARK: - A split made in a folder

    /// "foo" holding Docs, W, X, Y and Z, top to bottom (Mail stays above the folder).
    private func fillFolder(_ f: Fixture) -> (w: Tab, x: Tab, y: Tab, z: Tab) {
        let tabs = ["W", "X", "Y", "Z"].map { f.store.addTab(kind: .pinned, title: $0, url: url($0.lowercased())) }
        for tab in tabs { XCTAssertTrue(f.store.moveItem(tab.id, to: .folder(f.folder.id), index: f.inFolder.count)) }
        XCTAssertEqual(f.inFolder, [f.docs.id] + tabs.map(\.id))
        return (tabs[0], tabs[1], tabs[2], tabs[3])
    }

    /// A tab of the folder dropped on the middle of another tab of the folder.
    func testATabDroppedOnATabInAFolderMakesASplitThere() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        XCTAssertTrue(f.store.canCombineIntoSplit(t.z.id, onto: t.x.id), "tabs in folders did not stack")
        guard case .combined(let id) = f.store.combineIntoSplit(t.z.id, onto: t.x.id) else { return XCTFail("refused") }
        let split = try XCTUnwrap(f.store.split(withID: id))
        XCTAssertEqual(split.tabs.map(\.id), [t.x.id, t.z.id], "the row dropped on first, then the dropped tab")
        XCTAssertEqual(f.inFolder, [f.docs.id, t.w.id, id, t.y.id], "in the folder, where X was")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id], "not beside the folder")
        XCTAssertEqual(f.store.parent(of: id), .folder(f.folder.id))
        XCTAssertEqual(split.tabs.map(\.kind), [.pinned, .pinned])
        XCTAssertEqual(f.store.selectedItemID, id, "the new split is on show")
        XCTAssertFalse(split.sortRank.isEmpty, "it has X's rank, so it sorts where X did")
        XCTAssertEqual(split.memberPlacements, [:], "a folder's panes come apart where the split is")
    }

    /// A Today tab dropped on a tab in a folder: the split is made in the folder and the tab is pinned with it.
    func testATabFromTodayDroppedOnATabInAFolderMakesTheSplitInTheFolder() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.canCombineIntoSplit(f.other.id, onto: f.docs.id))
        guard case .combined(let id) = f.store.combineIntoSplit(f.other.id, onto: f.docs.id) else { return XCTFail("refused") }
        XCTAssertEqual(f.inFolder, [id])
        XCTAssertEqual(f.store.split(withID: id)?.tabs.map(\.id), [f.docs.id, f.other.id])
        XCTAssertEqual(f.store.split(withID: id)?.tabs.map(\.kind), [.pinned, .pinned])
        XCTAssertFalse(f.today.contains(f.other.id))
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])
    }

    /// The other way round: a folder's tab dropped on a tab at the top of Pinned leaves its folder for the split.
    func testATabOfAFolderDroppedOnATabOutsideMakesTheSplitOutside() throws {
        let f = try makeFixture()
        guard case .combined(let id) = f.store.combineIntoSplit(f.docs.id, onto: f.mail.id) else { return XCTFail("refused") }
        XCTAssertEqual(f.pinned, [id, f.folder.id], "where Mail was")
        XCTAssertEqual(f.inFolder, [])
        XCTAssertEqual(f.store.split(withID: id)?.tabs.map(\.id), [f.mail.id, f.docs.id])
    }

    /// The new split's place: its first tab's, the tab it is made on.
    func testTheNewSplitTakesItsFirstTabsPlaceInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        // The last two rows.
        let last = try XCTUnwrap(f.store.createSplit(tabIDs: [t.y.id, t.z.id], orientation: .horizontal))
        XCTAssertEqual(f.inFolder, [f.docs.id, t.w.id, t.x.id, last.id])
        XCTAssertTrue(f.store.unsplit(last.id))
        XCTAssertEqual(f.inFolder, [f.docs.id, t.w.id, t.x.id, t.y.id, t.z.id])
        // Two rows apart, made on the lower one: the split is where that one was.
        let apart = try XCTUnwrap(f.store.createSplit(tabIDs: [t.y.id, f.docs.id], orientation: .vertical))
        XCTAssertEqual(f.inFolder, [t.w.id, t.x.id, apart.id, t.z.id], "at Y's place")
        XCTAssertEqual(apart.tabs.map(\.id), [t.y.id, f.docs.id], "panes in the order asked for")
        // A tab dragged up onto one above it: the split is where the row dropped on is.
        guard case .combined(let up) = f.store.combineIntoSplit(t.z.id, onto: t.w.id) else { return XCTFail("refused") }
        XCTAssertEqual(f.inFolder, [up, t.x.id, apart.id])
        XCTAssertTrue(f.store.unsplit(up))
        XCTAssertEqual(f.inFolder, [t.w.id, t.z.id, t.x.id, apart.id])
        // And one dragged down onto one below it.
        guard case .combined(let down) = f.store.combineIntoSplit(t.w.id, onto: t.x.id) else { return XCTFail("refused") }
        XCTAssertEqual(f.inFolder, [t.z.id, down, apart.id], "where X was, not where W was")
        XCTAssertEqual(f.store.split(withID: down)?.tabs.map(\.id), [t.x.id, t.w.id])
        let ranks = try XCTUnwrap(f.store.folder(withID: f.folder.id)).children.map { f.store.rank(of: $0) }
        XCTAssertEqual(Set(ranks).count, ranks.count, "each row has a rank of its own")
    }

    /// The same rule at a section's top level: the split is where its first tab was. Until 2026-12-03 a
    /// new split had no rank and sorted as "U": at its tab's place only when that tab's rank was "U".
    func testTheNewSplitTakesItsFirstTabsPlaceInASection() throws {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let p = (1 ... 4).map { store.addTab(kind: .pinned, title: "P\($0)", url: url("p\($0)")) }
        let space = store.activeSpaceID
        XCTAssertEqual(store.outline(for: space).pinned.map(\.id), p.map(\.id))
        let low = try XCTUnwrap(store.createSplit(tabIDs: [p[2].id, p[3].id], orientation: .horizontal))
        XCTAssertEqual(store.outline(for: space).pinned.map(\.id), [p[0].id, p[1].id, low.id], "third, where P3 was")
        XCTAssertEqual(low.memberPlacements.count, 2, "a section's panes keep the places they go back to")
        XCTAssertTrue(store.unsplit(low.id))
        XCTAssertEqual(store.outline(for: space).pinned.map(\.id), p.map(\.id), "and go back to them")
        let apart = try XCTUnwrap(store.createSplit(tabIDs: [p[1].id, p[3].id], orientation: .horizontal))
        XCTAssertEqual(store.outline(for: space).pinned.map(\.id), [p[0].id, apart.id, p[2].id])
        XCTAssertTrue(store.unsplit(apart.id))
        // The first tab dragged down onto the last: the split is where the last was.
        guard case .combined(let down) = store.combineIntoSplit(p[0].id, onto: p[3].id) else { return XCTFail("refused") }
        XCTAssertEqual(store.outline(for: space).pinned.map(\.id), [p[1].id, p[2].id, down])
        XCTAssertTrue(store.unsplit(down))
        XCTAssertEqual(store.outline(for: space).pinned.map(\.id), p.map(\.id), "separated, each is back where it was")

        // Today, newest on top: a split made on the top tab stays at the top.
        let t = (1 ... 3).map { store.addTab(kind: .today, title: "T\($0)", url: url("t\($0)")) }
        XCTAssertEqual(store.outline(for: space).today.map(\.id), [t[2].id, t[1].id, t[0].id])
        let top = try XCTUnwrap(store.createSplit(tabIDs: [t[2].id, t[1].id], orientation: .horizontal))
        XCTAssertEqual(store.outline(for: space).today.map(\.id), [top.id, t[0].id], "it used to drop below the oldest tab")
    }

    /// Open in Split View on a selection, and Split with Current Tab.
    func testTheSplitMenusMakeASplitInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        // Open in Split View: three tabs of the folder.
        XCTAssertTrue(f.store.canSplit(selection: [t.w.id, t.y.id, t.z.id]))
        let opened = try XCTUnwrap(f.store.split(selection: [t.w.id, t.y.id, t.z.id]))
        XCTAssertEqual(opened.tabs.map(\.id), [t.w.id, t.y.id, t.z.id])
        XCTAssertEqual(f.inFolder, [f.docs.id, opened.id, t.x.id], "in the folder, at the first tab's place")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])

        // Split with Current Tab: Docs is on show in the folder, Other (Today) joins it there.
        f.store.selectTab(f.docs.id)
        let made = try XCTUnwrap(f.store.splitTab(f.other.id, with: f.docs.id))
        XCTAssertEqual(made.tabs.map(\.id), [f.docs.id, f.other.id])
        XCTAssertEqual(f.inFolder, [made.id, opened.id, t.x.id])
        XCTAssertFalse(f.today.contains(f.other.id))
    }

    /// Open in Split View with the first tab in a folder and another outside: the split is the first tab's, in its folder.
    func testOpenInSplitViewFromAFoldersTabAndOneOutsideIsMadeInTheFolder() throws {
        let f = try makeFixture()
        let made = try XCTUnwrap(f.store.split(selection: [f.docs.id, f.mail.id]))
        XCTAssertEqual(made.tabs.map(\.id), [f.docs.id, f.mail.id])
        XCTAssertEqual(f.inFolder, [made.id])
        XCTAssertEqual(f.pinned, [f.folder.id])
    }

    /// And with the first tab outside: the folder's tab comes out to it, as before.
    func testOpenInSplitViewFromATabOutsideAndAFoldersTabIsMadeOutside() throws {
        let f = try makeFixture()
        let made = try XCTUnwrap(f.store.split(selection: [f.mail.id, f.docs.id]))
        XCTAssertEqual(f.pinned, [made.id, f.folder.id])
        XCTAssertEqual(f.inFolder, [])
    }

    /// A tab dropped on an edge of the page of a tab in a folder.
    func testATabDroppedOnThePageOfATabInAFolderSplitsItThere() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.canSplit(f.other.id, onto: f.docs.id))
        let made = try XCTUnwrap(f.store.splitTab(f.other.id, onto: f.docs.id, edge: .leading))
        XCTAssertEqual(made.tabs.map(\.id), [f.other.id, f.docs.id], "the dropped pane first, on the left")
        XCTAssertEqual(f.inFolder, [made.id])
        XCTAssertEqual(f.store.split(withID: made.id)?.focusTabID, f.other.id)
    }

    /// Several dragged tabs held on a tab in a folder stack with it, in the folder.
    func testSeveralTabsStackOntoATabInAFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        XCTAssertTrue(f.store.canStackEntries([t.w.id, f.other.id], onto: t.y.id))
        let id = try XCTUnwrap(f.store.stackEntries([t.w.id, f.other.id], onto: t.y.id))
        XCTAssertEqual(f.store.split(withID: id)?.tabs.map(\.id), [t.y.id, t.w.id, f.other.id])
        XCTAssertEqual(f.inFolder, [f.docs.id, t.x.id, id, t.z.id], "where Y was")
        XCTAssertEqual(f.today.contains(f.other.id), false)
    }

    func testClosingAPaneOfASplitMadeInAFolderLeavesTheOtherTabInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        guard case .combined(let id) = f.store.combineIntoSplit(t.z.id, onto: t.x.id) else { return XCTFail("refused") }
        f.store.closeTab(t.z.id)
        XCTAssertNil(f.store.split(withID: id))
        XCTAssertEqual(f.inFolder, [f.docs.id, t.w.id, t.x.id, t.y.id], "X is a tab of the folder again, where the split was")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id], "and not at the top of Pinned")
        XCTAssertEqual(f.store.kind(of: t.x.id), .pinned)
        XCTAssertEqual(f.store.selectedItemID, t.x.id)
        // ⇧⌘T: the closed pane comes back to the folder.
        let back = try XCTUnwrap(f.store.reopenMostRecentClosedTab())
        XCTAssertEqual(back.title, "Z")
        XCTAssertEqual(f.store.parent(of: back.id), .folder(f.folder.id))
    }

    func testSeparatingASplitMadeInAFolderLeavesBothTabsInTheFolder() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        guard case .combined(let id) = f.store.combineIntoSplit(t.z.id, onto: t.x.id) else { return XCTFail("refused") }
        XCTAssertTrue(f.store.unsplit(id))
        XCTAssertEqual(f.inFolder, [f.docs.id, t.w.id, t.x.id, t.z.id, t.y.id], "both in the folder, where the split was")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])
        XCTAssertEqual(Set(f.today), [f.split.id, f.other.id], "Today is as it was")
        XCTAssertEqual([t.x.id, t.z.id].map { f.store.parent(of: $0) }, [.folder(f.folder.id), .folder(f.folder.id)])
        XCTAssertEqual([t.x.id, t.z.id].map { f.store.kind(of: $0) }, [.pinned, .pinned])
        let ranks = try XCTUnwrap(f.store.folder(withID: f.folder.id)).children.map { f.store.rank(of: $0) }
        XCTAssertEqual(Set(ranks).count, ranks.count, "each row has a rank of its own")
    }

    /// A split made in a folder is saved and synced as one moved in is.
    func testASplitMadeInAFolderIsSavedAndSyncedInIt() throws {
        let f = try makeFixture()
        let t = fillFolder(f)
        guard case .combined(let id) = f.store.combineIntoSplit(t.z.id, onto: t.x.id) else { return XCTFail("refused") }
        let snapshot = try JSONDecoder().decode(SidebarSnapshot.self, from: JSONEncoder().encode(f.store.makeSnapshot()))
        let loaded = SidebarStore()
        loaded.applySnapshot(snapshot)
        XCTAssertEqual(loaded.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id, t.w.id, id, t.y.id])
        let record = try XCTUnwrap(SidebarSyncProjection.extract(snapshot)[SyncRecordKind.item.recordName(for: id)])
        XCTAssertEqual(record.values["parent"]?.stringValue, "folder:\(f.folder.id.uuidString.lowercased())")
        let other = SidebarStore()
        other.applySnapshot(SidebarSyncProjection.apply(payloads(SidebarSyncProjection.extract(snapshot)), onto: other.makeSnapshot()))
        XCTAssertEqual(other.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id, t.w.id, id, t.y.id], "the same place on another Mac")
    }

    // MARK: - Security: one profile per split, no page from outside the store

    /// Every split's panes are of one profile: the profile of the space it sits in.
    private func assertEachSplitHasOneProfile(_ store: SidebarStore, file: StaticString = #filePath, line: UInt = #line) {
        for space in store.spaces {
            let content = store.content(for: space.id)
            for case .split(let split) in content.allLeaves {
                XCTAssertEqual(Set(split.tabs.map { store.profileID(ofTab: $0.id) }), [space.profileID], file: file, line: line)
                XCTAssertEqual(Set(split.tabs.map { store.spaceContaining(tabID: $0.id) }), [space.id], file: file, line: line)
            }
        }
    }

    /// Every way a tab becomes a pane, tried with `outsider` on the folder's tab Docs and on the folder's split.
    /// `outsiderFirst`: false leaves out the one call that names the outsider first. A tab group's tab named
    /// first is the anchor, and the split is then made in its group (`TabGroupSplitTests`), not in the folder.
    private func assertNoWayIntoASplit(_ outsider: UUID, _ f: Fixture, outsiderFirst: Bool = true,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let store = f.store, before = store.makeSnapshot()
        XCTAssertFalse(store.canCombineIntoSplit(outsider, onto: f.docs.id), file: file, line: line)
        XCTAssertFalse(store.canCombineIntoSplit(outsider, onto: f.split.id), file: file, line: line)
        XCTAssertEqual(store.combineIntoSplit(outsider, onto: f.docs.id), .refused, file: file, line: line)
        XCTAssertEqual(store.combineIntoSplit(outsider, onto: f.split.id), .refused, file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, with: f.docs.id), file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, with: f.a.id), file: file, line: line)
        XCTAssertFalse(store.canSplit(outsider, onto: f.docs.id), file: file, line: line)
        XCTAssertFalse(store.canSplit(outsider, onto: f.a.id), file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, onto: f.docs.id, edge: .trailing), file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, onto: f.a.id, edge: .top), file: file, line: line)
        XCTAssertFalse(store.canAdd([outsider], toSplit: f.split.id), file: file, line: line)
        XCTAssertFalse(store.addTabs([outsider], toSplit: f.split.id), file: file, line: line)
        XCTAssertFalse(store.addTabToSplit(splitID: f.split.id, tabID: outsider), file: file, line: line)
        XCTAssertFalse(store.canStackEntries([outsider, f.mail.id], onto: f.docs.id), file: file, line: line)
        XCTAssertNil(store.stackEntries([outsider, f.mail.id], onto: f.docs.id), file: file, line: line)
        XCTAssertFalse(store.canSplit(selection: [f.docs.id, outsider]), file: file, line: line)
        XCTAssertNil(store.split(selection: [f.docs.id, outsider]), file: file, line: line)
        if outsiderFirst { XCTAssertNil(store.split(selection: [outsider, f.docs.id]), file: file, line: line) }
        XCTAssertNil(store.createSplit(tabIDs: [f.docs.id, outsider], orientation: .horizontal), file: file, line: line)
        XCTAssertNil(store.createSplit(tabIDs: [outsider, f.docs.id], orientation: .horizontal), file: file, line: line)
        // Nothing moved and nothing was made.
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id], file: file, line: line)
        XCTAssertEqual(f.panes, [f.a.id, f.b.id, f.c.id], file: file, line: line)
        let after = store.makeSnapshot()
        XCTAssertEqual(after.splitsByID, before.splitsByID, file: file, line: line)
        XCTAssertEqual(after.foldersByID, before.foldersByID, file: file, line: line)
        XCTAssertEqual(after.spaceContainers, before.spaceContainers, file: file, line: line)
        assertEachSplitHasOneProfile(store, file: file, line: line)
    }

    /// Security, 2026-12-03 (condition 1): never a split across profiles. No tab of another profile,
    /// or of another space of the same one, becomes a pane of a split in a folder or makes one with a folder's tab.
    func testNoTabOfAnotherProfileOrSpaceBecomesAPaneInAFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let home = f.space
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let report = f.store.addTab(kind: .today, title: "Report", url: url("report"), in: workSpace)
        let pinnedReport = f.store.addTab(kind: .pinned, title: "Pinned report", url: url("pinned-report"), in: workSpace)
        let second = f.store.addSpace(name: "Second", profileID: f.store.space(withID: home)?.profileID).id
        let neighbour = f.store.addTab(kind: .today, title: "Neighbour", url: url("neighbour"), in: second)
        XCTAssertNotEqual(f.store.profileID(ofTab: report.id), f.store.profileID(ofTab: f.docs.id))
        XCTAssertEqual(f.store.profileID(ofTab: neighbour.id), f.store.profileID(ofTab: f.docs.id))

        for outsider in [report.id, pinnedReport.id, neighbour.id] {
            assertNoWayIntoASplit(outsider, f)
        }
        XCTAssertEqual(f.store.spaceContaining(tabID: report.id), workSpace, "the other profile's tab stayed in its space")
        XCTAssertEqual(f.store.spaceContaining(tabID: neighbour.id), second)
        // A drop of it beside the folder's rows is a move to another profile: the shell asks first (`asksBeforeProfileDrop`).
        XCTAssertTrue(f.store.crossesProfile([report.id], to: .folder(f.folder.id)))
        XCTAssertFalse(f.store.crossesProfile([neighbour.id], to: .folder(f.folder.id)))
    }

    /// A whole split taken to a folder of another profile's space is that profile's, every pane of it.
    func testASplitMovedToAnotherProfilesFolderIsOfThatProfileWhole() throws {
        let f = try makeFixture()
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let workFolder = try XCTUnwrap(f.store.createFolder(title: "Reports", in: workSpace))
        XCTAssertTrue(f.store.crossesProfile([f.split.id], to: .folder(workFolder.id)), "the shell asks before this move")
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .folder(workFolder.id), index: 0))
        XCTAssertEqual(Set(f.panes.map { f.store.profileID(ofTab: $0) }), [work.id])
        XCTAssertEqual(f.store.spaceContaining(entryID: f.split.id), workSpace)
        assertEachSplitHasOneProfile(f.store)
        // And its folder moved to another profile's space takes the split with it, whole.
        XCTAssertTrue(f.store.moveEntry(workFolder.id, toSpace: f.space))
        XCTAssertEqual(Set(f.panes.map { f.store.profileID(ofTab: $0) }), [f.store.activeProfileID])
        assertEachSplitHasOneProfile(f.store)
    }

    /// Security, 2026-12-03 (condition 2): no private tab can become a pane. A private window's tabs are not
    /// rows of the store, so an id the store does not hold (a private tab's) is refused by every way in.
    func testAnIDTheStoreDoesNotHoldNeverBecomesAPane() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let privateTab = UUID()
        assertNoWayIntoASplit(privateTab, f)
        XCTAssertFalse(f.store.canMove(privateTab, intoFolder: f.folder.id))
        XCTAssertFalse(f.store.moveItem(privateTab, to: .folder(f.folder.id), index: 0))
        XCTAssertFalse(f.store.moveItem(privateTab, relativeTo: f.docs.id, after: true))
        XCTAssertFalse(f.store.canDropEntries([privateTab], intoFolder: f.folder.id))
        XCTAssertFalse(f.store.canDropEntries([privateTab], beside: f.docs.id))
        XCTAssertNil(f.store.tab(withID: privateTab))
    }

    /// A favourite, a tab group's tab and a pane of another split stay out too, in a folder as at a section's top level.
    func testFavouritesGroupTabsAndOtherPanesStayOutOfASplitInAFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let favourite = f.store.addTab(kind: .favorite, title: "Fav", url: url("fav"))
        let grouped = f.store.addTab(kind: .today, title: "Grouped", url: url("grouped"))
        XCTAssertNotNil(f.store.createTabGroup(name: "Trip", in: f.space, containing: [grouped.id]))
        assertNoWayIntoASplit(favourite.id, f)
        assertNoWayIntoASplit(grouped.id, f, outsiderFirst: false)
        XCTAssertFalse(f.store.canCombineIntoSplit(f.a.id, onto: f.docs.id), "a pane of one split does not join another")
        XCTAssertNil(f.store.splitTab(f.a.id, with: f.docs.id))
        XCTAssertNil(f.store.createSplit(tabIDs: [f.docs.id, f.a.id], orientation: .horizontal))
        XCTAssertEqual(f.panes, [f.a.id, f.b.id, f.c.id])
    }

    // MARK: - The split still works there

    func testASplitInAFolderTakesFocusNamesAndSizes() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectSplit(f.split.id, focusTabID: f.b.id)
        XCTAssertEqual(f.store.selectedItemID, f.split.id)
        XCTAssertEqual(f.store.selectedTabID, f.b.id)
        f.store.setSplitFocus(splitID: f.split.id, tabID: f.c.id)
        XCTAssertEqual(f.store.split(withID: f.split.id)?.focusTabID, f.c.id)
        f.store.selectTab(f.a.id)
        XCTAssertEqual(f.store.selectedTabID, f.a.id, "a pane selected by its tab")

        XCTAssertTrue(f.store.renameSplit(f.split.id, to: "Research"))
        XCTAssertEqual(f.store.split(withID: f.split.id)?.title, "Research")
        f.store.changeSplitOrientation(splitID: f.split.id, orientation: .vertical)
        XCTAssertEqual(f.store.split(withID: f.split.id)?.orientation, .vertical)
        f.store.resizeSplitPanes(splitID: f.split.id, widthFactors: [f.a.id: 0.5, f.b.id: 0.25, f.c.id: 0.25])
        XCTAssertEqual(f.store.split(withID: f.split.id)?.widthFactors[f.a.id] ?? 0, 0.5, accuracy: 0.001)
        f.store.updateTab(f.b.id, title: "B2")
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs[1].title, "B2", "a pane's page still reports its title")
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id], "and it stayed where it was")
    }

    func testClosingPanesOfASplitInAFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectSplit(f.split.id, focusTabID: f.c.id)

        // Three panes: one goes, the split stays.
        f.store.closeTab(f.c.id)
        XCTAssertEqual(f.panes, [f.a.id, f.b.id])
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id])
        XCTAssertEqual(f.store.selectedItemID, f.split.id)

        // Two panes: the one left takes the split's place in the folder, once.
        f.store.closeTab(f.b.id)
        XCTAssertNil(f.store.split(withID: f.split.id))
        XCTAssertEqual(f.inFolder, [f.docs.id, f.a.id], "the tab left is in the folder, where the split was")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id], "and nowhere else")
        XCTAssertEqual(f.today, [f.other.id])
        XCTAssertEqual(f.store.kind(of: f.a.id), .pinned)
        XCTAssertEqual(f.store.selectedItemID, f.a.id)
        XCTAssertEqual(SidebarTree.tabs(f.store.content(for: f.space).pinned).filter { $0.id == f.a.id }.count, 1)
    }

    func testThePaneLeftTakesTheSplitsPlaceAmongTheFoldersRows() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .folder(f.folder.id), index: 0))
        XCTAssertTrue(f.store.moveItem(f.mail.id, to: .folder(f.folder.id), index: 0))
        XCTAssertEqual(f.inFolder, [f.mail.id, f.split.id, f.docs.id])
        f.store.closeTab(f.c.id)
        f.store.closeTab(f.a.id)
        XCTAssertEqual(f.inFolder, [f.mail.id, f.b.id, f.docs.id])
    }

    func testSeparatingASplitInAFolderLeavesItsTabsThere() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .folder(f.folder.id), index: 0))
        f.store.selectSplit(f.split.id)
        XCTAssertTrue(f.store.unsplit(f.split.id))
        XCTAssertNil(f.store.split(withID: f.split.id))
        XCTAssertEqual(f.inFolder, [f.a.id, f.b.id, f.c.id, f.docs.id], "in pane order, where the split was")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])
        XCTAssertEqual(f.today, [f.other.id])
        XCTAssertEqual([f.a.id, f.b.id, f.c.id].map { f.store.kind(of: $0) }, [.pinned, .pinned, .pinned])
        XCTAssertEqual(f.store.selectedItemID, f.a.id)
        let ranks = try XCTUnwrap(f.store.folder(withID: f.folder.id)).children.map { f.store.rank(of: $0) }
        XCTAssertEqual(ranks, ranks.sorted(), "each has a rank of its own, in order")
        XCTAssertEqual(Set(ranks).count, ranks.count)
    }

    func testAPaneSeparatedFromASplitInAFolderLandsBelowIt() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .folder(f.folder.id), index: 0))
        XCTAssertTrue(f.store.removeTabFromSplit(splitID: f.split.id, tabID: f.b.id))
        XCTAssertEqual(f.panes, [f.a.id, f.c.id])
        XCTAssertEqual(f.inFolder, [f.split.id, f.b.id, f.docs.id])
        XCTAssertEqual(f.store.kind(of: f.b.id), .pinned)
        // With two panes left, separating one separates the split.
        XCTAssertTrue(f.store.removeTabFromSplit(splitID: f.split.id, tabID: f.a.id))
        XCTAssertEqual(f.inFolder, [f.a.id, f.c.id, f.b.id, f.docs.id])
    }

    func testATabJoinsASplitInAFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        // From Today, onto the page the split shows.
        XCTAssertTrue(f.store.canSplit(f.other.id, onto: f.a.id))
        let joined = try XCTUnwrap(f.store.splitTab(f.other.id, with: f.a.id))
        XCTAssertEqual(joined.id, f.split.id)
        XCTAssertEqual(f.panes, [f.a.id, f.b.id, f.c.id, f.other.id])
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id], "the split stayed in the folder and the tab is its pane")
        XCTAssertEqual(f.today, [])
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.last?.kind, .pinned)
        XCTAssertEqual(f.store.combineIntoSplit(f.docs.id, onto: f.split.id), .full, "four panes: full, as anywhere")
    }

    func testATabOfTheSameFolderStacksOntoTheSplit() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        XCTAssertTrue(f.store.canCombineIntoSplit(f.docs.id, onto: f.split.id))
        XCTAssertEqual(f.store.combineIntoSplit(f.docs.id, onto: f.split.id), .combined(f.split.id))
        XCTAssertEqual(f.panes, [f.a.id, f.b.id, f.c.id, f.docs.id])
        XCTAssertEqual(f.inFolder, [f.split.id])
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])
    }

    // MARK: - The folder

    func testASplitInAClosedFolderOpensItWhenAPaneIsShown() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectTab(f.other.id)
        f.store.setFolderExpanded(f.folder.id, false)
        XCTAssertFalse(f.store.isFolderExpanded(f.folder.id))
        XCTAssertTrue(f.store.displayEntries().contains { $0.id == f.split.id }, "a closed folder's split is still one of the space's rows")

        XCTAssertTrue(f.store.focusTab(f.b.id))
        XCTAssertTrue(f.store.isFolderExpanded(f.folder.id), "the folder opens, as for a tab in it")
        XCTAssertEqual(f.store.selectedItemID, f.split.id)
        XCTAssertEqual(f.store.selectedTabID, f.b.id)

        // Closing the folder again keeps the split selected (the sidebar shows it under the folder).
        f.store.setFolderExpanded(f.folder.id, false)
        XCTAssertEqual(f.store.selectedItemID, f.split.id)
        XCTAssertEqual(f.store.selection(among: SidebarTree.leaves(try XCTUnwrap(f.store.folder(withID: f.folder.id)).children).map(\.id),
                                         inSpace: f.space), f.split.id)
    }

    func testTheOutlineAndTheKeyboardsStopsHaveTheSplitInTheFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let folder = try XCTUnwrap(f.store.outline(for: f.space).pinned.first { $0.id == f.folder.id })
        XCTAssertEqual(folder.children.map(\.id), [f.docs.id, f.split.id])
        XCTAssertEqual(folder.children.map(\.kind), [.tab, .split])
        XCTAssertEqual(f.store.outlineOrder(in: f.space), [f.mail.id, f.folder.id, f.docs.id, f.split.id, f.other.id])

        // The rows of the list as the keyboard walks them (`BrowserViewModel.sidebarKeyboardStops`).
        let stops = SidebarKeyboardStops(rows: [
            .init(id: f.mail.id), .init(id: f.folder.id, isExpanded: true),
            .init(id: f.docs.id, depth: 1), .init(id: f.split.id, depth: 1), .init(id: f.other.id),
        ])
        XCTAssertEqual(stops.step(.down, from: f.docs.id), .move(f.split.id))
        XCTAssertEqual(stops.step(.down, from: f.split.id), .move(f.other.id))
        XCTAssertEqual(stops.step(.up, from: f.other.id), .move(f.split.id))
        XCTAssertEqual(stops.step(.left, from: f.split.id), .move(f.folder.id), "from a row inside, Left goes to the folder")
    }

    /// The list's rows: an open folder lists its split one level in; a closed one shows it only while it is selected.
    func testTheListsRowsShowASplitInAClosedFolderOnlyWhileSelected() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectTab(f.other.id)
        func rows() -> [SidebarOutlineRow] {
            SidebarOutlineRow.rows(f.store.outline(for: f.space).pinned, expanded: f.store.expandedFolderIDs, selected: f.store.selectedItemID)
        }
        XCTAssertEqual(rows().map(\.id), [f.mail.id, f.folder.id, f.docs.id, f.split.id])
        XCTAssertEqual(rows().map(\.depth), [0, 0, 1, 1])
        f.store.setFolderExpanded(f.folder.id, false)
        XCTAssertEqual(rows().map(\.id), [f.mail.id, f.folder.id])
        XCTAssertEqual(SidebarOutlineRow.peekCandidates(f.store.outline(for: f.space).pinned, expanded: f.store.expandedFolderIDs),
                       [f.docs.id, f.split.id])
        f.store.selectSplit(f.split.id)
        XCTAssertEqual(rows().map(\.id), [f.mail.id, f.folder.id, f.split.id])
        XCTAssertEqual(rows().last?.depth, 1)
    }

    func testAFoldersTabsCountItsSplitsPanes() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let folder = try XCTUnwrap(f.store.folder(withID: f.folder.id))
        XCTAssertEqual(SidebarTree.tabs(folder.children).map(\.id), [f.docs.id, f.a.id, f.b.id, f.c.id])
        XCTAssertEqual(f.store.carriedTabIDs([f.folder.id]), [f.docs.id, f.a.id, f.b.id, f.c.id])
    }

    func testDeletingAFolderButKeepingItsRowsKeepsTheSplit() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        XCTAssertEqual(f.store.deleteFolder(f.folder.id, keepingChildren: true), [])
        XCTAssertEqual(f.pinned, [f.mail.id, f.docs.id, f.split.id], "where the folder was")
        XCTAssertEqual(f.panes, [f.a.id, f.b.id, f.c.id])
        XCTAssertEqual(f.store.parent(of: f.split.id), .section(spaceID: f.space, section: .pinned))
    }

    func testDeletingAFolderWithItsRowsArchivesTheSplitsTabs() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectSplit(f.split.id)
        let removed = f.store.deleteFolder(f.folder.id, keepingChildren: false)
        XCTAssertEqual(Set(removed), [f.docs.id, f.a.id, f.b.id, f.c.id], "each pane's page is let go")
        XCTAssertNil(f.store.split(withID: f.split.id))
        XCTAssertNil(f.store.tab(withID: f.b.id))
        XCTAssertEqual(f.pinned, [f.mail.id])
        XCTAssertNotEqual(f.store.selectedItemID, f.split.id, "the selection left the deleted row")
        XCTAssertTrue(Set(f.store.archivedTabs.map(\.id)).isSuperset(of: [f.a.id, f.b.id, f.c.id]))
        // Each comes back from the archive as a tab.
        let restored = try XCTUnwrap(f.store.restoreArchivedTab(f.b.id))
        XCTAssertEqual(f.store.kind(of: restored.id), .today)
        XCTAssertEqual(f.today.first, restored.id)
    }

    func testAFolderTakesItsSplitToAnotherSpace() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let home = f.space
        let work = f.store.addSpace(name: "Work").id
        XCTAssertTrue(f.store.moveEntry(f.folder.id, toSpace: work))
        XCTAssertEqual(f.store.spaceContaining(entryID: f.split.id), work)
        XCTAssertEqual(f.store.splitContaining(tabID: f.a.id)?.spaceID, work)
        XCTAssertEqual(f.store.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id, f.split.id])

        // The split alone, out of its folder: the end of the other space's Pinned.
        XCTAssertTrue(f.store.moveEntry(f.split.id, toSpace: home))
        XCTAssertEqual(f.store.outline(for: home).pinned.map(\.id), [f.mail.id, f.split.id])
        XCTAssertEqual(f.store.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id])
    }

    func testASplitComesOutOfAFolderToPinnedOrToday() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .section(spaceID: f.space, section: .unpinned), index: 0))
        XCTAssertEqual(f.today, [f.split.id, f.other.id])
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.kind), [.today, .today, .today])
        XCTAssertEqual(f.inFolder, [f.docs.id])
        f.putSplitInFolder()
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .section(spaceID: f.space, section: .pinned), index: 2))
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id, f.split.id])
    }

    /// Auto-archive acts on Today's plain tabs: a split in a folder is pinned and no tab of Today.
    func testAutoArchiveLeavesASplitInAFolderAlone() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectTab(f.mail.id)
        let later = Date().addingTimeInterval(400 * 24 * 3600)
        f.store.now = { later }
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [f.other.id])
        XCTAssertEqual(f.panes, [f.a.id, f.b.id, f.c.id])
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id])
        XCTAssertFalse(f.store.canKeepFromAutoArchive(f.a.id))
    }

    /// An extension makes a pane of a split in another space's folder its window's active tab.
    func testAPaneOfASplitInAFolderIsSelectedInItsSpaceFromAnother() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let home = f.space
        let work = f.store.addSpace(name: "Work").id
        f.store.selectSpace(work)
        XCTAssertTrue(f.store.selectTabInItsSpace(f.c.id))
        XCTAssertEqual(f.store.activeSpaceID, work)
        XCTAssertEqual(f.store.split(withID: f.split.id)?.focusTabID, f.c.id)
        f.store.selectSpace(home)
        XCTAssertEqual(f.store.selectedItemID, f.split.id)
    }

    // MARK: - ⇧⌘T

    func testAClosedSplitReopensInItsFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectSplit(f.split.id, focusTabID: f.b.id)
        f.store.closeSplit(f.split.id)
        XCTAssertNil(f.store.split(withID: f.split.id))
        XCTAssertEqual(f.inFolder, [f.docs.id], "gone from the folder")
        XCTAssertNotEqual(f.store.selectedItemID, f.split.id)
        let record = try XCTUnwrap(f.store.closedTabStack.records.last)
        XCTAssertEqual(record.placement, .folder(f.folder.id, index: 1))
        XCTAssertEqual(record.split?.tabs.count, 3)

        f.store.setFolderExpanded(f.folder.id, false)
        let focused = try XCTUnwrap(f.store.reopenMostRecentClosedTab())
        XCTAssertEqual(focused.title, "B", "its focused pane")
        let children = try XCTUnwrap(f.store.folder(withID: f.folder.id)).children
        XCTAssertEqual(children.count, 2)
        XCTAssertEqual(children.first?.id, f.docs.id)
        guard case .split(let back)? = children.last else { return XCTFail("the split is back in its folder, after Docs") }
        XCTAssertEqual(back.tabs.map(\.title), ["A", "B", "C"])
        XCTAssertEqual(back.tabs.map(\.kind), [.pinned, .pinned, .pinned])
        XCTAssertEqual(f.store.selectedItemID, back.id)
        XCTAssertTrue(f.store.isFolderExpanded(f.folder.id), "the folder opens to show it")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])
        XCTAssertEqual(f.today, [f.other.id])
    }

    func testAClosedSplitReopensAtItsPlaceInTheFolder() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.moveItem(f.split.id, to: .folder(f.folder.id), index: 0))
        f.store.closeSplit(f.split.id)
        f.store.reopenMostRecentClosedTab()
        let children = try XCTUnwrap(f.store.folder(withID: f.folder.id)).children
        XCTAssertTrue(isSplit(children.first), "before Docs, as it was")
        XCTAssertEqual(children.last?.id, f.docs.id)
    }

    func testAClosedSplitWhoseFolderIsGoneReopensAtTheEndOfPinned() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.closeSplit(f.split.id)
        f.store.deleteFolder(f.folder.id, keepingChildren: true)
        f.store.reopenMostRecentClosedTab()
        let pinned = f.store.content(for: f.space).pinned
        XCTAssertEqual(pinned.map(\.id).prefix(2), [f.mail.id, f.docs.id])
        guard case .split(let back)? = pinned.last else { return XCTFail("at the end of Pinned, as a tab whose folder is gone") }
        XCTAssertEqual(back.tabs.map(\.kind), [.pinned, .pinned, .pinned])
        XCTAssertEqual(pinned.count, 3)
    }

    func testAClosedPaneGoesBackIntoItsSplitInTheFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.closeTab(f.b.id)
        XCTAssertEqual(f.store.closedTabStack.records.last?.splitFolderID, f.folder.id)
        let back = try XCTUnwrap(f.store.reopenMostRecentClosedTab())
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.title), ["A", "B", "C"], "at its place among the panes")
        XCTAssertEqual(f.store.splitContaining(tabID: back.id)?.split.id, f.split.id)
        XCTAssertEqual(f.inFolder, [f.docs.id, f.split.id])
    }

    /// The split is gone by then (its last two panes): the pane reopens in the folder, not at the top of Pinned.
    func testAClosedPaneWhoseSplitIsGoneReopensInTheFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.closeTab(f.c.id)
        f.store.closeTab(f.b.id)
        XCTAssertEqual(f.inFolder, [f.docs.id, f.a.id])
        let back = try XCTUnwrap(f.store.reopenMostRecentClosedTab())
        XCTAssertEqual(back.title, "B")
        XCTAssertEqual(f.store.parent(of: back.id), .folder(f.folder.id))
        XCTAssertEqual(f.inFolder, [f.docs.id, back.id, f.a.id], "where its split was")
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])
    }

    /// A pane of a split at a section's top level reopens as it always did, and its record has no new key.
    func testAClosedPaneOutsideAFolderIsRecordedAsBefore() throws {
        let f = try makeFixture()
        f.store.closeTab(f.c.id)
        let record = try XCTUnwrap(f.store.closedTabStack.records.last)
        XCTAssertNil(record.splitFolderID)
        guard case .splitPane(let splitID, 2, .unpinned, _)? = record.placement else { return XCTFail("\(String(describing: record.placement))") }
        XCTAssertEqual(splitID, f.split.id)
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(record), encoding: .utf8))
        XCTAssertFalse(json.contains("splitFolderID"), "written only for a split in a folder: an older build's file reads the same")
        XCTAssertEqual(try JSONDecoder().decode(ClosedTabRecord.self, from: Data(json.utf8)), record)
    }

    // MARK: - The file

    func testASplitInAFolderSurvivesTheSidebarFile() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        f.store.selectSplit(f.split.id, focusTabID: f.c.id)
        XCTAssertTrue(f.store.renameSplit(f.split.id, to: "Research"))
        f.store.closeTab(f.b.id)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-split-in-folder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sidebar.json")
        let persistence = SidebarFilePersistence(fileURL: file, debounceInterval: 0.01)
        persistence.start(autoSave: f.store)
        persistence.flush()
        persistence.stop()

        let loaded = SidebarFilePersistence.loadStore(fileURL: file) {
            XCTFail("the file did not load")
            return SidebarStore()
        }
        XCTAssertEqual(loaded.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id, f.split.id])
        XCTAssertEqual(loaded.parent(of: f.split.id), .folder(f.folder.id))
        let split = try XCTUnwrap(loaded.split(withID: f.split.id))
        XCTAssertEqual(split, f.store.split(withID: f.split.id), "panes, focus, name, sizes and rank")
        XCTAssertEqual(split.tabs.map(\.id), [f.a.id, f.c.id])
        XCTAssertEqual(split.title, "Research")
        XCTAssertEqual(loaded.selectedItemID, f.split.id)
        XCTAssertEqual(loaded.selectedTabID, f.c.id)
        XCTAssertEqual(loaded.outline(for: loaded.activeSpaceID), f.store.outline(for: f.space))
        XCTAssertEqual(loaded.closedTabStack, f.store.closedTabStack)
        XCTAssertEqual(loaded.closedTabStack.records.last?.splitFolderID, f.folder.id)

        // And the reopened pane rejoins it in the loaded store.
        XCTAssertNotNil(loaded.reopenMostRecentClosedTab())
        XCTAssertEqual(loaded.split(withID: f.split.id)?.tabs.map(\.title), ["A", "B", "C"])
        XCTAssertEqual(loaded.parent(of: f.split.id), .folder(f.folder.id))
    }

    func testTheSnapshotListsTheSplitUnderItsFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let snapshot = try JSONDecoder().decode(SidebarSnapshot.self, from: JSONEncoder().encode(f.store.makeSnapshot()))
        XCTAssertEqual(snapshot.foldersByID[f.folder.id]?.childIDs, [f.docs.id, f.split.id])
        XCTAssertEqual(snapshot.splitsByID[f.split.id]?.tabs.map(\.id), [f.a.id, f.b.id, f.c.id])
        XCTAssertEqual(snapshot.spaceContainers[f.space]?.pinned.childIDs, [f.mail.id, f.folder.id])
        XCTAssertEqual(snapshot.spaceContainers[f.space]?.unpinned.childIDs, [f.other.id])
    }

    // MARK: - Sync

    private func payloads(_ records: [String: SyncRecordBody]) -> [String: SyncRecordPayload] {
        records.mapValues { body in
            SyncRecordPayload(kind: body.kind, fields: body.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "A")) })
        }
    }

    /// The item record's `parent` has named a folder for any row since sync began: no new field, no new record kind.
    func testSyncCarriesASplitInAFolderInTheItemRecordsParent() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        XCTAssertTrue(f.store.renameSplit(f.split.id, to: "Research"))
        let records = SidebarSyncProjection.extract(f.store.makeSnapshot())
        let record = try XCTUnwrap(records[SyncRecordKind.item.recordName(for: f.split.id)])
        XCTAssertEqual(record.kind, .item)
        XCTAssertEqual(record.values["type"]?.stringValue, "split")
        XCTAssertEqual(record.values["parent"]?.stringValue, "folder:\(f.folder.id.uuidString.lowercased())")
        XCTAssertEqual(record.values["space"]?.stringValue, f.space.uuidString.lowercased())
        // The same fields as a split at the top of Pinned writes: nothing is added for the folder.
        let top = try makeFixture()
        XCTAssertTrue(top.store.moveItem(top.split.id, to: .section(spaceID: top.space, section: .pinned), index: 0))
        let topRecord = try XCTUnwrap(SidebarSyncProjection.extract(top.store.makeSnapshot())[SyncRecordKind.item.recordName(for: top.split.id)])
        XCTAssertEqual(Set(record.values.keys), Set(topRecord.values.keys))
        XCTAssertEqual(topRecord.values["parent"]?.stringValue, "pinned:\(top.space.uuidString.lowercased())")
        XCTAssertNil(records[SyncRecordKind.item.recordName(for: f.a.id)], "a pane has no record of its own, as before")

        // Another Mac, with nothing of its own, shows the same folder.
        let other = SidebarStore()
        other.applySnapshot(SidebarSyncProjection.apply(payloads(records), onto: other.makeSnapshot()))
        XCTAssertEqual(other.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id, f.split.id])
        XCTAssertEqual(other.parent(of: f.split.id), .folder(f.folder.id))
        let split = try XCTUnwrap(other.split(withID: f.split.id))
        XCTAssertEqual(split.tabs.map(\.id), [f.a.id, f.b.id, f.c.id])
        XCTAssertEqual(split.tabs.map(\.kind), [.pinned, .pinned, .pinned])
        XCTAssertEqual(split.title, "Research")
        XCTAssertEqual(SidebarSyncProjection.extract(other.makeSnapshot())[SyncRecordKind.item.recordName(for: f.split.id)]?.values["parent"],
                       record.values["parent"], "and writes it back as it read it")
    }

    /// A Mac that applies its own records keeps the split where it is (sync does not move it out).
    func testApplyingItsOwnRecordsLeavesTheSplitInTheFolder() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let snapshot = f.store.makeSnapshot()
        let applied = SidebarSyncProjection.apply(payloads(SidebarSyncProjection.extract(snapshot)), onto: snapshot)
        XCTAssertEqual(applied.foldersByID[f.folder.id]?.childIDs, [f.docs.id, f.split.id])
        XCTAssertEqual(applied.splitsByID[f.split.id]?.tabs.map(\.id), [f.a.id, f.b.id, f.c.id])
        XCTAssertEqual(applied.spaceContainers[f.space]?.pinned.childIDs, [f.mail.id, f.folder.id])
    }

    /// A folder deleted on another Mac: its split goes to the pinned root of its space, as any row does.
    func testASplitWhoseFolderIsGoneElsewhereIsRescuedToPinned() throws {
        let f = try makeFixture()
        f.putSplitInFolder()
        let snapshot = f.store.makeSnapshot()
        var records = SidebarSyncProjection.extract(snapshot)
        records[SyncRecordKind.item.recordName(for: f.folder.id)] = nil
        let applied = SidebarSyncProjection.apply(payloads(records), onto: snapshot)
        XCTAssertNil(applied.foldersByID[f.folder.id])
        XCTAssertEqual(Set(applied.spaceContainers[f.space]?.pinned.childIDs ?? []), [f.mail.id, f.docs.id, f.split.id])
        XCTAssertEqual(applied.splitsByID[f.split.id]?.tabs.count, 3)
    }

    // MARK: - An easel

    func testAnEaselGoesIntoAFolderAndStillWorksThere() throws {
        let f = try makeFixture()
        let document = UUID()
        let easel = f.store.addEaselSidebarItem(documentID: document, section: .pinned)
        XCTAssertTrue(f.store.canMove(easel.id, intoFolder: f.folder.id))
        XCTAssertTrue(f.store.canDropEntries([easel.id], beside: f.docs.id))
        XCTAssertTrue(f.store.moveItem(easel.id, to: .folder(f.folder.id), index: 1))
        XCTAssertEqual(f.inFolder, [f.docs.id, easel.id])
        XCTAssertEqual(f.pinned, [f.mail.id, f.folder.id])

        XCTAssertEqual(f.store.easelRef(withSidebarID: easel.id)?.easelDocumentID, document)
        XCTAssertEqual(f.store.easelRef(forDocumentID: document)?.id, easel.id)
        XCTAssertEqual(f.store.allEaselRefs().map(\.id), [easel.id])
        XCTAssertEqual(f.store.locateEasel(easel.id)?.section, .pinned)
        XCTAssertNil(f.store.locateEasel(f.docs.id), "a tab is no easel")
        f.store.selectEasel(easel.id)
        XCTAssertEqual(f.store.selectedItemID, easel.id)
        XCTAssertEqual(f.store.selectedEaselRef?.id, easel.id)
        XCTAssertNil(f.store.selectedTab)

        // The file keeps it there.
        let loaded = SidebarStore()
        loaded.applySnapshot(try JSONDecoder().decode(SidebarSnapshot.self, from: JSONEncoder().encode(f.store.makeSnapshot())))
        XCTAssertEqual(loaded.folder(withID: f.folder.id)?.children.map(\.id), [f.docs.id, easel.id])
        XCTAssertEqual(loaded.easelRef(withSidebarID: easel.id)?.easelDocumentID, document)
        // Sync leaves an easel where it is (easels are this Mac's own).
        let snapshot = f.store.makeSnapshot()
        let applied = SidebarSyncProjection.apply(payloads(SidebarSyncProjection.extract(snapshot)), onto: snapshot)
        XCTAssertEqual(applied.foldersByID[f.folder.id]?.childIDs, [f.docs.id, easel.id])

        f.store.removeEaselSidebarItem(easel.id)
        XCTAssertEqual(f.inFolder, [f.docs.id])
        XCTAssertNil(f.store.easelRef(withSidebarID: easel.id))
        XCTAssertNotEqual(f.store.selectedItemID, easel.id)
    }

    func testDeletingAnEaselsDocumentRemovesItsRowFromAFolder() throws {
        let f = try makeFixture()
        let document = UUID()
        let inFolder = f.store.addEaselSidebarItem(documentID: document, section: .pinned)
        let inToday = f.store.addEaselSidebarItem(documentID: document, section: .unpinned)
        let kept = f.store.addEaselSidebarItem(documentID: UUID(), section: .pinned)
        XCTAssertTrue(f.store.moveItem(inFolder.id, to: .folder(f.folder.id), index: 0))
        XCTAssertTrue(f.store.moveItem(kept.id, to: .folder(f.folder.id), index: 0))
        f.store.selectEasel(inFolder.id)
        f.store.purgeSidebarReferences(toDocument: document)
        XCTAssertEqual(f.inFolder, [kept.id, f.docs.id])
        XCTAssertFalse(f.today.contains(inToday.id))
        XCTAssertEqual(f.store.allEaselRefs().map(\.id), [kept.id])
        XCTAssertNotEqual(f.store.selectedItemID, inFolder.id)
    }

    func testAnEaselAtASectionsTopLevelIsRemovedAsBefore() throws {
        let f = try makeFixture()
        let easel = f.store.addEaselSidebarItem(documentID: UUID(), section: .unpinned)
        XCTAssertEqual(f.store.locateEasel(easel.id)?.section, .unpinned)
        f.store.selectEasel(easel.id)
        f.store.removeEaselSidebarItem(easel.id)
        XCTAssertNil(f.store.easelRef(withSidebarID: easel.id))
        XCTAssertFalse(f.today.contains(easel.id))
        XCTAssertNotNil(f.store.selectedItemID, "another row takes the selection")
    }

    /// A pane put back in a folder gets its rank from `rankForNewItem`, as every new row does. (It was
    /// `SyncRanks.between` behind a helper of the split code, a way round the old `LexoRank.between`,
    /// which gave the left rank again when that one was the longer.) Panes put back one after another
    /// into the same gap, by both ways a split comes apart, leave the folder's rows in strict rank order.
    func testPanesPutBackAgainAndAgainKeepTheFoldersRanksInOrder_ranksStayOrderedInFolder() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.moveItem(f.other.id, to: .folder(f.folder.id), index: 1))
        var expected = [f.docs.id, f.other.id]
        func assertOrdered(_ step: String, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(f.inFolder, expected, step, file: file, line: line)
            let ranks = try XCTUnwrap(f.store.folder(withID: f.folder.id)).children.map { f.store.rank(of: $0) }
            XCTAssertFalse(ranks.contains(""), step, file: file, line: line)
            XCTAssertTrue(zip(ranks, ranks.dropFirst()).allSatisfy { $0 < $1 }, "\(step): \(ranks)", file: file, line: line)
        }
        try assertOrdered("start")
        for round in 1 ... 12 {
            let t = f.store.addTab(kind: .pinned, title: "T\(round)", url: url("t\(round)"))
            let u = f.store.addTab(kind: .pinned, title: "U\(round)", url: url("u\(round)"))
            for tab in [t, u] { XCTAssertTrue(f.store.moveItem(tab.id, to: .folder(f.folder.id), index: f.inFolder.count)) }
            // A split of Docs and the two new tabs, at Docs's place: the first row of the folder.
            let split = try XCTUnwrap(f.store.createSplit(tabIDs: [f.docs.id, t.id, u.id], orientation: .horizontal))
            expected[0] = split.id
            try assertOrdered("round \(round), split made")
            // One pane leaves: it lands just below the split, above the rows of the rounds before.
            XCTAssertTrue(f.store.removeTabFromSplit(splitID: split.id, tabID: u.id))
            expected.insert(u.id, at: 1)
            try assertOrdered("round \(round), a pane left")
            // The split comes apart where it sits: its other pane goes between Docs and that one.
            XCTAssertTrue(f.store.unsplit(split.id))
            expected[0] = f.docs.id
            expected.insert(t.id, at: 1)
            try assertOrdered("round \(round), separated")
        }
        XCTAssertEqual(expected.count, 26)
    }
}
