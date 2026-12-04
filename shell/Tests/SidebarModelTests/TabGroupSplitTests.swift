import XCTest
@testable import SidebarModel

/// Splits in tab groups (docs/FEATURE-SPECS/SPLITS-IN-TAB-GROUPS.md §1 and §6, "The model"):
/// a group's member is a tab or a split, and a split in a group behaves as a split in a folder does.
final class TabGroupSplitTests: XCTestCase {
    private func url(_ host: String) -> URL { URL(string: "https://\(host)/")! }
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private final class Fixture {
        let store: SidebarStore
        let home: Space.ID
        let work: Space.ID
        var tabs: [String: Tab.ID] = [:]
        var group: TabGroup.ID!
        var row: UUID!

        init(store: SidebarStore, home: Space.ID, work: Space.ID) {
            self.store = store
            self.home = home
            self.work = work
        }

        subscript(_ title: String) -> Tab.ID { tabs[title]! }

        var model: TabGroup { store.tabGroup(withID: group)! }
        /// The group's rows: a tab's title, or its split's panes in brackets.
        var members: [String] {
            model.members.map { member in
                switch member {
                case .tab(let tab): return tab.title
                case .split(let split): return "[" + split.tabs.map(\.title).joined(separator: "|") + "]"
                }
            }
        }
        var flat: [String] { model.tabs.map(\.title) }
        var today: [String] { rows(store.content(for: home).today) }
        func rows(_ entries: [SidebarEntry]) -> [String] {
            entries.map { entry in
                switch entry {
                case .tab(let tab): return tab.title
                case .split(let split): return "[" + split.tabs.map(\.title).joined(separator: "|") + "]"
                case .folder(let folder): return "{\(folder.title)}"
                case .easel: return "easel"
                case .tabGroup(let reference): return "<\(reference.group.name)>"
                }
            }
        }
        var theSplit: SplitViewItem { model.splits[0] }
    }

