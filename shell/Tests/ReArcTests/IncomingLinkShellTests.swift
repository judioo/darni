import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Links from other apps on the Mac (security ruling 2026-12-05), through the browser model with
/// an engine that keeps every load pending until the test commits it:
/// - a link Darni will not open gets Darni's notice;
/// - more than five links in ten seconds wait behind "Open N more links?" (at most fifty);
/// - a link's tab or Little Darni window shows and saves its address only at commit; an error
///   page or a load that ends with no page saves none (sidebar.json checked on disk).
/// The same rules on the real WebKit engine, with a loopback server: `WebKitIncomingLinkTests`.
@MainActor
final class IncomingLinkShellTests: XCTestCase {

    /// Keeps a load pending until `commit`, as both real engines do, and reports commits the way
    /// they do (`NavigationCommitReporting`). `loadIncomingLink` leaves the address alone.
    final class LinkEngine: WebEngine, NavigationCommitReporting {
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
        let pagePrompts = PagePromptCenter()
        var onNavigationCommit: ((URL?, String?) -> Void)?
        private(set) var pending: URL?
        var hasPendingLoad: Bool { pending != nil }
        var showsErrorPage = false
        /// Every load asked for, in order: "load <url>" or "link <url>".
        private(set) var asked: [String] = []

        func load(_ url: URL) {
            asked.append("load \(url.absoluteString)")
            currentURL = url
            pending = url
        }

        func loadIncomingLink(_ url: URL) {
            asked.append("link \(url.absoluteString)")
            pending = url
        }

        /// The engine commits `url` (an error page for it, with `errorPage`) and then settles, as
        /// Chromium does: a commit and then the end of loading, both reported.
        func commit(_ url: URL, title: String? = nil, errorPage: Bool = false) {
            pending = nil
            currentURL = url
            pageTitle = title
            showsErrorPage = errorPage
            onNavigationCommit?(url, title)
            onNavigationCommit?(url, title)
        }

        /// The load ended with no page (a 204, a download, a stop): the address is the empty page's.
        func endWithNoPage() {
            pending = nil
            currentURL = IncomingLinkCommit.noPageYet
            onNavigationCommit?(currentURL, pageTitle)
        }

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
    }

    private struct Browser {
        let model: BrowserViewModel
        let file: URL
        let window: SidebarWindowID
        var store: SidebarStore { model.store }

        /// The engine made for tab or Little Darni window `id`.
        func engine(_ id: UUID) -> LinkEngine? {
            if let tab = store.tab(withID: id) {
                return model.engineHost.engine(forTabID: id, profileID: model.profileID(for: tab)) as? LinkEngine
            }
            guard let window = store.littleArcWindow(withID: id) else { return nil }
            return model.engineHost.existingLittleArcEngine(id, profileID: window.profileID) as? LinkEngine
        }

        /// sidebar.json on disk, now.
        func onDisk() -> String {
            model.persistence.flush()
            return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        }

        /// The address bar's address for a tab: the engine's, else the tab's (`CardToolbarView`).
        func bar(_ tab: SidebarModel.Tab.ID) -> URL? {
            engine(tab)?.currentURL ?? store.tab(withID: tab)?.url
        }
    }

    private var folders: [URL] = []
    /// The model holds its presenter weakly: a test's presenters live as long as the test.
    private var presenters: [RecordingWindowPresenter] = []

