import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// A tab's engine whose page icon the test sets. Observable, as Chromium's
/// is: the shell follows `faviconData` with observation tracking.
@Observable
final class IconEngine: WebEngine, TabFreezing, TabDiscarding {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = false
    var loadProgress = 1.0
    var isCrashed = false
    var canGoBack = false
    var canGoForward = false
    var securityState = WebSecurityState.secure
    var faviconData: Data?
    var pageColor: PageColor?
    var mediaState = WebMediaState.silent
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
    var linkPeekHandler: ((URL) -> Void)?
    var automaticPeekSourceURL: URL?
    var zoomFactor = 1.0
    @ObservationIgnored let pagePrompts = PagePromptCenter()
    var isFreezeRequested = false
    var isDiscarded = false

    init(url: URL) { currentURL = url }

    func load(_ url: URL) { currentURL = url }
    func reload(ignoringCache: Bool) {}
    func stopLoading() {}
    func goBack() {}
    func goForward() {}
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) {}
    func setZoomFactor(_ factor: Double) {}
    func makeView() -> AnyView { AnyView(EmptyView()) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }

    func freeze() -> FreezeOutcome { isFreezeRequested = true; return .requested }
    func unfreeze() { isFreezeRequested = false }
    func discard() -> DiscardOutcome { isDiscarded = true; isFreezeRequested = false; return .discarded }
}

/// The owner's report of 2026-12-22: while Claude drove a dev.azure.com tab,
/// every dev.azure.com tab showed Claude's cursor as its icon (in the group,
/// outside it, pinned), and it stayed until one of them was used. The icon
/// cache was keyed by host only: one page's swapped-in icon became the icon
/// of every tab of its site, and was saved to disk.
///
/// Here a page's icons are its own; the site's icon (`FaviconStore`'s host
/// cache, on disk) is only what a page shows as it loads, never what a
/// script swaps in later or what arrives while an extension controls the tab.
final class FaviconPerTabTests: XCTestCase {
    /// The site's own icon (4 px) and a mark an extension swaps in (5 px), told apart by size.
    static let siteIcon = png(side: 4)
    static let markIcon = png(side: 5)
    static let otherSiteIcon = png(side: 6)

    private static func png(side: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func side(_ image: NSImage?) -> Int? { image?.representations.first?.pixelsWide }

    private let azure = URL(string: "https://azure.test/")!
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        super.tearDown()
    }

