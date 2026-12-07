import SidebarModel
import XCTest
@testable import ReArc

/// The engine says a tab's address and title again whenever a load of its page ends (a frame
/// of it loads, or it reloads itself), and the model treats that as a navigation commit
/// (`handleTabNavigationCommit`). Until t3/journal-real-changes each of those journalled an
/// `upsertItem` of the unchanged tab, saved `sidebar.json` and wrote `History.json` again with
/// the same bytes. A commit that changes nothing now writes nothing; a real navigation and a
/// real visit are journalled, recorded and saved exactly as before.
final class JournalRealChangeShellTests: XCTestCase {
    private struct Shell {
        let model: BrowserViewModel
        let persistence: SidebarFilePersistence
        let sidebarFile: URL
        let historyFile: URL
        let tab: Tab
        let background: Tab
    }

    private func shell() throws -> Shell {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-journal-real-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let tab = store.addTab(kind: .today, title: "Shown", url: URL(string: "https://shown.example/")!)
        let background = store.addTab(kind: .today, title: "Dashboard", url: URL(string: "https://dashboard.example/status")!)
        store.selectTab(tab.id)
        let sidebarFile = directory.appendingPathComponent("sidebar.json")
        let persistence = SidebarFilePersistence(fileURL: sidebarFile)
        let model = BrowserViewModel(store: store, persistence: persistence, syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let historyFile = try XCTUnwrap(model.historyFileURL)
        XCTAssertEqual(historyFile, directory.appendingPathComponent("History.json"))
        return Shell(model: model, persistence: persistence, sidebarFile: sidebarFile, historyFile: historyFile, tab: tab, background: background)
    }

    /// Both files as they are once everything waiting has been written.
    private func settle(_ shell: Shell) throws -> (sidebar: Data, history: Data, historyWritten: Date) {
        shell.persistence.flush()
        shell.model.saveVisitHistory()
        let written = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: shell.historyFile.path)[.modificationDate] as? Date)
        return (try Data(contentsOf: shell.sidebarFile), try Data(contentsOf: shell.historyFile), written)
    }

    private func sequence(_ shell: Shell) -> UInt64 { shell.model.store.mutationJournal.allEntries().last?.sequence ?? 0 }

    /// The newest journal entry a saved sidebar knows of, flushed to sync or still in its tail.
    private static func highestSequence(_ look: OwnerJournalSave.Look) -> UInt64 {
        max(look.lastFlushedSequence, look.tail.map(\.sequence).max() ?? 0)
    }

    /// "A load end with no change writes nothing."
    func testALoadEndThatChangesNothingWritesNothing() throws {
        let shell = try shell()
        let page = shell.background.url
        // The page's first commit and its load stop: a real visit, a real title.
        shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: page, title: nil)
        shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: page, title: "Dashboard")
        XCTAssertEqual(shell.model.visitHistory.record(for: page)?.visitCount, 1)
        let before = try settle(shell)
        XCTAssertNil(shell.model.historySaveWorkItem)
        let journal = sequence(shell)
        let saved = shell.model.store.makeSnapshot()
        guard case .look(let look) = OwnerJournalSave.read(before.sidebar) else { return XCTFail("the sidebar file is not read") }

        // An hour of an idle Mac: the page's load ends again every five minutes, with the
        // address and title it has (the load stop gives both; a commit may give no title).
        for _ in 0..<12 {
            shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: page, title: "Dashboard")
            shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: page, title: nil)
            shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: page, title: "")
        }
        XCTAssertEqual(sequence(shell), journal, "an unchanged tab was journalled")
        XCTAssertNil(shell.model.historySaveWorkItem, "a history save was scheduled for a visit that did not change")
        XCTAssertEqual(shell.model.store.makeSnapshot(), saved)
        XCTAssertEqual(shell.model.visitHistory.record(for: page)?.visitCount, 1, "a load end is not a visit")

        // Past the sidebar's delay (0.35 s) and the history's (1 s): nothing was waiting to be written.
        let waited = expectation(description: "the save delays")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { waited.fulfill() }
        wait(for: [waited], timeout: 10)
        shell.model.historySaveQueue.sync {}
        XCTAssertEqual(try Data(contentsOf: shell.sidebarFile), before.sidebar, "sidebar.json was written again")
        let historyWritten = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: shell.historyFile.path)[.modificationDate] as? Date)
        XCTAssertEqual(historyWritten, before.historyWritten, "History.json was written again")
        XCTAssertEqual(try Data(contentsOf: shell.historyFile), before.history)

        // And a save forced now is the same data, journal and all: not even the owner-data
        // watch's journal save (`OwnerJournalSave`), which this commit used to be.
        shell.persistence.flush()
        guard case .look(let after) = OwnerJournalSave.read(try Data(contentsOf: shell.sidebarFile)) else { return XCTFail("not read") }
        XCTAssertEqual(after.restDigest, look.restDigest, "everything but the journal's three fields")
        XCTAssertEqual(Self.highestSequence(after), Self.highestSequence(look), "and the journal has no entry more")
    }

    /// "A real navigation still journals and records."
    func testARealNavigationStillJournalsAndRecords() throws {
        let shell = try shell()
        let first = shell.background.url
        shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: first, title: "Dashboard")
        _ = try settle(shell)
        let journal = sequence(shell)

        // Another address.
        let second = URL(string: "https://dashboard.example/reports")!
        shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: second, title: nil)
        var journalled = shell.model.store.mutationJournal.allEntries().filter { $0.sequence > journal }.map(\.mutation)
        XCTAssertEqual(journalled, [.upsertItem(id: shell.background.id)], "the commit of another address")
        XCTAssertEqual(shell.model.store.tab(withID: shell.background.id)?.url, second)
        XCTAssertEqual(shell.model.store.tab(withID: shell.background.id)?.title, "Dashboard", "the commit gave no title: the tab keeps its own")
        XCTAssertEqual(shell.model.visitHistory.record(for: second)?.visitCount, 1)
        XCTAssertNotNil(shell.model.historySaveWorkItem, "the visit is to be saved")

        // Its load stop, with the page's title: one more change to the tab, and to the visit.
        shell.model.saveVisitHistory()
        XCTAssertNil(shell.model.historySaveWorkItem)
        shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: second, title: "Reports")
        journalled = shell.model.store.mutationJournal.allEntries().filter { $0.sequence > journal }.map(\.mutation)
        XCTAssertEqual(journalled, [.upsertItem(id: shell.background.id), .upsertItem(id: shell.background.id)], "the title that arrived")
        XCTAssertEqual(shell.model.store.tab(withID: shell.background.id)?.title, "Reports")
        XCTAssertEqual(shell.model.visitHistory.record(for: second)?.title, "Reports")
        XCTAssertEqual(shell.model.visitHistory.record(for: second)?.visitCount, 1, "commit and load stop are one visit")
        XCTAssertNotNil(shell.model.historySaveWorkItem, "the visit's new title is to be saved")

        // Back to the first page: a visit again, as before.
        shell.model.handleTabNavigationCommit(tabID: shell.background.id, url: first, title: "Dashboard")
        XCTAssertEqual(shell.model.visitHistory.record(for: first)?.visitCount, 2)
        XCTAssertEqual(shell.model.store.mutationJournal.allEntries().filter { $0.sequence > journal }.count, 3)

        // All of it reaches the two files.
        let files = try settle(shell)
        let sidebar = String(decoding: files.sidebar, as: UTF8.self)
        let history = String(decoding: files.history, as: UTF8.self)
        XCTAssertTrue(sidebar.contains("dashboard.example\\/status") || sidebar.contains("dashboard.example/status"), "the tab's address on disk")
        XCTAssertTrue(history.contains("Reports") && history.contains("reports"), "the visit on disk")
        guard case .look(let look) = OwnerJournalSave.read(files.sidebar) else { return XCTFail("not read") }
        XCTAssertEqual(Self.highestSequence(look), journal + 3, "the journal's three new entries on disk")
    }

    /// The tab on screen is no other: the same page committing again changes nothing, and the
    /// title a page gives itself later is a change.
    func testTheShownTabsOwnPageAgainAndItsNewTitle() throws {
        let shell = try shell()
        let page = shell.tab.url
        shell.model.handleTabNavigationCommit(tabID: shell.tab.id, url: page, title: "Shown")
        _ = try settle(shell)
        let journal = sequence(shell)
        shell.model.handleTabNavigationCommit(tabID: shell.tab.id, url: page, title: "Shown")
        XCTAssertEqual(sequence(shell), journal)
        XCTAssertNil(shell.model.historySaveWorkItem)
        shell.model.handleTabNavigationCommit(tabID: shell.tab.id, url: page, title: "Shown (3 new)")
        XCTAssertEqual(sequence(shell), journal + 1)
        XCTAssertEqual(shell.model.store.tab(withID: shell.tab.id)?.title, "Shown (3 new)")
        XCTAssertEqual(shell.model.visitHistory.record(for: page)?.title, "Shown (3 new)")
        XCTAssertNotNil(shell.model.historySaveWorkItem)
    }
}
