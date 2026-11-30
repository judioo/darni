import XCTest
@testable import ReArc
@testable import SidebarModel

/// The two ends of scripts/check-reader-engine.sh, which runs the reader's
/// page scripts in a real Chromium with nothing on screen, and the far end of
/// scripts/probe-reader-live.sh, which does it on live pages. All three tests
/// are skipped in an ordinary `swift test`.
final class ReaderEngineAnswerTests: XCTestCase {
    /// Writes the real scripts and the fixture pages for the engine check to serve and run.
    func testWriteTheScriptsAndFixturesForTheEngineCheck() throws {
        guard let path = ProcessInfo.processInfo.environment["DARNI_READER_DUMP_DIR"] else {
            throw XCTSkip("only for scripts/check-reader-engine.sh")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(try ReaderScripts.detection().utf8).write(to: directory.appendingPathComponent("detection.js"))
        try Data(try ReaderScripts.extraction().utf8).write(to: directory.appendingPathComponent("extraction.js"))
        try Data(SelfTestReaderFixture.articleHTML.utf8).write(to: directory.appendingPathComponent("article.html"))
        try Data(SelfTestReaderFixture.plainHTML.utf8).write(to: directory.appendingPathComponent("plain.html"))
        try Data(SelfTestReaderFixture.hostileHTML.utf8).write(to: directory.appendingPathComponent("hostile.html"))
        try SelfTestReaderFixture.picturePNG.write(to: directory.appendingPathComponent("picture.png"))
        try Data(SelfTestReaderFixture.pictureArticleHTML.utf8).write(to: directory.appendingPathComponent("picture-article.html"))
        // The page's own lazy pictures: the three scripts, the two articles, and what each may ask for.
        try Data(try ReaderScripts.lazyPictures().utf8).write(to: directory.appendingPathComponent("lazy-pictures.js"))
        try Data(ReaderScripts.lazyPicturesWaiting(last: false).utf8).write(to: directory.appendingPathComponent("lazy-waiting.js"))
        try Data(ReaderScripts.lazyPicturesWaiting(last: true).utf8).write(to: directory.appendingPathComponent("lazy-waiting-last.js"))
        try Data(SelfTestReaderFixture.lazyArticleHTML(otherHost: Self.otherHostPlaceholder).utf8)
            .write(to: directory.appendingPathComponent("lazy-article.html"))
        try Data(SelfTestReaderFixture.lazyManyHTML.utf8).write(to: directory.appendingPathComponent("lazy-many.html"))
        let facts: [String: Any] = [
            "asked": SelfTestReaderFixture.lazyAskedPaths, "other": SelfTestReaderFixture.lazyOtherPath,
            "never": SelfTestReaderFixture.lazyNeverPaths, "otherHostPlaceholder": Self.otherHostPlaceholder,
            "manyCount": SelfTestReaderFixture.lazyManyCount, "cap": ReaderScripts.maxLazyPictures,
            "many": (0..<SelfTestReaderFixture.lazyManyCount).map(SelfTestReaderFixture.lazyManyPicturePath),
            "name": ReaderScripts.lazyPicturesName,
            "waitMS": Int(ReaderScripts.lazyPictureWait.components.seconds) * 1000,
        ]
        try JSONSerialization.data(withJSONObject: facts).write(to: directory.appendingPathComponent("lazy.json"))
        // The photo pages (`ReaderPhotoFixture`), under their own paths: photos/<path>.
        let photos = directory.appendingPathComponent("photos", isDirectory: true)
        for path in ReaderPhotoFixture.pages + ReaderPhotoFixture.allPictures {
            let file = photos.appendingPathComponent(String(path.dropFirst()))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(ReaderPhotoFixture.response(forPath: path)).body.write(to: file)
        }
    }

    /// The far end of scripts/probe-reader-live.sh: for each live page it opened, what the reader
    /// shows of it before and after the page was asked for its lazy pictures. It asserts nothing
    /// about the sites (they change by the hour); a page whose answer is no article says so.
    func testPrintWhatTheReaderShowsOfLivePages() throws {
        guard let path = ProcessInfo.processInfo.environment["DARNI_READER_LIVE_ANSWERS"] else {
            throw XCTSkip("only for scripts/probe-reader-live.sh")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        func shown(_ file: URL) throws -> (url: URL, text: String) {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String])
            let url = try XCTUnwrap(URL(string: try XCTUnwrap(object["url"])))
            guard let article = try? ReaderExtraction.article(json: try XCTUnwrap(object["answer"]), pageURL: url, images: .loadedByPage) else {
                return (url, "no article")
            }
            return (url, "\(article.imagesShown) shown, \(article.imagesWithheld) not shown")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: path).filter { $0.hasSuffix("-before.json") }.sorted()
        XCTAssertFalse(names.isEmpty, "no page was opened")
        for name in names {
            let before = try shown(directory.appendingPathComponent(name))
            let after = try shown(directory.appendingPathComponent(name.replacingOccurrences(of: "-before.json", with: "-after.json")))
            print("reader: \(before.url.absoluteString)\nreader:   pictures before: \(before.text); after: \(after.text)")
        }
    }