    override func tearDown() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
        presenters = []
        super.tearDown()
    }

    private func makeBrowser(destination: ExternalLinkDestination) throws -> Browser {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-incoming-links-\(UUID().uuidString)")
        folders.append(folder)
        let file = folder.appendingPathComponent("sidebar.json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-incoming-links-\(UUID().uuidString)"))
        model.tabUnloadDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-incoming-links-unload-\(UUID().uuidString)"))
        model.engineHost.makeEngineForTesting = { _, _, _, _ in LinkEngine() }
        model.externalLinkDestination = destination
        let window = SidebarWindowID()
        store.registerWindow(window, spaceID: store.activeSpaceID)
        store.windowBecameKey(window)
        return Browser(model: model, file: file, window: window)
    }

    private let link = URL(string: "https://incoming.example/story?id=7")!

    // MARK: - The address at commit: a tab

    func testALinksTabShowsAndSavesNoAddressUntilItsPageCommits() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let engine = try XCTUnwrap(browser.engine(tab.id))
        XCTAssertEqual(engine.asked, ["link \(link.absoluteString)"], "the engine loads the link once, keeping its address back")
        XCTAssertEqual(tab.url, IncomingLinkCommit.noPageYet, "the saved tab has no address yet")
        XCTAssertEqual(tab.title, "New Tab", "a neutral title, nothing of the link")
        XCTAssertEqual(browser.bar(tab.id), IncomingLinkCommit.noPageYet, "the bar shows nothing (the empty page)")
        XCTAssertTrue(browser.model.incomingLinkWaits(tab.id))
        XCTAssertFalse(browser.onDisk().contains("incoming.example"), "sidebar.json names no part of the link")

        // Showing the tab again never loads its empty page over the link's load.
        browser.model.loadSelectedIfNeeded()
        XCTAssertEqual(engine.asked.count, 1)

        engine.commit(link, title: "The story")
        let committed = try XCTUnwrap(browser.store.tab(withID: tab.id))
        XCTAssertEqual(committed.url, link, "the committed page's address is the tab's")
        XCTAssertEqual(committed.title, "The story")
        XCTAssertEqual(browser.bar(tab.id), link)
        XCTAssertFalse(browser.model.incomingLinkWaits(tab.id))
        XCTAssertTrue(browser.onDisk().contains("incoming.example"), "saved once committed")
        XCTAssertTrue(browser.model.incomingLinkAddresses.isEmpty)
    }

    func testARedirectSavesOnlyThePageItEndsOn() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let final = URL(string: "https://landing.example/final")!
        try XCTUnwrap(browser.engine(tab.id)).commit(final, title: "Landing")
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.url, final)
        let disk = browser.onDisk()
        XCTAssertTrue(disk.contains("landing.example"))
        XCTAssertFalse(disk.contains("incoming.example"), "the address it was redirected from is never saved")
    }

    /// Chromium commits an error page at the failed address, and reports it again when loading
    /// ends. Neither saves the address, nor the error page's title, and the tab stays new.
    func testAnErrorPageSavesNoAddress() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let engine = try XCTUnwrap(browser.engine(tab.id))
        engine.commit(link, title: "incoming.example", errorPage: true)
        browser.model.pageTitleChanged("incoming.example", engine: engine, tabID: tab.id)
        let failed = try XCTUnwrap(browser.store.tab(withID: tab.id))
        XCTAssertEqual(failed.url, IncomingLinkCommit.noPageYet, "no address saved from an error page")
        XCTAssertEqual(failed.title, "New Tab", "nor its title, which names the site")
        XCTAssertEqual(browser.bar(tab.id), link, "the bar is the engine's, with its error page (the error shown)")
        XCTAssertFalse(browser.onDisk().contains("incoming.example"))
        XCTAssertTrue(browser.model.incomingLinkWaits(tab.id), "still waiting: a reload that works is saved")

        // Showing the tab does not load the empty page over the error.
        browser.model.loadSelectedIfNeeded()
        XCTAssertEqual(engine.asked.count, 1)

        engine.commit(link, title: "The story")
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.url, link, "the reload's page committed")
    }

    func testALoadThatEndsWithNoPageSavesNothing() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let engine = try XCTUnwrap(browser.engine(tab.id))
        engine.onNavigationCommit?(nil, nil)
        engine.endWithNoPage()
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.url, IncomingLinkCommit.noPageYet)
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.title, "New Tab")
        XCTAssertFalse(browser.onDisk().contains("incoming.example"))
    }

    /// An address the person types into the link's tab is theirs: from then on the tab's commits
    /// go their usual way, as before.
    func testAnAddressThePersonTypesEndsTheWait() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let typed = URL(string: "https://typed.example/")!
        browser.store.updateTab(tab.id, title: "typed.example", url: typed)
        XCTAssertFalse(browser.model.incomingLinkWaits(tab.id))
        try XCTUnwrap(browser.engine(tab.id)).commit(typed, title: "Typed")
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.url, typed)
        XCTAssertTrue(browser.model.incomingLinkAddresses.isEmpty)
    }

    func testTheSameLinkAgainFocusesItsWaitingTab() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let count = browser.store.displayTabs().count
        let other = browser.store.addTab(kind: .today, title: "Other", url: URL(string: "https://other.example/")!)
        browser.model.selectTab(other.id)
        browser.model.openExternalURL(link)
        XCTAssertEqual(browser.store.displayTabs().count, count + 1, "no second tab for the same link (only Other was added)")
        XCTAssertEqual(browser.store.selectedTabID, tab.id, "the waiting tab is focused")
    }

    /// An Air Traffic Control rule's space: the space comes to the front, and its new tab waits
    /// for the link's page too.
    func testARulesSpaceTabWaitsForThePageToo() throws {
        let browser = try makeBrowser(destination: .littleArc)
        let work = browser.store.addSpace(name: "Work", theme: .default, profileID: browser.store.activeProfileID)
        browser.model.linkRouting = LinkRoutingState(rules: [LinkRoutingRule(pattern: "incoming.example", destination: .space(work.id))])
        browser.model.openExternalURL(link)
        XCTAssertEqual(browser.store.activeSpaceID, work.id)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        XCTAssertEqual(tab.url, IncomingLinkCommit.noPageYet)
        XCTAssertEqual(browser.engine(tab.id)?.asked, ["link \(link.absoluteString)"])
        XCTAssertFalse(browser.onDisk().contains("incoming.example"))
        try XCTUnwrap(browser.engine(tab.id)).commit(link, title: "The story")
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.url, link)
    }

    func testAClosedTabTakesItsWaitingLinkWithIt() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        browser.model.deleteTab(tab.id)
        TestWait.until("the follow-up forgets the closed tab's link") { browser.model.incomingLinkAddresses.isEmpty }
    }

    // MARK: - The address at commit: Little Darni

    func testALinksLittleDarniShowsAndSavesNoAddressUntilItsPageCommits() throws {
        let browser = try makeBrowser(destination: .littleArc)
        browser.model.openExternalURL(link)
        let window = try XCTUnwrap(browser.store.littleArcLiveWindows.last)
        let engine = try XCTUnwrap(browser.engine(window.id))
        XCTAssertEqual(window.url, IncomingLinkCommit.noPageYet)
        XCTAssertEqual(window.title, "Little Darni")
        XCTAssertEqual(engine.asked, ["link \(link.absoluteString)"], "only the link is loaded, never its empty page over it")
        XCTAssertEqual(LittleArcChrome.addressText(for: engine.currentURL ?? window.url), "", "the window's address shows nothing")
        XCTAssertFalse(browser.onDisk().contains("incoming.example"))

        // The same link again brings this window forward: no second one.
        browser.model.clearLittleArcOpenRequests()
        browser.model.openExternalURL(link)
        XCTAssertEqual(browser.store.littleArcLiveWindows.map(\.id), [window.id])
        XCTAssertEqual(browser.model.littleArcOpenRequests, [window.id])

        engine.commit(link, title: "The story")
        XCTAssertEqual(browser.store.littleArcWindow(withID: window.id)?.url, link)
        XCTAssertEqual(LittleArcChrome.addressText(for: engine.currentURL), "incoming.example")
        XCTAssertTrue(browser.onDisk().contains("incoming.example"))
    }

    func testALittleDarniErrorPageSavesNoAddress() throws {
        let browser = try makeBrowser(destination: .littleArc)
        browser.model.openExternalURL(link)
        let window = try XCTUnwrap(browser.store.littleArcLiveWindows.last)
        let engine = try XCTUnwrap(browser.engine(window.id))
        engine.commit(link, title: "incoming.example", errorPage: true)
        XCTAssertEqual(browser.store.littleArcWindow(withID: window.id)?.url, IncomingLinkCommit.noPageYet)
        XCTAssertFalse(browser.onDisk().contains("incoming.example"))
        browser.model.loadLittleArcIfNeeded(window.id)
        XCTAssertEqual(engine.asked.count, 1, "the empty page is not loaded over the error")
    }

    // MARK: - Refused links

    func testALinkDarniWillNotOpenGetsANotice() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        let count = browser.store.displayTabs().count
        for text in ["http:example", "ftp://files.example/a", "javascript:alert(1)"] {
            browser.model.toast = nil
            browser.model.openExternalURL(try XCTUnwrap(URL(string: text)))
            XCTAssertEqual(browser.model.toast?.message, "Darni only opens web links", text)
        }
        XCTAssertEqual(browser.store.displayTabs().count, count, "nothing opened")
        XCTAssertTrue(browser.store.littleArcLiveWindows.isEmpty)
        XCTAssertNil(browser.model.heldExternalLinks, "a refused link is not counted")
    }

    // MARK: - The flood guard

    private func links(_ count: Int, from first: Int = 0) -> [URL] {
        (first ..< first + count).map { URL(string: "https://burst.example/\($0)")! }
    }

    func testABurstOpensFiveAndAsksAboutTheRest() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        let start = Date()
        let before = browser.store.displayTabs().count
        for (index, url) in links(8).enumerated() { browser.model.openExternalURL(url, at: start.addingTimeInterval(Double(index) * 0.1)) }
        XCTAssertEqual(browser.store.displayTabs().count, before + 5, "five open")
        let held = try XCTUnwrap(browser.model.heldExternalLinks)
        XCTAssertEqual(held.urls, links(3, from: 5))
        XCTAssertEqual(held.title, "Open 3 more links?")
        XCTAssertTrue(browser.model.showsQuestion(.heldLinks, in: browser.window), "asked on the key window's Darni card")
        XCTAssertEqual(browser.model.questionWindows[.heldLinks], browser.window)

        browser.model.answerHeldLinks(open: true)
        XCTAssertEqual(browser.store.displayTabs().count, before + 8, "Open opens every held link")
        XCTAssertNil(browser.model.heldExternalLinks)
        XCTAssertNil(browser.model.questionWindows[.heldLinks])
        XCTAssertEqual(browser.store.selectedTab.flatMap { browser.model.incomingLinkAddresses[$0.id] }, links(1, from: 7)[0],
                       "the last one is on screen")
    }

    func testDontOpenDropsTheHeldLinks() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        let start = Date()
        let before = browser.store.displayTabs().count
        for url in links(7) { browser.model.openExternalURL(url, at: start) }
        browser.model.answerHeldLinks(open: false)
        XCTAssertEqual(browser.store.displayTabs().count, before + 5)
        XCTAssertNil(browser.model.heldExternalLinks)
    }

    func testAtMostFiftyWait() throws {
        let browser = try makeBrowser(destination: .littleArc)
        let start = Date()
        for url in links(70) { browser.model.openExternalURL(url, at: start) }
        XCTAssertEqual(browser.store.littleArcLiveWindows.count, 5)
        XCTAssertEqual(browser.model.heldExternalLinks?.urls.count, 50)
        XCTAssertEqual(browser.model.heldExternalLinks?.title, "Open 50 more links?")
        browser.model.answerHeldLinks(open: true)
        XCTAssertEqual(browser.store.littleArcLiveWindows.count, 55, "the 15 past the cap were dropped")
    }

    /// The window that asked closes: the question is withdrawn as Don't Open.
    func testClosingTheWindowThatAskedIsDontOpen() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        let before = browser.store.displayTabs().count
        for url in links(9) { browser.model.openExternalURL(url, at: Date()) }
        browser.model.withdrawQuestions(closing: browser.window)
        XCTAssertNil(browser.model.heldExternalLinks)
        XCTAssertEqual(browser.store.displayTabs().count, before + 5)
    }

    /// A burst while no browser window is open (only Little Darni): the question belongs to no
    /// window, so it is withdrawn when a window opens, and that window says how many links were not
    /// opened, the count only (security, MERGE-5f7a44b76..6c061d7f5).
    func testABurstWithNoWindowSaysHowManyLinksWerentOpened() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-incoming-links-\(UUID().uuidString)")
        folders.append(folder)
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-incoming-links-\(UUID().uuidString)"))
        model.engineHost.makeEngineForTesting = { _, _, _, _ in LinkEngine() }
        model.externalLinkDestination = .littleArc
        XCTAssertNil(store.keyWindowID, "no browser window")
        for url in links(62) { model.openExternalURL(url, at: Date()) }
        XCTAssertEqual(store.littleArcLiveWindows.count, 5)
        XCTAssertNil(model.questionWindows[.heldLinks], "asked of no window")
        XCTAssertNil(model.toast)

        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 100, height: 100),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        model.noteBrowserWindow(window, id: SidebarWindowID())
        XCTAssertNil(model.heldExternalLinks, "withdrawn as Don't Open")
        XCTAssertEqual(store.littleArcLiveWindows.count, 5, "none of them opened")
        XCTAssertEqual(model.toast?.message, "57 links weren't opened", "50 held and 7 past the cap; the count only")
        XCTAssertFalse(model.toast?.message.contains("burst.example") ?? true)
    }

    /// A burst whose question the person saw and closed with its window says nothing more.
    func testClosingTheWindowWithTheQuestionShowsNoCount() throws {
        let browser = try makeBrowser(destination: .activeSpace)
        for url in links(9) { browser.model.openExternalURL(url, at: Date()) }
        browser.model.toast = nil
        browser.model.withdrawQuestions(closing: browser.window)
        XCTAssertNil(browser.model.toast)
    }

    /// A burst handed over before the model or the engine was ready (`open` with many links at
    /// launch) goes through the same guard when it is let through.
    func testABurstQueuedAtLaunchGoesThroughTheGuard() throws {
        let router = ExternalLinkRouter()
        router.hold()
        for url in links(9) { router.receive(url) }
        let browser = try makeBrowser(destination: .activeSpace)
        let before = browser.store.displayTabs().count
        router.attach(browser.model)
        XCTAssertEqual(browser.store.displayTabs().count, before)
        router.release()
        XCTAssertEqual(browser.store.displayTabs().count, before + 5)
        XCTAssertEqual(browser.model.heldExternalLinks?.urls.count, 4)
    }
}

