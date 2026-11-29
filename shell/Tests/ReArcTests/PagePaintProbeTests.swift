import XCTest
@testable import ReArc

/// How the Chromium engine asks a document for its first paint (`PagePaintProbe`).
final class PagePaintProbeTests: XCTestCase {
    func testOnlyDocumentsTheEngineEvaluatesInAreAsked() {
        XCTAssertTrue(PagePaintProbe.canAsk(URL(string: "https://example.com/a")))
        XCTAssertTrue(PagePaintProbe.canAsk(URL(string: "HTTP://example.com")))
        XCTAssertTrue(PagePaintProbe.canAsk(URL(string: "data:text/html,hello")))
        XCTAssertFalse(PagePaintProbe.canAsk(URL(string: "file:///tmp/a.html")), "the engine refuses file pages")
        XCTAssertFalse(PagePaintProbe.canAsk(URL(string: "chrome://settings")))
        XCTAssertFalse(PagePaintProbe.canAsk(URL(string: "about:blank")), "an empty document never paints")
        XCTAssertFalse(PagePaintProbe.canAsk(nil))
    }

    func testOnlyATrueAnswerCountsAsPainted() throws {
        func decoded(_ json: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
        }
        XCTAssertTrue(PagePaintProbe.hasPainted(try decoded("true")))
        XCTAssertFalse(PagePaintProbe.hasPainted(try decoded("false")))
        XCTAssertFalse(PagePaintProbe.hasPainted(try decoded("1")), "a number is not the answer")
        XCTAssertFalse(PagePaintProbe.hasPainted(try decoded("\"true\"")))
        XCTAssertFalse(PagePaintProbe.hasPainted(try decoded("null")))
        XCTAssertFalse(PagePaintProbe.hasPainted(try decoded("[true]")))
    }

    func testTheQuestionReadsPaintTimingAndChangesNothing() {
        let source = PagePaintProbe.source
        XCTAssertTrue(source.contains("getEntriesByType('paint')"))
        for word in ["=>", "function", "document.", "window.", "fetch", "eval", ";"] {
            XCTAssertFalse(source.contains(word), "the question is one read-only expression, with no '\(word)'")
        }
    }

    func testTheProbeGivesUp() {
        let longest = Double(PagePaintProbe.maximumAsks) * 0.05
        XCTAssertEqual(PagePaintProbe.interval, .milliseconds(50))
        XCTAssertLessThanOrEqual(longest, 15, "a page that never paints is not asked for ever")
    }
}
