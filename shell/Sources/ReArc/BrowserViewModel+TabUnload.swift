import Foundation
import SidebarModel

/// Tab sleep: a tab left unseen is frozen first (30 minutes by default: the
/// page stays in memory, runs nothing, and goes on at once when shown) and
/// unloaded later (4 hours by default). Freezing is the engine's
/// (`TabFreezing`, Chromium `tab_freeze`, ABI 1.71); without it pages run
/// until the unload. Both are set in Settings › General and in the Archive.
///
/// Unloading tabs that stay in the sidebar (Arc "Unload Tab", pinned-tab
/// unload on ⌘W, and the automatic unload of tabs left unseen). Chromium
/// discards the page in place (`tab_discard`, ABI 1.25): the WebContents,
/// back/forward list, boosts and lease survive, and showing the tab
/// reloads it. WebKit, and Chromium without the feature, drop the engine,
/// and the tab loads its URL when it is shown. Unloaded rows show a dimmed
/// icon until the tab is shown again.
///
/// Chromium refuses to discard a page with a handler for leaving it
/// (beforeunload, unload, pagehide) in any of its frames, whether or not
/// anything is unsaved: mail, documents, feeds, most of what stays open for
/// days. The automatic unload asks such a page to close instead
/// (`unloadThroughItsPage`); until 2026-12-14 it left it loaded for good, so
/// the tabs that hold the most memory were the ones never unloaded (owner's
/// report of 2026-12-10, docs/releases/next/tab-unload-fix.md).
///
/// "On screen" for tab sleep is what a window shows now (`tabIDsInWindows`).
/// A space no window shows remembers a tab, and that tab is not on screen:
/// it sleeps and unloads on the same clock as any other. A tab left by a
/// window that closed unloads ten minutes after the close
/// (`noteTabsLeft(byClosing:)`).
extension BrowserViewModel {
    /// Retries for a discard the engine refused because the tab was still on
    /// screen or loading (the page's view leaves the window on the view
    /// update after its window went blank, `unloadTab`).
    static let discardRetryDelays: [TimeInterval] = [0.25, 0.75, 2]

    /// How long after a freeze request the file log asks whether the page froze.
    static let freezeObservationDelay: TimeInterval = 2

    /// The sidebar's Unload Tab and the Task Manager's Unload (`cause`): the
    /// tab stays where it is in the sidebar, dimmed, and loads again when it
    /// is chosen.
    ///
    /// A tab on screen leaves its window blank: every window that shows it
    /// keeps its space with nothing selected (`SidebarStore.showBlank`). No
    /// other tab takes its place. Until 2026-11-30 the selection moved to the
    /// next tab, as Arc's does, and selecting a tab loads it: each unload in
    /// the Task Manager loaded the tab below, so nothing was freed (owner's
    /// recording). Darni never loads a tab by itself.
    ///
    /// A pane of a split on screen takes the whole split off screen, and the
    /// window is blank: the other panes keep their pages, and choosing the
    /// split shows them and loads the pane again. A split has no empty pane
    /// to show: every pane of a selected split is loaded and counts as on
    /// screen, which is what the engine refuses to discard.
    ///
    /// The page goes once it is hidden: the engine refuses to discard a page
    /// whose view is in a window, and the blank window drops the view on its
    /// next update, so the first try may be refused and a retry
    /// (`discardRetryDelays`) discards it. The retry waits only for a window
    /// (`isTabInAWindow`): a space off screen that would show the tab does
    /// not hold the person's unload back.
    func unloadTab(_ id: Tab.ID, cause: TaskManagerTabEvent.Cause = .sidebar) {
        guard let tab = store.tab(withID: id) else { return }
        let profile = profileID(for: tab)
        guard let engine = engineHost.engine(forTabID: id, profileID: profile) else { return }
        // The page stops being drawn before its window goes blank: no frame shows its view
        // with its picture already gone (`PageLeaveHiding`; two white frames on 1615).
        if isTabInAWindow(id) {
            // A pane of a split takes the whole split off screen: every pane's page goes.
            let leaving = store.splitContaining(tabID: id)?.split.tabs.map(\.id) ?? [id]
            for tabID in leaving { (liveEngine(for: tabID) as? PageLeaveHiding)?.hidePageBeforeItLeaves() }
        }
        endPageReturn(id)
        showBlankInWindowsShowing(id)
        unloadEngine(engine, tabID: id, dropIfRefused: true, cause: cause)
    }

    /// Every window that shows `id` goes blank, and what follows a change of selection runs
    /// (the Library's stale section, auto PiP, the tabs still on screen); with nothing
    /// selected it loads nothing. Darni never loads a tab by itself in its place.
    func showBlankInWindowsShowing(_ id: Tab.ID) {
        if !store.showBlank(inWindowsShowing: id).isEmpty { loadSelectedIfNeeded() }
    }

