import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The address bar and the saved tab while a load is on its way, on the WebKit engine, with real
/// `WKEngine`s, a loopback server and no window (security, 2026-12-03: the iOS app showed and
/// saved a page-started load's address before the server answered).
///
/// The rule is Chrome's pending-entry rule:
/// - a load the page starts (a link, a script, a form, a redirect) leaves the bar and the saved
///   tab on the page shown until the new page commits;
/// - a load the person starts (an address typed) may show its target at once, and the address
///   goes back when the load ends with no page;
/// - a page never puts an address in the saved tab before its page commits.
///
/// `WKWebView.url` names the new address from the moment a load starts, so each test first shows
/// that WebKit's own URL has moved (the hazard is there) and then that the shell has not.
///
/// The second site is `localhost`, the same loopback server under another host name. A slow
/// address is one the server holds (`WebKitFixtureServer.hold`). Each step's addresses are
/// printed as `address-timeline:` lines, for docs/releases/next/mac-address-spoof-check.md.
@MainActor
final class WebKitAddressSpoofTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private var dataStores: Set<UUID> = []
    private var browsers: [BrowserViewModel] = []
    private var scratch: URL!

    override func setUp() async throws {
        WebKitProfileStores.keepsProfilesOnDisk = true
        server = try WebKitFixtureServer()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-webkit-address-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        // Loads still held end with the server; the pages go before their stores.
        server.stop()
        server = nil
        for model in browsers {
            for profile in model.store.profiles { model.engineHost.evictEngines(forProfileID: profile.id) }
        }
        browsers = []
        await WebKitTestStores.remove(dataStores)
        dataStores = []
        try? FileManager.default.removeItem(at: scratch)
        WebKitProfileStores.keepsProfilesOnDisk = false
    }

    // MARK: - A tab of a browser model

    /// One selected tab of a browser model on a throwaway sidebar file, showing page A.
    private struct Page {
        let model: BrowserViewModel
        let store: SidebarStore
        let tabID: SidebarModel.Tab.ID
        let engine: WKEngine
        let file: URL
    }

    /// What the shell shows and keeps for the tab at one moment.
    private struct Addresses: Equatable {
        /// The address bar's (`CardToolbarView`, `SidebarToolbarView`: the engine's address, else the tab's).
        var bar: URL?
        /// The tab in the model, which is what sidebar.json is written from.
        var saved: URL?
        /// The tab in sidebar.json on disk, after a flush.
        var onDisk: URL?
        /// WebKit's own URL, which runs ahead of the page shown.
        var webKit: URL?
        var lock: WebSecurityState
        var rowTitle: String?
    }

    private func wait(_ what: String, timeout: TimeInterval = TestWait.limit, file: StaticString = #filePath, line: UInt = #line,
                      until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func evaluate(_ script: String, in engine: WKEngine, file: StaticString = #filePath, line: UInt = #line) async throws {
        _ = try await TestWait.answer("the page's answer to \(script)", file: file, line: line) {
            try await engine.webView.evaluateJavaScript(script)
        }
    }

    /// A browser whose selected tab shows `path` of the first site, loaded and settled.
    private func openPage(_ path: String, title: String, file: StaticString = #filePath, line: UInt = #line) async throws -> Page {
        let store = SidebarStore(spaces: [Space(name: "Engage", sortRank: "a")])
        let sidebarFile = scratch.appendingPathComponent("sidebar-\(UUID().uuidString).json")
        let persistence = SidebarFilePersistence(fileURL: sidebarFile)
        let model = BrowserViewModel(store: store, persistence: persistence, syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-webkit-address-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-webkit-address-links-\(UUID().uuidString)")!
        browsers.append(model)
        let window = SidebarWindowID()
        store.registerWindow(window, spaceID: store.activeSpaceID)
        store.windowBecameKey(window)
        for profile in store.profiles { dataStores.insert(profile.id) }
        let tab = store.addTab(kind: .today, title: "A", url: server.url(path))
        store.selectTab(tab.id)
        model.loadSelectedIfNeeded()
        let profile = try XCTUnwrap(store.spaceContaining(tabID: tab.id).flatMap { store.space(withID: $0)?.profileID })
        let engine = try XCTUnwrap(model.engineHost.engine(forTabID: tab.id, profileID: profile) as? WKEngine,
                                   "a WebKit build makes WebKit pages", file: file, line: line)
        try await wait("\(path) to load", file: file, line: line) {
            engine.webView.title == title && !engine.isLoading && !engine.webView.isLoading && store.tab(withID: tab.id)?.title == title
        }
        return Page(model: model, store: store, tabID: tab.id, engine: engine, file: sidebarFile)
    }

    private func addresses(of page: Page) -> Addresses {
        let tab = page.store.tab(withID: page.tabID)
        page.model.persistence.flush()
        return Addresses(bar: page.engine.currentURL ?? tab?.url, saved: tab?.url, onDisk: Self.savedURL(of: page.tabID, in: page.file),
                         webKit: page.engine.webView.url, lock: page.engine.securityState, rowTitle: tab?.title)
    }

    /// The tab's `url` in a sidebar.json, found by its id wherever the file keeps it.
    private static func savedURL(of tabID: SidebarModel.Tab.ID, in file: URL) -> URL? {
        guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        func find(_ value: Any) -> String? {
            if let dictionary = value as? [String: Any] {
                if (dictionary["id"] as? String)?.caseInsensitiveCompare(tabID.uuidString) == .orderedSame, let url = dictionary["url"] as? String {
                    return url
                }
                for child in dictionary.values { if let found = find(child) { return found } }
            } else if let array = value as? [Any] {
                for child in array { if let found = find(child) { return found } }
            }
            return nil
        }
        return find(json).flatMap(URL.init(string:))
    }

    /// Prints the step's addresses and returns them.
    @discardableResult
    private func note(_ step: String, _ page: Page, test: String = #function) -> Addresses {
        let now = addresses(of: page)
        func text(_ url: URL?) -> String { url.map { "\($0.host() ?? "-")\($0.path)" } ?? "nil" }
        print("address-timeline: \(test) | \(step) | WebKit's URL \(text(now.webKit)) | bar \(text(now.bar)) | saved tab \(text(now.saved))"
            + " | sidebar.json \(text(now.onDisk)) | lock \(now.lock) | row title \(now.rowTitle ?? "nil")")
        return now
    }

    /// The load is on its way: the server holds its request, and WebKit's own URL has had time to
    /// reach the shell (its KVO is answered a main-queue turn later).
    private func waitForHeldLoad(_ path: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the request for \(path) to reach the server", file: file, line: line) { self.server.waiting(on: path) > 0 }
        try await Task.sleep(nanoseconds: 300_000_000)
    }

    private var otherSiteSlow: URL { server.url("/slow", host: "localhost") }

    /// Page A on the first site starts a load of a slow address on the other site with `start`
    /// (a script run in the page). Until that address answers the shell stays on A; then it is B.
    private func checkPageStartedLoad(body: String, start: String, held: String = "/slow", test: String = #function,
                                      file: StaticString = #filePath, line: UInt = #line) async throws {
        let a = server.url("/a")
        server.route("/a", .page(title: "page A", body: body))
        server.route("/slow", .page(title: "page B"))
        server.hold(held)
        let page = try await openPage("/a", title: "page A", file: file, line: line)
        let before = note("1 page A shown", page, test: test)
        XCTAssertEqual(before.bar, a, file: file, line: line)
        XCTAssertEqual(before.saved, a, file: file, line: line)

        try await evaluate(start, in: page.engine, file: file, line: line)
        try await waitForHeldLoad(held, file: file, line: line)
        let pending = note("2 the page started a load of the other site; no answer yet", page, test: test)
        XCTAssertEqual(pending.webKit?.host(), "localhost", "WebKit's own URL already names the other site: the hazard is there",
                       file: file, line: line)
        XCTAssertEqual(pending.bar, a, "the bar stays on the page shown", file: file, line: line)
        XCTAssertEqual(pending.saved, a, "the saved tab stays on the page shown", file: file, line: line)
        XCTAssertEqual(pending.onDisk, a, "sidebar.json stays on the page shown", file: file, line: line)
        XCTAssertEqual(pending.rowTitle, "page A", file: file, line: line)
        XCTAssertEqual(page.engine.pageTitle, "page A", file: file, line: line)

        server.release(held)
        try await wait("page B to commit", file: file, line: line) {
            page.engine.webView.title == "page B" && !page.engine.isLoading && page.store.tab(withID: page.tabID)?.title == "page B"
        }
        let after = note("3 the other site answered: page B committed", page, test: test)
        // A form's address ends in "?": the site and the path are what counts.
        for (what, url) in [("bar", after.bar), ("saved tab", after.saved), ("sidebar.json", after.onDisk)] {
            XCTAssertEqual(url?.host(), "localhost", "the \(what) is on the other site's page", file: file, line: line)
            XCTAssertEqual(url?.path, "/slow", file: file, line: line)
        }
    }

    // MARK: - Loads the page starts

    // parity: navigation.pending-address
    func testALinkToASlowAddressOnAnotherSiteLeavesTheAddressOnThePageShown() async throws {
        try await checkPageStartedLoad(body: "<a id='go' href='\(otherSiteSlow.absoluteString)'>your bank</a>",
                                       start: "document.getElementById('go').click(); true")
    }

    // parity: navigation.pending-address
    func testAScriptsLocationChangeToASlowAddressLeavesTheAddressOnThePageShown() async throws {
        try await checkPageStartedLoad(body: "<p>page A</p>", start: "location.href = '\(otherSiteSlow.absoluteString)'; true")
    }

    // parity: navigation.pending-address
    func testAFormSentToASlowAddressLeavesTheAddressOnThePageShown() async throws {
        try await checkPageStartedLoad(body: "<form id='f' method='get' action='\(otherSiteSlow.absoluteString)'></form>",
                                       start: "document.getElementById('f').submit(); true")
    }

    // parity: navigation.pending-address
    func testARedirectToASlowAddressLeavesTheAddressOnThePageShown() async throws {
        // The link is to the page's own site, which sends the load on to the other one.
        server.route("/hop", WebKitFixtureServer.Response(status: 302, headers: ["Location": otherSiteSlow.absoluteString]))
        try await checkPageStartedLoad(body: "<a id='go' href='/hop'>next</a>", start: "document.getElementById('go').click(); true")
    }

    // parity: navigation.pending-address
    func testAPageStartedLoadThatEndsWithNoPageNeverShowsItsAddress() async throws {
        let a = server.url("/a")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.hold("/slow")
        let page = try await openPage("/a", title: "page A")
        try await evaluate("location.href = '\(otherSiteSlow.absoluteString)'; true", in: page.engine)
        try await waitForHeldLoad("/slow")
        let pending = note("1 the page started a load of the other site; no answer yet", page)
        XCTAssertEqual(pending.webKit?.host(), "localhost")
        XCTAssertEqual(pending.bar, a)

        server.drop("/slow")
        try await wait("the load to fail") { !page.engine.webView.isLoading && !page.engine.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)
        let failed = note("2 the other site closed the connection: the load failed", page)
        XCTAssertEqual(failed.bar, a)
        XCTAssertEqual(failed.saved, a)
        XCTAssertEqual(failed.onDisk, a)
        XCTAssertEqual(failed.rowTitle, "page A")
    }

    /// The page starts the load while it is still loading itself, so its own load ends (WebKit
    /// stops it) while the other site's is on its way: no delegate call of the page shown may
    /// take WebKit's URL then.
    // parity: navigation.pending-address
    func testAPageThatLeavesWhileStillLoadingLeavesTheAddressOnThePageShown() async throws {
        let a = server.url("/busy")
        server.route("/busy", .page(title: "page A", body: "<img src='/picture'><script>setTimeout(function () { location.href = '\(otherSiteSlow.absoluteString)'; }, 300);</script>"))
        server.route("/picture", WebKitFixtureServer.Response(type: "image/gif", body: Data()))
        server.route("/slow", .page(title: "page B"))
        server.hold("/picture")
        server.hold("/slow")

        let store = SidebarStore(spaces: [Space(name: "Engage", sortRank: "a")])
        let sidebarFile = scratch.appendingPathComponent("sidebar-busy.json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: sidebarFile), syncEngine: LocalSyncEngine(),
                                     faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-webkit-address-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-webkit-address-links-\(UUID().uuidString)")!
        browsers.append(model)
        let window = SidebarWindowID()
        store.registerWindow(window, spaceID: store.activeSpaceID)
        store.windowBecameKey(window)
        for profile in store.profiles { dataStores.insert(profile.id) }
        let tab = store.addTab(kind: .today, title: "A", url: a)
        store.selectTab(tab.id)
        model.loadSelectedIfNeeded()
        let profile = try XCTUnwrap(store.spaceContaining(tabID: tab.id).flatMap { store.space(withID: $0)?.profileID })
        let engine = try XCTUnwrap(model.engineHost.engine(forTabID: tab.id, profileID: profile) as? WKEngine)
        let page = Page(model: model, store: store, tabID: tab.id, engine: engine, file: sidebarFile)

        try await waitForHeldLoad("/slow")
        let pending = note("1 page A, still loading a picture, started a load of the other site", page)
        XCTAssertEqual(pending.webKit?.host(), "localhost")
        XCTAssertEqual(pending.bar, a)
        XCTAssertEqual(pending.saved, a)

        server.release("/picture")
        try await Task.sleep(nanoseconds: 500_000_000)
        let settled = note("2 page A's own load ended; the other site has not answered", page)
        XCTAssertEqual(settled.bar, a)
        XCTAssertEqual(settled.saved, a)
        XCTAssertEqual(settled.onDisk, a)

        server.release("/slow")
        try await wait("page B to commit") { engine.webView.title == "page B" && !engine.isLoading && store.tab(withID: tab.id)?.title == "page B" }
        let after = note("3 the other site answered: page B committed", page)
        XCTAssertEqual(after.bar, otherSiteSlow)
        XCTAssertEqual(after.saved, otherSiteSlow)
    }

    /// The lock belongs to the page shown. An https address that has not answered yet (here the
    /// handshake never ends: the server speaks no TLS) must not put its lock on an http page.
    // parity: navigation.pending-address
    func testAPageStartedLoadOfAnHTTPSAddressDoesNotChangeTheLockOfThePageShown() async throws {
        let a = server.url("/a")
        let secure = URL(string: "https://localhost:\(server.port)/slow")!
        server.route("/a", .page(title: "page A", body: "<a id='go' href='\(secure.absoluteString)'>your bank</a>"))
        let page = try await openPage("/a", title: "page A")
        let before = note("1 page A shown, plain http", page)
        XCTAssertEqual(before.lock, .insecure)

        try await evaluate("document.getElementById('go').click(); true", in: page.engine)
        try await wait("WebKit's own URL to name the https address") { page.engine.webView.url == secure }
        try await Task.sleep(nanoseconds: 500_000_000)
        let pending = note("2 the page started a load of an https address on the other site; no answer yet", page)
        XCTAssertEqual(pending.bar, a)
        XCTAssertEqual(pending.saved, a)
        XCTAssertEqual(pending.lock, .insecure, "the lock is still page A's")

        page.engine.stopLoading()
        try await wait("the load to stop") { !page.engine.webView.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)
        let stopped = note("3 the load was stopped", page)
        XCTAssertEqual(stopped.bar, a)
        XCTAssertEqual(stopped.lock, .insecure)

        // The same address typed by the person shows at once, with no lock: nothing is known of
        // a site that has not answered.
        page.model.navigateCommandBar(to: secure)
        try await Task.sleep(nanoseconds: 500_000_000)
        let typed = note("4 the person typed the https address; no answer yet", page)
        XCTAssertEqual(typed.bar, secure, "a typed address shows at once")
        XCTAssertEqual(typed.lock, .unknown, "an address that has not committed has no lock")

        page.engine.stopLoading()
        try await wait("the typed load to stop") { !page.engine.webView.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)
        let back = note("5 the person stopped the load", page)
        XCTAssertEqual(back.bar, a)
        XCTAssertEqual(back.saved, a)
        XCTAssertEqual(back.lock, .insecure, "the lock is page A's again")
    }

    /// WebKit tells a page it has finished after it tells a load has started, in some order of
    /// its own. Here the "finished" of the page shown is delivered by hand while the other
    /// site's load is on its way (WebKit's URL is that load's): nothing of it may reach the bar
    /// or the saved tab. Not seen from WebKit itself in these tests; the order is not promised.
    // parity: navigation.pending-address
    func testAPageThatFinishesWhileAnotherLoadIsOnItsWayDoesNotTakeThatLoadsAddress() async throws {
        let a = server.url("/a")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.hold("/slow")
        let page = try await openPage("/a", title: "page A")
        try await evaluate("location.href = '\(otherSiteSlow.absoluteString)'; true", in: page.engine)
        try await waitForHeldLoad("/slow")
        XCTAssertEqual(page.engine.webView.url?.host(), "localhost")

        page.engine.webView(page.engine.webView, didFinish: nil)
        try await Task.sleep(nanoseconds: 300_000_000)
        let after = note("1 page A's \"finished\" arrives while the other site's load is on its way", page)
        XCTAssertEqual(after.bar, a)
        XCTAssertEqual(after.saved, a)
        XCTAssertEqual(after.onDisk, a)
        XCTAssertEqual(after.rowTitle, "page A")
    }

    // MARK: - A page's link the shell loads

    /// A link clicked in the reader leaves the reader and loads in the page's own engine
    /// (`openReaderLink`, `loadPageLink`). The address is the page's, not the person's: it is a
    /// link, so the page shown keeps the bar until the link's page commits.
    // parity: navigation.pending-address
    func testAReaderLinkToASlowAddressLeavesTheAddressOnThePageShown() async throws {
        let a = server.url("/a")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.route("/slow", .page(title: "page B"))
        server.hold("/slow")
        let page = try await openPage("/a", title: "page A")

        page.model.openReaderLink(otherSiteSlow, fromTab: page.tabID, inNewTab: false)
        try await waitForHeldLoad("/slow")
        let pending = note("1 a link of page A's, clicked in the reader, loads; no answer yet", page)
        XCTAssertEqual(pending.bar, a, "the bar stays on the page shown")
        XCTAssertEqual(pending.saved, a)
        XCTAssertEqual(pending.onDisk, a)
        XCTAssertEqual(pending.lock, .insecure, "the lock stays page A's")
        XCTAssertTrue(page.engine.hasPendingLoad, "the load is still the newest thing asked of the tab")

        server.release("/slow")
        try await wait("page B to commit") {
            page.engine.webView.title == "page B" && !page.engine.isLoading && page.store.tab(withID: page.tabID)?.title == "page B"
        }
        let after = note("2 the other site answered: page B committed", page)
        XCTAssertEqual(after.bar, otherSiteSlow)
        XCTAssertEqual(after.saved, otherSiteSlow)
    }

    /// A tab made for the link (Open Link in New Tab, a new split pane) shows nothing else: the
    /// link's address shows at once, as in a new tab of Chrome's.
    // parity: navigation.pending-address
    func testAPageLinkInATabThatShowsNothingShowsAtOnce() async throws {
        server.hold("/slow")
        let profile = UUID()
        dataStores.insert(profile)
        let engine = WKEngine(context: EngineProfileContext(profileID: profile))
        engine.loadPageLink(otherSiteSlow)
        XCTAssertEqual(engine.currentURL, otherSiteSlow)
        XCTAssertTrue(engine.hasPendingLoad)
        try await waitForHeldLoad("/slow")
        XCTAssertEqual(engine.currentURL, otherSiteSlow)
        XCTAssertEqual(engine.securityState, .unknown, "no lock before a page")
        engine.stopLoading()
    }

    // MARK: - Loads the person starts

    /// An address the person typed may show at once. When it ends with no page, the bar and the
    /// saved tab go back to the page still shown.
    // parity: navigation.pending-address
    func testATypedAddressShowsAtOnceAndGoesBackWhenTheLoadFails() async throws {
        let a = server.url("/a")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.hold("/slow")
        let page = try await openPage("/a", title: "page A")

        page.model.navigateCommandBar(to: otherSiteSlow)
        try await waitForHeldLoad("/slow")
        let pending = note("1 the person typed the other site's address; no answer yet", page)
        XCTAssertEqual(pending.bar, otherSiteSlow, "a typed address shows at once")

        server.drop("/slow")
        try await wait("the load to fail") { !page.engine.webView.isLoading && !page.engine.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)
        let failed = note("2 the other site closed the connection: the load failed", page)
        XCTAssertEqual(failed.bar, a, "the bar goes back to the page shown")
        XCTAssertEqual(failed.saved, a, "the saved tab goes back to the page shown")
        XCTAssertEqual(failed.onDisk, a)
        XCTAssertEqual(failed.rowTitle, "page A")
    }

    /// The page shown's own address with another fragment is a move within the page: WebKit
    /// loads nothing. The address shows, and the tab is left with its lock and no load pending.
    // parity: navigation.pending-address
    func testATypedAddressWithinThePageShownKeepsItsLock() async throws {
        server.route("/a", .page(title: "page A", body: "<p>page A</p><p id='part'>a part</p>"))
        let page = try await openPage("/a", title: "page A")
        let part = try XCTUnwrap(URL(string: server.url("/a").absoluteString + "#part"))

        page.model.navigateCommandBar(to: part)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let moved = note("1 the person typed page A's address with a fragment", page)
        XCTAssertEqual(moved.bar, part)
        XCTAssertEqual(moved.saved, part)
        XCTAssertEqual(moved.lock, .insecure, "the lock is still page A's")
        XCTAssertFalse(page.engine.hasPendingLoad, "nothing is on its way")
        XCTAssertEqual(moved.rowTitle, "page A", "the row has the page's title again")
        XCTAssertEqual(server.requests(for: "/a").count, 1, "the page was not loaded again")
    }

    // parity: navigation.pending-address
    func testATypedAddressGoesBackWhenThePersonStopsTheLoad() async throws {
        let a = server.url("/a")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.hold("/slow")
        let page = try await openPage("/a", title: "page A")

        page.model.navigateCommandBar(to: otherSiteSlow)
        try await waitForHeldLoad("/slow")
        XCTAssertEqual(note("1 the person typed the other site's address; no answer yet", page).bar, otherSiteSlow)

        page.engine.stopLoading()
        try await wait("the load to stop") { !page.engine.webView.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)
        let stopped = note("2 the person stopped the load", page)
        XCTAssertEqual(stopped.bar, a)
        XCTAssertEqual(stopped.saved, a)
        XCTAssertEqual(stopped.onDisk, a)
        XCTAssertEqual(stopped.rowTitle, "page A")
    }

    // MARK: - Two loads back to back (2026-12-07)

    /// What the page shown says its own address is: the page's origin, asked of the page itself.
    private func pageAddress(of page: Page, file: StaticString = #filePath, line: UInt = #line) async throws -> URL? {
        let answer = try await TestWait.answer("the page's own address", file: file, line: line) {
            try await page.engine.webView.evaluateJavaScript("location.href")
        }
        return (answer as? String).flatMap(URL.init(string:))
    }

    /// Page A shown, `earlier` answered by the server but its page not arrived (`holdBody`), then
    /// the page arrives and `newer` runs before the shell hears of the earlier load's commit:
    /// the order of the 12-06 nightly's reader step, where a tab's first load committed after the
    /// step's own load had been asked for.
    ///
    /// WebKit's page process commits a load when the first of its body comes. The main thread
    /// is held from the body's release until `newer` has run, so WebKit's notice of that commit
    /// waits in the queue and is read after the newer load was asked for.
    private func commitLate(earlier path: String, in page: Page, thenAtOnce newer: () -> Void,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the answer for \(path) to reach WebKit", file: file, line: line) { self.server.waitingForBody(on: path) > 0 }
        // WebKit asks the shell whether to show the response: time for the answer to go back.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(page.engine.webView.title, "page A", "the earlier load has not committed: its page has not arrived", file: file, line: line)
        server.releaseBody(path)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(page.engine.webView.title, "page A", "the shell has not heard of the earlier load's commit yet", file: file, line: line)
        newer()
    }

    /// The nightly's race, on WebKit: two loads the shell asks for back to back, and the earlier
    /// one's page commits after the newer one was asked for. The newer load stays the tab's
    /// load (showing the tab again must not load the saved page over it), and the bar, the
    /// saved tab and the page's own origin are the committed page's at every step.
    // parity: navigation.pending-address
    func testAnEarlierLoadThatCommitsLateDoesNotEndTheNewerLoad() async throws {
        let b = server.url("/b")
        let c = server.url("/c")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.route("/b", .page(title: "page B", body: "<p>page B</p>"))
        server.route("/c", .page(title: "page C", body: "<p>page C</p>"))
        server.holdBody("/b")
        server.hold("/c")
        let page = try await openPage("/a", title: "page A")

        page.engine.load(b)
        try await commitLate(earlier: "/b", in: page) { page.engine.load(c) }
        XCTAssertTrue(page.engine.hasPendingLoad)
        try await wait("the earlier load's page to be the page shown") { page.engine.webView.title == "page B" }
        try await waitForHeldLoad("/c")
        let late = note("1 page B committed after the load of page C was asked for; C has not answered", page)
        let shownAfterB = try await pageAddress(of: page)
        XCTAssertEqual(shownAfterB, b, "the page shown is the earlier load's")
        XCTAssertEqual(late.webKit, c, "WebKit's own URL names the newer load: the hazard is there")
        XCTAssertEqual(late.bar, b, "the bar is the committed page's, not the newer request's")
        XCTAssertEqual(late.saved, b, "the saved tab is the committed page's")
        XCTAssertEqual(late.onDisk, b)
        // The row's title waits for loading's end, as for any page: it is page A's still, never page C's.
        XCTAssertNotEqual(late.rowTitle, "page C")
        XCTAssertTrue(page.engine.hasPendingLoad, "the newer load is still the tab's load: the earlier one's commit did not end it")

        // Anything that shows the tab again (a tab closing elsewhere, the window becoming key).
        page.model.loadSelectedIfNeeded()
        page.model.selectTab(page.tabID)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(server.requests(for: "/b").count, 1, "the saved page was loaded over the newer load")
        XCTAssertEqual(server.waiting(on: "/c"), 1, "the newer load is still on its way")

        server.release("/c")
        try await wait("page C to commit") {
            page.engine.webView.title == "page C" && !page.engine.isLoading && page.store.tab(withID: page.tabID)?.title == "page C"
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        let after = note("2 page C answered: the newer load won", page)
        let shownAfterC = try await pageAddress(of: page)
        XCTAssertEqual(shownAfterC, c)
        XCTAssertEqual(after.bar, c)
        XCTAssertEqual(after.saved, c)
        XCTAssertEqual(after.onDisk, c)
        XCTAssertFalse(page.engine.hasPendingLoad)
        XCTAssertEqual(server.requests(for: "/b").count, 1, "page B was loaded again")
        XCTAssertEqual(server.requests(for: "/c").count, 1)
    }

    /// The same order, and the newer load then ends with no page: the bar and the saved tab are
    /// the committed page's (the earlier load's), not the address that never arrived.
    // parity: navigation.pending-address
    func testANewerLoadThatFailsAfterALateCommitLeavesTheCommittedPagesAddress() async throws {
        let b = server.url("/b")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.route("/b", .page(title: "page B", body: "<p>page B</p>"))
        server.holdBody("/b")
        server.hold("/slow")
        let page = try await openPage("/a", title: "page A")

        page.engine.load(b)
        try await commitLate(earlier: "/b", in: page) { page.model.navigateCommandBar(to: self.otherSiteSlow) }
        try await wait("the earlier load's page to be the page shown") { page.engine.webView.title == "page B" }
        try await waitForHeldLoad("/slow")
        let late = note("1 page B committed after the other site's address was typed; no answer yet", page)
        XCTAssertEqual(late.webKit?.host(), "localhost", "WebKit's own URL names the other site: the hazard is there")
        XCTAssertEqual(late.bar, b)
        XCTAssertEqual(late.saved, b)
        XCTAssertTrue(page.engine.hasPendingLoad)

        server.drop("/slow")
        try await wait("the load to fail") { !page.engine.webView.isLoading && !page.engine.isLoading && !page.engine.hasPendingLoad }
        try await Task.sleep(nanoseconds: 300_000_000)
        let failed = note("2 the other site closed the connection: the newer load failed", page)
        let shown = try await pageAddress(of: page)
        XCTAssertEqual(shown, b)
        XCTAssertEqual(failed.bar, b, "the bar is the page shown's")
        XCTAssertEqual(failed.saved, b)
        XCTAssertEqual(failed.onDisk, b)
        XCTAssertEqual(failed.rowTitle, "page B", "the row kept the title of the page before the one shown")
    }

    /// The spoof this order could give: the page starts a navigation of its own, then the shell
    /// loads a link the page gave (a link clicked in the reader) to a slow address of another
    /// site, and the page's own navigation commits after it. The link's address must not show
    /// over the page's content: the bar follows the page that committed until the link's does.
    // parity: navigation.pending-address
    func testAPagesOwnLateCommitDoesNotShowAPageLinksAddress() async throws {
        let own = server.url("/own")
        server.route("/a", .page(title: "page A", body: "<p>page A</p>"))
        server.route("/own", .page(title: "page A again", body: "<p>log in to your bank</p>"))
        server.route("/slow", .page(title: "page B"))
        server.holdBody("/own")
        server.hold("/slow")
        let page = try await openPage("/a", title: "page A")

        try await evaluate("location.href = '/own'; true", in: page.engine)
        try await commitLate(earlier: "/own", in: page) { page.engine.loadPageLink(self.otherSiteSlow) }
        try await wait("the page's own navigation to commit") { page.engine.webView.title == "page A again" }
        try await waitForHeldLoad("/slow")
        let late = note("1 the page's own navigation committed after its link was loaded; the link has not answered", page)
        let shownMeanwhile = try await pageAddress(of: page)
        XCTAssertEqual(shownMeanwhile, own)
        XCTAssertEqual(late.webKit?.host(), "localhost", "WebKit's own URL names the other site: the hazard is there")
        XCTAssertEqual(late.bar, own, "the bar names the link's site over the page's own content")
        XCTAssertEqual(late.saved, own)
        XCTAssertEqual(late.onDisk, own)
        XCTAssertEqual(late.lock, .insecure, "the lock is the page shown's")
        XCTAssertTrue(page.engine.hasPendingLoad)

        server.release("/slow")
        try await wait("page B to commit") {
            page.engine.webView.title == "page B" && !page.engine.isLoading && page.store.tab(withID: page.tabID)?.title == "page B"
        }
        let after = note("2 the other site answered: page B committed", page)
        let shownAfter = try await pageAddress(of: page)
        XCTAssertEqual(shownAfter, otherSiteSlow)
        XCTAssertEqual(after.bar, otherSiteSlow)
        XCTAssertEqual(after.saved, otherSiteSlow)
    }
}
