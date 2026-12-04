import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// Security CL-01: on the Mac, clearing history or browsing data left the
/// closed tabs ⇧⌘T reopens, in the sidebar and in `sidebar.json`. Both clear
/// paths now go through `forgetClearedBrowsingData`, scoped as the clear is.
@MainActor
final class ClearForgetsClosedTabsShellTests: XCTestCase {
    private struct Fixture {
        let model: BrowserViewModel
        let personal: Profile.ID
        let work: Profile.ID
        let open: Tab
        let workOpen: Tab
        let closed: [Tab]
        let backup: URL
    }

    /// Personal: Mine (Today) and Pinned closed, Open still open. Work: Theirs
    /// closed, Work Open still open. Each visited, each open tab marked opened.
    /// `sidebar.json` and a backup copy of it hold the closed tabs.
    private func makeFixture() throws -> Fixture {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-cl01-shell-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-cl01-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-cl01-links-\(UUID().uuidString)")!
        model.shortcutOverrides = ShortcutOverrides()
        model.engineHost.makeEngineForTesting = { _, _, _, _ in PlainEngine(url: URL(string: "about:blank")!) }
        // Chromium's own pages, with no engine running.
        model.engineHost.navigationSchemesForTesting = [.trustedWebUI, .dailyWebUI]

        let personalSpace = store.activeSpace
        let work = store.addProfile(name: "Work")
        let workSpace = try XCTUnwrap(store.spaces(in: work.id).first)
        func tab(_ kind: Tab.Kind, _ host: String, _ space: Space) -> Tab {
            let tab = store.addTab(kind: kind, title: host, url: URL(string: "https://\(host)/")!, in: space.id)
            model.recordVisit(tabID: tab.id, url: tab.url, title: host)
            model.markTabOpened(tab.id)
            return tab
        }
        let mine = tab(.today, "mine.test", personalSpace)
        let pinned = tab(.pinned, "pinned.test", personalSpace)
        let open = tab(.today, "open.test", personalSpace)
        let theirs = tab(.today, "theirs.test", workSpace)
        let workOpen = tab(.today, "work-open.test", workSpace)
        store.selectTab(open.id)
        for closed in [mine, pinned, theirs] { store.closeTab(closed.id) }
        XCTAssertEqual(Set(store.closedTabStack.records.map(\.tab.title)), ["mine.test", "pinned.test", "theirs.test"])

        model.persistence.flush()
        XCTAssertEqual(try closedOnDisk(model).count, 3)
        let backup = try SidebarBackup.write(store.makeSnapshot(), besides: model.persistence.fileURL, reason: "before-icloud")
        return Fixture(model: model, personal: personalSpace.profileID, work: work.id, open: open, workOpen: workOpen,
                       closed: [mine, pinned, theirs], backup: backup)
    }

    private func closedOnDisk(_ model: BrowserViewModel, file: URL? = nil) throws -> [String] {
        let data = try Data(contentsOf: file ?? model.persistence.fileURL)
        return try JSONDecoder().decode(SidebarSnapshot.self, from: data).closedTabStack.records.map(\.tab.title)
    }