// MARK: - The card where the person will see it

/// On screen, 2026-12-06 (shipped 2326, links set to open in Little Darni): seven links opened
/// five Little Darni windows over the browser window, and "Open 2 more links?" showed on the
/// browser window under them. The card is drawn by the Little Darni window in front, and a
/// browser window that draws it behind another window comes forward. The flood rule, the
/// counts and the answers are the ones above.
extension IncomingLinkShellTests {

    /// A browser whose presenter says which window is in front, as the Chromium shell does.
    private func makeBrowser(destination: ExternalLinkDestination, front: FrontWindow?) throws -> (Browser, RecordingWindowPresenter) {
        let browser = try makeBrowser(destination: destination)
        let presenter = RecordingWindowPresenter()
        presenter.followsFront = true
        presenter.front = front
        presenters.append(presenter)
        browser.model.windowPresenter = presenter
        return (browser, presenter)
    }

    /// The reported burst: seven links, Little Darni as their destination, a browser window open.
    func testABurstIntoLittleDarniAsksOnTheLittleDarniWindowInFront() throws {
        let (browser, presenter) = try makeBrowser(destination: .littleArc, front: nil)
        let (model, store) = (browser.model, browser.store)
        presenter.front = .browser(browser.window)
        let tabs = store.displayTabs().count
        for url in links(7) { model.openExternalURL(url, at: Date()) }

        let little = store.littleArcLiveWindows.map(\.id)
        XCTAssertEqual(little.count, 5, "five open, each in a Little Darni window in front")
        XCTAssertEqual(presenter.shown, little.map { RecordingWindowPresenter.Shown(id: $0, inFront: true) })
        XCTAssertEqual(store.displayTabs().count, tabs)
        let held = try XCTUnwrap(model.heldExternalLinks)
        XCTAssertEqual(held.urls, links(2, from: 5))
        XCTAssertEqual(held.title, "Open 2 more links?")

        XCTAssertEqual(presenter.front, .littleArc(little[4]), "the fifth window is the one in front")
        XCTAssertEqual(model.heldLinksLittleArcID, little[4], "the card is the front window's")
        XCTAssertTrue(model.showsHeldLinks(inLittleArc: little[4]))
        for id in little.dropLast() { XCTAssertFalse(model.showsHeldLinks(inLittleArc: id), "one card, not one in every window") }
        XCTAssertFalse(model.showsQuestion(.heldLinks, in: browser.window), "the browser window under them draws no card")
        XCTAssertTrue(presenter.focused.isEmpty, "and is not brought over the windows the links opened")
        XCTAssertEqual(model.questionWindows[.heldLinks], browser.window, "the window that asked is still the key browser window")
        XCTAssertTrue(model.browserQuestionIsPending, "a question waits, for whoever asks (scripting)")

        // Open is the card's own click: every held link opens the way the others did.
        model.answerHeldLinks(open: true)
        XCTAssertEqual(store.littleArcLiveWindows.count, 7)
        XCTAssertNil(model.heldExternalLinks)
        XCTAssertNil(model.heldLinksLittleArcID, "no window draws a card that was answered")
        XCTAssertNil(model.questionWindows[.heldLinks])
    }

