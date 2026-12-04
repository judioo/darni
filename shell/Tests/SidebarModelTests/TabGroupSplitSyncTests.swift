import XCTest
@testable import SidebarModel

private func url(_ host: String) -> URL { URL(string: "https://\(host)/")! }

@MainActor
private final class SyncClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval = 1) { date = date.addingTimeInterval(seconds) }
}

/// A Mac running Darni 2026.1204.1940 or earlier, as far as sync goes: its transport drops a record
/// whose payload its decoder cannot read (`Frozen1940SyncPayload`, as `CloudKitSyncTransport.wire`
/// does), so a `SidebarTabGroupSplitRecord` is never in its state.
private final class OlderTransport: SidebarSyncTransport {
    let base: InMemorySyncTransport
    private(set) var dropped: [String] = []

    init(server: InMemorySyncServer) { base = server.transport(account: "alice") }
    func accountStatus() async -> SyncAccountStatus { await base.accountStatus() }
    func prepareZone() async throws { try await base.prepareZone() }
    func fetchChanges(since token: Data?) async throws -> SyncFetchResult {
        var result = try await base.fetchChanges(since: token)
        result.changed = result.changed.filter { wire in
            guard let data = try? wire.payload.encoded(), (try? Frozen1940SyncPayload.decode(data)) != nil else {
                dropped.append(wire.recordName)
                return false
            }
            return true
        }
        return result
    }
    func modify(saving records: [SyncWireRecord], deleting names: [String]) async throws -> SyncModifyResult {
        precondition(records.allSatisfy { $0.payload.kind != .tabGroupSplit }, "an older build never writes the kind")
        return try await base.modify(saving: records, deleting: names)
    }
}

/// The older build's sidebar: a group's tabs are a flat list, whatever is applied to it.
@MainActor
private final class OlderHost: SidebarSyncHost {
    let store: SidebarStore
    init(_ store: SidebarStore) { self.store = store }

    private func flat(_ snapshot: SidebarSnapshot) -> SidebarSnapshot {
        var snapshot = snapshot
        snapshot.tabGroups.groups = snapshot.tabGroups.groups.map {
            TabGroup(id: $0.id, profileID: $0.profileID, name: $0.name, color: $0.color, tabs: $0.tabs, extensionOwnerID: $0.extensionOwnerID)
        }
        return snapshot
    }
    func syncSnapshot() -> SidebarSnapshot { flat(store.makeSnapshot()) }
    func applySyncedSnapshot(_ snapshot: SidebarSnapshot) { store.applySyncedSnapshot(flat(snapshot)) }
}

/// A server that has not had the new record type deployed to Production yet.
private final class UndeployedTransport: SidebarSyncTransport {
    let base: InMemorySyncTransport
    var deployed = false

    init(server: InMemorySyncServer) { base = server.transport(account: "alice") }
    func accountStatus() async -> SyncAccountStatus { await base.accountStatus() }
    func prepareZone() async throws { try await base.prepareZone() }
    func fetchChanges(since token: Data?) async throws -> SyncFetchResult { try await base.fetchChanges(since: token) }
    func modify(saving records: [SyncWireRecord], deleting names: [String]) async throws -> SyncModifyResult {
        let rejected = deployed ? [] : records.filter { $0.payload.kind == .tabGroupSplit }
        var result = try await base.modify(saving: records.filter { deployed || $0.payload.kind != .tabGroupSplit }, deleting: names)
        for record in rejected {
            result.failures[record.recordName] = .schemaNotDeployed("Cannot create new type SidebarTabGroupSplitRecord in production schema")
        }
        return result
    }
}

@MainActor
private final class Mac {
    let store: SidebarStore
    let coordinator: SidebarSyncCoordinator
    let clock: SyncClock
    private let olderHost: OlderHost?
    let olderTransport: OlderTransport?

    init(_ name: String, server: InMemorySyncServer, store: SidebarStore? = nil, clock: SyncClock, older: Bool = false,
         transport: SidebarSyncTransport? = nil) {
        self.clock = clock
        self.store = store ?? SidebarStore(mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        self.store.now = { [clock] in clock.date }
        olderTransport = older ? OlderTransport(server: server) : nil
        coordinator = SidebarSyncCoordinator(transport: transport ?? olderTransport ?? server.transport(account: "alice"),
                                             stateStore: InMemorySyncStateStore(), deviceID: name, now: { [clock] in clock.date })
        olderHost = older ? OlderHost(self.store) : nil
        coordinator.host = olderHost ?? self.store
        coordinator.setEnabled(true)
    }

    @discardableResult
    func sync() async -> SyncCycleOutcome {
        clock.advance()
        let outcome = await coordinator.sync()
        clock.advance()
        return outcome
    }

    func edited() { coordinator.captureLocalChanges() }
    func space(_ name: String) -> Space.ID { store.spaces.first { $0.name == name }!.id }
}

/// Home with the group "Trip" pinned: Docs, a split of News and Wiki (vertical, 30/70, "Pair"), Maps.
@MainActor
private struct Fixture {
    let store: SidebarStore
    let home: Space.ID
    let group: TabGroup.ID
    let row: UUID
    let docs: Tab.ID, news: Tab.ID, wiki: Tab.ID, maps: Tab.ID
    let split: SplitViewItem.ID

