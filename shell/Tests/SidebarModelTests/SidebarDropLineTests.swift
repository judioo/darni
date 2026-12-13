import XCTest
@testable import SidebarModel

/// The sidebar's drop line (owner, 2026-12-13): the one place between two
/// rows where a dragged row will land, the rows that make room for it, and
/// what a pointer over the parts of the list that are no row is aimed at.
/// The store's side of a drop at a section's first place is here too: it
/// lands first whatever ranks the rows have.
final class SidebarDropLineTests: XCTestCase {

    // MARK: - A list

    /// Pinned: P1, a folder Work holding F1 and F2, P2. Today: T1, T2, T3.
    private struct Board {
        let store: SidebarStore
        let space: Space.ID
        let p1: UUID, folder: UUID, f1: UUID, f2: UUID, p2: UUID
        let today: [UUID]

        func rows(dragging: Bool = true, pinnedCollapsed: Bool = false, newTabRowLast: Bool = false) -> [SidebarListRow] {
            SidebarListRow.rows(outline: store.outline(for: space), expanded: store.expandedFolderIDs,
                                pinnedCollapsed: pinnedCollapsed, isDragging: dragging, newTabRowLast: newTabRowLast, selection: { _ in nil })
        }

        func index(_ id: UUID, in rows: [SidebarListRow]) -> Int { rows.firstIndex { $0.id == .item(id) }! }
    }

    private func url(_ name: String) -> URL { URL(string: "https://example.com/\(name)")! }

    private func board() -> Board {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let space = store.activeSpaceID
        let p1 = store.addTab(kind: .pinned, title: "P1", url: url("P1")).id
        let inFolder = ["F1", "F2"].map { store.addTab(kind: .pinned, title: $0, url: url($0)).id }
        let folder = store.createFolder(title: "Work", containing: inFolder)!.id
        let p2 = store.addTab(kind: .pinned, title: "P2", url: url("P2")).id
        let today = ["T1", "T2", "T3"].map { store.appendTodayTab(title: $0, url: url($0)).id }
        XCTAssertEqual(store.content(for: space).pinned.map(\.id), [p1, folder, p2])
        XCTAssertEqual(store.content(for: space).today.map(\.id), today)
        XCTAssertTrue(store.isFolderExpanded(folder))
        return Board(store: store, space: space, p1: p1, folder: folder, f1: inFolder[0], f2: inFolder[1], p2: p2, today: today)
    }

    // MARK: - Where the line is

    func testTheRowsOfTheBoard() {
        let b = board()
        XCTAssertEqual(b.rows().map(\.id), [
            .header, .item(b.p1), .item(b.folder), .item(b.f1), .item(b.f2), .item(b.p2), .sectionEnd(.pinned),
            .todayDivider, .newTab, .item(b.today[0]), .item(b.today[1]), .item(b.today[2]), .sectionEnd(.unpinned),
        ])
    }

    func testBeforeARowTheLineIsAboveItAtItsDepth() {
        let b = board(), rows = b.rows()
        XCTAssertEqual(SidebarDropLine.line(for: .before(b.today[0]), in: rows),
                       SidebarDropLine(boundary: b.index(b.today[0], in: rows), depth: 0, section: .unpinned))
        XCTAssertEqual(SidebarDropLine.line(for: .before(b.p1), in: rows), SidebarDropLine(boundary: 1, depth: 0, section: .pinned))
        // Inside the folder: one level in.
        XCTAssertEqual(SidebarDropLine.line(for: .before(b.f2), in: rows),
                       SidebarDropLine(boundary: b.index(b.f2, in: rows), depth: 1, section: .pinned))
    }

    func testAfterARowTheLineIsUnderIt() {
        let b = board(), rows = b.rows()
        XCTAssertEqual(SidebarDropLine.line(for: .after(b.today[0]), in: rows),
                       SidebarDropLine(boundary: b.index(b.today[1], in: rows), depth: 0, section: .unpinned))
        // After a row is the same place as before the next one.
        XCTAssertEqual(SidebarDropLine.line(for: .after(b.today[1]), in: rows), SidebarDropLine.line(for: .before(b.today[2]), in: rows))
        // After the last row of a section: above its end row.
        XCTAssertEqual(SidebarDropLine.line(for: .after(b.today[2]), in: rows),
                       SidebarDropLine(boundary: rows.count - 1, depth: 0, section: .unpinned))
        // The folder's last row: still inside it, so one level in; the row after the folder is at the same place, one level out.
        let underFolder = b.index(b.p2, in: rows)
        XCTAssertEqual(SidebarDropLine.line(for: .after(b.f2), in: rows), SidebarDropLine(boundary: underFolder, depth: 1, section: .pinned))
        XCTAssertEqual(SidebarDropLine.line(for: .before(b.p2), in: rows), SidebarDropLine(boundary: underFolder, depth: 0, section: .pinned))
    }