    func testDontOpenOnTheLittleDarniCardOpensNothing() throws {
        let (browser, presenter) = try makeBrowser(destination: .littleArc, front: nil)
        presenter.front = .browser(browser.window)
        for url in links(9) { browser.model.openExternalURL(url, at: Date()) }
        let card = try XCTUnwrap(browser.model.heldLinksLittleArcID)
        XCTAssertEqual(card, browser.store.littleArcLiveWindows.last?.id)
        browser.model.answerHeldLinks(open: false)
        XCTAssertNil(browser.model.heldExternalLinks)
        XCTAssertNil(browser.model.heldLinksLittleArcID)
        XCTAssertEqual(browser.store.littleArcLiveWindows.count, 5, "none of the four held links opened")
        XCTAssertTrue(presenter.focused.isEmpty)
    }

    /// The fifty-link cap and the count that follows the burst are the same on a Little Darni card.
    func testTheCountFollowsTheBurstOnTheLittleDarniCard() throws {
        let (browser, presenter) = try makeBrowser(destination: .littleArc, front: nil)
        presenter.front = .browser(browser.window)
        for url in links(6) { browser.model.openExternalURL(url, at: Date()) }
        let card = try XCTUnwrap(browser.model.heldLinksLittleArcID)
        XCTAssertEqual(browser.model.heldExternalLinks?.title, "Open 1 more link?")
        for url in links(64, from: 6) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertEqual(browser.model.heldExternalLinks?.title, "Open 50 more links?")
        XCTAssertEqual(browser.model.heldExternalLinks?.dropped, 15)
        XCTAssertEqual(browser.model.heldLinksLittleArcID, card, "the same window draws it while links join")
        XCTAssertEqual(browser.store.littleArcLiveWindows.count, 5)
    }