    init(panes: Int = 2) throws {
        store = SidebarStore(spaces: [Space(name: "Home", sortRank: "b")], mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        home = store.spaces[0].id
        _ = store.addTab(kind: .pinned, title: "Pin", url: url("pin.test"), in: home)
        maps = store.addTab(kind: .today, title: "Maps", url: url("maps.test"), in: home).id
        wiki = store.addTab(kind: .today, title: "Wiki", url: url("wiki.test"), in: home).id
        news = store.addTab(kind: .today, title: "News", url: url("news.test"), in: home).id
        docs = store.addTab(kind: .today, title: "Docs", url: url("docs.test"), in: home).id
        let made = try XCTUnwrap(store.createTabGroup(name: "Trip", color: .green, in: home, containing: [docs, news, wiki, maps]))
        group = made.groupID
        row = made.id
        XCTAssertTrue(store.moveItem(made.id, to: .section(spaceID: home, section: .pinned), index: 0))
        split = try XCTUnwrap(store.createSplit(tabIDs: panes == 3 ? [news, wiki, maps] : [news, wiki], orientation: .vertical, in: home)).id
        if panes == 2 { store.resizeSplitPanes(splitID: split, widthFactors: [news: 0.3, wiki: 0.7]) }
        store.renameSplit(split, to: "Pair")
    }
}

/// Splits in tab groups, iCloud (docs/FEATURE-SPECS/SPLITS-IN-TAB-GROUPS.md §3; security S-1 to S-7).
@MainActor
final class TabGroupSplitSyncTests: XCTestCase {
    private func item(_ id: UUID) -> String { SyncRecordKind.item.recordName(for: id) }
    private func splitName(_ id: UUID) -> String { SyncRecordKind.tabGroupSplit.recordName(for: id) }
    private func onServer(_ server: InMemorySyncServer) -> [String: SyncWireRecord] { server.records(account: "alice") }
    private func members(_ store: SidebarStore, _ group: TabGroup.ID) -> [UUID] { store.tabGroup(withID: group)?.members.map(\.id) ?? [] }
    private func tabs(_ store: SidebarStore, _ group: TabGroup.ID) -> [UUID] { store.tabGroup(withID: group)?.tabs.map(\.id) ?? [] }

    private func twoMacs(_ f: Fixture, olderB: Bool = false) async -> (server: InMemorySyncServer, clock: SyncClock, a: Mac, b: Mac) {
        let server = InMemorySyncServer()
        let clock = SyncClock()
        let a = Mac("mac-a", server: server, store: f.store, clock: clock)
        await a.sync()
        let b = Mac("mac-b", server: server, clock: clock, older: olderB)
        await b.sync()
        return (server, clock, a, b)
    }

    /// Syncs until nothing moves, and says how many cycles still pushed or pulled something.
    private func settle(_ macs: [Mac]) async -> Int {
        var busy = 0
        for _ in 0 ..< 6 {
            var moved = false
            for mac in macs {
                let outcome = await mac.sync()
                if outcome.pushed > 0 || outcome.pulled > 0 { moved = true }
            }
            if !moved { return busy }
            busy += 1
        }
        return busy
    }

    // MARK: The record

    func testTheRecordsNameKindAndFields() throws {
        let f = try Fixture()
        XCTAssertEqual(SyncRecordKind.tabGroupSplit.rawValue, "SidebarTabGroupSplitRecord")
        let name = splitName(f.split)
        XCTAssertEqual(name, "tabgroupsplit_\(f.split.uuidString.lowercased())")
        XCTAssertEqual(SyncRecordKind.parse(recordName: name)?.kind, .tabGroupSplit, "the tabgroup_ prefix does not match it")
        XCTAssertEqual(SyncRecordKind.parse(recordName: SyncRecordKind.tabGroup.recordName(for: f.group))?.kind, .tabGroup)
        let record = try XCTUnwrap(SidebarSyncProjection.extract(f.store.makeSnapshot())[name])
        XCTAssertEqual(record.kind, .tabGroupSplit)
        XCTAssertEqual(record.values, [
            "group": .string(f.group.uuidString.lowercased()),
            "panes": .array([.string(f.news.uuidString.lowercased()), .string(f.wiki.uuidString.lowercased())]),
            "orientation": .string("vertical"),
            "widths": .array([.number(0.3), .number(0.7)]),
            "title": .string("Pair"),
            "customIcon": .null,
        ], "not the focus, which is each Mac's own, and not the position, which is the first pane's")
    }

    /// Security S-1 and S-2: no item record of type `split` under a group, and no record an older
    /// build knows gains a field.
    func testExtractWritesOneSplitRecordAndAddsNoFieldToAnyOtherRecord_noFieldOnOldRecords() throws {
        let f = try Fixture()
        let with = SidebarSyncProjection.extract(f.store.makeSnapshot())
        var flat = f.store.makeSnapshot()
        flat.tabGroups.groups = flat.tabGroups.groups.map { TabGroup(id: $0.id, profileID: $0.profileID, name: $0.name, color: $0.color, tabs: $0.tabs) }
        let without = SidebarSyncProjection.extract(flat)
        XCTAssertEqual(Set(with.keys).subtracting(without.keys), [splitName(f.split)], "the only difference allowed is the new record")
        XCTAssertEqual(Set(without.keys).subtracting(with.keys), [])
        for (name, body) in without { XCTAssertEqual(with[name], body, name) }
        XCTAssertNil(with[item(f.split)], "no item record for the split")
        XCTAssertFalse(with.values.contains { $0.kind == .item && $0.values["type"] == .string("split") })
        for pane in [f.news, f.wiki] {
            let record = try XCTUnwrap(with[item(pane)])
            XCTAssertEqual(record.values["type"], .string("tab"))
            XCTAssertEqual(record.values["parent"], .string("group:\(f.group.uuidString.lowercased())"))
        }
    }

    // MARK: Two Macs with the feature