    /// Stands in the dumped lazy article for the other host; the engine check writes `localhost:<port>` there.
    static let otherHostPlaceholder = "OTHER-HOST.invalid:1"

    /// What Chromium answered goes through the same checks as any answer, and gives the same reader.
    func testAnswersFromTheEngineGiveTheSameReader() throws {
        guard let path = ProcessInfo.processInfo.environment["DARNI_READER_ENGINE_ANSWERS"] else {
            throw XCTSkip("only for scripts/check-reader-engine.sh")
        }
        func answer(_ name: String) throws -> (url: URL, json: String) {
            let data = try Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(name))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
            return (try XCTUnwrap(URL(string: try XCTUnwrap(object["url"]))), try XCTUnwrap(object["answer"]))
        }
        let good = try answer("article.json")
        let article = try ReaderExtraction.article(json: good.json, pageURL: good.url, images: .loadedByPage)
        XCTAssertEqual(article.title, SelfTestReaderFixture.articleTitle)
        XCTAssertEqual(article.byline, SelfTestReaderFixture.articleByline)
        XCTAssertEqual(article.siteName, SelfTestReaderFixture.articleSite)
        XCTAssertEqual(article.readingMinutes, 2)
        XCTAssertEqual(article.imagesShown, 1)
        XCTAssertEqual(article.imagesWithheld, 0)
        let body = ReaderHTML.fragment(for: article.body)
        let origin = "\(good.url.scheme!)://\(good.url.host!):\(good.url.port!)"
        for expected in ["<h2>The inspector</h2>", "<blockquote><p>A light that is noticed has usually failed.</p></blockquote>",
                         "<li>Wicks trimmed at dusk</li>", "<th>Nights of fog</th>", "<td>42</td>", "<code>wind: W light\nvisibility: good</code>",
                         "<img src=\"\(origin)\(SelfTestReaderFixture.picturePath)\" alt=\"The lamp room\" width=\"16\" height=\"16\"",
                         "<a href=\"\(origin)\(SelfTestReaderFixture.plainPath)\" rel=\"noreferrer noopener\">the archive</a>"] {
            XCTAssertTrue(body.contains(expected), "missing \(expected) in \(body)")
        }
        XCTAssertFalse(body.contains("Copyright"))

        let bad = try answer("hostile.json")
        let hostile = try ReaderExtraction.article(json: bad.json, pageURL: bad.url, images: .loadedByPage)
        let written = ReaderHTML.fragment(for: hostile.body)
        XCTAssertTrue(written.contains(SelfTestReaderFixture.hostileMarker))
        XCTAssertTrue(written.contains("a javascript link"))
        for forbidden in ["<script", "onerror", "onclick", "onload", "javascript:", "srcset", "<svg", "<iframe", "<form", "<style", "beacon", "="] {
            XCTAssertFalse(written.contains(forbidden), "the article as written has \(forbidden): \(written)")
        }
        for node in hostile.body {
            node.forEachElement { element in
                XCTAssertNil(element.href, "a link of the hostile page came across")
                XCTAssertNil(element.src, "a picture of the hostile page came across")
            }
        }
        XCTAssertFalse(ReaderHTML.document(for: hostile, appearance: ReaderAppearance()).contains("<script"))