    func testAfterAnOpenFolderTheLineIsUnderItsLastRow() {
        let b = board(), rows = b.rows()
        // The row lands after the folder and everything in it: that is where the line is.
        XCTAssertEqual(SidebarDropLine.line(for: .after(b.folder), in: rows),
                       SidebarDropLine(boundary: b.index(b.p2, in: rows), depth: 0, section: .pinned))
        // Closed, the folder is one row.
        b.store.setFolderExpanded(b.folder, false)
        let closed = b.rows()
        XCTAssertEqual(SidebarDropLine.line(for: .after(b.folder), in: closed),
                       SidebarDropLine(boundary: b.index(b.p2, in: closed), depth: 0, section: .pinned))
        XCTAssertEqual(b.index(b.p2, in: closed), b.index(b.folder, in: closed) + 1)
    }

    func testTheFirstPlaceInsideAnOpenFolderIsUnderItsRowOneLevelIn() {
        let b = board(), rows = b.rows()
        XCTAssertEqual(SidebarDropLine.line(for: .firstChild(b.folder), in: rows),
                       SidebarDropLine(boundary: b.index(b.f1, in: rows), depth: 1, section: .pinned))
        XCTAssertEqual(SidebarDropLine.line(for: .firstChild(b.folder), in: rows), SidebarDropLine.line(for: .before(b.f1), in: rows))
    }

    func testATabGroupsTabsAreOneLevelInLikeAFoldersRows() throws {
        let b = board()
        // Today: T1, the group Trip holding T2 and T3.
        let group = try XCTUnwrap(b.store.createTabGroup(name: "Trip", in: b.space, containing: [b.today[1], b.today[2]]))
        b.store.setTabGroupExpanded(group.id, true)
        let rows = b.rows()
        XCTAssertEqual(Array(rows.map(\.id).suffix(5)), [.item(b.today[0]), .item(group.id), .item(b.today[1]), .item(b.today[2]), .sectionEnd(.unpinned)])
        XCTAssertEqual(SidebarDropLine.line(for: .before(b.today[2]), in: rows),
                       SidebarDropLine(boundary: b.index(b.today[2], in: rows), depth: 1, section: .unpinned))
        XCTAssertEqual(SidebarDropLine.line(for: .firstChild(group.id), in: rows),
                       SidebarDropLine(boundary: b.index(b.today[1], in: rows), depth: 1, section: .unpinned))
        // After the open group: under its last tab, at the group's own depth.
        XCTAssertEqual(SidebarDropLine.line(for: .after(group.id), in: rows),
                       SidebarDropLine(boundary: rows.count - 1, depth: 0, section: .unpinned))
        // Closed, it shows none of its tabs: after it is under its row.
        b.store.setTabGroupExpanded(group.id, false)
        let closed = b.rows()
        XCTAssertEqual(SidebarDropLine.line(for: .after(group.id), in: closed),
                       SidebarDropLine(boundary: b.index(group.id, in: closed) + 1, depth: 0, section: .unpinned))
        XCTAssertNil(SidebarDropLine.line(for: .before(b.today[1]), in: closed), "a tab that is not on show has no line")
    }