    /// The tab's page is gone and its engine with it: the tab is unloaded, as the Task
    /// Manager's history files it under `cause`. The engine-dropping end of `unloadEngine`,
    /// and of a page that closed behind the shell (`tabPageClosed`).
    func dropEngineAsUnloaded(_ id: Tab.ID, cause: TaskManagerTabEvent.Cause) {
        releaseEngine(for: id)
        unloadedTabIDs.insert(id)
        tabsSleptByHand.remove(id)
        noteLowMemory(id, cause: cause)
        taskManager.noteTabControl(.unloaded, sidebarID: id.uuidString, cause: cause)
    }

    /// The Task Manager's "low memory" for the tab: set by a memory pressure
    /// pass's freeze or unload, gone with any other.
    func noteLowMemory(_ id: Tab.ID, cause: TaskManagerTabEvent.Cause) {
        if cause == .lowMemory {
            tabsSleptForLowMemory.insert(id)
        } else {
            tabsSleptForLowMemory.remove(id)
        }
    }

    /// True for a tab the shell unloaded (or whose page Chromium discarded) that has not been shown since.
    func isTabUnloaded(_ id: Tab.ID) -> Bool {
        if unloadedTabIDs.contains(id) { return true }
        guard let discarding = liveEngine(for: id) as? TabDiscarding else { return false }
        return discarding.isDiscarded
    }

    /// Whether Unload Tab applies: the tab has a live, not yet unloaded page.
    func canUnloadTab(_ id: Tab.ID) -> Bool {
        guard let tab = store.tab(withID: id), engineHost.engine(forTabID: id, profileID: profileID(for: tab)) != nil else { return false }
        return !isTabUnloaded(id)
    }

    /// Discards when the engine can, else drops the engine. A discard the
    /// engine keeps refusing (playing media, an unload handler) leaves the
    /// page loaded for the automatic unload; an explicit unload
    /// (`dropIfRefused`) then drops the engine instead.
    /// `cause` is what the Task Manager's history files the unload under.
    /// True when the page went now; false while a retry is pending or after
    /// the page was left loaded.
    ///
    /// `askingThePageIfRefused` (the automatic unload): a page the engine
    /// still refuses after the retries is asked (`unloadAskingThePage`): to be
    /// discarded, keeping its history, or on an engine without that, to close.
    /// False is still the answer here: the page answers later.
    ///
    /// A tab that is on screen again by the time of a retry keeps its page:
    /// a window shows it (`isTabInAWindow`). A space off screen that
    /// remembers the tab does not hold a retry back (a favorite shown last
    /// in two spaces kept the person's unload from ever running, so the page
    /// stayed loaded with its window already blank).
    @discardableResult
    func unloadEngine(_ engine: any WebEngine, tabID: Tab.ID, attempt: Int = 0, dropIfRefused: Bool = false,
                      askingThePageIfRefused: Bool = false, cause: TaskManagerTabEvent.Cause = .automatic) -> Bool {
        guard let discarding = engine as? TabDiscarding else {
            dropEngineAsUnloaded(tabID, cause: cause)
            return true
        }
        switch discarding.discard() {
        case .discarded:
            noteDiscarded(tabID, cause: cause)
            return true
        case .refusedForNow where attempt < discardRetryDelays.count:
            DispatchQueue.main.asyncAfter(deadline: .now() + discardRetryDelays[attempt]) { [weak self, weak engine] in
                guard let self, let engine, !self.isTabInAWindow(tabID),
                      let tab = self.store.tab(withID: tabID),
                      self.engineHost.engine(forTabID: tabID, profileID: self.profileID(for: tab)) === engine else { return }
                self.unloadEngine(engine, tabID: tabID, attempt: attempt + 1, dropIfRefused: dropIfRefused,
                                  askingThePageIfRefused: askingThePageIfRefused, cause: cause)
            }
            return false
        case .refusedForNow:
            // The person's unload drops the page. The automatic unload never does, behind
            // the person's back: it asks the page, and a page with unsaved input stays.
            if dropIfRefused, !isTabInAWindow(tabID) {
                dropEngineAsUnloaded(tabID, cause: cause)
                return true
            }
            if askingThePageIfRefused { unloadAskingThePage(engine, tabID: tabID, cause: cause) }
            return false
        case .unsupported:
            dropEngineAsUnloaded(tabID, cause: cause)
            return true
        }
    }

    /// Tabs a window shows or a space remembers: every space's selected item and
    /// every window's own (a split's panes too); the peeked page's tab is not one
    /// of them. Wider than what is on screen, as its name says: a space no window
    /// shows counts with the tab it would show when it comes back (engines start
    /// for these, `BrowserViewModel+ShownEngines`). What is on screen is
    /// `tabIDsInWindows`, which tab sleep asks; before 2026-12-14 this was
    /// `visibleTabIDs`, and tab sleep took the wider set by mistake (consistency's
    /// could 3 on the tab unload fix).
    var tabIDsShownOrRemembered: Set<Tab.ID> {
        var visible: Set<Tab.ID> = []
        let selected = store.visibleSpaces.map { store.selectedItemID(inSpace: $0.id) }
            + store.focusedSpaceByWindow.keys.map { store.selectedItemID(in: $0) }
        for case let id? in selected {
            if let split = store.split(withID: id) {
                split.tabs.forEach { visible.insert($0.id) }
            } else {
                visible.insert(id)
            }
        }
        return visible
    }

