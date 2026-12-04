import XCTest
@testable import SidebarModel

/// Clearing browsing data forgets closed tabs (security CL-01): in the store,
/// in a snapshot and in every copy of the sidebar file Darni keeps.
final class ClosedTabClearingTests: XCTestCase {
    private func url(_ string: String) -> URL { URL(string: string)! }

    /// Personal closes Mine (Today) and Pinned; Work closes Theirs.
    private func storeWithClosedTabs() -> (SidebarStore, personal: Profile.ID, work: Profile.ID) {
        let store = SidebarStore()
        let personal = store.activeSpace
        let work = store.addProfile(name: "Work")
        let workSpace = store.spaces(in: work.id).first!
        let mine = store.addTab(kind: .today, title: "Mine", url: url("https://mine.test"), in: personal.id)
        let pinned = store.addTab(kind: .pinned, title: "Pinned", url: url("https://pinned.test"), in: personal.id)
        let theirs = store.addTab(kind: .today, title: "Theirs", url: url("https://theirs.test"), in: workSpace.id)
        [mine, pinned, theirs].forEach { store.closeTab($0.id) }
        return (store, personal.profileID, work.id)
    }

    func testForgettingAllClosedTabsTakesEveryProfiles() {
        let (store, _, _) = storeWithClosedTabs()
        XCTAssertEqual(store.closedTabStack.records.count, 3)
        XCTAssertEqual(store.forgetAllClosedTabs(), 3)
        XCTAssertFalse(store.closedTabStack.canReopen)
        XCTAssertNil(store.reopenMostRecentClosedTab())
        XCTAssertEqual(store.forgetAllClosedTabs(), 0)
    }

    func testForgettingSavesTheSidebarButJournalsNothingForSync() {
        let (store, personal, _) = storeWithClosedTabs()
        var mutations = 0
        store.onDidMutate = { mutations += 1 }
        let journal = store.mutationJournal.allEntries().count
        store.forgetClosedTabs(ofProfile: personal)
        XCTAssertEqual(mutations, 1, "the sidebar file is written")
        XCTAssertEqual(store.mutationJournal.allEntries().count, journal, "closed tabs don't sync")
        store.forgetClosedTabs(ofProfile: personal)
        XCTAssertEqual(mutations, 1, "nothing left: nothing to write")
    }

    func testAClosedFavouriteIsItsStripOwnersWhateverSpaceItWasClosedFrom() {
        let personal = UUID(), work = UUID(), personalSpace = UUID(), workSpace = UUID()
        let profiles = [personalSpace: personal, workSpace: work]
        var stack = ClosedTabStack()
        // A Work favourite closed while a Personal space was on screen.
        stack.push(ClosedTabRecord(tab: Tab(kind: .favorite, title: "Fav", url: url("https://fav.test")), spaceID: personalSpace,
                                   placement: .favorite(profileID: work, index: 0)))
        stack.push(ClosedTabRecord(tab: Tab(kind: .today, title: "Mine", url: url("https://mine.test")), spaceID: personalSpace))

        var personalClear = stack
        XCTAssertEqual(personalClear.forgetForClear(ofProfile: personal) { profiles[$0] }, 1)
        XCTAssertEqual(personalClear.records.map(\.tab.title), ["Fav"], "Work's favourite stays on Personal's clear")
        var workClear = stack
        XCTAssertEqual(workClear.forgetForClear(ofProfile: work) { profiles[$0] }, 1)
        XCTAssertEqual(workClear.records.map(\.tab.title), ["Mine"])
    }

    func testASnapshotForgetsAsTheStoreDoes() {
        let (store, personal, work) = storeWithClosedTabs()
        var snapshot = store.makeSnapshot()
        XCTAssertEqual(snapshot.forgetClosedTabs(ofProfile: personal), 2)
        XCTAssertEqual(snapshot.closedTabStack.records.map(\.tab.title), ["Theirs"])
        XCTAssertEqual(snapshot.forgetClosedTabs(ofProfile: work), 1)
        var all = store.makeSnapshot()
        XCTAssertEqual(all.forgetClosedTabs(ofProfile: nil), 3)
        XCTAssertTrue(all.closedTabStack.records.isEmpty)
    }

