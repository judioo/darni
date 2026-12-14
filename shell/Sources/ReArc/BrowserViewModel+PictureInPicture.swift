import AppKit
import SidebarModel

/// Picture in Picture, printing and PDF export commands, and what happens to
/// a playing video when you switch away from its tab (`VideoLeaveMode`).
extension BrowserViewModel {
    // MARK: - When you leave a playing video

    /// The engine can show a tab's video in a shell view (the sidebar card
    /// and the shell's floating panel): Chromium `pip_embedded`.
    var supportsSidebarVideo: Bool { engineHost.supportsLiveVideo }

    /// The setting as it works now: the sidebar needs an engine that shows video there.
    var effectiveVideoLeaveMode: VideoLeaveMode {
        videoLeaveMode.effective(sidebarVideoAvailable: supportsSidebarVideo)
    }

    /// Once, when startup knows what the engine can do: the choice the two
    /// old switches stood for becomes the stored one.
    func migrateVideoLeaveMode() {
        if let migrated = VideoLeaveMode.migrate(in: externalLinkDefaults, sidebarVideoAvailable: supportsSidebarVideo) {
            videoLeaveMode = migrated
        }
    }

    // MARK: - Whose act (security PRE-video-leave-modes-tab-118.md §2)

    /// Runs what a page, an extension or another app asked for. A tab that
    /// leaves the screen inside it was not left by the person, so its video
    /// stays with its strip.
    func asProgram<T>(_ body: () throws -> T) rethrows -> T {
        programActDepth += 1
        defer { programActDepth -= 1 }
        return try body()
    }

    /// A swipe of the person's in a Darni window (keys and buttons come
    /// through `noteUserInput`).
    func notePersonAct(at now: Date = Date()) { lastPersonAct = now }

    /// The tab change happening now is the person's own: their key, button or
    /// swipe in a Darni window came less than `AutoPiPPolicy.personActWindow`
    /// ago, and no program's request is being carried out.
    func isPersonsAct(at now: Date = Date()) -> Bool {
        programActDepth == 0 && AutoPiPPolicy.isPersonsAct(lastAct: lastPersonAct, now: now)
    }

    /// Why this tab's video may not leave its page by itself; nil when it may.
    func videoLeaveRefusal(for tabID: Tab.ID) -> AutoPiPPolicy.Refusal? {
        AutoPiPPolicy.refusal(state: mediaForLeaving[tabID],
                              inCall: captureStateByTab[tabID]?.isCapturingCallMedia == true,
                              isMutedByPerson: tabMuteModel.userMutedTabIDs.contains(tabID),
                              startedByPerson: videosStartedByPerson.contains(tabID) || vouchedVideos.contains(tabID))
    }

    /// The media the leave rules read: the engines' own, with sound for the
    /// videos a test vouches for (`vouchedVideos`).
    private var mediaForLeaving: [Tab.ID: WebMediaState] {
        guard !vouchedVideos.isEmpty else { return mediaStateByTab }
        var media = mediaStateByTab
        for id in vouchedVideos { media[id]?.isAudible = true }
        return media
    }

    /// Follows playback starting and stopping. A playback that starts is the
    /// person's when they pressed play in Darni's own controls just before,
    /// or when the engine says the person had acted on that page by then
    /// (sticky user activation). One that starts with neither (autoplay) is
    /// not, until it stops and starts again.
    func notePlaybackChanges(from old: [Tab.ID: WebMediaState]) {
        for id in videosStartedByPerson where mediaStateByTab[id]?.isPlaying != true && captureStateByTab[id] == nil {
            videosStartedByPerson.remove(id)
        }
        for id in personPlayRequests.keys where mediaStateByTab[id] == nil { personPlayRequests[id] = nil }
        // The site a video belonged to when it left its page (`videoPageCommitted`).
        for (id, state) in mediaStateByTab where (state.isPictureInPicture || state.hasLiveVideo) && videoOrigins[id] == nil {
            guard let tab = store.tab(withID: id) else { continue }
            videoOrigins[id] = VideoSourceLabel.origin(of: liveEngine(for: id)?.currentURL ?? tab.url)
        }
        for id in old.keys where mediaStateByTab[id]?.isPictureInPicture != true && mediaStateByTab[id]?.hasLiveVideo != true {
            videoOrigins[id] = nil
        }
        for (id, state) in mediaStateByTab where state.isPlaying && old[id]?.isPlaying != true {
            if let pressed = personPlayRequests.removeValue(forKey: id), Date().timeIntervalSince(pressed) < AutoPiPPolicy.personActWindow {
                videosStartedByPerson.insert(id)
            } else {
                askWhetherPersonStarted(id)
            }
        }
    }