    func isTabShownOrRemembered(_ id: Tab.ID) -> Bool {
        tabIDsShownOrRemembered.contains(id)
    }

    /// What each browser window shows now (`visibleTabIDs(in:)`: its selected
    /// tab, or the panes of its split). With no window registered the store
    /// stands for one window (nil), as everywhere, until a window has closed:
    /// then every window has closed, and what the store still has selected is
    /// on no screen. With windows registered only they count: the selection
    /// of a key window that closed is not on screen unless one of them shows it.
    var tabsShownByWindow: [(window: SidebarWindowID?, tabs: Set<Tab.ID>)] {
        let windows = store.focusedSpaceByWindow.keys
        guard !windows.isEmpty else { return store.closedWindows.isEmpty ? [(window: nil, tabs: visibleTabIDs(in: nil))] : [] }
        return windows.map { (window: Optional($0), tabs: visibleTabIDs(in: $0)) }
    }

    /// The tabs on screen, as tab sleep counts them: what a window shows now.
    /// Not `tabIDsShownOrRemembered`: the tab a space off screen remembers is on no
    /// screen. Until 2026-12-14 tab sleep counted it, so in every space
    /// nobody was looking at one loaded tab stayed "Active / Now": marked
    /// shown at every check, never frozen and never unloaded (the owner's
    /// six mail tabs of 2026-12-10).
    var tabIDsInWindows: Set<Tab.ID> {
        tabsShownByWindow.reduce(into: []) { $0.formUnion($1.tabs) }
    }

    /// Whether a window shows the tab now (`tabIDsInWindows`: the key
    /// window's selection or another window's own, a split's panes too).
    /// Not what a space off screen would show when it comes back;
    /// `tabIDsShownOrRemembered` counts that too.
    func isTabInAWindow(_ id: Tab.ID) -> Bool {
        tabIDsInWindows.contains(id)
    }

    /// The tabs on screen were just shown: they are active now, no longer
    /// unloaded, and not frozen. The engine thaws a page it shows by itself;
    /// the shell says so too, and does nothing else for a thaw: it holds no
    /// list of things a frozen page wanted, and loads nothing. Returns the tabs
    /// that were unloaded until now: their pages are coming back.
    ///
    /// Each is noted with the window that shows it (`tabLastShownWindow`), is
    /// no longer a closed window's tab, and may be asked to unload again
    /// (`tabsThatAskedToStay`).
    @discardableResult
    func noteVisibleTabsShown(at date: Date = Date()) -> Set<Tab.ID> {
        var backFromUnload: Set<Tab.ID> = []
        for (window, tabs) in tabsShownByWindow {
            for id in tabs {
                tabLastShown[id] = date
                if let window { tabLastShownWindow[id] = window }
                tabWindowClosedAt[id] = nil
                tabsThatAskedToStay.remove(id)
                tabsSleptForLowMemory.remove(id)
                if isTabUnloaded(id) { backFromUnload.insert(id) }
                unloadedTabIDs.remove(id)
                thawTab(id, reason: .shown)
                // The history keeps it only if the tab was unloaded.
                taskManager.noteTabControl(.loaded, sidebarID: id.uuidString, cause: .shown)
            }
        }
        return backFromUnload
    }

    /// Ends the tab's freeze request, if its engine holds one. A request the
    /// engine already ended (it thaws a page it shows) gets its log line too.
    func thawTab(_ id: Tab.ID, reason: TabFreezeJournal.ThawReason) {
        tabsSleptForLowMemory.remove(id)
        guard let freezing = liveEngine(for: id) as? TabFreezing else { return }
        tabsSleptByHand.remove(id)
        // The history keeps it only if the tab was asleep.
        taskManager.noteTabControl(.woke, sidebarID: id.uuidString, cause: Self.wakeCause(reason))
        guard freezing.isFreezeRequested else {
            tabSleepLog.write(tabFreezeJournal.thawed(id, reason: reason))
            return
        }
        let frozenNow = freezing.isPageFrozen
        freezing.unfreeze()
        tabSleepLog.write(tabFreezeJournal.thawed(id, reason: reason, frozenNow: frozenNow))
    }

    static func wakeCause(_ reason: TabFreezeJournal.ThawReason) -> TaskManagerTabEvent.Cause {
        switch reason {
        case .shown: return .shown
        case .due: return .rule
        case .engine: return .engine
        }
    }