        // A <picture>: Chromium's currentSrc (the source it showed) is the reader's picture.
        let framed = try answer("picture.json")
        let pictured = try ReaderExtraction.article(json: framed.json, pageURL: framed.url, images: .loadedByPage)
        XCTAssertEqual(pictured.imagesShown, 1)
        XCTAssertEqual(pictured.imagesWithheld, 0)
        let pictureBody = ReaderHTML.fragment(for: pictured.body)
        XCTAssertTrue(pictureBody.contains("<img src=\"\(origin)\(SelfTestReaderFixture.pictureShownPath)"), pictureBody)
        for forbidden in ["srcset", "<source", "<picture", SelfTestReaderFixture.pictureUnusedSourcePath, SelfTestReaderFixture.pictureFallbackPath] {
            XCTAssertFalse(pictureBody.contains(forbidden), "\(forbidden) in \(pictureBody)")
        }

        // The lazy article. Before the page was asked: only the picture it had loaded.
        let lazyBefore = try answer("lazy-before.json")
        let before = try ReaderExtraction.article(json: lazyBefore.json, pageURL: lazyBefore.url, images: .loadedByPage)
        XCTAssertEqual(before.imagesShown, 1)
        XCTAssertEqual(before.imagesWithheld, 6)
        // After Chromium loaded the article's own lazy pictures: those four more, and the script loader's two still withheld.
        let lazyAfter = try answer("lazy-after.json")
        let after = try ReaderExtraction.article(json: lazyAfter.json, pageURL: lazyAfter.url, images: .loadedByPage)
        let afterBody = ReaderHTML.fragment(for: after.body)
        XCTAssertEqual(after.imagesShown, 5, afterBody)
        XCTAssertEqual(after.imagesWithheld, 2, afterBody)
        for path in SelfTestReaderFixture.lazyAskedPaths + [SelfTestReaderFixture.lazyOtherPath] {
            XCTAssertTrue(afterBody.contains(path), "\(path) is not shown: \(afterBody)")
        }
        for path in SelfTestReaderFixture.lazyNeverPaths + ["data-darni", "loading"] {
            XCTAssertFalse(afterBody.contains(path), "\(path) in \(afterBody)")
        }
        // With the other host blocked: its picture stays withheld.
        let lazyBlocked = try answer("lazy-blocked.json")
        let blocked = try ReaderExtraction.article(json: lazyBlocked.json, pageURL: lazyBlocked.url, images: .loadedByPage)
        XCTAssertEqual(blocked.imagesShown, 4)
        XCTAssertEqual(blocked.imagesWithheld, 3)
        XCTAssertFalse(ReaderHTML.fragment(for: blocked.body).contains(SelfTestReaderFixture.lazyOtherPath))
        // A private window's reader shows none of them, whatever the page had loaded.
        let off = try ReaderExtraction.article(json: lazyAfter.json, pageURL: lazyAfter.url, images: .off)
        XCTAssertEqual(off.imagesShown, 0)
        XCTAssertFalse(ReaderHTML.fragment(for: off.body).contains("<img"))
        // More pictures than one opening asks for: the cap's worth are shown.
        let lazyMany = try answer("lazy-many.json")
        let many = try ReaderExtraction.article(json: lazyMany.json, pageURL: lazyMany.url, images: .loadedByPage)
        XCTAssertEqual(many.imagesShown, ReaderScripts.maxLazyPictures)
        XCTAssertEqual(many.imagesWithheld, SelfTestReaderFixture.lazyManyCount - ReaderScripts.maxLazyPictures)
    }
}
