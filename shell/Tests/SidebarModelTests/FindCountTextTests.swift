import XCTest
@testable import SidebarModel

/// Find's count line, one set of words for the Mac and iOS (consistency, iOS 7a review).
final class FindCountTextTests: XCTestCase {
    func testTheWords() {
        XCTAssertEqual(FindCountText.line(current: nil, count: 0), "No matches")
        XCTAssertEqual(FindCountText.line(current: 3, count: 0), "No matches")
        XCTAssertEqual(FindCountText.line(current: 3, count: 12), "3 of 12")
        XCTAssertEqual(FindCountText.line(current: nil, count: 12), "12 matches")
        XCTAssertEqual(FindCountText.line(current: nil, count: 1), "1 match")
        XCTAssertEqual(FindCountText.line(current: nil, count: 100, capped: true), "100+ matches")
        XCTAssertEqual(FindCountText.line(current: 2, count: 100, capped: true), "2 of 100+")
    }

    func testTheMacsStatusTextKeepsItsWords() {
        var find = FindInPageState()
        XCTAssertEqual(find.statusText, "", "nothing asked")
        find.query = "apple"
        find.began(session: 7)
        XCTAssertEqual(find.statusText, "", "no result yet")
        find.apply(FindInPageEvent(sessionID: 7, matchCount: 12, activeOrdinal: 3, finalUpdate: true, reason: .result))
        XCTAssertEqual(find.statusText, "3 of 12")
        find.apply(FindInPageEvent(sessionID: 7, matchCount: 12, activeOrdinal: 0, finalUpdate: true, reason: .result))
        XCTAssertEqual(find.statusText, "1 of 12", "the Mac always names a match once there are some")
        find.apply(FindInPageEvent(sessionID: 7, matchCount: 0, activeOrdinal: 0, finalUpdate: true, reason: .result))
        XCTAssertEqual(find.statusText, "No matches")
    }
}