    /// The file's text without the Archive, which keeps closed tabs as the person's own list.
    private func textOutsideTheArchive(_ url: URL) throws -> String {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["archivedTabs"] = nil
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func savedHistory(_ model: BrowserViewModel) throws -> VisitHistory {
        model.historySaveQueue.sync {}
        return VisitHistoryFile.load(from: try XCTUnwrap(model.historyFileURL))
    }

    /// ⇧⌘T until nothing is left: which of the closed tabs' addresses came back
    /// (a reopened tab is a copy with an id of its own).
    private func reopenEverything(_ fixture: Fixture) -> [String] {
        let store = fixture.model.store
        func shown() -> Set<String> { Set(store.spaces.flatMap { store.displayTabs(in: $0.id) }.map(\.url.absoluteString)) }
        let before = shown()
        for _ in 0 ..< 5 { fixture.model.reopenClosedTab() }
        let back = shown().subtracting(before)
        return fixture.closed.filter { back.contains($0.url.absoluteString) }.map(\.title)
    }

    // MARK: The command bar's Clear History: every profile

    func testClearHistoryForgetsEveryProfilesClosedTabsAndWritesAtOnce() throws {
        let fixture = try makeFixture()
        let model = fixture.model

        model.clearVisitHistory()

        XCTAssertFalse(model.store.closedTabStack.canReopen)
        // On disk now, with no flush: sidebar.json and its copy.
        XCTAssertEqual(try closedOnDisk(model), [])
        XCTAssertEqual(try closedOnDisk(model, file: fixture.backup), [])
        for file in [model.persistence.fileURL, fixture.backup] {
            let text = try textOutsideTheArchive(file)
            for host in ["mine.test", "pinned.test", "theirs.test"] {
                XCTAssertFalse(text.contains(host), "\(host) in \(file.lastPathComponent)")
            }
        }
        XCTAssertTrue(try savedHistory(model).isEmpty, "History.json")
        XCTAssertTrue(model.tabOpenedMarks.isEmpty)
        XCTAssertEqual(reopenEverything(fixture), [], "⇧⌘T reopens nothing cleared")
        // The person's own lists stay.
        XCTAssertNotNil(model.store.tab(withID: fixture.open.id))
        XCTAssertNotNil(model.store.tab(withID: fixture.workOpen.id))
        XCTAssertEqual(Set(model.store.archivedTabs.map(\.tab.title)), ["mine.test", "pinned.test", "theirs.test"], "the Archive stays")
    }

    // MARK: Clear Browsing Data: the profile the page opens in

    func testClearBrowsingDataForgetsOnlyTheProfileItOpensIn() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        XCTAssertTrue(model.canOpenBrowserPage(.clearBrowsingData))

        model.openBrowserPage(.clearBrowsingData)

        XCTAssertTrue(model.store.selectedTab.map { BrowserInternalPage.clearBrowsingData.isShown(by: $0.url) } ?? false, "the page opened")
        XCTAssertEqual(model.store.closedTabStack.records.map(\.tab.title), ["theirs.test"], "Work's closed tab stays")
        XCTAssertEqual(try closedOnDisk(model), ["theirs.test"])
        XCTAssertEqual(try closedOnDisk(model, file: fixture.backup), ["theirs.test"])
        for file in [model.persistence.fileURL, fixture.backup] {
            let text = try textOutsideTheArchive(file)
            XCTAssertFalse(text.contains("mine.test"), file.lastPathComponent)
            XCTAssertFalse(text.contains("pinned.test"), file.lastPathComponent)
        }

        // The command bar's history: Personal's pages gone, Work's kept.
        XCTAssertTrue(model.visitHistory(for: fixture.personal).isEmpty)
        XCTAssertEqual(Set(model.visitHistory(for: fixture.work).records.values.map(\.title)), ["theirs.test", "work-open.test"])
        XCTAssertEqual(Set(try savedHistory(model).records.values.map(\.title)), ["theirs.test", "work-open.test"], "History.json written")
        // Marks: Personal's go, Work's stay.
        XCTAssertNil(model.tabOpenedAt(fixture.open.id))
        XCTAssertNotNil(model.tabOpenedAt(fixture.workOpen.id))

        // ⇧⌘T: Work's tab, then nothing.
        XCTAssertEqual(reopenEverything(fixture), ["theirs.test"])
    }

    func testClearBrowsingDataFromAnotherProfilesSettingsForgetsThatProfiles() throws {
        let fixture = try makeFixture()
        let model = fixture.model

        model.openBrowserPage(.clearBrowsingData, inStorageOf: fixture.work)

        XCTAssertEqual(model.store.activeSpace.profileID, fixture.work)
        XCTAssertEqual(Set(model.store.closedTabStack.records.map(\.tab.title)), ["mine.test", "pinned.test"])
        XCTAssertEqual(Set(try closedOnDisk(model)), ["mine.test", "pinned.test"])
        XCTAssertFalse(try textOutsideTheArchive(model.persistence.fileURL).contains("theirs.test"))
        XCTAssertNotNil(model.tabOpenedAt(fixture.open.id))
        XCTAssertNil(model.tabOpenedAt(fixture.workOpen.id))
        XCTAssertEqual(Set(model.visitHistory(for: fixture.personal).records.values.map(\.title)), ["mine.test", "pinned.test", "open.test"])
    }

    func testClearBrowsingDataFromAPrivateWindowIsItsProfilesClear() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        let window = model.openPrivateWindow(parentProfileID: fixture.work, engine: PlainEngine(url: URL(string: "https://private.test/")!),
                                             url: URL(string: "https://private.test/")!, opening: .page)
        defer { model.privateWindowClosed(window.id) }

        model.openBrowserPage(.clearBrowsingData, fromPrivateWindow: window)

        XCTAssertEqual(Set(model.store.closedTabStack.records.map(\.tab.title)), ["mine.test", "pinned.test"], "Work's clear")
    }

    // MARK: Private windows keep no closed tabs

    func testAClosedPrivateTabIsNeverOneToReopen() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        let before = model.store.closedTabStack
        let window = model.openPrivateWindow(engine: PlainEngine(url: URL(string: "https://private.test/")!),
                                             url: URL(string: "https://private.test/")!, opening: .page)
        defer { model.privateWindowClosed(window.id) }
        let second = model.openPrivateTab(in: window, engine: PlainEngine(url: URL(string: "https://private-two.test/")!),
                                          url: URL(string: "https://private-two.test/")!)
        model.closePrivateTab(second.id, in: window)

        XCTAssertEqual(model.store.closedTabStack, before, "a private page never joins ⇧⌘T's list")
        model.persistence.flush()
        XCTAssertFalse(try String(contentsOf: model.persistence.fileURL, encoding: .utf8).contains("private-two.test"))
    }

    // MARK: Settings

    func testSettingsSayWhatAClearKeeps() {
        XCTAssertEqual(BrowserViewModel.clearKeepsNote,
                       "Clearing also forgets recently closed tabs. Open and pinned tabs, folders, Favorites and the Archive stay, and the Archive includes tabs you closed.")
    }
}
