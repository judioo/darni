import XCTest
@testable import ReArc
@testable import SidebarModel

/// Wave 32: Arc's media strip in the sidebar and ReArc's live video
/// placement (ABI 1.43 `pip_embedded`), on the model the views read.
final class Wave32ShellTests: XCTestCase {

    private func makeModel(_ configure: (SidebarStore) -> Void = { _ in }) -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        configure(store)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-w32-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-w32-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-w32-links-\(UUID().uuidString)")!
        model.videoLeaveMode = .controlsOnly
        return model
    }

    func testCapabilitiesGateEmbeddedVideoOnABI143WithPictureInPicture() {
        let all: (String) -> Bool = { _ in true }
        let saved = ChromiumCapabilities.hostsLiveVideo
        defer { ChromiumCapabilities.hostsLiveVideo = saved }
        // An engine whose embedded video is drawn below its view (every one before tab/118): off.
        let before118: (String) -> Bool = { $0 != ChromiumCapabilities.pipEmbeddedInViewFeature }
        ChromiumCapabilities.hostsLiveVideo = nil
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 81, hasFeature: before118).pipEmbedded,
                       "off until the engine presents the embedded video in its view")
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 81, hasFeature: before118).pipEmbeddedInView)
        XCTAssertTrue(ChromiumCapabilities(abiMinorVersion: 81, hasFeature: before118).summary.contains("pip_embedded=0"))
        // The engine that says its picture lands in the view: on, with no defaults key.
        let fixed = ChromiumCapabilities(abiMinorVersion: 81, hasFeature: all)
        XCTAssertTrue(fixed.pipEmbedded && fixed.pipEmbeddedInView)
        XCTAssertTrue(fixed.summary.contains("pip_embedded_in_view=1"))
        // The defaults key overrides both ways: off for a fixed engine, on to work on one that is not.
        ChromiumCapabilities.hostsLiveVideo = false
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 81, hasFeature: all).pipEmbedded, "ReArcHostsLiveVideo NO")
        ChromiumCapabilities.hostsLiveVideo = true
        XCTAssertTrue(ChromiumCapabilities(abiMinorVersion: 81, hasFeature: before118).pipEmbedded, "ReArcHostsLiveVideo YES")
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 42, hasFeature: all).pipEmbedded)
        let current = ChromiumCapabilities(abiMinorVersion: 43, hasFeature: all)
        XCTAssertTrue(current.pipEmbedded)
        XCTAssertTrue(current.summary.contains("pip_embedded=1"))
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 43, hasFeature: { $0 != "picture_in_picture" }).pipEmbedded,
                       "the overlay only exists for PiP the bridge admits")
    }

    func testMediaEventsCarryPauseAndTrackAvailability() {
        var snapshot = ChromiumMediaSnapshot(playback: 1, audible: false, hasMetadata: true, title: "Song", artist: nil, album: nil)
        snapshot.actions = ChromiumMediaMapping.nextTrackBit
        let paused = ChromiumMediaMapping.apply(snapshot, to: .silent)
        XCTAssertTrue(paused.isPaused)
        XCTAssertFalse(paused.isPlaying)
        XCTAssertTrue(paused.canNextTrack)
        XCTAssertFalse(paused.canPreviousTrack)
        snapshot.actions = nil
        let legacy = ChromiumMediaMapping.apply(snapshot, to: .silent)
        XCTAssertTrue(legacy.canNextTrack && legacy.canPreviousTrack, "below ABI 1.43 the engine rejects an unsupported skip itself")
    }

    func testTheStripShowsWhileTheTabPlaysOnScreenOrHiddenAndStaysWhenPaused() {
        var a: Tab!
        var b: Tab!
        let model = makeModel { store in
            a = store.addTab(kind: .today, title: "Music", url: URL(string: "https://music.test")!)
            b = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
            store.selectTab(a.id)
        }
        model.mediaStateByTab[a.id] = WebMediaState(isPlaying: true, isAudible: true)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id], "on screen too (owner report on 2103)")
        model.selectTab(b.id)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id])
        model.mediaStateByTab[a.id] = WebMediaState(isPaused: true)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id], "a paused strip stays")
        XCTAssertEqual(model.mediaStripInfo(for: a.id)?.isPlaying, false)
        XCTAssertEqual(model.mediaStripInfo(for: a.id)?.canPreviousTrack, false)
        model.closeMediaStrip(a.id)
        XCTAssertEqual(model.mediaStrips(in: nil), [])
        model.mediaStateByTab[a.id] = WebMediaState(isPlaying: true)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id], "playing again brings it back")
        model.mediaStateByTab[a.id] = nil
        XCTAssertEqual(model.mediaStrips(in: nil), [], "the tab's engine went away")
    }

    func testALiveVideoStartsInTheSidebarOrThePanelAndMinimizesIntoItsStrip() {
        var a: Tab!
        var b: Tab!
        let model = makeModel { store in
            a = store.addTab(kind: .today, title: "Video", url: URL(string: "https://video.test")!)
            b = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
            store.selectTab(b.id)
        }
        model.engineHost.liveVideoSupportOverride = true
        model.videoLeaveMode = .sidebar
        model.mediaStateByTab[a.id] = WebMediaState(isPlaying: true, canPictureInPicture: true, isPictureInPicture: true, hasLiveVideo: true)
        XCTAssertEqual(model.livePlacements[a.id], .sidebar)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id], "the sidebar card carries the strip row")
        model.isSidebarVisible = false
        XCTAssertEqual(model.effectiveLivePlacement(for: a.id), .panel, "no sidebar on screen: the panel")
        model.isSidebarVisible = true

        model.popOutLiveVideo(a.id)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id], "no panel on screen yet: the strip stays")
        model.livePanelTabID = a.id
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id], "the strip stays beside the panel: the panel may present black")
        model.livePanelTabID = nil
        model.minimizeLiveVideo(a.id)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id])
        XCTAssertEqual(model.mediaStripInfo(for: a.id)?.offersPictureInPicture, true, "Open Picture in Picture")
        model.openPictureInPicture(a.id)
        XCTAssertEqual(model.livePlacements[a.id], .minimized, "no engine video here, so nothing to pop back")

        model.mediaStateByTab[a.id]?.hasLiveVideo = false
        XCTAssertNil(model.livePlacements[a.id], "the session ended")
        model.videoLeaveMode = .pictureInPicture
        model.mediaStateByTab[a.id]?.hasLiveVideo = true
        XCTAssertEqual(model.livePlacements[a.id], .panel, "Arc mode: the floating panel")
        XCTAssertEqual(VideoLeaveMode.stored(in: model.externalLinkDefaults), .pictureInPicture)
    }

    func testTheSidebarVideoCardHidesItsVideoLikeAWindowsMinimizeButton() {
        XCTAssertEqual(LiveVideoControls.moves(for: .sidebar), [.pictureInPicture, .controlsOnly])
        XCTAssertEqual(LiveVideoControls.moves(for: .panel), [.sidebar, .controlsOnly])
        XCTAssertEqual(LiveVideoControls.symbol(for: .controlsOnly), "minus")
        XCTAssertEqual(LiveVideoControls.help(for: .controlsOnly), "Hide Video")
        XCTAssertEqual(LiveVideoControls.help(for: .pictureInPicture), "Open Picture in Picture")

        var a: Tab!
        let model = makeModel { store in
            a = store.addTab(kind: .today, title: "Video", url: URL(string: "https://video.test")!)
            let b = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
            store.selectTab(b.id)
        }
        model.engineHost.liveVideoSupportOverride = true
        model.videoLeaveMode = .sidebar
        model.mediaStateByTab[a.id] = WebMediaState(isPlaying: true, canPictureInPicture: true, isPictureInPicture: true, hasLiveVideo: true)
        XCTAssertEqual(model.livePlacements[a.id], .sidebar)
        XCTAssertEqual(model.videoPlace(of: a.id), .sidebar)

        // The card's "–": the video leaves the sidebar, the session and the strip stay.
        model.moveVideo(a.id, to: LiveVideoControls.moves(for: .sidebar).last!)
        XCTAssertEqual(model.livePlacements[a.id], .minimized)
        XCTAssertEqual(model.videoPlace(of: a.id), .controlsOnly)
        XCTAssertEqual(model.mediaStrips(in: nil), [a.id], "the strip row stays")
        XCTAssertEqual(model.videoMoves(for: a.id), [.pictureInPicture, .sidebar], "the strip brings it back")
        XCTAssertEqual(model.videoLeaveMode, .sidebar, "hiding one video leaves the setting alone")
        // Back in the sidebar needs an engine video: the self-test's live video step.
    }
}