    /// The Task Manager's and the sidebar's Sleep: a loaded tab, off screen,
    /// not in use (no sound, camera, share, download or question), on an
    /// engine that can freeze. Why not, in words: `sleepTabUnavailable`.
    func canSleepTab(_ id: Tab.ID) -> Bool {
        sleepTabUnavailable(id) == nil
    }

    /// The person's Sleep: freezes the tab now, without the wait the engine
    /// keeps after a tab was on screen (`TabFreezing.freezeNow`). It sleeps
    /// until it is shown or used; the rule's "no longer due" does not wake it.
    /// The rule never comes here: it asks with `freeze`, and the engine keeps
    /// its wait.
    @discardableResult
    func sleepTab(_ id: Tab.ID, cause: TaskManagerTabEvent.Cause = .taskManager) -> Bool {
        guard canSleepTab(id), let freezing = liveEngine(for: id) as? TabFreezing,
              requestFreeze(id, freezing, byPerson: true, cause: cause) else { return false }
        tabsSleptByHand.insert(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.freezeObservationDelay) { [weak self] in self?.observeTabFreezes() }
        return true
    }

    /// Asks the engine to freeze the tab's page; when it takes the request,
    /// tab sleep's file log and the Task Manager's history say so. The rule,
    /// a memory pressure pass and Sleep Tab all freeze through here:
    /// `byPerson` (Sleep Tab, the Task Manager's Sleep) asks with `freezeNow`,
    /// the others with `freeze`, so Chromium keeps its wait after the tab was
    /// shown. `lowMemory`: the pass's level, for the log and the Task Manager.
    func requestFreeze(_ id: Tab.ID, _ freezing: any TabFreezing, byPerson: Bool,
                       cause: TaskManagerTabEvent.Cause, lowMemory level: MemoryPressureLevel? = nil) -> Bool {
        let outcome = byPerson ? freezing.freezeNow() : freezing.freeze()
        guard outcome == .requested else { return false }
        faviconStore.tabPageStopped(id)
        tabSleepLog.write(tabFreezeJournal.freezeRequested(id, lowMemory: level))
        noteLowMemory(id, cause: cause)
        taskManager.noteTabControl(.fellAsleep, sidebarID: id.uuidString, cause: cause)
        return true
    }

    /// Tab sleep's file log: which requested tabs the engine reports frozen
    /// now, and which requests it ended by itself (the tab used or unloaded).
    func observeTabFreezes() {
        for id in tabFreezeJournal.requested {
            guard let freezing = liveEngine(for: id) as? TabFreezing else {
                tabFreezeJournal.forget(id)
                continue
            }
            if freezing.isFreezeRequested {
                tabSleepLog.write(tabFreezeJournal.observed(id, frozen: freezing.isPageFrozen))
            } else {
                tabsSleptByHand.remove(id)
                tabsSleptForLowMemory.remove(id)
                taskManager.noteTabControl(.woke, sidebarID: id.uuidString, cause: .engine)
                tabSleepLog.write(tabFreezeJournal.thawed(id, reason: .engine))
            }
        }
    }

    /// Whether the tab's engine holds a freeze request (its page is frozen, or about to be).
    func isTabFrozen(_ id: Tab.ID) -> Bool {
        guard let freezing = liveEngine(for: id) as? TabFreezing else { return false }
        return freezing.isFreezeRequested
    }

    /// Every sidebar tab with a live engine, as the freeze and unload checks
    /// see it. Peek pages and Little Darni windows have engines of their own
    /// and are not tabs: they are never listed, so never frozen or unloaded.
    /// A tab seen for the first time starts its wait now, unless
    /// `recordsFirstSight` is false (the Task Manager only looks).
    ///
    /// A device in use and a site allowed to notify come from the engine's
    /// site permissions (Chromium ABI 1.67, `SiteAccessProviding`), as the
    /// engine last answered: it answers again at each new document, each
    /// change of a setting or a device, and each change of camera or
    /// microphone use. WebKit reports neither. Only a notifying site's tab
    /// shown last keeps the notifications hold
    /// (`TabUnloadPolicy.keepingNotificationsOnTheLastShown`); its other tabs
    /// sleep as usual.
    func tabSleepCandidates(now: Date, recordsFirstSight: Bool = true) -> [TabUnloadCandidate] {
        let visible = tabIDsInWindows
        let shared = screenShares.chosenTargets.union(screenShareMarkedTabs)
        var candidates: [TabUnloadCandidate] = []
        for (id, profile, engine) in engineHost.allTabEngines() {
            guard store.tab(withID: id) != nil, profile == store.tab(withID: id).map(profileID(for:)) else { continue }
            let lastShown = tabLastShown[id] ?? now
            if recordsFirstSight { tabLastShown[id] = lastShown }
            let media = mediaState(for: id)
            let site = (engine as? SiteAccessProviding)?.siteAccess.access
            candidates.append(TabUnloadCandidate(
                tabID: id,
                lastActive: lastShown,
                isVisible: visible.contains(id),
                isAudible: media.isAudible || media.isPlaying || media.isPictureInPicture,
                isUnloaded: isTabUnloaded(id) || engine.isLoading,
                hasPendingPrompt: engine.pagePrompts.hasPendingPrompt,
                isCapturing: captureStateByTab[id] != nil || screenShares.isSharing(id),
                isShared: shared.contains(id),
                hasDownload: downloads.hasLiveDownload(startedBy: engine),
                isTransient: engine.pagePrompts.role != .tab,
                isFrozen: (engine as? TabFreezing)?.isFreezeRequested ?? false,
                askedToStay: tabsThatAskedToStay.contains(id),
                windowClosedAt: tabWindowClosedAt[id],
                isKeptFromAutoArchive: store.isKeptFromAutoArchive(id),
                isUsingDevice: site?.usesDevice ?? false,
                allowsNotifications: site?.allowsNotifications ?? false,
                notificationSite: site?.notificationSite(profile: profile.uuidString),
                lastExtensionUse: tabExtensionUse[id]
            ))
        }
        return TabUnloadPolicy.keepingNotificationsOnTheLastShown(candidates)
    }

