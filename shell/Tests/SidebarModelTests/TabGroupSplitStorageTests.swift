import XCTest
@testable import SidebarModel

/// Splits in tab groups, `sidebar.json` (docs/FEATURE-SPECS/SPLITS-IN-TAB-GROUPS.md §2; security P-1
/// to P-4). "An older build" is Darni 2026.1204.1940's decoders, frozen in `Frozen1940Decoders.swift`.
final class TabGroupSplitStorageTests: XCTestCase {
    private func url(_ host: String) -> URL { URL(string: "https://\(host)/")! }

    private struct Fixture {
        let store: SidebarStore
        let home: Space.ID
        let group: TabGroup.ID
        let row: UUID
        let docs: Tab.ID, news: Tab.ID, wiki: Tab.ID, maps: Tab.ID
        let split: SplitViewItem.ID

        var model: TabGroup { store.tabGroup(withID: group)! }
    }

    /// Home with the group "Trip": Docs, a split of News and Wiki (vertical, 30/70, named "Pair"), Maps.
    private func makeFixture() throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "b")], mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        let home = store.spaces[0].id
        _ = store.addTab(kind: .today, title: "Scratch", url: url("scratch.test"), in: home)
        let maps = store.addTab(kind: .today, title: "Maps", url: url("maps.test"), in: home).id
        let wiki = store.addTab(kind: .today, title: "Wiki", url: url("wiki.test"), in: home).id
        let news = store.addTab(kind: .today, title: "News", url: url("news.test"), in: home).id
        let docs = store.addTab(kind: .today, title: "Docs", url: url("docs.test"), in: home).id
        let row = try XCTUnwrap(store.createTabGroup(name: "Trip", color: .green, in: home, containing: [docs, news, wiki, maps]))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [news, wiki], orientation: .vertical, in: home)).id
        store.resizeSplitPanes(splitID: split, widthFactors: [news: 0.3, wiki: 0.7])
        store.renameSplit(split, to: "Pair")
        store.setSplitFocus(splitID: split, tabID: wiki)
        return Fixture(store: store, home: home, group: row.groupID, row: row.id, docs: docs, news: news, wiki: wiki, maps: maps, split: split)
    }

    private func encode(_ snapshot: SidebarSnapshot) throws -> Data { try JSONEncoder().encode(snapshot) }

    private func reload(_ data: Data) throws -> SidebarStore {
        let store = SidebarStore()
        store.applySnapshot(try JSONDecoder().decode(SidebarSnapshot.self, from: data))
        return store
    }

    /// The file as plain JSON, to look at and to edit by hand.
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func groupObject(_ file: [String: Any], _ id: UUID) throws -> [String: Any] {
        let groups = try XCTUnwrap((file["tabGroups"] as? [String: Any])?["groups"] as? [[String: Any]])
        return try XCTUnwrap(groups.first { ($0["id"] as? String) == id.uuidString })
    }

    /// `file` with the group's object changed.
    private func editing(_ data: Data, group id: UUID, _ change: (inout [String: Any]) -> Void) throws -> Data {
        var file = try json(data)
        var tabGroups = try XCTUnwrap(file["tabGroups"] as? [String: Any])
        var groups = try XCTUnwrap(tabGroups["groups"] as? [[String: Any]])
        let index = try XCTUnwrap(groups.firstIndex { ($0["id"] as? String) == id.uuidString })
        change(&groups[index])
        tabGroups["groups"] = groups
        file["tabGroups"] = tabGroups
        return try JSONSerialization.data(withJSONObject: file)
    }

    // MARK: This build

    func testMembersSurviveASaveAndALoad_roundTrip() throws {
        let f = try makeFixture()
        f.store.selectSplit(f.split)
        let restored = try reload(try encode(f.store.makeSnapshot()))
        let group = try XCTUnwrap(restored.tabGroup(withID: f.group))
        XCTAssertEqual(group.members.map(\.id), [f.docs, f.split, f.maps])
        let split = try XCTUnwrap(restored.split(withID: f.split))
        XCTAssertEqual(split.tabs.map(\.id), [f.news, f.wiki])
        XCTAssertEqual(split.orientation, .vertical)
        XCTAssertEqual(split.widthFactors, [f.news: 0.3, f.wiki: 0.7])
        XCTAssertEqual(split.title, "Pair")
        XCTAssertEqual(split.focusTabID, f.wiki)
        XCTAssertEqual(restored.selectedItemID, f.split, "a selected split stays selected")
        XCTAssertEqual(restored.makeSnapshot().tabGroups, f.store.makeSnapshot().tabGroups)
        // Saving again writes the same bytes for the group: nothing drifts.
        let again = try reload(try encode(restored.makeSnapshot()))
        XCTAssertEqual(again.tabGroup(withID: f.group), group)
    }

    func testTheFileKeepsItsVersions_versionsUnchanged() throws {
        let f = try makeFixture()
        let file = try json(try encode(f.store.makeSnapshot()))
        XCTAssertEqual(file["schemaVersion"] as? Int, 10, "a build that meets a higher number refuses the file")
        XCTAssertEqual(SidebarSnapshot.schemaVersion, 10)
        XCTAssertEqual((file["tabGroups"] as? [String: Any])?["version"] as? Int, 1)
        XCTAssertEqual(TabGroupsSnapshot.currentVersion, 1)
    }

    func testTabsOnDiskAreFlatAndComplete_tabsOnDiskAreFlat() throws {
        let f = try makeFixture()
        let group = try groupObject(try json(try encode(f.store.makeSnapshot())), f.group)
        let tabs = try XCTUnwrap(group["tabs"] as? [[String: Any]])
        XCTAssertEqual(tabs.compactMap { $0["id"] as? String }, [f.docs, f.news, f.wiki, f.maps].map(\.uuidString), "every tab, panes included, in order")
        XCTAssertTrue(tabs.allSatisfy { $0["url"] != nil && $0["tabs"] == nil }, "each entry is a tab, as before")
        let splits = try XCTUnwrap(group["splits"] as? [[String: Any]])
        XCTAssertEqual(splits.count, 1)
        XCTAssertEqual(splits[0]["id"] as? String, f.split.uuidString)
        XCTAssertEqual(splits[0]["panes"] as? [String], [f.news, f.wiki].map(\.uuidString), "panes by id, in pane order")
        XCTAssertEqual(splits[0]["widths"] as? [Double], [0.3, 0.7], "parallel to panes")
        XCTAssertEqual(splits[0]["orientation"] as? String, "vertical")
        XCTAssertEqual(splits[0]["focus"] as? String, f.wiki.uuidString)
        XCTAssertEqual(splits[0]["title"] as? String, "Pair")
        XCTAssertEqual(Set(group.keys), ["id", "profileID", "name", "color", "tabs", "splits"], "one new key, nothing else")
        // The flat list's ranks are the order shown: a build that sorts it by rank shows the same order.
        let ranks = tabs.compactMap { $0["sortRank"] as? String }
        XCTAssertEqual(ranks, ranks.sorted())
        XCTAssertEqual(Set(ranks).count, 4)
    }

    func testAGroupWithNoSplitIsWrittenAsItAlwaysWas() throws {
        let f = try makeFixture()
        XCTAssertTrue(f.store.unsplit(f.split))
        let group = try groupObject(try json(try encode(f.store.makeSnapshot())), f.group)
        XCTAssertEqual(Set(group.keys), ["id", "profileID", "name", "color", "tabs"], "no splits key")
    }

    func testAGroupsSplitIsNotInTheSplitTable_groupSplitNotInSplitTable() throws {
        let f = try makeFixture()
        let snapshot = f.store.makeSnapshot()
        XCTAssertNil(snapshot.splitsByID[f.split], "that table is for splits in the space trees")
        XCTAssertTrue(Set(snapshot.tabsByID.keys).isDisjoint(with: [f.docs, f.news, f.wiki, f.maps]))
        let file = try JSONDecoder().decode(Frozen1940SidebarFile.self, from: try encode(snapshot))
        XCTAssertNil(file.splitsByID[f.split])
    }

    func testAFileWithNoSplitsKeyLoadsWithNoSplits_olderFileLoads() throws {
        let f = try makeFixture()
        let older = try editing(try encode(f.store.makeSnapshot()), group: f.group) { $0["splits"] = nil }
        let restored = try reload(older)
        let group = try XCTUnwrap(restored.tabGroup(withID: f.group))
        XCTAssertTrue(group.splits.isEmpty)
        XCTAssertEqual(group.members.map(\.id), [f.docs, f.news, f.wiki, f.maps], "nothing migrates")
    }

    /// Security P-3: a hand-edited or damaged `splits` entry never takes the group and its tabs with it.
    func testABadSplitInTheFileIsIgnoredAndTheGroupLoads_badSplitNeverFailsTheGroup() throws {
        let f = try makeFixture()
        let data = try encode(f.store.makeSnapshot())
        let good: [String: Any] = ["id": f.split.uuidString, "orientation": "vertical", "panes": [f.news.uuidString, f.wiki.uuidString], "widths": [0.3, 0.7]]
        func with(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var entry = good
            change(&entry)
            return entry
        }
        let all = [f.docs, f.news, f.wiki, f.maps]
        // Each of these is ignored: the panes are plain tabs, and no tab is lost.
        let ignored: [(String, Any)] = [
            ("not a list", "splits"),
            ("a number", 7),
            ("an entry that is not an object", [3, "x"]),
            ("no id", [with { $0["id"] = nil }]),
            ("an id that is no UUID", [with { $0["id"] = "S" }]),
            ("an unknown orientation", [with { $0["orientation"] = "diagonal" }]),
            ("no panes", [with { $0["panes"] = nil }]),
            ("one pane", [with { $0["panes"] = [f.news.uuidString] }]),
            ("five panes", [with { $0["panes"] = [f.docs, f.news, f.wiki, f.maps, UUID()].map(\.uuidString) }]),
            ("a repeated pane", [with { $0["panes"] = [f.news.uuidString, f.news.uuidString] }]),
            ("panes that are not the group's tabs", [with { $0["panes"] = [UUID().uuidString, UUID().uuidString] }]),
            ("one pane of the group's and one stranger", [with { $0["panes"] = [f.news.uuidString, UUID().uuidString] }]),
            ("its own id as a pane", [with { $0["panes"] = [f.split.uuidString, f.news.uuidString] }]),
            ("a tab's id as its id", [with { $0["id"] = f.docs.uuidString }]),
            ("a pane that is not a UUID", [with { $0["panes"] = [f.news.uuidString, 4] }]),
        ]
        for (what, value) in ignored {
            let restored = try reload(try editing(data, group: f.group) { $0["splits"] = value })
            let group = try XCTUnwrap(restored.tabGroup(withID: f.group), "the group loads with \(what)")
            XCTAssertTrue(group.splits.isEmpty, what)
            XCTAssertEqual(group.tabs.map(\.id), all, "no tab lost with \(what)")
            XCTAssertEqual(group.name, "Trip")
        }
        // A bad entry beside a good one: the good one is the split.
        let mixed = try reload(try editing(data, group: f.group) { $0["splits"] = [["id": "S"], good, 9] })
        XCTAssertEqual(mixed.tabGroup(withID: f.group)?.splits.map(\.id), [f.split])
        // Bad widths: the split is kept, with equal widths.
        for widths: Any in [[0.3], [0.3, -1.0], [0, 1], "wide", [0.3, 0.7, 0.1]] {
            let restored = try reload(try editing(data, group: f.group) { $0["splits"] = [with { $0["widths"] = widths }] })
            XCTAssertEqual(restored.split(withID: f.split)?.widthFactors, [f.news: 0.5, f.wiki: 0.5], "\(widths)")
        }
        // A pane named by two splits: the first keeps it.
        let second = UUID()
        let twice = try reload(try editing(data, group: f.group) {
            $0["splits"] = [good, ["id": second.uuidString, "orientation": "horizontal", "panes": [f.wiki.uuidString, f.maps.uuidString], "widths": [0.5, 0.5]]]
        })
        XCTAssertEqual(twice.tabGroup(withID: f.group)?.splits.map(\.id), [f.split])
        XCTAssertEqual(twice.tabGroup(withID: f.group)?.tabs.map(\.id), all)
        // A focus that is no pane: the first pane.
        let focus = try reload(try editing(data, group: f.group) { $0["splits"] = [with { $0["focus"] = f.docs.uuidString }] })
        XCTAssertEqual(focus.split(withID: f.split)?.focusTabID, f.news)
    }

    func testPanesApartInTheListAreBroughtTogether_panesBroughtTogether() throws {
        let f = try makeFixture()
        // News, Docs, Maps, Wiki on disk; the split names News and Wiki.
        let data = try editing(try encode(f.store.makeSnapshot()), group: f.group) { group in
            let tabs = group["tabs"] as! [[String: Any]]
            let order = [f.news, f.docs, f.maps, f.wiki].map { id in tabs.first { ($0["id"] as? String) == id.uuidString }! }
            group["tabs"] = order.enumerated().map { index, tab -> [String: Any] in
                var tab = tab
                tab["sortRank"] = ["b", "c", "d", "e"][index]
                return tab
            }
        }
        let group = try XCTUnwrap(try reload(data).tabGroup(withID: f.group))
        XCTAssertEqual(group.members.map(\.id), [f.split, f.docs, f.maps], "at the first pane's place")
        XCTAssertEqual(group.tabs.map(\.id), [f.news, f.wiki, f.docs, f.maps])
        XCTAssertEqual(group.tabs.map(\.sortRank), group.tabs.map(\.sortRank).sorted())
        XCTAssertEqual(Set(group.tabs.map(\.sortRank)).count, 4)
    }

    func testTheShadowFolderHoldsACopyOfEveryPane_shadowFolderHoldsPanes() throws {
        let f = try makeFixture()
        let file = try JSONDecoder().decode(Frozen1940SidebarFile.self, from: try encode(f.store.makeSnapshot()))
        let folder = try XCTUnwrap(file.foldersByID[TabGroupShadow.id(for: f.group)], "what a build from before tab groups sees")
        XCTAssertEqual(folder.childIDs, [f.docs, f.news, f.wiki, f.maps].map(TabGroupShadow.id(for:)))
        XCTAssertEqual(folder.childIDs.compactMap { file.tabsByID[$0]?.url }, ["docs", "news", "wiki", "maps"].map { url("\($0).test") })
        // This build takes the copies out again on reading.
        let restored = try reload(try encode(f.store.makeSnapshot()))
        XCTAssertNil(restored.folder(withID: TabGroupShadow.id(for: f.group)))
    }

    /// Security P-4: an extension's group is never on disk as a group. Its split is saved as an
    /// ordinary Today split, with plain tabs, no group, no mark and no journal entry naming the group.
    func testAnExtensionsGroupWithASplitIsSavedAsATodaySplitAndPlainTabs_extensionGroupSplitOnDisk() throws {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "b")], mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        let home = store.spaces[0].id
        let ids = ["Wiki", "News", "Docs"].map { store.addTab(kind: .today, title: $0, url: url("\($0.lowercased()).test"), in: home).id }
        let (wiki, news, docs) = (ids[0], ids[1], ids[2])
        let row = try XCTUnwrap(store.createTabGroup(name: "Agent", in: home, containing: [docs, news, wiki],
                                                     extensionOwnerID: String(repeating: "a", count: 32)))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [news, wiki], orientation: .horizontal, in: home)).id
        XCTAssertEqual(store.tabGroupID(holding: split), row.groupID, "the person may make a split in an extension's group")

        let saved = store.makeSnapshot().withoutExtensionGroups()
        XCTAssertTrue(saved.tabGroups.isEmpty)
        let data = try encode(saved)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(row.groupID.uuidString), "nothing names the group")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(row.id.uuidString), "nor its row")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("extensionOwnerID"))
        XCTAssertEqual(saved.splitsByID[split]?.tabs.map(\.id), [news, wiki], "splits in Today have been in the file since splits existed")
        XCTAssertEqual(saved.spaceContainers[home]?.unpinned.childIDs.prefix(2), [docs, split])
        // Every build reads that, 1940 included.
        let older = try JSONDecoder().decode(Frozen1940SidebarFile.self, from: data)
        XCTAssertEqual(older.splitsByID[split]?.tabs.count, 2)
        // This build after a relaunch: a Today split and a plain tab, no group.
        let restored = try reload(data)
        XCTAssertNil(restored.tabGroup(withID: row.groupID))
        XCTAssertEqual(restored.parent(of: split), .section(spaceID: home, section: .unpinned))
        // The live store still has the group and its split.
        XCTAssertEqual(store.tabGroupID(holding: split), row.groupID)
    }

    // MARK: An older build (1940's decoders)

    /// Security P-1.
    func testAnOlderBuildShowsEveryPaneAsAGroupTabAndLosesNone_olderBuildKeepsEveryTab() throws {
        let f = try makeFixture()
        f.store.selectSplit(f.split)
        let older = try JSONDecoder().decode(Frozen1940SidebarFile.self, from: try encode(f.store.makeSnapshot()))
        let groups = try XCTUnwrap(older.tabGroups)
        XCTAssertEqual(groups.groups.count, 1, "the group decodes: it is not left out")
        let group = groups.groups[0]
        XCTAssertEqual(group.tabs.map(\.id), [f.docs, f.news, f.wiki, f.maps], "the panes as plain tabs of the group, in order")
        XCTAssertEqual(group.name, "Trip")
        XCTAssertEqual(groups.references.map(\.id), [f.row])
        // Its selection is an id it cannot find: it falls back, as for any missing selection.
        XCTAssertEqual(older.selectedItemID, f.split)
        XCTAssertFalse(group.tabs.contains { $0.id == f.split })
    }

    func testAfterAnOlderBuildSavesThisBuildReadsPlainTabsNoneLost_downgradeThenUpgradeKeepsTabs() throws {
        let f = try makeFixture()
        let data = try encode(f.store.makeSnapshot())
        let older = try JSONDecoder().decode(Frozen1940SidebarFile.self, from: data)
        // 1940 saves: its encode writes the six keys it knows, so `splits` is gone.
        let resaved = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(try XCTUnwrap(older.tabGroups)))
        var file = try json(data)
        file["tabGroups"] = resaved
        let downgraded = try JSONSerialization.data(withJSONObject: file)
        XCTAssertNil(try groupObject(try json(downgraded), f.group)["splits"])

        let upgraded = try reload(downgraded)
        let group = try XCTUnwrap(upgraded.tabGroup(withID: f.group))
        XCTAssertEqual(group.members.map(\.id), [f.docs, f.news, f.wiki, f.maps], "plain tabs of the group; the layout is lost, no tab is")
        XCTAssertTrue(group.splits.isEmpty, "this build does not rebuild the split from the file")
        XCTAssertNil(upgraded.split(withID: f.split))
    }

    /// Security P-2: the closed-tab stack is decoded strictly by shipped builds. A closed pane and a
    /// closed split of a group use the cases and fields that exist.
    func testAnOlderBuildReadsAStackHoldingAClosedGroupPaneAndAClosedGroupSplit_olderBuildReadsClosedStack() throws {
        let f = try makeFixture()
        XCTAssertEqual(f.store.combineIntoSplit(f.maps, onto: f.split), .combined(f.split))
        f.store.closeTab(f.maps)
        f.store.closeSplit(f.split)
        let snapshot = f.store.makeSnapshot()
        XCTAssertEqual(snapshot.closedTabStack.records.count, 2)
        let older = try JSONDecoder().decode(Frozen1940SidebarFile.self, from: try encode(snapshot))
        let records = older.closedTabStack.records
        XCTAssertEqual(records.count, 2, "the whole stack decodes")
        // The pane: the existing `.splitPane` placement and the existing optional group fields.
        guard case .splitPane(let splitID, let paneIndex, _, _)? = records[0].placement else { return XCTFail("\(String(describing: records[0].placement))") }
        XCTAssertEqual(splitID, f.split)
        XCTAssertEqual(paneIndex, 2)
        XCTAssertEqual(records[0].tabGroupID, f.group)
        XCTAssertEqual(records[0].tabGroupIndex, 3, "its place in the flat list, which is the list an older build has")
        XCTAssertNil(records[0].split)
        // The split: the existing `split` field, a section placement an older build reopens it by.
        XCTAssertEqual(records[1].split?.id, f.split)
        guard case .section? = records[1].placement else { return XCTFail("\(String(describing: records[1].placement))") }
        XCTAssertEqual(records[1].tabGroupID, f.group)
        XCTAssertEqual(records[1].tabGroupIndex, 1)
        // And this build reads its own stack back and reopens both into the group.
        let restored = try reload(try encode(snapshot))
        _ = try XCTUnwrap(restored.reopenMostRecentClosedTab())
        XCTAssertEqual(restored.tabGroup(withID: f.group)?.members.count, 2)
        XCTAssertEqual(restored.tabGroup(withID: f.group)?.splits.count, 1)
        // The reopened split has a new id, as any reopened split has, so the pane closed before it
        // finds its split gone and comes back as a tab of the group, at its old place.
        let pane = try XCTUnwrap(restored.reopenMostRecentClosedTab())
        XCTAssertEqual(restored.parent(of: pane.id), .tabGroup(f.group))
        XCTAssertEqual(restored.tabGroup(withID: f.group)?.splits.first?.tabs.count, 2)
        XCTAssertEqual(restored.tabGroup(withID: f.group)?.tabs.count, 4)
        XCTAssertEqual(restored.tabGroup(withID: f.group)?.tabs.last?.id, pane.id)
    }

    /// Security P-2: the journal's mutation enum is decoded strictly too.
    func testAnOlderBuildReadsAJournalTailWrittenAfterAGroupSplitChanged_olderBuildReadsJournalTail() throws {
        let f = try makeFixture()
        f.store.changeSplitOrientation(splitID: f.split, orientation: .horizontal)
        XCTAssertEqual(f.store.combineIntoSplit(f.maps, onto: f.split), .combined(f.split))
        XCTAssertTrue(f.store.removeTabFromSplit(splitID: f.split, tabID: f.maps))
        XCTAssertTrue(f.store.moveItem(f.split, to: .section(spaceID: f.home, section: .unpinned), index: 0))
        XCTAssertTrue(f.store.moveItem(f.split, to: .tabGroup(f.group), index: 0))
        f.store.closeTab(f.news)
        let snapshot = f.store.makeSnapshot()
        XCTAssertFalse(snapshot.journalPersistedTail.isEmpty)
        let older = try JSONDecoder().decode(Frozen1940SidebarFile.self, from: try encode(snapshot))
        XCTAssertEqual(older.journalPersistedTail.count, snapshot.journalPersistedTail.count, "every entry is a case 1940 knows")
        XCTAssertTrue(older.journalPersistedTail.contains { $0.mutation == .upsertItem(id: f.group) })
    }
}