    func testASectionsFirstAndLastPlace() {
        let b = board(), rows = b.rows()
        XCTAssertEqual(SidebarDropLine.line(for: .sectionStart(.unpinned), in: rows),
                       SidebarDropLine(boundary: b.index(b.today[0], in: rows), depth: 0, section: .unpinned))
        XCTAssertEqual(SidebarDropLine.line(for: .sectionStart(.pinned), in: rows), SidebarDropLine(boundary: 1, depth: 0, section: .pinned))
        XCTAssertEqual(SidebarDropLine.line(for: .sectionEnd(.unpinned), in: rows),
                       SidebarDropLine(boundary: rows.count - 1, depth: 0, section: .unpinned), "above Today's end row: under its last row")
        XCTAssertEqual(SidebarDropLine.line(for: .sectionEnd(.pinned), in: rows),
                       SidebarDropLine(boundary: b.index(b.p2, in: rows) + 1, depth: 0, section: .pinned))
        // The last place of Pinned is one level out of the folder's last place.
        XCTAssertEqual(SidebarDropLine.line(for: .sectionEnd(.unpinned), in: rows)?.boundary,
                       SidebarDropLine.line(for: .after(b.today[2]), in: rows)?.boundary)

        // With no end rows in the list (a pane chip still along its own row): under the section's last row.
        let plain = b.rows(dragging: false)
        XCTAssertEqual(SidebarDropLine.line(for: .sectionEnd(.unpinned), in: plain),
                       SidebarDropLine(boundary: plain.count, depth: 0, section: .unpinned), "under the list's last row")
        XCTAssertEqual(SidebarDropLine.line(for: .sectionEnd(.pinned), in: plain),
                       SidebarDropLine(boundary: b.index(b.p2, in: plain) + 1, depth: 0, section: .pinned))
    }

    func testAnEmptySectionHasNoLine() {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let tab = store.appendTodayTab(title: "T1", url: url("T1")).id
        let rows = SidebarListRow.rows(outline: store.outline(for: store.activeSpaceID), expanded: [], pinnedCollapsed: false,
                                       isDragging: true, selection: { _ in nil })
        XCTAssertEqual(rows.map(\.id), [.header, .sectionEnd(.pinned), .todayDivider, .newTab, .item(tab), .sectionEnd(.unpinned)])
        // "Drop here to pin" says it: no line.
        XCTAssertNil(SidebarDropLine.line(for: .sectionEnd(.pinned), in: rows))
        XCTAssertNil(SidebarDropLine.line(for: .sectionStart(.pinned), in: rows))
        // A row that is not in the list has no line either.
        XCTAssertNil(SidebarDropLine.line(for: .before(UUID()), in: rows))
        XCTAssertNil(SidebarDropLine.line(for: .after(UUID()), in: rows))
        XCTAssertNil(SidebarDropLine.line(for: .firstChild(UUID()), in: rows))
    }

    // MARK: - The rows that make room

    func testOnlyTheRowsOfTheLinesSectionFromTheLineOnMakeRoom() throws {
        let b = board(), rows = b.rows()
        func moved(_ line: SidebarDropLine?) throws -> [SidebarListRow.ID] {
            let line = try XCTUnwrap(line)
            return rows.indices.filter { line.opensGap(beforeRowAt: $0, in: rows) }.map { rows[$0].id }
        }
        // Today's first place: every Today row and Today's end row. New Tab, the divider and Pinned stay.
        XCTAssertEqual(try moved(.line(for: .sectionStart(.unpinned), in: rows)),
                       [.item(b.today[0]), .item(b.today[1]), .item(b.today[2]), .sectionEnd(.unpinned)])
        // Between two rows: the rows from there on.
        XCTAssertEqual(try moved(.line(for: .after(b.today[0]), in: rows)), [.item(b.today[1]), .item(b.today[2]), .sectionEnd(.unpinned)])
        // The last place: only the end row, which draws nothing.
        XCTAssertEqual(try moved(.line(for: .sectionEnd(.unpinned), in: rows)), [.sectionEnd(.unpinned)])
        // In Pinned: its rows from the line on and its end row; Today does not move.
        XCTAssertEqual(try moved(.line(for: .before(b.f2), in: rows)), [.item(b.f2), .item(b.p2), .sectionEnd(.pinned)])
        XCTAssertEqual(try moved(.line(for: .sectionStart(.pinned), in: rows)),
                       [.item(b.p1), .item(b.folder), .item(b.f1), .item(b.f2), .item(b.p2), .sectionEnd(.pinned)])
        // An index that is no row moves nothing.
        let line = try XCTUnwrap(SidebarDropLine.line(for: .sectionStart(.pinned), in: rows))
        XCTAssertFalse(line.opensGap(beforeRowAt: rows.count, in: rows))
        XCTAssertFalse(line.opensGap(beforeRowAt: -1, in: rows))
    }

    // MARK: - The list's own drop area