    /// The automatic unload (checked with auto-archive, every five minutes,
    /// and `closedWindowUnloadWait` after a window closed). Every loaded tab
    /// no window has shown for the threshold goes, and every tab a closed
    /// window left ten minutes ago, whatever tab sleep's freeze made of it:
    /// frozen, still "falling asleep" (asked to freeze and running: a page
    /// with a lock or a live connection never freezes) or never asked.
    ///
    /// This path never drops an engine that said "not now". A page the engine
    /// will not discard is asked to close (`unloadThroughItsPage`), and one
    /// with unsaved input, which asks "Leave site?", stays loaded.
    ///
    /// Two ways to stop it are the person's: the setting's Never, and Keep
    /// from Auto-Archive on a tab (`SidebarStore.isKeptFromAutoArchive`, a
    /// Today tab's). A kept tab may sleep and is never unloaded by itself:
    /// a page with no beforeunload handler loses typed input when it is
    /// unloaded, and the release note names Keep as the way to keep one tab.
    @discardableResult
    func runAutoUnload(now: Date = Date()) -> [Tab.ID] {
        noteVisibleTabsShown(at: now)
        let due = TabUnloadPolicy.tabsToUnload(tabSleepCandidates(now: now), threshold: tabUnloadThreshold, now: now,
                                               closedWindowWait: closedWindowUnloadWait)
        for id in due {
            guard let tab = store.tab(withID: id), let engine = engineHost.engine(forTabID: id, profileID: profileID(for: tab)) else { continue }
            unloadEngine(engine, tabID: id, askingThePageIfRefused: true, cause: .automatic)
        }
        // A tab that left the sidebar without its engine going through `releaseEngine`.
        let noted = Set(tabLastShown.keys).union(tabLastShownWindow.keys).union(tabWindowClosedAt.keys)
            .union(tabsThatAskedToStay).union(tabsAskedToCloseForUnload)
        for id in noted where store.tab(withID: id) == nil { forgetTabSleepState(id) }
        unloadedTabIDs = unloadedTabIDs.filter { store.tab(withID: $0) != nil }
        // What tab sleep never sees: engines no tab can show, and pages nothing of Darni's holds.
        runLeftoverPageCheck(now: now)
        return due
    }

    /// What tab sleep noted of a tab, forgotten in one place: as its page
    /// goes (`releaseEngine`, for a close, an archive or an unload's drop) and
    /// in `runAutoUnload`'s prune. The page's notes always go: it asked to
    /// stay, it was asked to close, its window closed. When and in which
    /// window the tab was last shown go only once the tab has left the
    /// sidebar: an unloaded tab keeps its idle time.
    func forgetTabSleepState(_ id: Tab.ID) {
        tabsThatAskedToStay.remove(id)
        tabsAskedToCloseForUnload.remove(id)
        tabWindowClosedAt[id] = nil
        // The page that an extension used is gone.
        tabExtensionUse[id] = nil
        guard store.tab(withID: id) == nil else { return }
        tabLastShown[id] = nil
        tabLastShownWindow[id] = nil
        tabsSleptForLowMemory.remove(id)
    }

    /// A discard went through: the tab is unloaded and keeps its back and
    /// forward history; its page reloads when it is shown.
    private func noteDiscarded(_ tabID: Tab.ID, cause: TaskManagerTabEvent.Cause) {
        unloadedTabIDs.remove(tabID)
        faviconStore.tabPageStopped(tabID)
        // The page is gone: the reader's answer for it is asked again when the tab loads.
        reader.pageReloading(tabID: tabID)
        tabsSleptByHand.remove(tabID)
        noteLowMemory(tabID, cause: cause)
        tabWindowClosedAt[tabID] = nil
        taskManager.noteTabControl(.unloaded, sidebarID: tabID.uuidString, cause: cause)
    }