    /// The card follows the keyboard among the windows that can draw it, and stays where it
    /// is while another kind of window or another app has the keyboard.
    func testTheCardFollowsTheKeyboardBetweenLittleDarniAndTheBrowserWindow() throws {
        let (browser, presenter) = try makeBrowser(destination: .littleArc, front: nil)
        let model = browser.model
        presenter.front = .browser(browser.window)
        for url in links(7) { model.openExternalURL(url, at: Date()) }
        let little = browser.store.littleArcLiveWindows.map(\.id)
        XCTAssertEqual(model.heldLinksLittleArcID, little[4])

        // The person clicks another Little Darni window of the burst.
        model.keyLittleArcID = little[1]
        XCTAssertTrue(model.showsHeldLinks(inLittleArc: little[1]))
        XCTAssertFalse(model.showsHeldLinks(inLittleArc: little[4]))

        // Another app, Settings or a private window takes the keyboard: the card stays put.
        model.keyLittleArcID = nil
        XCTAssertEqual(model.heldLinksLittleArcID, little[1])
        XCTAssertFalse(model.showsQuestion(.heldLinks, in: browser.window))

        // The browser window takes it: the card is the browser window's again.
        model.windowBecameKey(browser.window)
        XCTAssertNil(model.heldLinksLittleArcID)
        XCTAssertTrue(model.showsQuestion(.heldLinks, in: browser.window))
        for id in little { XCTAssertFalse(model.showsHeldLinks(inLittleArc: id)) }

        // And back.
        model.keyLittleArcID = little[4]
        XCTAssertTrue(model.showsHeldLinks(inLittleArc: little[4]))
        XCTAssertFalse(model.showsQuestion(.heldLinks, in: browser.window))
        XCTAssertEqual(model.heldExternalLinks?.urls.count, 2, "nothing was answered on the way")
        XCTAssertTrue(presenter.focused.isEmpty)
    }

