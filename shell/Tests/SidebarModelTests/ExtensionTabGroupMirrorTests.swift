import XCTest
@testable import SidebarModel

/// tab/116 (security PRE-extension-tab-groups.md): the mapping from an extension's group events to
/// Darni's tab groups, row by row, and the person's edits back to the engine.
final class ExtensionTabGroupMirrorTests: XCTestCase {
    private let agent = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
    private var store: SidebarStore!
    private var mirror: ExtensionTabGroupMirror!
    private var sent: [ExtensionTabGroupMirror.Command] = []
    private var toasts: [String] = []
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a"), Space(name: "Work", sortRank: "b")])
        sent = []
        toasts = []
        mirror = ExtensionTabGroupMirror(store: store, send: { [unowned self] in sent.append($0) },
                                         toast: { [unowned self] in toasts.append($0) }, now: { [unowned self] in clock })
    }

    private func todayTab(_ title: String) -> Tab {
        store.addTab(kind: .today, title: title, url: URL(string: "https://example.com/\(title)")!, in: store.activeSpaceID)
    }
    private func event(_ kind: ExtensionTabGroupMirror.Event.Kind, _ group: Int32 = 1, tab: Tab.ID? = nil, title: String = "",
                       color: UInt32 = 0, collapsed: Bool = false, extensionID: String? = nil) {
        mirror.handle(.init(kind: kind, group: group, tab: tab, title: title, color: color, collapsed: collapsed,
                            extensionID: extensionID ?? agent))
    }
    private func darni(_ group: Int32 = 1) throws -> TabGroup {
        try XCTUnwrap(mirror.darniGroup(for: group).flatMap { store.tabGroup(withID: $0) })
    }

    func testCreatedThenJoinedMakesAMarkedGroupInTheTabsSpaceWithNoSelectionChange() throws {
        let a = todayTab("a"), b = todayTab("b")
        store.selectedItemID = a.id
        let selected = store.selectedItemID
        event(.created, title: "Claude\u{202E}x", color: 8)
        XCTAssertNil(mirror.darniGroup(for: 1), "nothing shown before a tab joins")
        event(.tabJoined, tab: b.id)
        event(.tabJoined, tab: a.id)
        let group = try darni()
        XCTAssertEqual(group.extensionOwnerID, agent)
        XCTAssertEqual(group.name, "Claudex", "the title is cleaned")
        XCTAssertEqual(group.color, .orange)
        XCTAssertEqual(Set(group.tabs.map(\.id)), [a.id, b.id])
        XCTAssertEqual(store.spaces(showingTabGroup: group.id).map(\.id), [store.activeSpaceID], "one space only")
        XCTAssertEqual(store.selectedItemID, selected, "no focus: the selection stays")
        XCTAssertEqual(sent, [], "no echo")
    }

    func testUpdatedRenamesRecoloursAndClosesUntilThePersonRenames() throws {
        let a = todayTab("a"), b = todayTab("b")
        store.selectedItemID = b.id
        event(.created)
        event(.tabJoined, tab: a.id)
        event(.updated, title: "Agent", color: 2, collapsed: true)
        var group = try darni()
        XCTAssertEqual(group.name, "Agent")
        XCTAssertEqual(group.color, .red)
        let row = try XCTUnwrap(store.tabGroupReference(ofGroup: group.id))
        XCTAssertFalse(store.isTabGroupExpanded(row.id))
        XCTAssertEqual(sent, [])
        // The person renames: that name stays; the extension's later title is not shown.
        store.renameTabGroup(group.id, to: "Mine")
        XCTAssertEqual(sent, [.setProperties(group: 1, title: "Mine", color: -1, collapsed: -1)])
        event(.updated, title: "Agent 2", color: 2, collapsed: true)
        group = try darni()
        XCTAssertEqual(group.name, "Mine")
    }

    func testClosingIsNotAppliedWhileTheGroupHoldsTheSelectedTab() throws {
        let a = todayTab("a")
        store.selectedItemID = a.id
        event(.created)
        event(.tabJoined, tab: a.id)
        event(.updated, collapsed: true)
        let row = try XCTUnwrap(store.tabGroupReference(ofGroup: try darni().id))
        XCTAssertTrue(store.isTabGroupExpanded(row.id), "an extension cannot blank the person's page")
        XCTAssertEqual(store.selectedItemID, a.id)
    }

    func testTabLeftAndRemovedUngroupWithoutQuestionAndKeepTheTabs() throws {
        let a = todayTab("a"), b = todayTab("b")
        event(.created)
        event(.tabJoined, tab: a.id)
        event(.tabJoined, tab: b.id)
        event(.tabLeft, tab: b.id)
        XCTAssertNil(store.tabGroupID(holding: b.id))
        XCTAssertNotNil(store.tab(withID: b.id), "the tab stays")
        let groupID = try darni().id
        event(.tabLeft, tab: a.id)
        event(.removed)
        XCTAssertNil(store.tabGroup(withID: groupID))
        XCTAssertNotNil(store.tab(withID: a.id), "no tab closes")
        XCTAssertNil(mirror.darniGroup(for: 1))
        XCTAssertEqual(sent, [], "no echo")
    }

    func testRemovedWithTabsStillInItUngroupsThem() throws {
        let a = todayTab("a")
        event(.created)
        event(.tabJoined, tab: a.id)
        event(.removed)
        XCTAssertNil(store.tabGroupID(holding: a.id))
        XCTAssertNotNil(store.tab(withID: a.id))
    }

    func testThePersonsEditsGoBack() throws {
        let a = todayTab("a"), b = todayTab("b"), c = todayTab("c")
        event(.created)
        event(.tabJoined, tab: a.id)
        event(.tabJoined, tab: b.id)
        let group = try darni()
        store.setTabGroupColor(.blue, for: group.id)
        let row = try XCTUnwrap(store.tabGroupReference(ofGroup: group.id))
        store.setTabGroupExpanded(row.id, false)
        store.personsGroupEdit {
            store.removeTabFromGroup(b.id)
            _ = store.moveItem(c.id, to: .tabGroup(group.id), index: 1)
        }
        XCTAssertEqual(sent, [
            .setProperties(group: 1, title: nil, color: 1, collapsed: -1),
            .setProperties(group: 1, title: nil, color: -1, collapsed: 1),
            .setTab(b.id, group: -1),
            .setTab(c.id, group: 1),
        ])
    }

    /// security MERGE-tab-116-engine.md: ReArcTabSetGroup only on the person's own drag or menu choice.
    func testATabMovedByAnythingButThePersonIsNotToldToTheEngine() throws {
        let a = todayTab("a"), b = todayTab("b")
        event(.created)
        event(.tabJoined, tab: a.id)
        let group = try darni()
        _ = store.moveItem(b.id, to: .tabGroup(group.id), index: 1)
        store.removeTabFromGroup(a.id)
        XCTAssertEqual(sent, [])
        XCTAssertEqual(Set(try darni().tabs.map(\.id)), [b.id], "shown, not told")
    }

    func testAnEventWhoseExtensionIDIsNotOneIsDropped() throws {
        let a = todayTab("a")
        event(.created, extensionID: "../../evil")
        event(.tabJoined, tab: a.id, extensionID: "../../evil")
        event(.created, 2, extensionID: String(repeating: "z", count: 32))
        event(.tabJoined, 2, tab: a.id, extensionID: String(repeating: "z", count: 32))
        XCTAssertNil(mirror.darniGroup(for: 1))
        XCTAssertNil(mirror.darniGroup(for: 2))
        XCTAssertNil(store.tabGroupID(holding: a.id))
    }

    func testHandoverAndUngroupEndTheExtensionsReach() throws {
        let a = todayTab("a")
        event(.created)
        event(.tabJoined, tab: a.id)
        let group = try darni()
        let work = try XCTUnwrap(store.spaces.first { $0.name == "Work" })
        _ = store.addTabGroup(group.id, to: work.id)
        XCTAssertEqual(sent, [.remove(group: 1)])
        XCTAssertNil(mirror.darniGroup(for: 1))
        // The extension's later events no longer reach the person's group.
        event(.updated, title: "Agent")
        XCTAssertNotEqual(store.tabGroup(withID: group.id)?.name, "Agent")
        XCTAssertNil(store.tabGroup(withID: group.id)?.extensionOwnerID)

        sent = []
        let b = todayTab("b")
        event(.created, 2)
        event(.tabJoined, 2, tab: b.id)
        store.ungroupTabGroup(try darni(2).id)
        XCTAssertEqual(sent, [.remove(group: 2)])
    }

    func testPinnedTabsAndThePersonsGroupsAreNotTaken() throws {
        let pinned = store.addTab(kind: .pinned, title: "p", url: URL(string: "https://example.com/p")!, in: store.activeSpaceID)
        let mine = todayTab("mine")
        let personal = try XCTUnwrap(store.createTabGroup(name: "Mine", containing: [mine.id]))
        event(.created)
        event(.tabJoined, tab: pinned.id)
        event(.tabJoined, tab: mine.id)
        XCTAssertNil(mirror.darniGroup(for: 1))
        XCTAssertEqual(store.tabGroupID(holding: mine.id), personal.groupID)
        // A tab the sidebar does not list (a private window, Little Darni): shown nowhere.
        event(.tabJoined, tab: UUID())
        XCTAssertNil(mirror.darniGroup(for: 1))
    }

    func testCreateAndUpdateAreCappedPerExtensionWithOneToastPerBurst() throws {
        let a = todayTab("a")
        event(.created)
        event(.tabJoined, tab: a.id)
        for n in 0..<(ExtensionEventRate.limit + 5) {
            event(.updated, title: "t\(n)")
        }
        XCTAssertEqual(toasts.count, 1)
        // created and the join count too: 28 updates fit in the 30.
        XCTAssertEqual(try darni().name, "t\(ExtensionEventRate.limit - 3)", "events past the budget are dropped")
        // Another extension has its own budget.
        let b = todayTab("b")
        let other = String(repeating: "b", count: 32)
        event(.created, 2, extensionID: other)
        event(.tabJoined, 2, tab: b.id, extensionID: other)
        XCTAssertNotNil(mirror.darniGroup(for: 2))
        clock += ExtensionEventRate.window + 1
        event(.updated, title: "later")
        XCTAssertEqual(try darni().name, "later")
    }

    /// security MERGE-tab-116-shell-glue.md (condition): if a tab opened from a group's tab ever joins
    /// that group, it must not apply to an extension's group. Today nothing puts it there, and nothing
    /// outside the person's own act tells the engine.
    func testATabOpenedFromAnExtensionGroupsTabNeitherJoinsNorIsTold() throws {
        let a = todayTab("a")
        event(.created)
        event(.tabJoined, tab: a.id)
        let group = try darni()
        // A link the page opens: a Today tab of the space.
        let opened = store.addTab(kind: .today, title: "opened", url: URL(string: "https://example.com/opened")!, in: store.activeSpaceID)
        XCTAssertNil(store.tabGroupID(holding: opened.id))
        // Even placed into the group by something that is not the person: shown, never told.
        let child = try XCTUnwrap(store.addTab(toGroup: group.id, title: "child", url: URL(string: "https://example.com/child")!))
        XCTAssertEqual(store.tabGroupID(holding: child.id), group.id)
        XCTAssertEqual(sent, [], "no ReArcTabSetGroup without the person's act")
    }

    /// security MERGE-tab-116-shell-glue.md must-fix: an extension's group is never written as a group.
    func testTheSavedFileHasNoExtensionGroupAndNoMarkButKeepsItsTabsAsTodayTabs() throws {
        let a = todayTab("a"), b = todayTab("b")
        event(.created, title: "Agent")
        event(.tabJoined, tab: a.id)
        event(.tabJoined, tab: b.id)
        let group = try darni()
        // A handed-over group, for contrast, is saved as any group.
        let mine = todayTab("mine")
        let kept = try XCTUnwrap(store.createTabGroup(name: "Mine", containing: [mine.id]))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tab116-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sidebar.json")
        let persistence = SidebarFilePersistence(fileURL: file)
        persistence.start(autoSave: store)
        persistence.flush()
        persistence.stop()
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("extensionOwnerID"), "no mark on disk")
        XCTAssertFalse(text.contains(group.id.uuidString), "no extension group on disk")
        XCTAssertTrue(text.contains(kept.groupID.uuidString), "the person's group is saved")

        let saved = try JSONDecoder().decode(SidebarSnapshot.self, from: Data(contentsOf: file))
        XCTAssertEqual(saved.tabGroups.groups.map(\.id), [kept.groupID])
        for tab in [a, b] {
            XCTAssertEqual(saved.tabsByID[tab.id]?.kind, .today, "its tabs are Today tabs")
        }
        let unpinned = try XCTUnwrap(saved.spaceContainers[store.activeSpaceID]?.unpinned.childIDs)
        XCTAssertTrue(unpinned.contains(a.id) && unpinned.contains(b.id), "at the group's place in the space")

        // Read back, as this build or an older one does: no extension group, the tabs are plain tabs.
        let reread = SidebarStore(spaces: saved.spaces)
        reread.applySnapshot(saved)
        XCTAssertNil(reread.tabGroup(withID: group.id))
        XCTAssertNil(reread.tabGroupID(holding: a.id))
        XCTAssertNotNil(reread.tab(withID: b.id))
        XCTAssertNil(SidebarSyncProjection.extract(saved)[SyncRecordKind.tabGroup.recordName(for: group.id)])

        // In memory, for the session, the group is still there.
        XCTAssertEqual(store.tabGroup(withID: group.id)?.extensionOwnerID, agent)
    }

    func testAMarkedGroupMakesNoSyncRecord() throws {
        let a = todayTab("a")
        event(.created)
        event(.tabJoined, tab: a.id)
        let group = try darni()
        let records = SidebarSyncProjection.extract(store.makeSnapshot())
        XCTAssertNil(records[SyncRecordKind.tabGroup.recordName(for: group.id)])
        XCTAssertNil(records[SyncRecordKind.item.recordName(for: a.id)])
    }

    // MARK: - Splits in tab groups (docs/FEATURE-SPECS/SPLITS-IN-TAB-GROUPS.md §4; security E-1 to E-5)

    /// An extension's group holding a, b and c, as the engine made it.
    private func agentGroup() throws -> (a: Tab, b: Tab, c: Tab, group: TabGroup.ID) {
        let c = todayTab("c"), b = todayTab("b"), a = todayTab("a")
        event(.created)
        for tab in [a, b, c] { event(.tabJoined, tab: tab.id) }
        sent = []
        return (a, b, c, try darni().id)
    }

    /// Security E-4: a split entering or leaving one of the person's groups reaches none of the mirror's code.
    func testASplitEnteringOrLeavingThePersonsGroupSendsNoCommand_personsGroupSplitSendsNothing() throws {
        let f = try agentGroup()
        let x = todayTab("x"), y = todayTab("y"), z = todayTab("z")
        let mine = try XCTUnwrap(store.createTabGroup(name: "Mine", containing: [z.id]))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [x.id, y.id], orientation: .horizontal))
        try store.personsGroupEdit {
            XCTAssertTrue(store.moveItem(split.id, to: .tabGroup(mine.groupID), index: 0))
            store.changeSplitOrientation(splitID: split.id, orientation: .vertical)
            store.closeTab(y.id)
            XCTAssertNotEqual(store.combineIntoSplit(x.id, onto: z.id), .refused)
            XCTAssertTrue(store.moveItem(try XCTUnwrap(store.paneSplitID(of: x.id)), to: .section(spaceID: store.activeSpaceID, section: .unpinned), index: 0))
        }
        XCTAssertEqual(sent, [], "nothing about the person's group or its split is told to the engine")
        XCTAssertNotNil(store.tabGroup(withID: f.group))
    }

    func testThePersonDraggingASplitIntoAnExtensionsGroupSendsSetTabPerPane_personDragsSplitIn() throws {
        let f = try agentGroup()
        let x = todayTab("x"), y = todayTab("y")
        let split = try XCTUnwrap(store.createSplit(tabIDs: [x.id, y.id], orientation: .horizontal))
        XCTAssertEqual(sent, [])
        store.personsGroupEdit { XCTAssertTrue(store.moveItem(split.id, to: .tabGroup(f.group), index: 0)) }
        XCTAssertEqual(sent.count, 2, "once per pane: their groupId for the extension")
        XCTAssertTrue(sent.contains(.setTab(x.id, group: 1)) && sent.contains(.setTab(y.id, group: 1)))
        XCTAssertEqual(store.tabGroup(withID: f.group)?.extensionOwnerID, agent, "still the extension's group")
        XCTAssertEqual(store.tabGroupID(holding: split.id), f.group)
    }

    func testThePersonDraggingItOutSendsSetTabMinusOnePerPane_personDragsSplitOut() throws {
        let f = try agentGroup()
        // The person may make a split inside an extension's group.
        let split = try store.personsGroupEdit { try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal)) }
        XCTAssertEqual(store.tabGroupID(holding: split.id), f.group)
        XCTAssertEqual(sent, [], "the group's tabs did not change: nothing says two of them are a split")
        store.personsGroupEdit {
            XCTAssertTrue(store.moveItem(split.id, to: .section(spaceID: store.activeSpaceID, section: .unpinned), index: 0))
        }
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent.contains(.setTab(f.a.id, group: -1)) && sent.contains(.setTab(f.b.id, group: -1)))
        XCTAssertNotNil(store.split(withID: split.id), "whole")
    }

    /// The person may drop a tab on a tab of an extension's group: the split is made in the group,
    /// and the dropped tab's join is the person's edit.
    func testThePersonMakesASplitInAnExtensionsGroupWithATabFromOutside() throws {
        let f = try agentGroup()
        let x = todayTab("x")
        store.personsGroupEdit { XCTAssertNotEqual(store.combineIntoSplit(x.id, onto: f.a.id), .refused) }
        XCTAssertEqual(sent, [.setTab(x.id, group: 1)])
        XCTAssertEqual(store.tabGroupID(holding: x.id), f.group)
        XCTAssertNotNil(store.paneSplitID(of: x.id))
    }

    /// Security E-1 (the second line behind the engine's ask): an extension's group never takes one
    /// pane, and takes no tab its call did not name.
    func testAJoinNamingAPaneOfASplitOutsideTheGroupIsRefused_extensionCannotTakePane() throws {
        let f = try agentGroup()
        let x = todayTab("x"), y = todayTab("y")
        let split = try XCTUnwrap(store.createSplit(tabIDs: [x.id, y.id], orientation: .horizontal))
        var notShown: [(Tab.ID, ExtensionTabGroupAnswer)] = []
        mirror.onJoinNotShown = { notShown.append(($0, $1)) }
        let before = store.makeSnapshot()
        event(.tabJoined, tab: x.id)
        event(.tabJoined, tab: x.id)
        XCTAssertEqual(store.makeSnapshot().tabGroups, before.tabGroups, "the group took nothing")
        XCTAssertEqual(store.split(withID: split.id)?.tabs.map(\.id), [x.id, y.id], "the pane stays in its split")
        XCTAssertNil(store.tabGroupID(holding: y.id), "and the other pane was never the extension's to take")
        XCTAssertEqual(sent, [], "the shell does not move the tab for the engine")
        XCTAssertEqual(notShown.map(\.0), [x.id], "logged once per tab")
        XCTAssertEqual(notShown.first?.1, .splitPane)
        // A pane of a split in a folder, and of a split in the person's group: the same.
        let p = store.addTab(kind: .pinned, title: "p", url: URL(string: "https://example.com/p")!, in: store.activeSpaceID)
        let q = store.addTab(kind: .pinned, title: "q", url: URL(string: "https://example.com/q")!, in: store.activeSpaceID)
        let folder = try XCTUnwrap(store.createFolder(title: "F"))
        XCTAssertTrue(store.moveItem(p.id, to: .folder(folder.id), index: 0))
        XCTAssertTrue(store.moveItem(q.id, to: .folder(folder.id), index: 1))
        XCTAssertNotNil(store.createSplit(tabIDs: [p.id, q.id], orientation: .horizontal))
        let m = todayTab("m"), n = todayTab("n")
        let mine = try XCTUnwrap(store.createTabGroup(name: "Mine", containing: [m.id, n.id]))
        XCTAssertNotNil(store.createSplit(tabIDs: [m.id, n.id], orientation: .horizontal))
        for pane in [p.id, m.id] { event(.tabJoined, tab: pane) }
        XCTAssertEqual(store.tabGroup(withID: f.group)?.tabs.count, 3)
        XCTAssertEqual(store.tabGroupID(holding: m.id), mine.groupID)
        // A new group whose first tab is a pane is shown nowhere.
        event(.created, 2)
        event(.tabJoined, 2, tab: y.id)
        XCTAssertNil(mirror.darniGroup(for: 2))
        // Once the person separates the split, the extension can group the tab.
        XCTAssertTrue(store.unsplit(split.id))
        event(.tabJoined, tab: x.id)
        XCTAssertEqual(store.tabGroupID(holding: x.id), f.group)
    }

    /// Moving one pane of a split in its own group to another of its groups: refused too (the one rule).
    func testAJoinMovingAPaneBetweenTheExtensionsOwnGroupsIsRefused() throws {
        let f = try agentGroup()
        let d = todayTab("d")
        event(.created, 2)
        event(.tabJoined, 2, tab: d.id)
        let second = try XCTUnwrap(mirror.darniGroup(for: 2))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        event(.tabJoined, 2, tab: f.a.id)
        XCTAssertEqual(store.split(withID: split.id)?.tabs.map(\.id), [f.a.id, f.b.id])
        XCTAssertEqual(store.tabGroupID(holding: f.a.id), f.group)
        XCTAssertEqual(store.tabGroup(withID: second)?.tabs.map(\.id), [d.id])
    }

    /// Security E-3 (the second line: an engine with the ask refuses the ungroup at the API). The
    /// person's other pane survives an extension's ungroup.
    func testALeaveNamingOnePaneEndsTheSplitAndTheOthersStay_extensionUngroupEndsSplit() throws {
        let f = try agentGroup()
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        event(.tabLeft, tab: f.a.id)
        XCTAssertNil(store.split(withID: split.id), "the split ends")
        XCTAssertNil(store.tabGroupID(holding: f.a.id), "the named pane leaves the group")
        XCTAssertEqual(store.parent(of: f.b.id), .tabGroup(f.group), "the other pane stays in the group, as a plain tab")
        XCTAssertNotNil(store.tab(withID: f.a.id), "no tab closes")
        XCTAssertEqual(store.tabGroup(withID: f.group)?.tabs.map(\.id), [f.b.id, f.c.id])
        XCTAssertEqual(sent, [], "no echo")
        // Three panes: the two others stay, as plain tabs.
        let g = try { () -> (TabGroup.ID, [Tab]) in
            let tabs = [todayTab("z"), todayTab("y"), todayTab("x")].reversed().map { $0 }
            event(.created, 3)
            for tab in tabs { event(.tabJoined, 3, tab: tab.id) }
            return (try XCTUnwrap(mirror.darniGroup(for: 3)), tabs)
        }()
        XCTAssertNotNil(store.createSplit(tabIDs: g.1.map(\.id), orientation: .horizontal))
        event(.tabLeft, 3, tab: g.1[1].id)
        XCTAssertEqual(store.tabGroup(withID: g.0)?.members.map(\.id), [g.1[0].id, g.1[2].id])
        XCTAssertTrue(store.tabGroup(withID: g.0)?.splits.isEmpty == true)
    }

    /// `tabs.remove` on a pane closes that tab, as any pane closing: the person's other pane is untouched.
    func testAnExtensionClosingAPaneLeavesTheOtherPaneUntouched() throws {
        let f = try agentGroup()
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        store.selectSplit(split.id, focusTabID: f.a.id)
        let other = try XCTUnwrap(store.tab(withID: f.b.id))
        // The engine closes the tab; the shell closes its row, and the engine then says it left.
        store.closeTab(f.a.id)
        event(.tabLeft, tab: f.a.id)
        XCTAssertEqual(store.tab(withID: f.b.id)?.url, other.url)
        XCTAssertEqual(store.parent(of: f.b.id), .tabGroup(f.group), "still in the group, a plain tab at the split's place")
        XCTAssertEqual(store.selectedItemID, f.b.id, "and on screen")
        // In a section the same: the other pane stays a row.
        let x = todayTab("x"), y = todayTab("y")
        _ = try XCTUnwrap(store.createSplit(tabIDs: [x.id, y.id], orientation: .horizontal))
        store.closeTab(x.id)
        XCTAssertNotNil(store.tab(withID: y.id))
        XCTAssertNotNil(store.parent(of: y.id))
    }

    /// Security E-3: nothing an extension does selects a tab, switches space or blanks the page.
    func testEndingAnOnScreenSplitKeepsAPageSelectedAndTheSpaceUnchanged_extensionNeverBlanksSplit() throws {
        let f = try agentGroup()
        let space = store.activeSpaceID
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        // The focused pane stays: it takes the selection.
        store.selectSplit(split.id, focusTabID: f.b.id)
        event(.tabLeft, tab: f.a.id)
        XCTAssertEqual(store.selectedItemID, f.b.id, "the focused pane, still a row")
        XCTAssertEqual(store.activeSpaceID, space)
        // The focused pane is the one that leaves: another pane of the split takes it.
        let again = try XCTUnwrap(store.createSplit(tabIDs: [f.b.id, f.c.id], orientation: .horizontal))
        store.selectSplit(again.id, focusTabID: f.b.id)
        event(.tabLeft, tab: f.b.id)
        XCTAssertEqual(store.selectedItemID, f.c.id, "never blank")
        XCTAssertNotNil(store.selectedTab)
        XCTAssertEqual(store.activeSpaceID, space)
        // A split that is not on screen: the selection does not move to it.
        let x = todayTab("x")
        event(.tabJoined, tab: x.id)
        let hidden = try XCTUnwrap(store.createSplit(tabIDs: [f.c.id, x.id], orientation: .horizontal))
        let elsewhere = todayTab("elsewhere")
        store.selectTab(elsewhere.id)
        event(.tabLeft, tab: x.id)
        XCTAssertNil(store.split(withID: hidden.id))
        XCTAssertEqual(store.selectedItemID, elsewhere.id, "nothing an extension does selects a tab")
    }

    /// Security E-2.
    func testACollapseIsNotAppliedWhileTheGroupsSplitIsSelected_collapseSkippedForSelectedSplit() throws {
        let f = try agentGroup()
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        store.selectSplit(split.id)
        XCTAssertEqual(store.selectedItemID, split.id)
        event(.updated, collapsed: true)
        let row = try XCTUnwrap(store.tabGroupReference(ofGroup: f.group))
        XCTAssertTrue(store.isTabGroupExpanded(row.id), "an extension cannot blank the person's page")
        XCTAssertEqual(store.selectedItemID, split.id)
        // With something else selected the collapse goes through, and hides the split.
        let other = todayTab("other")
        store.selectTab(other.id)
        event(.updated, title: "x", collapsed: true)
        XCTAssertFalse(store.isTabGroupExpanded(row.id))
        XCTAssertTrue(store.isInClosedTabGroup(split.id))
        XCTAssertEqual(store.selectedItemID, other.id)
    }

    // MARK: - A collapse and every window (security E-2, the should-fix of the splits-in-tab-groups merge review)

    /// Two windows on the group's space: `front` is the key window, `behind` is not.
    private func twoWindows() -> (front: SidebarWindowID, behind: SidebarWindowID) {
        let front = SidebarWindowID(), behind = SidebarWindowID()
        store.registerWindow(front)
        store.registerWindow(behind)
        store.windowBecameKey(front)
        return (front, behind)
    }

    /// `window` comes forward, the person picks `row` there, and `back` is the key window again.
    private func show(_ row: UUID, in window: SidebarWindowID, thenKey back: SidebarWindowID) {
        store.windowBecameKey(window)
        if store.split(withID: row) != nil { store.selectSplit(row) } else { store.selectTab(row) }
        store.windowBecameKey(back)
    }

    private func isOpen(_ group: TabGroup.ID) throws -> Bool {
        // The group's one row, whatever space the key window is on.
        store.isTabGroupExpanded(try XCTUnwrap(store.tabGroupPlaces(of: group).first).referenceID)
    }

    func testACollapseIsNotAppliedWhileAWindowBehindShowsTheGroupsTab_collapseSkippedForTabInOtherWindow() throws {
        let f = try agentGroup()
        let other = todayTab("other"), elsewhere = todayTab("elsewhere")
        let w = twoWindows()
        show(f.c.id, in: w.behind, thenKey: w.front)
        store.selectTab(other.id)
        XCTAssertEqual(store.selectedItemID(in: w.behind), f.c.id)
        event(.updated, collapsed: true)
        XCTAssertTrue(try isOpen(f.group), "an extension cannot blank the page of a window behind")
        XCTAssertEqual(store.selectedItemID(in: w.behind), f.c.id)
        XCTAssertEqual(store.selectedTab(in: w.behind)?.id, f.c.id)
        XCTAssertEqual(store.selectedItemID(in: w.front), other.id, "the key window is as it was")
        XCTAssertEqual(sent, [], "no echo")
        // The window behind moves off the group: now the collapse goes through.
        show(elsewhere.id, in: w.behind, thenKey: w.front)
        event(.updated, title: "x", collapsed: true)
        XCTAssertFalse(try isOpen(f.group))
        XCTAssertEqual(store.selectedItemID(in: w.behind), elsewhere.id)
        XCTAssertEqual(store.selectedItemID(in: w.front), other.id)
    }

    func testACollapseIsNotAppliedWhileAWindowBehindShowsTheGroupsSplit_collapseSkippedForSplitInOtherWindow() throws {
        let f = try agentGroup()
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        let other = todayTab("other"), elsewhere = todayTab("elsewhere")
        let w = twoWindows()
        show(split.id, in: w.behind, thenKey: w.front)
        store.selectTab(other.id)
        XCTAssertEqual(store.selectedItemID(in: w.behind), split.id)
        event(.updated, collapsed: true)
        XCTAssertTrue(try isOpen(f.group), "an extension cannot blank the split of a window behind")
        XCTAssertEqual(store.selectedItemID(in: w.behind), split.id)
        XCTAssertEqual(store.selectedTab(in: w.behind)?.id, split.focusTabID)
        XCTAssertEqual(store.selectedItemID(in: w.front), other.id)
        XCTAssertEqual(sent, [])
        show(elsewhere.id, in: w.behind, thenKey: w.front)
        event(.updated, title: "x", collapsed: true)
        XCTAssertFalse(try isOpen(f.group))
        XCTAssertTrue(store.isInClosedTabGroup(split.id))
        XCTAssertEqual(store.selectedItemID(in: w.behind), elsewhere.id)
    }

    /// Both windows show a row of the group: the split in one, a plain tab in the other, each way round.
    /// The collapse waits for both to move off.
    func testACollapseIsNotAppliedWhileBothWindowsShowRowsOfTheGroup_collapseSkippedForBothWindows() throws {
        let f = try agentGroup()
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        let other = todayTab("other"), elsewhere = todayTab("elsewhere")
        let w = twoWindows()
        for (front, behind) in [(split.id, f.c.id), (f.c.id, split.id)] {
            show(behind, in: w.behind, thenKey: w.front)
            show(front, in: w.front, thenKey: w.front)
            XCTAssertEqual(store.selectedItemID(in: w.front), front)
            XCTAssertEqual(store.selectedItemID(in: w.behind), behind)
            event(.updated, collapsed: true)
            XCTAssertTrue(try isOpen(f.group))
            // The key window moves off: the window behind still holds the group open.
            store.selectTab(other.id)
            event(.updated, collapsed: true)
            XCTAssertTrue(try isOpen(f.group), "the window behind still shows a row of the group")
            XCTAssertEqual(store.selectedItemID(in: w.behind), behind)
            // The window behind moves off, the key window comes back to the group: still open.
            show(elsewhere.id, in: w.behind, thenKey: w.front)
            show(front, in: w.front, thenKey: w.front)
            event(.updated, collapsed: true)
            XCTAssertTrue(try isOpen(f.group), "the key window shows a row of the group")
            XCTAssertEqual(store.selectedItemID(in: w.front), front)
            // Neither shows it: the collapse goes through.
            store.selectTab(other.id)
            event(.updated, collapsed: true)
            XCTAssertFalse(try isOpen(f.group))
            XCTAssertEqual(store.selectedItemID(in: w.front), other.id)
            XCTAssertEqual(store.selectedItemID(in: w.behind), elsewhere.id)
            event(.updated, collapsed: false)
            XCTAssertTrue(try isOpen(f.group))
        }
        XCTAssertEqual(sent, [])
    }

    /// The window behind is on the group's space and the key window on another: the key window's
    /// selection says nothing of the group's space.
    func testACollapseIsNotAppliedWhileAWindowOnAnotherSpaceShowsTheGroupsRow_collapseSkippedAcrossSpaces() throws {
        let f = try agentGroup()
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        let personal = store.activeSpaceID
        let work = try XCTUnwrap(store.spaces.first { $0.id != personal }).id
        let front = SidebarWindowID(), behind = SidebarWindowID()
        store.registerWindow(behind, spaceID: personal)
        store.registerWindow(front, spaceID: work)
        for row in [split.id, f.c.id] {
            store.windowBecameKey(behind)
            if row == split.id { store.selectSplit(row) } else { store.selectTab(row) }
            store.windowBecameKey(front)
            XCTAssertEqual(store.activeSpaceID, work)
            XCTAssertEqual(store.selectedItemID(in: behind), row)
            event(.updated, collapsed: true)
            XCTAssertTrue(try isOpen(f.group))
            XCTAssertEqual(store.selectedItemID(in: behind), row, "the window behind keeps its page")
            XCTAssertEqual(store.activeSpaceID, work, "nothing an extension does switches space")
        }
        // The window comes forward again and finds its row.
        store.windowBecameKey(behind)
        XCTAssertEqual(store.selectedItemID, f.c.id)
    }

    /// A group made closed (`chrome.tabs.group` then `update({collapsed: true})` before its first tab is shown).
    func testAGroupMadeClosedOpensWhileAWindowBehindShowsItsTab_newClosedGroupOverTabInOtherWindow() throws {
        let a = todayTab("a"), other = todayTab("other")
        let w = twoWindows()
        show(a.id, in: w.behind, thenKey: w.front)
        store.selectTab(other.id)
        event(.created, collapsed: true)
        event(.tabJoined, tab: a.id)
        let group = try darni()
        XCTAssertEqual(group.tabs.map(\.id), [a.id])
        XCTAssertTrue(try isOpen(group.id))
        XCTAssertEqual(store.selectedItemID(in: w.behind), a.id)
        XCTAssertEqual(store.selectedItemID(in: w.front), other.id)
    }

    /// The other way to hide a page: its tab joins a group that is closed already.
    func testATabAWindowBehindShowsJoiningAClosedGroupKeepsItsPage_joinClosedGroupFromOtherWindow() throws {
        let f = try agentGroup()
        let x = todayTab("x"), other = todayTab("other")
        let w = twoWindows()
        store.selectTab(other.id)
        event(.updated, collapsed: true)
        XCTAssertFalse(try isOpen(f.group))
        show(x.id, in: w.behind, thenKey: w.front)
        XCTAssertEqual(store.selectedItemID(in: w.front), other.id)
        event(.tabJoined, tab: x.id)
        XCTAssertEqual(store.tabGroupID(holding: x.id), f.group)
        XCTAssertEqual(store.selectedItemID(in: w.behind), x.id, "the window behind keeps its page")
        XCTAssertEqual(store.selectedItemID(in: w.front), other.id)
    }

    /// A window that has closed shows nothing, so it holds no group open.
    func testAClosedWindowHoldsNoGroupOpen() throws {
        let f = try agentGroup()
        let other = todayTab("other")
        let w = twoWindows()
        show(f.c.id, in: w.behind, thenKey: w.front)
        store.selectTab(other.id)
        store.unregisterWindow(w.behind)
        event(.updated, collapsed: true)
        XCTAssertFalse(try isOpen(f.group))
        XCTAssertEqual(store.selectedItemID(in: w.front), other.id)
    }

    /// The rule that stays: a space no window shows does not hold the group open. Back on screen it
    /// shows nothing (as when the person closes the group from another space).
    func testASpaceNoWindowShowsHoldsNoGroupOpen() throws {
        let f = try agentGroup()
        let personal = store.activeSpaceID
        let work = try XCTUnwrap(store.spaces.first { $0.id != personal }).id
        let window = SidebarWindowID()
        store.registerWindow(window)
        store.windowBecameKey(window)
        store.selectTab(f.c.id)
        store.selectSpace(work)
        event(.updated, collapsed: true)
        XCTAssertFalse(try isOpen(f.group))
        XCTAssertEqual(store.activeSpaceID, work)
        store.selectSpace(personal)
        XCTAssertNil(store.selectedItemID, "nothing loads by itself")
    }

    func testTheGroupEndingLeavesTheSplitWholeInTodayWithNoQuestion_groupEndKeepsSplit() throws {
        let f = try agentGroup()
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        store.selectSplit(split.id)
        event(.removed)
        XCTAssertNil(store.tabGroup(withID: f.group))
        XCTAssertEqual(store.split(withID: split.id)?.tabs.map(\.id), [f.a.id, f.b.id], "whole")
        XCTAssertEqual(store.parent(of: split.id), .section(spaceID: store.activeSpaceID, section: .unpinned), "a Today split row at the group's place")
        XCTAssertEqual(store.parent(of: f.c.id), .section(spaceID: store.activeSpaceID, section: .unpinned))
        XCTAssertEqual(store.selectedItemID, split.id)
        XCTAssertEqual(sent, [])
    }

    /// Security E-5: a split in an extension's group changes only through join and leave events, and
    /// both are counted before the sidebar changes.
    func testSplitChangesFromEventsStayInsideTheBudget_splitChangesCounted() throws {
        let f = try agentGroup()   // 1 created + 3 joined
        let split = try XCTUnwrap(store.createSplit(tabIDs: [f.a.id, f.b.id], orientation: .horizontal))
        for _ in 0 ..< ExtensionEventRate.limit - 4 { event(.updated, title: "t") }
        XCTAssertEqual(toasts, [])
        // Past the budget: the leave that would end the split is dropped.
        event(.tabLeft, tab: f.a.id)
        XCTAssertEqual(toasts, [agent], "one toast per burst")
        XCTAssertEqual(store.split(withID: split.id)?.tabs.map(\.id), [f.a.id, f.b.id], "the split is as it was")
        event(.tabLeft, tab: f.b.id)
        XCTAssertNotNil(store.split(withID: split.id))
        XCTAssertEqual(toasts.count, 1)
        // After the window it is applied again.
        clock = clock.addingTimeInterval(ExtensionEventRate.window + 1)
        event(.tabLeft, tab: f.a.id)
        XCTAssertNil(store.split(withID: split.id))
    }
}
