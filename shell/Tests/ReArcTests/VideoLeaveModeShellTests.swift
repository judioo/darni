import XCTest
@testable import ReArc
@testable import SidebarModel

/// "When you leave a playing video" on the model the views read: what
/// leaving a tab asks of the engine in each mode, coming back, closing the
/// tab, the fallback while the engine has no sidebar video, the one-time
/// migration from the two old switches, and moving one video from its media
/// strip. The video here is one the person started and hears, and the person
/// leaves its tab themselves (`VideoLeaveRulesShellTests` has the refusals).
@MainActor
final class VideoLeaveModeShellTests: XCTestCase {

    // MARK: Leaving the tab, in each mode

    func testPictureInPictureLeavesTheVideoInAFloatingWindowAndReturningBringsItBack() {
        let f = VideoFixture(.pictureInPicture)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true], "leaving the playing video asked the engine for Picture in Picture")
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id])
        f.enterReported(live: false)
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .pictureInPicture)
        XCTAssertNil(f.model.livePlacements[f.video.id], "Chromium's own window: no shell placement")
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip stays beside the window")

        f.comeBack()
        XCTAssertEqual(f.engine.pipRequests, [true, false], "showing the tab again took the video out of Picture in Picture")
        XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "on screen: its strip stays")
    }

    func testControlsOnlyLeavesTheStripAndNoVideo() {
        for sidebarVideo in [false, true] {
            let f = VideoFixture(.controlsOnly, sidebarVideo: sidebarVideo)
            f.leave()
            XCTAssertEqual(f.engine.pipRequests, [], "no Picture in Picture on leaving")
            XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty)
            XCTAssertTrue(f.model.livePlacementRequests.isEmpty)
            XCTAssertEqual(f.model.videoPlace(of: f.video.id), .controlsOnly)
            XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip is the player")
            let info = f.model.mediaStripInfo(for: f.video.id)
            XCTAssertEqual(info?.isPlaying, true)
            XCTAssertEqual(info?.videoMoves, sidebarVideo ? [.pictureInPicture, .sidebar] : [.pictureInPicture],
                           "this one video can still be shown from its strip")
            f.comeBack()
            XCTAssertEqual(f.engine.pipRequests, [])
            XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "back on its tab, the strip stays")
        }
    }

    func testInTheSidebarPlaysTheVideoAboveItsStripAndReturningEndsIt() {
        let f = VideoFixture(.sidebar, sidebarVideo: true)
        XCTAssertEqual(f.model.effectiveVideoLeaveMode, .sidebar)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true], "leaving enters Picture in Picture: that is how the video gets there")
        f.enterReported(live: true)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar)
        XCTAssertEqual(f.model.effectiveLivePlacement(for: f.video.id), .sidebar)
        XCTAssertEqual(f.model.sidebarLiveVideoTabID(in: nil), f.video.id)
        XCTAssertNil(f.model.resolveLivePanelTarget(), "not in the floating panel")
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .sidebar)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the card carries the strip row")
        XCTAssertEqual(f.model.videoMoves(for: f.video.id), [.pictureInPicture, .controlsOnly])

        f.comeBack()
        XCTAssertEqual(f.engine.pipRequests, [true, false], "showing the tab again ends the sidebar video")
        f.engine.liveVideo = nil
        f.model.mediaStateByTab[f.video.id] = VideoMedia.heard
        XCTAssertNil(f.model.livePlacements[f.video.id], "the session ended")
        XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil))
    }

    func testPictureInPictureWithShellHostedVideoUsesTheFloatingPanel() {
        let f = VideoFixture(.pictureInPicture, sidebarVideo: true)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true])
        f.enterReported(live: true)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .panel)
        XCTAssertEqual(f.model.resolveLivePanelTarget(), .tab(f.video.id))
        XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil))
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .pictureInPicture)
    }

    func testASpaceSwitchIsLeavingToo() throws {
        let f = VideoFixture(.pictureInPicture)
        let work = f.model.store.addSpace(name: "Work", profileID: f.model.store.activeProfileID)
        _ = f.model.store.addTab(kind: .today, title: "Mail", url: URL(string: "https://mail.test")!, in: work.id)
        f.model.selectSpace(f.model.store.spaces[0].id)
        f.model.selectTab(f.video.id)
        f.model.notePersonAct()
        f.model.selectSpace(work.id)
        XCTAssertEqual(f.engine.pipRequests, [true], "the person's swipe to another space")
    }

    // MARK: Fallback

    func testInTheSidebarWithoutSidebarVideoIsPictureInPicture() {
        let f = VideoFixture(.sidebar, sidebarVideo: false)
        XCTAssertEqual(f.model.effectiveVideoLeaveMode, .pictureInPicture)
        XCTAssertEqual(f.model.videoLeaveMode, .sidebar, "the choice stays for the engine that can show it")
        XCTAssertEqual(VideoLeaveMode.stored(in: f.model.externalLinkDefaults), .sidebar)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true], "Picture in Picture instead")
        f.enterReported(live: false)
        XCTAssertNil(f.model.livePlacements[f.video.id])
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .pictureInPicture)
        XCTAssertEqual(f.model.videoMoves(for: f.video.id), [.controlsOnly], "no Show in Sidebar on this engine")

        // The engine gains sidebar video (an update): the stored choice takes over.
        f.model.engineHost.liveVideoSupportOverride = true
        XCTAssertEqual(f.model.effectiveVideoLeaveMode, .sidebar)
    }

    // MARK: Closing

    func testClosingTheTabRemovesItsVideoAndItsStripInEveryMode() {
        for (mode, sidebarVideo) in [(VideoLeaveMode.pictureInPicture, false), (.pictureInPicture, true), (.sidebar, true), (.controlsOnly, false)] {
            let f = VideoFixture(mode, sidebarVideo: sidebarVideo)
            f.leave()
            if mode.showsVideo { f.enterReported(live: sidebarVideo) }
            f.model.moveVideo(f.video.id, to: .pictureInPicture)
            XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])

            f.model.closeTab(f.video.id)
            XCTAssertNil(f.model.store.tab(withID: f.video.id), "\(mode): the tab closed")
            XCTAssertNil(f.model.mediaStateByTab[f.video.id], "\(mode): its media went with its engine")
            XCTAssertNil(f.model.livePlacements[f.video.id], "\(mode): no video left behind")
            XCTAssertNil(f.model.livePlacementRequests[f.video.id], "\(mode): no request left for a later video")
            XCTAssertNil(f.model.resolveLivePanelTarget(), "\(mode): the panel has nothing to show")
            XCTAssertNil(f.model.sidebarLiveVideoTabID(in: nil), "\(mode): nor the sidebar")
            XCTAssertNil(f.model.videoOrigins[f.video.id])
            XCTAssertFalse(f.model.videosStartedByPerson.contains(f.video.id))
            XCTAssertEqual(f.model.mediaStrips(in: nil), [], "\(mode): no strip")
        }
    }

    // MARK: The setting

    func testTheChoiceIsStoredAndDecidesOnlyWhatLeavingDoes() {
        let f = VideoFixture(.sidebar, sidebarVideo: true)
        XCTAssertEqual(VideoLeaveMode.stored(in: f.model.externalLinkDefaults), .sidebar)
        f.leave()
        f.enterReported(live: true)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar)

        f.model.videoLeaveMode = .controlsOnly
        XCTAssertEqual(VideoLeaveMode.stored(in: f.model.externalLinkDefaults), .controlsOnly)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar, "a video already showing stays where it is")
        f.model.videoLeaveMode = .pictureInPicture
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar)
    }

    func testACoveredWindowOpensAFloatingWindowOnlyInPictureInPictureMode() {
        for mode in VideoLeaveMode.allCases {
            let f = VideoFixture(mode, sidebarVideo: true)
            f.model.handleWindowOcclusion(.fullyOccluded)
            XCTAssertEqual(f.model.livePlacementRequests[f.video.id], mode == .pictureInPicture ? .panel : nil,
                           "\(mode): a covered window's sidebar cannot show the video, and Controls only shows none")
            f.model.handleWindowOcclusion(.visible)
        }
    }

    func testTheSiteControlsRowSaysOffForAllSitesOnlyInControlsOnly() throws {
        let f = VideoFixture(.controlsOnly)
        let site = try XCTUnwrap(SiteControlCenter.site(for: f.video.url))
        func row() -> SiteControlCenter.SettingRow? {
            f.model.siteControlSettingRows(for: f.engine, site: site).first { $0.kind == .autoPictureInPicture }
        }
        XCTAssertEqual(row()?.state, "Off for all sites")
        f.model.videoLeaveMode = .pictureInPicture
        XCTAssertEqual(row()?.state, "Allowed")
        f.model.videoLeaveMode = .sidebar
        XCTAssertEqual(row()?.state, "Allowed", "the sidebar choice (here: its Picture in Picture fallback) leaves sites their own say")
    }

    // MARK: Migration

    func testStartupMigratesTheOldSwitchesOnce() {
        func model(automatic: Bool?, embeds: Bool?, sidebarVideo: Bool) -> BrowserViewModel {
            let model = VideoFixture.makeModel(SidebarStore(spaces: [Space(name: "Main", sortRank: "a")]))
            if let automatic { model.externalLinkDefaults.set(automatic, forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey) }
            if let embeds { model.externalLinkDefaults.set(embeds, forKey: VideoLeaveMode.legacySidebarVideoKey) }
            model.engineHost.liveVideoSupportOverride = sidebarVideo
            model.migrateVideoLeaveMode()
            return model
        }
        XCTAssertEqual(model(automatic: nil, embeds: nil, sidebarVideo: false).videoLeaveMode, .pictureInPicture)
        XCTAssertEqual(model(automatic: true, embeds: nil, sidebarVideo: false).videoLeaveMode, .pictureInPicture)
        XCTAssertEqual(model(automatic: false, embeds: nil, sidebarVideo: false).videoLeaveMode, .controlsOnly)
        XCTAssertEqual(model(automatic: false, embeds: true, sidebarVideo: true).videoLeaveMode, .sidebar)
        XCTAssertEqual(model(automatic: false, embeds: true, sidebarVideo: false).videoLeaveMode, .controlsOnly,
                       "the sidebar switch on an engine without sidebar video")

        let once = model(automatic: false, embeds: nil, sidebarVideo: false)
        XCTAssertEqual(VideoLeaveMode.stored(in: once.externalLinkDefaults), .controlsOnly)
        once.videoLeaveMode = .pictureInPicture
        once.externalLinkDefaults.set(true, forKey: VideoLeaveMode.legacySidebarVideoKey)
        once.engineHost.liveVideoSupportOverride = true
        once.migrateVideoLeaveMode()
        XCTAssertEqual(once.videoLeaveMode, .pictureInPicture, "the person's later choice is never written over")
        XCTAssertEqual(VideoLeaveMode.stored(in: once.externalLinkDefaults), .pictureInPicture)
        XCTAssertEqual(once.externalLinkDefaults.object(forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey) as? Bool, false,
                       "and the old keys are never written")
    }

    /// Security PRE-video-leave-modes-tab-118.md §1: a model that is not the app's own (a
    /// test's, the self-test's) never migrates by itself, so it never writes the person's
    /// settings; and what a self-test step sets goes to the scratch domain it was given.
    func testOnlyTheAppsOwnModelMigratesAndSelfTestWritesGoToTheScratchDomain() throws {
        let personDomain = "darni-test-person-\(UUID().uuidString)"
        let person = try XCTUnwrap(UserDefaults(suiteName: personDomain))
        defer { person.removePersistentDomain(forName: personDomain) }
        person.set(false, forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey)
        let watch = SelfTestDefaultsWatch(watched: person, domain: personDomain)

        // As the self-test builds its model: init finishes startup while the model still saves to the person's store.
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-leave-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        XCTAssertFalse(model.migratesSettingsOnStartup)
        model.externalLinkDefaults = person
        model.finishStartup()
        XCTAssertNil(person.object(forKey: VideoLeaveMode.defaultsKey), "startup of a model that is not the app's wrote nothing")

        // Then the scratch domain, and a step that changes the setting and puts it back.
        let scratchDomain = "darni-selftest-settings-\(UUID().uuidString)"
        let scratch = try XCTUnwrap(UserDefaults(suiteName: scratchDomain))
        defer { scratch.removePersistentDomain(forName: scratchDomain) }
        model.externalLinkDefaults = scratch
        let before = model.videoLeaveMode
        model.videoLeaveMode = .sidebar
        model.videoLeaveMode = .controlsOnly
        XCTAssertEqual(VideoLeaveMode.stored(in: scratch), .controlsOnly)
        model.videoLeaveMode = before
        XCTAssertNil(watch.finish(), "the person's domain was never written")
        XCTAssertEqual(watch.watchedWrites, 0)
        XCTAssertNil(person.object(forKey: VideoLeaveMode.defaultsKey))
    }

    // MARK: One video, from its strip

    func testPopOutAndHideVideoWithTheEnginesOwnWindow() {
        let f = VideoFixture(.controlsOnly)
        f.leave()
        XCTAssertEqual(f.model.mediaStripInfo(for: f.video.id)?.offersPictureInPicture, true)

        f.model.moveVideo(f.video.id, to: .pictureInPicture)
        XCTAssertEqual(f.engine.pipRequests, [true])
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id], "shown for a tab that is off screen: as if leaving had put it there")
        XCTAssertTrue(f.model.livePlacementRequests.isEmpty, "no shell view to place it in")
        f.enterReported(live: false)
        XCTAssertEqual(f.model.videoMoves(for: f.video.id), [.controlsOnly])
        XCTAssertEqual(f.model.mediaStripInfo(for: f.video.id)?.offersPictureInPicture, false)

        f.model.moveVideo(f.video.id, to: .controlsOnly)
        XCTAssertEqual(f.engine.pipRequests, [true, false], "Hide Video left Picture in Picture")
        XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty)
        f.model.mediaStateByTab[f.video.id] = VideoMedia.heard
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip stays")

        f.model.moveVideo(f.video.id, to: .pictureInPicture)
        f.enterReported(live: false)
        f.comeBack()
        XCTAssertEqual(f.engine.pipRequests, [true, false, true, false], "showing the tab brings a popped-out video back")
    }

    func testShowInSidebarIsOnlyForAnEngineThatHasIt() {
        let f = VideoFixture(.controlsOnly)
        f.leave()
        XCTAssertFalse(f.model.videoMoves(for: f.video.id).contains(.sidebar))
        // Asked for anyway (a stale menu): a floating window, never a placement the engine cannot show.
        f.model.moveVideo(f.video.id, to: .sidebar)
        XCTAssertTrue(f.model.livePlacementRequests.isEmpty)
        XCTAssertEqual(f.engine.pipRequests, [true])
    }

    func testShowInSidebarPopOutAndHideVideoMoveALiveVideo() {
        let f = VideoFixture(.controlsOnly, sidebarVideo: true)
        f.leave()
        f.model.moveVideo(f.video.id, to: .sidebar)
        XCTAssertEqual(f.model.livePlacementRequests[f.video.id], .sidebar, "kept for the session the engine is starting")
        XCTAssertEqual(f.engine.pipRequests, [true])
        let hosted = f.enterReported(live: true)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar, "this video, whatever the setting says")
        XCTAssertTrue(f.model.livePlacementRequests.isEmpty)

        f.model.moveVideo(f.video.id, to: .controlsOnly)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .minimized, "hidden; the session stays")
        XCTAssertEqual(hosted?.actions, [], "nothing was closed")
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .controlsOnly)
        XCTAssertEqual(f.model.videoMoves(for: f.video.id), [.pictureInPicture, .sidebar])
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])
        f.model.moveVideo(f.video.id, to: .pictureInPicture)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .panel, "the same video, popped out")
        XCTAssertEqual(f.engine.pipRequests, [true], "no new session was asked for")

        // A request made while nothing plays in a shell view is for the next session only.
        f.engine.liveVideo = nil
        f.model.mediaStateByTab[f.video.id] = VideoMedia.heard
        f.model.moveVideo(f.video.id, to: .pictureInPicture)
        XCTAssertEqual(f.model.livePlacementRequests[f.video.id], .panel)
        f.enterReported(live: true)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .panel)
        f.engine.liveVideo = nil
        f.model.mediaStateByTab[f.video.id] = VideoMedia.heard
        f.model.videoLeaveMode = .sidebar
        f.enterReported(live: true)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar, "the next session follows the setting again")
    }

    func testATabWithSoundAloneGetsNoVideoChoices() {
        let f = VideoFixture(.pictureInPicture, sidebarVideo: true, plays: false)
        f.model.mediaStateByTab[f.video.id] = WebMediaState(isPlaying: true, isAudible: true)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [], "nothing Picture in Picture can take")
        XCTAssertEqual(f.model.mediaStripInfo(for: f.video.id)?.videoMoves, [])
    }
}