    /// The question goes with the window that draws its card, as Don't Open.
    func testClosingTheLittleDarniWindowThatDrawsTheCardIsDontOpen() throws {
        let (browser, presenter) = try makeBrowser(destination: .littleArc, front: nil)
        let model = browser.model
        presenter.front = .browser(browser.window)
        for url in links(8) { model.openExternalURL(url, at: Date()) }
        let little = browser.store.littleArcLiveWindows.map(\.id)

        // Another window of the burst closes: the question stays.
        model.closeLittleArcWindow(little[0])
        XCTAssertEqual(model.heldExternalLinks?.urls.count, 3)
        XCTAssertEqual(model.heldLinksLittleArcID, little[4])

        model.toast = nil
        model.closeLittleArcWindow(little[4])
        XCTAssertNil(model.heldExternalLinks, "withdrawn as Don't Open")
        XCTAssertNil(model.heldLinksLittleArcID)
        XCTAssertEqual(browser.store.littleArcLiveWindows.count, 3, "no held link opened")
        XCTAssertFalse(model.showsQuestion(.heldLinks, in: browser.window), "and it is not kept for another window")
        XCTAssertNil(model.toast, "the person saw the card: nothing more is said")
    }

    /// The window that asked is still the key browser window: the question goes with it, as before.
    func testClosingTheBrowserWindowThatAskedWithdrawsTheLittleDarniCard() throws {
        let (browser, presenter) = try makeBrowser(destination: .littleArc, front: nil)
        presenter.front = .browser(browser.window)
        for url in links(7) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertNotNil(browser.model.heldLinksLittleArcID)
        browser.model.withdrawQuestions(closing: browser.window)
        XCTAssertNil(browser.model.heldExternalLinks)
        XCTAssertNil(browser.model.heldLinksLittleArcID)
        XCTAssertEqual(browser.store.littleArcLiveWindows.count, 5)
    }

