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

    // MARK: A commit that is not the pending load's (2026-12-07: the 12-06 nightly's reader step)

    private let plain = URL(string: "http://127.0.0.1:59154/reader/plain")!
    private let lazy = URL(string: "http://127.0.0.1:59154/reader/lazy-article?other=localhost:59154")!
    private let blank = URL(string: "about:blank")!

    /// The failed run's events for tab 78, in its log's order (shell/dist/qa2321w, 2026-12-06
    /// 06:08): the tab's first load of /reader/plain goes to the engine, the fixture's second
    /// load of it and the step's load of the lazy article are asked for in the same turn, and
    /// the first load commits before those two reach the engine. That commit ended the lazy
    /// article's load; the tab then looked at rest on another page than its saved one, and the
    /// shell loaded /reader/plain over the lazy article.
    func testTheNightlysOrderAnEarlierLoadCommitsBeforeTheNewerIsHandedOver() {
        var tracker = PendingLoadTracker()
        let first = tracker.asked(plain)
        XCTAssertEqual(tracker.handedOver(first, accepted: true), .none)
        let second = tracker.asked(plain)
        let third = tracker.asked(lazy)
        XCTAssertEqual(tracker.committed(at: blank), .none, "the new tab's empty first document")
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.committed(at: plain), .none, "the first load's commit ended the load of the lazy article")
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.url, lazy)
        XCTAssertEqual(tracker.handedOver(second, accepted: true), .none)
        XCTAssertEqual(tracker.handedOver(third, accepted: true), .none)
        XCTAssertEqual(tracker.failed(at: plain), .none, "the second load, cancelled as the third started")
        XCTAssertTrue(tracker.isPending, "nothing pending while the lazy article is on its way: showing the tab loads its saved page")
        XCTAssertEqual(tracker.committed(at: lazy), .committed)
        XCTAssertFalse(tracker.isPending)
    }

    /// The passing runs' order (shell/dist/qa2321v and rc2326): the first load commits after
    /// the newer one went to the engine. The same commit, the same answer.
    func testAnEarlierLoadsCommitAfterTheNewerWasHandedOverDoesNotEndIt() {
        var tracker = PendingLoadTracker()
        let first = tracker.asked(plain)
        XCTAssertEqual(tracker.handedOver(first, accepted: true), .none)
        let second = tracker.asked(plain)
        let third = tracker.asked(lazy)
        XCTAssertEqual(tracker.committed(at: blank), .none)
        XCTAssertEqual(tracker.handedOver(second, accepted: true), .none)
        XCTAssertEqual(tracker.handedOver(third, accepted: true), .none)
        XCTAssertEqual(tracker.committed(at: plain), .none, "the first load's late commit ended the load of the lazy article")
        XCTAssertEqual(tracker.failed(at: plain), .none)
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.committed(at: lazy), .committed)
    }

    /// A new tab's first load: the empty first document commits under it and ends nothing.
    func testTheEmptyFirstDocumentDoesNotEndATabsFirstLoad() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.committed(at: blank), .none)
        XCTAssertTrue(tracker.isPending)
        XCTAssertEqual(tracker.committed(at: asked), .committed)
        // The empty page asked for is a load like any other.
        var toBlank = handedOver(blank)
        XCTAssertEqual(toBlank.committed(at: blank), .committed)
    }

    /// A load the person asked for that commits at another address was redirected: it ends, as before.
    func testATypedLoadsRedirectStillEndsIt() {
        var tracker = handedOver(asked)
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.committed(at: redirected), .committed)
        XCTAssertFalse(tracker.isPending)
    }

    /// The engine writes an address its own way ("/" for no path, a host in lower case): the
    /// load's own commit all the same.
    func testTheEnginesSpellingOfTheAddressIsTheLoadsOwn() {
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(URL(string: "https://Bank.test")!, keepingShownAddress: true)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertEqual(tracker.committed(at: URL(string: "https://bank.test/")!), .committed)
        XCTAssertTrue(PendingLoadTracker.isSameAddress(URL(string: "HTTPS://bank.test")!, URL(string: "https://bank.test/")!))
        XCTAssertFalse(PendingLoadTracker.isSameAddress(URL(string: "https://bank.test/a")!, URL(string: "https://bank.test/A")!))
        XCTAssertFalse(PendingLoadTracker.isSameAddress(blank, URL(string: "https://bank.test/")!))
    }

    /// Once a load has ended, the loads it replaced are forgotten: a later typed load that is
    /// redirected to one of their addresses ends at that commit.
    func testReplacedLoadsAreForgottenWhenTheLoadEnds() {
        var tracker = handedOver(redirected)
        let newer = tracker.asked(asked)
        XCTAssertEqual(tracker.handedOver(newer, accepted: true), .none)
        XCTAssertEqual(tracker.committed(at: asked), .committed)
        let later = tracker.asked(other)
        XCTAssertEqual(tracker.handedOver(later, accepted: true), .none)
        XCTAssertEqual(tracker.committed(at: redirected), .committed, "a redirect to an address loaded long before")
    }

    /// Security's question (2026-12-07): the page's own navigation, already on its way, commits
    /// after the shell was asked to load a link the page gave. That commit is not the link's.
    /// The hold stays, so the engine's "updated" address, which names the link from the start,
    /// is still not taken: the bar is the committed page's until the link's own page commits.
    func testAPagesOwnLateCommitDoesNotEndAPageLinksHold() {
        let own = URL(string: "https://attacker.test/login")!
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertEqual(tracker.committed(at: own), .none, "the page's own commit ended the link's hold")
        XCTAssertTrue(tracker.isPending)
        XCTAssertTrue(tracker.keepsShownAddress)
        XCTAssertFalse(tracker.takesEngineAddress(committed: own), "the link's address would show over the page's own content")
        XCTAssertEqual(tracker.committed(at: link), .committed)
        XCTAssertTrue(tracker.takesEngineAddress(committed: link))
    }

    /// The same for a link from another app, and before the load reached the engine.
    func testAPagesOwnCommitBeforeTheHandOverDoesNotEndAPageLinksHold() {
        let own = URL(string: "https://attacker.test/login")!
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertEqual(tracker.committed(at: own), .none)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertTrue(tracker.keepsShownAddress)
        XCTAssertFalse(tracker.takesEngineAddress(committed: own))
    }

    /// A page's link that is redirected commits at another address too, and the two cannot be
    /// told apart: the hold then lasts until loading ends. The address is the committed page's
    /// meanwhile (the engine takes it from the commit), and nothing stays pending for good,
    /// also in a tab that was already loading when the link was handed over.
    func testARedirectedPageLinksHoldEndsWithLoading() {
        var tracker = PendingLoadTracker()
        let generation = tracker.asked(link, keepingShownAddress: true)
        XCTAssertEqual(tracker.handedOver(generation, accepted: true), .none)
        XCTAssertEqual(tracker.committed(at: redirected), .none)
        XCTAssertTrue(tracker.keepsShownAddress)
        XCTAssertEqual(tracker.loading(false), .withoutPage, "the hold of a redirected link never ended")
        XCTAssertFalse(tracker.isPending)
        XCTAssertFalse(tracker.keepsShownAddress)
    }

    /// The 12-01 should-fix after a late commit: a load the person asked for goes to a trusted
    /// address that sends it on to a download, and an earlier load commits under it. The load
    /// still ends with no page when loading ends, so the address goes back to the page shown.
    /// Before, the late commit had ended it, and the trusted address stayed in the bar.
    func testALoadThatEndsWithNoPageAfterALateCommitStillGoesBack() {
        var tracker = handedOver(other)
        let newer = tracker.asked(asked)
        XCTAssertEqual(tracker.handedOver(newer, accepted: true), .none)
        XCTAssertEqual(tracker.committed(at: other), .none, "the earlier load's late commit")
        XCTAssertEqual(tracker.loading(true), .none)
        XCTAssertEqual(tracker.failed(at: redirected), .none, "the download, at the redirect's address")
        XCTAssertEqual(tracker.loading(false), .withoutPage, "the trusted address stays in the bar over the earlier page")
    }
}
