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
        taskManager.noteTabControl(.unloaded, sidebarID: id.uuidString, cause: cause)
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
    /// A tab that is on screen again by the time of a retry keeps its page.
    /// For the automatic unload that is any tab of `visibleTabIDs`. The
    /// person's unload (`dropIfRefused`) gives way only to a window that
    /// shows the tab: a space off screen that remembers it (a favorite shown
    /// last in two spaces) kept the retry from ever running, so the page
    /// stayed loaded with its window already blank.
    @discardableResult
    func unloadEngine(_ engine: any WebEngine, tabID: Tab.ID, attempt: Int = 0, dropIfRefused: Bool = false,
                      cause: TaskManagerTabEvent.Cause = .automatic) -> Bool {
        let unloaded = { [weak self] () -> Bool in
            self?.tabsSleptByHand.remove(tabID)
            self?.taskManager.noteTabControl(.unloaded, sidebarID: tabID.uuidString, cause: cause)
            return true
        }
        guard let discarding = engine as? TabDiscarding else {
            dropEngineAsUnloaded(tabID, cause: cause)
            return true
        }
        switch discarding.discard() {
        case .discarded:
            unloadedTabIDs.remove(tabID)
            // The page is gone: the reader's answer for it is asked again when the tab loads.
            reader.pageReloading(tabID: tabID)
            return unloaded()
        case .refusedForNow where attempt < discardRetryDelays.count:
            DispatchQueue.main.asyncAfter(deadline: .now() + discardRetryDelays[attempt]) { [weak self, weak engine] in
                guard let self, let engine, !self.isOnScreenAgain(tabID, forThePersonsUnload: dropIfRefused),
                      let tab = self.store.tab(withID: tabID),
                      self.engineHost.engine(forTabID: tabID, profileID: self.profileID(for: tab)) === engine else { return }
                self.unloadEngine(engine, tabID: tabID, attempt: attempt + 1, dropIfRefused: dropIfRefused, cause: cause)
            }
            return false
        case .refusedForNow:
            // The automatic unload stops here: the page stays loaded. A page
            // that asks "Leave site?" (unsaved input) is refused every time,
            // and is never dropped behind the person's back.
            guard dropIfRefused, !isTabInAWindow(tabID) else { return false }
            dropEngineAsUnloaded(tabID, cause: cause)
            return true
        case .unsupported:
            dropEngineAsUnloaded(tabID, cause: cause)
            return true
        }
    }

    /// Tabs a window may be showing: every space's selected item and every
    /// window's own (a split's panes too); the peeked page's tab is not one of them.
    var visibleTabIDs: Set<Tab.ID> {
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

    func isTabVisible(_ id: Tab.ID) -> Bool {
        visibleTabIDs.contains(id)
    }

    /// Whether a window shows the tab now (`visibleTabIDs(in:)`: the key
    /// window's selection or another window's own, a split's panes too).
    /// Not what a space off screen would show when it comes back;
    /// `visibleTabIDs` counts that too.
    func isTabInAWindow(_ id: Tab.ID) -> Bool {
        ([nil] + store.focusedSpaceByWindow.keys.map(Optional.some)).contains { visibleTabIDs(in: $0).contains(id) }
    }

    /// Whether a refused discard's retry finds the tab back on screen (`unloadEngine`).
    private func isOnScreenAgain(_ id: Tab.ID, forThePersonsUnload: Bool) -> Bool {
        forThePersonsUnload ? isTabInAWindow(id) : isTabVisible(id)
    }

    /// The tabs on screen were just shown: they are active now, no longer
    /// unloaded, and not frozen. The engine thaws a page it shows by itself;
    /// the shell says so too, and does nothing else for a thaw: it holds no
    /// list of things a frozen page wanted, and loads nothing. Returns the tabs
    /// that were unloaded until now: their pages are coming back.
    @discardableResult
    func noteVisibleTabsShown(at date: Date = Date()) -> Set<Tab.ID> {
        var backFromUnload: Set<Tab.ID> = []
        for id in visibleTabIDs {
            tabLastShown[id] = date
            if isTabUnloaded(id) { backFromUnload.insert(id) }
            unloadedTabIDs.remove(id)
            thawTab(id, reason: .shown)
            // The history keeps it only if the tab was unloaded.
            taskManager.noteTabControl(.loaded, sidebarID: id.uuidString, cause: .shown)
        }
        return backFromUnload
    }

    /// Ends the tab's freeze request, if its engine holds one. A request the
    /// engine already ended (it thaws a page it shows) gets its log line too.
    func thawTab(_ id: Tab.ID, reason: TabFreezeJournal.ThawReason) {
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
    /// tab sleep's file log and the Task Manager's history say so. The rule
    /// and Sleep Tab both freeze through here: `byPerson` (Sleep Tab, the Task
    /// Manager's Sleep) asks with `freezeNow`, the rule with `freeze`.
    private func requestFreeze(_ id: Tab.ID, _ freezing: any TabFreezing, byPerson: Bool,
                               cause: TaskManagerTabEvent.Cause) -> Bool {
        let outcome = byPerson ? freezing.freezeNow() : freezing.freeze()
        guard outcome == .requested else { return false }
        tabSleepLog.write(tabFreezeJournal.freezeRequested(id))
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
    func tabSleepCandidates(now: Date, recordsFirstSight: Bool = true) -> [TabUnloadCandidate] {
        let visible = visibleTabIDs
        let shared = screenShares.chosenTargets.union(screenShareMarkedTabs)
        var candidates: [TabUnloadCandidate] = []
        for (id, profile, engine) in engineHost.allTabEngines() {
            guard store.tab(withID: id) != nil, profile == store.tab(withID: id).map(profileID(for:)) else { continue }
            let lastShown = tabLastShown[id] ?? now
            if recordsFirstSight { tabLastShown[id] = lastShown }
            let media = mediaState(for: id)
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
                isFrozen: (engine as? TabFreezing)?.isFreezeRequested ?? false
            ))
        }
        return candidates
    }

    /// The automatic unload (checked with auto-archive, every five minutes).
    /// A discard the engine refuses (a page with unsaved input that asks
    /// "Leave site?", playing media, a share) leaves the page loaded: this
    /// path never drops an engine that said "not now".
    @discardableResult
    func runAutoUnload(now: Date = Date()) -> [Tab.ID] {
        noteVisibleTabsShown(at: now)
        let due = TabUnloadPolicy.tabsToUnload(tabSleepCandidates(now: now), threshold: tabUnloadThreshold, now: now)
        for id in due {
            guard let tab = store.tab(withID: id), let engine = engineHost.engine(forTabID: id, profileID: profileID(for: tab)) else { continue }
            unloadEngine(engine, tabID: id, cause: .automatic)
        }
        tabLastShown = tabLastShown.filter { store.tab(withID: $0.key) != nil }
        unloadedTabIDs = unloadedTabIDs.filter { store.tab(withID: $0) != nil }
        return due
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
        // A tab slept by hand stays asleep until it is used or shown, whatever the wait says.
        for id in TabUnloadPolicy.tabsToThaw(candidates, threshold: tabFreezeThreshold, now: now)
        where !tabsSleptByHand.contains(id) || inUse.contains(id) {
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