    func testAGroupsSplitReachesTheSecondMac_splitConverges() async throws {
        let f = try Fixture()
        f.store.setSplitFocus(splitID: f.split, tabID: f.wiki)
        let (server, _, a, b) = await twoMacs(f)
        XCTAssertNotNil(onServer(server)[splitName(f.split)])
        XCTAssertEqual(members(b.store, f.group), [f.docs, f.split, f.maps])
        let split = try XCTUnwrap(b.store.split(withID: f.split))
        XCTAssertEqual(split.tabs.map(\.id), [f.news, f.wiki])
        XCTAssertEqual(split.orientation, .vertical)
        XCTAssertEqual(split.widthFactors, [f.news: 0.3, f.wiki: 0.7])
        XCTAssertEqual(split.title, "Pair")
        XCTAssertEqual(split.focusTabID, f.news, "focus is each Mac's own: B starts on the first pane")
        XCTAssertEqual(a.store.split(withID: f.split)?.focusTabID, f.wiki)
        let busy = await settle([a, b])
        XCTAssertEqual(busy, 0, "converged: nothing uploads again")

        // B changes the layout; A's focus stays A's.
        b.store.changeSplitOrientation(splitID: f.split, orientation: .horizontal)
        b.store.resizeSplitPanes(splitID: f.split, widthFactors: [f.news: 0.6, f.wiki: 0.4])
        b.store.renameSplit(f.split, to: "")
        b.store.setSplitFocus(splitID: f.split, tabID: f.news)
        b.edited()
        await b.sync()
        await a.sync()
        let onA = try XCTUnwrap(a.store.split(withID: f.split))
        XCTAssertEqual(onA.orientation, .horizontal)
        XCTAssertEqual(onA.widthFactors, [f.news: 0.6, f.wiki: 0.4])
        XCTAssertNil(onA.title)
        XCTAssertEqual(onA.focusTabID, f.wiki)
        let again = await settle([a, b])
        XCTAssertEqual(again, 0, "no drift: the widths are kept as written")

        // A adds a pane: B shows three.
        XCTAssertTrue(a.store.addTabs([f.maps], toSplit: f.split))
        a.edited()
        await a.sync()
        await b.sync()
        XCTAssertEqual(b.store.split(withID: f.split)?.tabs.map(\.id), [f.news, f.wiki, f.maps])
        XCTAssertEqual(members(b.store, f.group), [f.docs, f.split])
    }

    func testAPinnedSplitMovedIntoAGroupChangesRecords_pinnedSplitIntoGroup() async throws {
        let f = try Fixture()
        let one = f.store.addTab(kind: .pinned, title: "One", url: url("one.test"), in: f.home).id
        let two = f.store.addTab(kind: .pinned, title: "Two", url: url("two.test"), in: f.home).id
        let pinned = try XCTUnwrap(f.store.createSplit(tabIDs: [one, two], orientation: .horizontal, in: f.home)).id
        let (server, _, a, b) = await twoMacs(f)
        XCTAssertEqual(onServer(server)[item(pinned)]?.payload.values["type"], .string("split"), "a Pinned split is an item record with its panes inline")
        XCTAssertNil(onServer(server)[item(one)])

        XCTAssertTrue(a.store.moveItem(pinned, to: .tabGroup(f.group), index: 0))
        a.edited()
        await a.sync()
        var records = onServer(server)
        XCTAssertEqual(records[item(pinned)]?.payload.isAlive, false, "its item record is tombstoned")
        XCTAssertEqual(records[splitName(pinned)]?.payload.isAlive, true, "and the new split record is written")
        for pane in [one, two] {
            XCTAssertEqual(records[item(pane)]?.payload.values["parent"], .string("group:\(f.group.uuidString.lowercased())"), "each pane is a tab record under the group")
            XCTAssertEqual(records[item(pane)]?.payload.values["type"], .string("tab"))
        }
        await b.sync()
        XCTAssertEqual(members(b.store, f.group), [pinned, f.docs, f.split, f.maps])
        XCTAssertEqual(b.store.split(withID: pinned)?.tabs.map(\.id), [one, two])

        // The reverse move does the reverse.
        XCTAssertTrue(b.store.moveItem(pinned, to: .section(spaceID: b.space("Home"), section: .pinned), index: 0))
        b.edited()
        await b.sync()
        await a.sync()
        records = onServer(server)
        XCTAssertEqual(records[splitName(pinned)]?.payload.isAlive, false)
        XCTAssertEqual(records[item(pinned)]?.payload.isAlive, true)
        XCTAssertEqual(records[item(one)]?.payload.isAlive, false)
        XCTAssertEqual(a.store.parent(of: pinned), .section(spaceID: f.home, section: .pinned))
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.split, f.maps])
    }

