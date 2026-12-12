import AppKit
import SwiftUI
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
        let favicons: URL
    }

    /// Personal: Mine (Today) and Pinned closed, Open still open. Work: Theirs
    /// closed, Work Open still open. Each visited, each open tab marked opened.
    /// `sidebar.json` and a backup copy of it hold the closed tabs. Personal
    /// also has a Favorite and a pinned tab still open, neither visited.
    /// `Favicons/` has an icon for every host. "Also clear the Archive" is on
    /// (its default), kept in defaults of the test's own.
    private func makeFixture() throws -> Fixture {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-cl01-shell-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: folder.appendingPathComponent("Favicons", isDirectory: true))
        )
        let suite = "darni-cl01-clear-\(UUID().uuidString)"
        model.clearPreferences = ClearBrowsingDataPreferences(defaults: UserDefaults(suiteName: suite)!)
        // The reader's Always use Reader sites, which a clear may take, in the same scratch domain.
        model.reader = ReaderCenter(defaults: UserDefaults(suiteName: suite)!)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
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
        _ = store.addTab(kind: .favorite, title: "fav.test", url: URL(string: "https://www.fav.test/")!, in: personalSpace.id)
        _ = store.addTab(kind: .pinned, title: "pin-open.test", url: URL(string: "https://pin-open.test/")!, in: personalSpace.id)
        let icons = folder.appendingPathComponent("Favicons", isDirectory: true)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        for host in Self.allHosts { try Data([1]).write(to: icons.appendingPathComponent(FaviconStore.fileName(for: host))) }
        store.selectTab(open.id)
        for closed in [mine, pinned, theirs] { store.closeTab(closed.id) }
        XCTAssertEqual(Set(store.closedTabStack.records.map(\.tab.title)), ["mine.test", "pinned.test", "theirs.test"])

        model.persistence.flush()
        XCTAssertEqual(try closedOnDisk(model).count, 3)
        let backup = try SidebarBackup.write(store.makeSnapshot(), besides: model.persistence.fileURL, reason: "before-icloud")
        return Fixture(model: model, personal: personalSpace.profileID, work: work.id, open: open, workOpen: workOpen,
                       closed: [mine, pinned, theirs], backup: backup, favicons: icons)
    }

    private static let allHosts = ["mine.test", "pinned.test", "open.test", "theirs.test", "work-open.test", "fav.test", "pin-open.test"]

    /// The hosts with an icon file in `Favicons/`, once the disk queue is done.
    private func iconHosts(_ fixture: Fixture) -> Set<String> {
        fixture.model.faviconStore.waitForDisk()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: fixture.favicons.path)) ?? []
        return Set(files.map { String($0.dropLast(".icon".count)) })
    }

    private func archivedOnDisk(_ file: URL) throws -> Set<String> {
        Set(try JSONDecoder().decode(SidebarSnapshot.self, from: Data(contentsOf: file)).archivedTabs.map(\.tab.title))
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
        // The command bar's clear never takes the Archive (security CL-01 addendum).
        XCTAssertEqual(Set(model.store.archivedTabs.map(\.tab.title)), ["mine.test", "pinned.test", "theirs.test"])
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
        XCTAssertEqual(ClearBrowsingDataText.keeps,
                       "Clearing also forgets recently closed tabs. Open and pinned tabs, folders, Favorites and the Archive stay, and the Archive includes tabs you closed.")
        XCTAssertEqual(ClearBrowsingDataText.keeps(clearingArchive: false), ClearBrowsingDataText.keeps)
        XCTAssertEqual(ClearBrowsingDataText.keeps(clearingArchive: true),
                       "Clearing also forgets recently closed tabs and the Archive. Open and pinned tabs, folders and Favorites stay.")
        XCTAssertEqual(ClearBrowsingDataText.alsoClearArchive, "Also clear the Archive")
    }

    // MARK: Also clear the Archive

    func testTheTickIsOnByDefaultAndKeptForEachProfile() throws {
        let suite = "darni-cl01-tick-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let personal = UUID(), work = UUID()
        let preferences = ClearBrowsingDataPreferences(defaults: defaults)
        XCTAssertTrue(preferences.clearsArchive(for: personal))
        preferences.setClearsArchive(false, for: work)
        XCTAssertFalse(preferences.clearsArchive(for: work))
        XCTAssertTrue(preferences.clearsArchive(for: personal))
        // The next launch reads it back.
        let reread = ClearBrowsingDataPreferences(defaults: defaults)
        XCTAssertFalse(reread.clearsArchive(for: work))
        reread.setClearsArchive(true, for: work)
        XCTAssertTrue(ClearBrowsingDataPreferences(defaults: defaults).clearsArchive(for: work))
    }

    func testAProfilesClearTakesOnlyItsOwnArchive() throws {
        let fixture = try makeFixture()
        let model = fixture.model

        model.openBrowserPage(.clearBrowsingData)

        XCTAssertEqual(Set(model.store.archivedTabs.map(\.tab.title)), ["theirs.test"], "Work's Archive stays")
        XCTAssertEqual(try archivedOnDisk(model.persistence.fileURL), ["theirs.test"])
        XCTAssertEqual(try archivedOnDisk(fixture.backup), ["theirs.test"])
        XCTAssertEqual(model.lastBrowsingDataClear?.archivedTabs, 2)
    }

    func testWithTheTickOffAProfilesClearKeepsItsArchive() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        model.clearPreferences.setClearsArchive(false, for: fixture.personal)

        model.openBrowserPage(.clearBrowsingData)

        XCTAssertEqual(Set(model.store.archivedTabs.map(\.tab.title)), ["mine.test", "pinned.test", "theirs.test"])
        XCTAssertEqual(try archivedOnDisk(fixture.backup), ["mine.test", "pinned.test", "theirs.test"])
        XCTAssertEqual(model.store.closedTabStack.records.map(\.tab.title), ["theirs.test"], "closed tabs go whatever the tick")
        XCTAssertEqual(model.lastBrowsingDataClear?.archivedTabs, 0)
    }

    func testClearCommandBarHistoryLeavesEveryProfilesArchiveWithEveryTickOn() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        XCTAssertTrue(model.clearPreferences.clearsArchive(for: fixture.personal))
        XCTAssertTrue(model.clearPreferences.clearsArchive(for: fixture.work))

        // The command bar's Clear Command Bar History, as the palette runs it.
        XCTAssertNil(model.executeCommand(.clearCommandBarHistory, commandID: nil))

        XCTAssertFalse(model.store.closedTabStack.canReopen, "closed tabs go")
        XCTAssertTrue(model.visitHistory.isEmpty, "history goes")
        XCTAssertEqual(Set(model.store.archivedTabs.map(\.tab.title)), ["mine.test", "pinned.test", "theirs.test"], "every Archive stays")
        XCTAssertEqual(try archivedOnDisk(model.persistence.fileURL), ["mine.test", "pinned.test", "theirs.test"])
        XCTAssertEqual(try archivedOnDisk(fixture.backup), ["mine.test", "pinned.test", "theirs.test"])
        XCTAssertEqual(model.lastBrowsingDataClear?.archivedTabs, 0)
        XCTAssertEqual(model.lastBrowsingDataClear?.copies.archived, 0)
        // The Archive's hosts keep their icons after the pruning.
        XCTAssertEqual(iconHosts(fixture), Set(Self.allHosts))
    }

    func testAProfilesClearWithItsTickOnLeavesNoneOfItsAddressesInEitherFile() throws {
        let fixture = try makeFixture()
        let model = fixture.model

        model.openBrowserPage(.clearBrowsingData)

        for file in [model.persistence.fileURL, fixture.backup] {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("mine.test"), file.lastPathComponent)
            XCTAssertFalse(text.contains("pinned.test"), file.lastPathComponent)
            XCTAssertTrue(text.contains("theirs.test"), "Work's are kept: \(file.lastPathComponent)")
        }
    }

    // MARK: Damaged copies of sidebar.json

    func testAFullClearDeletesDamagedCopiesAndAProfilesClearLeavesThem() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        let damaged = SidebarBackup.corruptCopy(besides: model.persistence.fileURL, stamp: "1764800000")
        try Data("{\"closedTabStack\": https://mine.test".utf8).write(to: damaged)
        // A backup that is not JSON is not a damaged copy the recovery set aside: never deleted.
        let badBackup = SidebarBackup.folder(besides: model.persistence.fileURL).appendingPathComponent("sidebar-odd-20261204-000000.json")
        try Data("not json".utf8).write(to: badBackup)

        model.openBrowserPage(.clearBrowsingData)
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.path), "a profile's clear leaves it")
        XCTAssertEqual(Set(model.lastBrowsingDataClear?.copies.unreadable.map(\.lastPathComponent) ?? []),
                       [damaged.lastPathComponent, badBackup.lastPathComponent])
        XCTAssertEqual(model.lastBrowsingDataClear?.copies.deleted, [])

        model.clearVisitHistory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: damaged.path), "a full clear deletes it")
        XCTAssertEqual(model.lastBrowsingDataClear?.copies.deleted.map(\.lastPathComponent), [damaged.lastPathComponent])
        XCTAssertEqual(model.lastBrowsingDataClear?.copies.unreadable.map(\.lastPathComponent), [badBackup.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: badBackup.path))
    }

    // MARK: Favicons

    func testAClearPrunesTheIconsOfHostsNothingNames() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        XCTAssertEqual(iconHosts(fixture), Set(Self.allHosts))

        model.openBrowserPage(.clearBrowsingData)

        XCTAssertEqual(iconHosts(fixture), ["open.test", "work-open.test", "fav.test", "pin-open.test", "theirs.test"],
                       "open and pinned tabs, Favorites and Work's Archive keep theirs; Personal's closed and archived tabs' go")
    }

    func testIconsOfArchivedTabsStayWhenTheArchiveStays() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        model.clearPreferences.setClearsArchive(false, for: fixture.personal)

        model.openBrowserPage(.clearBrowsingData)

        // Personal's Archive stays, so its icons do; the page's own tab has no http host.
        XCTAssertEqual(iconHosts(fixture), Set(Self.allHosts))
    }

    func testIconsInMemoryGoToo() throws {
        let fixture = try makeFixture()
        let store = fixture.model.faviconStore
        let png = try XCTUnwrap(NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }.tiffRepresentation)
        store.store(png, for: URL(string: "https://mine.test/")!, persist: false)
        store.store(png, for: URL(string: "https://open.test/")!, persist: false)
        XCTAssertNotNil(store.image(for: URL(string: "https://mine.test/")!))

        fixture.model.openBrowserPage(.clearBrowsingData)

        XCTAssertNil(store.image(for: URL(string: "https://mine.test/")!))
        XCTAssertNotNil(store.image(for: URL(string: "https://open.test/")!))
    }

    // MARK: Also clear Always use Reader sites (security's should, 2026-12-07; iOS 7e's "Also clear site settings")

    private let sepia = ReaderAppearance(font: .sans, size: 6, width: .wide, theme: .sepia)

    /// Two sites set to Always use Reader, one with a look of its own, as Reader's quick menu sets them.
    private func seedReaderSites(_ model: BrowserViewModel) {
        for url in ["https://news.example/one", "https://www.daily.example/two"] {
            let page = UUID()
            model.reader.show(ReaderArticle(sourceURL: URL(string: url)!, title: "Story", siteName: "News", body: []), tabID: page) { _, _ in }
            model.reader.setAlwaysUseReader(true, forReaderOf: page)
            model.reader.setLook(sepia, forReaderOf: page)
            model.reader.close(tabID: page)
        }
        XCTAssertEqual(model.reader.siteRules.sites, ["daily.example", "news.example"])
    }

    private func storedReaderSites(_ model: BrowserViewModel) -> [String] {
        ReaderSiteRuleStore(defaults: model.clearPreferences.defaults).load().sites
    }

    func testClearBrowsingDataAlsoClearsTheReaderSitesAndTheirLooksByDefault() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        seedReaderSites(model)
        XCTAssertTrue(model.clearPreferences.clearsReaderSites(for: fixture.personal), "on unless turned off")
        XCTAssertEqual(storedReaderSites(model), ["daily.example", "news.example"])

        model.openBrowserPage(.clearBrowsingData)

        XCTAssertTrue(model.reader.siteRules.isEmpty)
        XCTAssertEqual(model.lastBrowsingDataClear?.readerSites, 2)
        XCTAssertNil(model.clearPreferences.defaults.object(forKey: ReaderSiteRuleStore.key), "nothing of them is left in the defaults")
        XCTAssertFalse(model.reader.opensByItself(tabID: UUID(), url: URL(string: "https://news.example/three")))
        XCTAssertEqual(model.reader.look(forPageAt: URL(string: "https://news.example/three")), model.reader.appearance,
                       "the site's look went with it")
    }

    func testWithItsTickOffAClearKeepsTheReaderSites() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        seedReaderSites(model)
        model.clearPreferences.setClearsReaderSites(false, for: fixture.personal)

        model.openBrowserPage(.clearBrowsingData)

        XCTAssertEqual(model.reader.siteRules.sites, ["daily.example", "news.example"])
        XCTAssertEqual(storedReaderSites(model), ["daily.example", "news.example"])
        XCTAssertEqual(model.reader.look(forPageAt: URL(string: "https://news.example/")), sepia)
        XCTAssertEqual(model.lastBrowsingDataClear?.readerSites, 0)
        XCTAssertEqual(model.store.closedTabStack.records.map(\.tab.title), ["theirs.test"], "the rest of the clear happens")
    }

    /// The tick is each profile's, as the Archive's; the list is the Mac's, so the clear of a
    /// profile whose tick is on takes all of it.
    func testTheTickIsEachProfilesAndTheListIsTheMacs() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        seedReaderSites(model)
        model.clearPreferences.setClearsReaderSites(false, for: fixture.work)

        model.openBrowserPage(.clearBrowsingData, inStorageOf: fixture.work)
        XCTAssertEqual(model.reader.siteRules.sites.count, 2, "Work's tick is off")

        model.openBrowserPage(.clearBrowsingData, inStorageOf: fixture.personal)
        XCTAssertTrue(model.reader.siteRules.isEmpty, "Personal's tick is on: every site goes")
    }

    func testTheTickIsOnByDefaultAndKeptForEachProfileAcrossLaunches() throws {
        let suite = "darni-reader-clear-tick-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let personal = UUID(), work = UUID()
        let preferences = ClearBrowsingDataPreferences(defaults: defaults)
        XCTAssertTrue(preferences.clearsReaderSites(for: personal))
        preferences.setClearsReaderSites(false, for: work)
        XCTAssertTrue(preferences.clearsArchive(for: work), "the Archive's tick is its own")
        let reread = ClearBrowsingDataPreferences(defaults: defaults)
        XCTAssertFalse(reread.clearsReaderSites(for: work))
        XCTAssertTrue(reread.clearsReaderSites(for: personal))
        reread.setClearsReaderSites(true, for: work)
        XCTAssertTrue(ClearBrowsingDataPreferences(defaults: defaults).clearsReaderSites(for: work))
    }

    func testFromAPrivateWindowItIsItsProfilesTick() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        seedReaderSites(model)
        let window = model.openPrivateWindow(parentProfileID: fixture.work, engine: PlainEngine(url: URL(string: "https://private.test/")!),
                                             url: URL(string: "https://private.test/")!, opening: .page)
        defer { model.privateWindowClosed(window.id) }

        model.clearPreferences.setClearsReaderSites(false, for: fixture.work)
        model.openBrowserPage(.clearBrowsingData, fromPrivateWindow: window)
        XCTAssertEqual(model.reader.siteRules.sites.count, 2, "Work's tick is off")

        model.clearPreferences.setClearsReaderSites(true, for: fixture.work)
        model.openBrowserPage(.clearBrowsingData, fromPrivateWindow: window)
        XCTAssertTrue(model.reader.siteRules.isEmpty, "Work's tick is on")
    }

    func testClearCommandBarHistoryLeavesTheReaderSites() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        seedReaderSites(model)
        XCTAssertNil(model.executeCommand(.clearCommandBarHistory, commandID: nil))
        XCTAssertEqual(model.reader.siteRules.sites, ["daily.example", "news.example"], "its name says history, and it asks nothing")
        XCTAssertEqual(model.lastBrowsingDataClear?.readerSites, 0)
    }

    func testSettingsSayWhatTheReaderTickClears() {
        XCTAssertEqual(ClearBrowsingDataText.alsoClearReaderSites, "Also clear Always use Reader sites")
        XCTAssertEqual(ClearBrowsingDataText.keeps(clearingArchive: true, clearingReaderSites: false),
                       ClearBrowsingDataText.keeps(clearingArchive: true))
        let both = ClearBrowsingDataText.keeps(clearingArchive: false, clearingReaderSites: true)
        XCTAssertEqual(both, ClearBrowsingDataText.keeps + " " + ClearBrowsingDataText.readerSitesCleared)
        XCTAssertTrue(both.contains("for every profile on this Mac"), "the list is the Mac's: the line says a profile's clear takes it all")
        for text in [ClearBrowsingDataText.alsoClearReaderSites, ClearBrowsingDataText.readerSitesCleared] {
            XCTAssertFalse(text.contains("—") || text.contains(";"), "Darni copy: \(text)")
        }
        let preferences = ClearBrowsingDataPreferences(defaults: UserDefaults(suiteName: "darni-reader-clear-text-\(UUID().uuidString)")!)
        let profile = UUID()
        XCTAssertTrue(preferences.keepsText(for: profile).hasSuffix(ClearBrowsingDataText.readerSitesCleared))
        preferences.setClearsReaderSites(false, for: profile)
        XCTAssertFalse(preferences.keepsText(for: profile).contains("Always use Reader"))
    }

    /// The ticks are one list, in order, as iOS's: the Archive's, then the Reader sites'.
    func testTheTicksAreOneListInOrder() throws {
        let fixture = try makeFixture()
        let preferences = fixture.model.clearPreferences
        XCTAssertEqual(preferences.ticks(for: fixture.work).map(\.title),
                       [ClearBrowsingDataText.alsoClearArchive, ClearBrowsingDataText.alsoClearReaderSites])
        XCTAssertEqual(preferences.ticks(for: fixture.work).map(\.isOn), [true, true], "both on unless turned off")
        preferences.set(.archive, false, for: fixture.work)
        XCTAssertEqual(preferences.ticks(for: fixture.work).map(\.isOn), [false, true])
        XCTAssertFalse(preferences.clearsArchive(for: fixture.work))
        preferences.set(.readerSites, false, for: fixture.work)
        XCTAssertFalse(preferences.clearsReaderSites(for: fixture.work))
        XCTAssertEqual(preferences.ticks(for: fixture.personal).map(\.isOn), [true, true], "another profile's are its own")
    }

    /// The two lists are `ProfileKeyedDefaults.ids` now: a list an earlier build stored is read
    /// as it was, and written back in the same form (a sorted list of ids).
    func testTheStoredListsAreReadAndWrittenAsEarlierBuildsKeptThem() throws {
        let suite = "darni-cl01-kept-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let b = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
        let c = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
        // As 2458 and the Reader range wrote them: uppercase ids, sorted.
        let stored = [a.uuidString, b.uuidString]
        defaults.set(stored, forKey: ClearBrowsingDataPreferences.archiveKeptKey)
        defaults.set([b.uuidString], forKey: ClearBrowsingDataPreferences.readerSitesKeptKey)

        let preferences = ClearBrowsingDataPreferences(defaults: defaults)
        XCTAssertFalse(preferences.clearsArchive(for: a))
        XCTAssertFalse(preferences.clearsArchive(for: b))
        XCTAssertTrue(preferences.clearsArchive(for: c))
        XCTAssertFalse(preferences.clearsReaderSites(for: b))
        XCTAssertTrue(preferences.clearsReaderSites(for: a))
        XCTAssertEqual(preferences.archiveKept, [a, b])

        // A change writes the whole list in the form it had: sorted uppercase ids.
        preferences.setClearsArchive(false, for: c)
        XCTAssertEqual(defaults.stringArray(forKey: ClearBrowsingDataPreferences.archiveKeptKey), [a.uuidString, c.uuidString, b.uuidString])
        preferences.setClearsArchive(true, for: c)
        XCTAssertEqual(defaults.stringArray(forKey: ClearBrowsingDataPreferences.archiveKeptKey), stored, "byte for byte as stored before")
        XCTAssertEqual(defaults.stringArray(forKey: ClearBrowsingDataPreferences.readerSitesKeptKey), [b.uuidString], "the other list untouched")
        // Read again by a later launch.
        XCTAssertEqual(ClearBrowsingDataPreferences(defaults: defaults).archiveKept, [a, b])
    }

    func testTheTickInSettingsTurnsTheProfilesChoice() throws {
        let fixture = try makeFixture()
        let model = fixture.model
        let host = NSHostingView(rootView: VStack { ClearTicks(model: model, profileID: fixture.work) }.frame(width: 400))
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 420, height: 90),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        AccessibilityTree.setAssistiveClient(true)
        defer {
            AccessibilityTree.setAssistiveClient(false)
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        _ = host.accessibilityChildren()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let tick = try XCTUnwrap(AccessibilityTree.element(labelled: ClearBrowsingDataText.alsoClearReaderSites, in: host, maxDepth: 20))
        XCTAssertEqual(tick.accessibilityPerformPress?(), true)
        XCTAssertFalse(model.clearPreferences.clearsReaderSites(for: fixture.work))
        XCTAssertTrue(model.clearPreferences.clearsReaderSites(for: fixture.personal), "another profile's tick is its own")
        XCTAssertTrue(model.clearPreferences.clearsArchive(for: fixture.work), "the Archive's tick is not touched")
        let archive = try XCTUnwrap(AccessibilityTree.element(labelled: ClearBrowsingDataText.alsoClearArchive, in: host, maxDepth: 20))
        XCTAssertEqual(archive.accessibilityPerformPress?(), true)
        XCTAssertFalse(model.clearPreferences.clearsArchive(for: fixture.work))
    }
}