    func testNewTabAndTheRoomAroundItAreTodaysFirstPlace() {
        // Anywhere on New Tab.
        for fraction in [0.0, 0.3, 0.5, 0.99] {
            XCTAssertEqual(SidebarListDropArea.aim(over: .newTab, fraction: fraction), .sectionStart(.unpinned), "at \(fraction)")
        }
        // The Today divider: its lower half goes with New Tab, its upper half is the end of Pinned.
        XCTAssertEqual(SidebarListDropArea.aim(over: .todayDivider, fraction: 0.5), .sectionStart(.unpinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .todayDivider, fraction: 0.9), .sectionStart(.unpinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .todayDivider, fraction: 0.49), .sectionEnd(.pinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .todayDivider, fraction: 0), .sectionEnd(.pinned))
    }

    func testNewTabUnderTodaysRowsIsTodaysLastPlace() {
        // New tabs open › At the bottom: New Tab is under Today's rows, and a drop on it lands beside it.
        for fraction in [0.0, 0.3, 0.5, 0.99] {
            XCTAssertEqual(SidebarListDropArea.aim(over: .newTab, fraction: fraction, newTabRowLast: true), .sectionEnd(.unpinned), "at \(fraction)")
            XCTAssertEqual(SidebarListDropArea.aim(over: .newTab, fraction: fraction, newTabRowLast: false), .sectionStart(.unpinned), "at \(fraction)")
        }
        // The rest of the list is aimed as before: the divider is right above Today's first row now.
        XCTAssertEqual(SidebarListDropArea.aim(over: .todayDivider, fraction: 0.8, newTabRowLast: true), .sectionStart(.unpinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .todayDivider, fraction: 0.2, newTabRowLast: true), .sectionEnd(.pinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .header, fraction: 0.8, newTabRowLast: true), .sectionStart(.pinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: nil, fraction: 0, newTabRowLast: true), .sectionEnd(.unpinned))
    }

    func testWhereNewTabIsIsReadFromTheRows() {
        let b = board()
        XCTAssertFalse(SidebarListDropArea.newTabRowLast(in: b.rows()))
        XCTAssertFalse(SidebarListDropArea.newTabRowLast(in: b.rows(dragging: false)))
        XCTAssertTrue(SidebarListDropArea.newTabRowLast(in: b.rows(newTabRowLast: true)))
        XCTAssertTrue(SidebarListDropArea.newTabRowLast(in: b.rows(dragging: false, newTabRowLast: true)))
        XCTAssertFalse(SidebarListDropArea.newTabRowLast(in: [.header, .todayDivider]), "no New Tab row")
        // An empty Today: New Tab is beside the same place either way, and with no drop row it follows the divider.
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        func rows(dragging: Bool, last: Bool) -> [SidebarListRow] {
            SidebarListRow.rows(outline: store.outline(for: store.activeSpaceID), expanded: [], pinnedCollapsed: false,
                                isDragging: dragging, newTabRowLast: last, selection: { _ in nil })
        }
        XCTAssertTrue(SidebarListDropArea.newTabRowLast(in: rows(dragging: true, last: true)))
        XCTAssertFalse(SidebarListDropArea.newTabRowLast(in: rows(dragging: false, last: true)))
        XCTAssertFalse(SidebarListDropArea.newTabRowLast(in: rows(dragging: true, last: false)))
    }

