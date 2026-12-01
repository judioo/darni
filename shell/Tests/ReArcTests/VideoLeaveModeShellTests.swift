import XCTest
@testable import ReArc
@testable import SidebarModel

/// "When you leave a playing video" on the model the views read: what
/// leaving a tab does in each mode, coming back, closing the tab, the
/// fallback while the engine has no sidebar video, the one-time migration
/// from the two old switches, and moving one video from its media strip.
@MainActor
final class VideoLeaveModeShellTests: XCTestCase {

    private struct Fixture {
        let model: BrowserViewModel
        let video: SidebarModel.Tab
        let other: SidebarModel.Tab
    }

    /// What a page with a playing video reports, and what it reports once in
    /// Picture in Picture: in the engine's own window, or as a live video in a shell view.
    private let playing = WebMediaState(isPlaying: true, isAudible: true, canPictureInPicture: true)
    private let inOwnWindow = WebMediaState(isPlaying: true, isAudible: true, canPictureInPicture: true, isPictureInPicture: true)
    private let inShellView = WebMediaState(isPlaying: true, isAudible: true, canPictureInPicture: true, isPictureInPicture: true,
                                            hasLiveVideo: true)

    private func makeModel(_ store: SidebarStore) -> BrowserViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-leave-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-leave-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-leave-links-\(UUID().uuidString)")!
        return model
    }

    /// The video's tab on screen with its engine and a playing video, and another tab to leave for.
    private func makeFixture(_ mode: VideoLeaveMode, sidebarVideo: Bool) -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let video = store.addTab(kind: .today, title: "Video", url: URL(string: "https://video.test")!)
        let other = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
        store.selectTab(video.id)
        let model = makeModel(store)
        model.engineHost.liveVideoSupportOverride = sidebarVideo
        model.videoLeaveMode = mode
        model.loadSelectedIfNeeded()
        model.mediaStateByTab[video.id] = playing
        return Fixture(model: model, video: video, other: other)
    }

    // MARK: Leaving the tab, in each mode

    func testPictureInPictureLeavesTheVideoInAFloatingWindowAndReturningBringsItBack() {
        let f = makeFixture(.pictureInPicture, sidebarVideo: false)
        f.model.selectTab(f.other.id)
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id], "leaving the playing video asked for Picture in Picture")
        f.model.mediaStateByTab[f.video.id] = inOwnWindow
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .pictureInPicture)
        XCTAssertNil(f.model.livePlacements[f.video.id], "Chromium's own window: no shell placement")
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip stays beside the window")

        f.model.selectTab(f.video.id)
        XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty, "showing the tab again took the video out of Picture in Picture")
        XCTAssertEqual(f.model.mediaStrips(in: nil), [], "on screen: no strip")
    }

    func testControlsOnlyLeavesTheStripAndNoVideo() {
        for sidebarVideo in [false, true] {
            let f = makeFixture(.controlsOnly, sidebarVideo: sidebarVideo)
            f.model.selectTab(f.other.id)
            XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty, "no Picture in Picture on leaving")
            XCTAssertTrue(f.model.livePlacementRequests.isEmpty)
            XCTAssertEqual(f.model.videoPlace(of: f.video.id), .controlsOnly)
            XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip is the player")
            let info = f.model.mediaStripInfo(for: f.video.id)
            XCTAssertEqual(info?.isPlaying, true)
            XCTAssertEqual(info?.videoMoves, sidebarVideo ? [.pictureInPicture, .sidebar] : [.pictureInPicture],
                           "this one video can still be shown from its strip")
            f.model.selectTab(f.video.id)
            XCTAssertEqual(f.model.mediaStrips(in: nil), [], "back on its tab")
        }
    }

    func testInTheSidebarPlaysTheVideoAboveItsStripAndReturningEndsIt() {
        let f = makeFixture(.sidebar, sidebarVideo: true)
        XCTAssertEqual(f.model.effectiveVideoLeaveMode, .sidebar)
        f.model.selectTab(f.other.id)
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id], "leaving enters Picture in Picture: that is how the video gets there")
        f.model.mediaStateByTab[f.video.id] = inShellView
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar)
        XCTAssertEqual(f.model.effectiveLivePlacement(for: f.video.id), .sidebar)
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .sidebar)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the card carries the strip row")
        XCTAssertEqual(f.model.videoMoves(for: f.video.id), [.pictureInPicture, .controlsOnly])

        f.model.selectTab(f.video.id)
        XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty, "showing the tab again ends the sidebar video")
        f.model.mediaStateByTab[f.video.id] = playing
        XCTAssertNil(f.model.livePlacements[f.video.id], "the session ended")
    }

    func testPictureInPictureWithShellHostedVideoUsesTheFloatingPanel() {
        let f = makeFixture(.pictureInPicture, sidebarVideo: true)
        f.model.selectTab(f.other.id)
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id])
        f.model.mediaStateByTab[f.video.id] = inShellView
        XCTAssertEqual(f.model.livePlacements[f.video.id], .panel)
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .pictureInPicture)
    }

    // MARK: Fallback

    func testInTheSidebarWithoutSidebarVideoIsPictureInPicture() {
        let f = makeFixture(.sidebar, sidebarVideo: false)
        XCTAssertEqual(f.model.effectiveVideoLeaveMode, .pictureInPicture)
        XCTAssertEqual(f.model.videoLeaveMode, .sidebar, "the choice stays for the engine that can show it")
        XCTAssertEqual(VideoLeaveMode.stored(in: f.model.externalLinkDefaults), .sidebar)
        f.model.selectTab(f.other.id)
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id], "Picture in Picture instead")
        f.model.mediaStateByTab[f.video.id] = inOwnWindow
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
            let f = makeFixture(mode, sidebarVideo: sidebarVideo)
            f.model.selectTab(f.other.id)
            if mode.showsVideo { f.model.mediaStateByTab[f.video.id] = sidebarVideo ? inShellView : inOwnWindow }
            f.model.moveVideo(f.video.id, to: .pictureInPicture)
            XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])

            f.model.closeTab(f.video.id)
            XCTAssertNil(f.model.store.tab(withID: f.video.id), "\(mode): the tab closed")
            XCTAssertNil(f.model.mediaStateByTab[f.video.id], "\(mode): its media went with its engine")
            XCTAssertNil(f.model.livePlacements[f.video.id], "\(mode): no video left behind")
            XCTAssertNil(f.model.livePlacementRequests[f.video.id], "\(mode): no request left for a later video")
            XCTAssertEqual(f.model.mediaStrips(in: nil), [], "\(mode): no strip")
        }
    }

    // MARK: The setting

    func testTheChoiceIsStoredAndDecidesOnlyWhatLeavingDoes() {
        let f = makeFixture(.sidebar, sidebarVideo: true)
        XCTAssertEqual(VideoLeaveMode.stored(in: f.model.externalLinkDefaults), .sidebar)
        f.model.selectTab(f.other.id)
        f.model.mediaStateByTab[f.video.id] = inShellView
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar)

        f.model.videoLeaveMode = .controlsOnly
        XCTAssertEqual(VideoLeaveMode.stored(in: f.model.externalLinkDefaults), .controlsOnly)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar, "a video already showing stays where it is")
        f.model.videoLeaveMode = .pictureInPicture
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar)
    }

    func testACoveredWindowOpensAFloatingWindowOnlyInPictureInPictureMode() {
        for mode in VideoLeaveMode.allCases {
            let f = makeFixture(mode, sidebarVideo: true)
            f.model.handleWindowOcclusion(.fullyOccluded)
            XCTAssertEqual(f.model.livePlacementRequests[f.video.id], mode == .pictureInPicture ? .panel : nil,
                           "\(mode): a covered window's sidebar cannot show the video, and Controls only shows none")
            f.model.handleWindowOcclusion(.visible)
        }
    }

    func testTheSiteControlsRowSaysOffForAllSitesOnlyInControlsOnly() throws {
        let f = makeFixture(.controlsOnly, sidebarVideo: false)
        let engine = try XCTUnwrap(f.model.liveEngine(for: f.video.id))
        let site = try XCTUnwrap(SiteControlCenter.site(for: f.video.url))
        func row() -> SiteControlCenter.SettingRow? {
            f.model.siteControlSettingRows(for: engine, site: site).first { $0.kind == .autoPictureInPicture }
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
            let model = makeModel(SidebarStore(spaces: [Space(name: "Main", sortRank: "a")]))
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
        XCTAssertEqual(once.videoLeaveMode, .pictureInPicture, "the old keys are never read again")
        XCTAssertEqual(once.externalLinkDefaults.object(forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey) as? Bool, false,
                       "and never written")
    }

    // MARK: One video, from its strip

    func testPopOutAndHideVideoWithTheEnginesOwnWindow() {
        let f = makeFixture(.controlsOnly, sidebarVideo: false)
        f.model.selectTab(f.other.id)
        XCTAssertEqual(f.model.mediaStripInfo(for: f.video.id)?.offersPictureInPicture, true)

        f.model.moveVideo(f.video.id, to: .pictureInPicture)
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id], "shown for a tab that is off screen: as if leaving had put it there")
        XCTAssertTrue(f.model.livePlacementRequests.isEmpty, "no shell view to place it in")
        f.model.mediaStateByTab[f.video.id] = inOwnWindow
        XCTAssertEqual(f.model.videoMoves(for: f.video.id), [.controlsOnly])
        XCTAssertEqual(f.model.mediaStripInfo(for: f.video.id)?.offersPictureInPicture, false)

        f.model.moveVideo(f.video.id, to: .controlsOnly)
        XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty, "Hide Video left Picture in Picture")
        f.model.mediaStateByTab[f.video.id] = playing
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "the strip stays")

        f.model.moveVideo(f.video.id, to: .pictureInPicture)
        f.model.mediaStateByTab[f.video.id] = inOwnWindow
        f.model.selectTab(f.video.id)
        XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty, "showing the tab brings a popped-out video back")
    }

    func testShowInSidebarIsOnlyForAnEngineThatHasIt() {
        let f = makeFixture(.controlsOnly, sidebarVideo: false)
        f.model.selectTab(f.other.id)
        XCTAssertFalse(f.model.videoMoves(for: f.video.id).contains(.sidebar))
        // Asked for anyway (a stale menu): a floating window, never a placement the engine cannot show.
        f.model.moveVideo(f.video.id, to: .sidebar)
        XCTAssertTrue(f.model.livePlacementRequests.isEmpty)
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id])
    }

    func testShowInSidebarPopOutAndHideVideoMoveALiveVideo() {
        let f = makeFixture(.controlsOnly, sidebarVideo: true)
        f.model.selectTab(f.other.id)
        f.model.moveVideo(f.video.id, to: .sidebar)
        XCTAssertEqual(f.model.livePlacementRequests[f.video.id], .sidebar, "kept for the session the engine is starting")
        XCTAssertEqual(f.model.autoPiPEnteredTabIDs, [f.video.id])
        f.model.mediaStateByTab[f.video.id] = inShellView
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar, "this video, whatever the setting says")
        XCTAssertTrue(f.model.livePlacementRequests.isEmpty)

        f.model.moveVideo(f.video.id, to: .controlsOnly)
        XCTAssertEqual(f.model.livePlacements[f.video.id], .minimized, "hidden; the session stays")
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .controlsOnly)
        XCTAssertEqual(f.model.videoMoves(for: f.video.id), [.pictureInPicture, .sidebar])
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])

        // A request made while nothing plays in a shell view is for the next session only.
        f.model.mediaStateByTab[f.video.id] = playing
        f.model.moveVideo(f.video.id, to: .pictureInPicture)
        XCTAssertEqual(f.model.livePlacementRequests[f.video.id], .panel)
        f.model.mediaStateByTab[f.video.id] = inShellView
        XCTAssertEqual(f.model.livePlacements[f.video.id], .panel)
        f.model.mediaStateByTab[f.video.id] = playing
        f.model.videoLeaveMode = .sidebar
        f.model.mediaStateByTab[f.video.id] = inShellView
        XCTAssertEqual(f.model.livePlacements[f.video.id], .sidebar, "the next session follows the setting again")
    }

    func testATabWithSoundAloneGetsNoVideoChoices() {
        let f = makeFixture(.pictureInPicture, sidebarVideo: true)
        f.model.mediaStateByTab[f.video.id] = WebMediaState(isPlaying: true, isAudible: true)
        f.model.selectTab(f.other.id)
        XCTAssertTrue(f.model.autoPiPEnteredTabIDs.isEmpty, "nothing Picture in Picture can take")
        XCTAssertEqual(f.model.mediaStripInfo(for: f.video.id)?.videoMoves, [])
    }
}
