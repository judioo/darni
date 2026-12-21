import XCTest
@testable import SidebarModel

/// "Archive tabs after: Never" and the per-tab "Keep from Auto-Archive".
final class AutoArchiveKeepTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func url(_ host: String) -> URL { URL(string: "https://\(host)")! }

    /// One profile, two spaces, a clock the test moves.
    private final class Fixture {
        let store: SidebarStore
        var clock: Date

        init(start: Date) {
            clock = start
            store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a"), Space(name: "Work", sortRank: "b")])
            store.now = { [unowned self] in clock }
        }

        func today(_ title: String) -> Tab {
            store.addTab(kind: .today, title: title, url: URL(string: "https://\(title.lowercased()).test")!)
        }

        func wait(hours: Double) { clock = clock.addingTimeInterval(hours * 3600) }
    }

    private func roundTrip(_ store: SidebarStore) throws -> SidebarStore {
        let decoded = try JSONDecoder().decode(SidebarSnapshot.self, from: JSONEncoder().encode(store.makeSnapshot()))
        let restored = SidebarStore()
        restored.now = store.now
        restored.applySnapshot(decoded)
        return restored
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    // MARK: Never

    func testNeverIsAChoiceAndTheDefaultStaysTwelveHours() {
        XCTAssertEqual(AutoArchiveThreshold.allCases, [.twelveHours, .oneDay, .sevenDays, .thirtyDays, .never])
        XCTAssertEqual(AutoArchiveThreshold.allCases.map(\.title), ["12 Hours", "24 Hours", "7 Days", "30 Days", "Never"])
        XCTAssertEqual(AutoArchiveThreshold.default, .twelveHours)
        XCTAssertEqual(SidebarStore().autoArchiveThreshold(), .twelveHours)
        XCTAssertNil(AutoArchiveThreshold.never.interval)
        XCTAssertEqual(AutoArchiveThreshold.allCases.compactMap(\.interval), [43_200, 86_400, 604_800, 2_592_000])
    }

    /// Every time has words for inside a sentence. 24 hours reads "1 day" there and "24 Hours"
    /// as a Mac menu title, until the owner chooses one wording for both.
    func testEveryThresholdHasASentenceCasePhrase() {
        XCTAssertEqual(AutoArchiveThreshold.allCases.map(\.phrase), ["12 hours", "1 day", "7 days", "30 days", "Never"])
        XCTAssertEqual(AutoArchiveThreshold.oneDay.phrase, "1 day")
        XCTAssertEqual(AutoArchiveThreshold.oneDay.title, "24 Hours")
        for threshold in AutoArchiveThreshold.allCases {
            XCTAssertFalse(threshold.phrase.isEmpty)
            XCTAssertEqual(threshold.phrase.lowercased(), threshold.title.lowercased() == "24 hours" ? "1 day" : threshold.title.lowercased(),
                           "\(threshold): the phrase is the title in sentence case, but for 24 hours")
            XCTAssertEqual(threshold.phrase.dropFirst(), threshold.phrase.dropFirst().lowercased()[...], "\(threshold): only the first letter may be a capital")
        }
        XCTAssertEqual(AutoArchiveThreshold.default, .twelveHours)
    }

    func testNeverArchivesNothing() {
        let f = Fixture(start: start)
        let idle = f.today("Idle")
        let other = f.today("Other")
        let selected = f.today("Selected")
        f.store.selectTab(selected.id)
        f.store.setAutoArchiveThreshold(.never)
        f.wait(hours: 24 * 400)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [])
        XCTAssertNotNil(f.store.tab(withID: idle.id))
        XCTAssertNotNil(f.store.tab(withID: other.id))
        XCTAssertTrue(f.store.archivedTabs.isEmpty)

        // Back to a time: the idle tabs go at the next check, as with any change of the setting.
        f.store.setAutoArchiveThreshold(.thirtyDays)
        XCTAssertEqual(Set(f.store.autoArchiveIdleTodayTabs()), [idle.id, other.id])
    }

    func testNeverIsPerProfileAndAContainerFollowsItsParent() {
        let f = Fixture(start: start)
        let mine = f.today("Mine")
        f.store.selectTab(f.today("Selected").id)
        let second = f.store.addProfile(name: "Second")
        let theirs = f.store.addTab(kind: .today, title: "Theirs", url: url("theirs.test"), in: f.store.spaces(in: second.id)[0].id)
        f.store.setAutoArchiveThreshold(.never, for: second.id)
        f.wait(hours: 13)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [mine.id], "only the profile set to Never keeps its tabs")
        XCTAssertNotNil(f.store.tab(withID: theirs.id))
        XCTAssertEqual(f.store.autoArchiveThreshold(for: second.id), .never)
    }

    // MARK: The device's own default

    /// The Mac reads 12 hours for a profile with no choice. An app may set its own default
    /// (the iPhone sets 1 day); it applies only where nothing was chosen.
    func testAProfileWithNoChoiceReadsTheStoresDefault() {
        let f = Fixture(start: start)
        XCTAssertEqual(f.store.defaultAutoArchiveThreshold, .twelveHours, "the Mac's default is unchanged")
        let second = f.store.addProfile(name: "Second")
        f.store.setAutoArchiveThreshold(.sevenDays, for: second.id)
        f.store.defaultAutoArchiveThreshold = .oneDay
        XCTAssertEqual(f.store.autoArchiveThreshold(), .oneDay)
        XCTAssertEqual(f.store.autoArchiveThreshold(for: second.id), .sevenDays, "a choice stays a choice")
        XCTAssertEqual(f.store.autoArchiveThresholdByProfile, [second.id: .sevenDays], "the default is not saved as a choice")
    }

    func testTheIdleRuleUsesTheStoresDefault() {
        let f = Fixture(start: start)
        f.store.defaultAutoArchiveThreshold = .oneDay
        let idle = f.today("Idle")
        f.store.selectTab(f.today("Selected").id)
        f.wait(hours: 13)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [], "13 hours is not yet 1 day")
        f.wait(hours: 11)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [idle.id])
    }

    func testTheDefaultIsInNoSnapshotAndNoSyncRecord() throws {
        let f = Fixture(start: start)
        var saves = 0
        f.store.onDidMutate = { saves += 1 }
        let journal = f.store.mutationJournal.allEntries().count
        f.store.defaultAutoArchiveThreshold = .oneDay
        XCTAssertEqual(saves, 0, "setting the default saves nothing")
        XCTAssertEqual(f.store.mutationJournal.allEntries().count, journal, "nothing for sync")
        let snapshot = f.store.makeSnapshot()
        XCTAssertEqual(snapshot.autoArchiveThresholdByProfile, [:])
        let file = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(file.contains("oneDay"), "the file carries no default")
        let records = SidebarSyncProjection.extract(snapshot)
        XCTAssertFalse(records.isEmpty)
        XCTAssertFalse(String(describing: records).contains("oneDay"), "no record carries it")
        XCTAssertEqual(try roundTrip(f.store).autoArchiveThreshold(), .twelveHours, "a store read back has the Mac's default")
    }

    // MARK: Decoding

    func testSavedValuesStillDecodeAndAnUnknownOneIsTheDefault() throws {
        let saved = try JSONDecoder().decode([AutoArchiveThreshold].self,
                                             from: Data(#"["twelveHours","oneDay","sevenDays","thirtyDays","never"]"#.utf8))
        XCTAssertEqual(saved, [.twelveHours, .oneDay, .sevenDays, .thirtyDays, .never])
        let odd = try JSONDecoder().decode([AutoArchiveThreshold].self, from: Data(#"["someday","",42,null,"sevenDays"]"#.utf8))
        XCTAssertEqual(odd, [.twelveHours, .twelveHours, .twelveHours, .twelveHours, .sevenDays])
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([AutoArchiveThreshold.never]), as: UTF8.self), #"["never"]"#)
        XCTAssertNil(AutoArchiveThreshold(rawValue: "someday"))
    }

    /// A sidebar file with a threshold this build does not know loads, with the default for that profile.
    func testASidebarFileWithAnUnknownThresholdStillLoads() throws {
        let store = SidebarStore()
        store.setAutoArchiveThreshold(.sevenDays)
        let text = String(decoding: try JSONEncoder().encode(store.makeSnapshot()), as: UTF8.self)
        XCTAssertTrue(text.contains(#""sevenDays""#))
        let newer = Data(text.replacingOccurrences(of: #""sevenDays""#, with: #""ninetyDays""#).utf8)
        let snapshot = try JSONDecoder().decode(SidebarSnapshot.self, from: newer)
        XCTAssertEqual(snapshot.autoArchiveThresholdByProfile[store.activeProfileID], .twelveHours)
        XCTAssertEqual(snapshot.profiles.map(\.id), store.profiles.map(\.id))
    }

    /// "Never" is saved under a key of its own, so a build from before it (which fails the
    /// whole file on an unknown threshold) still reads the file: that profile is the default there.
    func testNeverSurvivesASnapshotInAFileOlderBuildsRead() throws {
        let store = SidebarStore()
        let second = store.addProfile(name: "Second")
        store.setAutoArchiveThreshold(.never)
        store.setAutoArchiveThreshold(.sevenDays, for: second.id)

        let restored = try roundTrip(store)
        XCTAssertEqual(restored.autoArchiveThreshold(for: store.activeProfileID), .never)
        XCTAssertEqual(restored.autoArchiveThreshold(for: second.id), .sevenDays)

        var file = try json(store.makeSnapshot())
        let thresholds = try XCTUnwrap(file["autoArchiveThresholdByProfile"])
        XCTAssertFalse(String(describing: thresholds).contains("never"), "the key older builds decode holds only values they know")
        XCTAssertTrue(String(describing: thresholds).contains("sevenDays"))
        XCTAssertEqual(file["autoArchiveNeverProfileIDs"] as? [String], [store.activeProfileID.uuidString])

        // What a build from before "Never" makes of it: it ignores the new key.
        file["autoArchiveNeverProfileIDs"] = nil
        let older = try JSONDecoder().decode(SidebarSnapshot.self, from: JSONSerialization.data(withJSONObject: file))
        XCTAssertNil(older.autoArchiveThresholdByProfile[store.activeProfileID], "the default, 12 Hours")
        XCTAssertEqual(older.autoArchiveThresholdByProfile[second.id], .sevenDays)

        // No profile on Never: no new key in the file at all.
        store.setAutoArchiveThreshold(.oneDay)
        XCTAssertNil(try json(store.makeSnapshot())["autoArchiveNeverProfileIDs"])
        XCTAssertEqual(try roundTrip(store).autoArchiveThreshold(for: store.activeProfileID), .oneDay)
    }

    // MARK: Keep from Auto-Archive

    func testAKeptTabStaysWhileTheIdleTabBesideItGoes() {
        let f = Fixture(start: start)
        let kept = f.today("Kept")
        let idle = f.today("Idle")
        f.store.selectTab(f.today("Selected").id)
        XCTAssertEqual(f.store.setKeptFromAutoArchive(true, for: [kept.id]), [kept.id])
        XCTAssertTrue(f.store.isKeptFromAutoArchive(kept.id))
        XCTAssertFalse(f.store.isKeptFromAutoArchive(idle.id))

        f.wait(hours: 13)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [idle.id])
        XCTAssertNotNil(f.store.tab(withID: kept.id))
        f.wait(hours: 24 * 90)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [], "whatever the profile's setting, however long")
        f.store.setAutoArchiveThreshold(.thirtyDays)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [])

        // Let go again: the profile's rule applies from the next check.
        XCTAssertEqual(f.store.setKeptFromAutoArchive(false, for: [kept.id]), [kept.id])
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [kept.id])
        XCTAssertEqual(f.store.archivedTabs.last?.reason, .auto)
    }

    func testArchiveCloseAndClearStillTakeAKeptTab() throws {
        let f = Fixture(start: start)
        let archived = f.today("Archived"), closed = f.today("Closed"), cleared = f.today("Cleared")
        f.store.setKeptFromAutoArchive(true, for: [archived.id, closed.id, cleared.id])

        let record = try XCTUnwrap(f.store.archiveTab(archived.id), "Archive Tab by hand")
        XCTAssertEqual(record.reason, .manual)
        XCTAssertNil(f.store.tab(withID: archived.id))

        f.store.closeTab(closed.id)
        XCTAssertNil(f.store.tab(withID: closed.id))

        XCTAssertEqual(f.store.clearTodayTabs(), [cleared.id], "Clear Unpinned Tabs")
        XCTAssertNil(f.store.tab(withID: cleared.id))
    }

    func testRestoringFromTheArchiveClearsTheMark() throws {
        let f = Fixture(start: start)
        let tab = f.today("Page")
        f.store.setKeptFromAutoArchive(true, for: [tab.id])
        f.store.archiveTab(tab.id)
        XCTAssertEqual(f.store.archivedTabs.last?.tab.isKeptFromAutoArchive, true, "the record is the tab as it was")
        let restored = try XCTUnwrap(f.store.restoreArchivedTab(tab.id))
        XCTAssertFalse(restored.isKeptFromAutoArchive)
        XCTAssertFalse(f.store.isKeptFromAutoArchive(tab.id))

        // Under the clock again.
        f.store.selectTab(f.today("Selected").id)
        f.wait(hours: 13)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [tab.id])
    }

    /// Undo Clear and Reopen Closed Tab put a tab back as it was, its mark too.
    func testAnUndoBringsTheMarkBack() throws {
        let f = Fixture(start: start)
        let cleared = f.today("Cleared")
        f.store.setKeptFromAutoArchive(true, for: [cleared.id])
        let ids = f.store.clearTodayTabs()
        XCTAssertEqual(f.store.restoreClearedTabs(ids).map(\.id), [cleared.id])
        XCTAssertTrue(f.store.isKeptFromAutoArchive(cleared.id))

        let closed = f.today("Closed")
        f.store.setKeptFromAutoArchive(true, for: [closed.id])
        f.store.closeTab(closed.id)
        let reopened = try XCTUnwrap(f.store.reopenMostRecentClosedTab())
        XCTAssertEqual(reopened.title, "Closed")
        XCTAssertTrue(f.store.isKeptFromAutoArchive(reopened.id))
    }

    func testTheMarkStaysThroughAPinAndAnUnpin() {
        let f = Fixture(start: start)
        let tab = f.today("Page")
        f.store.selectTab(f.today("Selected").id)
        f.store.setKeptFromAutoArchive(true, for: [tab.id])
        XCTAssertTrue(f.store.pinTab(tab.id))
        XCTAssertEqual(f.store.tab(withID: tab.id)?.isKeptFromAutoArchive, true)
        XCTAssertFalse(f.store.isKeptFromAutoArchive(tab.id), "a pinned tab shows no mark: it is never archived by the clock anyway")
        XCTAssertNil(f.store.autoArchiveKeepChoice(for: [tab.id]))
        XCTAssertTrue(f.store.unpinTab(tab.id))
        XCTAssertTrue(f.store.isKeptFromAutoArchive(tab.id))
        f.wait(hours: 13)
        XCTAssertEqual(f.store.autoArchiveIdleTodayTabs(), [])
    }

    func testOnlyPlainTodayTabsTakeTheMark() throws {
        let f = Fixture(start: start)
        let today = f.today("Today")
        let pinned = f.store.addTab(kind: .pinned, title: "Pinned", url: url("pinned.test"))
        let favorite = f.store.addTab(kind: .favorite, title: "Favorite", url: url("favorite.test"))
        let left = f.today("Left"), right = f.today("Right")
        XCTAssertNotNil(f.store.createSplit(tabIDs: [left.id, right.id], orientation: .horizontal))
        let grouped = f.today("Grouped")
        XCTAssertNotNil(f.store.createTabGroup(name: "Group", containing: [grouped.id]))

        for id in [pinned.id, favorite.id, left.id, right.id, grouped.id, UUID()] {
            XCTAssertFalse(f.store.canKeepFromAutoArchive(id))
            XCTAssertNil(f.store.autoArchiveKeepChoice(for: [id]))
        }
        XCTAssertTrue(f.store.canKeepFromAutoArchive(today.id))
        let everything = [today.id, pinned.id, favorite.id, left.id, grouped.id]
        XCTAssertEqual(f.store.setKeptFromAutoArchive(true, for: everything), [today.id])
        XCTAssertEqual(f.store.tab(withID: pinned.id)?.isKeptFromAutoArchive, false)
        XCTAssertEqual(f.store.tab(withID: favorite.id)?.isKeptFromAutoArchive, false)
        XCTAssertEqual(f.store.setKeptFromAutoArchive(true, for: everything), [], "nothing left to change")
    }

    func testTheMenuChoiceAndItsTitles() {
        let f = Fixture(start: start)
        let a = f.today("A"), b = f.today("B"), c = f.today("C")
        let pinned = f.store.addTab(kind: .pinned, title: "Pinned", url: url("pinned.test"))

        XCTAssertEqual(f.store.autoArchiveKeepChoice(for: [a.id]), AutoArchiveKeepChoice(tabIDs: [a.id], keeps: true))
        XCTAssertEqual(f.store.autoArchiveKeepChoice(for: [a.id])?.title, "Keep from Auto-Archive")
        XCTAssertEqual(f.store.autoArchiveKeepChoice(for: [a.id, b.id, c.id, pinned.id])?.title, "Keep 3 Tabs from Auto-Archive")
        XCTAssertNil(f.store.autoArchiveKeepChoice(for: [pinned.id]))
        XCTAssertNil(f.store.autoArchiveKeepChoice(for: []))

        // Some kept already: it keeps the rest, and N counts those.
        XCTAssertEqual(f.store.toggleKeptFromAutoArchive(for: [a.id])?.keeps, true)
        XCTAssertEqual(f.store.autoArchiveKeepChoice(for: [a.id])?.title, "Allow Auto-Archive")
        let mixed = f.store.autoArchiveKeepChoice(for: [a.id, b.id, c.id])
        XCTAssertEqual(mixed, AutoArchiveKeepChoice(tabIDs: [b.id, c.id], keeps: true))
        XCTAssertEqual(mixed?.title, "Keep 2 Tabs from Auto-Archive")
        XCTAssertEqual(f.store.autoArchiveKeepChoice(for: [a.id, b.id])?.title, "Keep from Auto-Archive", "one tab left to keep")

        // All kept: the way back, for all of them.
        f.store.toggleKeptFromAutoArchive(for: [a.id, b.id, c.id])
        XCTAssertEqual([a, b, c].map { f.store.isKeptFromAutoArchive($0.id) }, [true, true, true])
        let all = f.store.autoArchiveKeepChoice(for: [a.id, b.id, c.id, pinned.id])
        XCTAssertEqual(all, AutoArchiveKeepChoice(tabIDs: [a.id, b.id, c.id], keeps: false))
        XCTAssertEqual(all?.title, "Allow Auto-Archive for 3 Tabs")
        f.store.toggleKeptFromAutoArchive(for: [a.id, b.id, c.id])
        XCTAssertEqual([a, b, c].map { f.store.isKeptFromAutoArchive($0.id) }, [false, false, false])
        XCTAssertNil(f.store.toggleKeptFromAutoArchive(for: [pinned.id]))
    }

    /// The command bar lists the commands that can run now: one of the two rows, or neither.
    func testTheCommandBarOffersOneOfTheTwoRows() {
        let f = Fixture(start: start)
        let tab = f.today("Page")
        f.store.selectTab(tab.id)
        func rows() -> [String] {
            let context = CommandBarContext(store: f.store, isSidebarVisible: true, closedTabStack: ClosedTabStack())
            return AppCommandRegistry.all(in: context).filter { [.keepFromAutoArchive, .allowAutoArchive].contains($0.action) }
                .map { "\($0.id): \($0.title)" }
        }
        XCTAssertEqual(rows(), ["keep-from-auto-archive: Keep from Auto-Archive"])
        f.store.setKeptFromAutoArchive(true, for: [tab.id])
        XCTAssertEqual(rows(), ["allow-auto-archive: Allow Auto-Archive"])
        f.store.pinTab(tab.id)
        XCTAssertEqual(rows(), [], "a pinned tab: neither")
        f.store.unpinTab(tab.id)
        XCTAssertEqual(rows(), ["allow-auto-archive: Allow Auto-Archive"], "the mark stayed")
    }

    func testSettingAndClearingTheMarkSavesButJournalsNothingForSync() {
        let f = Fixture(start: start)
        let tab = f.today("Page")
        let before = f.store.mutationJournal.allEntries().count
        var saves = 0
        f.store.onDidMutate = { saves += 1 }
        f.store.setKeptFromAutoArchive(true, for: [tab.id])
        XCTAssertEqual(saves, 1)
        f.store.setKeptFromAutoArchive(true, for: [tab.id])
        XCTAssertEqual(saves, 1, "no change: no save")
        f.store.setKeptFromAutoArchive(false, for: [tab.id])
        XCTAssertEqual(saves, 2)
        XCTAssertEqual(f.store.mutationJournal.allEntries().count, before, "this Mac's state: nothing for sync")
    }

    // MARK: Saved file

    func testTheMarkRoundTripsThroughCodableAndIsLeftOutWhenOff() throws {
        var tab = Tab(kind: .today, title: "Page", url: url("page.test"))
        XCTAssertFalse(tab.isKeptFromAutoArchive)
        XCTAssertNil(try json(tab)["keepFromAutoArchive"], "left out when off: the file is as older builds wrote it")

        tab.isKeptFromAutoArchive = true
        XCTAssertEqual(try json(tab)["keepFromAutoArchive"] as? Bool, true)
        let decoded = try JSONDecoder().decode(Tab.self, from: JSONEncoder().encode(tab))
        XCTAssertTrue(decoded.isKeptFromAutoArchive)
        XCTAssertEqual(decoded, tab)
    }

    func testAnOldFileWithoutTheKeyDecodesAsNotKept() throws {
        // A Today tab as a build from before the option saved it.
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"today","title":"Page","url":"https://page.test","faviconToken":"P","isUnread":false,"sortRank":"a","lastActiveAt":700000000}"#
        let tab = try JSONDecoder().decode(Tab.self, from: Data(old.utf8))
        XCTAssertFalse(tab.isKeptFromAutoArchive)
        XCTAssertEqual(tab.title, "Page")
        // A value that is no Bool is not kept either, and the tab still loads.
        let odd = old.replacingOccurrences(of: #""sortRank":"a""#, with: #""sortRank":"a","keepFromAutoArchive":"yes""#)
        XCTAssertFalse(try JSONDecoder().decode(Tab.self, from: Data(odd.utf8)).isKeptFromAutoArchive)
    }

    func testTheMarkSurvivesTheSidebarFile() throws {
        let f = Fixture(start: start)
        let kept = f.today("Kept"), idle = f.today("Idle")
        f.store.setKeptFromAutoArchive(true, for: [kept.id])
        let restored = try roundTrip(f.store)
        XCTAssertTrue(restored.isKeptFromAutoArchive(kept.id))
        XCTAssertFalse(restored.isKeptFromAutoArchive(idle.id))
        restored.selectTab(restored.addTab(kind: .today, title: "Selected", url: url("selected.test")).id)
        f.wait(hours: 13)
        XCTAssertEqual(restored.autoArchiveIdleTodayTabs(), [idle.id])
    }

    // MARK: Sync

    /// Today tabs and the archive are each Mac's own, so the mark is too: it is in no
    /// record (no new field on the item record, no record of its own), a sync leaves
    /// it where it is, and a record from another Mac cannot set it.
    func testTheMarkStaysOnThisMacThroughASync() throws {
        let f = Fixture(start: start)
        let space = f.store.activeSpaceID
        let today = f.today("Today")
        let pinned = f.today("Pinned")
        let left = f.today("Left"), right = f.today("Right")
        f.store.setKeptFromAutoArchive(true, for: [today.id, pinned.id, left.id])
        XCTAssertTrue(f.store.pinTab(pinned.id))
        let split = try XCTUnwrap(f.store.createSplit(tabIDs: [left.id, right.id], orientation: .horizontal))
        XCTAssertTrue(f.store.moveItem(split.id, to: .section(spaceID: space, section: .pinned), index: 0))
        XCTAssertEqual(f.store.split(withID: split.id)?.tabs.first?.isKeptFromAutoArchive, true)

        let snapshot = f.store.makeSnapshot()
        let records = SidebarSyncProjection.extract(snapshot)
        XCTAssertNotNil(records[SyncRecordKind.item.recordName(for: pinned.id)])
        XCTAssertNotNil(records[SyncRecordKind.item.recordName(for: split.id)])
        XCTAssertNil(records[SyncRecordKind.item.recordName(for: today.id)], "a Today tab has no record")
        for (name, body) in records {
            XCTAssertFalse(SyncValue.object(body.values).canonicalText.contains("keepFromAutoArchive"), name)
        }

        // The same records back onto this Mac: every mark where it was.
        let stamp = SyncStamp(millis: 1, device: "A")
        var payloads = records.mapValues { SyncRecordPayload(kind: $0.kind, fields: $0.values.mapValues { SyncField(value: $0, stamp: stamp) }) }
        let applied = SidebarSyncProjection.apply(payloads, onto: snapshot)
        XCTAssertEqual(applied.tabsByID[today.id]?.isKeptFromAutoArchive, true)
        XCTAssertEqual(applied.tabsByID[pinned.id]?.isKeptFromAutoArchive, true)
        XCTAssertEqual(applied.tabsByID[pinned.id]?.kind, .pinned)
        XCTAssertEqual(applied.splitsByID[split.id]?.tabs.map(\.isKeptFromAutoArchive), [true, false])

        // Another Mac gets the pinned tab and the split without it.
        let other = SidebarSyncProjection.apply(payloads, onto: SidebarStore().makeSnapshot())
        XCTAssertEqual(other.tabsByID[pinned.id]?.isKeptFromAutoArchive, false)
        XCTAssertEqual(other.splitsByID[split.id]?.tabs.map(\.isKeptFromAutoArchive), [false, false])

        // A record that carries the key (it is data from another Mac) sets nothing here.
        let name = SyncRecordKind.item.recordName(for: split.id)
        guard case .array(let panes)? = payloads[name]?.fields["tabs"]?.value else { return XCTFail("no panes") }
        let marked = panes.map { pane -> SyncValue in
            guard case .object(var fields) = pane else { return pane }
            fields["keepFromAutoArchive"] = .bool(true)
            return .object(fields)
        }
        payloads[name]?.fields["tabs"] = SyncField(value: .array(marked), stamp: SyncStamp(millis: 2, device: "B"))
        payloads[SyncRecordKind.item.recordName(for: pinned.id)]?.fields["keepFromAutoArchive"] = SyncField(value: .bool(true), stamp: stamp)
        let crafted = SidebarSyncProjection.apply(payloads, onto: SidebarStore().makeSnapshot())
        XCTAssertEqual(crafted.splitsByID[split.id]?.tabs.map(\.isKeptFromAutoArchive), [false, false])
        XCTAssertEqual(crafted.tabsByID[pinned.id]?.isKeptFromAutoArchive, false)
        XCTAssertEqual(SidebarSyncProjection.apply(payloads, onto: snapshot).splitsByID[split.id]?.tabs.map(\.isKeptFromAutoArchive), [true, false])
    }

    // MARK: Little Darni

    func testLittleDarniNeverKeepsTheWindows() {
        let store = SidebarStore.sample()
        let begin = Date(timeIntervalSince1970: 1_000_000)
        let old = store.createLittleArcWindow(url: url("a.example"), at: begin)
        let other = store.createLittleArcWindow(url: url("b.example"), at: begin)
        let later = begin.addingTimeInterval(400 * 86_400)
        XCTAssertEqual(store.autoArchiveIdleLittleArcWindows(referenceDate: later, after: .never), [])
        XCTAssertNotNil(store.littleArcWindow(withID: old.id))
        XCTAssertNotNil(store.littleArcWindow(withID: other.id))
        XCTAssertTrue(store.littleArcArchivedWindows.isEmpty)

        // A time still archives, the key window excepted.
        XCTAssertEqual(store.autoArchiveIdleLittleArcWindows(referenceDate: later, after: .thirtyDays, keeping: [other.id]), [old.id])
        XCTAssertNotNil(store.littleArcWindow(withID: other.id))
    }

    func testLittleDarniNeverIsSavedAndAnUnknownValueIsTheDefault() throws {
        let suite = "rearc-keep-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { ScratchDefaults.remove(named: suite, from: defaults) }
        XCTAssertEqual(LittleArcArchivePreference.load(from: defaults), .oneDay)
        LittleArcArchivePreference.save(.never, to: defaults)
        XCTAssertEqual(defaults.string(forKey: LittleArcArchivePreference.defaultsKey), "never")
        XCTAssertEqual(LittleArcArchivePreference.load(from: defaults), .never)
        defaults.set("someday", forKey: LittleArcArchivePreference.defaultsKey)
        XCTAssertEqual(LittleArcArchivePreference.load(from: defaults), .oneDay)
    }

    // MARK: Words

    func testTheSettingsTextNamesNeverAndThePerTabOption() {
        XCTAssertTrue(AutoArchiveThreshold.settingsInfo.contains("Never"))
        XCTAssertTrue(AutoArchiveThreshold.settingsInfo.contains("Keep from Auto-Archive"))
        XCTAssertTrue(AutoArchiveThreshold.settingsInfo.contains("Each profile has its own setting"))
        XCTAssertEqual(AutoArchiveKeepChoice.indicatorHelp, "Kept from Auto-Archive")
    }
}