    // MARK: Copies of the sidebar file

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-cl01-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func testEveryCopyOfTheSidebarFileForgetsTheProfilesClosedTabsAndKeepsTheRest() throws {
        let (store, personal, _) = storeWithClosedTabs()
        let folder = try folder()
        let sidebar = folder.appendingPathComponent("sidebar.json")
        let iCloud = try SidebarBackup.write(store.makeSnapshot(), besides: sidebar, reason: "before-icloud")
        // A copy from the duplicate-space repair, with a key from a later build.
        // Named as the writers name them (`SidebarBackup.arcTwinRepairCopy`, `corruptCopy`).
        let repair = SidebarBackup.arcTwinRepairCopy(besides: sidebar, stamp: "20261204-120000")
        XCTAssertEqual(repair.lastPathComponent, "sidebar.before-arc-twin-repair-20261204-120000.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(store.makeSnapshot())) as? [String: Any])
        object["fromALaterBuild"] = ["kept": true]
        try JSONSerialization.data(withJSONObject: object).write(to: repair)
        // A damaged file the recovery set aside: left as it is, and said so.
        let corrupt = SidebarBackup.corruptCopy(besides: sidebar, stamp: "1764800000")
        XCTAssertEqual(corrupt.lastPathComponent, "sidebar.corrupt-1764800000.json")
        try Data("{\"closedTabStack\": https://mine.test".utf8).write(to: corrupt)
        // Not a copy of the sidebar: never read.
        let other = folder.appendingPathComponent("History.json")
        try Data("{}".utf8).write(to: other)

        XCTAssertEqual(Set(SidebarBackup.copies(besides: sidebar).map(\.lastPathComponent)),
                       [iCloud.lastPathComponent, repair.lastPathComponent, corrupt.lastPathComponent])

        let result = SidebarBackup.forgetClosedTabs(besides: sidebar, ofProfile: personal)
        XCTAssertEqual(result.count, 4, "Mine and Pinned in each of the two readable copies")
        XCTAssertEqual(Set(result.rewritten.map(\.lastPathComponent)), [iCloud.lastPathComponent, repair.lastPathComponent])
        XCTAssertEqual(result.unreadable.map(\.lastPathComponent), [corrupt.lastPathComponent])

        for copy in [iCloud, repair] {
            let snapshot = try JSONDecoder().decode(SidebarSnapshot.self, from: Data(contentsOf: copy))
            XCTAssertEqual(snapshot.closedTabStack.records.map(\.tab.title), ["Theirs"], copy.lastPathComponent)
            XCTAssertEqual(snapshot.spaces.count, store.spaces.count, "the rest of the copy is as it was")
        }
        let repaired = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: repair)) as? [String: Any])
        XCTAssertEqual((repaired["fromALaterBuild"] as? [String: Bool])?["kept"], true, "what this build doesn't know is kept")
        XCTAssertEqual(try text(corrupt), "{\"closedTabStack\": https://mine.test")

        // Nothing left of Personal's: nothing written again.
        let again = SidebarBackup.forgetClosedTabs(besides: sidebar, ofProfile: personal)
        XCTAssertEqual(again.count, 0)
        XCTAssertTrue(again.rewritten.isEmpty)

        // A clear of every profile takes Work's too.
        let all = SidebarBackup.forgetClosedTabs(besides: sidebar, ofProfile: nil)
        XCTAssertEqual(all.count, 2)
        for copy in [iCloud, repair] {
            // Only the Archive (the person's own list) still names them.
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: copy)) as? [String: Any])
            object["archivedTabs"] = nil
            let text = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
            for host in ["mine.test", "pinned.test", "theirs.test"] {
                XCTAssertFalse(text.contains(host), "\(host) in \(copy.lastPathComponent)")
            }
        }
    }

    func testNoCopiesIsNothingToDo() throws {
        let folder = try folder()
        let result = SidebarBackup.forgetClosedTabs(besides: folder.appendingPathComponent("sidebar.json"), ofProfile: nil)
        XCTAssertEqual(result, SidebarBackup.ClosedTabsForgotten())
    }

    func testATestNeverRewritesThePersonsOwnFolder() {
        // The person's own sidebar file: a test process leaves every copy of it alone (QD-01).
        let own = ShellDataLocation.defaultRoot.appendingPathComponent("sidebar.json")
        XCTAssertEqual(SidebarBackup.forgetClosedTabs(besides: own, ofProfile: nil), SidebarBackup.ClosedTabsForgotten())
        XCTAssertEqual(SidebarBackup.forgetClosedTabs(besides: own, ofProfile: nil, clearsArchive: { _ in true }, deletingDamagedCopies: true),
                       SidebarBackup.ClosedTabsForgotten())
    }

    // MARK: Also clear the Archive

    func testTheArchiveForgetsWhatTheRuleNamesAndAGoneSpacesWhenAsked() {
        let (store, personal, work) = storeWithClosedTabs()
        var snapshot = store.makeSnapshot()
        snapshot.archivedTabs.append(ArchivedTabRecord(tab: Tab(kind: .today, title: "Lost", url: url("https://lost.test")),
                                                       spaceID: UUID(), archivedAt: Date(), reason: .manual))
        store.applySnapshot(snapshot)
        XCTAssertEqual(Set(store.archivedTabs.map(\.tab.title)), ["Mine", "Pinned", "Theirs", "Lost"])

        var mutations = 0
        store.onDidMutate = { mutations += 1 }
        let journal = store.mutationJournal.allEntries().count
        XCTAssertEqual(store.forgetArchivedTabs { $0 == work }, 1)
        XCTAssertEqual(Set(store.archivedTabs.map(\.tab.title)), ["Mine", "Pinned", "Lost"])
        XCTAssertEqual(mutations, 1)
        XCTAssertEqual(store.mutationJournal.allEntries().count, journal, "the Archive doesn't sync")
        XCTAssertEqual(store.forgetArchivedTabs { $0 == nil || $0 == personal }, 3, "a gone space's goes with the profile's")
        XCTAssertTrue(store.archivedTabs.isEmpty)
        XCTAssertEqual(store.forgetArchivedTabs { _ in true }, 0)
        XCTAssertEqual(mutations, 2, "nothing left: nothing to write")
    }

    func testASnapshotForgetsArchivedTabsAsTheStoreDoes() {
        let (store, personal, _) = storeWithClosedTabs()
        var snapshot = store.makeSnapshot()
        XCTAssertEqual(snapshot.forgetArchivedTabs { $0 == personal }, 2)
        XCTAssertEqual(snapshot.archivedTabs.map(\.tab.title), ["Theirs"])
    }

    func testCopiesForgetTheArchiveTheRuleNamesAndAFullClearDeletesDamagedOnes() throws {
        let (store, personal, _) = storeWithClosedTabs()
        let folder = try folder()
        let sidebar = folder.appendingPathComponent("sidebar.json")
        let iCloud = try SidebarBackup.write(store.makeSnapshot(), besides: sidebar, reason: "before-icloud")
        let corrupt = SidebarBackup.corruptCopy(besides: sidebar, stamp: "1764800000")
        try Data("not json".utf8).write(to: corrupt)
        let oddBackup = SidebarBackup.folder(besides: sidebar).appendingPathComponent("sidebar-odd-20261204-000000.json")
        try Data("not json".utf8).write(to: oddBackup)

        // A profile's clear with its tick on: its closed and archived tabs; damaged copies left.
        let mine = SidebarBackup.forgetClosedTabs(besides: sidebar, ofProfile: personal, clearsArchive: { $0 == nil || $0 == personal })
        XCTAssertEqual(mine.count, 2)
        XCTAssertEqual(mine.archived, 2)
        XCTAssertEqual(mine.rewritten.map(\.lastPathComponent), [iCloud.lastPathComponent])
        XCTAssertEqual(Set(mine.unreadable.map(\.lastPathComponent)), [corrupt.lastPathComponent, oddBackup.lastPathComponent])
        XCTAssertEqual(mine.deleted, [])
        let afterMine = try JSONDecoder().decode(SidebarSnapshot.self, from: Data(contentsOf: iCloud))
        XCTAssertEqual(afterMine.archivedTabs.map(\.tab.title), ["Theirs"])
        XCTAssertEqual(afterMine.closedTabStack.records.map(\.tab.title), ["Theirs"])

        // A full clear with the Archive kept: closed tabs only, and the damaged copy goes.
        let all = SidebarBackup.forgetClosedTabs(besides: sidebar, ofProfile: nil, deletingDamagedCopies: true)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.archived, 0)
        XCTAssertEqual(all.deleted.map(\.lastPathComponent), [corrupt.lastPathComponent])
        XCTAssertEqual(all.unreadable.map(\.lastPathComponent), [oddBackup.lastPathComponent], "only a damaged copy the recovery set aside is deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: corrupt.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oddBackup.path))
        let afterAll = try JSONDecoder().decode(SidebarSnapshot.self, from: Data(contentsOf: iCloud))
        XCTAssertEqual(afterAll.archivedTabs.map(\.tab.title), ["Theirs"])
        XCTAssertTrue(afterAll.closedTabStack.records.isEmpty)
    }
}