    /// Links that open as tabs while Settings, a private window or the Task Manager is in
    /// front (or the browser window is minimised): the window that draws the card comes
    /// forward, once, however many links join the question.
    func testTheBrowserWindowThatDrawsTheCardComesForwardFromBehindAnotherWindow() throws {
        let (browser, presenter) = try makeBrowser(destination: .activeSpace, front: .other)
        presenter.followsFront = false
        for url in links(9) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertEqual(browser.model.heldExternalLinks?.urls.count, 4)
        XCTAssertEqual(presenter.focused, [browser.window], "brought forward once, when the question was asked")
        XCTAssertNil(browser.model.heldLinksLittleArcID)
        XCTAssertTrue(browser.model.showsQuestion(.heldLinks, in: browser.window))

        // A new burst is a new question.
        browser.model.answerHeldLinks(open: false)
        for url in links(2, from: 20) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertEqual(presenter.focused, [browser.window, browser.window])
    }

    /// The usual case stays as it was: the key browser window is in front and nothing is reordered.
    func testABrowserWindowInFrontIsLeftWhereItIs() throws {
        let (browser, presenter) = try makeBrowser(destination: .activeSpace, front: nil)
        presenter.front = .browser(browser.window)
        for url in links(7) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertTrue(presenter.focused.isEmpty)
        XCTAssertNil(browser.model.heldLinksLittleArcID)
        XCTAssertTrue(browser.model.showsQuestion(.heldLinks, in: browser.window))
    }

    /// Another browser window is in front of the key one (the one that draws the card).
    func testTheKeyBrowserWindowComesForwardFromBehindAnotherBrowserWindow() throws {
        let (browser, presenter) = try makeBrowser(destination: .activeSpace, front: nil)
        presenter.front = .browser(SidebarWindowID())
        for url in links(7) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertEqual(presenter.focused, [browser.window])
    }