    /// The automatic unload of a page the engine will not discard as it is (a
    /// handler for leaving it). An engine that can ask the page first
    /// (`TabDiscardAsking`, Chromium ABI 1.84) discards it in place after the
    /// page agrees: the tab keeps its back and forward list, with each entry's
    /// page state. A page with unsaved input, which would ask "Leave site?",
    /// is answered Stay by the engine with nothing shown, stays loaded and is
    /// not asked again until it has been shown (`tabsThatAskedToStay`). A tab
    /// that changed meanwhile is left to the next check.
    ///
    /// Any other engine (an older Chromium, WebKit) asks the page to close
    /// instead (`unloadThroughItsPage`), and the history goes. The same holds
    /// on both paths: unsaved changes and Keep (`unloadHold`).
    func unloadAskingThePage(_ engine: any WebEngine, tabID: Tab.ID, cause: TaskManagerTabEvent.Cause = .automatic) {
        guard let asking = engine as? TabDiscardAsking, asking.canDiscardAskingPage else {
            return unloadThroughItsPage(engine, tabID: tabID, cause: cause)
        }
        askPageForUnload(engine, tabID: tabID, asked: TabFreezeJournal.askedToDiscard(tabID), start: { answer in
            asking.discardAskingPage { outcome in
                switch outcome {
                case .discarded: answer(true)
                case .askedToStay: answer(false)
                case .changed: answer(nil)
                }
            }
        }, done: { [weak self] in
            self?.noteDiscarded(tabID, cause: cause)
            self?.tabSleepLog.write(TabFreezeJournal.discardedAfterAsking(tabID))
        })
    }

    /// The automatic unload of a page the engine will not discard, on an
    /// engine that cannot ask it first (`unloadAskingThePage`): the page
    /// is asked to close, as ⌘W asks it (`PageClosing`), with nobody to
    /// answer. Its beforeunload runs. A page with unsaved input, which would
    /// ask "Leave site?", is answered Stay with nothing shown: it stays
    /// loaded and is not asked again until it has been shown
    /// (`tabsThatAskedToStay`). Any other page closes, its engine goes, and
    /// the tab stays in the sidebar unloaded: it loads its address when it is
    /// chosen, with its page's back and forward list gone (a discard keeps it:
    /// the path of an engine with `TabDiscardAsking`).
    ///
    /// Asked only of a tab the checks would unload now: hidden, not in use,
    /// not loading. An engine that cannot ask its page leaves it loaded, as
    /// before. A tab chosen while its page was closing loads again.
    func unloadThroughItsPage(_ engine: any WebEngine, tabID: Tab.ID, cause: TaskManagerTabEvent.Cause = .automatic) {
        guard let page = engine as? PageClosing else { return }
        askPageForUnload(engine, tabID: tabID, asked: TabFreezeJournal.askedToClose(tabID), start: { answer in
            page.requestPageClose(askingThePerson: false) { closed in answer(closed) }
        }, done: { [weak self] in
            guard let self else { return }
            self.dropEngineAsUnloaded(tabID, cause: cause)
            self.tabSleepLog.write(TabFreezeJournal.unloadedThroughItsPage(tabID))
            // Chosen while its page was closing: the person asked to see it, and it loads again.
            guard self.isTabInAWindow(tabID) else { return }
            self.loadSelectedIfNeeded()
            self.loadShownTab(tabID)
        })
    }

    /// The one question the automatic unload puts to a page the engine will not
    /// discard as it is, for both ways of asking (`unloadAskingThePage`,
    /// `unloadThroughItsPage`), so each hold is written once. Asked only of a
    /// tab the checks would unload now: hidden, not in use, not unloaded, and
    /// no hold (unsaved changes, Keep); one question at a time per tab.
    ///
    /// `start` makes the engine's call and hands on its answer: true, the page
    /// may go; false, it asked to stay (left loaded and not asked again until
    /// it has been shown, `tabsThatAskedToStay`); nil, the tab changed and the
    /// next check decides. It returns false when the engine refused at once.
    /// `done` unloads the tab, when the page may go and the tab still has the
    /// engine that was asked (not closed meanwhile, no other page by now).
    private func askPageForUnload(_ engine: any WebEngine, tabID: Tab.ID, asked line: String,
                                  start: (_ answer: @escaping (Bool?) -> Void) -> Bool,
                                  done: @escaping () -> Void) {
        guard !tabsAskedToCloseForUnload.contains(tabID), let candidate = tabSleepCandidatesByTab()[tabID],
              !candidate.isInUse, !candidate.isUnloaded, candidate.unloadHold == nil else { return }
        tabsAskedToCloseForUnload.insert(tabID)
        let asked = start { [weak self, weak engine] mayGo in
            guard let self else { return }
            self.tabsAskedToCloseForUnload.remove(tabID)
            guard let engine, let tab = self.store.tab(withID: tabID),
                  self.engineHost.engine(forTabID: tabID, profileID: self.profileID(for: tab)) === engine else { return }
            switch mayGo {
            case true?:
                done()
            case false?:
                self.tabsThatAskedToStay.insert(tabID)
                self.tabSleepLog.write(TabFreezeJournal.askedToStay(tabID))
            case nil:
                break
            }
        }
        if asked {
            tabSleepLog.write(line)
        } else {
            tabsAskedToCloseForUnload.remove(tabID)
        }
    }

