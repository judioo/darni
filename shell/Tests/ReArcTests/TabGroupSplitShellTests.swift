import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Splits in tab groups in the shell (docs/FEATURE-SPECS/SPLITS-IN-TAB-GROUPS.md §5 and §6): the
/// sidebar's real drop targets with no screen (`SidebarDropHarness`), the menus' commands, the list's
/// rows and the keyboard's stops, the questions before a group loses its last tabs.
@MainActor
final class TabGroupSplitShellTests: XCTestCase, SidebarDropHarness {
    private func url(_ host: String) -> URL { URL(string: "https://\(host).test/")! }

    var pasteboards: [NSPasteboard] = []

    override func tearDown() {
        pasteboards.forEach { $0.releaseGlobally() }
        pasteboards = []
        super.tearDown()
    }

    private final class Asked {
        var questions: [TabGroupDeletionQuestion] = []
        var answer = TabGroupDeletionAnswer(delete: false)
    }

    /// Today: Maps (on show), the group "Trip" (open) holding Docs and News, then a split of A and B.
    private struct Fixture {
        let model: BrowserViewModel
        let store: SidebarStore
        let window = SidebarWindowID()
        let space: Space.ID
        let maps: SidebarModel.Tab, docs: SidebarModel.Tab, news: SidebarModel.Tab
        let a: SidebarModel.Tab, b: SidebarModel.Tab
        let group: TabGroup.ID
        let row: UUID
        let split: SplitViewItem
        let asked: Asked

        var members: [UUID] { store.tabGroup(withID: group)?.members.map(\.id) ?? [] }
        var tabs: [UUID] { store.tabGroup(withID: group)?.tabs.map(\.id) ?? [] }
        var today: [UUID] { store.outline(for: space).today.map(\.id) }
    }

