import XCTest
@testable import SidebarModel

/// Security RC-0.1.0-564: pages and Boosts stay in the container they belong to.
final class ContainerRoutingSecurityTests: XCTestCase {
    private func url(_ host: String) -> URL { URL(string: "https://\(host)/")! }

    /// S-01, S-03: a page made in another container (a Little ReArc's popup or "Open Link
    /// in New Tab") lands in a space of that container, never in the active space.
    func testNewTabsFromAnotherContainerLandInThatContainersSpace() {
        let store = SidebarStore(spaces: [Space(name: "Personal")])
        let personal = store.spaces[0]
        let work = store.addProfile(name: "Work")
        let workSpace = store.spaces.first { $0.profileID == work.id }!
        let workSecond = store.addSpace(name: "Work 2", profileID: work.id)
        XCTAssertEqual(store.activeSpaceID, personal.id)

        XCTAssertEqual(store.space(forNewTabIn: work.id), workSpace.id, "the profile's first space")
        XCTAssertEqual(store.space(forNewTabIn: work.id, preferring: workSecond.id), workSecond.id, "the opener's space")
        XCTAssertEqual(store.space(forNewTabIn: work.id, preferring: personal.id), workSpace.id,
                       "an opener space in another profile is not used")
        XCTAssertEqual(store.space(forNewTabIn: personal.profileID), personal.id, "the active space when it matches")

        let tab = store.addTab(kind: .today, title: "Sign in", url: url("corp.test"), in: store.space(forNewTabIn: work.id))
        XCTAssertEqual(store.spaces.first { $0.id == store.spaceContaining(tabID: tab.id) }?.profileID, work.id)

        let orphan = store.addProfile(name: "Empty", createInitialSpace: false)
        XCTAssertNil(store.space(forNewTabIn: orphan.id), "no space: the caller declines")
    }

    /// S-04: a favourite left open in container A keeps A's Boosts after a switch to B.
    func testBackgroundFavouritesKeepTheirOwnContainersBoosts() {
        let store = SidebarStore(spaces: [Space(name: "Personal")])
        let personal = store.activeProfileID
        XCTAssertNil(store.addBoost(BoostPackage.newStyle(name: "Personal", hostScope: [BoostHostRule(host: "mail.test")], css: "a{color:red}")))
        let favourite = store.addTab(kind: .favorite, title: "Mail", url: url("mail.test"))
        XCTAssertEqual(store.favoriteOwner(of: favourite.id), personal)

        let work = store.addProfile(name: "Work")
        store.selectProfile(work.id)
        XCTAssertEqual(store.activeProfileID, work.id)
        XCTAssertNil(store.addBoost(BoostPackage.newStyle(name: "Work", hostScope: [BoostHostRule(host: "mail.test")], css: "a{color:blue}")))

        let entries = store.activeBoostEntries(for: favourite)
        XCTAssertEqual(entries.map(\.css), ["a{color:red}"], "the favourite's own profile, not the active one")
    }

