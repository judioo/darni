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

    // MARK: A page's link the shell loads (security, 2026-12-03: the address before a commit)

    private let shown = URL(string: "https://attacker.test/article")!
    private let link = URL(string: "https://bank.test/slow")!

    /// A tab that shows a page keeps its address while a link of the page's loads; a tab that
    /// shows nothing (no commit yet, or the empty first document) shows the link at once.
    func testAPageLinkWaitsForItsCommitOnlyInATabThatShowsAPage() {
        XCTAssertTrue(PendingLoadTracker.showsAPage(shown))
        XCTAssertFalse(PendingLoadTracker.showsAPage(nil), "a new tab or pane made for the link")
        XCTAssertFalse(PendingLoadTracker.showsAPage(URL(string: "about:blank")!), "the empty first document")
    }

    /// A tab a page opened has no committed page. Chromium's visible URL for it can be a load
    /// the opener started, kept after that load ended with no page, and the bridge never takes
    /// it back when the opener then writes into the tab: such a tab takes no address from the
    /// engine's "updated" events.
    func testATabThatShowsNoPageTakesNoAddressFromTheEngine() {
        let tracker = PendingLoadTracker()
        XCTAssertFalse(tracker.takesEngineAddress(committed: nil), "a tab a page opened, before anything commits")
        XCTAssertFalse(tracker.takesEngineAddress(committed: URL(string: "about:blank")!), "the empty first document")
        XCTAssertTrue(tracker.takesEngineAddress(committed: shown), "a page is shown: the visible URL is its own, or a load of the browser's own")
    }

    /// While a page's link the shell asked for is on its way, the visible URL names the link.
    func testATabLoadingAPageLinkTakesNoAddressFromTheEngineUntilItCommits() {
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertFalse(tracker.takesEngineAddress(committed: shown))
        XCTAssertEqual(tracker.committed(at: link, sameDocument: false), .committed)
        XCTAssertTrue(tracker.takesEngineAddress(committed: link))
        // An address the person typed is the browser's own load: its address may be taken.
        _ = tracker.asked(other)
        XCTAssertTrue(tracker.takesEngineAddress(committed: link))
    }

    /// The engine's "updated" events name the link (to Chromium the load is the browser's own),
    /// so the hold lasts until the link commits.
    func testTheShownAddressIsKeptUntilThePageLinkCommits() {
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertTrue(tracker.keepsShownAddress)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertTrue(tracker.keepsShownAddress)
        XCTAssertEqual(tracker.committed(at: link, sameDocument: false), .committed)
        XCTAssertFalse(tracker.keepsShownAddress, "the link's page is shown: its address is the tab's")
    }

    /// The page shown changes its own address while the link loads (pushState, a fragment): that
    /// is not the link's commit, and must not end the hold. A page could do it on a timer.
    func testThePagesOwnSameDocumentCommitsDoNotEndThePageLinksHold() {
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        for step in 1...3 {
            let pushed = URL(string: "https://attacker.test/article?step=\(step)")!
            XCTAssertEqual(tracker.committed(at: pushed, sameDocument: true), .none)
            XCTAssertTrue(tracker.isPending)
            XCTAssertTrue(tracker.keepsShownAddress)
        }
        XCTAssertEqual(tracker.committed(at: link, sameDocument: false), .committed)
    }

    /// A load asked for that turns out to be a move within the page shown (its address with a
    /// fragment) ends at that same-document commit.
    func testASameDocumentCommitAtTheLoadsOwnAddressEndsIt() {
        let fragment = URL(string: "https://attacker.test/article#part")!
        var tracker = handedOver(fragment)
        XCTAssertEqual(tracker.committed(at: fragment, sameDocument: true), .committed)
        XCTAssertFalse(tracker.isPending)
    }

    /// The hold ends with the load, however it ends, and a typed load after it has none.
    func testTheHoldEndsWithTheLoadAndATypedLoadHasNone() {
        var tracker = PendingLoadTracker()
        var generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertEqual(tracker.failed(at: link), .withoutPage)
        XCTAssertFalse(tracker.keepsShownAddress)

        generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertEqual(tracker.cancelled(), .withoutPage)
        XCTAssertFalse(tracker.keepsShownAddress)

        generation = tracker.asked(link, keepingShownAddress: true)
        generation = tracker.asked(other)
        XCTAssertFalse(tracker.keepsShownAddress, "an address the person typed shows at once")
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
    }
}
