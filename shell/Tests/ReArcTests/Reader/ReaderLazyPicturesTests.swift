import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The reader asking a page to load its own lazy article pictures, with no
/// window: real pages from a loopback server, the real scripts, the real
/// reader. What was asked for is the server's word (its request log), and
/// what a site can see of it is the page's own (a MutationObserver in the
/// fixture). Security's conditions: security/MERGE-7e6ad206..4283bc78.md.
@MainActor
final class ReaderLazyPicturesTests: XCTestCase {
    private typealias Fixture = SelfTestReaderFixture
    private var server: WebKitFixtureServer!
    private var defaults: UserDefaults!
    private var defaultsName = ""
    private let tabID = UUID()

    override func setUp() async throws {
        server = try WebKitFixtureServer()
        let paths = [Fixture.lazyArticlePath, Fixture.lazyManyPath, Fixture.picturePath, Fixture.plainPath, Fixture.lazyOtherPath]
            + Fixture.lazyAskedPaths + Fixture.lazyNeverPaths + (0..<Fixture.lazyManyCount).map(Fixture.lazyManyPicturePath)
        for path in paths {
            server.route(path) { request in
                let full = request.query.isEmpty ? request.path : request.path + "?" + request.query
                guard let found = Fixture.response(forPathAndQuery: full) else { return .init(status: 404) }
                // The page gives its visitor a cookie: a request that carries it came from the tab.
                let cookie = request.path == Fixture.lazyArticlePath ? ["Set-Cookie": "reader_tab=1; Path=/"] : [:]
                return .init(type: found.type, headers: cookie, body: found.body)
            }
        }
        defaultsName = "darni-reader-lazy-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
        ScratchDefaults.remove(named: defaultsName, from: defaults)
        defaults = nil
    }

    // MARK: Helpers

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

    private func settle(_ seconds: Double = 1.0) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private var otherHost: String { "localhost:\(server.port)" }
    private var lazyArticle: String { "\(Fixture.lazyArticlePath)?other=\(otherHost)" }

