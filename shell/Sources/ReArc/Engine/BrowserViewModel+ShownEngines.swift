import Foundation
import SidebarModel

/// Views show engines; only the model makes them. SwiftUI can run a view's
/// body once more for content being taken away: a split's view, evaluated
/// after its pane was closed and its engine dropped, made a blank engine for
/// the closed pane and attached it over the window, where it took the next
/// tab's place or its first click (the self-test's automatic Peek step).
extension BrowserViewModel {
    /// The engine a view shows for `tab`, looked up only (and observed, so the
    /// view updates when the model makes it).
    func shownEngine(for tab: Tab) -> (any WebEngine)? {
        engineHost.engine(forTabID: tab.id, profileID: profileID(for: tab))
    }

    /// A tab a window shows that has no engine yet (another window's space, a
    /// pane the selection did not load): make and load it, after the view
    /// update. Only a live tab that some window shows gets one.
    func loadShownTab(_ id: Tab.ID) {
        guard !startupDeferred, let tab = store.tab(withID: id), isTabVisible(id),
              shownEngine(for: tab) == nil else { return }
        let engine = engineHost.engine(for: tab, profileID: profileID(for: tab))
        configureLinkPeek(on: engine, tab: tab)
        loadStoredPageIfNeeded(engine, for: tab)
        syncBoosts(for: tab)
    }

    /// Showing a tab loads its stored page only into an engine that shows something else and was
    /// asked for no load of its own. A load asked for (an address typed, a link, a script, a step)
    /// is newer than the stored page and wins: showing the tab in the same run-loop turn used to
    /// replace it with the stored page (2026-12-01). The stored page follows that load's commit,
    /// and the address bar (the engine's address) shows the page on screen once it commits, or the
    /// page still shown if it ends without one.
    ///
    /// A tab made for a link from another app has no stored page until the link's page commits
    /// (`IncomingLinkCommit`): showing it never loads its empty page over the link's load, or over
    /// the error page of a link that failed.
    func loadStoredPageIfNeeded(_ engine: any WebEngine, for tab: Tab) {
        // A tab waiting for a link's page keeps the engine's load (or the link's error page); its
        // saved address is the empty page, never an AI page.
        guard !incomingLinkWaits(tab.id) else { return }
        var url = tab.url
        if NavigationURLPolicy.isRefusedAIPage(url) {
            // A tab kept on one of Chromium's AI pages (restored, synced, from an older build)
            // becomes a blank tab: Darni never opens one (security NA-01).
            url = URL(string: "about:blank")!
            store.updateTab(tab.id, title: "New Tab", url: url)
        }
        guard engine.currentURL != url, !engine.hasPendingLoad else { return }
        engine.load(url)
    }
}
