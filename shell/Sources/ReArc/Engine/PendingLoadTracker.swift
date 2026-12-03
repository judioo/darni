import Foundation

/// A load the shell asked an engine for, until it commits or ends (`WebEngine.hasPendingLoad`),
/// from the Chromium engine's events. Pure, so the event orders are tested without an engine.
///
/// The bridge reports a main-frame navigation's end once: committed, or failed with the URL it
/// had at the end, after redirects. So a failure matches the load asked for only when nothing
/// redirected; a load that redirects and then ends with no page (a download, a 204) is caught by
/// the end of main-frame loading instead (security should-fix, 2026-12-01: the address must not
/// stay on a trusted URL that open-redirects to a download).
///
/// Each load asked for has a generation. Only events after the latest load was handed to the
/// engine count, and loading's end counts only after that load was seen at work (loading started,
/// or a main-frame navigation ended without a commit): a stale end of the page before cannot end
/// a newer load.
struct PendingLoadTracker: Equatable {
    /// The address asked for, while pending.
    private(set) var url: URL?
    /// The latest load asked for.
    private(set) var generation = 0
    /// The latest load handed to the engine (0: none since the latest was asked for).
    private var issued = 0
    /// Since the latest load was handed over: loading started, or a main-frame navigation ended
    /// without a commit.
    private var seenAtWork = false
    /// The pending load is a page's link in a tab that shows a page (`asked`): the address stays
    /// the page's until the load commits, whatever address the engine sends meanwhile. To
    /// Chromium the load is the browser's own, so its visible URL is the link's at once.
    private(set) var keepsShownAddress = false

    var isPending: Bool { url != nil }

    /// What ended the pending load, for the engine: a commit shows the page; anything else leaves
    /// the page that was shown, so the address goes back to it.
    enum End: Equatable { case none, committed, withoutPage }

    /// `load` / `loadPageLink`: returns the generation to hand over. `keepingShownAddress`: the
    /// load is a page's link and the tab shows a page (`showsAPage`).
    mutating func asked(_ url: URL, keepingShownAddress: Bool = false) -> Int {
        generation += 1
        self.url = url
        issued = 0
        seenAtWork = false
        keepsShownAddress = keepingShownAddress
        return generation
    }

    /// Whether a tab shows a page: something committed that is not the empty first document.
    ///
    /// Chrome's pending-entry rule for a link the page gave and the shell loads
    /// (`WebEngine.loadPageLink`: a link clicked in the reader, the page menu's items) rests on
    /// it. The address is the page's choice, not the person's, so a tab that shows a page keeps
    /// that page's address until the link's page commits; a page could otherwise put another
    /// site's name over its own content while that site is slow to answer (security,
    /// 2026-12-03). A tab that shows nothing yet has no other address to show: the link's shows
    /// at once, as in a new tab of Chrome's.
    static func showsAPage(_ committed: URL?) -> Bool {
        guard let committed else { return false }
        return committed.absoluteString != "about:blank"
    }

    /// Whether the Chromium engine's visible URL, sent with an "updated" event, becomes the
    /// tab's address.
    ///
    /// Chromium's visible URL is the committed page's, or a pending load of the browser's own.
    /// It hides a pending load the page started, with one exception: a new tab with no
    /// committed page shows it, also after the load has ended with no page (a 204, a download),
    /// until the tab's opener touches the tab's document. Chromium then takes the address back,
    /// but the bridge does not say so (its NavigationStateChanged is silent). A page could open
    /// a tab on such an address of another site and then write its own content under it
    /// (security, 2026-12-03; engine/tests/c_abi_pending_address_host.mm, popup3). So a tab that
    /// shows no page takes no address from these events: it keeps its own (the one the shell
    /// asked it to load, or blank) until a page commits. A page's link the shell is loading is
    /// not taken either (`keepsShownAddress`).
    func takesEngineAddress(committed: URL?) -> Bool {
        !keepsShownAddress && Self.showsAPage(committed)
    }

    /// The load of `generation` went to the engine (`accepted`), or the engine refused it at once.
    mutating func handedOver(_ generation: Int, accepted: Bool) -> End {
        guard generation == self.generation, url != nil else { return .none }
        guard accepted else { return end(.withoutPage) }
        issued = generation
        return .none
    }

    /// A main-frame commit, `at` its address. A same-document one that is not at the load's own
    /// address is the page shown changing its own address (pushState, a fragment) while the load
    /// is still on its way: it ends nothing. It used to end the load, and a page that kept
    /// committing them would have ended `keepsShownAddress` with it.
    mutating func committed(at committedURL: URL? = nil, sameDocument: Bool = false) -> End {
        guard url != nil else { return .none }
        if sameDocument, committedURL != url { return .none }
        return end(.committed)
    }

    /// A main-frame navigation ended with no commit, `at` its final URL.
    mutating func failed(at finalURL: URL?) -> End {
        guard url != nil else { return .none }
        if issued == generation { seenAtWork = true }
        // No redirect: the same address, so this is the load asked for.
        if finalURL == nil || finalURL == url { return end(.withoutPage) }
        return .none
    }

    /// The tab's loading started (`true`) or ended (`false`).
    mutating func loading(_ isLoading: Bool) -> End {
        guard url != nil, issued == generation else { return .none }
        if isLoading {
            seenAtWork = true
            return .none
        }
        // Loading ended after the latest load was at work and with no commit: it ended with no page.
        return seenAtWork ? end(.withoutPage) : .none
    }

    /// Stop, or a "Leave site?" that kept the page.
    mutating func cancelled() -> End {
        url == nil ? .none : end(.withoutPage)
    }

    private mutating func end(_ how: End) -> End {
        url = nil
        issued = 0
        seenAtWork = false
        keepsShownAddress = false
        return how
    }
}
