import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

extension WebKitFixtureServer {
    /// Every request but the page engine's own late `/favicon.ico` (it follows
    /// the page's load by itself and is not the reader's): path and query.
    var contentRequests: [String] {
        requests.filter { $0.path != "/favicon.ico" }.map { $0.query.isEmpty ? $0.path : $0.path + "?" + $0.query }
    }
}

/// The reader end to end with no window: real pages from a loopback server,
/// the real extraction scripts, the real reader page. "Nothing ran" is the
/// server's word: a beacon request that must never arrive
/// (docs/FEATURE-SPECS/READER-VIEW.md §10).
@MainActor
final class ReaderWebKitTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private var defaults: UserDefaults!
    private var defaultsName = ""
    private let tabID = UUID()

    override func setUp() async throws {
        server = try WebKitFixtureServer()
        routeFixture(on: server)
        defaultsName = "darni-reader-webkit-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
        ScratchDefaults.remove(named: defaultsName, from: defaults)
        defaults = nil
    }

    // MARK: Helpers

    private func routeFixture(on server: WebKitFixtureServer) {
        for path in [SelfTestReaderFixture.articlePath, SelfTestReaderFixture.plainPath, SelfTestReaderFixture.hostilePath,
                     SelfTestReaderFixture.picturePath, SelfTestReaderFixture.beaconPath, SelfTestReaderFixture.pictureArticlePath,
                     SelfTestReaderFixture.pictureShownPath, SelfTestReaderFixture.pictureUnusedSourcePath,
                     SelfTestReaderFixture.pictureFallbackPath] {
            server.route(path) { request in
                let full = request.query.isEmpty ? request.path : request.path + "?" + request.query
                guard let found = SelfTestReaderFixture.response(forPathAndQuery: full) else { return .init(status: 404) }
                return .init(type: found.type, body: found.body)
            }
        }
    }

    private func wait(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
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

    private func settle(_ seconds: Double = 1.2) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// An engine in its own non-persistent store, showing `path` of the server.
    private func engine(showing path: String) async throws -> WKEngine {
        let engine = WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true))
        engine.load(server.url(path))
        try await wait("\(path) to load") { !engine.isLoading && !engine.webView.isLoading && engine.webView.url == self.server.url(path) }
        return engine
    }

    private func beacons(on server: WebKitFixtureServer? = nil) -> [String] {
        (server ?? self.server).requests(for: SelfTestReaderFixture.beaconPath)
            .compactMap { SelfTestReaderFixture.beaconID($0.path + "?" + $0.query) }
    }

    /// Waits for the reader's document, then gives what its DOM holds: every
    /// element's name and attributes, and the page's text.
    private func contents(of page: ReaderPage) async throws -> (elements: [(name: String, attributes: [String: String])], text: String) {
        var loaded = false
        page.onLoad = { loaded = true }
        try await wait("the reader's page") { loaded || !page.webView.isLoading }
        try await wait("the reader's body") { !page.webView.isLoading }
        let script = """
        JSON.stringify({text: document.body ? document.body.innerText : "", elements: Array.prototype.map.call(document.querySelectorAll("*"), function (e) {
          var a = {}; e.getAttributeNames().forEach(function (n) { a[n] = e.getAttribute(n); });
          return {name: e.namespaceURI === "http://www.w3.org/1999/xhtml" ? e.localName : e.namespaceURI + " " + e.localName, attributes: a};
        })})
        """
        let json: String
        do {
            json = try await ReaderWebKitEvaluation.evaluate(script, in: page.webView)
        } catch {
            XCTFail("reading the reader's page failed: \(type(of: error)) \(error) \((error as NSError).userInfo)")
            throw error
        }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let elements = (object["elements"] as? [[String: Any]] ?? []).map {
            (name: $0["name"] as? String ?? "?", attributes: $0["attributes"] as? [String: String] ?? [:])
        }
        return (elements, object["text"] as? String ?? "")
    }

    /// What Darni itself writes around the article, and the attributes each allowed element may have.
    private static let frame: [String: Set<String>] = [
        "html": ["lang", "dir", "data-font", "data-size", "data-width", "data-theme"], "head": [], "meta": ["charset", "http-equiv", "content", "name"],
        "title": [], "style": [], "body": [], "main": [], "header": [], "article": [],
    ]
    private static let allowedAttributes: [String: Set<String>] = [
        "a": ["href", "rel"], "img": ["src", "alt", "width", "height", "referrerpolicy", "decoding"],
        "td": ["colspan", "rowspan"], "th": ["colspan", "rowspan"], "ol": ["start"], "p": ["class"],
    ]

    private func assertOnlyAllowedContent(_ elements: [(name: String, attributes: [String: String])], file: StaticString = #filePath, line: UInt = #line) {
        var inArticle = false
        for element in elements {
            if element.name == "article" { inArticle = true }
            if let frameAttributes = Self.frame[element.name], !inArticle || element.name == "article" {
                XCTAssertTrue(Set(element.attributes.keys).isSubset(of: frameAttributes), "\(element)", file: file, line: line)
                continue
            }
            XCTAssertNotNil(ReaderTag(rawValue: element.name), "an element outside the allowlist: \(element)", file: file, line: line)
            let allowed = Self.allowedAttributes[element.name] ?? []
            XCTAssertTrue(Set(element.attributes.keys).isSubset(of: allowed), "an attribute outside the allowlist: \(element)", file: file, line: line)
            if inArticle { XCTAssertNil(element.attributes["class"], "\(element)", file: file, line: line) }
            for name in ["href", "src"] {
                guard let value = element.attributes[name] else { continue }
                XCTAssertTrue(value.hasPrefix("http://") || value.hasPrefix("https://"), "\(name) is not a web address: \(element)", file: file, line: line)
            }
        }
    }

    // MARK: Detection and extraction, on the fixture

    func testAnArticleIsDetectedAndAPageThatIsNotOneIsNot() async throws {
        let center = ReaderCenter(defaults: defaults)
        let article = try await engine(showing: SelfTestReaderFixture.articlePath)
        XCTAssertEqual(center.availability(for: tabID, url: article.currentURL), .unknown)
        await center.detect(tabID: tabID, url: server.url(SelfTestReaderFixture.articlePath), engine: article, retryAfter: .zero)
        XCTAssertEqual(center.availability(for: tabID, url: article.currentURL), .article)

        let other = UUID()
        let plain = try await engine(showing: SelfTestReaderFixture.plainPath)
        await center.detect(tabID: other, url: server.url(SelfTestReaderFixture.plainPath), engine: plain, retryAfter: .zero)
        XCTAssertEqual(center.availability(for: other, url: plain.currentURL), .notArticle)
        // An answer is for one address: another address in the same tab is not known yet.
        XCTAssertEqual(center.availability(for: other, url: server.url(SelfTestReaderFixture.articlePath)), .unknown)
        XCTAssertEqual(center.availability(for: other, url: URL(string: "file:///a.html")), .notArticle)
        XCTAssertEqual(center.availability(for: other, url: nil), .notArticle)
    }

    func testTheReaderShowsTheArticlesTitleBylineSiteTimeTextAndPicture() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: SelfTestReaderFixture.articlePath)
        try await wait("the page's picture") { self.server.requests(for: SelfTestReaderFixture.picturePath).count == 1 }
        let before = try await engine.webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
        let session = try await center.open(tabID: tabID, url: server.url(SelfTestReaderFixture.articlePath), engine: engine,
                                            images: .loadedByPage) { _, _ in }
        let article = session.article
        XCTAssertEqual(article.title, SelfTestReaderFixture.articleTitle)
        XCTAssertEqual(article.byline, SelfTestReaderFixture.articleByline)
        XCTAssertEqual(article.siteName, SelfTestReaderFixture.articleSite)
        XCTAssertEqual(article.language, "en")
        XCTAssertGreaterThan(article.wordCount, 250)
        XCTAssertEqual(article.readingMinutes, 2)
        XCTAssertEqual(article.imagesShown, 1)
        XCTAssertEqual(article.imagesWithheld, 0)
        let body = ReaderHTML.fragment(for: article.body)
        let picture = server.url(SelfTestReaderFixture.picturePath).absoluteString
        for expected in ["<h2>The inspector</h2>", "<blockquote><p>A light that is noticed has usually failed.</p></blockquote>",
                         "<li>Wicks trimmed at dusk</li>", "<th>Nights of fog</th>", "<td>42</td>", "<code>wind: W light\nvisibility: good</code>",
                         "<img src=\"\(picture)\" alt=\"The lamp room\" width=\"16\" height=\"16\"", "The lamp room in winter.",
                         "<a href=\"\(server.url(SelfTestReaderFixture.plainPath).absoluteString)\" rel=\"noreferrer noopener\">the archive</a>"] {
            XCTAssertTrue(body.contains(expected), "missing \(expected) in \(body)")
        }
        XCTAssertFalse(body.contains("Copyright"), "the page's footer is not the article")
        XCTAssertFalse(body.contains("Search"), "nor its navigation")

        // The page underneath is as it was: extraction worked on a copy.
        let after = try await engine.webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
        XCTAssertEqual(before, after)

        let shown = try await contents(of: session.page)
        assertOnlyAllowedContent(shown.elements)
        XCTAssertTrue(shown.text.contains(SelfTestReaderFixture.articleTitle))
        XCTAssertTrue(shown.text.contains("\(SelfTestReaderFixture.articleByline) · 2 min read"))
        XCTAssertTrue(shown.text.uppercased().contains(SelfTestReaderFixture.articleSite.uppercased()))
        XCTAssertTrue(shown.text.contains("someone has added the single word"))
        // The reader's own web view loads the picture: no cookie, no referrer.
        try await wait("the reader's picture") { self.server.requests(for: SelfTestReaderFixture.picturePath).count == 2 }
        let request = try XCTUnwrap(server.requests(for: SelfTestReaderFixture.picturePath).last)
        XCTAssertNil(request.headers["cookie"])
        XCTAssertNil(request.headers["referer"])
    }

    /// NPR, the Guardian, Hakai: the photo is a <picture>, and the page shows
    /// a <source>'s URL, not the <img>'s own src. The reader shows the URL the
    /// page showed (its currentSrc), and nothing the page did not load.
    func testAPicturesSourceThePageShowedIsShownAndNoOtherSourceIsTaken() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: SelfTestReaderFixture.pictureArticlePath)
        try await wait("the page's picture (asked for: \(server.requests.map { $0.path + "?" + $0.query }))") {
            self.server.requests(for: SelfTestReaderFixture.pictureShownPath).count == 1
        }
        let shownText = try await engine.webView.evaluateJavaScript("document.querySelector('picture img').currentSrc") as? String
        let shown = try XCTUnwrap(shownText)
        XCTAssertTrue(shown.contains(SelfTestReaderFixture.pictureShownPath), shown)
        let session = try await center.open(tabID: tabID, url: server.url(SelfTestReaderFixture.pictureArticlePath), engine: engine,
                                            images: .loadedByPage) { _, _ in }
        XCTAssertEqual(session.article.imagesShown, 1)
        XCTAssertEqual(session.article.imagesWithheld, 0)
        let body = ReaderHTML.fragment(for: session.article.body)
        XCTAssertTrue(body.contains("<img src=\"\(shown)\" alt=\"The lamp room\""), body)
        for forbidden in ["srcset", "<source", "<picture", SelfTestReaderFixture.pictureUnusedSourcePath, SelfTestReaderFixture.pictureFallbackPath] {
            XCTAssertFalse(body.contains(forbidden), "\(forbidden) in \(body)")
        }
        // The reader asks for the one URL the page showed, and nothing else.
        try await wait("the reader's picture") { self.server.requests(for: SelfTestReaderFixture.pictureShownPath).count == 2 }
        try await settle()
        XCTAssertEqual(server.requests(for: SelfTestReaderFixture.pictureShownPath).count, 2)
        XCTAssertEqual(server.requests(for: SelfTestReaderFixture.pictureUnusedSourcePath).count, 0)
        XCTAssertEqual(server.requests(for: SelfTestReaderFixture.pictureFallbackPath).count, 0)
    }

    // MARK: Photos the page had loaded, however it loaded them

    private static let photoText = [
        "The mill at Carrow stands where the river meets the tide, and for two hundred years it ground corn twice a day, when the falling water turned the wheel. The miller kept no clock. He kept a tide table, pinned by the door, and he slept when the sea told him to.",
        "A tide mill is a patient machine. The pond fills on the flood through a gate that the water itself pushes open, and the same water holds the gate shut when the tide turns. Nothing is pumped and nothing is burned. The work is done by waiting for the right hour.",
        "The last miller left in the winter of 1934. His daughter remembered the sound more than the sight: the slow knock of the wheel, the stones running, and under it all the pond draining through the race like a long breath let out.",
        "The wheel was mended in the 1990s by people who had never seen it turn. They worked from a drawing, three photographs and the memory of one old man. On the first day it ran, he stood on the bank and said only that it was a little fast.",
    ]

    /// An article at `path` around `figure`, and the pictures it may ask for. `open` and
    /// `close` wrap the article; `script` runs once the page is parsed, as a site's lazy loader does.
    private func routePhotoArticle(_ path: String, open: String = "<article>", close: String = "</article>", pictures: [String],
                                   figure: String, script: String = "") {
        let text = Self.photoText
        server.route(path, .html("""
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>The Tide Mill</title></head>
        <body><nav><a href="/a">Home</a> <a href="/search">Search</a></nav>
        \(open)<h1>The Tide Mill</h1><p>\(text[0])</p>
        <figure>\(figure)<figcaption>The mill at low water.</figcaption></figure>
        <p>\(text[1])</p><p>\(text[2])</p><p>\(text[3])</p>\(close)
        <footer><p>Copyright The Coastal Review.</p></footer>\(script.isEmpty ? "" : "<script>\(script)</script>")</body></html>
        """))
        for picture in pictures { server.route(picture, .init(type: "image/png", body: SelfTestReaderFixture.picturePNG)) }
    }

    /// Opens the reader on `path` once the page shows its picture (`expectsPicture`), and gives the
    /// URL the page showed, the reader and the article's HTML.
    private func openPhotoReader(_ path: String, expectsPicture: Bool = true) async throws
        -> (shown: String, session: ReaderCenter.Session, body: String) {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: path)
        var shown = ""
        if expectsPicture {
            for _ in 0..<500 where shown.isEmpty {
                shown = try await engine.webView.evaluateJavaScript(
                    "(function () { var i = document.querySelector('figure img'); return i && i.complete && i.naturalWidth > 1 ? i.currentSrc : ''; })()") as? String ?? ""
                if shown.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
            }
            XCTAssertFalse(shown.isEmpty, "the page never showed its picture (asked for: \(server.contentRequests))")
        }
        let session = try await center.open(tabID: tabID, url: server.url(path), engine: engine, images: .loadedByPage) { _, _ in }
        return (shown, session, ReaderHTML.fragment(for: session.article.body))
    }

    /// A <picture> whose <img> has no src of its own: the photo is its <source>'s.
    func testAPictureWhoseImageHasNoSrcShowsTheSourceThePageShowed() async throws {
        routePhotoArticle("/photos/source-only", pictures: ["/photos/source-only.png"],
                          figure: "<picture><source srcset=\"/photos/source-only.png\"><img alt=\"The mill\"></picture>")
        let reader = try await openPhotoReader("/photos/source-only")
        XCTAssertEqual(reader.shown, server.url("/photos/source-only.png").absoluteString)
        XCTAssertEqual(reader.session.article.imagesShown, 1, reader.body)
        XCTAssertEqual(reader.session.article.imagesWithheld, 0)
        XCTAssertTrue(reader.body.contains("<img src=\"\(reader.shown)\" alt=\"The mill\""), reader.body)
        XCTAssertNil(ReaderHTML.imageNote(for: reader.session.article))
        try await wait("the reader's picture") { self.server.requests(for: "/photos/source-only.png").count == 2 }
    }

    /// An <img> with a srcset and no src: the reader shows the one candidate the page showed.
    func testASrcsetOnlyImageShowsTheCandidateThePageShowed() async throws {
        routePhotoArticle("/photos/srcset-only", pictures: ["/photos/one.png", "/photos/two.png"],
                          figure: "<img srcset=\"/photos/one.png 1x, /photos/two.png 2x\" alt=\"The mill\">")
        let reader = try await openPhotoReader("/photos/srcset-only")
        let shownPath = try XCTUnwrap(URL(string: reader.shown)).path
        let otherPath = shownPath == "/photos/one.png" ? "/photos/two.png" : "/photos/one.png"
        XCTAssertEqual(reader.session.article.imagesShown, 1, reader.body)
        XCTAssertEqual(reader.session.article.imagesWithheld, 0)
        XCTAssertTrue(reader.body.contains("<img src=\"\(reader.shown)\" alt=\"The mill\""), reader.body)
        XCTAssertFalse(reader.body.contains(otherPath), reader.body)
        XCTAssertFalse(reader.body.contains("srcset"), reader.body)
        try await wait("the reader's picture") { self.server.requests(for: shownPath).count == 2 }
        try await settle()
        XCTAssertEqual(server.requests(for: otherPath).count, 0, "the reader asked for a candidate the page never loaded")
    }

    /// A lazy loader's image (a placeholder src, the photo in data-src) that the page's script had loaded.
    func testALazyImageThePageLoadedIsShown() async throws {
        let placeholder = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
        routePhotoArticle("/photos/lazy-loaded", pictures: ["/photos/lazy-loaded.png"],
                          figure: "<img class=\"lazyload\" src=\"\(placeholder)\" data-src=\"/photos/lazy-loaded.png\" alt=\"The mill\">",
                          script: "var i = document.querySelector('img.lazyload'); i.src = i.getAttribute('data-src'); i.className = 'lazyloaded';")
        let reader = try await openPhotoReader("/photos/lazy-loaded")
        XCTAssertEqual(reader.shown, server.url("/photos/lazy-loaded.png").absoluteString)
        XCTAssertEqual(reader.session.article.imagesShown, 1, reader.body)
        XCTAssertEqual(reader.session.article.imagesWithheld, 0)
        XCTAssertTrue(reader.body.contains("<img src=\"\(reader.shown)\" alt=\"The mill\""), reader.body)
        XCTAssertFalse(reader.body.contains("data:"), reader.body)
        try await wait("the reader's picture") { self.server.requests(for: "/photos/lazy-loaded.png").count == 2 }
    }

    /// The same lazy image on a page whose loader never ran: the page had not loaded the photo, so
    /// the reader does not show it and asks nobody for it. Its caption stays, and the note says why.
    func testALazyImageThePageNeverLoadedStaysNotShown() async throws {
        let placeholder = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
        routePhotoArticle("/photos/lazy-never", pictures: ["/photos/lazy-never.png"],
                          figure: "<img class=\"lazyload\" src=\"\(placeholder)\" data-src=\"/photos/lazy-never.png\" alt=\"The mill\">")
        let reader = try await openPhotoReader("/photos/lazy-never", expectsPicture: false)
        XCTAssertEqual(reader.session.article.imagesShown, 0, reader.body)
        XCTAssertEqual(reader.session.article.imagesWithheld, 1)
        XCTAssertFalse(reader.body.contains("<img"), reader.body)
        XCTAssertTrue(reader.body.contains("The mill at low water."), reader.body)
        let shown = try await contents(of: reader.session.page)
        XCTAssertFalse(shown.elements.contains { $0.name == "img" })
        XCTAssertTrue(shown.text.contains("1 picture is not shown: the page had not loaded it."), shown.text)
        try await settle()
        XCTAssertEqual(server.requests(for: "/photos/lazy-never.png").count, 0, "a picture the page had not loaded was asked for")
    }

    /// Readability reads a page a second time, from its own HTML, when the first reading finds too
    /// little: here the article sits in a block whose class looks like a share widget's. The second
    /// reading makes new elements, and the photo the page showed must come through it.
    func testAPhotoThePageShowedSurvivesReadabilitysSecondReading() async throws {
        routePhotoArticle("/photos/second-reading", open: "<div class=\"social-post\">", close: "</div>",
                          pictures: ["/photos/second-shown.png", "/photos/second-fallback.png"],
                          figure: "<picture><source srcset=\"/photos/second-shown.png\"><img src=\"/photos/second-fallback.png\" alt=\"The mill\"></picture>")
        let reader = try await openPhotoReader("/photos/second-reading")
        XCTAssertEqual(reader.shown, server.url("/photos/second-shown.png").absoluteString)
        XCTAssertTrue(reader.body.contains("The work is done by waiting for the right hour."), reader.body)
        XCTAssertEqual(reader.session.article.imagesShown, 1, reader.body)
        XCTAssertEqual(reader.session.article.imagesWithheld, 0)
        XCTAssertTrue(reader.body.contains("<img src=\"\(reader.shown)\" alt=\"The mill\""), reader.body)
        // The mark that carries the shown URL through Readability is never written out.
        XCTAssertFalse(reader.body.contains("data-darni"), reader.body)
        let shown = try await contents(of: reader.session.page)
        assertOnlyAllowedContent(shown.elements)
        try await wait("the reader's picture") { self.server.requests(for: "/photos/second-shown.png").count == 2 }
        try await settle()
        XCTAssertEqual(server.requests(for: "/photos/second-fallback.png").count, 0, "the reader asked for a picture the page never loaded")
    }

    /// The mark that ties a copy's <img> to the URL the page showed has a name made for one run.
    /// An attribute a page writes to look like it is only an attribute: it brings no picture.
    func testAMarkThePageWroteItselfBringsNoPicture() async throws {
        let placeholder = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
        let forged = "data-darni-shown=\"0\" data-darni-shown-0=\"0\" data-darni-shown-00000000000000000000000000000000=\"0\""
        routePhotoArticle("/photos/forged", pictures: ["/photos/real.png", "/photos/forged-never.png"],
                          figure: "<img src=\"/photos/real.png\" alt=\"The mill\"></figure><figure>"
                              + "<img class=\"lazyload\" src=\"\(placeholder)\" data-src=\"/photos/forged-never.png\" \(forged) alt=\"The race\">")
        let reader = try await openPhotoReader("/photos/forged")
        XCTAssertEqual(reader.session.article.imagesShown, 1, reader.body)
        XCTAssertEqual(reader.session.article.imagesWithheld, 1)
        XCTAssertTrue(reader.body.contains("<img src=\"\(server.url("/photos/real.png").absoluteString)\" alt=\"The mill\""), reader.body)
        XCTAssertFalse(reader.body.contains("The race"), reader.body)
        XCTAssertFalse(reader.body.contains("data-darni"), reader.body)
        try await wait("the reader's picture") { self.server.requests(for: "/photos/real.png").count == 2 }
        try await settle()
        XCTAssertEqual(server.requests(for: "/photos/real.png").count, 2, "the picture the page showed was asked for once more, for the forged mark")
        XCTAssertEqual(server.requests(for: "/photos/forged-never.png").count, 0)
    }

    func testWithImagesOffTheReaderAsksTheNetworkForNothing() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: SelfTestReaderFixture.articlePath)
        try await wait("the page's picture") { self.server.requests(for: SelfTestReaderFixture.picturePath).count == 1 }
        let requests = server.contentRequests.count
        let session = try await center.open(tabID: tabID, url: server.url(SelfTestReaderFixture.articlePath), engine: engine, images: .off) { _, _ in }
        XCTAssertTrue(session.article.imagesOff)
        XCTAssertEqual(session.article.imagesWithheld, 1)
        let shown = try await contents(of: session.page)
        XCTAssertFalse(shown.elements.contains { $0.name == "img" })
        XCTAssertTrue(shown.text.contains("Pictures are not shown in the reader in private windows and containers."))
        try await settle()
        XCTAssertEqual(server.contentRequests.count, requests, "the reader made a request: \(server.contentRequests.dropFirst(requests))")
    }

    func testAPageWithNoArticleOpensNoReader() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: SelfTestReaderFixture.plainPath)
        do {
            _ = try await center.open(tabID: tabID, url: server.url(SelfTestReaderFixture.plainPath), engine: engine, images: .off) { _, _ in }
            XCTFail("a reader opened on a page with no article")
        } catch {
            XCTAssertEqual(error as? ReaderCenter.OpenError, .noArticle)
        }
        XCTAssertFalse(center.isShowing(tabID))
        XCTAssertEqual(center.availability(for: tabID, url: server.url(SelfTestReaderFixture.plainPath)), .notArticle)
        do {
            _ = try await center.open(tabID: tabID, url: URL(string: "file:///etc/hosts")!, engine: engine, images: .off) { _, _ in }
            XCTFail("a reader opened on a file")
        } catch {
            XCTAssertEqual(error as? ReaderCenter.OpenError, .notReadable)
        }
    }

    // MARK: Nothing from the page runs in the reader

    func testNothingFromAHostilePageRunsInTheReader() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: SelfTestReaderFixture.hostilePath)
        // The control: in the page itself the payloads are live and the beacon arrives.
        try await wait("the page's own beacons") {
            let seen = Set(self.beacons())
            return seen.isSuperset(of: ["body-script", "img-onerror", "body-onload", "svg-onload", "iframe-srcdoc"])
        }
        try await settle()
        let requestsBefore = server.contentRequests.count

        let session = try await center.open(tabID: tabID, url: server.url(SelfTestReaderFixture.hostilePath), engine: engine,
                                            images: .loadedByPage) { _, _ in }
        let shown = try await contents(of: session.page)
        XCTAssertTrue(shown.text.contains(SelfTestReaderFixture.hostileMarker), "the article's text is there")
        XCTAssertTrue(shown.text.contains(SelfTestReaderFixture.hostileTitle))
        XCTAssertTrue(shown.text.contains("a javascript link"), "a refused link's text stays")
        assertOnlyAllowedContent(shown.elements)
        XCTAssertFalse(shown.elements.contains { $0.name == "a" }, "no link of the hostile page is a web address: \(shown.elements.filter { $0.name == "a" })")
        let body = ReaderHTML.fragment(for: session.article.body)
        for forbidden in ["<script", "onerror", "onclick", "onload", "javascript:", "srcset", "<svg", "<iframe", "<form", "<style", "beacon", "="] {
            XCTAssertFalse(body.contains(forbidden), "the article as written has \(forbidden): \(body)")
        }
        // The site's name carried markup: it is shown as the text it is.
        XCTAssertFalse(ReaderHTML.document(for: session.article, appearance: center.appearance).contains("<script"))
        XCTAssertTrue(shown.text.uppercased().contains("HARBOUR <SCRIPT>"), shown.text)
        // Clicking through every element fires nothing either (no handler came across).
        _ = try await ReaderWebKitEvaluation.evaluate(
            "Array.prototype.forEach.call(document.querySelectorAll('article *'), function (e) { if (typeof e.click === 'function') e.click(); }); 'clicked'", in: session.page.webView)
        try await settle(2)
        XCTAssertEqual(server.contentRequests.count, requestsBefore,
                       "the reader made a request: \(server.contentRequests.dropFirst(requestsBefore))")
    }

    /// The second barrier by itself: the hostile page's own HTML, unsanitised, in the reader's web view.
    func testTheReadersWebViewRunsNoScriptEvenOnUnsanitisedMarkup() async throws {
        func hostile(for server: WebKitFixtureServer) -> String {
            SelfTestReaderFixture.hostileHTML.replacingOccurrences(of: "/reader/", with: "http://127.0.0.1:\(server.port)/reader/")
        }
        let scriptRun: Set<String> = ["body-script", "img-onerror", "body-onload", "svg-onload", "iframe-srcdoc", "details-ontoggle",
                                      "input-autofocus", "math", "template", "p-onclick", "site-name", "javascript-link", "tab-javascript-link", "data-link", "form"]
        // The control: an ordinary web view runs them.
        let control = WKWebView(frame: .zero, configuration: {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            return configuration
        }())
        control.loadHTMLString(hostile(for: server), baseURL: nil)
        try await wait("the control's beacons") { Set(self.beacons()).isSuperset(of: ["body-script", "img-onerror", "body-onload"]) }

        let quiet = try WebKitFixtureServer()
        defer { quiet.stop() }
        routeFixture(on: quiet)
        let page = ReaderPage()
        page.loadDocument(hostile(for: quiet))
        _ = try await contents(of: page)
        _ = try await ReaderWebKitEvaluation.evaluate(
            "Array.prototype.forEach.call(document.querySelectorAll('body *'), function (e) { if (typeof e.click === 'function') e.click(); }); 'clicked'", in: page.webView)
        try await settle(2)
        let ran = Set(beacons(on: quiet)).intersection(scriptRun)
        XCTAssertEqual(ran, [], "script ran in the reader's web view")
        XCTAssertFalse(beacons(on: quiet).contains("external-script"), "a script file was fetched")
        XCTAssertEqual(page.webView.url?.absoluteString, "about:blank", "the reader went nowhere")
    }

    func testTheReadersWebViewHasNoScriptNoBridgeAndNoStore() {
        let page = ReaderPage()
        let configuration = page.webView.configuration
        XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(configuration.userContentController.userScripts.isEmpty)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertFalse(page.webView.allowsBackForwardNavigationGestures)
        XCTAssertFalse(ReaderPage().webView.configuration.websiteDataStore === configuration.websiteDataStore, "each reader has its own store")
    }

    // MARK: The mutation-XSS corpus

    /// Markup that has got past sanitisers before: parser round trips, raw-text
    /// elements, namespace confusion, entities. `PING` asks the server for the beacon.
    private static let corpus = [
        "<img src=x onerror=\"PING\">",
        "<svg><script>PING</script></svg>",
        "<svg onload=\"PING\"><animate onbegin=\"PING\" attributeName=x dur=1s></svg>",
        "<math><mtext><table><mglyph><style><!--</style><img title=\"--&gt;&lt;img src=1 onerror=PING&gt;\">",
        "<form><math><mtext></form><form><mglyph><style></math><img src onerror=PING>",
        "<noscript><p title=\"</noscript><img src=x onerror=PING>\">",
        "<template><script>PING</script><img src=x onerror=PING></template>",
        "<a href=\"jav&#x09;ascript:PING\">tab</a><a href=\"jav&#x0A;ascript:PING\">newline</a><a href=\"&#106;avascript:PING\">entity</a>",
        "<a href=\"javascript&colon;PING\">colon</a><a href=\"&#1;javascript:PING\">control</a><a href=\"JaVaScRiPt:PING\">case</a>",
        "<a href=\"data:text/html,<script>PING</script>\">data</a><a href=\"vbscript:PING\">vb</a>",
        "<iframe srcdoc=\"&lt;script&gt;PING&lt;/script&gt;\"></iframe><iframe src=\"javascript:PING\"></iframe>",
        "<textarea><img src=x onerror=PING></textarea><title><img src=x onerror=PING></title><xmp><img src=x onerror=PING></xmp>",
        "<details open ontoggle=\"PING\"><summary>s</summary>d</details><marquee onstart=\"PING\">m</marquee>",
        "<p style=\"background:url(BEACON)\">styled</p><style>@import \"BEACON\";</style><link rel=stylesheet href=\"BEACON\">",
        "<img srcset=\"BEACON 1x, javascript:PING 2x\"><picture><source srcset=\"BEACON\"><img alt=p></picture>",
        "<object data=\"javascript:PING\"></object><embed src=\"javascript:PING\"><object data=\"BEACON\"></object>",
        "<base href=\"javascript:PING//\"><a href=\"#\">based</a>",
        "<input autofocus onfocus=\"PING\"><button formaction=\"javascript:PING\">b</button><select onfocus=\"PING\" autofocus></select>",
        "<svg><a xlink:href=\"javascript:PING\"><text>svg link</text></a></svg><svg><use href=\"data:image/svg+xml,<svg id='x' xmlns='http://www.w3.org/2000/svg'><script>PING</script></svg>#x\"></svg>",
        "<img src=\"javascript:PING\"><img src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' onload='PING'/>\">",
        "<table><td><a href=\"javascript:PING\">fostered</a><script>PING</script></table>",
        "<svg></p><style><a id=\"</style><img src=1 onerror=PING>\">",
        "<svg><style><img src=x onerror=PING></style></svg><math><style><img src=x onerror=PING></style></math>",
        "<meta http-equiv=\"refresh\" content=\"0;url=javascript:PING\"><meta http-equiv=\"refresh\" content=\"0;url=BEACON\">",
        "<video><source onerror=\"PING\"></video><audio src=x onerror=\"PING\"></audio><video poster=\"BEACON\"></video>",
        "<p>&lt;script&gt;PING&lt;/script&gt; &lt;img src=x onerror=PING&gt;</p>",
        "<listing>&lt;img src=x onerror=PING&gt;</listing><plaintext>&lt;img src=x onerror=PING&gt;",
        "<p title=\"&quot;&gt;&lt;img src=x onerror=PING&gt;\" id=\"&quot;&gt;&lt;script&gt;PING&lt;/script&gt;\">attributes</p>",
        "<div><p>nested<p>paragraphs<a href=\"https://ok.example/\">a<a href=\"https://ok.example/2\">nested links</a></a></div>",
        "<isindex action=\"javascript:PING\" type=image><frameset onload=\"PING\"><body onpageshow=\"PING\" onfocus=\"PING\">",
        "<a href=\"https://ok.example/\" onclick=\"PING\" onmouseover=\"PING\" target=\"_blank\" ping=\"BEACON\">a good link with bad attributes</a>",
        "<x-widget onclick=\"PING\"><span onmouseenter=\"PING\">custom</span></x-widget><SCRIPT>PING</SCRIPT><ScRiPt src=\"BEACON\"></sCrIpT>",
    ]

    private func corpus(for server: WebKitFixtureServer) -> [String] {
        let beacon = "http://127.0.0.1:\(server.port)\(SelfTestReaderFixture.beaconPath)?id=corpus"
        return Self.corpus.map { $0.replacingOccurrences(of: "PING", with: "new Image().src='\(beacon)'").replacingOccurrences(of: "BEACON", with: beacon) }
    }

    /// The tree of `html` as a page's parser makes it (the production walker over it):
    /// in a live document, where `noscript` holds text, or in an inert one, where it holds elements.
    private func tree(of html: String, in parser: WKWebView, live: Bool) async throws -> Any {
        let literal = String(data: try JSONSerialization.data(withJSONObject: [html]), encoding: .utf8)!
        let holder = live
            ? "var holder = document.createElement('div'); holder.innerHTML = \(literal)[0];"
            : "var holder = new DOMParser().parseFromString(\(literal)[0], 'text/html').documentElement;"
        let json = try await ReaderWebKitEvaluation.evaluate("(function () { \(ReaderScripts.walker) \(holder) return JSON.stringify(walk(holder, 0)); })()", in: parser)
        return try JSONSerialization.jsonObject(with: Data(json.utf8))
    }

    private func assertAllowlisted(_ raw: Any, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let element = raw as? [String: Any] else { return }
        let name = element["t"] as? String ?? ""
        let attributes = element["a"] as? [String: String] ?? [:]
        if !["div", "html", "head", "body"].contains(name) {
            XCTAssertNil(element["ns"], "\(context): foreign \(name)", file: file, line: line)
            XCTAssertNotNil(ReaderTag(rawValue: name), "\(context): <\(name)> came back from the parser", file: file, line: line)
            XCTAssertTrue(Set(attributes.keys).isSubset(of: Self.allowedAttributes[name] ?? []), "\(context): <\(name)> has \(attributes)", file: file, line: line)
            for key in ["href", "src"] {
                if let value = attributes[key] { XCTAssertTrue(value.hasPrefix("https://"), "\(context): \(key)=\(value)", file: file, line: line) }
            }
        }
        for child in element["c"] as? [Any] ?? [] { assertAllowlisted(child, context, file: file, line: line) }
    }

    func testHostileMarkupStaysHarmlessThroughParsingSanitisingAndParsingAgain() async throws {
        let parser = WKWebView(frame: .zero, configuration: ReaderPage.makeConfiguration())
        parser.loadHTMLString("<!doctype html><title>parser</title>", baseURL: nil)
        try await wait("the parser page") { !parser.isLoading }
        let base = URL(string: "https://news.example/story")!
        let sanitiser = ReaderSanitiser(baseURL: base, images: .loadedByPage(["https://news.example/x", "https://news.example/1"]))
        var written: [String] = []
        var nodes: [ReaderNode] = []
        for (index, html) in corpus(for: server).enumerated() {
            for live in [true, false] {
                let context = "corpus \(index) (\(live ? "live" : "inert") parse)"
                let output = sanitiser.sanitise(try await tree(of: html, in: parser, live: live))
                let fragment = ReaderHTML.fragment(for: output.nodes)
                // Text may say anything: only markup counts, so escaped text is taken out first.
                let markup = fragment.replacingOccurrences(of: "&lt;", with: "").replacingOccurrences(of: "&gt;", with: "")
                for forbidden in ["<script", "<svg", "<math", "<style", "<iframe", "<object", "<embed", "<form", "<input", "<template",
                                  "<noscript", "<base", "<meta", "<link", "<textarea", "<button", "<select", "<video", "<audio"] {
                    XCTAssertFalse(markup.lowercased().contains(forbidden), "\(context): \(fragment)")
                }
                // Parse what was written again, both ways: nothing new may appear (mutation XSS).
                for again in [true, false] {
                    assertAllowlisted(try await tree(of: fragment, in: parser, live: again), "\(context), reparsed \(again ? "live" : "inert")")
                }
                written.append(fragment)
                if live { nodes += output.nodes }
            }
        }
        // And shown in the reader, all of it at once: no beacon. (The parser page above is
        // not the reader: a detached <img srcset> or <video poster> there may have asked
        // the server already, so the count is taken now.)
        try await settle()
        let before = beacons().count
        let article = ReaderArticle(sourceURL: base, title: "Corpus", siteName: "news.example", body: nodes)
        let page = ReaderPage()
        page.show(article, appearance: ReaderAppearance())
        let shown = try await contents(of: page)
        assertOnlyAllowedContent(shown.elements)
        XCTAssertTrue(shown.text.contains("a good link with bad attributes"))
        let link = shown.elements.first { $0.name == "a" && $0.attributes["href"] == "https://ok.example/" }
        XCTAssertEqual(link?.attributes.keys.sorted(), ["href", "rel"])
        _ = try await ReaderWebKitEvaluation.evaluate(
            "Array.prototype.forEach.call(document.querySelectorAll('article *:not(a)'), function (e) { if (typeof e.click === 'function') e.click(); }); 'clicked'", in: page.webView)
        try await settle(2)
        XCTAssertEqual(beacons().count, before, "a corpus payload reached the server from the reader")
        XCTAssertFalse(written.joined().isEmpty)
    }

    func testTheCorpusIsLiveInAnOrdinaryWebView() async throws {
        // The control for the test above: the same markup, unsanitised, with script on.
        let control = WKWebView(frame: .zero, configuration: {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            return configuration
        }())
        control.loadHTMLString("<!doctype html><body>" + corpus(for: server).joined(separator: "\n") + "</body>", baseURL: nil)
        try await wait("the corpus's beacons in an ordinary web view") { self.beacons().count >= 5 }
    }

    // MARK: Appearance, links, leaving

    private func sampleArticle() -> ReaderArticle {
        ReaderArticle(sourceURL: server.url(SelfTestReaderFixture.articlePath), title: "Sample", siteName: "example", body: [
            .element({
                var link = ReaderElement(.a, children: [.text("a link")])
                link.href = "https://ok.example/next?a=1"
                return ReaderElement(.p, children: [.text("Text with "), .element(link)])
            }()),
        ])
    }

    func testAChangedSettingShowsInTheOpenReaderWithoutReloadingIt() async throws {
        let center = ReaderCenter(defaults: defaults)
        let session = center.show(sampleArticle(), tabID: tabID) { _, _ in }
        _ = try await contents(of: session.page)
        func attributes() async -> [String: String] {
            await withCheckedContinuation { continuation in session.page.readAppearanceAttributes { continuation.resume(returning: $0) } }
        }
        var shown = await attributes()
        XCTAssertEqual(shown, ["data-font": "serif", "data-size": "3", "data-width": "medium", "data-theme": "auto"])
        var reloads = 0
        session.page.onLoad = { reloads += 1 }
        center.appearance = ReaderAppearance(font: .sans, size: 6, width: .narrow, theme: .dark)
        for _ in 0..<200 {
            shown = await attributes()
            if shown["data-theme"] == "dark" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await settle(0.3)
        shown = await attributes()
        XCTAssertEqual(shown, ["data-font": "sans", "data-size": "6", "data-width": "narrow", "data-theme": "dark"])
        XCTAssertEqual(reloads, 0, "the place in the article is kept")
        // The next reader starts with it, and so does the next launch.
        XCTAssertTrue(ReaderHTML.document(for: sampleArticle(), appearance: ReaderCenter(defaults: defaults).appearance).contains("data-theme=\"dark\""))
    }

    /// NIGHT-1125 bug 4: a new font or size kept the scroll offset, so the text
    /// under the view's top moved away. Now the paragraph there stays there.
    func testANewFontOrSizeKeepsTheReadingPlace() async throws {
        let words = Array(repeating: "words that wrap across the column and reflow when the type changes", count: 6).joined(separator: " ")
        let article = ReaderArticle(sourceURL: server.url(SelfTestReaderFixture.articlePath), title: "Long", siteName: "example",
                                    body: (0..<60).map { .element(ReaderElement(.p, children: [.text("Paragraph \($0): \(words)")])) })
        let center = ReaderCenter(defaults: defaults)
        let session = center.show(article, tabID: tabID) { _, _ in }
        session.page.webView.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        _ = try await contents(of: session.page)
        _ = try await ReaderWebKitEvaluation.evaluate(
            "document.querySelectorAll('article p')[30].scrollIntoView(); window.scrollBy(0, 8); 'ok'", in: session.page.webView)
        let before = try await session.page.readingPlace()
        XCTAssertTrue(before.topText.hasPrefix("Paragraph 30:"), "set up: \(before.topText)")
        XCTAssertGreaterThan(before.scrollY, 0)

        var last = before.scrollY
        for next in [ReaderAppearance(font: .sans, size: 3, width: .medium, theme: .auto),
                     ReaderAppearance(font: .sans, size: 6, width: .medium, theme: .auto),
                     ReaderAppearance(font: .serif, size: 2, width: .narrow, theme: .sepia)] {
            center.appearance = next
            var place = try await session.page.readingPlace()
            for _ in 0..<100 where place.scrollY == last {
                try await Task.sleep(nanoseconds: 20_000_000)
                place = try await session.page.readingPlace()
            }
            XCTAssertNotEqual(place.scrollY, last, "the text reflowed under \(next)")
            last = place.scrollY
            XCTAssertTrue(place.topText.hasPrefix("Paragraph 30:"), "under \(next) the top of the view shows: \(place.topText)")
        }

        // At the very top the title stays in view.
        _ = try await ReaderWebKitEvaluation.evaluate("window.scrollTo(0, 0); 'ok'", in: session.page.webView)
        center.appearance = ReaderAppearance(font: .serif, size: 7, width: .wide, theme: .light)
        try await settle(0.3)
        let top = try await session.page.readingPlace()
        XCTAssertEqual(top.scrollY, 0)
    }

    /// The line tests' article: 60 paragraphs of 120 words, every word its own, so any place in
    /// the text has a name. Left to right "p30w41" is word 41 of paragraph 30; right to left the
    /// same in Hebrew letters, so the text runs from the right.
    private struct LineTestArticle {
        let rightToLeft: Bool
        private(set) var places: [String: (paragraph: Int, index: Int)] = [:]
        private(set) var paragraphs: [String] = []

        init(rightToLeft: Bool) {
            self.rightToLeft = rightToLeft
            for paragraph in 0..<60 {
                let words = (0..<120).map { word(paragraph, $0) }
                for (index, word) in words.enumerated() { places[word] = (paragraph, index) }
                paragraphs.append(words.joined(separator: " "))
            }
        }

        private func word(_ paragraph: Int, _ index: Int) -> String {
            guard rightToLeft else { return "p\(paragraph)w\(index)" }
            let digits = Array("אבגדהוזחטי")
            func letters(_ number: Int) -> String { String(String(number).map { digits[Int(String($0))!] }) }
            return "ק" + letters(paragraph) + "ר" + letters(index)
        }

        func article(at url: URL) -> ReaderArticle {
            var article = ReaderArticle(sourceURL: url, title: "Lines", siteName: "example",
                                        body: paragraphs.map { .element(ReaderElement(.p, children: [.text($0)])) })
            article.isRightToLeft = rightToLeft
            return article
        }
    }

    /// Which word starts the first line of text in the view and how far below the view's top that
    /// line is; and the same for `word` (of `paragraph`). Measured word by word, not with the reader's own code.
    private func lineTestPlace(of page: ReaderPage, word: String? = nil, paragraph: Int = 0) async throws
        -> (scrollY: Double, firstWord: String, firstTop: Double, wordTop: Double?) {
        let json = try await ReaderWebKitEvaluation.evaluate("""
            (function (wanted, its) {
              var out = {y: window.scrollY, first: "", firstTop: 0, wordTop: null}, range = document.createRange();
              var paragraphs = document.querySelectorAll("article p");
              function box(text, index, length) { range.setStart(text, index); range.setEnd(text, index + length); return range.getClientRects()[0] || null; }
              for (var p = 0; p < paragraphs.length && !out.first; p++) {
                if (paragraphs[p].getBoundingClientRect().bottom <= 1) continue;
                var text = paragraphs[p].firstChild, words = /\\S+/g, match;
                while ((match = words.exec(text.nodeValue))) {
                  var r = box(text, match.index, match[0].length);
                  if (r && r.bottom > 1) { out.first = match[0]; out.firstTop = r.top; break; }
                }
              }
              if (wanted) {
                var node = paragraphs[its].firstChild;
                var found = box(node, (" " + node.nodeValue + " ").indexOf(" " + wanted + " "), wanted.length);
                out.wordTop = found ? found.top : null;
              }
              return JSON.stringify(out);
            })(\(word.map { "\"\($0)\"" } ?? "null"), \(paragraph))
            """, in: page.webView)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return ((object["y"] as? NSNumber)?.doubleValue ?? 0, object["first"] as? String ?? "",
                (object["firstTop"] as? NSNumber)?.doubleValue ?? 0, (object["wordTop"] as? NSNumber)?.doubleValue)
    }

    /// Sets the reader's appearance and waits until its page has it.
    private func apply(_ next: ReaderAppearance, to session: ReaderCenter.Session, of center: ReaderCenter) async throws {
        func attributes() async -> [String: String] {
            await withCheckedContinuation { continuation in session.page.readAppearanceAttributes { continuation.resume(returning: $0) } }
        }
        center.appearance = next
        let wanted = Dictionary(uniqueKeysWithValues: next.rootAttributes.map { ($0.name, $0.value) })
        var shown = await attributes()
        for _ in 0..<300 where shown != wanted {
            try await Task.sleep(nanoseconds: 10_000_000)
            shown = await attributes()
        }
        XCTAssertEqual(shown, wanted)
    }

    /// Through every size, a font and each width: the word that started the first line in the view
    /// stays on the first line, at the same height. Then back to the first setting: the same view.
    /// Then a scroll: the next change holds the line the view starts on now.
    private func assertTheFirstVisibleLineIsKept(rightToLeft: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let text = LineTestArticle(rightToLeft: rightToLeft)
        let center = ReaderCenter(defaults: defaults)
        let first = ReaderAppearance(font: .serif, size: 3, width: .medium, theme: .auto)
        center.appearance = first
        let session = center.show(text.article(at: server.url(SelfTestReaderFixture.articlePath)), tabID: tabID) { _, _ in }
        session.page.webView.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        _ = try await contents(of: session.page)
        // The view starts on the fourth line of paragraph 30, three points below the view's top.
        _ = try await ReaderWebKitEvaluation.evaluate("""
            (function () {
              var text = document.querySelectorAll("article p")[30].firstChild, range = document.createRange(), words = /\\S+/g, match, tops = [];
              while ((match = words.exec(text.nodeValue))) {
                range.setStart(text, match.index); range.setEnd(text, match.index + 1);
                var top = range.getClientRects()[0].top;
                if (!tops.length || top > tops[tops.length - 1] + 1) tops.push(top);
                if (tops.length === 4) { window.scrollBy(0, top - 3); break; }
              }
              return "ok";
            })()
            """, in: session.page.webView)
        let before = try await lineTestPlace(of: session.page)
        let anchor = try XCTUnwrap(text.places[before.firstWord], "set up: \(before)", file: file, line: line)
        XCTAssertEqual(anchor.paragraph, 30, "set up: \(before)", file: file, line: line)
        XCTAssertGreaterThan(anchor.index, 10, "set up: the view starts inside the paragraph, not at its top: \(before)", file: file, line: line)
        XCTAssertEqual(before.firstTop, 3, accuracy: 1.5, "set up: \(before)", file: file, line: line)

        var steps = [4, 5, 6, 7, 6, 5, 4, 3, 2, 1, 2].map { ReaderAppearance(font: .serif, size: $0, width: .medium, theme: .auto) }
        steps += [ReaderAppearance(font: .sans, size: 2, width: .medium, theme: .auto),
                  ReaderAppearance(font: .sans, size: 5, width: .narrow, theme: .auto),
                  ReaderAppearance(font: .serif, size: 4, width: .wide, theme: .sepia)]
        for next in steps {
            try await apply(next, to: session, of: center)
            let place = try await lineTestPlace(of: session.page, word: before.firstWord, paragraph: anchor.paragraph)
            let what = "font \(next.font.rawValue) size \(next.size) width \(next.width.rawValue): the view starts at \(place.firstWord) "
                + "(\(place.firstTop)), \(before.firstWord) is at \(String(describing: place.wordTop)), it was at \(before.firstTop)"
            // The word that started the top line is still on the top line, at the height it was.
            XCTAssertEqual(try XCTUnwrap(place.wordTop, what, file: file, line: line), before.firstTop, accuracy: 2.5, what, file: file, line: line)
            XCTAssertEqual(place.firstTop, before.firstTop, accuracy: 2.5, what, file: file, line: line)
            // The line may start a few words earlier (it reflowed), never later and never a line away.
            let top = try XCTUnwrap(text.places[place.firstWord], what, file: file, line: line)
            XCTAssertEqual(top.paragraph, anchor.paragraph, what, file: file, line: line)
            XCTAssertLessThanOrEqual(top.index, anchor.index, what, file: file, line: line)
            XCTAssertLessThan(anchor.index - top.index, 30, what, file: file, line: line)
        }

        // Back at the first setting the view is the one it was: the place did not creep.
        try await apply(first, to: session, of: center)
        let after = try await lineTestPlace(of: session.page)
        XCTAssertEqual(after.firstWord, before.firstWord, file: file, line: line)
        XCTAssertEqual(after.scrollY, before.scrollY, accuracy: 2.5, file: file, line: line)

        // The person scrolls: the next change holds the line the view starts on now, not the old one.
        _ = try await ReaderWebKitEvaluation.evaluate("window.scrollBy(0, 1234); 'ok'", in: session.page.webView)
        let moved = try await lineTestPlace(of: session.page)
        let movedPlace = try XCTUnwrap(text.places[moved.firstWord], "\(moved)", file: file, line: line)
        XCTAssertNotEqual(moved.firstWord, before.firstWord, file: file, line: line)
        try await apply(ReaderAppearance(font: .serif, size: 6, width: .medium, theme: .auto), to: session, of: center)
        let held = try await lineTestPlace(of: session.page, word: moved.firstWord, paragraph: movedPlace.paragraph)
        XCTAssertEqual(try XCTUnwrap(held.wordTop, file: file, line: line), moved.firstTop, accuracy: 2.5, "after a scroll: \(held), was \(moved)", file: file, line: line)
        XCTAssertEqual(held.firstTop, moved.firstTop, accuracy: 2.5, "after a scroll: \(held), was \(moved)", file: file, line: line)
    }

    /// The owner's report of 2026-11-29: the reader kept the place by paragraph, so each new text
    /// size moved the top line by about a line. Now the first line of text in the view is held.
    func testANewTextSizeKeepsTheFirstVisibleLine() async throws {
        try await assertTheFirstVisibleLineIsKept(rightToLeft: false)
    }

    /// The same in an article that runs from the right: its lines start at the column's right edge.
    func testANewTextSizeKeepsTheFirstVisibleLineInRightToLeftText() async throws {
        try await assertTheFirstVisibleLineIsKept(rightToLeft: true)
    }

    /// With no line of text in the view (a picture fills it) the picture is held: the same share
    /// of it is above the view after the column's width changed its size.
    func testAPictureThatFillsTheViewKeepsItsPlace() async throws {
        server.route("/photos/tall.png", .init(type: "image/png", body: SelfTestReaderFixture.picturePNG))
        var picture = ReaderElement(.img)
        picture.src = server.url("/photos/tall.png").absoluteString
        // Drawn as wide as the column, and square as the file is: taller than the view.
        picture.width = 1000
        picture.height = 1000
        let words = Array(repeating: "words that wrap across the column and reflow when the type changes", count: 8).joined(separator: " ")
        let paragraphs: [ReaderNode] = (0..<12).map { .element(ReaderElement(.p, children: [.text("Paragraph \($0): \(words)")])) }
        var article = ReaderArticle(sourceURL: server.url(SelfTestReaderFixture.articlePath), title: "Tall", siteName: "example",
                                    body: Array(paragraphs[..<6]) + [.element(picture)] + Array(paragraphs[6...]))
        article.imagesShown = 1
        let center = ReaderCenter(defaults: defaults)
        center.appearance = ReaderAppearance(font: .serif, size: 3, width: .medium, theme: .auto)
        let session = center.show(article, tabID: tabID) { _, _ in }
        session.page.webView.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
        _ = try await contents(of: session.page)
        try await wait("the reader's picture") { self.server.requests(for: "/photos/tall.png").count == 1 }

        /// The picture's height, and the share of it above the view's top.
        func picturePlace() async throws -> (height: Double, above: Double) {
            let json = try await ReaderWebKitEvaluation.evaluate(
                "(function () { var r = document.querySelector('article img').getBoundingClientRect(); return JSON.stringify([r.height, -r.top / r.height, r.bottom]); })()",
                in: session.page.webView)
            let values = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Double])
            return (values[0], values[1])
        }
        var place = try await picturePlace()
        for _ in 0..<200 where place.height < 600 {
            try await Task.sleep(nanoseconds: 20_000_000)
            place = try await picturePlace()
        }
        XCTAssertGreaterThan(place.height, 600, "set up: the picture is as wide as the column, and as tall")
        _ = try await ReaderWebKitEvaluation.evaluate(
            "(function () { var r = document.querySelector('article img').getBoundingClientRect(); window.scrollBy(0, r.top + r.height * 0.1); return 'ok'; })()",
            in: session.page.webView)
        let before = try await picturePlace()
        XCTAssertEqual(before.above, 0.1, accuracy: 0.01, "set up")

        for next in [ReaderAppearance(font: .serif, size: 3, width: .narrow, theme: .auto),
                     ReaderAppearance(font: .sans, size: 7, width: .wide, theme: .auto)] {
            try await apply(next, to: session, of: center)
            let after = try await picturePlace()
            XCTAssertNotEqual(after.height, before.height, accuracy: 20, "width \(next.width.rawValue): the picture's size changed with the column")
            XCTAssertEqual(after.above, before.above, accuracy: 0.01, "width \(next.width.rawValue): the same share of the picture is above the view")
        }
    }

    /// NIGHT-1125 bug 6: with the reader open the toolbar keeps the reader theme's colour, not the page's.
    func testTheToolbarTakesTheReadersColourWhileItIsOpen() async throws {
        let center = ReaderCenter(defaults: defaults)
        let teal = PageColor(red: 0, green: 0.45, blue: 0.5)
        let other = UUID()
        XCTAssertEqual(center.toolbarTint(forPage: tabID, pageColor: teal, isDark: false), teal, "no reader: the page's colour")
        XCTAssertNil(center.toolbarTint(forPage: tabID, pageColor: nil, isDark: false))
        _ = center.show(sampleArticle(), tabID: tabID) { _, _ in }
        center.appearance = ReaderAppearance(font: .serif, size: 3, width: .medium, theme: .sepia)
        XCTAssertEqual(center.toolbarTint(forPage: tabID, pageColor: teal, isDark: false), center.appearance.backgroundColor(isDark: false))
        XCTAssertEqual(center.toolbarTint(forPage: other, pageColor: teal, isDark: false), teal, "another pane's page keeps its own")
        center.appearance = ReaderAppearance(font: .serif, size: 3, width: .medium, theme: .auto)
        XCTAssertEqual(center.toolbarTint(forPage: tabID, pageColor: nil, isDark: true), center.appearance.backgroundColor(isDark: true),
                       "a page with no colour still gets the reader's")
        center.close(tabID: tabID)
        XCTAssertEqual(center.toolbarTint(forPage: tabID, pageColor: teal, isDark: false), teal, "closed: the page's colour again")
    }

    func testAClickedLinkIsHandedToTheShellAndTheReaderGoesNowhere() async throws {
        let center = ReaderCenter(defaults: defaults)
        var links: [(URL, Bool)] = []
        let session = center.show(sampleArticle(), tabID: tabID) { links.append(($0, $1)) }
        _ = try await contents(of: session.page)
        _ = try await ReaderWebKitEvaluation.evaluate("document.querySelector('a').click(); 'clicked'", in: session.page.webView)
        try await wait("the link") { !links.isEmpty }
        XCTAssertEqual(links.first?.0.absoluteString, "https://ok.example/next?a=1")
        XCTAssertEqual(links.first?.1, false)
        XCTAssertEqual(session.page.cancelledNavigations.map(\.absoluteString), ["https://ok.example/next?a=1"])
        try await settle(0.5)
        XCTAssertEqual(session.page.webView.url?.absoluteString, "about:blank")
        XCTAssertEqual(server.contentRequests, [])
    }

    func testLeavingTheReaderLeavesThePageAsItWas() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: SelfTestReaderFixture.articlePath)
        _ = try await engine.webView.evaluateJavaScript("window.keptState = 'typed by the person'; document.title = 'changed title'; window.scrollTo(0, 40); 1")
        let url = server.url(SelfTestReaderFixture.articlePath)
        try await center.open(tabID: tabID, url: url, engine: engine, images: .off) { _, _ in }
        XCTAssertTrue(center.isShowing(tabID))
        let requests = server.contentRequests.count
        // Opening it again gives the same reader.
        let again = try await center.open(tabID: tabID, url: url, engine: engine, images: .off) { _, _ in }
        XCTAssertEqual(again.id, center.session(for: tabID)?.id)
        center.close(tabID: tabID)
        XCTAssertFalse(center.isShowing(tabID))
        XCTAssertNil(center.session(for: tabID))
        let state = try await engine.webView.evaluateJavaScript("window.keptState + '|' + document.title + '|' + location.href") as? String
        XCTAssertEqual(state, "typed by the person|changed title|\(url.absoluteString)")
        XCTAssertEqual(engine.currentURL, url)
        XCTAssertFalse(engine.canGoBack, "the reader added no history entry")
        XCTAssertEqual(server.contentRequests.count, requests, "and the page was not loaded again: \(server.contentRequests.dropFirst(requests))")
    }

    func testAReaderClosesWhenItsTabShowsAnotherPageOrGoes() async throws {
        let center = ReaderCenter(defaults: defaults)
        let article = sampleArticle()
        center.show(article, tabID: tabID) { _, _ in }
        center.pageChanged(tabID: tabID, url: article.sourceURL)
        XCTAssertTrue(center.isShowing(tabID), "the same address: it stays")
        center.pageChanged(tabID: tabID, url: server.url(SelfTestReaderFixture.plainPath))
        XCTAssertFalse(center.isShowing(tabID))
        center.show(article, tabID: tabID) { _, _ in }
        center.forget(tabID: tabID)
        XCTAssertFalse(center.isShowing(tabID))
        XCTAssertEqual(center.availability(for: tabID, url: article.sourceURL), .unknown)
    }

    func testTheFixtureCountsItsBeacons() {
        SelfTestReaderFixture.resetBeacons()
        XCTAssertNil(SelfTestReaderFixture.response(forPathAndQuery: "/a"))
        XCTAssertNil(SelfTestReaderFixture.beaconID("/reader/article"))
        XCTAssertEqual(SelfTestReaderFixture.response(forPathAndQuery: "/reader/beacon?id=body-script")?.type, "image/gif")
        _ = SelfTestReaderFixture.response(forPathAndQuery: "/reader/beacon?x=1&id=body-script")
        _ = SelfTestReaderFixture.response(forPathAndQuery: "/reader/beacon")
        XCTAssertEqual(SelfTestReaderFixture.beaconCounts, ["body-script": 2, "unnamed": 1])
        XCTAssertEqual(SelfTestReaderFixture.beaconTotal, 3)
        SelfTestReaderFixture.resetBeacons()
        XCTAssertEqual(SelfTestReaderFixture.beaconTotal, 0)
        XCTAssertNotNil(SelfTestReaderFixture.response(forPathAndQuery: SelfTestReaderFixture.articlePath))
        XCTAssertEqual(SelfTestReaderFixture.response(forPathAndQuery: SelfTestReaderFixture.picturePath)?.type, "image/png")
    }
}