    /// S-05: a space whose container was deleted elsewhere keeps its own container.
    func testASpaceWhoseProfileIsMissingKeepsItsOwnContainer() {
        let store = SidebarStore(spaces: [Space(name: "Personal")])
        let personal = store.activeProfileID
        let banking = store.addProfile(name: "Banking")
        let bankSpace = store.spaces.first { $0.profileID == banking.id }!

        // Another Mac deleted the Banking container: its profile record is gone from sync.
        var records = SidebarSyncProjection.extract(store.makeSnapshot())
        records[SyncRecordKind.profile.recordName(for: banking.id)] = nil
        let payloads = records.mapValues { body in
            SyncRecordPayload(kind: body.kind, fields: body.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "B")) })
        }
        let applied = SidebarSyncProjection.apply(payloads, onto: store.makeSnapshot())
        let space = applied.spaces.first { $0.id == bankSpace.id }
        XCTAssertEqual(space?.profileID, banking.id, "never moved into another container")
        XCTAssertNotEqual(space?.profileID, personal)
        XCTAssertEqual(applied.profiles.first { $0.id == banking.id }?.name, "Banking", "the local profile comes back")

        // The local loader does the same for a sidebar.json naming an unknown profile.
        var snapshot = store.makeSnapshot()
        snapshot.profiles.removeAll { $0.id == banking.id }
        let reloaded = SidebarStore(spaces: [Space(name: "Other")])
        reloaded.applySnapshot(snapshot)
        XCTAssertEqual(reloaded.spaces.first { $0.id == bankSpace.id }?.profileID, banking.id)
        XCTAssertEqual(reloaded.profile(withID: banking.id)?.name, "Recovered Container")
    }

    /// S-06: the shell's command-bar history is kept per container.
    func testCommandBarHistoryIsPerContainer() throws {
        let personal = UUID(), work = UUID()
        var history = VisitHistory()
        history.recordVisit(url: url("intranet.corp.test"), title: "Intranet", at: Date(), profileID: work)
        history.recordVisit(url: url("news.test"), title: "News", at: Date(), profileID: personal)
        history.recordVisit(url: url("news.test"), title: "News", at: Date(), profileID: work)
        history.recordVisit(url: url("legacy.test"), title: "Old", at: Date())
        let seenByPersonal = history.visible(to: personal, defaultProfileID: personal)
        XCTAssertNil(seenByPersonal.record(for: url("intranet.corp.test")), "never completes to another container's hosts")
        XCTAssertNotNil(seenByPersonal.record(for: url("news.test")))
        XCTAssertNotNil(seenByPersonal.record(for: url("legacy.test")), "older records stay with the first profile")
        let seenByWork = history.visible(to: work, defaultProfileID: personal)
        XCTAssertNotNil(seenByWork.record(for: url("intranet.corp.test")))
        XCTAssertNil(seenByWork.record(for: url("legacy.test")))
        XCTAssertEqual(DomainCompletion.complete("intra", candidates: DomainCompletion.candidates(history: seenByPersonal)), nil)
        // Records saved before this keep decoding.
        let old = try JSONDecoder().decode(VisitHistory.self, from: Data(#"{"records":{"https://a.test":{"url":"https://a.test","title":"A","visitCount":1,"firstVisit":0,"lastVisit":0}}}"#.utf8))
        XCTAssertNil(old.records.values.first?.profileIDs)
    }

    /// S-07: deleting a container takes its Little ReArc windows with it, and a restored
    /// sidebar never keeps one whose profile is gone.
    func testDeletingAContainerForgetsItsLittleReArcs() {
        let store = SidebarStore(spaces: [Space(name: "Personal")])
        let client = store.addProfile(name: "Client X", createInitialSpace: false)
        let open = store.createLittleArcWindow(url: url("client.test"), profileID: client.id)
        let archived = store.createLittleArcWindow(url: url("client.test"), profileID: client.id)
        store.archiveLittleArcWindow(id: archived.id, reason: .manual)
        let mine = store.createLittleArcWindow(url: url("mine.test"))
        XCTAssertNil(store.deleteProfile(client.id))
        XCTAssertNil(store.littleArcWindow(withID: open.id))
        XCTAssertFalse(store.littleArcArchivedWindows.contains { $0.window.id == archived.id })
        XCTAssertNotNil(store.littleArcWindow(withID: mine.id))

        let other = store.addProfile(name: "Other", createInitialSpace: false)
        let orphan = store.createLittleArcWindow(url: url("x.test"), profileID: other.id)
        var snapshot = store.makeSnapshot()
        snapshot.profiles.removeAll { $0.id == other.id }
        let reloaded = SidebarStore(spaces: [Space(name: "New")])
        reloaded.applySnapshot(snapshot)
        XCTAssertNil(reloaded.littleArcWindow(withID: orphan.id))
        XCTAssertNotNil(reloaded.littleArcWindow(withID: mine.id))
    }
}
