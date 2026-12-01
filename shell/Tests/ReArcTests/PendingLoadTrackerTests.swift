import XCTest
@testable import ReArc

/// The Chromium engine's pending load, from the bridge's events in the orders they come
/// (tab_observer.cc: DidStartLoading/DidStopLoading as "updated" loading true/false, and one
/// "committed" or "failed" per main-frame navigation, with its URL at the end, after redirects).
final class PendingLoadTrackerTests: XCTestCase {
    private let asked = URL(string: "https://trusted.test/go")!
    private let redirected = URL(string: "https://elsewhere.test/file.bin")!
    private let other = URL(string: "https://newer.test/")!

    private func handedOver(_ url: URL) -> PendingLoadTracker {
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(url)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertTrue(tracker.isPending)
        return tracker
    }

    /// The should-fix: a redirect to a download. The failure carries the final URL, so loading's end ends it.
    func testARedirectToADownloadEndsWithNoPageWhenLoadingEnds() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.failed(at: redirected), .none, "the failure is at the redirect's address")
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.loading(false), .withoutPage)
        XCTAssertFalse(tracker.isPending)
    }

    /// A redirect to a 204: the same events.
    func testARedirectToA204EndsWithNoPageWhenLoadingEnds() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.failed(at: URL(string: "https://trusted.test/no-content")!), .none)
        XCTAssertEqual(tracker.loading(false), .withoutPage)
    }

    /// The page before was still loading when the load was handed over (no loading start comes):
    /// the failure alone shows the load at work, and loading's end then ends it.
    func testAPageStillLoadingBeforeNeedsNoLoadingStart() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.failed(at: redirected), .none)
        XCTAssertEqual(tracker.loading(false), .withoutPage)
    }

    /// A stale end of the page before, after the hand-over but before the load was seen at work, ends nothing.
    func testAStaleEndOfLoadingEndsNothing() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.loading(false), .none)
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.committed(), .committed)
    }

    /// No redirect: the failure at the load's own address ends it at once (as before).
    func testAFailureAtItsOwnAddressEndsIt() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.failed(at: asked), .withoutPage)
        XCTAssertEqual(tracker.loading(false), .none)
    }

    func testACommitEndsIt() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.committed(), .committed)
        XCTAssertEqual(tracker.loading(false), .none)
    }

    /// The generation: an older load's failure and loading's end before the newer one is handed
    /// over do not end the newer load.
    func testAnOlderLoadCannotEndANewerOne() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.loading(true), .none)
        let newer = tracker.asked(other)
        // Events of the older load, before the newer one went to the engine.
        XCTAssertEqual(tracker.failed(at: redirected), .none)
        XCTAssertEqual(tracker.loading(false), .none)
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.url, other)
        XCTAssertEqual(tracker.handedOver(newer, accepted: true), .none)
        // The older one's abort after the hand-over (Chromium cancels it as the newer starts).
        XCTAssertEqual(tracker.failed(at: asked), .none, "the older load's own address is not the newer's")
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.committed(), .committed)
    }

    /// An older generation handed over late changes nothing.
    func testALateHandOverOfAnOlderLoadIsIgnored() {
        var tracker = PendingLoadTracker()
        let older = tracker.asked(asked)
        let newer = tracker.asked(other)
        XCTAssertEqual(tracker.handedOver(older, accepted: false), .none)
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.loading(true), .none, "not handed over yet: nothing counts")
        XCTAssertEqual(tracker.loading(false), .none)
        XCTAssertEqual(tracker.handedOver(newer, accepted: true), .none)
        XCTAssertTrue(tracker.isPending)
    }

    /// The engine refused the load at once: it ends with no page.
    func testARefusedLoadEndsAtOnce() {
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(asked)
        XCTAssertEqual(tracker.handedOver(generation, accepted: false), .withoutPage)
        XCTAssertFalse(tracker.isPending)
    }

    func testStopEndsIt() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.cancelled(), .withoutPage)
        XCTAssertEqual(tracker.cancelled(), .none)
    }
}