    /// An engine in its own non-persistent store, showing `pathAndQuery` once the page's first
    /// picture (in view, not lazy) has loaded. `rules` is a content blocker's list for the page.
    private func engine(showing pathAndQuery: String, firstPicture: String? = Fixture.picturePath,
                        rules: WKContentRuleList? = nil) async throws -> WKEngine {
        let engine = WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true))
        if let rules { engine.webView.configuration.userContentController.add(rules) }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)\(pathAndQuery)"))
        engine.load(url)
        try await wait("\(pathAndQuery) to load") { !engine.isLoading && !engine.webView.isLoading && engine.webView.url == url }
        if let firstPicture { try await wait("the page's first picture") { !self.server.requests(for: firstPicture).isEmpty } }
        try await settle()
        return engine
    }

    private func url(_ pathAndQuery: String) -> URL { URL(string: "http://127.0.0.1:\(server.port)\(pathAndQuery)")! }

    /// Requests for the paths under the lazy articles' prefix, by path.
    private func lazyRequests() -> [String: Int] {
        Dictionary(grouping: server.requests.filter { $0.path.hasPrefix(Fixture.lazyPrefix) }, by: \.path).mapValues(\.count)
    }

    /// What the page's own script saw change in the page (`SelfTestReaderFixture.lazySeenScript`).
    private func seen(by engine: WKEngine) async throws -> [String] {
        let json = try await engine.webView.evaluateJavaScript("JSON.stringify(window.lazySeen)") as? String
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data((json ?? "null").utf8)) as? [String])
    }

    private func loadingAttributes(of engine: WKEngine) async throws -> [String: String] {
        let json = try await engine.webView.evaluateJavaScript("""
            JSON.stringify(Object.fromEntries(Array.prototype.map.call(document.querySelectorAll("[loading]"), function (e) {
              return [e.id, e.getAttribute("loading")];
            })))
            """) as? String
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data((json ?? "null").utf8)) as? [String: String])
    }

    /// A content blocker's list that blocks every request to `localhost`.
    private func blockingLocalhost() async throws -> WKContentRuleList {
        let rules = #"[{"trigger": {"url-filter": "^http://localhost[:/]"}, "action": {"type": "block"}}]"#
        let store = try XCTUnwrap(WKContentRuleListStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("darni-reader-lazy-rules-\(UUID().uuidString)")))
        return try await withCheckedThrowingContinuation { continuation in
            store.compileContentRuleList(forIdentifier: "block-localhost", encodedContentRuleList: rules) { list, error in
                if let list { continuation.resume(returning: list) } else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
    }

    // MARK: Conditions 1, 2, 3 and 7: what is asked for, and from where

    /// The fixture's page: the browser's own lazy pictures in the article are asked for, once
    /// each, by the tab. Nothing else on the page is: no lazy picture outside the article, no
    /// `data-src` (or `data-lazy`, `data-srcset`, `data-original`) address, no frame, video,
    /// sound or background.
    func testOpeningTheReaderAsksThePageForItsLazyArticlePicturesAndForNothingElse() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: lazyArticle)
        // The control: the page itself had kept every one of them for later.
        XCTAssertEqual(lazyRequests(), [:], "the page had already asked for a lazy picture; the fixture does not test the reader")
        XCTAssertEqual(server.requests(for: Fixture.picturePath).count, 1)

        let session = try await center.open(tabID: tabID, url: url(lazyArticle), engine: engine, images: .loadedByPage,
                                            askingForLazyPictures: true) { _, _ in }
        let asked = Fixture.lazyAskedPaths + [Fixture.lazyOtherPath]
        XCTAssertEqual(center.lastLazyPictureLoad.asked, asked.count)
        XCTAssertEqual(center.lastLazyPictureLoad.leftWaiting, 0, "every picture arrived before the reader stopped waiting")
        for path in asked {
            let requests = server.requests(for: path)
            XCTAssertGreaterThanOrEqual(requests.count, 1, "\(path) was not asked for")
            // Condition 3: the request is the tab's own, with the page as its referrer and the page's cookie.
            let first = try XCTUnwrap(requests.first)
            XCTAssertEqual(first.headers["referer"].flatMap(URL.init(string:))?.host, "127.0.0.1", "\(path): \(first.headers)")
            if path != Fixture.lazyOtherPath { XCTAssertEqual(first.cookies["reader_tab"], "1", "\(path) did not come from the tab: \(first.headers)") }
        }
        for path in Fixture.lazyNeverPaths {
            XCTAssertEqual(server.requests(for: path).count, 0, "\(path) was asked for")
        }

        // The reader shows them: the page's first picture and the four it was asked to load.
        let article = session.article
        let body = ReaderHTML.fragment(for: article.body)
        XCTAssertEqual(article.imagesShown, 5, body)
        // (The srcset's picture is the candidate the page chose: the same path, perhaps with `?density=2`.)
        for path in Fixture.lazyAskedPaths {
            XCTAssertTrue(body.contains("<img src=\"\(url(path).absoluteString)"), "\(path) is not shown: \(body)")
        }
        XCTAssertTrue(body.contains("<img src=\"http://\(otherHost)\(Fixture.lazyOtherPath)\""), body)
        // The script loader's two images stay withheld, and the note says so.
        XCTAssertEqual(article.imagesWithheld, 2, body)
        XCTAssertEqual(ReaderHTML.imageNote(for: article), "2 pictures are not shown: the page had not loaded them.")
        XCTAssertFalse(body.contains("data-darni"), body)

        // The reader's own view then loads each shown picture once more, and still nothing else.
        try await wait("the reader's pictures") { asked.allSatisfy { self.server.requests(for: $0).count == 2 } }
        try await settle()
        for path in asked {
            let requests = server.requests(for: path)
            XCTAssertEqual(requests.count, 2, "\(path): once by the tab, once by the reader")
            XCTAssertNil(requests.last?.headers["cookie"], "the reader's own request carries no cookie")
            XCTAssertNil(requests.last?.headers["referer"])
        }
        for path in Fixture.lazyNeverPaths {
            XCTAssertEqual(server.requests(for: path).count, 0, "\(path) was asked for")
        }
    }

    // MARK: Condition 6: what is left in the page, and what a site can see

    /// The page is as it was: `loading` is `lazy` again (as the page wrote it), and no
    /// attribute of Darni's is in it. A site that watches its attributes sees `loading`
    /// change twice on each picture asked for, and nothing else.
    func testThePageIsLeftAsItWasAndASiteSeesOnlyTheLoadingAttributeChange() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: lazyArticle)
        let before = try await engine.webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
        let attributesBefore = try await loadingAttributes(of: engine)
        XCTAssertEqual(attributesBefore, ["lazy-src": "lazy", "lazy-srcset": "LAZY", "lazy-picture": "lazy", "lazy-other": "lazy",
                                          "native-data-src": "lazy", "lazy-frame": "lazy", "lazy-outside": "lazy"])
        let seenBefore = try await seen(by: engine)
        XCTAssertEqual(seenBefore, [])

        try await center.open(tabID: tabID, url: url(lazyArticle), engine: engine, images: .loadedByPage,
                              askingForLazyPictures: true) { _, _ in }
        let after = try await engine.webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
        XCTAssertEqual(before, after, "the page's document changed")
        let attributesAfter = try await loadingAttributes(of: engine)
        XCTAssertEqual(attributesAfter, attributesBefore)
        XCTAssertFalse(after?.contains("darni") ?? true, "something of Darni's is in the page")

        // The honest cost: the page can see that `loading` went to eager and back.
        let seenAfter = try await seen(by: engine)
        XCTAssertEqual(Set(seenAfter), [
            "lazy-src:loading:lazy>lazy", "lazy-src:loading:eager>lazy",
            "lazy-srcset:loading:LAZY>LAZY", "lazy-srcset:loading:eager>LAZY",
            "lazy-picture:loading:lazy>lazy", "lazy-picture:loading:eager>lazy",
            "lazy-other:loading:lazy>lazy", "lazy-other:loading:eager>lazy",
        ])
        XCTAssertEqual(seenAfter.count, 8, "\(seenAfter)")
        // Nothing of the scripts is in the page's own world, the list of pictures asked for least of all.
        let leaked = try await engine.webView.evaluateJavaScript(
            "typeof Readability + '/' + typeof \(ReaderScripts.lazyPicturesName) + '/' + typeof module") as? String
        XCTAssertEqual(leaked, "undefined/undefined/undefined")
        // And in the reader's own world the list is gone once the pictures have arrived.
        let kept = try await ReaderWebKitEvaluation.evaluate("typeof globalThis.\(ReaderScripts.lazyPicturesName)", in: engine.webView)
        XCTAssertEqual(kept, "undefined")
    }

    // MARK: Condition 5: only the person's own opening

    /// Asking whether a page is an article, and an opening that is not the person's own
    /// (`askingForLazyPictures` left out), leave the page's lazy pictures where they were.
    func testOnlyAnOpeningThatAsksLoadsThePagesLazyPictures() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: lazyArticle)
        await center.detect(tabID: tabID, url: url(lazyArticle), engine: engine, retryAfter: .zero)
        XCTAssertEqual(center.availability(for: tabID, url: url(lazyArticle)), .article)
        try await settle()
        XCTAssertEqual(lazyRequests(), [:], "asking whether the page is an article loaded a picture")
        let seenAfterDetection = try await seen(by: engine)
        XCTAssertEqual(seenAfterDetection, [])

        let session = try await center.open(tabID: tabID, url: url(lazyArticle), engine: engine, images: .loadedByPage) { _, _ in }
        XCTAssertEqual(center.lastLazyPictureLoad, .init())
        XCTAssertEqual(session.article.imagesShown, 1)
        XCTAssertEqual(session.article.imagesWithheld, 6)
        XCTAssertEqual(ReaderHTML.imageNote(for: session.article), "6 pictures are not shown: the page had not loaded them.")
        try await settle()
        XCTAssertEqual(lazyRequests(), [:], "an opening that did not ask loaded a picture")
        let seenAfterOpening = try await seen(by: engine)
        XCTAssertEqual(seenAfterOpening, [])
    }

    /// The rule the view model asks with: a reader that shows no pictures asks for none, and a sleeping page is not asked.
    func testOnlyAnAwakePageWhoseReaderShowsPicturesIsAsked() {
        XCTAssertTrue(ReaderLazyPictures.asksPage(images: .loadedByPage, pageIsAsleep: false))
        XCTAssertFalse(ReaderLazyPictures.asksPage(images: .loadedByPage, pageIsAsleep: true))
        XCTAssertFalse(ReaderLazyPictures.asksPage(images: .off, pageIsAsleep: false))
        XCTAssertFalse(ReaderLazyPictures.asksPage(images: .off, pageIsAsleep: true))
    }

    // MARK: Condition 7: a private window

    /// A private window's reader shows no pictures, so its page is asked for none: no
    /// request, and no change a site could see.
    func testAPrivateWindowsReaderAsksThePageForNoPictures() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: lazyArticle)
        let session = try await center.open(tabID: tabID, url: url(lazyArticle), engine: engine, images: .off,
                                            askingForLazyPictures: true) { _, _ in }
        XCTAssertEqual(center.lastLazyPictureLoad, .init())
        XCTAssertTrue(session.article.imagesOff)
        XCTAssertEqual(session.article.imagesShown, 0)
        try await settle(1.5)
        XCTAssertEqual(lazyRequests(), [:], "a private window's reader asked for a picture")
        XCTAssertEqual(server.requests(for: Fixture.picturePath).count, 1, "nor does its own view load the one the page had")
        let seenAfter = try await seen(by: engine)
        XCTAssertEqual(seenAfter, [])
    }

    // MARK: Condition 7: a blocked host stays blocked

    /// The tab's content blocker blocks the other host. Whatever the reader asks of the page,
    /// the request would be the tab's own, so the blocker has the last word: the server never
    /// hears of that picture, the reader does not wait for it and does not show it.
    /// (WebKit's blocker refuses a blocked lazy picture when the page loads, so here the reader
    /// finds it already failed and does not ask for it at all: 3 asked, not 4. Chromium with the
    /// host blocked over the DevTools protocol does the same (check-reader-engine.sh). Whether
    /// Darni's own blocker refuses it at load or when the reader asks is the self-test's to
    /// show; either way the request never leaves, which is what is checked there and here.)
    func testAPictureFromABlockedHostStaysBlocked() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: lazyArticle, rules: try await blockingLocalhost())
        let started = ContinuousClock.now
        let session = try await center.open(tabID: tabID, url: url(lazyArticle), engine: engine, images: .loadedByPage,
                                            askingForLazyPictures: true) { _, _ in }
        let took = ContinuousClock.now - started
        XCTAssertEqual(center.lastLazyPictureLoad.asked, 3)
        XCTAssertEqual(center.lastLazyPictureLoad.leftWaiting, 0, "a blocked picture is not waited for")
        XCTAssertLessThan(took, .seconds(2.5), "the reader waited out a blocked picture")
        let body = ReaderHTML.fragment(for: session.article.body)
        XCTAssertEqual(session.article.imagesShown, 4, body)
        XCTAssertEqual(session.article.imagesWithheld, 3, body)
        XCTAssertFalse(body.contains(Fixture.lazyOtherPath), body)
        try await wait("the reader's pictures") { Fixture.lazyAskedPaths.allSatisfy { self.server.requests(for: $0).count == 2 } }
        try await settle()
        XCTAssertEqual(server.requests(for: Fixture.lazyOtherPath).count, 0, "the blocked host was asked: by the tab or by the reader")
        // The control: with no blocker the same picture is asked for (the first test of this file).
    }

    // MARK: Condition 4: a cap and a wait

    /// An article with 45 lazy pictures: the first 40 are asked for, the last 5 are not.
    func testNoMoreThanFortyPicturesAreAskedFor() async throws {
        XCTAssertEqual(ReaderLazyPictures.maxAsked, 40)
        XCTAssertEqual(ReaderScripts.maxLazyPictures, 40)
        XCTAssertEqual(Fixture.lazyManyCount, 45)
        let center = ReaderCenter(defaults: defaults)
        let engine = try await engine(showing: Fixture.lazyManyPath, firstPicture: nil)
        XCTAssertEqual(lazyRequests(), [:])
        let session = try await center.open(tabID: tabID, url: url(Fixture.lazyManyPath), engine: engine, images: .loadedByPage,
                                            askingForLazyPictures: true) { _, _ in }
        XCTAssertEqual(center.lastLazyPictureLoad.asked, 40)
        XCTAssertEqual(session.article.imagesShown, 40)
        XCTAssertEqual(session.article.imagesWithheld, 5)
        XCTAssertEqual(ReaderHTML.imageNote(for: session.article), "5 pictures are not shown: the page had not loaded them.")
        try await wait("the reader's pictures") { self.lazyRequests().values.reduce(0, +) == 80 }
        try await settle()
        let requests = lazyRequests()
        for index in 0..<40 { XCTAssertEqual(requests[Fixture.lazyManyPicturePath(index)], 2, "picture \(index): the tab's request and the reader's") }
        for index in 40..<45 { XCTAssertNil(requests[Fixture.lazyManyPicturePath(index)], "picture \(index) is past the cap and was asked for") }
    }

    /// A page that never says its pictures arrived, and a page that says so at the second look.
    private final class ScriptedEngine: ReaderScriptEvaluating {
        var asked = 2
        /// What the page answers to each look; the last answer is given from then on.
        var waiting = [2]
        private(set) var sources: [String] = []
        private(set) var times: [ContinuousClock.Instant] = []
        /// Called before each answer (a test closes the tab from here).
        var onLook: ((Int) -> Void)?
        var article = ""

        var looks: [String] { sources.filter { $0.contains("{waiting:") } }

        @MainActor
        func evaluateReaderScript(_ source: String, timeoutMS: UInt32) async throws -> String {
            sources.append(source)
            times.append(.now)
            if source.contains("{waiting:") {
                let look = looks.count
                onLook?(look)
                return "{\"waiting\": \(waiting[min(look - 1, waiting.count - 1)])}"
            }
            if source.contains("{asked:") { return "{\"asked\": \(asked)}" }
            return article
        }
    }

    private static let scriptedArticle: String = {
        let text = String(repeating: "The lamp on Skerry rock was lit by hand for thirty-one winters. ", count: 6)
        let object: [String: Any] = ["ok": true, "title": "Skerry", "content": ["t": "div", "c": [["t": "p", "c": [text]]]], "loaded": []]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }()

    func testThePicturesAreWaitedForThreeSecondsAndNoLonger() async throws {
        XCTAssertEqual(ReaderScripts.lazyPictureWait, .seconds(3))
        let center = ReaderCenter(defaults: defaults)
        let engine = ScriptedEngine()
        engine.article = Self.scriptedArticle
        let started = ContinuousClock.now
        try await center.open(tabID: tabID, url: URL(string: "https://example.com/a")!, engine: engine, images: .loadedByPage,
                              askingForLazyPictures: true) { _, _ in }
        let took = ContinuousClock.now - started
        XCTAssertGreaterThanOrEqual(took, .seconds(3))
        XCTAssertLessThan(took, .seconds(4.5), "the reader waited \(took) for pictures that never arrived")
        XCTAssertEqual(center.lastLazyPictureLoad.asked, 2)
        XCTAssertEqual(center.lastLazyPictureLoad.leftWaiting, 2)
        // The last look tells the page's world to drop its list; the article is read after it, once.
        XCTAssertEqual(engine.looks.last, ReaderScripts.lazyPicturesWaiting(last: true))
        XCTAssertEqual(engine.looks.dropLast().allSatisfy { $0 == ReaderScripts.lazyPicturesWaiting(last: false) }, true)
        XCTAssertEqual(engine.sources.last, try ReaderScripts.extraction())
        XCTAssertEqual(engine.sources.filter { $0 == (try? ReaderScripts.extraction()) }.count, 1)
        XCTAssertEqual(engine.sources.first, try ReaderScripts.lazyPictures())
        XCTAssertTrue(center.isShowing(tabID), "the reader opens with what had loaded")
    }

    func testTheReaderOpensAsSoonAsThePicturesHaveArrived() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = ScriptedEngine()
        engine.article = Self.scriptedArticle
        engine.waiting = [1, 0]
        // While the page loads its pictures the reader is "opening": that is what dims and pulses the button.
        var openingDuringTheWait: [Bool] = []
        engine.onLook = { [tabID] _ in openingDuringTheWait.append(center.opening.contains(tabID) && !center.isShowing(tabID)) }
        let started = ContinuousClock.now
        try await center.open(tabID: tabID, url: URL(string: "https://example.com/a")!, engine: engine, images: .loadedByPage,
                              askingForLazyPictures: true) { _, _ in }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1.5))
        XCTAssertEqual(openingDuringTheWait, [true, true])
        XCTAssertTrue(center.opening.isEmpty)
        XCTAssertEqual(center.lastLazyPictureLoad, .init(asked: 2, leftWaiting: 0, looks: 2))
        XCTAssertEqual(engine.looks.count, 2)
    }

    /// A page with no lazy picture is not waited for at all: one question, then the article.
    func testAPageWithNothingToAskForIsNotWaitedFor() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = ScriptedEngine()
        engine.article = Self.scriptedArticle
        engine.asked = 0
        try await center.open(tabID: tabID, url: URL(string: "https://example.com/a")!, engine: engine, images: .loadedByPage,
                              askingForLazyPictures: true) { _, _ in }
        XCTAssertEqual(engine.sources.count, 2)
        XCTAssertEqual(engine.looks.count, 0)
        XCTAssertEqual(center.lastLazyPictureLoad, .init())
    }

    /// The tab is closed while its reader waits for pictures: no reader is opened over nothing.
    func testATabClosedDuringTheWaitGetsNoReader() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = ScriptedEngine()
        engine.article = Self.scriptedArticle
        engine.onLook = { [tabID] look in if look == 2 { center.forget(tabID: tabID) } }
        do {
            try await center.open(tabID: tabID, url: URL(string: "https://example.com/a")!, engine: engine, images: .loadedByPage,
                                  askingForLazyPictures: true) { _, _ in }
            XCTFail("a reader opened for a tab that was closed")
        } catch {
            XCTAssertEqual(error as? ReaderCenter.OpenError, .abandoned)
        }
        XCTAssertTrue(center.sessions.isEmpty)
        XCTAssertTrue(center.opening.isEmpty)
        XCTAssertFalse(engine.sources.contains { $0 == (try? ReaderScripts.extraction()) }, "the article was read for a tab that is gone")
    }

    /// The page goes somewhere else while its reader waits for pictures: the article of the
    /// page now shown is not read into a reader for the old address.
    func testAPageThatWentElsewhereDuringTheWaitGetsNoReader() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = ScriptedEngine()
        engine.article = Self.scriptedArticle
        let asked = URL(string: "https://example.com/a")!
        var shows = asked
        engine.onLook = { look in if look == 2 { shows = URL(string: "https://example.com/b")! } }
        do {
            try await center.open(tabID: tabID, url: asked, engine: engine, images: .loadedByPage,
                                  askingForLazyPictures: true, currentURL: { shows }) { _, _ in }
            XCTFail("a reader opened over another page")
        } catch {
            XCTAssertEqual(error as? ReaderCenter.OpenError, .abandoned)
        }
        XCTAssertTrue(center.sessions.isEmpty)
        XCTAssertTrue(center.opening.isEmpty)
        XCTAssertEqual(center.availability(for: tabID, url: asked), .unknown, "nothing was noted for the page that went")
        // A page that stays where it was is read as before.
        shows = asked
        engine.onLook = nil
        engine.waiting = [0]
        try await center.open(tabID: tabID, url: asked, engine: engine, images: .loadedByPage,
                              askingForLazyPictures: true, currentURL: { shows }) { _, _ in }
        XCTAssertTrue(center.isShowing(tabID))
    }

    /// A second asking while the first is on its way (⌥⌘R pressed twice) changes nothing and asks the page nothing more.
    func testASecondOpeningWhileTheFirstWaitsChangesNothing() async throws {
        let center = ReaderCenter(defaults: defaults)
        let engine = ScriptedEngine()
        engine.article = Self.scriptedArticle
        engine.waiting = [1, 1, 0]
        let url = URL(string: "https://example.com/a")!
        var second: Error?
        engine.onLook = { [tabID] look in
            guard look == 1 else { return }
            Task { @MainActor in
                do { try await center.open(tabID: tabID, url: url, engine: engine, images: .loadedByPage, askingForLazyPictures: true) { _, _ in } }
                catch { second = error }
            }
        }
        try await center.open(tabID: tabID, url: url, engine: engine, images: .loadedByPage, askingForLazyPictures: true) { _, _ in }
        try await wait("the second asking's answer") { second != nil }
        XCTAssertEqual(second as? ReaderCenter.OpenError, .alreadyOpening)
        XCTAssertEqual(engine.sources.filter { $0 == (try? ReaderScripts.lazyPictures()) }.count, 1, "the page was asked for its pictures twice")
        XCTAssertEqual(center.sessions.count, 1)
    }

    // MARK: The page's answers

    func testThePagesAnswersAreCountsFromNoneToTheCapAndAnythingElseIsNone() {
        XCTAssertEqual(ReaderLazyPictures.asked(json: #"{"asked": 3}"#), 3)
        XCTAssertEqual(ReaderLazyPictures.asked(json: #"{"asked": 40}"#), 40)
        XCTAssertEqual(ReaderLazyPictures.asked(json: #"{"asked": 100000}"#), 40, "more than the cap is the cap")
        XCTAssertEqual(ReaderLazyPictures.waiting(json: #"{"waiting": 2}"#), 2)
        for answer in [#"{"asked": 0}"#, #"{"asked": -4}"#, #"{"asked": 2.5}"#, #"{"asked": true}"#, #"{"asked": "3"}"#, #"{"asked": null}"#,
                       #"{"asked": [3]}"#, #"{"waiting": 3}"#, "{}", "[]", "3", "", "not json", #"{"asked": 1e400}"#] {
            XCTAssertEqual(ReaderLazyPictures.asked(json: answer), 0, answer)
        }
        for answer in [#"{"waiting": 0}"#, #"{"waiting": true}"#, #"{"asked": 3}"#, "{}", ""] {
            XCTAssertEqual(ReaderLazyPictures.waiting(json: answer), 0, answer)
        }
    }

    // MARK: Pages that have nothing to ask for

    /// An article with no lazy picture is not read twice: the script answers before it copies
    /// the page for Readability. (The copy is marked here by a changed script, in the reader's world.)
    func testAPageWithNoLazyPictureIsAnsweredWithoutReadingIt() async throws {
        server.route(Fixture.articlePath) { _ in .init(type: "text/html; charset=utf-8", body: Data(Fixture.articleHTML.utf8)) }
        let source = try ReaderScripts.lazyPictures()
            .replacingOccurrences(of: "document.cloneNode(true)", with: "(globalThis.darniTestCopied = true, document.cloneNode(true))")
        XCTAssertNotEqual(source, try ReaderScripts.lazyPictures())

        let plain = try await engine(showing: Fixture.articlePath)
        let answer = try await plain.evaluateReaderScript(source, timeoutMS: 5000)
        XCTAssertEqual(answer, #"{"asked":0}"#)
        let copiedPlain = try await plain.evaluateReaderScript("String(globalThis.darniTestCopied)", timeoutMS: 5000)
        XCTAssertEqual(copiedPlain, "undefined", "a page with nothing to ask for was copied and read")

        let lazy = try await engine(showing: lazyArticle)
        let asked = try await lazy.evaluateReaderScript(source, timeoutMS: 5000)
        XCTAssertEqual(asked, #"{"asked":4}"#)
        let copiedLazy = try await lazy.evaluateReaderScript("String(globalThis.darniTestCopied)", timeoutMS: 5000)
        XCTAssertEqual(copiedLazy, "true")
    }
}