    /// A browser window is closing (`forgetBrowserWindow`, before the store
    /// forgets it). The tabs it showed last that no other window shows start
    /// a short wait: they unload `closedWindowUnloadWait` (ten minutes) after
    /// the close, not the whole threshold after they were last shown.
    /// Darni's windows share one sidebar, so the tabs stay in it; before
    /// this their memory stayed too, for hours (owner's report of 2026-12-10).
    ///
    /// The same holds as any automatic unload: a tab that plays, is in a
    /// call, is shared, downloads or waits for an answer stays, and so does a
    /// tab shown in a window again. Pinned tabs and Favourites are included:
    /// unloaded, they keep their rows and load when chosen. This notes the
    /// close (`tabWindowClosedAt`) and `TabUnloadPolicy.tabsToUnload`
    /// decides: a tab kept from Auto-Archive stays (`TabUnloadCandidate.unloadHold`).
    /// A close under Never is not noted at all, so turning the unload on
    /// later starts no ten-minute wait for it: those tabs get the threshold.
    func noteTabsLeft(byClosing window: SidebarWindowID, at date: Date = Date()) {
        // What it shows as it closes was on screen until now.
        for id in visibleTabIDs(in: window) {
            tabLastShown[id] = date
            tabLastShownWindow[id] = window
        }
        let elsewhere = tabsShownByWindow.filter { $0.window != window }.reduce(into: Set<Tab.ID>()) { $0.formUnion($1.tabs) }
        var left = false
        for (id, last) in tabLastShownWindow where last == window {
            tabLastShownWindow[id] = nil
            guard tabUnloadThreshold != .never, !elsewhere.contains(id), liveEngine(for: id) != nil, !isTabUnloaded(id) else { continue }
            tabWindowClosedAt[id] = date
            left = true
        }
        guard left else { return }
        // The five-minute check would do it up to five minutes late.
        DispatchQueue.main.asyncAfter(deadline: .now() + closedWindowUnloadWait + 1) { [weak self] in self?.runAutoUnload() }
    }

    /// The automatic freeze (checked with the unload, every five minutes, and
    /// when the setting changes). First the frozen tabs that are in use again
    /// or no longer due run again; then every loaded tab left unseen for the
    /// threshold is frozen, if its engine can and agrees. Returns the tabs
    /// whose engine took the request.
    @discardableResult
    func runAutoFreeze(now: Date = Date()) -> [Tab.ID] {
        noteVisibleTabsShown(at: now)
        observeTabFreezes()
        let candidates = tabSleepCandidates(now: now)
        let inUse = Set(candidates.filter(\.isInUse).map(\.tabID))
        tabsSleptByHand = tabsSleptByHand.filter { isTabFrozen($0) }
        tabsSleptForLowMemory = tabsSleptForLowMemory.filter { isTabFrozen($0) || isTabUnloaded($0) }
        // A tab slept by hand stays asleep until it is used or shown, whatever the wait says.
        // So does a tab a memory pressure pass put to sleep, unless freezing is off (Never).
        let staysAsleep = tabsSleptByHand.union(tabFreezeThreshold == .never ? [] : tabsSleptForLowMemory)
        for id in TabUnloadPolicy.tabsToThaw(candidates, threshold: tabFreezeThreshold, now: now)
        where !staysAsleep.contains(id) || inUse.contains(id) {
            thawTab(id, reason: .due)
        }
        var frozen: [Tab.ID] = []
        for id in TabUnloadPolicy.tabsToFreeze(candidates, threshold: tabFreezeThreshold, now: now) {
            guard let freezing = liveEngine(for: id) as? TabFreezing else { continue }
            if requestFreeze(id, freezing, byPerson: false, cause: .automatic) { frozen.append(id) }
        }
        if !frozen.isEmpty {
            // The renderer reports the freeze a moment later: a line for it then, not five minutes on.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.freezeObservationDelay) { [weak self] in self?.observeTabFreezes() }
        }
        return frozen
    }
}

/// The sidebar's Sleep Tab, beside Unload Tab: tab sleep's freeze now, as
/// the Task Manager's Sleep does, filed in its history as "from the sidebar".
extension BrowserViewModel {
    /// Why Sleep doesn't apply to the tab now; nil when it does. The same
    /// checks as `canSleepTab`, which is this being nil.
    func sleepTabUnavailable(_ id: Tab.ID) -> TabSleepUnavailable? {
        sleepTabUnavailable(id, candidates: tabSleepCandidatesByTab())
    }