    /// Asks the tab's engine whether the person has acted on its page. An
    /// engine that cannot say leaves the video with its strip.
    func askWhetherPersonStarted(_ tabID: Tab.ID) {
        guard let engine = liveEngine(for: tabID) as? PageActivationReporting,
              activationQuestionsPending.insert(tabID).inserted else { return }
        engine.hasPersonActivation { [weak self] acted in
            guard let self else { return }
            self.activationQuestionsPending.remove(tabID)
            guard acted else { return }
            let stillOn = self.mediaStateByTab[tabID]?.isPlaying == true || self.captureStateByTab[tabID] != nil
            if stillOn { self.videosStartedByPerson.insert(tabID) }
        }
    }

    /// The tabs a person can see now: each window's own selected tab (or the
    /// panes of its split) in the space that window shows. Not `tabIDsShownOrRemembered`,
    /// which also counts the selected tab of every other space: those stay
    /// loaded, but nobody is looking at them, so switching space is leaving
    /// a tab as much as switching tab is.
    var onScreenTabIDs: Set<Tab.ID> {
        var shown = visibleTabIDs(in: nil)
        for window in store.focusedSpaceByWindow.keys { shown.formUnion(visibleTabIDs(in: window)) }
        return shown
    }

    // MARK: - Picture in Picture

    func isPictureInPicture(_ tabID: Tab.ID) -> Bool {
        mediaState(for: tabID).isPictureInPicture
    }

    /// The page the PiP, print and export commands act on (key private window, else the focused tab).
    var pageCommandEngine: (any WebEngine)? {
        keyPrivateWindow?.engine ?? focusedEngine
    }

    /// The command and menu item: the selected tab's video in or out of PiP.
    func togglePictureInPicture() {
        if let id = store.selectedTabID, keyPrivateWindow == nil {
            setPictureInPicture(!isPictureInPicture(id), tabID: id)
        } else if let engine = pageCommandEngine {
            engine.setPictureInPicture(!engine.mediaState.isPictureInPicture)
        }
    }

    func setPictureInPicture(_ active: Bool, tabID: Tab.ID) {
        guard let pid = store.tab(withID: tabID).map(profileID(for:)),
              let engine = engineHost.engine(forTabID: tabID, profileID: pid) else { return }
        // A manual choice: switching back no longer ends this PiP.
        autoPiPEnteredTabIDs.remove(tabID)
        engine.setPictureInPicture(active)
    }

    /// A tab switch (`AutoPiPPolicy.tabSwitchPlan`): the tab you left with a
    /// playing video, or in a call, goes into PiP unless the setting is
    /// Controls only, and a tab put there this way comes back when you show
    /// it again. Where the video then shows (a floating window or the
    /// sidebar) is `reconcileLivePlacements`'s, from the same setting.
    func applyAutoPiPOnTabSwitch(now: Date = Date()) {
        let visible = onScreenTabIDs
        let previous = pipVisibleTabIDs
        pipVisibleTabIDs = visible
        guard visible != previous else { return }
        var hosts: [Tab.ID: String] = [:]
        for id in previous.union(visible) {
            guard let tab = store.tab(withID: id) else { continue }
            let engine = engineHost.engine(forTabID: id, profileID: profileID(for: tab))
            hosts[id] = (engine?.currentURL ?? tab.url).host()
        }
        let plan = AutoPiPPolicy.tabSwitchPlan(
            previouslyVisible: previous,
            nowVisible: visible,
            media: mediaForLeaving,
            hosts: hosts,
            autoEntered: autoPiPEnteredTabIDs,
            inCall: Set(captureStateByTab.filter(\.value.isCapturingCallMedia).keys),
            startedByPerson: videosStartedByPerson.union(vouchedVideos),
            mutedByPerson: tabMuteModel.userMutedTabIDs,
            leftByPerson: isPersonsAct(at: now),
            isEnabled: effectiveVideoLeaveMode.showsVideo,
            settings: store.autoPiPPolicy,
            now: now
        )
        for id in plan.exit {
            autoPiPEnteredTabIDs.remove(id)
            liveEngine(for: id)?.setPictureInPicture(false)
        }
        if let id = plan.enter, let engine = liveEngine(for: id) {
            autoPiPEnteredTabIDs.insert(id)
            engine.setPictureInPicture(true)
        }
    }


    /// PiP's back-to-tab button (Chromium phase 2): show that tab in its space.
    func revealTab(showing engine: AnyObject) {
        guard let id = engineHost.tabID(showing: engine) else { return }
        revealTab(id)
    }

    /// Brings `id` on screen wherever it is (`showTab`), for PiP's back-to-tab
    /// and an extension's activation. Coming back to a tab is not a switch
    /// away from it: no automatic PiP for the tab left now.
    func revealTab(_ id: Tab.ID) {
        autoPiPEnteredTabIDs.remove(id)
        showTab(id)
    }

    // MARK: - Printing (Chromium ABI 1.28, WebKit printOperation)

    func printPage() {
        guard let page = pageCommandEngine as? PagePrinting else { return }
        PagePrinter.shared.print(page)
    }

    func exportPageAsPDF() {
        guard let page = pageCommandEngine as? PagePrinting else { return }
        PagePrinter.shared.exportPDF(page)
    }
}