/// One profile's clear takes its visits from the command bar's history.
final class VisitHistoryClearingTests: XCTestCase {
    func testForgettingAProfilesVisitsKeepsAnotherProfilesPages() {
        let personal = UUID(), work = UUID()
        let now = Date()
        var history = VisitHistory()
        history.recordVisit(url: URL(string: "https://mine.test/")!, title: "Mine", at: now, profileID: personal)
        history.recordVisit(url: URL(string: "https://theirs.test/")!, title: "Theirs", at: now, profileID: work)
        history.recordVisit(url: URL(string: "https://both.test/")!, title: "Both", at: now, profileID: personal)
        history.recordVisit(url: URL(string: "https://both.test/")!, title: "Both", at: now, profileID: work)
        // From before visits kept their profile: the default profile's.
        history.recordVisit(url: URL(string: "https://old.test/")!, title: "Old", at: now)

        XCTAssertEqual(history.forgetVisits(ofProfile: personal, defaultProfileID: personal), 2, "Mine and Old")
        XCTAssertTrue(history.visible(to: personal, defaultProfileID: personal).isEmpty)
        XCTAssertEqual(Set(history.visible(to: work, defaultProfileID: personal).records.values.map(\.title)), ["Theirs", "Both"])
        XCTAssertTrue(history.matches(for: "mine", now: now).isEmpty, "the search index forgot it too")
        XCTAssertTrue(history.matches(for: "old", now: now).isEmpty)
        XCTAssertEqual(history.matches(for: "both", now: now).map(\.record.title), ["Both"])
        XCTAssertEqual(history.forgetVisits(ofProfile: personal, defaultProfileID: personal), 0)
    }
}
