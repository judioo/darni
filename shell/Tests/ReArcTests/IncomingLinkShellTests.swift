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

    override func tearDown() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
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

extension BrowserViewModel {
    /// Tests: the link a tab or Little Darni window waits for (its address is saved at commit),
    /// else its saved address.
    func linkOrSavedAddress(of id: UUID?) -> URL? {
        guard let id else { return nil }
        return incomingLinkAddresses[id] ?? store.tab(withID: id)?.url ?? store.littleArcWindow(withID: id)?.url
    }
}