    func testWithNewTabUnderTodaysRowsTheLineIsAboveItAndItMakesRoom() throws {
        let b = board()
        let rows = b.rows(newTabRowLast: true)
        XCTAssertEqual(Array(rows.map(\.id).suffix(5)), [.item(b.today[0]), .item(b.today[1]), .item(b.today[2]), .sectionEnd(.unpinned), .newTab])
        // Today's last place: under the last tab, above Today's end row and New Tab.
        let last = try XCTUnwrap(SidebarDropLine.line(for: .sectionEnd(.unpinned), in: rows))
        XCTAssertEqual(last, SidebarDropLine(boundary: rows.count - 2, depth: 0, section: .unpinned))
        XCTAssertEqual(rows.indices.filter { last.opensGap(beforeRowAt: $0, in: rows) }.map { rows[$0].id }, [.sectionEnd(.unpinned), .newTab])
        // Today's first place: right under the divider. Every Today row and New Tab under them make room.
        let first = try XCTUnwrap(SidebarDropLine.line(for: .sectionStart(.unpinned), in: rows))
        XCTAssertEqual(first, SidebarDropLine(boundary: b.index(b.today[0], in: rows), depth: 0, section: .unpinned))
        XCTAssertEqual(rows.indices.filter { first.opensGap(beforeRowAt: $0, in: rows) }.map { rows[$0].id },
                       [.item(b.today[0]), .item(b.today[1]), .item(b.today[2]), .sectionEnd(.unpinned), .newTab])
        // A line in Pinned leaves New Tab where it is.
        let pinned = try XCTUnwrap(SidebarDropLine.line(for: .sectionStart(.pinned), in: rows))
        XCTAssertFalse(pinned.opensGap(beforeRowAt: rows.count - 1, in: rows))
        // With no end rows (a link's drag): the last place is right above New Tab.
        let plain = b.rows(dragging: false, newTabRowLast: true)
        XCTAssertEqual(SidebarDropLine.line(for: .sectionEnd(.unpinned), in: plain),
                       SidebarDropLine(boundary: plain.count - 1, depth: 0, section: .unpinned))
        // New Tab heading Today is above every line in Today and never moves.
        let top = b.rows()
        let line = try XCTUnwrap(SidebarDropLine.line(for: .sectionStart(.unpinned), in: top))
        XCTAssertFalse(line.opensGap(beforeRowAt: try XCTUnwrap(top.firstIndex(of: .newTab)), in: top))
    }

    func testTheHeadersLowerHalfIsPinnedsFirstPlace() {
        XCTAssertEqual(SidebarListDropArea.aim(over: .header, fraction: 0.5), .sectionStart(.pinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .header, fraction: 0.95), .sectionStart(.pinned))
        XCTAssertNil(SidebarListDropArea.aim(over: .header, fraction: 0.49), "the space's name is not a place to pin")
    }

    func testTheRoomUnderTheListIsTodaysLastPlace() {
        XCTAssertEqual(SidebarListDropArea.aim(over: nil, fraction: 0), .sectionEnd(.unpinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .sectionEnd(.unpinned, isEmpty: false), fraction: 0.2), .sectionEnd(.unpinned))
        XCTAssertEqual(SidebarListDropArea.aim(over: .sectionEnd(.pinned, isEmpty: true), fraction: 0.7), .sectionEnd(.pinned))
    }

    func testBesideARowItsMidpointDecides() {
        let b = board()
        let row = b.rows().first { $0.id == .item(b.today[0]) }!
        XCTAssertEqual(SidebarListDropArea.aim(over: row, fraction: 0), .before(b.today[0]))
        XCTAssertEqual(SidebarListDropArea.aim(over: row, fraction: 0.49), .before(b.today[0]))
        XCTAssertEqual(SidebarListDropArea.aim(over: row, fraction: 0.5), .after(b.today[0]))
        XCTAssertEqual(SidebarListDropArea.aim(over: row, fraction: 1), .after(b.today[0]))
    }

    // MARK: - The first place, whatever the ranks

    /// Gives Today's rows the ranks given, as rows that came with them have
    /// (the store repairs ties when it loads, so a loaded list has none).
    private func setTodayRanks(_ b: Board, _ ranks: [String]) {
        // In the order shown: rows with one rank are shown in the order they are kept in.
        let kept = b.store.sectionEntries(for: .unpinned, spaceID: b.space)
        var entries = b.today.compactMap { id in kept.first { $0.id == id } } + kept.filter { !b.today.contains($0.id) }
        for (id, rank) in zip(b.today, ranks) { b.store.updateEntryRank(id, in: &entries, newRank: rank) }
        b.store.setSectionEntries(entries, for: .unpinned, spaceID: b.space)
        XCTAssertEqual(Array(b.store.content(for: b.space).today.map(\.id).prefix(b.today.count)), b.today, "the order shown is the order the rows were in")
        XCTAssertEqual(Array(b.store.content(for: b.space).today.map(b.store.rank(of:)).prefix(ranks.count)), ranks)
    }

    private func todayRanks(_ b: Board) -> [String] { b.store.content(for: b.space).today.map(b.store.rank(of:)) }

    func testADropAtIndexZeroLandsFirstWithARankBeforeTheFirstRows() {
        let b = board()
        let first = b.store.rank(of: b.store.content(for: b.space).today[0])
        XCTAssertTrue(b.store.moveItem(b.today[2], to: .section(spaceID: b.space, section: .unpinned), index: 0))
        XCTAssertEqual(b.store.content(for: b.space).today.map(\.id), [b.today[2], b.today[0], b.today[1]])
        XCTAssertLessThan(todayRanks(b)[0], first)
        XCTAssertEqual(todayRanks(b), todayRanks(b).sorted())
        XCTAssertEqual(Set(todayRanks(b)).count, 3)
    }