    private func makeFixture() throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let space = store.activeSpaceID
        let b = store.addTab(kind: .today, title: "B", url: url("b"))
        let a = store.addTab(kind: .today, title: "A", url: url("a"))
        let news = store.addTab(kind: .today, title: "News", url: url("news"))
        let docs = store.addTab(kind: .today, title: "Docs", url: url("docs"))
        let maps = store.addTab(kind: .today, title: "Maps", url: url("maps"))
        let row = try XCTUnwrap(store.createTabGroup(name: "Trip", color: .green, in: space, containing: [docs.id, news.id]))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [a.id, b.id], orientation: .horizontal))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-split-in-group-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-split-in-group-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-split-in-group-links-\(UUID().uuidString)")!
        model.sidebarWidth = 228
        model.tabGroupsEnabled = true
        model.asksBeforeDeletingTabGroup = true
        let asked = Asked()
        model.answerTabGroupDeletion = { question in
            asked.questions.append(question)
            return asked.answer
        }
        let f = Fixture(model: model, store: store, space: space, maps: maps, docs: docs, news: news, a: a, b: b,
                        group: row.groupID, row: row.id, split: split, asked: asked)
        store.registerWindow(f.window, spaceID: space)
        store.windowBecameKey(f.window)
        model.selectTab(maps.id)
        XCTAssertEqual(f.today, [maps.id, row.id, split.id])
        XCTAssertEqual(f.members, [docs.id, news.id])
        return f
    }

    private func withSidebar(_ f: Fixture, _ body: (_ host: NSView, _ window: NSWindow) throws -> Void) throws {
        try Build1164TestSupport.hosted(WindowSidebar(model: f.model, window: f.window), size: NSSize(width: 228, height: 700)) { host, window in
            try body(host, window)
        }
    }

    // MARK: - The drag

    /// A split's row dropped on a group's row joins the end of the group, whole.
    func testASplitDroppedOnAGroupsRowJoinsItWhole_dropIntoGroupOffered() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            let board = sidebarDrag(of: f.split.id)
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(f.row), in: host, space: f.space)), host: host, window: window)
            XCTAssertEqual(result.operation, .move, "the group's row offers “into” for a split")
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.members, [f.docs.id, f.news.id, f.split.id])
            XCTAssertEqual(f.today, [f.maps.id, f.row])
            XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id])
            XCTAssertNil(f.model.sidebarDrag, "the drop ends the drag")
            XCTAssertTrue(f.asked.questions.isEmpty)

            // The list shows it as the group's third row, one level in.
            settle(host)
            let rows = try list(in: host, space: f.space).controller.rows.map(\.id)
            let groupAt = try XCTUnwrap(rows.firstIndex(of: .item(f.row)))
            XCTAssertEqual(Array(rows[groupAt ... groupAt + 3]), [.item(f.row), .item(f.docs.id), .item(f.news.id), .item(f.split.id)])
        }
    }

    /// The same drag in and out again: beside a member, then out onto a section's row.
    func testAFakeDragOfASplitIntoAGroupAndOutAgain_headlessDropInAndOut() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            // In: before News, a member of the group.
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            var result = try drop(sidebarDrag(of: f.split.id), at: point(.before, of: try frame(of: .item(f.news.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.members, [f.docs.id, f.split.id, f.news.id], "at that place")
            XCTAssertEqual(f.store.tabGroupID(holding: f.split.id), f.group)

            // Reorder inside the group: after News.
            settle(host)
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            result = try drop(sidebarDrag(of: f.split.id), at: point(.after, of: try frame(of: .item(f.news.id), in: host, space: f.space)),
                              host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.members, [f.docs.id, f.news.id, f.split.id])
            XCTAssertTrue(f.asked.questions.isEmpty, "a move inside the group asks nothing")

            // Out: before Maps, a row of Today. The split leaves whole and is a split row of the section.
            settle(host)
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.split.id
            settle(host)
            result = try drop(sidebarDrag(of: f.split.id), at: point(.before, of: try frame(of: .item(f.maps.id), in: host, space: f.space)),
                              host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.members, [f.docs.id, f.news.id])
            XCTAssertEqual(f.today, [f.split.id, f.maps.id, f.row])
            XCTAssertNil(f.store.tabGroupID(holding: f.split.id))
            XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id])
        }
    }

    /// Owner, 2026-12-03 (decision 3): a tab held on the middle of a tab inside a group makes a split
    /// there, and the dropped tab joins the group as a pane.
    func testATabHeldOnAGroupsTabMakesASplitInTheGroup() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.maps.id
            settle(host)
            let board = sidebarDrag(of: f.maps.id)
            let middle = point(.middle, of: try frame(of: .item(f.news.id), in: host, space: f.space))
            try enter(board, at: middle, host: host, window: window)
            // Stacking waits for the pointer to rest on the row's middle (`SidebarGroupingDwell`).
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(f.news.id), in: host, space: f.space)), host: host, window: window)
            XCTAssertEqual(result.operation, .move)
            XCTAssertTrue(result.performed)
            let split = try XCTUnwrap(f.store.splitContaining(tabID: f.news.id)?.split, "the drop made no split (it only moved the row)")
            XCTAssertEqual(split.tabs.map(\.id), [f.news.id, f.maps.id])
            XCTAssertEqual(f.members, [f.docs.id, split.id], "in the group, where News was")
            XCTAssertEqual(f.store.tabGroupID(holding: f.maps.id), f.group, "Maps joined the group as a pane")
            XCTAssertEqual(f.today, [f.row, f.split.id])
            XCTAssertEqual(f.store.selectedItemID(in: f.window), split.id)
            XCTAssertTrue(f.asked.questions.isEmpty)

            // The list shows the split as a row of the group, one level in, and the keys stop on it.
            settle(host)
            let stops = try list(in: host, space: f.space).controller.keyboardStops()
            XCTAssertEqual(stops.rows.first { $0.id == split.id }?.depth, 1)
            XCTAssertEqual(stops.step(.down, from: f.docs.id), .move(split.id))
        }
    }

    /// Two of the group's own tabs: held on each other they stack, in the group.
    func testAGroupsTabHeldOnAnotherOfItsTabsMakesASplitInTheGroup() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.news.id
            settle(host)
            let board = sidebarDrag(of: f.news.id)
            try enter(board, at: point(.middle, of: try frame(of: .item(f.docs.id), in: host, space: f.space)), host: host, window: window)
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            let result = try drop(board, at: point(.middle, of: try frame(of: .item(f.docs.id), in: host, space: f.space)), host: host, window: window)
            XCTAssertTrue(result.performed)
            let split = try XCTUnwrap(f.store.splitContaining(tabID: f.docs.id)?.split)
            XCTAssertEqual(split.tabs.map(\.id), [f.docs.id, f.news.id])
            XCTAssertEqual(f.members, [split.id])
            XCTAssertEqual(f.tabs.count, 2, "the group still has its two tabs")
        }
    }

    /// A quick pass over the middle of a group's tab still only moves the row beside it, into the group.
    func testATabDroppedOnAGroupsTabWithoutRestingThereOnlyMoves() throws {
        let f = try makeFixture()
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.maps.id
            settle(host)
            let result = try drop(sidebarDrag(of: f.maps.id), at: point(.before, of: try frame(of: .item(f.news.id), in: host, space: f.space)),
                                  host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertNil(f.store.splitContaining(tabID: f.news.id))
            XCTAssertEqual(f.members, [f.docs.id, f.maps.id, f.news.id])
        }
    }

    /// A tab held on a split that is in a group becomes its last pane, and joins the group.
    func testATabHeldOnAGroupsSplitAddsAPane() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        try withSidebar(f) { host, window in
            f.model.sidebarDragBinding(in: f.window).wrappedValue = f.maps.id
            settle(host)
            let board = sidebarDrag(of: f.maps.id)
            let spot = point(.middle, of: try frame(of: .item(f.split.id), in: host, space: f.space))
            try enter(board, at: spot, host: host, window: window)
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            let result = try drop(board, at: spot, host: host, window: window)
            XCTAssertTrue(result.performed)
            XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id, f.maps.id])
            XCTAssertEqual(f.store.tabGroupID(holding: f.maps.id), f.group)
            XCTAssertEqual(f.members, [f.docs.id, f.news.id, f.split.id])
        }
    }

    /// Add Split View (⌃⇧=) with a group's tab on show: the split is made in the group, a blank
    /// pane beside the tab. With a group's split on show: a blank pane joins it, in the group.
    func testAddSplitViewOnAGroupsTabMakesTheSplitInTheGroup() throws {
        let f = try makeFixture()
        f.model.selectTab(f.news.id)
        f.model.addSplitView(orientation: .horizontal)
        let split = try XCTUnwrap(f.store.splitContaining(tabID: f.news.id)?.split)
        XCTAssertEqual(split.tabs.count, 2)
        XCTAssertEqual(split.tabs.first?.id, f.news.id)
        XCTAssertEqual(f.members, [f.docs.id, split.id], "in the group, where News was")
        XCTAssertEqual(f.store.tabGroupID(holding: split.tabs[1].id), f.group, "the blank pane is one of the group's tabs")
        XCTAssertEqual(f.store.selectedItemID(in: f.window), split.id)
        f.model.addSplitView(orientation: .horizontal)
        XCTAssertEqual(f.store.split(withID: split.id)?.tabs.count, 3)
        XCTAssertEqual(f.tabs.count, 4)
        XCTAssertEqual(f.members.count, 2)
        // Open in Split View with two of the group's tabs, and with a tab from outside named second.
        let g = try makeFixture()
        XCTAssertTrue(g.model.canOpenInSplitView([g.docs.id, g.news.id]))
        g.model.openInSplitView([g.docs.id, g.news.id])
        XCTAssertEqual(g.members.count, 1)
        XCTAssertEqual(g.store.split(withID: g.members[0])?.tabs.map(\.id), [g.docs.id, g.news.id])
    }

    // MARK: - Security: one profile per split, no private tab

    /// A tab of another profile held on the middle of a group's tab makes no split and joins no
    /// group: the group takes tabs of its own profile only, so the drop has no place there.
    func testAnotherProfilesTabHeldOnAGroupsTabMakesNoSplitAndJoinsNoGroup() throws {
        let f = try makeFixture()
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let report = f.store.addTab(kind: .today, title: "Report", url: url("report"), in: workSpace)
        let workWindow = SidebarWindowID()
        f.store.registerWindow(workWindow, spaceID: workSpace)
        let before = f.store.makeSnapshot().tabGroups
        try withSidebar(f) { host, window in
            for target in [f.news.id, f.docs.id] {
                f.model.beginSidebarDrag(report.id, in: workWindow)
                let board = sidebarDrag(of: report.id)
                try enter(board, at: point(.middle, of: try frame(of: .item(target), in: host, space: f.space)), host: host, window: window)
                RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
                _ = try drop(board, at: point(.middle, of: try frame(of: .item(target), in: host, space: f.space)), host: host, window: window)
                settle(host)
            }
            XCTAssertNil(f.store.splitContaining(tabID: f.news.id), "no split with another profile's tab")
            XCTAssertNil(f.store.splitContaining(tabID: report.id))
            XCTAssertNil(f.store.tabGroupID(holding: report.id), "and it is in no group")
            XCTAssertEqual(f.store.makeSnapshot().tabGroups, before, "the group is as it was")
            XCTAssertEqual(f.store.profileID(ofTab: report.id), work.id, "its pages stay in its own profile")
            // If the drop asked, saying yes still makes no pane and puts no tab of another profile in the group.
            if f.model.pendingProfileMove != nil { f.model.confirmProfileMove() }
            XCTAssertNil(f.store.splitContaining(tabID: report.id))
            XCTAssertNil(f.store.tabGroupID(holding: report.id))
            for tab in f.store.tabGroup(withID: f.group)?.tabs ?? [] {
                XCTAssertEqual(f.store.profileID(ofTab: tab.id), f.store.tabGroup(withID: f.group)?.profileID)
            }
        }
    }

    /// The same onto a split that sits in the group: it takes no pane from another profile.
    func testAnotherProfilesTabHeldOnAGroupsSplitJoinsNoSplit() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let report = f.store.addTab(kind: .today, title: "Report", url: url("report"), in: workSpace)
        let workWindow = SidebarWindowID()
        f.store.registerWindow(workWindow, spaceID: workSpace)
        try withSidebar(f) { host, window in
            f.model.beginSidebarDrag(report.id, in: workWindow)
            let board = sidebarDrag(of: report.id)
            let spot = point(.middle, of: try frame(of: .item(f.split.id), in: host, space: f.space))
            try enter(board, at: spot, host: host, window: window)
            RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
            _ = try drop(board, at: spot, host: host, window: window)
            if f.model.pendingProfileMove != nil { f.model.confirmProfileMove() }
            XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id], "no pane from another profile")
            XCTAssertNil(f.store.tabGroupID(holding: report.id))
            XCTAssertNil(f.store.splitContaining(tabID: report.id))
        }
    }

    /// No private tab can be a pane of a group's split. A private window's tabs are not rows of the
    /// sidebar's store: a drag that carries a private tab's id has no row to move, on a group's tab,
    /// on its split or on its row.
    func testAPrivateTabNeverBecomesAPaneOfAGroupsSplit() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        let privateTab = UUID()
        let before = f.store.makeSnapshot()
        try withSidebar(f) { host, window in
            for target in [f.news.id, f.split.id, f.row] {
                let board = sidebarDrag(of: privateTab)
                let spot = point(.middle, of: try frame(of: .item(target), in: host, space: f.space))
                try enter(board, at: spot, host: host, window: window)
                RunLoop.main.run(until: Date().addingTimeInterval(SidebarGroupingDwell.delay + 0.1))
                _ = try drop(board, at: spot, host: host, window: window)
                settle(host)
            }
            XCTAssertEqual(f.store.makeSnapshot().tabGroups, before.tabGroups)
            XCTAssertEqual(f.store.makeSnapshot().splitsByID, before.splitsByID)
            XCTAssertNil(f.store.tab(withID: privateTab))
        }
        // The commands refuse it too.
        f.model.combineIntoSplit(privateTab, onto: f.news.id)
        f.model.combineIntoSplit(privateTab, onto: f.split.id)
        XCTAssertFalse(f.model.addTab(privateTab, toGroup: f.group))
        f.model.addTabs([privateTab], toGroup: f.group)
        XCTAssertEqual(f.store.makeSnapshot().tabGroups, before.tabGroups)
    }

    // MARK: - The menus

    private typealias GroupItems = TabGroupMemberMenuItems

    private func titles(_ id: UUID, _ f: Fixture) -> [String] {
        GroupItems.choice(for: id, model: f.model).titles(GroupItems.noun(for: id, in: f.store))
    }

    /// One rule for a tab and for a split (`TabGroupMemberMenuItems`), here for a split.
    func testTheSplitsMenuHasItsGroupItems_menusForSplit() throws {
        let f = try makeFixture()
        XCTAssertEqual(GroupItems.noun(for: f.split.id, in: f.store), .split)
        // Outside a group: Add Split to New Group, and Add Split to Group ▸ with the groups that can take it.
        XCTAssertEqual(GroupItems.choice(for: f.split.id, model: f.model), .add(groups: [f.group]))
        XCTAssertEqual(titles(f.split.id, f), ["Add Split to New Group", "Add Split to Group"])
        // Add Split to Group ▸ Trip.
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        XCTAssertEqual(f.members, [f.docs.id, f.news.id, f.split.id])
        // Inside a group with no other group: Add Split to New Group and Remove from Group, no submenu.
        XCTAssertEqual(GroupItems.choice(for: f.split.id, model: f.model), .member(otherGroups: []))
        XCTAssertEqual(titles(f.split.id, f), ["Add Split to New Group", "Remove from Group"])
        // With another group: Move to Group ▸ lists it, and never the split's own.
        let other = try XCTUnwrap(f.store.createTabGroup(name: "Work", in: f.space, containing: [f.maps.id]))
        XCTAssertEqual(GroupItems.choice(for: f.split.id, model: f.model), .member(otherGroups: [other.groupID]))
        XCTAssertEqual(titles(f.split.id, f), ["Add Split to New Group", "Move to Group", "Remove from Group"])
        // Move to Group ▸ Work: the split goes whole, to the end of that group.
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: other.groupID))
        XCTAssertEqual(f.members, [f.docs.id, f.news.id])
        XCTAssertEqual(f.store.tabGroup(withID: other.groupID)?.members.map(\.id), [f.maps.id, f.split.id])
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id], "one unit: its panes together")
        XCTAssertEqual(GroupItems.choice(for: f.split.id, model: f.model), .member(otherGroups: [f.group]))
        XCTAssertTrue(f.asked.questions.isEmpty, "neither group lost its last tab")
        // Add Split to New Group, from inside a group: out of it, into a new one, whole, its editor open.
        let made = try XCTUnwrap(f.model.newTabGroup(in: f.space, containing: [f.split.id]))
        XCTAssertEqual(f.store.tabGroup(withID: made.groupID)?.members.map(\.id), [f.split.id])
        XCTAssertEqual(f.store.tabGroup(withID: made.groupID)?.displayName, "2 Tabs", "a split counts its panes")
        XCTAssertEqual(f.store.tabGroup(withID: other.groupID)?.members.map(\.id), [f.maps.id])
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id])
        XCTAssertEqual(f.model.tabGroupEditor?.groupID, made.groupID)
        XCTAssertEqual(Set(try XCTUnwrap(otherGroups(of: f.split.id, f))), [f.group, other.groupID])
        // Remove from Group. The split is its new group's only member: taking it out asks, and
        // Delete Group is the answer. It lands whole, a row of Today.
        f.asked.answer = TabGroupDeletionAnswer(delete: true)
        f.model.removeTabFromGroup(f.split.id, in: f.window)
        XCTAssertEqual(f.asked.questions.last?.title, "Remove tabs and delete group?")
        XCTAssertNil(f.store.tabGroup(withID: made.groupID))
        XCTAssertNil(f.store.tabGroupID(holding: f.split.id))
        XCTAssertTrue(f.today.contains(f.split.id))
        XCTAssertNotNil(f.store.split(withID: f.split.id))
        // With no group to go to there is no submenu; with the setting off, nothing to add.
        f.model.deleteTabGroup(f.group)
        f.model.deleteTabGroup(other.groupID)
        XCTAssertEqual(titles(f.split.id, f), ["Add Split to New Group"])
        f.model.tabGroupsEnabled = false
        XCTAssertEqual(GroupItems.choice(for: f.split.id, model: f.model), GroupItems.Choice.none)
        XCTAssertEqual(titles(f.split.id, f), [])
    }

    private func otherGroups(of id: UUID, _ f: Fixture) -> [TabGroup.ID]? {
        if case .member(let groups) = GroupItems.choice(for: id, model: f.model) { return groups }
        return nil
    }

    /// The same rule for a plain tab: in no group it is offered what it was; in a group, Add Tab
    /// to New Group, Move to Group ▸ with the other groups, and Remove from Group.
    func testATabsMenuHasTheSameGroupItems_menusForTab() throws {
        let f = try makeFixture()
        XCTAssertEqual(GroupItems.noun(for: f.maps.id, in: f.store), .tab)
        // In no group: Add Tab to New Group, and Add Tab to Group ▸ with the groups that can take it.
        XCTAssertEqual(GroupItems.choice(for: f.maps.id, model: f.model), .add(groups: [f.group]))
        XCTAssertEqual(titles(f.maps.id, f), ["Add Tab to New Group", "Add Tab to Group"])
        // In a group, the only one: no submenu.
        XCTAssertEqual(GroupItems.choice(for: f.docs.id, model: f.model), .member(otherGroups: []))
        XCTAssertEqual(titles(f.docs.id, f), ["Add Tab to New Group", "Remove from Group"])
        // In a group, with another: Move to Group ▸ lists the other, never its own.
        let other = try XCTUnwrap(f.store.createTabGroup(name: "Work", in: f.space, containing: [f.maps.id]))
        XCTAssertEqual(GroupItems.choice(for: f.docs.id, model: f.model), .member(otherGroups: [other.groupID]))
        XCTAssertEqual(titles(f.docs.id, f), ["Add Tab to New Group", "Move to Group", "Remove from Group"])
        XCTAssertEqual(GroupItems.choice(for: f.maps.id, model: f.model), .member(otherGroups: [f.group]))
        // Move to Group ▸ Work.
        XCTAssertTrue(f.model.addTab(f.docs.id, toGroup: other.groupID))
        XCTAssertEqual(f.members, [f.news.id])
        XCTAssertEqual(f.store.tabGroup(withID: other.groupID)?.members.map(\.id), [f.maps.id, f.docs.id])
        // Add Tab to New Group, from inside a group: out of it, into a new one.
        let made = try XCTUnwrap(f.model.newTabGroup(in: f.space, containing: [f.docs.id]))
        XCTAssertEqual(f.store.tabGroup(withID: made.groupID)?.members.map(\.id), [f.docs.id])
        XCTAssertEqual(f.store.tabGroup(withID: other.groupID)?.members.map(\.id), [f.maps.id])
        XCTAssertEqual(Set(try XCTUnwrap(otherGroups(of: f.docs.id, f))), [f.group, other.groupID])
        XCTAssertTrue(f.asked.questions.isEmpty, "no group lost its last tab")
        // Remove from Group: a plain tab of Today again.
        f.model.removeTabFromGroup(f.maps.id, in: f.window)
        XCTAssertEqual(f.asked.questions.last?.title, "Remove tab and delete group?", "it was Work's last tab")
        f.asked.answer = TabGroupDeletionAnswer(delete: true)
        f.model.removeTabFromGroup(f.maps.id, in: f.window)
        XCTAssertNil(f.store.tabGroupID(holding: f.maps.id))
        XCTAssertTrue(f.today.contains(f.maps.id))
        // A pane is not a row of its own: its split has the items.
        XCTAssertEqual(GroupItems.choice(for: f.a.id, model: f.model), .add(groups: []))
    }

    /// With Settings › General › Tab groups off, a member keeps Remove from Group and nothing else
    /// is offered, for a tab and for a split alike.
    func testWithTheSettingOffAMemberKeepsRemoveFromGroupAlone_menusWithSettingOff() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        f.model.tabGroupsEnabled = false
        for member in [f.docs.id, f.split.id] {
            XCTAssertEqual(GroupItems.choice(for: member, model: f.model), .removeOnly)
            XCTAssertEqual(titles(member, f), ["Remove from Group"])
        }
        XCTAssertEqual(GroupItems.choice(for: f.maps.id, model: f.model), GroupItems.Choice.none)
        XCTAssertEqual(titles(f.maps.id, f), [])
        // Remove from Group still works: the split leaves whole, to just below the group's row.
        f.model.removeTabFromGroup(f.split.id, in: f.window)
        XCTAssertEqual(f.today, [f.maps.id, f.row, f.split.id])
        XCTAssertEqual(f.members, [f.docs.id, f.news.id])
        XCTAssertNotNil(f.store.split(withID: f.split.id))
    }

    /// A selection's menu counts tabs: "Add 3 Tabs to New Group" for one tab and one split of two.
    func testASelectionsNewGroupCountsTabsAndTakesTheSplitWhole() throws {
        let f = try makeFixture()
        let rows = SelectionContextMenu.groupableRows([f.maps.id, f.split.id, f.row], in: f.store)
        XCTAssertEqual(rows.rows, [f.maps.id, f.split.id], "a tab and a split; not a group's row")
        XCTAssertEqual(rows.tabCount, 3)
        let made = try XCTUnwrap(f.model.newTabGroup(in: f.space, containing: rows.rows))
        XCTAssertEqual(f.store.tabGroup(withID: made.groupID)?.members.map(\.id), [f.maps.id, f.split.id])
        XCTAssertEqual(f.store.tabGroup(withID: made.groupID)?.tabs.count, 3)
        // A pane is not a row of its own.
        XCTAssertEqual(SelectionContextMenu.groupableRows([f.a.id], in: f.store).rows, [])
    }

    /// Several rows dropped on a group's row go row by row.
    func testSeveralRowsDroppedOnAGroupGoRowByRow() throws {
        let f = try makeFixture()
        let folder = try XCTUnwrap(f.store.createFolder(title: "Folder", in: f.space))
        f.model.addTabs([f.maps.id, f.split.id, folder.id], toGroup: f.group)
        XCTAssertEqual(f.members, [f.docs.id, f.news.id, f.maps.id, f.split.id])
        XCTAssertNotNil(f.store.folder(withID: folder.id), "the folder stays where it was")
    }

    // MARK: - The last member

    /// Close Split View on the group's only member asks "Close tabs and delete group?"; Cancel leaves both.
    func testCloseSplitViewOnTheOnlyMemberAsksAndCancelLeavesEverything() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        f.store.closeTab(f.docs.id)
        f.store.closeTab(f.news.id)
        XCTAssertEqual(f.members, [f.split.id])
        f.model.closeSplit(f.split.id)
        XCTAssertEqual(f.asked.questions.count, 1)
        XCTAssertEqual(f.asked.questions.first?.title, "Close tabs and delete group?", "tabs: the split is two")
        XCTAssertEqual(f.members, [f.split.id], "Cancel leaves the split and the group as they were")
        XCTAssertNotNil(f.store.split(withID: f.split.id))

        // Closing one pane of it asks nothing: one tab is left.
        f.model.closeTab(f.a.id)
        XCTAssertEqual(f.asked.questions.count, 1)
        XCTAssertEqual(f.members, [f.b.id])
    }

    func testCloseSplitViewWithDeleteGroupClosesBoth() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        f.store.closeTab(f.docs.id)
        f.store.closeTab(f.news.id)
        f.asked.answer = TabGroupDeletionAnswer(delete: true)
        f.model.closeSplit(f.split.id)
        XCTAssertEqual(f.asked.questions.count, 1)
        XCTAssertNil(f.store.split(withID: f.split.id))
        XCTAssertNil(f.store.tabGroup(withID: f.group), "the group went with its last tabs")
        // With another member in the group there is no question.
        let g = try makeFixture()
        XCTAssertTrue(g.model.addTab(g.split.id, toGroup: g.group))
        g.model.closeSplit(g.split.id)
        XCTAssertTrue(g.asked.questions.isEmpty)
        XCTAssertEqual(g.members, [g.docs.id, g.news.id])
        // And a split outside any group closes as it always did.
        let h = try makeFixture()
        h.model.closeSplit(h.split.id)
        XCTAssertTrue(h.asked.questions.isEmpty)
        XCTAssertNil(h.store.split(withID: h.split.id))
    }

    /// Dragging the group's only member out, when it is a split, asks "Remove tabs and delete group?".
    func testRemovingTheOnlyMemberASplitAsks() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        f.store.closeTab(f.docs.id)
        f.store.closeTab(f.news.id)
        f.model.removeTabFromGroup(f.split.id, in: f.window)
        XCTAssertEqual(f.asked.questions.first?.title, "Remove tabs and delete group?")
        XCTAssertEqual(f.members, [f.split.id], "Cancel: nothing moved")
        f.model.moveItem(f.split.id, to: .section(spaceID: f.space, section: .unpinned), index: 0)
        XCTAssertEqual(f.asked.questions.count, 2)
        XCTAssertEqual(f.members, [f.split.id])
        f.asked.answer = TabGroupDeletionAnswer(delete: true)
        f.model.removeTabFromGroup(f.split.id, in: f.window)
        XCTAssertNil(f.store.tabGroup(withID: f.group))
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id], "the split stays open, whole")
    }

    // MARK: - The list, the keyboard, the bar

    /// The outline row for a group lists a split child, and the split's row has the group's colour bar.
    func testTheGroupsOutlineListsASplitChildWithTheColourBar_outlineShowsSplitChild() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        let node = try XCTUnwrap(f.store.outline(for: f.space).today.first { $0.id == f.row })
        XCTAssertEqual(node.children.map(\.id), [f.docs.id, f.news.id, f.split.id])
        XCTAssertEqual(node.children.map(\.kind), [.tab, .tab, .split])
        let listed = SidebarRowItem.rows(f.store.content(for: f.space).today, expanded: [f.row], selected: nil)
        XCTAssertEqual(listed.map(\.id), [f.maps.id, f.row, f.docs.id, f.news.id, f.split.id])
        XCTAssertEqual(listed.map(\.depth), [0, 0, 1, 1, 1])
        // The bar: the group's colour, for the split as for the group's tabs, at the same place.
        XCTAssertEqual(f.store.tabGroupColor(holding: f.split.id), .green)
        let chrome = ThemeChromeColors(theme: .default, dark: false)
        XCTAssertEqual(PlainRowState.read(id: f.docs.id, model: f.model, spaceID: f.space, chrome: chrome).groupColor, .green)
        XCTAssertEqual(TabGroupMetrics.barX(depth: 1, isMini: false),
                       SidebarMetrics.rowInset + TabGroupMetrics.barInset - TabGroupMetrics.barWidth / 2, "under the group's header")
        XCTAssertEqual(TabGroupMetrics.barX(depth: 1, isMini: true),
                       max(1, CGFloat(MiniSidebarLayout.highlight(depth: 1).x) - TabGroupMetrics.barWidth - 1))
        // One level in is one number: the bar steps as the rows do (`SidebarMetrics.depthIndent`).
        XCTAssertEqual(SidebarMetrics.depthIndent, 14)
        XCTAssertEqual(SidebarMetrics.indent(depth: 2), 28)
        XCTAssertEqual(TabGroupMetrics.barX(depth: 2, isMini: false) - TabGroupMetrics.barX(depth: 1, isMini: false), SidebarMetrics.depthIndent)
        XCTAssertEqual(SidebarListHeights.sidebar.fixed(.item(SidebarOutlineRow(node: SidebarOutlineNode(id: f.split.id, kind: .split), depth: 1), section: .unpinned)),
                       Double(SidebarMetrics.rowPitch), "the row height does not change")
        // Closed, the group shows none of its rows, a selected split included.
        f.model.selectSplit(f.split.id)
        f.model.setTabGroupExpanded(f.row, false)
        XCTAssertNil(f.store.selectedItemID(in: f.window), "the blank page")
        try withSidebar(f) { host, _ in
            let rows = try list(in: host, space: f.space).controller.rows.map(\.id)
            XCTAssertFalse(rows.contains(.item(f.split.id)))
            XCTAssertFalse(rows.contains(.item(f.docs.id)))
        }
    }

    /// The sidebar's arrow keys treat a group's split as a folder's: ↑ and ↓ move row to row, and ←
    /// from a member goes to the group's row.
    func testArrowKeysStepThroughAGroupsSplit_arrowKeysThroughGroupSplit() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        try withSidebar(f) { host, _ in
            let stops = try list(in: host, space: f.space).controller.keyboardStops()
            let row = try XCTUnwrap(stops.rows.first { $0.id == f.split.id }, "the split's row is a stop")
            XCTAssertEqual(row.depth, 1)
            XCTAssertNil(row.isExpanded, "a split does not open")
            XCTAssertEqual(stops.step(.down, from: f.news.id), .move(f.split.id))
            XCTAssertEqual(stops.step(.up, from: f.split.id), .move(f.news.id))
            XCTAssertEqual(stops.step(.left, from: f.split.id), .move(f.row))
            XCTAssertFalse(stops.rows.contains { $0.id == f.a.id }, "a pane is not a stop")
            // Return on it shows the split.
            f.model.openSidebarRow(f.split.id)
            XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id)
        }
    }

    /// ⌘1 to ⌘9 count the rows on screen: a group's split is one row, and a closed group's has no number.
    func testNumberKeysCountAGroupsSplitOnce_numberKeysCountSplitOnce() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        // Maps, Docs, News, the split.
        f.model.selectItem(atPosition: 4)
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id)
        f.model.selectItem(atPosition: 9)
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id, "⌘9: the last row")
        f.model.selectItem(atPosition: 5)
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id, "there is no fifth row: a pane has no number")
        f.model.selectTab(f.maps.id)
        f.model.setTabGroupExpanded(f.row, false)
        f.model.selectItem(atPosition: 2)
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.maps.id, "a closed group's rows have no number")
        // Next Tab steps over it, one stop for the split while open.
        f.model.setTabGroupExpanded(f.row, true)
        f.store.selectTab(f.news.id)
        f.store.selectNextTab()
        XCTAssertEqual(f.store.selectedItemID, f.split.id)
    }

    /// ⌃Tab's switcher lists a group's split once, as one entry.
    func testTheSwitcherListsAGroupsSplitOnce_switcherCountsGroupSplitOnce() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        let work = f.store.addSpace(name: "Work")
        _ = try f.store.addTabGroup(f.group, to: work.id).get()
        let items = f.store.recentTabSwitcherItems(limit: 50)
        let panes = items.filter { $0.id == f.a.id || $0.id == f.b.id }
        XCTAssertEqual(panes.count, 1, "one entry for the split, though two spaces show its group")
        XCTAssertEqual(panes.first?.title, "A | B")
        XCTAssertEqual(items.filter { $0.id == f.docs.id }.count, 1)
        // Closed where it is shown: not on screen.
        for place in f.store.tabGroupPlaces(of: f.group) { f.store.setTabGroupExpanded(place.referenceID, false) }
        XCTAssertFalse(f.store.recentTabSwitcherItems(limit: 50, onScreenOnly: true).contains { $0.id == f.a.id || $0.id == f.b.id })
    }

    /// The command bar's chip counts the group's tabs, panes included.
    func testTheCommandBarChipCountsPanes_chipCountsPanes() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        let work = f.store.addSpace(name: "Work")
        let rows = TabGroupCommandBarRow.rows(in: f.store, spaceID: work.id, query: "", enabled: true)
        XCTAssertEqual(rows.map(\.tabCount), [4])
        XCTAssertEqual(rows.first?.chipCount, "4")
        f.store.renameTabGroup(f.group, to: "")
        XCTAssertEqual(TabGroupCommandBarRow.rows(in: f.store, spaceID: work.id, query: "", enabled: true).first?.name, "4 Tabs")
    }

    /// Each pane of a group's split is a tab with a page of its own, as a pane of any split is: the
    /// Task Manager's rows are tabs and processes, and it names neither groups nor splits.
    func testEachPaneOfAGroupsSplitHasItsPage_taskManagerListsPanes() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        f.model.selectSplit(f.split.id, focusTabID: f.b.id)
        XCTAssertEqual(f.store.selectedItemID(in: f.window), f.split.id)
        XCTAssertEqual(f.store.selectedTabID, f.b.id)
        let profile = try XCTUnwrap(f.store.space(withID: f.space)?.profileID)
        for pane in [f.a, f.b] {
            XCTAssertNotNil(f.model.engineHost.engine(forTabID: pane.id, profileID: profile), "\(pane.title) has its page")
            XCTAssertEqual(f.model.profileID(for: try XCTUnwrap(f.store.tab(withID: pane.id))), profile)
        }
        // Closing the group leaves the space blank and the panes' pages loaded.
        f.model.setTabGroupExpanded(f.row, false)
        XCTAssertNil(f.store.selectedItemID(in: f.window))
        for pane in [f.a, f.b] { XCTAssertNotNil(f.model.engineHost.engine(forTabID: pane.id, profileID: profile)) }
    }

    // MARK: - Split with Current Tab

    private func plan(_ id: UUID, _ f: Fixture) -> [UUID]? {
        f.model.splitWithSelectedTabPlan(id).map { [$0.tab, $0.anchor] }
    }

    /// Seen on screen 2026-12-04 (the owed list's item 2): Split with Current Tab was missing from
    /// the menu whenever either tab was a group's tab. It is offered by the rule every other way of
    /// making a split has (`SidebarStore.canSplit`), and the split is made in the group.
    func testSplitWithCurrentTabIsOfferedForAGroupsTab_splitWithCurrentTabInGroup() throws {
        // A group's tab on show, the menu of a tab outside: that tab joins the group as a pane.
        var f = try makeFixture()
        f.model.selectTab(f.docs.id)
        XCTAssertTrue(f.model.canSplitWithSelectedTab(f.maps.id))
        XCTAssertEqual(plan(f.maps.id, f), [f.maps.id, f.docs.id], "Maps joins Docs")
        f.model.splitWithSelectedTab(f.maps.id)
        var made = try XCTUnwrap(f.store.splitContaining(tabID: f.docs.id)?.split)
        XCTAssertEqual(made.tabs.map(\.id), [f.docs.id, f.maps.id])
        XCTAssertEqual(f.members, [made.id, f.news.id], "in the group, where Docs was")
        XCTAssertEqual(f.store.tabGroupID(holding: f.maps.id), f.group)
        XCTAssertEqual(f.today, [f.row, f.split.id])
        XCTAssertEqual(f.store.selectedItemID, made.id)
        XCTAssertEqual(f.model.visibleTabIDs(in: f.window), [f.docs.id, f.maps.id], "both pages on show")

        // The reverse: a tab outside on show, the menu of a group's tab. The split is made where the
        // menu's tab is, in its group: the tab on show joins it there. No tab leaves a group.
        f = try makeFixture()
        XCTAssertEqual(f.store.selectedItemID, f.maps.id)
        XCTAssertTrue(f.model.canSplitWithSelectedTab(f.news.id))
        XCTAssertEqual(plan(f.news.id, f), [f.maps.id, f.news.id], "Maps joins News")
        f.model.splitWithSelectedTab(f.news.id)
        made = try XCTUnwrap(f.store.splitContaining(tabID: f.news.id)?.split)
        XCTAssertEqual(made.tabs.map(\.id), [f.news.id, f.maps.id])
        XCTAssertEqual(f.members, [f.docs.id, made.id], "in the group, where News was")
        XCTAssertEqual(f.today, [f.row, f.split.id])
        XCTAssertEqual(f.store.selectedItemID, made.id)
        XCTAssertEqual(f.model.visibleTabIDs(in: f.window), [f.news.id, f.maps.id])

        // Both in the same group.
        f = try makeFixture()
        f.model.selectTab(f.docs.id)
        XCTAssertEqual(plan(f.news.id, f), [f.news.id, f.docs.id])
        f.model.splitWithSelectedTab(f.news.id)
        made = try XCTUnwrap(f.store.splitContaining(tabID: f.docs.id)?.split)
        XCTAssertEqual(made.tabs.map(\.id), [f.docs.id, f.news.id])
        XCTAssertEqual(f.members, [made.id])
        XCTAssertEqual(f.today, [f.maps.id, f.row, f.split.id])
        XCTAssertTrue(f.asked.questions.isEmpty, "the group keeps its tabs: nothing to ask")

        // The control, both outside any group: as it was.
        f = try makeFixture()
        let x = f.store.addTab(kind: .today, title: "X", url: url("x"))
        f.model.selectTab(f.maps.id)
        XCTAssertEqual(plan(x.id, f), [x.id, f.maps.id])
        f.model.splitWithSelectedTab(x.id)
        made = try XCTUnwrap(f.store.splitContaining(tabID: f.maps.id)?.split)
        XCTAssertEqual(made.tabs.map(\.id), [f.maps.id, x.id])
        XCTAssertEqual(f.today, [made.id, f.row, f.split.id])
        XCTAssertEqual(f.members, [f.docs.id, f.news.id])

        // A third pane: the group's split on show, the menu of a tab outside.
        f = try makeFixture()
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        f.model.selectSplit(f.split.id)
        XCTAssertTrue(f.model.canSplitWithSelectedTab(f.maps.id))
        f.model.splitWithSelectedTab(f.maps.id)
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id, f.maps.id])
        XCTAssertEqual(f.members, [f.docs.id, f.news.id, f.split.id])
    }

    /// The rule is the store's own for two tabs sharing a split: one profile, no tab of another
    /// group, no pane, no favorite, no private tab.
    func testSplitWithCurrentTabKeepsTheSplitRules_splitWithCurrentTabRefusals() throws {
        let f = try makeFixture()
        func refused(_ id: UUID, _ why: String, line: UInt = #line) {
            XCTAssertFalse(f.model.canSplitWithSelectedTab(id), why, line: line)
            let before = f.store.makeSnapshot().tabGroups
            let splits = f.store.makeSnapshot().splitsByID
            f.model.splitWithSelectedTab(id)
            XCTAssertEqual(f.store.makeSnapshot().tabGroups, before, why, line: line)
            XCTAssertEqual(f.store.makeSnapshot().splitsByID, splits, why, line: line)
        }
        f.model.selectTab(f.docs.id)
        refused(f.docs.id, "not with itself")
        refused(f.a.id, "a pane of another split")
        refused(UUID(), "a tab the sidebar does not list (a private tab)")
        // Another profile's tab: never a split across profiles (security, 2026-12-03).
        let work = f.store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(f.store.spaces(in: work.id).first).id
        let report = f.store.addTab(kind: .today, title: "Report", url: url("report"), in: workSpace)
        f.model.selectTab(f.docs.id)
        refused(report.id, "another profile's tab")
        XCTAssertEqual(f.store.spaceContaining(tabID: report.id), workSpace)
        // A favorite, as the menu's tab and as the tab on show.
        let favorite = f.store.addTab(kind: .favorite, title: "Fav", url: url("fav"))
        f.model.selectTab(f.docs.id)
        refused(favorite.id, "a favorite")
        f.model.selectTab(favorite.id)
        refused(f.docs.id, "a favorite on show")
        // A split outside on show: a split does not join a tab, and a group's tab does not leave its group.
        f.model.selectSplit(f.split.id)
        refused(f.docs.id, "a split outside the group on show")
        // A tab of another group: it leaves its group first (Remove from Group, Move to Group).
        let other = try XCTUnwrap(f.store.createTabGroup(name: "Work", in: f.space, containing: [f.maps.id]))
        f.model.selectTab(f.docs.id)
        refused(f.maps.id, "a tab of another group")
        f.model.selectTab(f.maps.id)
        refused(f.docs.id, "a tab of another group on show")
        XCTAssertEqual(f.store.tabGroup(withID: other.groupID)?.members.map(\.id), [f.maps.id])
        // A full split in the group.
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        for tab in [f.docs, f.news] { XCTAssertNotNil(f.store.splitTab(tab.id, with: f.a.id)) }
        XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.count, 4)
        let y = f.store.addTab(kind: .today, title: "Y", url: url("y"))
        f.model.selectSplit(f.split.id)
        refused(y.id, "the split on show is full")
    }

    /// The person's Split with Current Tab in an extension's group is the person's edit: the
    /// group's creator is told the tab that joined, whichever way round.
    func testSplitWithCurrentTabInAnExtensionsGroupIsThePersonsEdit() throws {
        let f = try makeFixture()
        var sent: [ExtensionTabGroupMirror.Command] = []
        let mirror = ExtensionTabGroupMirror(store: f.store, send: { sent.append($0) }, toast: { _ in })
        let agent = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
        let x = f.store.addTab(kind: .today, title: "X", url: url("x"))
        mirror.handle(.init(kind: .created, group: 7, extensionID: agent))
        mirror.handle(.init(kind: .tabJoined, group: 7, tab: x.id, extensionID: agent))
        let groupID = try XCTUnwrap(mirror.darniGroup(for: 7))
        sent = []
        // Maps on show, the menu of the extension's tab: Maps joins it in the group.
        f.model.selectTab(f.maps.id)
        f.model.splitWithSelectedTab(x.id)
        XCTAssertEqual(f.store.tabGroupID(holding: f.maps.id), groupID)
        XCTAssertEqual(f.store.splitContaining(tabID: x.id)?.split.tabs.map(\.id), [x.id, f.maps.id])
        XCTAssertEqual(sent, [.setTab(f.maps.id, group: 7)])
        // That split on show, the menu of a tab outside: it joins too.
        sent = []
        let y = f.store.addTab(kind: .today, title: "Y", url: url("y"))
        f.model.selectSplit(try XCTUnwrap(f.store.paneSplitID(of: x.id)))
        f.model.splitWithSelectedTab(y.id)
        XCTAssertEqual(f.store.tabGroupID(holding: y.id), groupID)
        XCTAssertEqual(sent, [.setTab(y.id, group: 7)])
        XCTAssertNotNil(f.store.tabGroup(withID: groupID)?.extensionOwnerID, "still the extension's group")
    }

    // MARK: - The question about a group's last tabs, a Darni prompt

    /// The group's only member is the split of A and B.
    private func leaveOnlyTheSplit(_ f: Fixture) {
        XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
        f.store.closeTab(f.docs.id)
        f.store.closeTab(f.news.id)
        XCTAssertEqual(f.members, [f.split.id])
    }

    /// Seen on screen 2026-12-04 (item 7): Close Split View on a group's only member asked in the
    /// system's alert. The question waits in the model now and is drawn in the window
    /// (`TabGroupDeletionPrompt`); nothing is modal, and nothing closes before the answer.
    func testCloseSplitViewOnTheOnlyMemberAsksInTheWindow_closeSplitAsksInWindow() throws {
        _ = NSApplication.shared
        let f = try makeFixture()
        leaveOnlyTheSplit(f)
        f.model.answerTabGroupDeletion = nil
        f.model.closeSplit(f.split.id)
        let question = try XCTUnwrap(f.model.shownTabGroupDeletionQuestion)
        XCTAssertEqual(question.title, "Close tabs and delete group?")
        XCTAssertEqual(question.reason, .closingLastTabs(2), "tabs, not rows")
        XCTAssertNil(NSApp.modalWindow, "no alert")
        XCTAssertNotNil(f.store.split(withID: f.split.id), "nothing closes before the answer")
        XCTAssertTrue(f.model.holdsQuestionForOtherApps, "a question is up")
        // Cancel.
        f.model.answerPendingTabGroupDeletion(delete: false)
        XCTAssertNil(f.model.pendingTabGroupDeletion)
        XCTAssertEqual(f.members, [f.split.id])
        XCTAssertNotNil(f.store.tabGroup(withID: f.group))
        // Delete Group.
        f.model.closeSplit(f.split.id)
        f.model.answerPendingTabGroupDeletion(delete: true)
        XCTAssertNil(f.store.split(withID: f.split.id))
        XCTAssertNil(f.store.tabGroup(withID: f.group))
        XCTAssertTrue(f.model.asksBeforeDeletingTabGroup, "no tick, so it asks next time")
    }

    /// Seen on screen 2026-12-04: a group's only member dragged out of the group moved nowhere
    /// and asked nothing, a split and a plain tab alike. The drop asks "Remove tabs and delete
    /// group?" and the row moves when the answer is Delete Group.
    func testDraggingAGroupsOnlyMemberOutAsks_dragOnlyMemberOutAsks() throws {
        for plain in [false, true] {
            let f = try makeFixture()
            let member: UUID
            if plain {
                f.store.closeTab(f.news.id)
                member = f.docs.id
            } else {
                leaveOnlyTheSplit(f)
                member = f.split.id
            }
            XCTAssertEqual(f.members, [member])
            f.model.answerTabGroupDeletion = nil
            let name = plain ? "a plain tab" : "a split"
            try withSidebar(f) { host, window in
                @MainActor func dragOut() throws {
                    settle(host)
                    f.model.sidebarDragBinding(in: f.window).wrappedValue = member
                    settle(host)
                    let result = try drop(sidebarDrag(of: member), at: point(.before, of: try frame(of: .item(f.maps.id), in: host, space: f.space)),
                                          host: host, window: window)
                    XCTAssertTrue(result.performed, "\(name): the drop is taken")
                }
                try dragOut()
                let question = try XCTUnwrap(f.model.shownTabGroupDeletionQuestion, "\(name): the drop asks")
                XCTAssertEqual(question.title, plain ? "Remove tab and delete group?" : "Remove tabs and delete group?")
                XCTAssertEqual(question.group.id, f.group)
                XCTAssertEqual(f.members, [member], "\(name): nothing moves before the answer")
                // Cancel: as it was.
                f.model.answerPendingTabGroupDeletion(delete: false)
                XCTAssertEqual(f.members, [member], name)
                XCTAssertNil(f.model.pendingTabGroupDeletion)
                // Again, and Delete Group: the row is out, before Maps, and the group is gone.
                try dragOut()
                XCTAssertNotNil(f.model.shownTabGroupDeletionQuestion, name)
                f.model.answerPendingTabGroupDeletion(delete: true)
                XCTAssertNil(f.store.tabGroup(withID: f.group), name)
                XCTAssertNil(f.store.tabGroupID(holding: member), name)
                XCTAssertEqual(Array(f.today.prefix(2)), [member, f.maps.id], name)
                if !plain { XCTAssertEqual(f.store.split(withID: f.split.id)?.tabs.map(\.id), [f.a.id, f.b.id], "whole") }
            }
        }
    }

    /// One question at a time, and a question about a group that has gone is not shown.
    func testANewQuestionTakesThePlaceOfOneNotAnswered_oneQuestionAtATime() throws {
        let f = try makeFixture()
        f.model.answerTabGroupDeletion = nil
        let other = try XCTUnwrap(f.store.createTabGroup(name: "Work", in: f.space, containing: [f.maps.id]))
        f.model.requestTabGroupDeletion(f.group)
        XCTAssertEqual(f.model.shownTabGroupDeletionQuestion?.group.id, f.group)
        XCTAssertEqual(f.model.shownTabGroupDeletionQuestion?.title, "Delete tab group?")
        f.model.requestTabGroupDeletion(other.groupID)
        XCTAssertEqual(f.model.shownTabGroupDeletionQuestion?.group.id, other.groupID)
        f.model.answerPendingTabGroupDeletion(delete: true)
        XCTAssertNil(f.store.tabGroup(withID: other.groupID))
        XCTAssertNotNil(f.store.tabGroup(withID: f.group), "the first question counted as cancelled")
        XCTAssertNil(f.model.pendingTabGroupDeletion)
        // The group goes while its question waits (an extension ended it, another Mac deleted it).
        f.model.requestTabGroupDeletion(f.group)
        XCTAssertNotNil(f.model.shownTabGroupDeletionQuestion)
        f.store.ungroupTabGroup(f.group)
        XCTAssertNil(f.model.shownTabGroupDeletionQuestion, "its question goes with it")
        f.model.answerPendingTabGroupDeletion(delete: true)
        XCTAssertNotNil(f.store.tab(withID: f.docs.id), "an answer that came late closes nothing")
    }

    /// Every label and text value under `root`, as an assistive client reads them.
    private func said(under root: Any) -> [String] {
        func walk(_ root: Any, _ depth: Int) -> [String] {
            let node = root as AnyObject
            guard depth < 20 else { return [] }
            let value = (node as? NSObject)?.value(forKey: "accessibilityValue") as? String
            var found = [node.accessibilityLabel?() as String?, value].compactMap { $0 }
            for child in (node.accessibilityChildren?() as [Any]?) ?? [] { found += walk(child, depth + 1) }
            return found
        }
        return walk(root, 0)
    }

    private func find<V: NSView>(_ type: V.Type, in view: NSView?) -> V? {
        guard let view else { return nil }
        if let match = view as? V { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }

    /// The card: Chrome's words, the "Don't ask again" tick, Cancel as the default (Return never
    /// deletes), Esc cancels, and Delete Group by its own button. Hosted in a window off every
    /// screen; a key is handed to the window's first responder, as AppKit hands it.
    func testTheQuestionIsADarniCardAndReturnNeverDeletes_questionCard() throws {
        _ = NSApplication.shared
        let f = try makeFixture()
        f.model.answerTabGroupDeletion = nil
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Color.clear.modifier(TabGroupDeletionPrompt(model: f.model, window: nil, isOwner: true)))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        window.contentView?.addSubview(host)
        f.model.keyWindowProvider = { [weak window] in window }
        var now: TimeInterval = 1000
        let realClock = DarniConfirmKeyView.clock
        DarniConfirmKeyView.clock = { now }
        defer {
            window.close()
            DarniConfirmKeyView.clock = realClock
        }
        func key(_ keyCode: UInt16) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                             characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
        }
        func ask(_ groupID: TabGroup.ID) throws -> DarniConfirmKeyView {
            f.model.requestTabGroupDeletion(groupID)
            XCTAssertNotNil(f.model.shownTabGroupDeletionQuestion)
            XCTAssertTrue(TestWait.until("the question is in the window", timeout: 5) {
                self.find(DarniConfirmKeyView.self, in: window.contentView)?.holdsKeyboard == true
            })
            now += 1
            return try XCTUnwrap(find(DarniConfirmKeyView.self, in: window.contentView))
        }
        func waitUntilGone() {
            XCTAssertTrue(TestWait.until("the question left the window", timeout: 5) {
                self.find(DarniConfirmKeyView.self, in: window.contentView) == nil
            })
        }
        func element(_ label: String, _ role: NSAccessibility.Role) -> AnyObject? {
            AccessibilityTree.elements(labelled: label, in: host, maxDepth: 20).first { ($0.accessibilityRole?() as NSAccessibility.Role?) == role }
        }

        // Return and Enter are Cancel: the default button of the alert this stands for.
        var keys = try ask(f.group)
        XCTAssertNil(NSApp.modalWindow, "no alert")
        XCTAssertTrue(window.sheets.isEmpty, "and no sheet")
        keys.keyDown(with: key(36))
        XCTAssertNil(f.model.pendingTabGroupDeletion, "Return answered")
        XCTAssertNotNil(f.store.tabGroup(withID: f.group), "and deleted nothing")
        waitUntilGone()
        keys = try ask(f.group)
        keys.keyDown(with: key(76))
        XCTAssertNotNil(f.store.tabGroup(withID: f.group), "Enter on the keypad neither")
        waitUntilGone()
        // Esc.
        keys = try ask(f.group)
        keys.keyDown(with: key(53))
        XCTAssertNil(f.model.pendingTabGroupDeletion)
        XCTAssertNotNil(f.store.tabGroup(withID: f.group))
        waitUntilGone()

        // What it says, and its buttons.
        _ = try ask(f.group)
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        XCTAssertTrue(TestWait.until("the buttons are in the accessibility tree", timeout: 5) { element("Delete Group", .button) != nil })
        XCTAssertNotNil(element("Cancel", .button))
        let said = said(under: try XCTUnwrap(window.contentView))
        let question = try XCTUnwrap(f.model.shownTabGroupDeletionQuestion)
        XCTAssertTrue(said.contains(question.title), "the title is read: \(said)")
        XCTAssertTrue(said.contains(question.message(syncOn: f.model.isSyncEnabled)), "the message is read: \(said)")
        XCTAssertTrue(said.contains("Don't ask again"), "the tick is read: \(said)")
        // Delete Group, by its own button, with the tick off: asked again next time.
        XCTAssertEqual(element("Delete Group", .button)?.accessibilityPerformPress?(), true)
        XCTAssertNil(f.store.tabGroup(withID: f.group))
        XCTAssertTrue(f.model.asksBeforeDeletingTabGroup)
        waitUntilGone()

        // The tick, then Delete Group: not asked again.
        let other = try XCTUnwrap(f.store.createTabGroup(name: "Work", in: f.space, containing: [f.maps.id]))
        _ = try ask(other.groupID)
        XCTAssertTrue(TestWait.until("the tick is in the accessibility tree", timeout: 5) { element("Don't ask again", .checkBox) != nil })
        XCTAssertEqual(element("Don't ask again", .checkBox)?.accessibilityPerformPress?(), true)
        XCTAssertTrue(TestWait.until("the tick is on", timeout: 5) {
            ((element("Don't ask again", .checkBox) as? NSObject)?.value(forKey: "accessibilityValue") as? NSNumber)?.boolValue == true
        })
        XCTAssertEqual(element("Delete Group", .button)?.accessibilityPerformPress?(), true)
        XCTAssertNil(f.store.tabGroup(withID: other.groupID))
        XCTAssertFalse(f.model.asksBeforeDeletingTabGroup, "Don't ask again is remembered")
        waitUntilGone()
        let third = try XCTUnwrap(f.store.createTabGroup(name: "Third", in: f.space))
        f.model.requestTabGroupDeletion(third.groupID)
        XCTAssertNil(f.model.pendingTabGroupDeletion, "nothing is asked")
        XCTAssertNil(f.store.tabGroup(withID: third.groupID))
    }

    /// One model serves every window: a window that is not the key one shows no card.
    func testAWindowThatIsNotKeyShowsNoQuestion() throws {
        let f = try makeFixture()
        f.model.answerTabGroupDeletion = nil
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Color.clear.modifier(TabGroupDeletionPrompt(model: f.model, window: nil, isOwner: false)))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        window.contentView?.addSubview(host)
        f.model.requestTabGroupDeletion(f.group)
        Build1164TestSupport.settle(host)
        XCTAssertNotNil(f.model.shownTabGroupDeletionQuestion)
        XCTAssertNil(find(DarniConfirmKeyView.self, in: window.contentView))
    }

    // MARK: - The bar

    /// Seen on screen 2026-12-04 (the owed list's item 9): a group's split had its bar 8 pt to the
    /// right of the bars of the group's tabs (x 21.5 to 24.5 against 13.5 to 16.5), in the full and
    /// the mini sidebar, light and dark, so the bars did not join. A tab's bar is a layer of its cell
    /// (`SidebarPlainRowCell`); a split's is drawn in SwiftUI inside the cell's 8 pt inset, which its
    /// x left out. Here both are measured in a real table's cells: the tab's from its layer, the
    /// split's from the cell's drawn pixels.
    func testAGroupsSplitHasItsBarWhereTheGroupsTabsHaveTheirs_barsJoin() throws {
        for (isMini, dark) in [(false, false), (false, true), (true, false), (true, true)] {
            let name = "\(isMini ? "mini" : "full") sidebar, \(dark ? "dark" : "light")"
            let f = try makeFixture()
            XCTAssertTrue(f.model.addTab(f.split.id, toGroup: f.group))
            let chrome = ThemeChromeColors(theme: .default, dark: dark)
            let context = SidebarListCellContext(chrome: chrome, window: f.window, pager: nil, colorScheme: dark ? .dark : .light, tint: .blue)
            context.isMini = isMini
            let controller = SidebarListController(model: f.model, spaceID: f.space, context: context)
            controller.reduceMotion = true
            let scroll = controller.makeScrollView()
            scroll.frame = NSRect(x: 0, y: 0, width: isMini ? CGFloat(MiniSidebarLayout.width) : 228, height: 600)
            let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 700),
                                         styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView?.addSubview(scroll)
            defer {
                controller.invalidate()
                window.close()
            }
            scroll.layoutSubtreeIfNeeded()
            TestWait.forMainQueue(turns: 3)
            let table = try XCTUnwrap(controller.tableView)
            func cell(_ id: UUID) throws -> NSView {
                let index = try XCTUnwrap(controller.rows.firstIndex { $0.id == .item(id) }, name)
                return try XCTUnwrap(table.view(atColumn: 0, row: index, makeIfNecessary: true), name)
            }
            let expected = TabGroupMetrics.barX(depth: 1, isMini: isMini)

            // The tab's bar, in its cell.
            let tabCell = try XCTUnwrap(try cell(f.docs.id) as? SidebarPlainRowCell, name)
            tabCell.layoutSubtreeIfNeeded()
            let tabBar = try XCTUnwrap(tabCell.layer?.sublayers?.first {
                !$0.isHidden && $0.backgroundColor != nil && abs($0.frame.width - TabGroupMetrics.barWidth) < 0.01
                    && abs($0.frame.height - tabCell.bounds.height) < 0.01
            }, "\(name): the tab's bar").frame
            XCTAssertEqual(tabBar.minX, expected, accuracy: 0.01, name)

            // The split's bar, in its cell: the columns of the cell's picture in the group's colour.
            let splitCell = try cell(f.split.id)
            XCTAssertFalse(splitCell is SidebarPlainRowCell, "a split's row is drawn in SwiftUI")
            XCTAssertEqual(splitCell.frame.minX, tabCell.frame.minX, accuracy: 0.01, "\(name): the cells start at the same x")
            Build1164TestSupport.settle(splitCell)
            let bounds = splitCell.bounds
            let rep = try XCTUnwrap(splitCell.bitmapImageRepForCachingDisplay(in: bounds), name)
            splitCell.cacheDisplay(in: bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / bounds.width
            // The group is green and nothing else in a row is: an opaque pixel with green well above red
            // and blue is the bar's. (Not the exact ink: the picture is in the display's colour space.)
            func isBar(_ x: Int, _ y: Int) -> Bool {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.9 else { return false }
                return pixel.greenComponent - pixel.redComponent > 0.12 && pixel.greenComponent - pixel.blueComponent > 0.12
            }
            // The left of the row: the bar, and in the full sidebar nothing else before the row's icon.
            let columns = 0 ..< min(rep.pixelsWide, Int(30 * scale))
            let middle = rep.pixelsHigh / 2
            let drawn = columns.filter { isBar($0, middle) }
            let first = try XCTUnwrap(drawn.first, "\(name): the split's row has no bar in the group's colour")
            let last = try XCTUnwrap(drawn.last)
            XCTAssertEqual(CGFloat(first) / scale, tabBar.minX, accuracy: 1, "\(name): the split's bar starts where the tab's does")
            XCTAssertEqual(CGFloat(last + 1) / scale, tabBar.maxX, accuracy: 1, "\(name): and ends where it does")
            XCTAssertEqual(drawn.count, last - first + 1, "\(name): one bar")
            // The whole pitch tall, so the bars of the rows join.
            for y in [Int(3 * scale), rep.pixelsHigh - Int(3 * scale)] {
                XCTAssertTrue(columns.contains { isBar($0, y) }, "\(name): the bar reaches line \(y) of \(rep.pixelsHigh)")
            }
            // The rule behind it: the cell's inset, then the row's indent, then the bar.
            XCTAssertEqual(SidebarMetrics.rowInset + SidebarMetrics.rowIndent(depth: 1, isMini: isMini)
                               + TabGroupMetrics.barX(inEntryRowAtDepth: 1, isMini: isMini), expected, accuracy: 0.01, name)
        }
    }

    /// The person's drop on a tab of an extension's group is the person's edit: the group's creator
    /// is told the dropped tab joined. An extension cannot make a split.
    func testADropThatMakesASplitInAnExtensionsGroupIsThePersonsEdit() throws {
        let f = try makeFixture()
        var sent: [ExtensionTabGroupMirror.Command] = []
        let mirror = ExtensionTabGroupMirror(store: f.store, send: { sent.append($0) }, toast: { _ in })
        let agent = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
        let x = f.store.addTab(kind: .today, title: "X", url: url("x"))
        mirror.handle(.init(kind: .created, group: 7, extensionID: agent))
        mirror.handle(.init(kind: .tabJoined, group: 7, tab: x.id, extensionID: agent))
        let groupID = try XCTUnwrap(mirror.darniGroup(for: 7))
        sent = []
        f.model.combineIntoSplit(f.maps.id, onto: x.id)
        XCTAssertEqual(f.store.tabGroupID(holding: f.maps.id), groupID)
        XCTAssertNotNil(f.store.paneSplitID(of: f.maps.id))
        XCTAssertEqual(sent, [.setTab(f.maps.id, group: 7)], "the engine is told, as for the person's drag of a tab into the group")
        XCTAssertNotNil(f.store.tabGroup(withID: groupID)?.extensionOwnerID, "still the extension's group")
    }

    /// Security E-2 in the shell: one model serves every window, and an extension's collapse of its
    /// group leaves the page of each window on screen, the key window's and the one behind it.
    func testAnExtensionsCollapseLeavesEveryWindowsPage_collapseKeepsPagesInAllWindows() throws {
        let f = try makeFixture()
        let mirror = ExtensionTabGroupMirror(store: f.store, send: { _ in }, toast: { _ in })
        let agent = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
        let tabs = ["z", "y", "x"].map { f.store.addTab(kind: .today, title: $0, url: url($0)) }
        let (z, y, x) = (tabs[0], tabs[1], tabs[2])
        mirror.handle(.init(kind: .created, group: 7, extensionID: agent))
        for tab in [x, y, z] { mirror.handle(.init(kind: .tabJoined, group: 7, tab: tab.id, extensionID: agent)) }
        let groupID = try XCTUnwrap(mirror.darniGroup(for: 7))
        let split = try XCTUnwrap(f.store.createSplit(tabIDs: [x.id, y.id], orientation: .horizontal))
        XCTAssertEqual(f.store.tabGroup(withID: groupID)?.members.map(\.id), [split.id, z.id])
        let row = try XCTUnwrap(f.store.tabGroupReference(ofGroup: groupID)).id
        let behind = SidebarWindowID()
        f.store.registerWindow(behind, spaceID: f.space)
        func collapse() { mirror.handle(.init(kind: .updated, group: 7, collapsed: true, extensionID: agent)) }

        // The window behind shows the group's split, the key window a tab outside the group.
        f.model.windowBecameKey(behind)
        f.model.selectSplit(split.id)
        f.model.windowBecameKey(f.window)
        f.model.selectTab(f.maps.id)
        collapse()
        XCTAssertTrue(f.store.isTabGroupExpanded(row))
        XCTAssertEqual(f.model.visibleTabIDs(in: behind), [x.id, y.id], "both panes stay on screen behind")
        XCTAssertEqual(f.model.visibleTabIDs(in: f.window), [f.maps.id])

        // The window behind shows the group's plain tab.
        f.model.windowBecameKey(behind)
        f.model.selectTab(z.id)
        f.model.windowBecameKey(f.window)
        collapse()
        XCTAssertTrue(f.store.isTabGroupExpanded(row))
        XCTAssertEqual(f.model.visibleTabIDs(in: behind), [z.id])
        XCTAssertTrue(f.model.isTabInAWindow(z.id))

        // Both windows show a row of the group.
        f.model.selectSplit(split.id)
        collapse()
        XCTAssertTrue(f.store.isTabGroupExpanded(row))
        XCTAssertEqual(f.model.visibleTabIDs(in: f.window), [x.id, y.id])
        XCTAssertEqual(f.model.visibleTabIDs(in: behind), [z.id])

        // Neither does: the group closes, and no window's page changed for it.
        f.model.selectTab(f.maps.id)
        f.model.windowBecameKey(behind)
        f.model.selectTab(f.docs.id)
        f.model.windowBecameKey(f.window)
        collapse()
        XCTAssertFalse(f.store.isTabGroupExpanded(row))
        XCTAssertEqual(f.model.visibleTabIDs(in: f.window), [f.maps.id])
        XCTAssertEqual(f.model.visibleTabIDs(in: behind), [f.docs.id])
    }
}