    func testEndingTheSplitTombstonesTheRecordAndThePanesStayGroupTabs_endingSplitTombstones() async throws {
        let f = try Fixture()
        let (server, _, a, b) = await twoMacs(f)
        XCTAssertTrue(a.store.unsplit(f.split))
        a.edited()
        await a.sync()
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, false)
        for pane in [f.news, f.wiki] { XCTAssertEqual(onServer(server)[item(pane)]?.payload.isAlive, true) }
        await b.sync()
        XCTAssertEqual(members(b.store, f.group), [f.docs, f.news, f.wiki, f.maps])
        XCTAssertNil(b.store.split(withID: f.split))
        // Close Split View: the panes close, and the record with them.
        let g = try Fixture()
        let (server2, _, a2, b2) = await twoMacs(g)
        a2.store.closeSplit(g.split)
        a2.edited()
        await a2.sync()
        await b2.sync()
        XCTAssertEqual(onServer(server2)[splitName(g.split)]?.payload.isAlive, false)
        XCTAssertEqual(tabs(b2.store, g.group), [g.docs, g.maps])
    }

    func testASplitMovedToAnotherGroupKeepsItsRecord() async throws {
        let f = try Fixture()
        let other = try XCTUnwrap(f.store.createTabGroup(name: "Other", in: f.home, containing: [f.maps]))
        XCTAssertTrue(f.store.moveItem(other.id, to: .section(spaceID: f.home, section: .pinned), index: 0))
        let (server, _, a, b) = await twoMacs(f)
        XCTAssertTrue(a.store.moveItem(f.split, to: .tabGroup(other.groupID), index: 0))
        a.edited()
        await a.sync()
        await b.sync()
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.values["group"], .string(other.groupID.uuidString.lowercased()))
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, true)
        XCTAssertEqual(members(b.store, other.groupID), [f.split, f.maps])
        XCTAssertEqual(members(b.store, f.group), [f.docs])
    }

    // MARK: An older Mac (security S-1, S-2, S-5)

    func testAnOlderMacNeverSeesTheRecordAndShowsPlainTabs_olderMacShowsPlainTabs() async throws {
        let f = try Fixture()
        let (server, _, _, older) = await twoMacs(f, olderB: true)
        XCTAssertEqual(older.olderTransport?.dropped, [splitName(f.split)], "its decoder cannot read the kind, so the transport drops it")
        XCTAssertNil(older.coordinator.state.records[splitName(f.split)], "it is never in that build's state")
        XCTAssertEqual(members(older.store, f.group), [f.docs, f.news, f.wiki, f.maps], "the panes as plain tabs of the group, in order")
        XCTAssertTrue(older.store.tabGroup(withID: f.group)?.splits.isEmpty == true)
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, true)
    }

    func testAnOlderMacsCaptureLeavesTheSplitAndPaneRecordsIntact_olderMacCaptureLeavesRecords() async throws {
        let f = try Fixture()
        let (server, _, a, older) = await twoMacs(f, olderB: true)
        let before = onServer(server)
        // It edits what it knows: the group's name, a tab's title, a new tab.
        older.store.renameTabGroup(f.group, to: "Renamed")
        older.store.renameTab(f.docs, to: "My docs")
        let extra = try XCTUnwrap(older.store.addTab(toGroup: f.group, title: "Extra", url: url("extra.test")))
        older.edited()
        await older.sync()
        await older.sync()
        let after = onServer(server)
        XCTAssertEqual(after[splitName(f.split)]?.payload, before[splitName(f.split)]?.payload, "it cannot overwrite or delete what it never held")
        for pane in [f.news, f.wiki] {
            XCTAssertEqual(after[item(pane)]?.payload, before[item(pane)]?.payload, "no field of a pane's record changed or was nulled")
        }
        await a.sync()
        XCTAssertEqual(a.store.tabGroup(withID: f.group)?.name, "Renamed")
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.split, f.maps, extra.id], "the newer Mac still shows the split")
        XCTAssertEqual(a.store.split(withID: f.split)?.widthFactors, [f.news: 0.3, f.wiki: 0.7])
    }

    func testAnOlderMacClosesOnePaneOfThreeAndTheNewerMacShowsASplitOfTwo_olderMacClosesPane() async throws {
        let f = try Fixture(panes: 3)
        let (server, _, a, older) = await twoMacs(f, olderB: true)
        older.store.closeTab(f.wiki)
        older.edited()
        await older.sync()
        await a.sync()
        XCTAssertEqual(a.store.split(withID: f.split)?.tabs.map(\.id), [f.news, f.maps])
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.split])
        await a.sync()
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, true)
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.values["panes"],
                       .array([.string(f.news.uuidString.lowercased()), .string(f.maps.uuidString.lowercased())]), "the record now names the two")
    }

    func testAnOlderMacClosesOnePaneOfTwoAndTheNewerMacTombstonesTheRecord_olderMacEndsSplit() async throws {
        let f = try Fixture()
        let (server, _, a, older) = await twoMacs(f, olderB: true)
        older.store.closeTab(f.wiki)
        older.edited()
        await older.sync()
        await a.sync()
        XCTAssertNil(a.store.split(withID: f.split))
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.news, f.maps], "the pane left is a plain tab")
        await a.sync()
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, false, "every pane is accounted for: one closed, one a tab of the group")

        // Moving a pane out of the group there has the same result.
        let g = try Fixture()
        let (server2, _, a2, older2) = await twoMacs(g, olderB: true)
        XCTAssertTrue(older2.store.moveItem(g.wiki, to: .section(spaceID: older2.space("Home"), section: .pinned), index: 0))
        older2.edited()
        await older2.sync()
        await a2.sync()
        XCTAssertNil(a2.store.split(withID: g.split))
        XCTAssertEqual(tabs(a2.store, g.group), [g.docs, g.news, g.maps])
        XCTAssertEqual(a2.store.parent(of: g.wiki), .section(spaceID: g.home, section: .pinned))
        await a2.sync()
        XCTAssertEqual(onServer(server2)[splitName(g.split)]?.payload.isAlive, false, "moved out after the record named it")
    }

    func testAnOlderMacReordersTheGroupAndTheNewerMacBringsThePanesTogether_olderMacReorders() async throws {
        let f = try Fixture()
        let (server, _, a, older) = await twoMacs(f, olderB: true)
        // Docs, News, Wiki, Maps becomes Docs, News, Maps, Wiki there.
        XCTAssertTrue(older.store.moveItem(f.wiki, to: .tabGroup(f.group), index: 3))
        XCTAssertEqual(tabs(older.store, f.group), [f.docs, f.news, f.maps, f.wiki])
        older.edited()
        await older.sync()
        await a.sync()
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.split, f.maps], "back together at the first pane's place")
        XCTAssertEqual(a.store.split(withID: f.split)?.tabs.map(\.id), [f.news, f.wiki])
        // The next capture gives them adjacent ranks: a local write that uploads once.
        await a.sync()
        let ranks = [f.docs, f.news, f.wiki, f.maps].compactMap { onServer(server)[item($0)]?.payload.values["sortRank"]?.stringValue }
        XCTAssertEqual(ranks.count, 4)
        XCTAssertEqual(ranks, ranks.sorted())
        XCTAssertEqual(Set(ranks).count, 4)
        await older.sync()
        XCTAssertEqual(tabs(older.store, f.group), [f.docs, f.news, f.wiki, f.maps], "and the older Mac shows that order")
        let busy = await settle([a, older])
        XCTAssertEqual(busy, 0, "once")
        // It moves the first pane: the split follows its first pane.
        XCTAssertTrue(older.store.moveItem(f.news, to: .tabGroup(f.group), index: 3))
        older.edited()
        await older.sync()
        await a.sync()
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.maps, f.split])
    }

    func testAnOlderMacDeletesTheGroupAndTheNewerMacTombstonesTheRecord_olderMacDeletesGroup() async throws {
        let f = try Fixture()
        let (server, _, a, older) = await twoMacs(f, olderB: true)
        XCTAssertEqual(older.store.deleteTabGroup(f.group).count, 4)
        older.edited()
        await older.sync()
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, true, "the older Mac could not delete it")
        await a.sync()
        XCTAssertNil(a.store.tabGroup(withID: f.group))
        await a.sync()
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, false)
        // Ungroup there: the same.
        let g = try Fixture()
        let (server2, _, a2, older2) = await twoMacs(g, olderB: true)
        XCTAssertNotNil(older2.store.ungroupTabGroup(g.group))
        older2.edited()
        await older2.sync()
        await a2.sync()
        await a2.sync()
        XCTAssertEqual(onServer(server2)[splitName(g.split)]?.payload.isAlive, false)
        XCTAssertNil(a2.store.split(withID: g.split))
    }

    // MARK: Order of arrival, and crafted records (security S-3, S-4)

    private func stamped(_ kind: SyncRecordKind, _ values: [String: SyncValue], at millis: Int64, device: String = "mac-x") -> SyncRecordPayload {
        SyncRecordPayload(kind: kind, fields: values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: millis, device: device)) })
    }

    private func splitValues(group: UUID, panes: [UUID], widths: [SyncValue]? = nil, orientation: String = "horizontal") -> [String: SyncValue] {
        [
            "group": .string(group.uuidString.lowercased()),
            "panes": .array(panes.map { .string($0.uuidString.lowercased()) }),
            "orientation": .string(orientation),
            "widths": .array(widths ?? panes.map { _ in .number(1 / Double(max(panes.count, 1))) }),
            "title": .null,
            "customIcon": .null,
        ]
    }

    func testASplitRecordThatArrivesBeforeItsPanesIsKeptUnshownNotTombstoned_recordBeforePanesWaits() async throws {
        let f = try Fixture()
        XCTAssertTrue(f.store.unsplit(f.split))
        let (server, clock, a, _) = await twoMacs(f)
        // Another Mac made a split of Maps and a tab this Mac has not received yet.
        let late = UUID(), split = UUID()
        let now = Int64(clock.date.timeIntervalSince1970 * 1000)
        server.overwrite(account: "alice", record: SyncWireRecord(
            recordName: splitName(split), payload: stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.maps, late]), at: now)))
        await a.sync()
        XCTAssertNil(a.store.split(withID: split), "one pane here: not shown")
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.news, f.wiki, f.maps])
        a.store.renameTabGroup(f.group, to: "Edited")
        a.edited()
        await a.sync()
        await a.sync()
        XCTAssertEqual(a.coordinator.state.records[splitName(split)]?.payload.isAlive, true, "kept")
        XCTAssertEqual(onServer(server)[splitName(split)]?.payload.isAlive, true, "absent here is not gone: never tombstoned for that")
        // Its pane arrives: the split shows.
        var tab = SidebarSyncProjection.extract(a.store.makeSnapshot())[item(f.maps)]!.values
        tab["url"] = .string("https://late.test/")
        tab["title"] = .string("late.test")
        tab["sortRank"] = .string("zz")
        server.overwrite(account: "alice", record: SyncWireRecord(recordName: item(late), payload: stamped(.item, tab, at: now + 5)))
        await a.sync()
        XCTAssertEqual(a.store.split(withID: split)?.tabs.map(\.id), [f.maps, late])
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.news, f.wiki, split])
    }

    /// A pane that is somewhere else by a place written before the split record named it: its move
    /// into the group may still be on its way, so the record waits.
    func testASplitRecordWaitsForAPaneWhoseMoveIntoTheGroupIsStillOnItsWay() async throws {
        let f = try Fixture()
        XCTAssertTrue(f.store.unsplit(f.split))
        let pin = f.store.content(for: f.home).pinned.compactMap { entry -> Tab.ID? in if case .tab(let tab) = entry { tab.id } else { nil } }[0]
        let (server, clock, a, _) = await twoMacs(f)
        let split = UUID()
        let now = Int64(clock.date.timeIntervalSince1970 * 1000)
        server.overwrite(account: "alice", record: SyncWireRecord(
            recordName: splitName(split), payload: stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.maps, pin]), at: now)))
        await a.sync()
        a.store.renameTabGroup(f.group, to: "Edited")
        a.edited()
        await a.sync()
        XCTAssertNil(a.store.split(withID: split))
        XCTAssertEqual(onServer(server)[splitName(split)]?.payload.isAlive, true, "Pin is pinned by an older write: its move may still come")
        // The move arrives.
        var moved = onServer(server)[item(pin)]!.payload
        moved.fields["parent"] = SyncField(value: .string("group:\(f.group.uuidString.lowercased())"), stamp: SyncStamp(millis: now + 1, device: "mac-x"))
        moved.fields["sortRank"] = SyncField(value: .string("zz"), stamp: SyncStamp(millis: now + 1, device: "mac-x"))
        server.overwrite(account: "alice", record: SyncWireRecord(recordName: item(pin), payload: moved))
        await a.sync()
        XCTAssertEqual(a.store.split(withID: split)?.tabs.map(\.id), [f.maps, pin])
    }

    func testTwoRecordsClaimingOnePaneTheEarlierNameWins_paneInTwoRecords() async throws {
        let f = try Fixture()
        XCTAssertTrue(f.store.unsplit(f.split))
        let (server, clock, a, _) = await twoMacs(f)
        let first = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, second = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        let now = Int64(clock.date.timeIntervalSince1970 * 1000)
        server.overwrite(account: "alice", record: SyncWireRecord(
            recordName: splitName(second), payload: stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.news, f.wiki, f.maps]), at: now)))
        server.overwrite(account: "alice", record: SyncWireRecord(
            recordName: splitName(first), payload: stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.docs, f.news]), at: now)))
        await a.sync()
        XCTAssertEqual(a.store.split(withID: first)?.tabs.map(\.id), [f.docs, f.news], "the earlier record name keeps News")
        XCTAssertEqual(a.store.split(withID: second)?.tabs.map(\.id), [f.wiki, f.maps], "the later one has the two that are left")
        XCTAssertEqual(tabs(a.store, f.group).count, 4, "each tab once")
        // With one pane left for the later record it would be no split.
        let g = try Fixture()
        XCTAssertTrue(g.store.unsplit(g.split))
        let (server2, clock2, a2, _) = await twoMacs(g)
        let now2 = Int64(clock2.date.timeIntervalSince1970 * 1000)
        server2.overwrite(account: "alice", record: SyncWireRecord(
            recordName: splitName(second), payload: stamped(.tabGroupSplit, splitValues(group: g.group, panes: [g.news, g.wiki]), at: now2)))
        server2.overwrite(account: "alice", record: SyncWireRecord(
            recordName: splitName(first), payload: stamped(.tabGroupSplit, splitValues(group: g.group, panes: [g.docs, g.news]), at: now2)))
        await a2.sync()
        XCTAssertNotNil(a2.store.split(withID: first))
        XCTAssertNil(a2.store.split(withID: second))
        XCTAssertEqual(tabs(a2.store, g.group).count, 4)
    }

    func testACraftedRecordIsKeptAndUnshown_craftedRecordsUnshown() async throws {
        let f = try Fixture()
        XCTAssertTrue(f.store.unsplit(f.split))
        let other = try XCTUnwrap(f.store.createTabGroup(name: "Other", in: f.home))
        XCTAssertTrue(f.store.moveItem(other.id, to: .section(spaceID: f.home, section: .pinned), index: 0))
        let foreign = try XCTUnwrap(f.store.addTab(toGroup: other.groupID, title: "Foreign", url: url("foreign.test"))).id
        let (server, clock, a, _) = await twoMacs(f)
        let now = Int64(clock.date.timeIntervalSince1970 * 1000)
        let crafted: [(String, [String: SyncValue])] = [
            ("one pane", splitValues(group: f.group, panes: [f.news])),
            ("five panes", splitValues(group: f.group, panes: [f.docs, f.news, f.wiki, f.maps, UUID()])),
            ("a repeated pane", splitValues(group: f.group, panes: [f.news, f.news])),
            ("a width that is not finite", splitValues(group: f.group, panes: [f.news, f.wiki], widths: [.number(0.5), .number(.infinity)])),
            ("a negative width", splitValues(group: f.group, panes: [f.news, f.wiki], widths: [.number(1.5), .number(-0.5)])),
            ("a width that is no number", splitValues(group: f.group, panes: [f.news, f.wiki], widths: [.number(0.5), .string("wide")])),
            ("too few widths", splitValues(group: f.group, panes: [f.news, f.wiki], widths: [.number(1)])),
            ("an unknown orientation", splitValues(group: f.group, panes: [f.news, f.wiki], orientation: "diagonal")),
            ("a pane that is no id", ["group": .string(f.group.uuidString), "panes": .array([.string(f.news.uuidString), .number(3)]),
                                      "orientation": .string("horizontal"), "widths": .array([.number(0.5), .number(0.5)])]),
            ("no group", ["panes": .array([.string(f.news.uuidString), .string(f.wiki.uuidString)]),
                          "orientation": .string("horizontal"), "widths": .array([.number(0.5), .number(0.5)])]),
            ("a pane of another group", splitValues(group: f.group, panes: [f.news, foreign])),
            ("panes of another group only", splitValues(group: f.group, panes: [foreign, UUID()])),
        ]
        var names: [String: String] = [:]
        for (what, values) in crafted {
            let name = splitName(UUID())
            names[name] = what
            if what != "a width that is not finite" {
                server.overwrite(account: "alice", record: SyncWireRecord(recordName: name, payload: stamped(.tabGroupSplit, values, at: now)))
            }
        }
        // (A width that is not finite cannot be written as JSON at all: it is checked on the values.)
        XCTAssertNil(SidebarSyncProjection.tabGroupSplit(id: UUID(), values: crafted[3].1))
        await a.sync()
        XCTAssertTrue(a.store.tabGroup(withID: f.group)?.splits.isEmpty == true, "none is shown")
        XCTAssertEqual(tabs(a.store, f.group), [f.docs, f.news, f.wiki, f.maps], "and no tab moved")
        XCTAssertEqual(tabs(a.store, other.groupID), [foreign], "a tab of another group stays in its group")
        a.store.renameTabGroup(f.group, to: "Edited")
        a.edited()
        await a.sync()
        await a.sync()
        for (name, what) in names where what != "a width that is not finite" {
            XCTAssertEqual(onServer(server)[name]?.payload.isAlive, true, "\(what): kept, not tombstoned")
        }
        // A record whose id is a tab's is not shown either.
        server.overwrite(account: "alice", record: SyncWireRecord(
            recordName: splitName(f.docs), payload: stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.news, f.wiki]), at: now)))
        await a.sync()
        XCTAssertTrue(a.store.tabGroup(withID: f.group)?.splits.isEmpty == true)
        XCTAssertNotNil(a.store.tab(withID: f.docs))
        // A stamp no device could have written is quarantined, as for any record.
        let future = SyncRecordPayload(kind: .tabGroupSplit, fields: splitValues(group: f.group, panes: [f.news, f.wiki]).mapValues {
            SyncField(value: $0, stamp: SyncStamp(millis: now + 400 * 24 * 3600 * 1000, device: "mac-x"))
        })
        let name = splitName(UUID())
        server.overwrite(account: "alice", record: SyncWireRecord(recordName: name, payload: future))
        await a.sync()
        XCTAssertNil(a.coordinator.state.records[name])
        XCTAssertTrue(a.store.tabGroup(withID: f.group)?.splits.isEmpty == true)
    }

    func testCanMaterializeIsTheValueCheck() throws {
        let f = try Fixture()
        let good = stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.news, f.wiki]), at: 1)
        XCTAssertTrue(SidebarSyncProjection.canMaterialize(splitName(UUID()), good))
        let bad = stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.news]), at: 1)
        XCTAssertFalse(SidebarSyncProjection.canMaterialize(splitName(UUID()), bad), "never tombstoned for being absent")
        XCTAssertFalse(SidebarSyncProjection.canMaterialize(splitName(f.group), stamped(.tabGroupSplit, splitValues(group: f.group, panes: [f.news, f.wiki]), at: 1)))
    }

    // MARK: Addresses, extensions, the schema, the saved state

    /// Security AE-01: a pane is a group tab record, so the 2 second settle covers it with no new code.
    func testAPanesAddressGoesUpOnlyAfterTwoSeconds_paneAddressSettles() async throws {
        let f = try Fixture()
        let server = InMemorySyncServer()
        let clock = SyncClock()
        let a = Mac("mac-a", server: server, store: f.store, clock: clock)
        await a.sync()
        func uploaded() -> SyncValue? { onServer(server)[item(f.wiki)]?.payload.values["url"] }
        XCTAssertEqual(uploaded(), .string("https://wiki.test/"))
        let redirect = URL(string: "https://wiki.test/callback?code=one-time")!
        f.store.updateTab(f.wiki, url: redirect)
        a.edited()
        await a.sync()
        XCTAssertEqual(uploaded(), .string("https://wiki.test/"), "held")
        let page = URL(string: "https://wiki.test/page")!
        f.store.updateTab(f.wiki, url: page)
        a.edited()
        await a.sync()
        XCTAssertEqual(uploaded(), .string("https://wiki.test/"))
        clock.advance(SidebarSyncCoordinator.groupAddressSettle)
        await a.sync()
        XCTAssertEqual(uploaded(), .string(page.absoluteString))
        XCTAssertFalse(onServer(server).values.contains { $0.payload.values["url"] == .string(redirect.absoluteString) })
        XCTAssertFalse(String(describing: onServer(server)[splitName(f.split)]?.payload).contains("wiki.test"), "the split record holds no address")
    }

    /// Security S-7.
    func testAnExtensionsGroupWithASplitMakesNoRecordOfAnyKind_extensionGroupSplitNoRecords() async throws {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "b")], mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        let home = store.spaces[0].id
        let ids = ["Wiki", "News", "Docs"].map { store.addTab(kind: .today, title: $0, url: url("\($0.lowercased()).test"), in: home).id }
        let row = try XCTUnwrap(store.createTabGroup(name: "Agent", in: home, containing: ids.reversed(), extensionOwnerID: String(repeating: "b", count: 32)))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [ids[1], ids[0]], orientation: .horizontal, in: home)).id
        let records = SidebarSyncProjection.extract(store.makeSnapshot())
        XCTAssertNil(records[splitName(split)])
        XCTAssertNil(records[SyncRecordKind.tabGroup.recordName(for: row.groupID)])
        XCTAssertFalse(records.values.contains { $0.kind == .tabGroupSplit })
        for id in ids { XCTAssertNil(records[item(id)]) }
        let server = InMemorySyncServer()
        let clock = SyncClock()
        let a = Mac("mac-a", server: server, store: store, clock: clock)
        await a.sync()
        XCTAssertFalse(onServer(server).values.contains { $0.payload.kind == .tabGroupSplit || $0.payload.kind == .tabGroup })
        XCTAssertFalse(onServer(server).keys.contains { name in ids.contains { name == item($0) } })
    }

    func testAfterTheHandoverTheSplitRecordGoesUp_handoverSyncsSplit() async throws {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "b")], mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        let home = store.spaces[0].id
        let ids = ["Wiki", "News", "Docs"].map { store.addTab(kind: .today, title: $0, url: url("\($0.lowercased()).test"), in: home).id }
        let row = try XCTUnwrap(store.createTabGroup(name: "Agent", in: home, containing: ids.reversed(), extensionOwnerID: String(repeating: "b", count: 32)))
        let split = try XCTUnwrap(store.createSplit(tabIDs: [ids[1], ids[0]], orientation: .horizontal, in: home)).id
        let server = InMemorySyncServer()
        let clock = SyncClock()
        let a = Mac("mac-a", server: server, store: store, clock: clock)
        await a.sync()
        XCTAssertNil(onServer(server)[splitName(split)])
        // Pinning hands the group over to the person.
        XCTAssertTrue(store.moveItem(row.id, to: .section(spaceID: home, section: .pinned), index: 0))
        XCTAssertNil(store.tabGroup(withID: row.groupID)?.extensionOwnerID)
        a.edited()
        await a.sync()
        XCTAssertEqual(onServer(server)[splitName(split)]?.payload.isAlive, true)
        let b = Mac("mac-b", server: server, clock: clock)
        await b.sync()
        XCTAssertEqual(b.store.split(withID: split)?.tabs.map(\.id), [ids[1], ids[0]])
    }

    /// The record type is not in Production yet: the split records wait, and every other record syncs.
    func testTheRecordWaitsWhileTheSchemaIsNotDeployed_schemaNotDeployedWaits() async throws {
        let f = try Fixture()
        let server = InMemorySyncServer()
        let clock = SyncClock()
        let transport = UndeployedTransport(server: server)
        let a = Mac("mac-a", server: server, store: f.store, clock: clock, transport: transport)
        let outcome = await a.sync()
        XCTAssertEqual(outcome.error?.isSchemaError, true)
        XCTAssertNil(onServer(server)[splitName(f.split)], "not uploaded")
        XCTAssertEqual(a.coordinator.state.records[splitName(f.split)]?.pending, true, "waiting on this Mac")
        XCTAssertEqual(a.coordinator.state.records[splitName(f.split)]?.payload.isAlive, true)
        for id in [f.docs, f.news, f.wiki, f.maps] { XCTAssertNotNil(onServer(server)[item(id)], "the other records synced") }
        XCTAssertNotNil(onServer(server)[SyncRecordKind.tabGroup.recordName(for: f.group)])
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.split, f.maps], "this Mac keeps its split")
        // Another Mac sees the panes as plain tabs meanwhile, and its edits still sync both ways.
        let b = Mac("mac-b", server: server, clock: clock)
        await b.sync()
        XCTAssertEqual(members(b.store, f.group), [f.docs, f.news, f.wiki, f.maps])
        b.store.renameTabGroup(f.group, to: "Renamed")
        b.edited()
        await b.sync()
        await a.sync()
        XCTAssertEqual(a.store.tabGroup(withID: f.group)?.name, "Renamed")
        XCTAssertEqual(members(a.store, f.group), [f.docs, f.split, f.maps], "a remote change does not undo the waiting split")
        XCTAssertEqual(a.coordinator.state.records[splitName(f.split)]?.payload.isAlive, true)
        // Deployed: the record goes up after the retry interval, and the other Mac shows the split.
        transport.deployed = true
        clock.advance(SidebarSyncCoordinator.schemaRetryInterval + 1)
        let retried = await a.sync()
        XCTAssertNil(retried.error)
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, true)
        XCTAssertEqual(a.coordinator.state.records[splitName(f.split)]?.pending, false)
        await b.sync()
        XCTAssertEqual(members(b.store, f.group), [f.docs, f.split, f.maps])
    }

    /// Sync is off by default: a split uploads nothing until the person turns sync on.
    func testWithSyncOffNothingUploads() async throws {
        let f = try Fixture()
        let server = InMemorySyncServer()
        let coordinator = SidebarSyncCoordinator(transport: server.transport(account: "alice"), stateStore: InMemorySyncStateStore(), deviceID: "mac-a")
        coordinator.host = f.store
        XCTAssertFalse(coordinator.isEnabled)
        coordinator.captureLocalChanges()
        _ = await coordinator.sync()
        XCTAssertTrue(onServer(server).isEmpty)
        XCTAssertTrue(coordinator.state.records.isEmpty)
    }

    /// A downgrade on the same Mac: a saved sync state that holds the new kind does not decode in the
    /// older build, which is Off there. Existing behaviour past any new record kind.
    func testASyncStateHoldingTheNewKindLoadsAsOffInTheOlderDecoder_olderStateLoadsOff() async throws {
        let f = try Fixture()
        let server = InMemorySyncServer()
        let clock = SyncClock()
        let a = Mac("mac-a", server: server, store: f.store, clock: clock)
        await a.sync()
        let state = a.coordinator.state
        XCTAssertTrue(state.isActive)
        XCTAssertNotNil(state.records[splitName(f.split)])
        let data = try SyncCoding.encoder.encode(state)
        XCTAssertNil(Frozen1940SyncState.load(data), "does not fully decode there: loads as Off")
        // Without the record it loads there, so it is the new kind and nothing else that does it.
        var without = state
        without.records[splitName(f.split)] = nil
        XCTAssertEqual(Frozen1940SyncState.load(try SyncCoding.encoder.encode(without))?.enabled, true)
        // This build reads its own state back.
        XCTAssertEqual(try SyncCoding.decoder.decode(SidebarSyncState.self, from: data).records[splitName(f.split)], state.records[splitName(f.split)])
        // And the older transport drops the record's payload.
        let payload = try XCTUnwrap(state.records[splitName(f.split)]?.payload.encoded())
        XCTAssertThrowsError(try Frozen1940SyncPayload.decode(payload))
    }

    /// After a downgrade and an upgrade, with sync turned on again: the split records still in
    /// iCloud rebuild each split whose panes are still tabs of its group.
    func testTheSplitComesBackFromICloudAfterADowngradeAndAnUpgrade() async throws {
        let f = try Fixture()
        let (server, clock, _, _) = await twoMacs(f)
        // This Mac's file after the older build saved it: plain tabs, no split, sync Off.
        var downgraded = f.store.makeSnapshot()
        downgraded.tabGroups.groups = downgraded.tabGroups.groups.map { TabGroup(id: $0.id, profileID: $0.profileID, name: $0.name, color: $0.color, tabs: $0.tabs) }
        let store = SidebarStore(mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        store.applySnapshot(downgraded)
        XCTAssertTrue(store.tabGroup(withID: f.group)?.splits.isEmpty == true)
        let again = Mac("mac-a-again", server: server, store: store, clock: clock)
        await again.sync()
        XCTAssertEqual(members(store, f.group), [f.docs, f.split, f.maps])
        XCTAssertEqual(onServer(server)[splitName(f.split)]?.payload.isAlive, true)
    }
}
