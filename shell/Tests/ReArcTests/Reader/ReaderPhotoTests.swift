import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The reader's photo and hidden-text rules (`ReaderScripts.reading`) end to
/// end with no window: pages modelled on real sites (`ReaderPhotoFixture`) from
/// a loopback server, laid out in a web view 1200 points wide, the real
/// scripts, the real sanitiser.
///
/// Each page is first shown to be one Readability alone gets wrong (the
/// "before"), so the test fails if the page stops modelling the fault.
@MainActor
final class ReaderPhotoTests: XCTestCase {
    private typealias Fixture = ReaderPhotoFixture
    private var server: WebKitFixtureServer!
    private var defaults: UserDefaults!
    private var defaultsName = ""
    private let tabID = UUID()

    override func setUp() async throws {
        server = try WebKitFixtureServer()
        for path in Fixture.pages + Fixture.allPictures {
            server.route(path) { request in
                guard let found = Fixture.response(forPath: request.path) else { return .init(status: 404) }
                return .init(type: found.type, body: found.body)
            }
        }
        defaultsName = "darni-reader-photo-tests-\(UUID().uuidString)"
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

    private func url(_ path: String) -> String { server.url(path).absoluteString }

    /// An engine showing `path`, laid out as in a window, once the pictures in `loaded` have loaded in the page.
    private func engine(showing path: String, loaded: [String]) async throws -> WKEngine {
        let engine = WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true))
        engine.webView.frame = NSRect(x: 0, y: 0, width: 1200, height: 900)
        engine.load(server.url(path))
        try await wait("\(path) to load") { !engine.isLoading && !engine.webView.isLoading && engine.webView.url == self.server.url(path) }
        let wanted = loaded.map { "\"\(url($0))\"" }.joined(separator: ",")
        let script = """
        (function () { var wanted = [\(wanted)], have = Array.prototype.filter.call(document.images, function (i) {
          return i.complete && i.naturalWidth > 1; }).map(function (i) { return i.currentSrc; });
          return wanted.every(function (w) { return have.indexOf(w) >= 0; }); })()
        """
        var ready = false
        for _ in 0..<500 where !ready {
            ready = try await engine.webView.evaluateJavaScript(script) as? Bool ?? false
            if !ready { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertTrue(ready, "the page never showed \(loaded) (asked for: \(server.contentRequests))")
        return engine
    }

    /// The pictures in Readability's own reading of the page, with none put back: the "before".
    private func picturesReadabilityKeeps(in engine: WKEngine) async throws -> (pictures: [String], text: String) {
        let readability = try ReaderScripts.vendored(ReaderScripts.readabilityFile, sha256: ReaderScripts.readabilitySHA256)
        let json = try await ReaderWebKitEvaluation.evaluate("""
            (function () { var module;
            \(readability)
            var article = new Readability(document.cloneNode(true), {serializer: function (e) { return e; }}).parse();
            if (!article) return JSON.stringify({pictures: [], text: ""});
            return JSON.stringify({pictures: Array.prototype.map.call(article.content.getElementsByTagName("img"), function (i) {
              return i.getAttribute("src"); }), text: article.content.textContent});
            })()
            """, in: engine.webView)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return (object["pictures"] as? [String] ?? [], object["text"] as? String ?? "")
    }

    private func open(_ path: String, in engine: WKEngine, images: ReaderImageMode = .loadedByPage) async throws -> (article: ReaderArticle, body: String) {
        let center = ReaderCenter(defaults: defaults)
        let session = try await center.open(tabID: tabID, url: server.url(path), engine: engine, images: images) { _, _ in }
        center.close(tabID: tabID)
        return (session.article, ReaderHTML.fragment(for: session.article.body))
    }

    /// Where each of `parts` first is in `body`, in the order given; fails when one is missing or out of order.
    private func assertInOrder(_ parts: [String], in body: String, file: StaticString = #filePath, line: UInt = #line) {
        var from = body.startIndex
        for part in parts {
            guard let found = body.range(of: part, range: from..<body.endIndex) else {
                return XCTFail("\"\(part)\" is missing or out of order in \(body)", file: file, line: line)
            }
            from = found.upperBound
        }
    }

    private func image(_ picture: String, alt: String) -> String { "<img src=\"\(url(picture))\" alt=\"\(alt)\"" }

    // MARK: A lead photo beside the article's block

    /// Hakai's features: the lead photo is a bare <img> under <main>, beside the <article>, and
    /// its caption is the block after it. Readability takes the caption (it has text) and
    /// leaves the photo: the reader showed a caption with no picture.
    func testALeadPhotoBesideTheArticleIsShownAboveItsCaption() async throws {
        let engine = try await engine(showing: Fixture.leadBesidePath, loaded: [Fixture.leadPicture, Fixture.streamPicture])
        let before = try await picturesReadabilityKeeps(in: engine)
        XCTAssertFalse(before.pictures.contains { $0.contains(Fixture.leadPicture) }, "the page no longer models the fault: \(before.pictures)")
        XCTAssertTrue(before.text.contains(Fixture.leadCaption), "the page no longer models the fault: the caption is not kept")

        let reader = try await open(Fixture.leadBesidePath, in: engine)
        XCTAssertEqual(reader.article.imagesShown, 2, reader.body)
        XCTAssertEqual(reader.article.imagesWithheld, 0, reader.body)
        XCTAssertNil(ReaderHTML.imageNote(for: reader.article))
        XCTAssertTrue(reader.body.hasPrefix("<figure>\(image(Fixture.leadPicture, alt: "The mill from the sea wall"))"), reader.body)
        assertInOrder([image(Fixture.leadPicture, alt: "The mill from the sea wall"), Fixture.leadCaption, String(Fixture.text[0].prefix(40)),
                       image(Fixture.streamPicture, alt: "The mill race"), String(Fixture.text[4].prefix(40))], in: reader.body)
        // The site's logo and the next story's picture are not the article's.
        XCTAssertFalse(reader.body.contains(Fixture.logoPicture), reader.body)
        XCTAssertFalse(reader.body.contains(Fixture.relatedPicture), reader.body)
        XCTAssertFalse(reader.body.contains("Another story"), reader.body)
        XCTAssertFalse(reader.body.contains("data-darni"), reader.body)
    }

    /// In a private window or a container the reader shows no picture: the lead is counted
    /// with the rest, and the reader's note says so.
    func testALeadPhotoTheReaderMayNotShowIsCounted() async throws {
        let engine = try await engine(showing: Fixture.leadBesidePath, loaded: [Fixture.leadPicture, Fixture.streamPicture])
        let reader = try await open(Fixture.leadBesidePath, in: engine, images: .off)
        XCTAssertEqual(reader.article.imagesShown, 0)
        XCTAssertEqual(reader.article.imagesWithheld, 2, reader.body)
        XCTAssertFalse(reader.body.contains("<img"), reader.body)
        XCTAssertEqual(ReaderHTML.imageNote(for: reader.article), "Pictures are not shown in the reader in private windows and containers.")
    }

    // MARK: Wide figures between the text columns

    /// Medium ("Flight to Survive"): the text is in narrow columns and each wide photo is in a
    /// wrapper of its own between two of them. A wrapper with no text has no score, so
    /// Readability left the first two photos out; the photo inside a column it kept.
    func testWideFiguresBetweenTheTextColumnsAreShownInTheirPlaces() async throws {
        let engine = try await engine(showing: Fixture.wideFiguresPath,
                                      loaded: [Fixture.firstWidePicture, Fixture.secondWidePicture, Fixture.insetPicture])
        let before = try await picturesReadabilityKeeps(in: engine)
        for wide in [Fixture.firstWidePicture, Fixture.secondWidePicture, Fixture.lazyWidePicture] {
            XCTAssertFalse(before.pictures.contains { $0.contains(wide) }, "the page no longer models the fault: \(before.pictures)")
        }
        XCTAssertTrue(before.pictures.contains { $0.contains(Fixture.insetPicture) }, "the page no longer models the site: \(before.pictures)")

        let reader = try await open(Fixture.wideFiguresPath, in: engine)
        let captions = Fixture.wideCaptions
        assertInOrder([image(Fixture.firstWidePicture, alt: "The pond gates"), "<figcaption>\(captions[0])</figcaption>", String(Fixture.text[0].prefix(40)),
                       image(Fixture.secondWidePicture, alt: "The mended wheel"), "<figcaption>\(captions[1])</figcaption>",
                       String(Fixture.text[1].prefix(40)), String(Fixture.text[2].prefix(40)),
                       image(Fixture.insetPicture, alt: "The tide table"), "<figcaption>\(captions[2])</figcaption>", String(Fixture.text[3].prefix(40)),
                       "<figcaption>\(captions[3])</figcaption>", String(Fixture.text[4].prefix(40))], in: reader.body)
        for picture in [Fixture.firstWidePicture, Fixture.secondWidePicture, Fixture.insetPicture] {
            XCTAssertEqual(reader.body.components(separatedBy: url(picture)).count - 1, 1, "\(picture) is shown once: \(reader.body)")
        }
        // The last wide photo is far down the page, which had not loaded it: not shown, and said so.
        XCTAssertFalse(reader.body.contains(Fixture.lazyWidePicture), reader.body)
        XCTAssertGreaterThanOrEqual(reader.article.imagesShown, 3, reader.body)
        XCTAssertEqual(reader.article.imagesWithheld, 1, reader.body)
        XCTAssertEqual(ReaderHTML.imageNote(for: reader.article), "1 picture is not shown: the page had not loaded it.")
        XCTAssertEqual(server.requests(for: Fixture.lazyWidePicture).count, 0, "a picture the page had not loaded was asked for")
        XCTAssertFalse(reader.body.contains("data-darni"), reader.body)
    }

    /// Medium's zoom control carries "Press enter or click to view image in full size" for
    /// screen readers, clipped to nothing on the page. It was printed above each photo.
    func testAZoomControlsLabelForScreenReadersIsNotReaderText() async throws {
        let engine = try await engine(showing: Fixture.wideFiguresPath,
                                      loaded: [Fixture.firstWidePicture, Fixture.secondWidePicture, Fixture.insetPicture])
        let before = try await picturesReadabilityKeeps(in: engine)
        XCTAssertTrue(before.text.contains(Fixture.zoomLabel), "the page no longer models the fault")

        let reader = try await open(Fixture.wideFiguresPath, in: engine)
        XCTAssertFalse(reader.body.contains("Press enter"), reader.body)
        XCTAssertFalse(reader.body.contains("full size"), reader.body)
        // Not at the cost of the figures it sat in.
        for caption in Fixture.wideCaptions { XCTAssertTrue(reader.body.contains(caption), "\(caption) in \(reader.body)") }
    }

    /// The person's own opening of the reader asks the page for the article's lazy pictures
    /// (`ReaderScripts.lazyPicturesSource`): a photo that is put back is the article's, so its
    /// lazy picture is asked for with the rest, by the tab, and then shown.
    func testOpeningTheReaderAsksThePageForAPutBackPhotosLazyPicture() async throws {
        let engine = try await engine(showing: Fixture.wideFiguresPath,
                                      loaded: [Fixture.firstWidePicture, Fixture.secondWidePicture, Fixture.insetPicture, Fixture.avatarPicture])
        XCTAssertEqual(server.requests(for: Fixture.lazyWidePicture).count, 0, "the page had already asked for its lazy picture; the fixture does not test the reader")
        let center = ReaderCenter(defaults: defaults)
        let session = try await center.open(tabID: tabID, url: server.url(Fixture.wideFiguresPath), engine: engine, images: .loadedByPage,
                                            askingForLazyPictures: true) { _, _ in }
        XCTAssertEqual(center.lastLazyPictureLoad.asked, 1)
        XCTAssertEqual(center.lastLazyPictureLoad.leftWaiting, 0, "the picture arrived before the reader stopped waiting")
        let first = try XCTUnwrap(server.requests(for: Fixture.lazyWidePicture).first, "the lazy picture was not asked for")
        XCTAssertEqual(first.headers["referer"].flatMap(URL.init(string:))?.host, "127.0.0.1", "the request is the tab's own: \(first.headers)")
        let body = ReaderHTML.fragment(for: session.article.body)
        assertInOrder([String(Fixture.text[3].prefix(40)), image(Fixture.lazyWidePicture, alt: "Bags of flour"),
                       "<figcaption>\(Fixture.wideCaptions[3])</figcaption>", String(Fixture.text[4].prefix(40))], in: body)
        XCTAssertEqual(session.article.imagesWithheld, 0, body)
        XCTAssertNil(ReaderHTML.imageNote(for: session.article))
        // The page is as it was: `loading` is what the page wrote, and nothing of Darni's is in it.
        let page = try await engine.webView.evaluateJavaScript("document.documentElement.outerHTML") as? String ?? ""
        XCTAssertFalse(page.contains("darni"), "something of Darni's is in the page")
        XCTAssertFalse(page.contains("loading=\"eager\" role=\"presentation\" src=\"\(Fixture.lazyWidePicture)\""), "the lazy picture's loading attribute was left changed")
    }

    // MARK: A figure whose class name looks like a banner's

    /// NASA's image articles: the photo is in `figure.hds-cover-wrapper`, and "cover-wrap" is in
    /// Readability's list of class names that are not content. The article is that photo.
    func testAFigureWhoseClassLooksLikeABannersIsShownBeforeItsText() async throws {
        let engine = try await engine(showing: Fixture.bannerClassPath, loaded: [Fixture.coverPicture])
        let before = try await picturesReadabilityKeeps(in: engine)
        XCTAssertFalse(before.pictures.contains { $0.contains(Fixture.coverPicture) }, "the page no longer models the fault: \(before.pictures)")

        let reader = try await open(Fixture.bannerClassPath, in: engine)
        assertInOrder([image(Fixture.coverPicture, alt: "The mill and its pond, seen from above"), String(Fixture.text[0].prefix(40)),
                       String(Fixture.text[1].prefix(40)), "Image credit"], in: reader.body)
        XCTAssertEqual(reader.body.components(separatedBy: url(Fixture.coverPicture)).count - 1, 1, reader.body)
        XCTAssertEqual(reader.article.imagesWithheld, 0, reader.body)
        // The link around the photo is to the picture file: it stays a link, and the file is not fetched.
        XCTAssertTrue(reader.body.contains("<a href=\"\(url(Fixture.coverFullPicture))\""), reader.body)
        XCTAssertEqual(server.requests(for: Fixture.coverFullPicture).count, 0)
    }

    // MARK: What is not the article's

    /// A large picture is put back only as the article's own: not the menu's, not a card for
    /// another page, not an aside's, not one kept from sight, not one after the article's end,
    /// not a lead the page neither holds with the article nor names, and nothing small.
    func testLargePicturesThatAreNotTheArticlesStayOut() async throws {
        let engine = try await engine(showing: Fixture.notTheArticlesPath, loaded: Fixture.notMinePictures)
        let reader = try await open(Fixture.notTheArticlesPath, in: engine)
        XCTAssertFalse(reader.body.contains("<img"), reader.body)
        XCTAssertEqual(reader.article.imagesShown, 0)
        for picture in Fixture.notMinePictures { XCTAssertFalse(reader.body.contains(picture), "\(picture) in \(reader.body)") }
        for text in ["Read next", "A promotion", "In the menu"] { XCTAssertFalse(reader.body.contains(text), "\(text) in \(reader.body)") }
        assertInOrder(Fixture.text.map { String($0.prefix(40)) }, in: reader.body)
        // None of them is the article's, so none is counted as a picture the reader held back.
        XCTAssertEqual(reader.article.imagesWithheld, 0, reader.body)
    }

    /// A lead straight under <body> shares no block with the article, but the page names it
    /// as its own picture (`og:image`, the same file in another size).
    func testALeadThePageNamesAsItsPictureIsShown() async throws {
        let engine = try await engine(showing: Fixture.declaredLeadPath, loaded: [Fixture.heroPicture])
        let before = try await picturesReadabilityKeeps(in: engine)
        XCTAssertEqual(before.pictures, [], "the page no longer models the fault")

        let reader = try await open(Fixture.declaredLeadPath, in: engine)
        XCTAssertTrue(reader.body.hasPrefix("<figure>\(image(Fixture.heroPicture, alt: "The mill at dusk"))"), reader.body)
        XCTAssertEqual(reader.article.imagesShown, 1)
        XCTAssertEqual(reader.article.imagesWithheld, 0)
    }

    // MARK: Text for screen readers alone

    /// Each way a page keeps a label for screen readers alone (clipped by `clip` or
    /// `clip-path`, one pixel large, far off the page's left or top): none is reader text.
    /// Text the page shows stays, and so does text folded away with `display: none`.
    func testTextKeptForScreenReadersAloneIsNotReaderText() async throws {
        let engine = try await engine(showing: Fixture.screenReaderTextPath, loaded: [])
        let before = try await picturesReadabilityKeeps(in: engine)
        for label in Fixture.screenReaderLabels { XCTAssertTrue(before.text.contains(label), "the page no longer models the fault: \(label)") }

        let reader = try await open(Fixture.screenReaderTextPath, in: engine)
        for label in Fixture.screenReaderLabels + ["label", "opens in new tab"] {
            XCTAssertFalse(reader.body.contains(label), "\(label) in \(reader.body)")
        }
        for marker in Fixture.seenMarkers { XCTAssertTrue(reader.body.contains(marker), "\(marker) in \(reader.body)") }
        assertInOrder(Fixture.text.map { String($0.prefix(40)) }, in: reader.body)
        // The link whose label was removed is still a link, with its own words.
        XCTAssertTrue(reader.body.contains(">the ledgers</a>"), reader.body)
    }

    // MARK: Headings for the outline, the site's name in the title, the headline twice

    /// Readability's own reading of the page with nothing done around it: its title, and the headings it keeps.
    private func whatReadabilityKeeps(in engine: WKEngine) async throws -> (title: String, headings: [String]) {
        let readability = try ReaderScripts.vendored(ReaderScripts.readabilityFile, sha256: ReaderScripts.readabilitySHA256)
        let json = try await ReaderWebKitEvaluation.evaluate("""
            (function () { var module;
            \(readability)
            var article = new Readability(document.cloneNode(true), {serializer: function (e) { return e; }}).parse();
            if (!article) return JSON.stringify({title: "", headings: []});
            return JSON.stringify({title: article.title || "", headings: Array.prototype.map.call(
              article.content.querySelectorAll("h1, h2, h3, h4, h5, h6, [role=heading]"), function (h) { return h.textContent.trim(); })});
            })()
            """, in: engine.webView)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return (object["title"] as? String ?? "", object["headings"] as? [String] ?? [])
    }

    /// A magazine's feature (Hakai, 1615 clips): the reader printed "Authored by" and "Article
    /// body copy" as headings, its title ended "| Hakai Magazine", and the headline came a
    /// second time under the lead photo's caption.
    func testHeadingsThePageHidesTheSitesNameAndTheSecondHeadlineAreLeftOut() async throws {
        let engine = try await engine(showing: Fixture.outlineHeadingsPath, loaded: [Fixture.leadPicture])
        let before = try await whatReadabilityKeeps(in: engine)
        XCTAssertEqual(before.title, "\(Fixture.title) | \(Fixture.site)", "the page no longer models the fault")
        for heading in ["Authored by", "Article body copy", Fixture.title] {
            XCTAssertTrue(before.headings.contains(heading), "the page no longer models the fault: \(heading) is not in \(before.headings)")
        }

        let reader = try await open(Fixture.outlineHeadingsPath, in: engine)
        XCTAssertEqual(reader.article.title, Fixture.title, "the site's name is said once, above the title")
        XCTAssertEqual(reader.article.siteName, Fixture.site)
        for heading in Fixture.unseenHeadings { XCTAssertFalse(reader.body.contains(heading), "\(heading) in \(reader.body)") }
        for heading in Fixture.seenHeadings { XCTAssertTrue(reader.body.contains(heading), "\(heading) is not in \(reader.body)") }
        XCTAssertTrue(reader.body.contains("<h2>The last miller</h2>"), reader.body)
        XCTAssertTrue(reader.body.contains("folded-away-text"), reader.body)
        // The headline is the reader's own header: the article starts with its photo, caption and deck.
        XCTAssertFalse(reader.body.contains(">\(Fixture.title)<"), "the headline is said again in \(reader.body)")
        XCTAssertTrue(reader.body.hasPrefix("<figure>\(image(Fixture.leadPicture, alt: "The mill from the sea wall"))"), reader.body)
        assertInOrder([Fixture.leadCaption, "A mill that keeps the sea", "by A. Tidewater", String(Fixture.text[0].prefix(40)), "The last miller",
                       String(Fixture.text[2].prefix(40)), String(Fixture.text[4].prefix(40))], in: reader.body)
        XCTAssertEqual(reader.article.imagesShown, 1)
        XCTAssertFalse(reader.body.contains("data-darni"), reader.body)
        // The whole page, as the reader writes it, names the site once and the headline once.
        let page = ReaderHTML.document(for: reader.article, appearance: ReaderAppearance())
        XCTAssertEqual(page.components(separatedBy: "<h1>").count - 1, 1)
        XCTAssertTrue(page.contains("<h1>\(Fixture.title)</h1>"), "the reader's own header")
        XCTAssertFalse(page.contains("| \(Fixture.site)"))
    }

    // MARK: The page is only read

    /// Putting photos back reads the page (its tree, its styles, its layout) and changes
    /// nothing in it: the page's own observer sees no change, and nothing new is asked for.
    func testReadingThePageChangesNothingInIt() async throws {
        let engine = try await engine(showing: Fixture.wideFiguresPath,
                                      loaded: [Fixture.firstWidePicture, Fixture.secondWidePicture, Fixture.insetPicture])
        _ = try await engine.webView.evaluateJavaScript("""
            window.seen = [];
            new MutationObserver(function (records) { records.forEach(function (r) { window.seen.push(r.type + ":" + r.target.nodeName); }); })
              .observe(document, {attributes: true, childList: true, characterData: true, subtree: true});
            true
            """)
        let asked = server.contentRequests
        _ = try await open(Fixture.wideFiguresPath, in: engine)
        try await Task.sleep(nanoseconds: 300_000_000)
        let seen = try await engine.webView.evaluateJavaScript("JSON.stringify(window.seen)") as? String
        XCTAssertEqual(seen, "[]")
        // The reader's own page asks for the pictures it shows; the tab's page asks for nothing more.
        let later = server.contentRequests.dropFirst(asked.count)
        XCTAssertFalse(later.contains(Fixture.lazyWidePicture), "\(Array(later))")
    }
}
