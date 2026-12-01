import AppKit
import Combine
import SidebarModel
import SwiftUI
import XCTest
@testable import ReArc

/// Showing a tab loads its stored page only into an engine with no load of its own pending: a
/// load asked for in the same run-loop turn as showing the tab is newer and wins (2026-12-01, the
/// self-test's fullscreen fixture on 159 lost to its tab's stored page).
@MainActor
final class LoadStoredPageTests: XCTestCase {
    /// An engine that keeps a load pending until the test commits or ends it, as both real engines do.
    final class PendingEngine: WebEngine {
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
        private(set) var pending: URL?
        var hasPendingLoad: Bool { pending != nil }
        private(set) var loads: [URL] = []

        init(url: URL) { currentURL = url }

        func load(_ url: URL) {
            loads.append(url)
            currentURL = url
            pending = url
        }
        func commit() { pending = nil }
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

    private let stored = URL(string: "https://stored.test/a")!
    private let asked = URL(string: "https://asked.test/fullscreen")!

    private func makeModel() -> (BrowserViewModel, SidebarModel.Tab, PendingEngine) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-stored-page-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let tab = store.addTab(kind: .today, title: "A", url: stored)
        let engine = PendingEngine(url: stored)
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        model.selectTab(tab.id)
        XCTAssertEqual(engine.loads, [], "the engine already shows the stored page")
        return (model, tab, engine)
    }

    /// The race: a load asked for, then the tab shown in the same turn. The load asked for stays.
    func testShowingTheTabKeepsALoadAskedForInTheSameTurn() {
        let (model, tab, engine) = makeModel()
        engine.load(asked)
        model.selectTab(tab.id)
        model.loadSelectedIfNeeded()
        model.loadStoredPageIfNeeded(engine, for: tab)
        XCTAssertEqual(engine.loads, [asked], "the stored page replaced the load asked for")
        XCTAssertEqual(engine.currentURL, asked)
    }

    /// No load pending: an engine showing another page gets the tab's stored page, as before.
    func testAnEngineWithNothingPendingStillGetsTheStoredPage() {
        let (model, tab, engine) = makeModel()
        engine.load(asked)
        engine.commit()
        model.loadSelectedIfNeeded()
        XCTAssertEqual(engine.loads, [asked, stored])
        XCTAssertEqual(engine.currentURL, stored)
    }

    /// An engine on the stored page is left alone, pending or not.
    func testAnEngineOnTheStoredPageIsLeftAlone() {
        let (model, tab, engine) = makeModel()
        model.loadStoredPageIfNeeded(engine, for: tab)
        engine.load(stored)
        model.loadStoredPageIfNeeded(engine, for: tab)
        XCTAssertEqual(engine.loads, [stored])
    }

    /// Engines that do not track loads (the protocol's default) behave as before.
    func testTheProtocolDefaultIsNothingPending() {
        let plain = PlainEngine(url: stored)
        XCTAssertFalse(plain.hasPendingLoad)
    }

    // MARK: WebKit's engine

    private var server: WebKitFixtureServer!

    override func setUp() async throws {
        server = try WebKitFixtureServer()
        server.route("/a", .page(title: "a"))
        server.route("/b", .page(title: "b"))
        server.route("/c", .page(title: "c"))
        server.route("/empty", .init(status: 204))
        server.route("/redirect/empty", .init(status: 302, headers: ["Location": "/empty"]))
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
    }

    private func webKitEngine(showing path: String) -> WKEngine {
        let engine = WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true))
        engine.load(server.url(path))
        TestWait.until("\(path) committed") { !engine.hasPendingLoad && engine.webView.url == server.url(path) && !engine.webView.isLoading }
        return engine
    }

    func testWebKitKeepsALoadPendingUntilItCommits() {
        let engine = webKitEngine(showing: "/a")
        engine.load(server.url("/b"))
        XCTAssertTrue(engine.hasPendingLoad)
        XCTAssertEqual(engine.currentURL, server.url("/b"))
        TestWait.until("/b committed") { !engine.hasPendingLoad }
        XCTAssertEqual(engine.currentURL, server.url("/b"))
    }

    /// A load that ends with no page (a 204): nothing pending, and the address is the page still shown.
    func testWebKitALoadWithNoPageGoesBackToThePageShown() {
        let engine = webKitEngine(showing: "/a")
        engine.load(server.url("/empty"))
        XCTAssertTrue(engine.hasPendingLoad)
        TestWait.until("the 204 ended") { !engine.hasPendingLoad && !engine.webView.isLoading }
        XCTAssertEqual(engine.webView.url, server.url("/a"))
        XCTAssertEqual(engine.currentURL, server.url("/a"), "the address stayed on a load that showed nothing")
    }

    /// A load that redirects to a 204 (security should-fix, 2026-12-01): WebKit's navigation object
    /// is the same through the redirect, so its end is the load's; the address goes back to /a.
    func testWebKitARedirectToA204GoesBackToThePageShown() {
        let engine = webKitEngine(showing: "/a")
        engine.load(server.url("/redirect/empty"))
        XCTAssertTrue(engine.hasPendingLoad)
        TestWait.until("the redirected 204 ended") { !engine.hasPendingLoad && !engine.webView.isLoading }
        XCTAssertEqual(engine.webView.title, "a")
        XCTAssertEqual(engine.currentURL, server.url("/a"), "the address stayed on the redirect")
    }

    /// A newer load replaces an older one: the older one's cancel leaves the newer one pending.
    func testWebKitANewerLoadStaysPendingWhenTheOlderIsCancelled() {
        let engine = webKitEngine(showing: "/a")
        engine.load(server.url("/b"))
        engine.load(server.url("/c"))
        XCTAssertTrue(engine.hasPendingLoad)
        TestWait.until("/c committed") { !engine.hasPendingLoad && engine.webView.url == server.url("/c") && !engine.webView.isLoading }
        XCTAssertEqual(engine.currentURL, server.url("/c"))
    }

    /// Stop at once: WebKit says nothing of a load stopped before it began, so Stop itself ends it
    /// and the address goes back to the page shown.
    func testWebKitStopEndsThePendingLoad() {
        let engine = webKitEngine(showing: "/a")
        engine.load(server.url("/b"))
        engine.stopLoading()
        XCTAssertFalse(engine.hasPendingLoad)
        XCTAssertEqual(engine.currentURL, server.url("/a"), "the address stayed on the stopped load")
        // Still so a moment later, and the page shown is still /a (WebKit's own url keeps the
        // stopped load's address, so the page's title is the witness).
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(engine.webView.title, "a")
        XCTAssertEqual(engine.currentURL, server.url("/a"), "the address is not the page shown")
    }
}
