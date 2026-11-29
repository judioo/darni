import XCTest
@testable import SidebarModel

/// The Peek's cover over its page until the page has drawn something: a page
/// that has drawn nothing is a blank white view, in dark mode too.
final class PeekPageCoverTests: XCTestCase {
    private let delay = PeekPageCover.indicatorDelay

    /// A Peek whose page went into its card at `shown`.
    private func shownCover(at shown: TimeInterval = 10) -> PeekPageCover {
        var cover = PeekPageCover()
        cover.pageShown(at: shown)
        return cover
    }

    func testThePageIsCoveredUntilItsFirstPaint() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.3, reportsPaint: true)
        XCTAssertEqual(cover.phase(at: 10.3), .loading)
        XCTAssertEqual(cover.phase(at: 11.4), .loading, "a committed page that has drawn nothing is still blank")
        XCTAssertFalse(cover.isLifted)
    }

    func testTheFirstPaintUncoversThePage() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.3, reportsPaint: true)
        cover.painted()
        XCTAssertEqual(cover.lift, .painted)
        XCTAssertEqual(cover.phase(at: 10.9), .clear)
        XCTAssertNil(cover.nextChange(after: 10.9), "nothing more to wait for")
    }

    func testTheLimitUncoversAPageThatNeverCommits() {
        var cover = shownCover(at: 10)
        let limit = 10 + PeekPageCover.limit
        XCTAssertEqual(cover.phase(at: limit - 0.01), .loading)
        XCTAssertEqual(cover.phase(at: limit), .clear, "a slow page still shows")
        cover.advance(to: limit)
        XCTAssertEqual(cover.lift, .limit)
    }

    func testTheGraceAfterACommitUncoversAPageWhosePaintIsNeverReported() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.5, reportsPaint: true)
        let due = 10.5 + PeekPageCover.paintGrace
        XCTAssertEqual(cover.phase(at: due - 0.01), .loading)
        XCTAssertEqual(cover.phase(at: due), .clear)
        cover.advance(to: due)
        XCTAssertEqual(cover.lift, .paintGrace)
    }

    func testAnEngineThatCannotReportPaintUncoversSoonAfterTheCommit() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.5, reportsPaint: false)
        let due = 10.5 + PeekPageCover.unreportedPaintGrace
        XCTAssertEqual(cover.phase(at: due - 0.01), .loading)
        XCTAssertEqual(cover.phase(at: due), .clear)
        XCTAssertEqual(cover.nextChange(after: 10.5), due)
    }

    func testACachedPageThatPaintsAtOnceNeverGetsACover() {
        // Painted before its card is even full size: the page shows from the start.
        var early = PeekPageCover()
        early.committed(at: 9.9, reportsPaint: true)
        early.painted()
        early.pageShown(at: 10)
        XCTAssertEqual(early.phase(at: 10), .clear)
        XCTAssertNil(early.nextChange(after: 10))

        // Painted within the indicator's delay: the card's own surface, then the page, no indicator.
        var quick = shownCover(at: 10)
        XCTAssertEqual(quick.phase(at: 10), .plain)
        XCTAssertEqual(quick.phase(at: 10 + delay - 0.01), .plain)
        quick.committed(at: 10.02, reportsPaint: true)
        quick.painted()
        XCTAssertEqual(quick.phase(at: 10.05), .clear)
        XCTAssertEqual(quick.phase(at: 10 + delay), .clear, "the indicator never shows for it")
    }

    func testTheIndicatorShowsOnlyAfterItsDelay() {
        let cover = shownCover(at: 10)
        XCTAssertEqual(cover.phase(at: 10), .plain)
        XCTAssertEqual(cover.nextChange(after: 10), 10 + delay)
        XCTAssertEqual(cover.phase(at: 10 + delay), .loading)
        XCTAssertEqual(cover.nextChange(after: 10 + delay), 10 + PeekPageCover.limit)
    }

    func testBeforeThePageIsInTheCardNothingRunsOut() {
        var cover = PeekPageCover()
        cover.committed(at: 1, reportsPaint: false)
        cover.loadEnded(at: 2)
        cover.advance(to: 500)
        XCTAssertEqual(cover.phase(at: 500), .plain, "a hidden page draws nothing, however long it waits")
        XCTAssertNil(cover.nextChange(after: 500))
        XCTAssertFalse(cover.isLifted)
    }

    func testWaitsRunFromThePageGoingIntoTheCard() {
        // Committed and loaded while the card was still growing: the waits start when it is shown.
        var cover = PeekPageCover()
        cover.committed(at: 9.5, reportsPaint: true)
        cover.loadEnded(at: 9.8)
        cover.pageShown(at: 10)
        XCTAssertEqual(cover.phase(at: 10), .plain, "its first frame is still to come")
        let due = 10 + PeekPageCover.settledGrace
        XCTAssertEqual(cover.nextChange(after: 10), min(10 + delay, due))
        XCTAssertEqual(cover.phase(at: due), .clear)
        cover.advance(to: due)
        XCTAssertEqual(cover.lift, .loadEnded)
    }

    func testTheEndOfTheLoadUncoversAPageThatDrewNothing() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.2, reportsPaint: true)
        cover.loadEnded(at: 10.6)
        let due = 10.6 + PeekPageCover.settledGrace
        XCTAssertEqual(cover.phase(at: due - 0.01), .loading)
        XCTAssertEqual(cover.phase(at: due), .clear)
        cover.advance(to: due)
        XCTAssertEqual(cover.lift, .loadEnded)
    }

    func testAFailedLoadThatNeverCommitsUncoversWhenItEnds() {
        var cover = shownCover(at: 10)
        cover.loadEnded(at: 10.1)
        XCTAssertEqual(cover.phase(at: 10.1 + PeekPageCover.settledGrace), .clear)
    }

    func testOnlyTheFirstCommitStartsTheGrace() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.2, reportsPaint: true)
        cover.committed(at: 11.5, reportsPaint: true)
        XCTAssertEqual(cover.committedAt, 10.2, "a script's redirect does not push the wait back")
        XCTAssertEqual(cover.phase(at: 10.2 + PeekPageCover.paintGrace), .clear)
    }

    func testAnUncoveredPageIsNeverCoveredAgain() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.2, reportsPaint: true)
        cover.painted()
        // A link followed in the Peek: another document, another load.
        cover.committed(at: 20, reportsPaint: true)
        cover.loadEnded(at: 21)
        cover.pageShown(at: 22)
        cover.advance(to: 30)
        XCTAssertEqual(cover.lift, .painted)
        XCTAssertEqual(cover.phase(at: 20.1), .clear)
        XCTAssertNil(cover.nextChange(after: 20.1))

        // The same after a wait ran out: a later event does not bring the cover back.
        var late = shownCover(at: 10)
        late.committed(at: 10 + PeekPageCover.limit + 1, reportsPaint: true)
        XCTAssertEqual(late.lift, .limit)
        XCTAssertEqual(late.phase(at: 10 + PeekPageCover.limit + 1), .clear)
    }

    func testAPaintAfterAWaitRanOutKeepsTheFirstReason() {
        var cover = shownCover(at: 10)
        cover.advance(to: 10 + PeekPageCover.limit)
        cover.painted()
        XCTAssertEqual(cover.lift, .limit)
    }

    func testTheNextChangeIsTheEarliestWaitStillAhead() {
        var cover = shownCover(at: 10)
        cover.committed(at: 10.1, reportsPaint: true)
        XCTAssertEqual(cover.nextChange(after: 10.1), 10 + delay)
        XCTAssertEqual(cover.nextChange(after: 10 + delay), 10.1 + PeekPageCover.paintGrace)
        cover.loadEnded(at: 10.4)
        XCTAssertEqual(cover.nextChange(after: 10.4), 10.4 + PeekPageCover.settledGrace)
        XCTAssertNil(cover.nextChange(after: 10.4 + PeekPageCover.settledGrace), "the cover is off by then")
    }

    func testTheShortWaitsStayShort() {
        // What the owner sees: no indicator for a quick page, and never a hidden page for long.
        XCTAssertLessThanOrEqual(PeekPageCover.indicatorDelay, 0.25)
        XCTAssertLessThanOrEqual(PeekPageCover.limit, 5)
        XCTAssertLessThan(PeekPageCover.paintGrace, PeekPageCover.limit)
        XCTAssertLessThan(PeekPageCover.unreportedPaintGrace, PeekPageCover.paintGrace)
    }
}
