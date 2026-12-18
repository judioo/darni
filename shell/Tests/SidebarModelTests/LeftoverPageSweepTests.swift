import XCTest
@testable import SidebarModel

/// `LeftoverPageSweep`: a page nothing of Darni's holds is closed once it has been
/// seen left over at two checks, at least `grace` apart (owner, 2026-12-18).
final class LeftoverPageSweepTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testAPageIsDueAtTheSecondSightingAfterTheGrace() {
        var sweep = LeftoverPageSweep<Int>()
        XCTAssertEqual(sweep.due([1], now: start), [], "first seen")
        XCTAssertEqual(sweep.leftoverSince(1), start)
        XCTAssertEqual(sweep.due([1], now: start.addingTimeInterval(119)), [], "within the grace")
        XCTAssertEqual(sweep.due([1], now: start.addingTimeInterval(120)), [1])
        XCTAssertNil(sweep.leftoverSince(1), "a page returned is forgotten")
    }

    func testTheGraceIsTwoMinutes() {
        XCTAssertEqual(LeftoverPageSweep<Int>.grace, 120)
    }

    func testAPageHeldAgainIsForgottenAndStartsAgain() {
        var sweep = LeftoverPageSweep<Int>()
        _ = sweep.due([1, 2], now: start)
        XCTAssertEqual(sweep.due([2], now: start.addingTimeInterval(300)), [2], "1 is held again")
        XCTAssertNil(sweep.leftoverSince(1))
        XCTAssertEqual(sweep.due([1], now: start.addingTimeInterval(600)), [], "1 is first seen again")
        XCTAssertEqual(sweep.due([1], now: start.addingTimeInterval(900)), [1])
    }

    func testNoLeftoversLeavesNothingNoted() {
        var sweep = LeftoverPageSweep<Int>()
        _ = sweep.due([1, 2, 3], now: start)
        XCTAssertEqual(sweep.due([], now: start.addingTimeInterval(300)), [])
        XCTAssertTrue(sweep.firstSeen.isEmpty)
    }

    func testAGraceOfItsOwn() {
        var sweep = LeftoverPageSweep<Int>()
        _ = sweep.due([1], now: start, grace: 0)
        XCTAssertEqual(sweep.due([1], now: start, grace: 0), [1], "seen twice, no wait: the self-test's step")
    }

    func testTheLogLinesNameThePageByItsIDOnly() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let facts = LeftoverPageJournal.Facts(role: "tab", isSidebarTab: true, tabHasAnotherPage: false, leftoverFor: 301.7)
        XCTAssertEqual(LeftoverPageJournal.closed(id, facts),
                       "page 11111111-2222-3333-4444-555555555555 held by nothing of Darni's (tab page, its tab has no page, left over 301 s); closed")
        XCTAssertEqual(LeftoverPageJournal.keptOnScreen(id, LeftoverPageJournal.Facts(role: "peek", isSidebarTab: false, tabHasAnotherPage: false, leftoverFor: 0)),
                       "page 11111111-2222-3333-4444-555555555555 held by nothing of Darni's (peek page, not a sidebar tab, left over 0 s) but a window shows it; kept")
        XCTAssertEqual(LeftoverPageJournal.closed(id, LeftoverPageJournal.Facts(role: "tab", isSidebarTab: true, tabHasAnotherPage: true, leftoverFor: 600)),
                       "page 11111111-2222-3333-4444-555555555555 held by nothing of Darni's (tab page, its tab has another page, left over 600 s); closed")
        XCTAssertEqual(LeftoverPageJournal.staleTabEngineDropped(id, tabIsInSidebar: true),
                       "tab 11111111-2222-3333-4444-555555555555 engine of another profile than the tab's now dropped")
        XCTAssertEqual(LeftoverPageJournal.staleTabEngineDropped(id, tabIsInSidebar: false),
                       "tab 11111111-2222-3333-4444-555555555555 engine of a tab no longer in the sidebar dropped")
    }

    func testTheTaskManagerSaysWhatALeftoverIs() {
        XCTAssertEqual(TaskManagerRows.leftoverPagePrefix, "Leftover page: ")
        XCTAssertTrue(TaskManagerRows.leftoverPageExplanation.contains("Darni closes it"))
    }
}
