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
///
/// Nor can a stale commit (`committed`). A navigation the engine has already sent to its page
/// process still commits after a newer load is asked for: the tab's first empty document under
/// the first load, an earlier load under the one that replaced it, a page's own navigation
/// under a link the shell loads. The engine names no navigation when a load is handed over, so
/// the commit is told by its address. Until 2026-12-07 any commit ended the load: the tab then
/// looked at rest with the newer load still on its way, showing the tab loaded its saved page
/// over it (`BrowserViewModel.loadStoredPageIfNeeded`; the 12-06 nightly's reader step), a
/// page link's hold ended before the link's page, and a load that then ended with no page left
/// its address in the bar.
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
    /// The addresses of the loads the pending one replaced, until each is seen to end. A commit
    /// at one of them is that load's, not the pending one's (`committed`).
    private var replaced: [URL] = []
    /// Enough for any burst of loads; an address that never ends (it redirected) is pushed out.
    private static let replacedLimit = 8

    var isPending: Bool { url != nil }

    /// What ended the pending load, for the engine: a commit shows the page; anything else leaves
    /// the page that was shown, so the address goes back to it.
    enum End: Equatable { case none, committed, withoutPage }

    /// `load` / `loadPageLink`: returns the generation to hand over. `keepingShownAddress`: the
    /// load is a page's link and the tab shows a page (`showsAPage`).
    mutating func asked(_ url: URL, keepingShownAddress: Bool = false) -> Int {
        generation += 1
        // The load this one replaces is still the engine's to end: it may commit yet.
        if let before = self.url {
            replaced.append(before)
            if replaced.count > Self.replacedLimit { replaced.removeFirst() }
        }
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
    ///
    /// A commit of another document ends the load when it is the load's own. It is not when:
    /// - the load has not been handed to the engine yet;
    /// - it is at the empty page and the load is not (a new tab's first document: no load is
    ///   redirected to about:blank);
    /// - it is at the address of a load this one replaced (`replaced`), and not at its own;
    /// - the load keeps the shown address (a page's link, a link from another app) and the
    ///   commit is at another address. That is the link redirected, or a navigation of the
    ///   page's own that was already on its way, and the two cannot be told apart. The address
    ///   is the committed page's either way (the engine takes it from the commit), and the hold
    ///   lasts until the link's own commit, its failure, or loading's end. A page could
    ///   otherwise end the hold with a navigation of its own and have the link's address shown
    ///   over its content (security, 2026-12-07).
    ///
    /// A load the person asked for that commits at another address was redirected: it ends.
    mutating func committed(at committedURL: URL? = nil, sameDocument: Bool = false) -> End {
        guard let url else { return .none }
        if sameDocument, committedURL != url { return .none }
        guard issued == generation else {
            settle(committedURL)
            return .none
        }
        guard let committedURL, !Self.isSameAddress(committedURL, url) else { return end(.committed) }
        if committedURL.absoluteString == "about:blank" { return .none }
        if settle(committedURL) { return .none }
        if keepsShownAddress {
            // At work, so loading's end ends the hold of a link that was redirected.
            seenAtWork = true
            return .none
        }
        return end(.committed)
    }

    /// A load the pending one replaced ended at `address` (it committed, or it failed): it is
    /// not waited for any more. False when no such load is known.
    @discardableResult
    private mutating func settle(_ address: URL?) -> Bool {
        guard let address, let index = replaced.firstIndex(where: { Self.isSameAddress($0, address) }) else { return false }
        replaced.remove(at: index)
        return true
    }

    /// Whether the engine's address `a` is the address `b` asked for. The engine writes an
    /// address its own way: a host in lower case, "/" for no path.
    static func isSameAddress(_ a: URL, _ b: URL) -> Bool {
        a == b || canonical(a) == canonical(b)
    }

    private static func canonical(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host != nil else { return url.absoluteString }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if parts.path.isEmpty { parts.path = "/" }
        return parts.string ?? url.absoluteString
    }

    /// A main-frame navigation ended with no commit, `at` its final URL.
    mutating func failed(at finalURL: URL?) -> End {
        guard let url else { return .none }
        if issued == generation { seenAtWork = true }
        // No redirect: the same address, so this is the load asked for.
        if finalURL == nil || finalURL.map({ Self.isSameAddress($0, url) }) == true { return end(.withoutPage) }
        // A load this one replaced, cancelled as the engine started this one.
        settle(finalURL)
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
        replaced = []
        return how
    }
}