    /// The same, with the candidates read once for several tabs (the selection menu).
    func sleepTabUnavailable(_ id: Tab.ID, candidates: [Tab.ID: TabUnloadCandidate]) -> TabSleepUnavailable? {
        if isTabUnloaded(id) { return .unloaded }
        guard let engine = liveEngine(for: id) else { return .notLoaded }
        guard let freezing = engine as? TabFreezing else { return .engineCannotFreeze }
        if freezing.isFreezeRequested { return .asleep }
        guard let candidate = candidates[id] else { return .notLoaded }
        switch candidate.hold {
        case .onScreen?: return .onScreen
        case .keptAwake(let reason)?: return .inUse(reason)
        case .transient?: return .notNow
        case nil: return nil
        }
    }

    /// The sidebar menu's Sleep Tab.
    func sleepTabFromSidebar(_ id: Tab.ID) {
        sleepTab(id, cause: .sidebar)
    }

    /// Every tab with a live engine as the checks see it, by tab; looking changes nothing.
    func tabSleepCandidatesByTab() -> [Tab.ID: TabUnloadCandidate] {
        Dictionary(tabSleepCandidates(now: Date(), recordsFirstSight: false).map { ($0.tabID, $0) },
                   uniquingKeysWith: { first, _ in first })
    }
}

/// The selection menu's Sleep N Tabs and Unload N Tabs (`TabSleepBatch`):
/// each tab of the selected rows (a split's panes and a folder's tabs too)
/// through its single-tab check, and those that refuse are skipped.
extension BrowserViewModel {
    /// Sleep N Tabs: the tabs Sleep Tab would put to sleep now.
    func sleepPlan(for ids: [UUID]) -> TabBatchPlan {
        let candidates = tabSleepCandidatesByTab()
        return TabBatchPlan(action: .sleep, verdicts: store.carriedTabIDs(ids).map {
            ($0, TabBatchVerdict(sleep: sleepTabUnavailable($0, candidates: candidates)))
        })
    }

    /// Unload N Tabs: Unload Tab's check (a live page, not unloaded yet),
    /// and, as the automatic unload, never a tab on screen, in use or still
    /// loading. One tab's Unload Tab leaves the window of a tab on screen
    /// blank and drops a page that refuses; several at once do neither.
    func unloadPlan(for ids: [UUID]) -> TabBatchPlan {
        let candidates = tabSleepCandidatesByTab()
        return TabBatchPlan(action: .unload, verdicts: store.carriedTabIDs(ids).map {
            ($0, unloadVerdict($0, candidates: candidates))
        })
    }

    private func unloadVerdict(_ id: Tab.ID, candidates: [Tab.ID: TabUnloadCandidate]) -> TabBatchVerdict {
        guard canUnloadTab(id), let engine = liveEngine(for: id), let candidate = candidates[id] else { return .nothingToDo }
        switch candidate.hold {
        case .onScreen?: return .skip(.onScreen)
        case .keptAwake(let reason)?: return .skip(.inUse(reason))
        case .transient?: return .skip(.busy)
        case nil: break
        }
        if engine.isLoading { return .skip(.loading) }
        return .applies
    }

    /// Sleep N Tabs: each tab as Sleep Tab does (filed "from the sidebar" in
    /// the Task Manager's history), then a toast with what was skipped.
    @discardableResult
    func sleepTabs(_ ids: [UUID]) -> TabBatchResult {
        let plan = sleepPlan(for: ids)
        var result = TabBatchResult(action: .sleep, done: 0, skipped: plan.skipped)
        for id in plan.tabs {
            if sleepTab(id, cause: .sidebar) { result.done += 1 } else { result.skipped.append(.busy) }
        }
        showToast(result.toast, systemImage: result.systemImage)
        return result
    }

    /// Unload N Tabs: each tab's page discarded now, as Unload Tab does
    /// (filed "from the sidebar"). A page the engine won't discard (one that
    /// asks "Leave site?") is skipped: no retry, and never dropped.
    @discardableResult
    func unloadTabs(_ ids: [UUID]) -> TabBatchResult {
        let plan = unloadPlan(for: ids)
        var result = TabBatchResult(action: .unload, done: 0, skipped: plan.skipped)
        for id in plan.tabs {
            guard let engine = liveEngine(for: id) else { continue }
            // Retries are for a tab just moved off screen; these are all hidden already.
            if unloadEngine(engine, tabID: id, attempt: Self.discardRetryDelays.count, dropIfRefused: false, cause: .sidebar) {
                result.done += 1
            } else {
                result.skipped.append(.busy)
            }
        }
        showToast(result.toast, systemImage: result.systemImage)
        return result
    }
}