    /// One profile, Home (active) and Work. Home's Today: Mail, Docs, News, Wiki, Maps, Chat (top to
    /// bottom). `grouped` go into the group "Trip", in order; `split` (titles of grouped tabs) are then
    /// made a split inside it.
    private func makeFixture(grouped: [String] = ["Docs", "News", "Wiki"], split: [String] = ["News", "Wiki"]) throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "b")])
        store.now = { [day] in day }
        let f = Fixture(store: store, home: store.spaces[0].id, work: store.addSpace(name: "Work").id)
        for title in ["Chat", "Maps", "Wiki", "News", "Docs", "Mail"] {
            f.tabs[title] = store.addTab(kind: .today, title: title, url: url("\(title.lowercased()).test"), in: f.home).id
        }
        let row = try XCTUnwrap(store.createTabGroup(name: "Trip", in: f.home, containing: grouped.map { f[$0] }))
        f.group = row.groupID
        f.row = row.id
        if !split.isEmpty {
            _ = try XCTUnwrap(store.createSplit(tabIDs: split.map { f[$0] }, orientation: .horizontal, in: f.home))
        }
        return f
    }

    /// Each tab is in one place, and every group's split has two to four panes that are the group's tabs.
    private func assertSound(_ store: SidebarStore, file: StaticString = #filePath, line: UInt = #line) {
        for group in store.tabGroupsByID.values {
            let ids = group.tabs.map(\.id)
            XCTAssertEqual(Set(ids).count, ids.count, "a tab is in the group once", file: file, line: line)
            XCTAssertEqual(group.tabs.map(\.sortRank), group.tabs.map(\.sortRank).sorted(), "the flat list is in rank order", file: file, line: line)
            XCTAssertEqual(Set(group.tabs.map(\.sortRank)).count, ids.count, "with a rank each", file: file, line: line)
            for split in group.splits {
                XCTAssertTrue((2 ... 4).contains(split.tabs.count), file: file, line: line)
                XCTAssertTrue(split.memberPlacements.isEmpty, file: file, line: line)
                XCTAssertTrue(split.tabs.allSatisfy { $0.kind == .today }, file: file, line: line)
                XCTAssertTrue(split.tabs.allSatisfy { store.profileID(ofTab: $0.id) == group.profileID }, "one profile per split", file: file, line: line)
                XCTAssertEqual(split.sortRank, split.tabs[0].sortRank, file: file, line: line)
            }
        }
        let snapshot = store.makeSnapshot()
        let inGroups = Set(snapshot.tabGroups.groups.flatMap { $0.tabs.map(\.id) })
        XCTAssertTrue(inGroups.isDisjoint(with: snapshot.tabsByID.keys), "a group's tab is in no space's tables", file: file, line: line)
        XCTAssertTrue(Set(snapshot.tabGroups.groups.flatMap { $0.splits.map(\.id) }).isDisjoint(with: snapshot.splitsByID.keys),
                      "a group's split is not in the split table", file: file, line: line)
    }

    // MARK: Entering, leaving, reordering

    func testASplitJoinsAGroupWhole_splitJoinsGroupWhole() throws {
        let f = try makeFixture(grouped: ["Docs"], split: [])
        var split = try XCTUnwrap(f.store.createSplit(tabIDs: [f["News"], f["Wiki"]], orientation: .vertical, in: f.home))
        f.store.resizeSplitPanes(splitID: split.id, widthFactors: [f["News"]: 0.25, f["Wiki"]: 0.75])
        f.store.setSplitFocus(splitID: split.id, tabID: f["Wiki"])
        XCTAssertTrue(f.store.canMove(split.id, intoTabGroup: f.group))
        XCTAssertTrue(f.store.moveItem(split.id, to: .tabGroup(f.group), index: 1))
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki]"])
        split = try XCTUnwrap(f.store.split(withID: split.id))
        XCTAssertEqual(split.orientation, .vertical)
        XCTAssertEqual(split.widthFactors, [f["News"]: 0.25, f["Wiki"]: 0.75])
        XCTAssertEqual(split.focusTabID, f["Wiki"])
        XCTAssertEqual(f.store.parent(of: split.id), .tabGroup(f.group))
        XCTAssertEqual(f.store.tabGroupID(holding: split.id), f.group)
        XCTAssertEqual(f.store.tabGroupID(holding: f["News"]), f.group, "a pane is one of the group's tabs")
        XCTAssertEqual(f.store.splitContaining(tabID: f["News"])?.split.id, split.id)
        XCTAssertNil(f.store.parent(of: f["News"]), "a pane has no row of its own")
        XCTAssertFalse(f.today.contains("[News|Wiki]"), "it left the section")
        assertSound(f.store)
    }

    func testASplitOfAnotherProfileIsRefusedWhole_splitOfAnotherProfileIsRefused() throws {
        let f = try makeFixture(grouped: ["Docs"], split: [])
        let other = f.store.addProfile(name: "Other")
        let otherSpace = try XCTUnwrap(f.store.spaces(in: other.id).first).id
        let a = f.store.addTab(kind: .today, title: "A", url: url("a.test"), in: otherSpace)
        let b = f.store.addTab(kind: .today, title: "B", url: url("b.test"), in: otherSpace)
        let split = try XCTUnwrap(f.store.createSplit(tabIDs: [a.id, b.id], orientation: .horizontal, in: otherSpace))
        let before = f.store.makeSnapshot()
        XCTAssertFalse(f.store.canMove(split.id, intoTabGroup: f.group))
        XCTAssertFalse(f.store.moveItem(split.id, to: .tabGroup(f.group), index: 0))
        XCTAssertFalse(f.store.canDropEntries([split.id], intoTabGroup: f.group))
        XCTAssertTrue(f.store.tabGroupsAccepting(split.id).isEmpty)
        XCTAssertEqual(f.store.makeSnapshot().tabGroups, before.tabGroups)
        XCTAssertEqual(f.store.makeSnapshot().splitsByID, before.splitsByID)
        XCTAssertEqual(f.members, ["Docs"])
    }

    /// A split with one pane that fails the rule is refused whole: the store never holds one, so the
    /// rule itself is asked with a split whose second pane is another profile's tab.
    func testASplitWithOnePaneOfAnotherProfileIsRefusedWhole() throws {
        let f = try makeFixture(grouped: ["Docs"], split: [])
        let other = f.store.addProfile(name: "Other")
        let otherSpace = try XCTUnwrap(f.store.spaces(in: other.id).first).id
        let foreign = f.store.addTab(kind: .today, title: "Foreign", url: url("foreign.test"), in: otherSpace)
        let split = try XCTUnwrap(f.store.createSplit(tabIDs: [f["News"], f["Wiki"]], orientation: .horizontal, in: f.home))
        var mixed = split
        mixed.tabs[1] = foreign
        XCTAssertTrue(f.store.canPlace(.split(split), in: .tabGroup(f.group)))
        XCTAssertFalse(f.store.canPlace(.split(mixed), in: .tabGroup(f.group)), "one pane of another profile refuses the whole split")
    }

    func testAPaneNeverEntersOrLeavesAGroupOnItsOwn_paneNeverMovesAlone() throws {
        let f = try makeFixture()
        let outside = try XCTUnwrap(f.store.createSplit(tabIDs: [f["Maps"], f["Chat"]], orientation: .horizontal, in: f.home))
        let before = f.store.makeSnapshot()
        // Into the group.
        XCTAssertFalse(f.store.canMove(f["Maps"], intoTabGroup: f.group))
        XCTAssertFalse(f.store.moveItem(f["Maps"], to: .tabGroup(f.group), index: 0))
        XCTAssertTrue(f.store.tabGroupsAccepting(f["Maps"]).isEmpty)
        // Out of the group.
        XCTAssertFalse(f.store.moveItem(f["News"], to: .section(spaceID: f.home, section: .unpinned), index: 0))
        XCTAssertFalse(f.store.removeTabFromGroup(f["News"]))
        XCTAssertFalse(f.store.pinTab(f["News"]))
        XCTAssertFalse(f.store.moveTab(f["News"], toSpace: f.work))
        XCTAssertFalse(f.store.addToFavorites(f["News"]))
        XCTAssertNil(f.store.archiveTab(f["News"]))
        // Between rows of the group.
        XCTAssertFalse(f.store.moveItem(f["News"], relativeTo: f["Docs"], after: false))
        XCTAssertEqual(f.store.makeSnapshot().tabGroups, before.tabGroups)
        XCTAssertEqual(f.store.makeSnapshot().splitsByID, before.splitsByID)
        XCTAssertNotNil(f.store.split(withID: outside.id))
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki]"])
    }

    func testTheFlatListHasThePanesInPaneOrderAndAnUnnamedGroupCountsThem_flatTabsIncludePanes() throws {
        let f = try makeFixture()
        XCTAssertEqual(f.flat, ["Docs", "News", "Wiki"])
        f.store.renameTabGroup(f.group, to: "")
        XCTAssertEqual(f.model.displayName, "3 Tabs", "three pages, as in Chrome")
        // Pane order, not the order the tabs had as rows.
        var split = f.theSplit
        split.tabs.reverse()
        f.store.replaceSplit(split)
        XCTAssertEqual(f.flat, ["Docs", "Wiki", "News"])
        XCTAssertEqual(f.store.entries(in: .tabGroup(f.group)).count, 2, "two rows")
        assertSound(f.store)
    }

    func testASplitsRememberedPlacesAreEmptiedWhenItEntersAGroup_placementsAreEmptiedOnEntry() throws {
        let f = try makeFixture(grouped: ["Docs"], split: [])
        let split = try XCTUnwrap(f.store.createSplit(tabIDs: [f["News"], f["Wiki"]], orientation: .horizontal, in: f.home))
        XCTAssertFalse(split.memberPlacements.isEmpty, "a section's split remembers where its panes go back to")
        XCTAssertTrue(f.store.moveItem(split.id, to: .tabGroup(f.group), index: 0))
        XCTAssertEqual(f.store.split(withID: split.id)?.memberPlacements, [:])
        // So it comes apart where it sits, in the group.
        XCTAssertTrue(f.store.unsplit(split.id))
        XCTAssertEqual(f.members, ["News", "Wiki", "Docs"])
    }

    func testASplitIsOneMemberWhenReorderingAndNoRowLandsBetweenItsPanes_splitReordersAsOneMember() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: ["News", "Wiki"])
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki]", "Maps"])
        let split = f.theSplit.id
        XCTAssertTrue(f.store.moveItem(split, to: .tabGroup(f.group), index: 2))
        XCTAssertEqual(f.members, ["Docs", "Maps", "[News|Wiki]"])
        XCTAssertEqual(f.flat, ["Docs", "Maps", "News", "Wiki"])
        XCTAssertTrue(f.store.moveItem(split, relativeTo: f["Docs"], after: false))
        XCTAssertEqual(f.members, ["[News|Wiki]", "Docs", "Maps"])
        XCTAssertTrue(f.store.moveItem(f["Maps"], relativeTo: split, after: false))
        XCTAssertEqual(f.members, ["Maps", "[News|Wiki]", "Docs"])
        // Beside a pane is no place.
        XCTAssertFalse(f.store.moveItem(f["Docs"], relativeTo: f["Wiki"], after: false))
        XCTAssertFalse(f.store.canDropEntries([f["Docs"]], beside: f["Wiki"]))
        XCTAssertEqual(f.flat, ["Maps", "News", "Wiki", "Docs"])
        assertSound(f.store)
    }

    func testASplitLeavesToASectionWhole_splitLeavesWhole() throws {
        let f = try makeFixture()
        let split = f.theSplit.id
        XCTAssertTrue(f.store.moveItem(split, to: .section(spaceID: f.home, section: .unpinned), index: 0))
        XCTAssertEqual(f.members, ["Docs"])
        XCTAssertEqual(f.today.first, "[News|Wiki]")
        XCTAssertNil(f.store.tabGroupID(holding: split))
        XCTAssertNil(f.store.tabGroupID(holding: f["News"]))
        XCTAssertEqual(f.store.parent(of: split), .section(spaceID: f.home, section: .unpinned))
        // Remove from Group: the row just below the group's.
        XCTAssertTrue(f.store.moveItem(split, to: .tabGroup(f.group), index: 0))
        XCTAssertTrue(f.store.removeTabFromGroup(split))
        let today = f.store.content(for: f.home).today
        let groupIndex = try XCTUnwrap(today.firstIndex { $0.id == f.row })
        XCTAssertEqual(today[groupIndex + 1].id, split)
        // Into Pinned: its panes are pinned tabs, as any split's there.
        XCTAssertTrue(f.store.moveItem(split, to: .tabGroup(f.group), index: 0))
        XCTAssertTrue(f.store.moveItem(split, to: .section(spaceID: f.home, section: .pinned), index: 0))
        XCTAssertEqual(f.store.split(withID: split)?.tabs.map(\.kind), [.pinned, .pinned])
        assertSound(f.store)
    }

    func testASplitMovesToAnotherGroupWhole_splitMovesBetweenGroups() throws {
        let f = try makeFixture()
        let second = try XCTUnwrap(f.store.createTabGroup(name: "Other", in: f.home, containing: [f["Maps"]]))
        let split = f.theSplit.id
        XCTAssertEqual(f.store.tabGroupsAccepting(split).map(\.id), [second.groupID])
        XCTAssertTrue(f.store.moveItem(split, to: .tabGroup(second.groupID), index: 0))
        XCTAssertEqual(f.members, ["Docs"])
        XCTAssertEqual(f.store.tabGroup(withID: second.groupID)?.tabs.map(\.title), ["News", "Wiki", "Maps"])
        XCTAssertEqual(f.store.tabGroupID(holding: f["Wiki"]), second.groupID)
        assertSound(f.store)
    }

    /// Favorites hold plain tabs; a tab group's row stays out of a group; a split goes into a folder
    /// and leaves the group.
    func testWhereAGroupsSplitCanGo() throws {
        let f = try makeFixture()
        let split = f.theSplit.id
        XCTAssertFalse(f.store.moveItem(split, to: .favorites(nil), index: 0))
        XCTAssertFalse(f.store.moveItem(f.row, to: .tabGroup(f.group), index: 0), "no group inside a group")
        let folder = try XCTUnwrap(f.store.createFolder(title: "Folder", in: f.home))
        XCTAssertTrue(f.store.moveItem(split, to: .folder(folder.id), index: 0))
        XCTAssertEqual(f.members, ["Docs"])
        XCTAssertEqual(f.store.parent(of: split), .folder(folder.id))
    }

    // MARK: Making a split inside a group (owner, 2026-12-03, decision 3)

    func testATabDroppedOnAGroupsTabMakesASplitThereAndJoinsTheGroup_dropOnGroupTabMakesSplitInGroup() throws {
        let f = try makeFixture(grouped: ["Docs", "News"], split: [])
        XCTAssertTrue(f.store.canCombineIntoSplit(f["Mail"], onto: f["News"]))
        guard case .combined(let splitID) = f.store.combineIntoSplit(f["Mail"], onto: f["News"]) else { return XCTFail("refused") }
        XCTAssertEqual(f.members, ["Docs", "[News|Mail]"], "at the target's place")
        XCTAssertEqual(f.store.tabGroupID(holding: f["Mail"]), f.group, "the dropped tab joined the group as a pane")
        XCTAssertEqual(f.store.tabGroupID(holding: splitID), f.group)
        XCTAssertFalse(f.today.contains("Mail"))
        XCTAssertEqual(f.store.selectedItemID, splitID)
        // Two of the group's own tabs.
        let g = try makeFixture(grouped: ["Docs", "News"], split: [])
        guard case .combined = g.store.combineIntoSplit(g["Docs"], onto: g["News"]) else { return XCTFail("refused") }
        XCTAssertEqual(g.members, ["[News|Docs]"])
        assertSound(f.store)
        assertSound(g.store)
    }

    /// Add Split View and Open in Split View with a group's tabs: the split is made in the group.
    func testASplitOfTwoOfTheGroupsTabsIsMadeInTheGroup() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki"], split: [])
        XCTAssertTrue(f.store.canSplit(selection: [f["Docs"], f["Wiki"]]))
        let split = try XCTUnwrap(f.store.split(selection: [f["Docs"], f["Wiki"]]))
        XCTAssertEqual(f.members, ["[Docs|Wiki]", "News"])
        XCTAssertEqual(f.store.tabGroupID(holding: split.id), f.group)
        // The page's edge: the dropped tab is the first pane.
        let made = try XCTUnwrap(f.store.splitTab(f["News"], onto: f["Docs"], edge: .leading))
        XCTAssertEqual(f.members, ["[News|Docs|Wiki]"])
        XCTAssertEqual(made.focusTabID, f["News"])
        assertSound(f.store)
    }

    func testATabDroppedOnAGroupsSplitAddsAPaneUpToFour_dropOnGroupSplitAddsPane() throws {
        let f = try makeFixture()
        let split = f.theSplit.id
        XCTAssertEqual(f.store.combineIntoSplit(f["Mail"], onto: split), .combined(split))
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki|Mail]"])
        XCTAssertEqual(f.store.tabGroupID(holding: f["Mail"]), f.group)
        XCTAssertEqual(f.store.combineIntoSplit(f["Docs"], onto: split), .combined(split), "one of the group's own tabs")
        XCTAssertEqual(f.members, ["[News|Wiki|Mail|Docs]"])
        XCTAssertEqual(f.store.combineIntoSplit(f["Maps"], onto: split), .full)
        XCTAssertNil(f.store.tabGroupID(holding: f["Maps"]), "a full split takes nothing, and the tab stays where it was")
        // Add to Split View ▸ on a group's tab lists the group's own splits with room.
        let g = try makeFixture(grouped: ["Docs", "News", "Wiki"], split: ["News", "Wiki"])
        _ = try XCTUnwrap(g.store.createSplit(tabIDs: [g["Maps"], g["Chat"]], orientation: .horizontal, in: g.home))
        XCTAssertEqual(g.store.splitsAccepting([g["Docs"]]).map(\.id), [g.theSplit.id], "not the section's split")
        XCTAssertFalse(g.store.splitsAccepting([g["Mail"]]).contains { $0.id == g.theSplit.id }, "a section's tab is offered the section's splits")
        assertSound(f.store)
    }

    /// A tab of another group leaves its group by a move first; a group's tab joins no split outside its group.
    func testATabOfAnotherGroupDoesNotJoinByADrop() throws {
        let f = try makeFixture()
        let second = try XCTUnwrap(f.store.createTabGroup(name: "Other", in: f.home, containing: [f["Maps"]]))
        XCTAssertFalse(f.store.canCombineIntoSplit(f["Maps"], onto: f["Docs"]))
        XCTAssertFalse(f.store.canCombineIntoSplit(f["Maps"], onto: f.theSplit.id))
        XCTAssertFalse(f.store.canCombineIntoSplit(f["Docs"], onto: f["Mail"]), "nor a group's tab onto a section's")
        XCTAssertEqual(f.store.combineIntoSplit(f["Maps"], onto: f["Docs"]), .refused)
        XCTAssertEqual(f.store.tabGroupID(holding: f["Maps"]), second.groupID)
    }

    // MARK: A pane closes, or the split ends, inside a group

    func testClosingAPaneOfThreeLeavesASplitOfTwo_closingPaneOfThreeKeepsSplit() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: ["News", "Wiki", "Maps"])
        let split = f.theSplit.id
        f.store.closeTab(f["Wiki"])
        XCTAssertEqual(f.members, ["Docs", "[News|Maps]"])
        XCTAssertEqual(f.flat.count, 3, "the group has one tab fewer")
        XCTAssertEqual(f.store.split(withID: split)?.tabs.count, 2)
        assertSound(f.store)
    }

    func testClosingAPaneOfTwoLeavesAPlainTabAtTheSplitsPlace_closingPaneOfTwoLeavesTabInPlace() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: ["News", "Wiki"])
        let split = f.theSplit.id
        f.store.selectSplit(split)
        f.store.closeTab(f["News"])
        XCTAssertEqual(f.members, ["Docs", "Wiki", "Maps"], "at the split's place")
        XCTAssertNil(f.store.split(withID: split))
        XCTAssertEqual(f.store.parent(of: f["Wiki"]), .tabGroup(f.group))
        XCTAssertEqual(f.store.selectedItemID, f["Wiki"], "the pane left takes the selection")
        assertSound(f.store)
    }

    func testSeparatePageKeepsThePaneInTheGroupBelowTheSplit_separateKeepsPaneInGroup() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps", "Chat"], split: ["News", "Wiki", "Maps"])
        let split = f.theSplit.id
        XCTAssertTrue(f.store.removeTabFromSplit(splitID: split, tabID: f["News"]))
        XCTAssertEqual(f.members, ["Docs", "[Wiki|Maps]", "News", "Chat"])
        XCTAssertEqual(f.store.tabGroupID(holding: f["News"]), f.group, "it stays in the group")
        // From a split of two: both are plain tabs of the group, at its place.
        XCTAssertTrue(f.store.removeTabFromSplit(splitID: split, tabID: f["Wiki"]))
        XCTAssertEqual(f.members, ["Docs", "Wiki", "Maps", "News", "Chat"])
        assertSound(f.store)
    }

    func testSeparateAllPutsThePanesAtTheSplitsPlaceInOrder_separateAllInPlace() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps", "Chat"], split: ["News", "Wiki", "Maps"])
        let split = f.theSplit.id
        f.store.selectSplit(split)
        XCTAssertTrue(f.store.unsplit(split))
        XCTAssertEqual(f.members, ["Docs", "News", "Wiki", "Maps", "Chat"])
        XCTAssertEqual(f.store.selectedItemID, f["News"])
        XCTAssertNil(f.store.split(withID: split))
        assertSound(f.store)
    }

    func testCloseSplitViewClosesEveryPane_closeSplitArchivesPanes() throws {
        let f = try makeFixture()
        let split = f.theSplit.id
        f.store.selectSplit(split)
        f.store.closeSplit(split)
        XCTAssertEqual(f.members, ["Docs"])
        XCTAssertNil(f.store.tab(withID: f["News"]))
        XCTAssertNil(f.store.tab(withID: f["Wiki"]))
        XCTAssertNotEqual(f.store.selectedItemID, split)
        XCTAssertEqual(f.store.closedTabStack.records.last?.split?.id, split, "⇧⌘T brings it back")
        assertSound(f.store)
    }

    func testReopenReturnsAPaneToItsSplitOrToTheGroup_reopenPaneToSplitOrGroup() throws {
        // The split still exists and has room.
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: ["News", "Wiki", "Maps"])
        f.store.closeTab(f["Wiki"])
        let back = try XCTUnwrap(f.store.reopenMostRecentClosedTab())
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki|Maps]"])
        XCTAssertEqual(f.store.tab(withID: back.id)?.kind, .today)
        XCTAssertEqual(f.store.selectedItemID, f.theSplit.id)
        // The split is gone: back into the group, at its old place.
        let g = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: ["News", "Wiki"])
        g.store.closeTab(g["Wiki"])
        XCTAssertEqual(g.members, ["Docs", "News", "Maps"])
        let reopened = try XCTUnwrap(g.store.reopenMostRecentClosedTab())
        XCTAssertEqual(g.members, ["Docs", "News", "Wiki", "Maps"])
        XCTAssertEqual(g.store.tabGroupID(holding: reopened.id), g.group)
        // The split is full again: back into the group.
        let h = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps", "Chat"], split: ["News", "Wiki", "Maps", "Chat"])
        h.store.closeTab(h["Chat"])
        XCTAssertEqual(h.store.combineIntoSplit(h["Docs"], onto: h.theSplit.id), .combined(h.theSplit.id))
        let again = try XCTUnwrap(h.store.reopenMostRecentClosedTab())
        XCTAssertEqual(h.members.first, "[News|Wiki|Maps|Docs]")
        XCTAssertEqual(h.store.parent(of: again.id), .tabGroup(h.group))
        // The group is gone: back in the section.
        let k = try makeFixture(grouped: ["Docs", "News", "Wiki"], split: ["News", "Wiki"])
        k.store.closeTab(k["Wiki"])
        k.store.ungroupTabGroup(k.group)
        let orphan = try XCTUnwrap(k.store.reopenMostRecentClosedTab())
        XCTAssertNil(k.store.tabGroupID(holding: orphan.id))
        XCTAssertNotNil(k.store.spaceContaining(tabID: orphan.id))
        for store in [f.store, g.store, h.store, k.store] { assertSound(store) }
    }

    func testReopenReturnsAClosedSplitToTheGroupAtItsPlace_reopenSplitToGroup() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: ["News", "Wiki"])
        let old = f.theSplit
        f.store.closeSplit(old.id)
        XCTAssertEqual(f.members, ["Docs", "Maps"])
        _ = try XCTUnwrap(f.store.reopenMostRecentClosedTab())
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki]", "Maps"])
        let new = f.theSplit
        XCTAssertNotEqual(new.id, old.id)
        XCTAssertTrue(Set(new.tabs.map(\.id)).isDisjoint(with: old.tabs.map(\.id)), "new tab ids, as a reopened split has")
        XCTAssertEqual(new.orientation, old.orientation)
        XCTAssertEqual(f.store.selectedItemID, new.id)
        // With the group gone it comes back in the section.
        let g = try makeFixture()
        g.store.closeSplit(g.theSplit.id)
        g.store.ungroupTabGroup(g.group)
        _ = try XCTUnwrap(g.store.reopenMostRecentClosedTab())
        XCTAssertTrue(g.today.contains("[News|Wiki]"))
        assertSound(f.store)
        assertSound(g.store)
    }

    // MARK: The last member counts tabs, not rows

    func testClosingOnePaneOfTheOnlySplitAsksNothing_closingOnePaneOfOnlySplitAsksNothing() throws {
        let f = try makeFixture(grouped: ["News", "Wiki"], split: ["News", "Wiki"])
        XCTAssertEqual(f.members, ["[News|Wiki]"])
        XCTAssertTrue(f.store.tabGroupsEmptied(byTaking: [f["News"]]).isEmpty, "one tab is left")
        XCTAssertEqual(f.store.tabGroupsEmptied(byTaking: [f["News"], f["Wiki"]]).map(\.id), [f.group])
    }

    func testCloseSplitViewOnTheOnlyMemberAsks_closingOnlySplitAsks() throws {
        let f = try makeFixture(grouped: ["News", "Wiki"], split: ["News", "Wiki"])
        let before = f.store.makeSnapshot().tabGroups
        XCTAssertEqual(f.store.tabGroupsEmptied(byTaking: [f.theSplit.id]).map(\.id), [f.group], "a split's id is all of its panes")
        // Asking changes nothing: Cancel leaves the split and the group as they were.
        XCTAssertEqual(f.store.makeSnapshot().tabGroups, before)
        // With another tab in the group there is no question.
        let g = try makeFixture()
        XCTAssertTrue(g.store.tabGroupsEmptied(byTaking: [g.theSplit.id]).isEmpty)
    }

    func testDraggingTheOnlyMemberOutAsks_removingOnlySplitAsks() throws {
        let f = try makeFixture(grouped: ["News", "Wiki"], split: ["News", "Wiki"])
        let split = f.theSplit.id
        let section = SidebarStore.ItemParent.section(spaceID: f.home, section: .unpinned)
        XCTAssertEqual(f.store.tabGroupsEmptied(byTaking: [split], to: section).map(\.id), [f.group])
        XCTAssertTrue(f.store.tabGroupsEmptied(byTaking: [split], to: .tabGroup(f.group)).isEmpty, "a reorder inside the group takes nothing out")
    }

    // MARK: Open and closed

    func testClosingAGroupWithItsSplitSelectedLeavesTheSpaceBlank_closingGroupDeselectsSplit() throws {
        let f = try makeFixture()
        let split = f.theSplit.id
        f.store.selectSplit(split)
        f.store.setTabGroupExpanded(f.row, false)
        XCTAssertNil(f.store.selectedItemID, "the windows on that space show the blank page")
        XCTAssertNotNil(f.store.tab(withID: f["News"]), "the panes keep their pages")
        XCTAssertNotNil(f.store.split(withID: split))
        // A remembered selection of another space is forgotten too.
        let g = try makeFixture()
        _ = try g.store.addTabGroup(g.group, to: g.work).get()
        let workRow = try XCTUnwrap(g.store.tabGroupReference(ofGroup: g.group, in: g.work))
        g.store.selectSpace(g.work)
        g.store.selectSplit(g.theSplit.id)
        g.store.selectSpace(g.home)
        g.store.setTabGroupExpanded(workRow.id, false)
        g.store.selectSpace(g.work)
        XCTAssertNil(g.store.selectedItemID)
    }

    func testOpeningTheGroupSelectsNothing_openingGroupSelectsNothing() throws {
        let f = try makeFixture()
        f.store.selectSplit(f.theSplit.id)
        f.store.setTabGroupExpanded(f.row, false)
        f.store.setTabGroupExpanded(f.row, true)
        XCTAssertNil(f.store.selectedItemID)
    }

    func testChoosingAPaneOpensTheGroupAndFocusesThePane_choosingPaneOpensGroup() throws {
        let f = try makeFixture()
        f.store.selectTab(f["Mail"])
        f.store.setTabGroupExpanded(f.row, false)
        XCTAssertTrue(f.store.focusTab(f["Wiki"]))
        XCTAssertTrue(f.store.isTabGroupExpanded(f.row))
        XCTAssertEqual(f.store.selectedItemID, f.theSplit.id)
        XCTAssertEqual(f.theSplit.focusTabID, f["Wiki"])
        // From another space that does not show the group.
        f.store.setTabGroupExpanded(f.row, false)
        f.store.selectSpace(f.work)
        XCTAssertTrue(f.store.focusTab(f["News"]))
        XCTAssertEqual(f.store.activeSpaceID, f.home)
        XCTAssertTrue(f.store.isTabGroupExpanded(f.row))
        XCTAssertEqual(f.store.selectedTabID, f["News"])
    }

    func testAClosedGroupHidesItsSplitAndEachPane_closedGroupHidesSplitAndPanes() throws {
        let f = try makeFixture()
        XCTAssertFalse(f.store.isInClosedTabGroup(f.theSplit.id))
        f.store.setTabGroupExpanded(f.row, false)
        XCTAssertTrue(f.store.isInClosedTabGroup(f.theSplit.id))
        XCTAssertTrue(f.store.isInClosedTabGroup(f["News"]))
        XCTAssertTrue(f.store.isInClosedTabGroup(f["Wiki"]))
        XCTAssertTrue(f.store.isInClosedTabGroup(f["Docs"]))
        XCTAssertFalse(f.store.isInClosedTabGroup(f["Mail"]))
    }

    func testNextAndPreviousTabPassAClosedGroupsSplit_tabKeysPassClosedGroupSplit() throws {
        let f = try makeFixture()
        let split = f.theSplit.id
        f.store.selectTab(f["Mail"])
        var seen: [UUID] = []
        for _ in 0 ..< 6 {
            f.store.selectNextTab()
            seen.append(f.store.selectedItemID!)
        }
        XCTAssertTrue(seen.contains(split), "open: the split is one stop")
        XCTAssertFalse(seen.contains(f["News"]), "a pane is not a stop")
        f.store.selectTab(f["Mail"])
        f.store.setTabGroupExpanded(f.row, false)
        seen = []
        for _ in 0 ..< 6 {
            f.store.selectNextTab()
            seen.append(f.store.selectedItemID!)
        }
        XCTAssertFalse(seen.contains(split))
        XCTAssertFalse(seen.contains(f["Docs"]))
    }

    // MARK: Another space, pinning, a profile change

    func testASecondSpaceShowsTheSameSplit_secondSpaceShowsSameSplit() throws {
        let f = try makeFixture()
        let row = try f.store.addTabGroup(f.group, to: f.work).get()
        let shown = try XCTUnwrap(f.store.tabGroupReference(withID: row.id)?.group.splits.first)
        XCTAssertEqual(shown, f.theSplit, "the same split, pane ids and all")
        // An edit made in one space is in the other.
        f.store.changeSplitOrientation(splitID: shown.id, orientation: .vertical)
        XCTAssertEqual(f.store.tabGroupReference(withID: f.row)?.group.splits.first?.orientation, .vertical)
        XCTAssertEqual(f.store.tabGroupReference(withID: row.id)?.group.splits.first?.orientation, .vertical)
        // Which split is selected is each space's own.
        f.store.selectSplit(shown.id)
        f.store.selectSpace(f.work)
        XCTAssertNotEqual(f.store.selectedItemID, shown.id)
        XCTAssertTrue(f.store.displayEntries(in: f.work).contains { $0.id == shown.id })
    }

    func testPinningTheGroupsRowKeepsTheSplitAndItsTodayKindPanes_pinningGroupKeepsSplit() throws {
        let f = try makeFixture()
        let split = f.theSplit
        XCTAssertTrue(f.store.moveItem(f.row, to: .section(spaceID: f.home, section: .pinned), index: 0))
        XCTAssertEqual(f.theSplit, split)
        XCTAssertEqual(f.theSplit.tabs.map(\.kind), [.today, .today])
        XCTAssertTrue(f.store.moveItem(f.row, to: .section(spaceID: f.home, section: .unpinned), index: 0))
        XCTAssertEqual(f.theSplit, split)
    }

    func testASpaceChangingProfileCopiesTheGroupWithItsSplit_profileChangeCopiesSplit() throws {
        let f = try makeFixture()
        _ = try f.store.addTabGroup(f.group, to: f.work).get()
        let other = f.store.addProfile(name: "Other", createInitialSpace: false)
        let original = f.theSplit
        XCTAssertNil(f.store.changeProfile(ofSpace: f.work, to: other.id))
        XCTAssertEqual(f.theSplit, original, "Home keeps the group and its split")
        let copy = try XCTUnwrap(SidebarTree.tabGroups(f.store.content(for: f.work).today).first?.group)
        XCTAssertNotEqual(copy.id, f.group)
        XCTAssertEqual(copy.profileID, other.id)
        let split = try XCTUnwrap(copy.splits.first)
        XCTAssertNotEqual(split.id, original.id)
        XCTAssertEqual(split.tabs.map(\.url), original.tabs.map(\.url))
        XCTAssertTrue(Set(split.tabs.map(\.id)).isDisjoint(with: original.tabs.map(\.id)), "pane ids mapped to the copy's own tabs")
        XCTAssertEqual(Set(split.widthFactors.keys), Set(split.tabs.map(\.id)))
        XCTAssertTrue(split.tabs.contains { $0.id == split.focusTabID })
        XCTAssertEqual(copy.members.count, f.model.members.count)
        XCTAssertTrue(split.tabs.allSatisfy { f.store.profileID(ofTab: $0.id) == other.id })
        assertSound(f.store)
        // A group only this space shows goes with it, split and all.
        let g = try makeFixture()
        let second = g.store.addProfile(name: "Second", createInitialSpace: true)
        let split2 = g.theSplit
        XCTAssertNil(g.store.changeProfile(ofSpace: g.home, to: second.id))
        XCTAssertEqual(g.model.profileID, second.id)
        XCTAssertEqual(g.theSplit, split2)
    }

    // MARK: Archive

    func testAutoArchiveAndClearLeaveAGroupsPanes_autoArchiveSkipsPanes() throws {
        let f = try makeFixture()
        f.store.selectTab(f["Mail"])
        f.store.setAutoArchiveThreshold(.twelveHours, for: f.store.activeProfileID)
        f.store.now = { [day] in day.addingTimeInterval(40 * 24 * 3600) }
        let archived = f.store.autoArchiveIdleTodayTabs()
        XCTAssertFalse(archived.contains(f["News"]))
        XCTAssertFalse(archived.contains(f["Wiki"]))
        XCTAssertFalse(archived.contains(f["Docs"]))
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki]"])
        let cleared = f.store.clearTodayTabs(in: f.home)
        XCTAssertTrue(Set(cleared).isDisjoint(with: [f["Docs"], f["News"], f["Wiki"]]))
        XCTAssertEqual(f.members, ["Docs", "[News|Wiki]"])
        XCTAssertFalse(f.store.canKeepFromAutoArchive(f["News"]), "the option is for a plain Today tab")
    }

    // MARK: The rules, whichever way a split comes in

    func testABadSplitIsRepaired_normalizedRepairsBadSplits() throws {
        func tab(_ title: String, _ rank: String) -> Tab { Tab(kind: .pinned, title: title, url: url("\(title).test"), sortRank: rank) }
        let a = tab("a", "b"), b = tab("b", "c"), c = tab("c", "d"), d = tab("d", "e")
        // One pane: no split.
        var one = SplitViewItem(orientation: .horizontal, tabs: [a, b], sortRank: "b")
        one.tabs = [a]
        XCTAssertEqual(TabGroup.normalized(members: [.split(one), .tab(b)]).map(\.id), [a.id, b.id])
        // A repeated pane.
        var repeated = SplitViewItem(orientation: .horizontal, tabs: [a, b], sortRank: "b")
        repeated.tabs = [a, a, b]
        let fixed = TabGroup.normalized(members: [.split(repeated)])
        XCTAssertEqual(fixed.flatMap(\.tabs).map(\.id), [a.id, b.id])
        // A pane in two splits: the first keeps it, and the second, left with one, is no split.
        let first = SplitViewItem(orientation: .horizontal, tabs: [a, b], sortRank: "b")
        let second = SplitViewItem(orientation: .horizontal, tabs: [b, c], sortRank: "d")
        let both = TabGroup.normalized(members: [.split(first), .split(second)])
        XCTAssertEqual(both.map(\.id), [first.id, c.id])
        // A tab that is also a plain member: in the group once.
        let twice = TabGroup.normalized(members: [.tab(a), .split(first), .tab(d)])
        XCTAssertEqual(twice.flatMap(\.tabs).map(\.id), [a.id, b.id, d.id])
        XCTAssertTrue(twice.allSatisfy { if case .split = $0 { false } else { true } })
        // Five panes: plain tabs.
        var five = SplitViewItem(orientation: .horizontal, tabs: [a, b, c, d], sortRank: "b")
        five.tabs.append(tab("e", "f"))
        XCTAssertEqual(TabGroup.normalized(members: [.split(five)]).count, 5)
        // What is kept: Today-kind panes, no remembered places, a focus that is a pane, a width each.
        var kept = SplitViewItem(orientation: .vertical, tabs: [a, b, c], memberPlacements: [a.id: .today(spaceID: UUID(), index: 0)], sortRank: "b")
        kept.tabs.removeLast()
        kept.focusTabID = c.id
        guard case .split(let split)? = TabGroup.normalized(members: [.split(kept)]).first else { return XCTFail("no split") }
        XCTAssertEqual(split.tabs.map(\.kind), [.today, .today])
        XCTAssertEqual(split.memberPlacements, [:])
        XCTAssertEqual(split.focusTabID, a.id)
        XCTAssertEqual(Set(split.widthFactors.keys), [a.id, b.id])
        XCTAssertEqual(split.widthFactors.values.reduce(0, +), 1, accuracy: 1e-9)
        // Pane ranks: after the split's own and before the next member's, so the flat list sorts as shown.
        let unranked = SplitViewItem(orientation: .horizontal, tabs: [tab("x", "z"), tab("y", "a")], sortRank: "c")
        let ranked = TabGroup.normalized(members: [.tab(tab("p", "b")), .split(unranked), .tab(tab("q", "d"))]).flatMap(\.tabs)
        XCTAssertEqual(ranked.map(\.title), ["p", "x", "y", "q"])
        XCTAssertEqual(ranked.map(\.sortRank), ranked.map(\.sortRank).sorted())
        XCTAssertEqual(Set(ranked.map(\.sortRank)).count, 4)
        // No room between two members: the whole list is ranked again, in order.
        let tight = SplitViewItem(orientation: .horizontal, tabs: [tab("x", "c"), tab("y", "c")], sortRank: "c")
        let spread = TabGroup.normalized(members: [.split(tight), .tab(tab("q", "c0"))]).flatMap(\.tabs)
        XCTAssertEqual(spread.map(\.title), ["x", "y", "q"])
        XCTAssertEqual(spread.map(\.sortRank), spread.map(\.sortRank).sorted())
        XCTAssertEqual(Set(spread.map(\.sortRank)).count, 3)
    }

    // MARK: Ungroup and Delete Group

    func testUngroupLeavesTheSplitWholeInTheSection_ungroupKeepsSplit() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: ["News", "Wiki"])
        let split = f.theSplit.id
        let before = f.today
        let index = try XCTUnwrap(before.firstIndex(of: "<Trip>"))
        f.store.selectSplit(split)
        XCTAssertEqual(f.store.ungroupTabGroup(f.group).map(Set.init), Set([f["Docs"], f["News"], f["Wiki"], f["Maps"]]))
        XCTAssertEqual(Array(f.today[index ..< index + 3]), ["Docs", "[News|Wiki]", "Maps"])
        XCTAssertNil(f.store.tabGroup(withID: f.group))
        XCTAssertEqual(f.store.parent(of: split), .section(spaceID: f.home, section: .unpinned))
        XCTAssertEqual(f.store.selectedItemID, split, "the split on screen stays on screen")
        XCTAssertNotNil(f.store.makeSnapshot().splitsByID[split], "an ordinary split row of the section")
        // In Pinned its panes are pinned tabs.
        let g = try makeFixture()
        XCTAssertTrue(g.store.moveItem(g.row, to: .section(spaceID: g.home, section: .pinned), index: 0))
        let pinned = g.theSplit.id
        g.store.ungroupTabGroup(g.group)
        XCTAssertEqual(g.store.split(withID: pinned)?.tabs.map(\.kind), [.pinned, .pinned])
    }

    func testDeleteGroupArchivesThePanes_deleteGroupArchivesPanes() throws {
        let f = try makeFixture()
        let split = f.theSplit.id
        f.store.selectSplit(split)
        XCTAssertEqual(Set(f.store.deleteTabGroup(f.group)), [f["Docs"], f["News"], f["Wiki"]])
        XCTAssertTrue(Set(f.store.archivedTabs.map(\.id)).isSuperset(of: [f["Docs"], f["News"], f["Wiki"]]))
        XCTAssertNil(f.store.split(withID: split))
        XCTAssertNotEqual(f.store.selectedItemID, split)
    }

    // MARK: Several rows

    func testSeveralRowsDroppedOnAGroupGoRowByRow_multiDropTakesWhatCanGo() throws {
        let f = try makeFixture(grouped: ["Docs"], split: [])
        let split = try XCTUnwrap(f.store.createSplit(tabIDs: [f["News"], f["Wiki"]], orientation: .horizontal, in: f.home))
        let folder = try XCTUnwrap(f.store.createFolder(title: "Folder", in: f.home))
        let rows = [f["Mail"], split.id, folder.id]
        XCTAssertTrue(f.store.canDropEntries(rows, intoTabGroup: f.group))
        XCTAssertEqual(f.store.entriesThatCanGo(rows, into: .tabGroup(f.group)), [f["Mail"], split.id], "a folder stays where it was")
        XCTAssertEqual(f.store.moveEntries(rows, appendingTo: .tabGroup(f.group)), [f["Mail"], split.id])
        XCTAssertEqual(f.members, ["Docs", "Mail", "[News|Wiki]"])
        XCTAssertNotNil(f.store.folder(withID: folder.id))
        XCTAssertFalse(f.store.canDropEntries([folder.id], intoTabGroup: f.group))
        // Beside a member.
        XCTAssertEqual(f.store.moveEntries([f["Maps"], f["Chat"]], relativeTo: split.id, after: false), [f["Maps"], f["Chat"]])
        XCTAssertEqual(f.members, ["Docs", "Mail", "Maps", "Chat", "[News|Wiki]"])
        assertSound(f.store)
    }

    func testSeveralTabsDroppedOnAGroupsTabStackIntoOneSplit_multiDropStacksInGroup() throws {
        let f = try makeFixture(grouped: ["Docs", "News"], split: [])
        XCTAssertTrue(f.store.canStackEntries([f["Mail"], f["Wiki"]], onto: f["Docs"]))
        let split = try XCTUnwrap(f.store.stackEntries([f["Mail"], f["Wiki"]], onto: f["Docs"]))
        XCTAssertEqual(f.members, ["[Docs|Mail|Wiki]", "News"])
        XCTAssertEqual(f.store.tabGroupID(holding: f["Wiki"]), f.group)
        // Four at most: all or none.
        XCTAssertFalse(f.store.canStackEntries([f["Maps"], f["Chat"]], onto: split))
        XCTAssertNil(f.store.stackEntries([f["Maps"], f["Chat"]], onto: split))
        XCTAssertTrue(f.store.canStackEntries([f["Maps"]] + [f["News"]], onto: split) == false, "two more would make five")
        XCTAssertEqual(f.members, ["[Docs|Mail|Wiki]", "News"])
        assertSound(f.store)
    }

    // MARK: Security conditions (PRE-splits-in-tab-groups, ruling of 2026-12-03)

    /// Both panes use `profileID(ofTab:)`: a group's pane is in the group's profile whichever space is
    /// on screen, another profile's included, and when no space shows the group.
    func testAGroupsPaneIsInTheGroupsProfileWhateverSpaceIsOnScreen() throws {
        let f = try makeFixture()
        let home = f.store.activeProfileID
        let other = f.store.addProfile(name: "Other")
        let otherSpace = try XCTUnwrap(f.store.spaces(in: other.id).first).id
        f.store.selectSpace(otherSpace)
        XCTAssertEqual(f.store.activeProfileID, other.id)
        for id in [f["Docs"], f["News"], f["Wiki"]] { XCTAssertEqual(f.store.profileID(ofTab: id), home) }
        // The group cannot be shown in another profile's space at all.
        XCTAssertEqual(f.store.addTabGroup(f.group, to: otherSpace), .failure(.otherProfile))
        // No space shows it: still the group's profile, not the active one.
        XCTAssertTrue(f.store.removeTabGroupReference(f.row))
        XCTAssertTrue(f.store.spaces(showingTabGroup: f.group).isEmpty)
        for id in [f["Docs"], f["News"], f["Wiki"]] { XCTAssertEqual(f.store.profileID(ofTab: id), home) }
        XCTAssertEqual(f.theSplit.tabs.map(\.title), ["News", "Wiki"], "the split is kept while no space shows the group")
    }

    /// Never a split across profiles: another profile's tab is refused by every way into a group's
    /// split, and into a split made on a group's tab.
    func testAnotherProfilesTabNeverBecomesAPaneOfAGroupsSplit() throws {
        let f = try makeFixture()
        let other = f.store.addProfile(name: "Other")
        let otherSpace = try XCTUnwrap(f.store.spaces(in: other.id).first).id
        let foreign = f.store.addTab(kind: .today, title: "Foreign", url: url("foreign.test"), in: otherSpace).id
        assertNoWayIn(foreign, f)
        XCTAssertNotNil(f.store.tab(withID: foreign), "it stays where it was")
        XCTAssertEqual(f.store.spaceContaining(tabID: foreign), otherSpace)
        // The same from the other profile's own space on screen.
        f.store.selectSpace(otherSpace)
        assertNoWayIn(foreign, f)
    }

    /// No private tab can be a pane of a group's split. A private window's tabs are not rows of the
    /// store, so a private tab's id is one the store does not hold: every way in refuses it.
    func testAPrivateTabNeverBecomesAPaneOfAGroupsSplit() throws {
        let f = try makeFixture()
        let privateTab = UUID()
        assertNoWayIn(privateTab, f)
        XCTAssertFalse(f.store.canMove(privateTab, intoTabGroup: f.group))
        XCTAssertFalse(f.store.moveItem(privateTab, to: .tabGroup(f.group), index: 0))
        XCTAssertFalse(f.store.moveItem(privateTab, relativeTo: f.theSplit.id, after: true))
        XCTAssertFalse(f.store.canDropEntries([privateTab], intoTabGroup: f.group))
        XCTAssertNil(f.store.tab(withID: privateTab))
        // Nor a split of ids the store does not hold.
        let ghost = SplitViewItem(orientation: .horizontal, tabs: [
            Tab(kind: .today, title: "P1", url: url("p1.test")), Tab(kind: .today, title: "P2", url: url("p2.test")),
        ])
        XCTAssertFalse(f.store.canPlace(.split(ghost), in: .tabGroup(f.group)))
    }

    private func assertNoWayIn(_ outsider: UUID, _ f: Fixture, file: StaticString = #filePath, line: UInt = #line) {
        let store = f.store, before = store.makeSnapshot()
        let split = f.theSplit.id
        XCTAssertFalse(store.canCombineIntoSplit(outsider, onto: f["Docs"]), file: file, line: line)
        XCTAssertFalse(store.canCombineIntoSplit(outsider, onto: split), file: file, line: line)
        XCTAssertEqual(store.combineIntoSplit(outsider, onto: f["Docs"]), .refused, file: file, line: line)
        XCTAssertEqual(store.combineIntoSplit(outsider, onto: split), .refused, file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, with: f["Docs"]), file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, with: f["News"]), file: file, line: line)
        XCTAssertFalse(store.canSplit(outsider, onto: f["Docs"]), file: file, line: line)
        XCTAssertFalse(store.canSplit(outsider, onto: f["News"]), file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, onto: f["Docs"], edge: .trailing), file: file, line: line)
        XCTAssertNil(store.splitTab(outsider, onto: f["News"], edge: .top), file: file, line: line)
        XCTAssertFalse(store.canAdd([outsider], toSplit: split), file: file, line: line)
        XCTAssertFalse(store.addTabs([outsider], toSplit: split), file: file, line: line)
        XCTAssertFalse(store.addTabToSplit(splitID: split, tabID: outsider), file: file, line: line)
        XCTAssertFalse(store.canStackEntries([outsider, f["Mail"]], onto: f["Docs"]), file: file, line: line)
        XCTAssertNil(store.stackEntries([outsider, f["Mail"]], onto: f["Docs"]), file: file, line: line)
        XCTAssertFalse(store.canSplit(selection: [f["Docs"], outsider]), file: file, line: line)
        XCTAssertNil(store.split(selection: [f["Docs"], outsider]), file: file, line: line)
        XCTAssertNil(store.createSplit(tabIDs: [f["Docs"], outsider], orientation: .horizontal), file: file, line: line)
        XCTAssertNil(store.createSplit(tabIDs: [outsider, f["Docs"]], orientation: .horizontal), file: file, line: line)
        XCTAssertFalse(store.moveItem(outsider, to: .tabGroup(f.group), index: 0), file: file, line: line)
        XCTAssertEqual(store.makeSnapshot().tabGroups, before.tabGroups, file: file, line: line)
        XCTAssertEqual(store.makeSnapshot().splitsByID, before.splitsByID, file: file, line: line)
        assertSound(store, file: file, line: line)
    }

    // MARK: What is written

    /// A change to a group's split is journalled as the group's: no new case, and no entry names the split.
    func testAChangeToAGroupsSplitJournalsTheGroup() throws {
        let f = try makeFixture(grouped: ["Docs", "News", "Wiki", "Maps"], split: [])
        func entries(_ body: () -> Void) -> [SidebarJournalEntry] {
            let from = f.store.mutationJournal.snapshotTail().tail.last?.sequence ?? 0
            body()
            return f.store.mutationJournal.snapshotTail().tail.filter { $0.sequence > from }
        }
        func namesTheGroupOnly(_ entries: [SidebarJournalEntry], _ what: String, splitID: UUID?) {
            XCTAssertTrue(entries.contains { if case .upsertItem(let id) = $0.mutation { id == f.group } else { false } }, what)
            if let splitID {
                XCTAssertFalse(entries.contains { String(describing: $0.mutation).contains(splitID.uuidString) }, "\(what): no entry names the split")
            }
        }
        var splitID: UUID?
        namesTheGroupOnly(entries { splitID = f.store.createSplit(tabIDs: [f["News"], f["Wiki"]], orientation: .horizontal, in: f.home)?.id }, "made", splitID: splitID)
        let split = try XCTUnwrap(splitID)
        namesTheGroupOnly(entries { f.store.changeSplitOrientation(splitID: split, orientation: .vertical) }, "orientation", splitID: split)
        namesTheGroupOnly(entries { f.store.resizeSplitPanes(splitID: split, widthFactors: [f["News"]: 0.3, f["Wiki"]: 0.7]) }, "sizes", splitID: split)
        namesTheGroupOnly(entries { f.store.renameSplit(split, to: "Pair") }, "name", splitID: split)
        namesTheGroupOnly(entries { _ = f.store.addTabs([f["Maps"]], toSplit: split) }, "a pane added", splitID: split)
        namesTheGroupOnly(entries { f.store.closeTab(f["Maps"]) }, "a pane closed", splitID: split)
        namesTheGroupOnly(entries { _ = f.store.unsplit(split) }, "separated", splitID: split)
        let again = try XCTUnwrap(f.store.createSplit(tabIDs: [f["News"], f["Wiki"]], orientation: .horizontal, in: f.home)).id
        namesTheGroupOnly(entries { f.store.closeSplit(again) }, "closed", splitID: again)
    }

    /// The same in a tab group (`rankForNewItem`, as in a folder: see
    /// `SplitInFolderTests.testPanesPutBackAgainAndAgainKeepTheFoldersRanksInOrder_ranksStayOrderedInFolder`).
    /// Panes put back one after another into the same gap leave the group's tabs in strict rank order.
    func testPanesPutBackAgainAndAgainKeepTheGroupsRanksInOrder_ranksStayOrderedInGroup() throws {
        let f = try makeFixture(grouped: ["Docs", "News"], split: [])
        var expected = ["Docs", "News"]
        func assertOrdered(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(f.flat, expected, step, file: file, line: line)
            let ranks = f.model.tabs.map(\.sortRank)
            XCTAssertFalse(ranks.contains(""), step, file: file, line: line)
            XCTAssertTrue(zip(ranks, ranks.dropFirst()).allSatisfy { $0 < $1 }, "\(step): \(ranks)", file: file, line: line)
            assertSound(f.store, file: file, line: line)
        }
        assertOrdered("start")
        for round in 1 ... 12 {
            let t = f.store.addTab(kind: .today, title: "T\(round)", url: url("t\(round).test"), in: f.home)
            let u = f.store.addTab(kind: .today, title: "U\(round)", url: url("u\(round).test"), in: f.home)
            for tab in [t, u] { XCTAssertTrue(f.store.moveItem(tab.id, to: .tabGroup(f.group), index: f.model.members.count)) }
            // A split of Docs and the two new tabs, at Docs's place: the group's first member.
            let split = try XCTUnwrap(f.store.createSplit(tabIDs: [f["Docs"], t.id, u.id], orientation: .horizontal, in: f.home))
            XCTAssertEqual(f.members.first, "[Docs|T\(round)|U\(round)]")
            // One pane leaves: it lands just below the split, above the tabs of the rounds before.
            XCTAssertTrue(f.store.removeTabFromSplit(splitID: split.id, tabID: u.id))
            XCTAssertEqual(Array(f.members.prefix(2)), ["[Docs|T\(round)]", "U\(round)"])
            // The split comes apart where it sits: its other pane goes between Docs and that one.
            XCTAssertTrue(f.store.unsplit(split.id))
            expected.insert(contentsOf: ["T\(round)", "U\(round)"], at: 1)
            assertOrdered("round \(round), separated")
            XCTAssertEqual(f.members, expected, "plain tabs of the group again")
        }
        XCTAssertEqual(expected.count, 26)
    }
}
