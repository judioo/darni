import AppKit
import SidebarModel

/// Links other apps open in Darni (security ruling 2026-12-05, the Mac's side of what iOS
/// milestone 9a does). `ExternalLinkRouter` hands every one to `openExternalURL`.
///
/// - A link Darni will not open (not a web link, or one the navigation policy refuses) gets a
///   notice of Darni's own ("Darni only opens web links") instead of nothing.
/// - The flood guard (`ExternalLinkFlood`): the first 5 links in 10 s open, the rest wait while
///   Darni asks on its own card, "Open N more links?", with Don't Open always shown (at most 50
///   wait). Another app can hand the Mac a burst at once (`open` with many arguments). The card
///   is drawn where the person will see it: the Little Darni window in front, else the key
///   browser window, which comes forward if it is behind another window
///   (`BrowserViewModel+QuestionWindow`, "A question another app asked").
/// - A link's address is shown and saved only at commit (`IncomingLinkCommit`). Its tab or
///   Little Darni window is made with no page and a neutral title, the engine loads the link
///   without putting it in the bar (`WebEngine.loadIncomingLink`), and the address waits in
///   `incomingLinkAddresses` until the link's page commits. An error page, an empty document or
///   a load that ends with no page saves nothing. A redirect saves only the page it ends on.
extension BrowserViewModel {

    // MARK: - Admission

    /// A link from another app. `now`: when it arrived (a test gives its own).
    func openExternalURL(_ url: URL, at now: Date = Date()) {
        guard ExternalLinkRouting.admits(url, engine: engineHost.navigationSchemes, allowsFiles: true) else {
            showToast(ExternalLinkRouting.refusedNotice, systemImage: "link")
            NSApp?.activate(ignoringOtherApps: true)
            return
        }
        let wasAsking = externalLinkFlood.held != nil
        switch externalLinkFlood.admit(url, at: now) {
        case .open:
            routeExternalURL(url)
        case .held:
            // The question is asked of the key browser window and drawn by the window in front
            // (`externalLinkFlood`'s didSet, `heldLinksAsked`); Darni comes forward once for it, not
            // once for every link that joins it.
            if !wasAsking { NSApp?.activate(ignoringOtherApps: true) }
        case .dropped:
            break
        }
    }

    /// The links held behind "Open N more links?".
    var heldExternalLinks: ExternalLinkFlood.Held? { externalLinkFlood.held }

    /// The person's answer. Open opens every held link the way the others opened (their rules,
    /// their destination); Don't Open drops them. Withdrawing the question is Don't Open.
    func answerHeldLinks(open: Bool) {
        for link in externalLinkFlood.takeHeld(open: open) { routeExternalURL(link) }
    }

    // MARK: - A link's tab

    /// Opens a link from another app as a new Today tab of `spaceID` and shows it: the active
    /// space's tab joins the command bar's tab group as ⌘T's would, another space (an Air Traffic
    /// Control rule's) is switched to first. The tab has no page and no address of its own until
    /// the link's page commits.
    @discardableResult
    func openIncomingLinkTab(_ url: URL, in spaceID: Space.ID) -> Tab {
        let tab = store.addTab(kind: .today, title: IncomingLinkCommit.tabTitle, url: IncomingLinkCommit.noPageYet, in: spaceID)
        incomingLinkAddresses[tab.id] = url
        if spaceID == store.activeSpaceID {
            joinCommandBarTabGroup(tab.id)
            store.selectTab(tab.id)
        } else {
            store.focusTab(tab.id)
        }
        engineHost.engine(for: tab, profileID: profileID(for: tab)).loadIncomingLink(url)
        loadSelectedIfNeeded()
        return tab
    }

    /// Whether tab or Little Darni window `id` waits for a link's page: it was made for a link
    /// and has taken no address since (its saved address is still the empty page).
    func incomingLinkWaits(_ id: UUID) -> Bool {
        guard incomingLinkAddresses[id] != nil, let saved = savedAddress(of: id) else { return false }
        return saved.absoluteString == IncomingLinkCommit.noPageYet.absoluteString
    }

    /// A main-frame commit (or a settled load) reported for tab or Little Darni window `id`: false
    /// when it is not the waiting link's page, and nothing of it is saved. True otherwise, and the
    /// commit goes its usual way (it saves the address).
    func incomingLinkCommitted(_ id: UUID, url: URL?) -> Bool {
        guard let link = incomingLinkAddresses[id] else { return true }
        guard let saved = savedAddress(of: id) else {
            incomingLinkAddresses[id] = nil
            return true
        }
        let decision = IncomingLinkCommit.decide(link: link, saved: saved, committed: url,
                                                 isErrorPage: existingEngine(of: id)?.showsErrorPage ?? false)
        switch decision {
        case .keepWaiting:
            return false
        case .notWaiting, .takeAddress:
            incomingLinkAddresses[id] = nil
            return true
        }
    }

    /// Tabs and windows that went (closed, archived, deleted) take their waiting link with them.
    func pruneIncomingLinkAddresses() {
        guard !incomingLinkAddresses.isEmpty else { return }
        for id in incomingLinkAddresses.keys where savedAddress(of: id) == nil { incomingLinkAddresses[id] = nil }
    }

    /// The saved address of a tab or a live Little Darni window.
    private func savedAddress(of id: UUID) -> URL? {
        store.tab(withID: id)?.url ?? store.littleArcLiveWindows.first { $0.id == id }?.url
    }

    private func existingEngine(of id: UUID) -> (any WebEngine)? {
        if let tab = store.tab(withID: id) { return engineHost.engine(forTabID: id, profileID: profileID(for: tab)) }
        guard let window = store.littleArcWindow(withID: id) else { return nil }
        return engineHost.existingLittleArcEngine(id, profileID: window.profileID)
    }
}