    func testADropAtIndexZeroLandsFirstWhenTheFirstRowsShareARank() {
        let b = board()
        setTodayRanks(b, ["U", "U", "V"])
        XCTAssertTrue(b.store.moveItem(b.today[2], to: .section(spaceID: b.space, section: .unpinned), index: 0))
        XCTAssertEqual(b.store.content(for: b.space).today.map(\.id), [b.today[2], b.today[0], b.today[1]], "above both rows of the tie")
        XCTAssertLessThan(todayRanks(b)[0], "U", "a rank before the first row's, not the tie's")

        // The same drop as the list's rows make it: before the first row.
        setTodayRanks(Board(store: b.store, space: b.space, p1: b.p1, folder: b.folder, f1: b.f1, f2: b.f2, p2: b.p2,
                            today: [b.today[2], b.today[0], b.today[1]]), ["U", "U", "U"])
        XCTAssertTrue(b.store.moveItem(b.today[1], relativeTo: b.today[2], after: false))
        XCTAssertEqual(b.store.content(for: b.space).today.map(\.id), [b.today[1], b.today[2], b.today[0]], "all three tied: still first")
        XCTAssertLessThan(todayRanks(b)[0], "U")

        // And every row of a selection, together and in order.
        let third = b.store.appendTodayTab(title: "T4", url: url("T4")).id
        XCTAssertEqual(b.store.moveEntries([b.today[0], third], to: .at(.section(spaceID: b.space, section: .unpinned), index: 0)),
                       [b.today[0], third])
        XCTAssertEqual(b.store.content(for: b.space).today.map(\.id), [b.today[0], third, b.today[1], b.today[2]])
        XCTAssertEqual(todayRanks(b), todayRanks(b).sorted())
    }

    func testADropAtIndexZeroLandsFirstInASidebarSavedWithRanksNothingSortsBefore() {
        // "0" is a rank builds up to 1807 could give, and nothing sorts before it. A sidebar that
        // comes into the store with such ranks gets ranks with room (`LexoRank.repaired`), so the
        // first place is there to take.
        let b = board()
        var snapshot = b.store.makeSnapshot()
        for (id, rank) in zip(b.today, ["0", "00", "00"]) { snapshot.tabsByID[id]?.sortRank = rank }
        let store = SidebarStore()
        store.applySnapshot(snapshot)
        XCTAssertEqual(store.content(for: b.space).today.map(\.id), b.today, "the order it was saved in")
        XCTAssertTrue(store.moveItem(b.today[2], to: .section(spaceID: b.space, section: .unpinned), index: 0))
        XCTAssertEqual(store.content(for: b.space).today.map(\.id), [b.today[2], b.today[0], b.today[1]])
        let ranks = store.content(for: b.space).today.map(store.rank(of:))
        XCTAssertEqual(ranks, ranks.sorted())
        XCTAssertEqual(Set(ranks).count, 3, "ranks of their own: \(ranks)")
    }

    func testADropAtAPinnedFoldersFirstPlaceLandsFirstWhenItsRowsShareARank() {
        let b = board()
        var pinned = b.store.sectionEntries(for: .pinned, spaceID: b.space)
        guard var children = SidebarTree.children(of: b.folder, in: pinned) else { return XCTFail("no folder") }
        b.store.updateEntryRank(b.f1, in: &children, newRank: "TU")
        b.store.updateEntryRank(b.f2, in: &children, newRank: "TU")
        SidebarTree.setChildren(children, of: b.folder, in: &pinned)
        b.store.setSectionEntries(pinned, for: .pinned, spaceID: b.space)
        XCTAssertEqual(b.store.folder(withID: b.folder)?.children.map(\.id), [b.f1, b.f2])

        // P2 before the folder's first row: into the folder, first.
        XCTAssertTrue(b.store.moveItem(b.p2, relativeTo: b.f1, after: false))
        XCTAssertEqual(b.store.entries(in: .folder(b.folder)).map(\.id), [b.p2, b.f1, b.f2])
        XCTAssertLessThan(b.store.entries(in: .folder(b.folder)).map(b.store.rank(of:))[0], "TU")
    }
}