    private func newDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-icons-\(UUID().uuidString)", isDirectory: true)
        directories.append(directory)
        return directory
    }

    /// A clock the test moves by hand.
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    /// A model with a selected tab on another site ("front") and two hidden
    /// tabs on azure.test ("a", "b"), each with an `IconEngine` the shell follows.
    private final class Fixture {
        let model: BrowserViewModel
        let icons: FaviconStore
        let clock = Clock()
        var tabs: [String: Tab] = [:]
        var engines: [String: IconEngine] = [:]

        init(directory: URL?, names: [String: String] = ["a": "https://azure.test/a", "b": "https://azure.test/b"]) {
            let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
            icons = FaviconStore(directory: directory)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-icons-model-\(UUID().uuidString)")
            model = BrowserViewModel(
                store: store,
                persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
                syncEngine: LocalSyncEngine(),
                faviconStore: icons
            )
            icons.now = { [clock] in clock.now }
            for (name, address) in [("front", "https://front.test/")] + names.sorted(by: { $0.key < $1.key }) {
                let url = URL(string: address)!
                let tab = store.addTab(kind: .today, title: name, url: url)
                tabs[name] = tab
                model.tabLastShown[tab.id] = clock.now.addingTimeInterval(-45 * 60)
                let engine = IconEngine(url: url)
                engines[name] = engine
                model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
                model.observeFavicon(of: engine, tabID: tab.id)
            }
            model.selectTab(tabs["front"]!.id)
        }

        /// The tab as the store holds it now.
        func tab(_ name: String) -> Tab { model.store.tab(withID: tabs[name]!.id)! }

        /// What the tab's row draws.
        func icon(_ name: String) -> NSImage? { model.favicon(for: tab(name)) }

        /// The tab's page shows `data` (nil: its page has no icon, as after a
        /// navigation) `seconds` after the last change, and the shell hears it.
        @MainActor
        func show(_ data: Data?, on name: String, after seconds: TimeInterval = 0) {
            clock.now.addTimeInterval(seconds)
            engines[name]!.faviconData = data
            TestWait.forMainQueue()
        }

        /// Claude's chrome.debugger session starts on the tab.
        func attach(_ id: UInt64, to name: String) {
            model.debuggerSessionAttached(DebuggerSession(id: id, tabID: tabs[name]!.id, extensionID: "fcoeoabgfenejglbffodgkkbkcdhcgfn",
                                                          extensionName: "Claude", startedAt: clock.now))
        }
    }

    private func saved(_ host: String, in directory: URL, store: FaviconStore) -> Data? {
        store.waitForDisk()
        return try? Data(contentsOf: directory.appendingPathComponent(FaviconStore.fileName(for: host)))
    }

    // MARK: Two tabs of one site

    @MainActor
    func testAnIconAPageSwapsInIsThatTabsOnlyAndNeverTheSites() {
        let directory = newDirectory()
        let f = Fixture(directory: directory)
        f.show(Self.siteIcon, on: "a")
        f.show(Self.siteIcon, on: "b")
        // A minute later Claude's extension swaps its cursor into tab a's page.
        f.show(Self.markIcon, on: "a", after: 60)

        XCTAssertEqual(side(f.icon("a")), 5, "the tab whose page swapped its icon shows the page's icon")
        XCTAssertEqual(side(f.icon("b")), 4, "another tab of the same site keeps its own page's icon")
        XCTAssertEqual(side(f.icons.image(for: azure)), 4, "the site's icon is the one its pages load with")
        XCTAssertEqual(saved("azure.test", in: directory, store: f.icons), Self.siteIcon, "the swapped icon is never saved")

        // The extension takes its mark out: the tab is back to the site's icon.
        f.show(Self.siteIcon, on: "a", after: 30)
        XCTAssertEqual(side(f.icon("a")), 4)
        XCTAssertEqual(side(f.icon("b")), 4)
    }

    /// FaviconStore observes per host so that one icon redraws only the rows
    /// showing it; now a tab's own icon redraws that tab's row only.
    @MainActor
    func testOneTabsIconChangeRedrawsOnlyThatTab() {
        let f = Fixture(directory: nil)
        f.show(Self.siteIcon, on: "a")
        f.show(Self.siteIcon, on: "b")
        let aRedrawn = XCTestExpectation(description: "tab a's row redrawn")
        let bRedrawn = XCTestExpectation(description: "tab b's row redrawn")
        bRedrawn.isInverted = true
        withObservationTracking { _ = f.icon("b") } onChange: { bRedrawn.fulfill() }
        withObservationTracking { _ = f.icon("a") } onChange: { aRedrawn.fulfill() }
        f.show(Self.markIcon, on: "a", after: 60)
        // The tab whose icon changed redraws; the other tab of the site does not.
        wait(for: [aRedrawn, bRedrawn], timeout: 0.2)
    }

    // MARK: The command bar

    /// "Switch to tab" draws the same icon as that tab's sidebar row; a row
    /// with no tab (history, an address) draws the site's; a search row none.
    @MainActor
    func testTheCommandBarsOpenTabRowDrawsThatTabsIcon() {
        let f = Fixture(directory: nil)
        f.show(Self.siteIcon, on: "a")
        f.show(Self.siteIcon, on: "b")
        f.show(Self.markIcon, on: "a", after: 60)
        let a = f.tab("a")
        let openTab = CommandBarSearch.Result(id: "tab-a", kind: .openTab, title: "a", tabID: a.id, destinationURL: a.url)
        XCTAssertEqual(side(f.model.commandBarIcon(for: openTab)), 5, "the tab's own icon, as its row")
        XCTAssertEqual(side(f.model.commandBarIcon(for: openTab)), side(f.icon("a")))
        let history = CommandBarSearch.Result(id: "history-a", kind: .history, title: "a", destinationURL: a.url)
        XCTAssertEqual(side(f.model.commandBarIcon(for: history)), 4, "no tab: the site's icon")
        let search = CommandBarSearch.Result(id: "search", kind: .search, title: "a", destinationURL: a.url)
        XCTAssertNil(f.model.commandBarIcon(for: search))
    }

    // MARK: An extension controls the tab

    @MainActor
    func testAnIconThatArrivesWhileAnExtensionControlsTheTabIsNotTheSites() {
        let directory = newDirectory()
        let f = Fixture(directory: directory)
        f.show(Self.siteIcon, on: "a")
        f.show(Self.siteIcon, on: "b")

        // Claude attaches to tab a and loads another page there: the new page's first icon is
        // already its mark (Chromium's own icon store can hold the mark for that address).
        f.attach(1, to: "a")
        f.show(nil, on: "a", after: 30)
        f.show(Self.markIcon, on: "a", after: 0.3)
        XCTAssertEqual(side(f.icon("a")), 5)
        XCTAssertEqual(side(f.icon("b")), 4)
        XCTAssertEqual(side(f.icons.image(for: azure)), 4, "an icon that arrives while the tab is controlled is the page's own")

        // The session ends and the extension puts the page's icon back.
        f.model.debuggerSessionDetached(1)
        f.show(Self.siteIcon, on: "a", after: 2)
        XCTAssertEqual(side(f.icon("a")), 4)
        XCTAssertEqual(saved("azure.test", in: directory, store: f.icons), Self.siteIcon)
    }

    @MainActor
    func testAnAttachEndsThePagesLoadTimeEvenAfterTheSessionEnds() {
        let f = Fixture(directory: nil)
        f.show(Self.siteIcon, on: "b")
        // Tab a loads its page; a second later Claude attaches, a second after that its mark
        // arrives, and the session has ended by then: still not the site's icon.
        f.show(Self.siteIcon, on: "a", after: 1)
        f.attach(2, to: "a")
        f.model.debuggerSessionDetached(2)
        f.show(Self.markIcon, on: "a", after: 1)
        XCTAssertEqual(side(f.icon("a")), 5)
        XCTAssertEqual(side(f.icon("b")), 4)
        XCTAssertEqual(side(f.icons.image(for: azure)), 4)
    }

    // MARK: Sleep and unload

    @MainActor
    func testATabPutToSleepShowsItsSitesIconNotTheSwappedOne() {
        let f = Fixture(directory: nil)
        f.show(Self.siteIcon, on: "a")
        f.show(Self.markIcon, on: "a", after: 60)
        // A frozen page cannot run the script that takes the mark out.
        XCTAssertTrue(f.model.sleepTab(f.tabs["a"]!.id))
        XCTAssertTrue(f.engines["a"]!.isFreezeRequested)
        XCTAssertEqual(side(f.icon("a")), 4, "a sleeping tab shows its site's icon")
    }

    @MainActor
    func testAnUnloadedTabShowsItsSitesIconNotTheSwappedOne() {
        let f = Fixture(directory: nil)
        f.show(Self.siteIcon, on: "a")
        f.show(Self.siteIcon, on: "b")
        f.show(Self.markIcon, on: "a", after: 60)
        f.show(Self.markIcon, on: "b", after: 1)
        // a is discarded in place (the engine stays, its page goes); b's engine goes.
        f.model.unloadTab(f.tabs["a"]!.id)
        XCTAssertTrue(f.engines["a"]!.isDiscarded)
        XCTAssertEqual(side(f.icon("a")), 4, "a discarded tab shows its site's icon")
        f.model.releaseEngine(for: f.tabs["b"]!.id)
        XCTAssertEqual(side(f.icon("b")), 4, "a tab without a page shows its site's icon")
    }

    // MARK: A cleared icon

    @MainActor
    func testAPageWithNoIconShowsTheSitesIconNotThePreviousPagesIcon() {
        let f = Fixture(directory: nil)
        f.show(Self.siteIcon, on: "a")
        f.show(Self.markIcon, on: "a", after: 60)
        // Tab a goes to another page of the site, which has no icon of its own.
        f.show(nil, on: "a", after: 5)
        XCTAssertEqual(side(f.icon("a")), 4, "the swapped icon went with its page")
    }

    // MARK: A redirect to another host

    /// Security (d83037db7): the site's icon goes under the page's host only.
    /// A tab whose address names another host (a subdomain of the same site,
    /// another github.io page, another IP address) never gets it; www. and the
    /// bare host are one key.
    @MainActor
    func testARedirectKeepsTheLoadTimeIconUnderThePagesHostOnlyAndTakesNoSwap() {
        let f = Fixture(directory: nil, names: ["a": "https://azure.test/go"])
        // The tab's address is on azure.test; its page landed on dev.azure.test.
        f.engines["a"]!.currentURL = URL(string: "https://dev.azure.test/landed")!
        f.show(Self.siteIcon, on: "a")
        XCTAssertEqual(side(f.icons.image(for: URL(string: "https://dev.azure.test/")!)), 4)
        XCTAssertNil(f.icons.image(for: azure), "not under the address's host")
        f.show(Self.markIcon, on: "a", after: 60)
        XCTAssertEqual(side(f.icons.image(for: URL(string: "https://dev.azure.test/")!)), 4)
        XCTAssertEqual(side(f.icon("a")), 5)
    }

    @MainActor
    func testARedirectBetweenTwoPagesOfASharedSuffixOrTwoAddressesSetsOnlyThePagesIcon() {
        for (address, landed) in [("https://alice.github.io/", "https://bob.github.io/x"),
                                  ("http://192.168.1.5/", "http://10.0.1.5/x")] {
            let f = Fixture(directory: nil, names: ["a": address])
            f.engines["a"]!.currentURL = URL(string: landed)!
            f.show(Self.siteIcon, on: "a")
            XCTAssertEqual(side(f.icons.image(for: URL(string: landed)!)), 4, landed)
            XCTAssertNil(f.icons.image(for: URL(string: address)!), "\(address) is another host than \(landed)")
        }
    }

    @MainActor
    func testWWWAndTheBareHostAreOneSiteIcon() {
        let f = Fixture(directory: nil, names: ["a": "https://www.azure.test/go"])
        f.engines["a"]!.currentURL = URL(string: "https://azure.test/landed")!
        f.show(Self.siteIcon, on: "a")
        XCTAssertEqual(side(f.icons.image(for: URL(string: "https://www.azure.test/")!)), 4)
        XCTAssertEqual(side(f.icons.image(for: azure)), 4)
    }

    /// Security's should on the range: a page that landed on another site
    /// never sets the icon of the site the tab's address names. The tab's
    /// address normally follows the page at its commit, before the icon, so
    /// this holds where it lags behind.
    @MainActor
    func testARedirectToAnotherSiteNeverSetsTheFirstSitesIcon() {
        let f = Fixture(directory: nil, names: ["a": "https://short.test/go"])
        f.engines["a"]!.currentURL = URL(string: "https://azure.test/landed")!
        f.show(Self.siteIcon, on: "a")
        XCTAssertEqual(side(f.icons.image(for: azure)), 4, "the site the page is on takes it")
        XCTAssertNil(f.icons.image(for: URL(string: "https://short.test/")!), "the site the address named does not")
        XCTAssertEqual(side(f.icon("a")), 4, "the tab draws its page's icon")
    }

    // MARK: Relaunch from disk

    /// An icon saved wrongly before this fix heals on the next normal load of
    /// any page of the site, and a later swap does not undo that.
    @MainActor
    func testAWronglySavedIconHealsOnTheNextLoadAndStaysHealed() throws {
        let directory = newDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(FaviconStore.fileName(for: "azure.test"))
        try Self.markIcon.write(to: file)

        let f = Fixture(directory: directory)
        // A tab with no page yet (pinned, not loaded) reads the saved icon.
        let read = expectation(description: "the saved icon read")
        withObservationTracking { _ = f.icon("b") } onChange: { read.fulfill() }
        wait(for: [read], timeout: TestWait.limit)
        TestWait.forMainQueue()
        XCTAssertEqual(side(f.icon("b")), 5, "before a load, the saved icon is all there is")

        // Tab a loads: its page's icon is the site's again, in memory and on disk.
        f.show(Self.siteIcon, on: "a", after: 1)
        XCTAssertEqual(side(f.icon("b")), 4)
        XCTAssertEqual(saved("azure.test", in: directory, store: f.icons), Self.siteIcon)

        // The mark comes back to tab a later: the disk keeps the site's icon.
        f.show(Self.markIcon, on: "a", after: 60)
        XCTAssertEqual(saved("azure.test", in: directory, store: f.icons), Self.siteIcon)

        // After a relaunch, a tab with no page shows the site's icon.
        let relaunched = FaviconStore(directory: directory)
        let loaded = expectation(description: "the icon read after the relaunch")
        withObservationTracking { _ = relaunched.image(for: azure) } onChange: { loaded.fulfill() }
        wait(for: [loaded], timeout: TestWait.limit)
        TestWait.forMainQueue()
        XCTAssertEqual(side(relaunched.image(for: azure)), 4)
    }

    // MARK: Private windows

    /// Private windows draw their own tab's icon straight from its engine
    /// (PrivateBrowserView) and never reach the store; an icon recorded with
    /// `persist` false is kept in memory only.
    func testAnIconNotToPersistNeverReachesTheDisk() {
        let directory = newDirectory()
        let store = FaviconStore(directory: directory)
        XCTAssertTrue(store.store(Self.siteIcon, for: URL(string: "https://private.test/x")!, persist: false))
        XCTAssertEqual(side(store.image(for: URL(string: "https://private.test/")!)), 4)
        XCTAssertNil(saved("private.test", in: directory, store: store))
    }
}