    /// Under SwiftUI's scenes nobody can say which window is in front, and a new Little Darni
    /// window reports that it has the keyboard a moment after it opens: the card is the
    /// browser window's until then, and the Little Darni window's from the report on.
    func testWithoutAPresenterTheCardGoesToTheLittleDarniWindowWhenItReportsTheKeyboard() throws {
        let browser = try makeBrowser(destination: .littleArc)
        let model = browser.model
        XCTAssertNil(model.windowPresenter)
        for url in links(7) { model.openExternalURL(url, at: Date()) }
        let last = try XCTUnwrap(browser.store.littleArcLiveWindows.last?.id)
        XCTAssertNil(model.heldLinksLittleArcID)
        XCTAssertTrue(model.showsQuestion(.heldLinks, in: browser.window))
        model.keyLittleArcID = last
        XCTAssertTrue(model.showsHeldLinks(inLittleArc: last))
        XCTAssertFalse(model.showsQuestion(.heldLinks, in: browser.window))

        // Already on record when the next burst asks: the card is that window's at once.
        model.answerHeldLinks(open: false)
        for url in links(1, from: 30) { model.openExternalURL(url, at: Date()) }
        XCTAssertTrue(model.showsHeldLinks(inLittleArc: last))
    }

    /// A presenter that cannot say (the onboarding is up) brings nothing forward.
    func testAPresenterThatCannotSayBringsNothingForward() throws {
        let (browser, presenter) = try makeBrowser(destination: .activeSpace, front: nil)
        for url in links(7) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertTrue(presenter.focused.isEmpty)
        XCTAssertTrue(browser.model.showsQuestion(.heldLinks, in: browser.window))
    }

    /// A burst with only Little Darni open was a question nobody could see. Now the window
    /// in front draws it. It is still no browser window's, so a browser window that opens
    /// later withdraws it and says the count (security, MERGE-5f7a44b76..6c061d7f5).
    func testABurstWithNoBrowserWindowAsksOnTheLittleDarniWindowInFront() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-incoming-links-\(UUID().uuidString)")
        folders.append(folder)
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-incoming-links-\(UUID().uuidString)"))
        model.engineHost.makeEngineForTesting = { _, _, _, _ in LinkEngine() }
        model.externalLinkDestination = .littleArc
        let presenter = RecordingWindowPresenter()
        presenter.followsFront = true
        presenter.front = .other
        model.windowPresenter = presenter
        XCTAssertNil(store.keyWindowID, "no browser window")
        for url in links(8) { model.openExternalURL(url, at: Date()) }
        let last = try XCTUnwrap(store.littleArcLiveWindows.last?.id)
        XCTAssertTrue(model.showsHeldLinks(inLittleArc: last), "the Little Darni window in front draws the card")
        XCTAssertNil(model.questionWindows[.heldLinks], "asked of no browser window")
        XCTAssertTrue(presenter.focused.isEmpty)

        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 100, height: 100),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        model.noteBrowserWindow(window, id: SidebarWindowID())
        XCTAssertNil(model.heldExternalLinks, "withdrawn as Don't Open")
        XCTAssertNil(model.heldLinksLittleArcID)
        XCTAssertEqual(store.littleArcLiveWindows.count, 5)
        XCTAssertEqual(model.toast?.message, "3 links weren't opened")
    }

    /// The questions the person asks are not moved by any of this.
    func testOnlyHeldLinksIsEverALittleDarniWindows() throws {
        let (browser, presenter) = try makeBrowser(destination: .littleArc, front: nil)
        presenter.front = .browser(browser.window)
        for url in links(7) { browser.model.openExternalURL(url, at: Date()) }
        XCTAssertNotNil(browser.model.heldLinksLittleArcID)
        for question in BrowserQuestion.allCases {
            XCTAssertEqual(question.showsInBrowserWindow(in: browser.model), question != .heldLinks, "\(question)")
        }
        XCTAssertFalse(browser.model.browserWindowQuestionIsDue, "no browser window is held for a card it will not draw")
    }
}

extension BrowserViewModel {
    /// Tests: the link a tab or Little Darni window waits for (its address is saved at commit),
    /// else its saved address.
    func linkOrSavedAddress(of id: UUID?) -> URL? {
        guard let id else { return nil }
        return incomingLinkAddresses[id] ?? store.tab(withID: id)?.url ?? store.littleArcWindow(withID: id)?.url
    }
}
