import XCTest
@testable import SidebarModel

/// tab/122 (engine ABI 1.82 `extension_tab_group_ask`; security PRE-tab-122-extension-tab-group-ask.md):
/// the shell's answer to the engine's question before an extension's `tabs.group` or `tabs.ungroup`
/// changes a tab's group, and its refusal of an extension's move request that names a split pane.
final class TabGroupAskTests: XCTestCase {
    private func url(_ host: String) -> URL { URL(string: "https://\(host)/")! }

    private struct Fixture {
        let store: SidebarStore
        let home: Space.ID
        let plain: Tab.ID, pinned: Tab.ID, inFolder: Tab.ID, favorite: Tab.ID
        let sectionPane: Tab.ID, pinnedPane: Tab.ID, folderPane: Tab.ID, groupPane: Tab.ID
        let personsTab: Tab.ID, agentsTab: Tab.ID
        let groupSplit: SplitViewItem.ID, sectionSplit: SplitViewItem.ID
        let persons: TabGroup.ID
    }

    private func makeFixture() throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "b")])
        let home = store.spaces[0].id
        func today(_ t: String) -> Tab.ID { store.addTab(kind: .today, title: t, url: url("\(t).test"), in: home).id }
        func pin(_ t: String) -> Tab.ID { store.addTab(kind: .pinned, title: t, url: url("\(t).test"), in: home).id }
        let plain = today("plain")
        let pinned = pin("pinned")
        let folder = try XCTUnwrap(store.createFolder(title: "Folder", in: home))
        let inFolder = pin("infolder"), f1 = pin("f1"), f2 = pin("f2")
        for (index, id) in [inFolder, f1, f2].enumerated() { XCTAssertTrue(store.moveItem(id, to: .folder(folder.id), index: index)) }
        _ = try XCTUnwrap(store.createSplit(tabIDs: [f1, f2], orientation: .horizontal, in: home))
        let favorite = store.addTab(kind: .favorite, title: "fav", url: url("fav.test"), in: home).id
        let s1 = today("s1"), s2 = today("s2")
        let sectionSplit = try XCTUnwrap(store.createSplit(tabIDs: [s1, s2], orientation: .horizontal, in: home)).id
        let p1 = pin("p1"), p2 = pin("p2")
        _ = try XCTUnwrap(store.createSplit(tabIDs: [p1, p2], orientation: .horizontal, in: home))
        let g0 = today("g0"), g1 = today("g1"), g2 = today("g2")
        let persons = try XCTUnwrap(store.createTabGroup(name: "Mine", in: home, containing: [g0, g1, g2])).groupID
        let groupSplit = try XCTUnwrap(store.createSplit(tabIDs: [g1, g2], orientation: .horizontal, in: home)).id
        let a0 = today("a0")
        _ = try XCTUnwrap(store.createTabGroup(name: "Agent", in: home, containing: [a0], extensionOwnerID: String(repeating: "c", count: 32)))
        return Fixture(store: store, home: home, plain: plain, pinned: pinned, inFolder: inFolder, favorite: favorite,
                       sectionPane: s1, pinnedPane: p1, folderPane: f1, groupPane: g1, personsTab: g0, agentsTab: a0,
                       groupSplit: groupSplit, sectionSplit: sectionSplit, persons: persons)
    }

    // MARK: The answer

    func testTheAnswerForAJoin() throws {
        let f = try makeFixture()
        func join(_ id: UUID) -> ExtensionTabGroupAnswer { f.store.extensionTabGroupAnswer(forTab: id, action: .join) }
        XCTAssertEqual(join(f.plain), .allow)
        XCTAssertEqual(join(f.agentsTab), .allow, "a tab of an extension's group")
        // A pane, wherever its split is.
        XCTAssertEqual(join(f.sectionPane), .splitPane)
        XCTAssertEqual(join(f.pinnedPane), .splitPane, "a pane of a pinned split: the split reason comes first")
        XCTAssertEqual(join(f.folderPane), .splitPane)
        XCTAssertEqual(join(f.groupPane), .splitPane)
        // Pinned.
        XCTAssertEqual(join(f.pinned), .pinned)
        XCTAssertEqual(join(f.inFolder), .pinned, "a tab in a pinned folder")
        XCTAssertEqual(join(f.favorite), .pinned, "a Favorite")
        // A tab in one of the person's own groups: allow. A refusal would tell the extension about a
        // group it must never see (ruling 5).
        XCTAssertEqual(join(f.personsTab), .allow)
        // A tab the sidebar does not list (a Little Darni window, a private window's tab).
        XCTAssertEqual(join(UUID()), .allow)
        XCTAssertEqual(f.store.extensionTabGroupAnswer(forTab: f.plain), .allow, "join is the default")
    }

    func testTheAnswerForALeave() throws {
        let f = try makeFixture()
        func leave(_ id: UUID) -> ExtensionTabGroupAnswer { f.store.extensionTabGroupAnswer(forTab: id, action: .leave) }
        for pane in [f.sectionPane, f.pinnedPane, f.folderPane, f.groupPane] {
            XCTAssertEqual(leave(pane), .splitPane, "a pane can't be ungrouped on its own")
        }
        // A pinned tab on leave is allowed: leaving can only bring the engine back in line with the
        // sidebar, where a pinned tab is never in an extension's group (ruling 3).
        XCTAssertEqual(leave(f.pinned), .allow)
        XCTAssertEqual(leave(f.inFolder), .allow)
        XCTAssertEqual(leave(f.favorite), .allow)
        XCTAssertEqual(leave(f.plain), .allow)
        XCTAssertEqual(leave(f.agentsTab), .allow)
        XCTAssertEqual(leave(f.personsTab), .allow)
        XCTAssertEqual(leave(UUID()), .allow)
    }

    /// The values are the engine's: 0 allow, 1 a pane of a split view, 2 pinned; 0 join, 1 leave.
    func testTheValuesAreTheEngines() {
        XCTAssertEqual(ExtensionTabGroupAnswer.allow.rawValue, 0)
        XCTAssertEqual(ExtensionTabGroupAnswer.splitPane.rawValue, 1)
        XCTAssertEqual(ExtensionTabGroupAnswer.pinned.rawValue, 2)
        XCTAssertEqual(ExtensionTabGroupAction.join.rawValue, 0)
        XCTAssertEqual(ExtensionTabGroupAction.leave.rawValue, 1)
        XCTAssertNil(ExtensionTabGroupAction(rawValue: 2), "an unknown action is the engine's to refuse, without asking")
    }

    /// After the person separates the split, or unpins the tab, the extension can group it. No state is kept.
    func testTheAnswerFollowsTheSidebar() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.unsplit(f.sectionSplit))
        XCTAssertEqual(f.store.extensionTabGroupAnswer(forTab: f.sectionPane), .allow)
        XCTAssertTrue(f.store.unpinTab(f.pinned))
        XCTAssertEqual(f.store.extensionTabGroupAnswer(forTab: f.pinned), .allow)
        XCTAssertTrue(f.store.unsplit(f.groupSplit))
        XCTAssertEqual(f.store.extensionTabGroupAnswer(forTab: f.groupPane), .allow)
        // And the other way: the person pins it or makes it a pane.
        XCTAssertTrue(f.store.pinTab(f.plain))
        XCTAssertEqual(f.store.extensionTabGroupAnswer(forTab: f.plain), .pinned)
        XCTAssertNotNil(f.store.createSplit(tabIDs: [f.sectionPane, f.pinned], orientation: .horizontal))
        XCTAssertEqual(f.store.extensionTabGroupAnswer(forTab: f.pinned), .splitPane)
    }

    /// The answer is given synchronously from inside the engine: it writes nothing, notifies no
    /// observer and registers no observation.
    func testTheAnswerWritesNothingAndNotifiesNoObserver() throws {
        let f = try makeFixture()
        f.store.selectTab(f.plain)
        let before = f.store.makeSnapshot()
        var mutations = 0, selections = 0, groupChecks = 0
        f.store.onDidMutate = { mutations += 1 }
        f.store.onSelectionChange = { _, _ in selections += 1 }
        f.store.onExtensionGroupsMayHaveChanged = { groupChecks += 1 }
        var observed = 0
        let ids = [f.plain, f.pinned, f.inFolder, f.favorite, f.sectionPane, f.pinnedPane, f.folderPane, f.groupPane, f.personsTab, f.agentsTab, UUID()]
        withObservationTracking {
            for _ in 0 ..< 50 {
                for id in ids {
                    _ = f.store.extensionTabGroupAnswer(forTab: id, action: .join)
                    _ = f.store.extensionTabGroupAnswer(forTab: id, action: .leave)
                }
            }
        } onChange: { observed += 1 }
        XCTAssertEqual(mutations, 0)
        XCTAssertEqual(selections, 0)
        XCTAssertEqual(groupChecks, 0)
        XCTAssertEqual(f.store.makeSnapshot(), before, "nothing changed, the journal included")
        // A later change of the store reaches no observation the answers registered.
        f.store.renameTab(f.plain, to: "Renamed")
        f.store.selectTab(f.pinned)
        XCTAssertEqual(observed, 0, "the answer observes nothing")
    }

    // MARK: Move requests (addition A)

    /// `tabs.move` to another window, and `windows.create` with a `tabId`, reach the shell as a move
    /// request (kind 5). One that names a split pane is refused: the split and the group stay as they are.
    func testAMoveRequestNamingASplitPaneIsRefused() throws {
        let f = try makeFixture()
        let work = f.store.addSpace(name: "Work").id
        let before = f.store.makeSnapshot()
        for pane in [f.sectionPane, f.pinnedPane, f.folderPane, f.groupPane] {
            XCTAssertEqual(ExtensionTabMove.refusal(forTab: pane, in: f.store), "a pane of a split view")
        }
        XCTAssertNil(ExtensionTabMove.refusal(forTab: f.plain, in: f.store))
        XCTAssertEqual(ExtensionTabMove.refusal(forTab: UUID(), in: f.store), "not a sidebar tab")
        XCTAssertEqual(ExtensionTabMove.refusal(forTab: f.sectionSplit, in: f.store), "not a sidebar tab", "a split's row is not a tab")

        /// The shell's handling of one request, as `ChromiumExtensionHost.handleMove` does it.
        func handle(_ tabID: UUID, targetSpace: UUID?, index: Int = -1) -> ExtensionTabMoveDecision {
            if let refusal = ExtensionTabMove.refusal(forTab: tabID, in: f.store) { return .decline(refusal) }
            guard case .tab(let tab)? = f.store.entry(withID: tabID) else { return .decline("not a sidebar tab") }
            let parent = f.store.parent(of: tabID)
            let inSection: Bool = { if case .section(_, .unpinned)? = parent { return true } else { return false } }()
            let source = f.store.spaceContaining(tabID: tabID)
            return ExtensionTabMove.decide(tabID: tabID, kind: tab.kind, inSplitOrGroup: !inSection, isShown: false, sourceSpace: source,
                                           targetSpace: targetSpace, sameProfile: true, index: index, siblings: [tabID])
        }
        for pane in [f.sectionPane, f.pinnedPane, f.folderPane, f.groupPane] {
            // tabs.move({windowId}): another space's window.
            XCTAssertEqual(handle(pane, targetSpace: work), .decline("a pane of a split view"))
            // windows.create({tabId}): a new window, which is no space's.
            XCTAssertEqual(handle(pane, targetSpace: nil), .decline("a pane of a split view"))
            // tabs.move({index}) in its own window.
            XCTAssertEqual(handle(pane, targetSpace: f.home, index: 0), .decline("a pane of a split view"))
        }
        // A plain Today tab still moves, and a group's plain tab still does not (the person's arrangement).
        XCTAssertEqual(handle(f.plain, targetSpace: work), .toSpace(work))
        XCTAssertEqual(handle(f.personsTab, targetSpace: work), .decline("only a plain Today tab moves"))
        XCTAssertEqual(f.store.makeSnapshot(), before, "a refusal changes nothing: the splits and the groups are as they were")
        XCTAssertEqual(f.store.split(withID: f.groupSplit)?.tabs.count, 2)
        XCTAssertEqual(f.store.tabGroupID(holding: f.groupSplit), f.persons)
    }
}
