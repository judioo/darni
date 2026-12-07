import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The site controls' Clear Cache and Clear Cookies on the WebKit engine,
/// with no window: a real `WKEngine` loads pages from a loopback server, and
/// each clear takes its own thing for the page's site and leaves the rest.
@MainActor
final class WebKitSiteDataTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private var profiles: [UUID] = []

    override func setUp() async throws {
        WebKitProfileStores.keepsProfilesOnDisk = true
        server = try WebKitFixtureServer()
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
        await WebKitTestStores.remove(profiles)
        profiles = []
        WebKitProfileStores.keepsProfilesOnDisk = false
    }

    private func engine() -> WKEngine {
        let id = UUID()
        profiles.append(id)
        return WKEngine(context: EngineProfileContext(profileID: id))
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

    private func load(_ engine: WKEngine, _ path: String, title: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        engine.load(server.url(path))
        try await wait("\(path) to load with the title \(title)", file: file, line: line) {
            engine.webView.title == title && !engine.isLoading && !engine.webView.isLoading
        }
    }

    private var origin: String { "http://127.0.0.1:\(server.port)" }

    private func cookies(_ engine: WKEngine) async -> [String] {
        await engine.webView.configuration.websiteDataStore.httpCookieStore.allCookies().map { "\($0.domain) \($0.name)" }.sorted()
    }

    /// Clear Cache takes WebKit's HTTP caches only: never the site's own Cache Storage
    /// (`WKWebsiteDataTypeFetchCache`), cookies or other storage, as the Chromium engine.
    func testClearCacheTakesTheHTTPCachesAndNothingTheSiteStoredItself() {
        XCTAssertEqual(WKEngine.cacheDataTypes, [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache])
        for kept in [WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage,
                     WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeServiceWorkerRegistrations,
                     WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeWebSQLDatabases] {
            XCTAssertFalse(WKEngine.cacheDataTypes.contains(kept), kept)
        }
    }

    // parity: site.controls
    func testClearCookiesRemovesThePagesSitesCookiesAndNoOtherSites() async throws {
        server.route("/a", .page(title: "page A", headers: ["Set-Cookie": "session=abc; Path=/"]))
        let engine = engine()
        try await load(engine, "/a", title: "page A")
        // Another site's cookie in the same store.
        let other = try XCTUnwrap(HTTPCookie(properties: [.domain: "other.example", .path: "/", .name: "kept", .value: "1"]))
        await engine.webView.configuration.websiteDataStore.httpCookieStore.setCookie(other)
        let before = await cookies(engine)
        XCTAssertEqual(before, ["127.0.0.1 session", "other.example kept"])

        // Asked for an origin the page is not on: nothing goes.
        let refused = await engine.clearSiteData(.cookies, origin: "https://other.example")
        XCTAssertEqual(refused, .pageChanged)
        let afterRefusal = await cookies(engine)
        XCTAssertEqual(afterRefusal, before)

        // Clear Cache leaves cookies alone.
        let cache = await engine.clearSiteData(.cache, origin: origin)
        XCTAssertEqual(cache, .cleared(site: "127.0.0.1", removed: nil))
        let afterCache = await cookies(engine)
        XCTAssertEqual(afterCache, before, "Clear Cache is not Clear Cookies")

        let cleared = await engine.clearSiteData(.cookies, origin: origin)
        XCTAssertEqual(cleared, .cleared(site: "127.0.0.1", removed: 1))
        let after = await cookies(engine)
        XCTAssertEqual(after, ["other.example kept"], "the other site's cookie is not this site's to clear")

        // The site no longer gets the cookie, and a second clear finds none.
        server.route("/b", .page(title: "page B"))
        try await load(engine, "/b", title: "page B")
        XCTAssertNil(server.requests(for: "/b").last?.cookies["session"])
        let again = await engine.clearSiteData(.cookies, origin: origin)
        XCTAssertEqual(again, .cleared(site: "127.0.0.1", removed: 0))
    }

    /// WebKit keeps the site's files as a memory-cache record (and a disk one once written).
    /// Clear Cache removes the site's records; WebKit's web process can still hold a copy in
    /// memory (a per-site removal does not empty it, only an every-site one does, which would
    /// clear other sites), so the shell reloads the page past the cache: the page's files are
    /// fetched again. Clear Cookies removes no cache record.
    // parity: site.controls
    func testClearCacheRemovesTheSitesRecordsAndTheReloadFetchesItsFilesAgain() async throws {
        let script = WebKitFixtureServer.Response(type: "text/javascript", headers: ["Cache-Control": "public, max-age=3600"],
                                                  body: Data("window.cached = true;".utf8))
        server.route("/cached.js", script)
        for name in ["a", "b", "c"] {
            server.route("/\(name)", .page(title: "page \(name)", head: "<script src=\"/cached.js\"></script>"))
        }
        let engine = engine()
        let store = engine.webView.configuration.websiteDataStore
        func cacheRecords() async -> [String] {
            await store.dataRecords(ofTypes: WKEngine.cacheDataTypes).map(\.displayName)
                .filter { SiteControlCenter.siteDataRecord($0, belongsTo: "127.0.0.1") }
        }
        try await load(engine, "/a", title: "page a")
        try await load(engine, "/b", title: "page b")
        XCTAssertEqual(server.requests(for: "/cached.js").count, 1, "the file is not cached: the next checks would prove nothing")
        let held = await cacheRecords()
        XCTAssertFalse(held.isEmpty, "WebKit lists no cache record for the site")

        // Clear Cookies takes no cache record.
        _ = await engine.clearSiteData(.cookies, origin: origin)
        let afterCookies = await cacheRecords()
        XCTAssertEqual(afterCookies, held, "Clear Cookies is not Clear Cache")

        let outcome = await engine.clearSiteData(.cache, origin: origin)
        XCTAssertEqual(outcome, .cleared(site: "127.0.0.1", removed: nil))
        let afterCache = await cacheRecords()
        XCTAssertEqual(afterCache, [], "the site's cache records are gone")
        // What the shell does next (BrowserViewModel.clearSiteData): a reload past the cache.
        engine.reload(ignoringCache: true)
        try await wait("the reload past the cache") {
            self.server.requests(for: "/cached.js").count == 2 && !engine.isLoading && !engine.webView.isLoading
        }
        XCTAssertEqual(engine.webView.title, "page b")
    }

    // parity: site.controls
    func testThePagesConnectionIsThePagesOwnAndHasNoCertificateOverHTTP() async throws {
        server.route("/a", .page(title: "page A"))
        let engine = engine()
        XCTAssertNil(engine.connectionDetails(), "no page yet")
        try await load(engine, "/a", title: "page A")
        let details = try XCTUnwrap(engine.connectionDetails())
        XCTAssertEqual(details.origin, origin)
        XCTAssertEqual(details.certificates, [])
        XCTAssertNil(details.protocolName)
    }
}
