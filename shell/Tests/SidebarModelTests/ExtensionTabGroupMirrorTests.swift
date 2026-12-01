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
}
