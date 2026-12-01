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
        let visible = visibleTabIDs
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
            media: mediaStateByTab,
            hosts: hosts,
            autoEntered: autoPiPEnteredTabIDs,
            inCall: Set(captureStateByTab.filter(\.value.isCapturingCallMedia).keys),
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
