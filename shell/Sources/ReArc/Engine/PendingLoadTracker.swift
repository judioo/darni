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

    var isPending: Bool { url != nil }

    /// What ended the pending load, for the engine: a commit shows the page; anything else leaves
    /// the page that was shown, so the address goes back to it.
    enum End: Equatable { case none, committed, withoutPage }

    /// `load` / `loadPageLink`: returns the generation to hand over.
    mutating func asked(_ url: URL) -> Int {
        generation += 1
        self.url = url
        issued = 0
        seenAtWork = false
        return generation
    }

    /// The load of `generation` went to the engine (`accepted`), or the engine refused it at once.
    mutating func handedOver(_ generation: Int, accepted: Bool) -> End {
        guard generation == self.generation, url != nil else { return .none }
        guard accepted else { return end(.withoutPage) }
        issued = generation
        return .none
    }

    /// Any main-frame commit.
    mutating func committed() -> End {
        url == nil ? .none : end(.committed)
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
        return how
    }
}
