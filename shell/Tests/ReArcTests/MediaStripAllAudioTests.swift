import XCTest
@testable import ReArc
@testable import SidebarModel

/// The owner's report on Darni 2103 (2026-12-05): three tabs played music, two
/// of a video site and one of a music shop, and the sidebar's players were
/// only ever the video site's two. The shop's tab was the tab on screen,
/// which has no player (Arc's rule, kept by the owner on 2026-12-06). Every
/// tab that plays off screen has its player, in the order they started,
/// with no count that drops one.
final class MediaStripAllAudioTests: XCTestCase {

    private struct Fixture {
        let model: BrowserViewModel
        let space: Space
        let reading: SidebarModel.Tab
        let firstVideo: SidebarModel.Tab
        let secondVideo: SidebarModel.Tab
        let shop: SidebarModel.Tab
    }

    private func makeModel(_ store: SidebarStore) -> BrowserViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-all-audio-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-all-audio-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-all-audio-links-\(UUID().uuidString)")!
        // Players only, so each test reads the strips and no video leaves its page.
        model.videoLeaveMode = .controlsOnly
        return model
    }

    /// One space as in the recording: a page to read, two tabs of a video site and a music shop's album page.
    private func makeFixture() -> Fixture {
        let space = Space(name: "Music", sortRank: "a")
        let store = SidebarStore(spaces: [space])
        let reading = store.addTab(kind: .today, title: "Reading", url: URL(string: "https://reading.test")!, in: space.id)
        let firstVideo = store.addTab(kind: .today, title: "Rooftop mix", url: URL(string: "https://videos.test/watch?v=1")!, in: space.id)
        let secondVideo = store.addTab(kind: .today, title: "Live set", url: URL(string: "https://videos.test/watch?v=2")!, in: space.id)
        let shop = store.addTab(kind: .today, title: "An album", url: URL(string: "https://artist.records.test/album/4")!, in: space.id)
        store.selectSpace(space.id)
        store.selectTab(reading.id)
        return Fixture(model: makeModel(store), space: space, reading: reading, firstVideo: firstVideo, secondVideo: secondVideo, shop: shop)
    }

    /// A video site's session: it names its track and has a picture.
    private let video = WebMediaState(isPlaying: true, isAudible: true, title: "A mix", artist: "A channel", canPictureInPicture: true)
    /// A plain `<audio>` element: a session that plays, and nothing from the page about the track.
    private let plainAudio = WebMediaState(isPlaying: true, isAudible: true)

    // MARK: Every tab that plays

    func testThreeTabsPlayingEachHaveAPlayerTheOneWithoutMetadataToo() throws {
        let f = makeFixture()
        f.model.mediaStateByTab[f.firstVideo.id] = video
        f.model.mediaStateByTab[f.secondVideo.id] = video
        f.model.mediaStateByTab[f.shop.id] = plainAudio
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.shop.id, f.secondVideo.id, f.firstVideo.id], "all three, the last started in front")

        // Its player is named by the tab and its favicon's token, which no page metadata is needed for.
        let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.shop.id))
        XCTAssertEqual(info.title, "An album")
        XCTAssertEqual(info.site, "artist.records.test")
        XCTAssertEqual(info.faviconToken, f.shop.faviconToken)
        XCTAssertTrue(info.isPlaying)
        XCTAssertEqual(info.location, "Music")
    }

    /// The report itself: three play, the shop's tab is the one on screen, two players show.
    /// Stopping or closing the others changes nothing for the tab in front; leaving it does.
    func testThreePlayingWithOneOnScreenShowTwoPlayers() {
        let f = makeFixture()
        f.model.mediaStateByTab[f.firstVideo.id] = video
        f.model.mediaStateByTab[f.secondVideo.id] = video
        f.model.mediaStateByTab[f.shop.id] = plainAudio
        f.model.selectTab(f.shop.id)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.secondVideo.id, f.firstVideo.id], "three play, two show: the third is on screen")
        f.model.mediaStateByTab[f.firstVideo.id] = WebMediaState(isPaused: true, title: "A mix")
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.secondVideo.id, f.firstVideo.id], "one stopped: still not the tab in front")
        f.model.closeTab(f.firstVideo.id)
        f.model.closeTab(f.secondVideo.id)
        XCTAssertEqual(f.model.store.selectedTabID, f.shop.id)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [], "the only one playing is on screen: no player")
        f.model.selectTab(f.reading.id)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.shop.id], "another tab in front: its player is there")
        // The same holds for a video site's tab in front.
        f.model.mediaStateByTab[f.reading.id] = video
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.shop.id])
    }

    func testStoppingOrClosingTheOthersLeavesTheShopsPlayer() {
        let f = makeFixture()
        f.model.mediaStateByTab[f.firstVideo.id] = video
        f.model.mediaStateByTab[f.secondVideo.id] = video
        f.model.mediaStateByTab[f.shop.id] = plainAudio
        f.model.mediaStateByTab[f.firstVideo.id] = WebMediaState(isPaused: true, title: "A mix")
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.shop.id, f.secondVideo.id, f.firstVideo.id], "a paused one keeps its place")
        f.model.closeTab(f.firstVideo.id)
        f.model.closeTab(f.secondVideo.id)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.shop.id], "the only one playing")
    }

    func testSixTabsPlayingHaveSixPlayersMostRecentlyStartedFirst() {
        let f = makeFixture()
        let store = f.model.store
        var started: [SidebarModel.Tab.ID] = []
        // Hosts in an order that is neither their start order nor its reverse.
        for host in ["m.test", "a.test", "z.test", "c.test", "videos.test", "b.test"] {
            let tab = store.addTab(kind: .today, title: host, url: URL(string: "https://\(host)/")!, in: f.space.id)
            f.model.mediaStateByTab[tab.id] = host == "c.test" ? plainAudio : video
            started.insert(tab.id, at: 0)
        }
        store.selectTab(f.reading.id)
        XCTAssertEqual(f.model.mediaStrips(in: nil), started, "none dropped, and no site first")
        XCTAssertEqual(f.model.mediaStrips(in: nil).count, 6)
        XCTAssertTrue(MediaStripPile.scrolls(6), "the open list scrolls at this length")
    }

    /// The cut to three: music left playing, then three videos watched and paused.
    func testTheTabStillPlayingKeepsItsPlayerBehindThreePausedVideos() {
        let f = makeFixture()
        let store = f.model.store
        f.model.mediaStateByTab[f.shop.id] = plainAudio
        var videos = [f.firstVideo.id, f.secondVideo.id]
        videos.append(store.addTab(kind: .today, title: "Third", url: URL(string: "https://videos.test/watch?v=3")!, in: f.space.id).id)
        store.selectTab(f.reading.id)
        for id in videos {
            f.model.mediaStateByTab[id] = video
            f.model.mediaStateByTab[id] = WebMediaState(isPaused: true, title: "A mix")
        }
        XCTAssertEqual(f.model.mediaStrips(in: nil), videos.reversed() + [f.shop.id])
    }

    func testTheMediaKeysTabIsTheMostRecentlyStartedNotAnArbitraryOne() {
        let f = makeFixture()
        f.model.mediaStateByTab[f.firstVideo.id] = video
        f.model.mediaStateByTab[f.shop.id] = plainAudio
        f.model.mediaStateByTab[f.secondVideo.id] = video
        func keysTab() -> SidebarModel.Tab.ID? {
            MediaSessionRouting.primaryMediaTab(mediaByTab: f.model.mediaStateByTab, selectedTabID: f.model.store.selectedTabID,
                                                order: f.model.mediaControls.order)
        }
        XCTAssertEqual(keysTab(), f.secondVideo.id)
        f.model.mediaStateByTab[f.secondVideo.id] = WebMediaState(isPaused: true)
        XCTAssertEqual(keysTab(), f.shop.id, "the shop's page, though a video site's tab still plays")
    }
    // MARK: Sound with no media session

    @MainActor
    func testATabThatOnlySoundsGetsAPlayerThatMutesItAndGoesBackToIt() throws {
        let f = makeFixture()
        f.model.mediaStateByTab[f.shop.id] = WebMediaState(isAudible: true)
        XCTAssertEqual(f.model.mediaStrips(in: nil), [], "not at the first sound")
        XCTAssertNotNil(f.model.mediaControlsRecheck, "the model looks again by itself when the sound has lasted")
        f.model.followMediaControls(now: Date().addingTimeInterval(MediaControlsModel.soundOnlyAfter + 0.5))
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.shop.id])
        XCTAssertNil(f.model.mediaControlsRecheck, "and has nothing more to wait for")

        let info = try XCTUnwrap(f.model.mediaStripInfo(for: f.shop.id))
        XCTAssertEqual(info.title, "An album")
        XCTAssertFalse(info.canPlayPause, "no session: nothing to pause")
        XCTAssertEqual(DarniMenuTesting.titles(MediaStripMenu.items(for: info, model: f.model)),
                       ["Back to Tab", "Mute", "—", "Close Mini Player"])
        f.model.goToMediaTab(f.shop.id)
        XCTAssertEqual(f.model.store.selectedTabID, f.shop.id)
    }

    func testAPlayersPlayButtonWorksOnlyWithASession() throws {
        let f = makeFixture()
        f.model.mediaStateByTab[f.firstVideo.id] = video
        XCTAssertTrue(try XCTUnwrap(f.model.mediaStripInfo(for: f.firstVideo.id)).canPlayPause)
        f.model.mediaStateByTab[f.firstVideo.id] = WebMediaState(isPaused: true)
        XCTAssertTrue(try XCTUnwrap(f.model.mediaStripInfo(for: f.firstVideo.id)).canPlayPause, "paused: Play brings it back")
    }

    /// A call's far end is sound with no session too, and a call has its card, not a strip.
    func testACallThatSoundsKeepsItsCallCard() {
        let f = makeFixture()
        f.model.captureStateByTab[f.shop.id] = MediaCaptureState(isCapturingVideo: false, isCapturingAudio: true)
        f.model.mediaStateByTab[f.shop.id] = WebMediaState(isAudible: true)
        f.model.followMediaControls(now: Date().addingTimeInterval(MediaControlsModel.soundOnlyAfter + 0.5))
        XCTAssertEqual(f.model.mediaStrips(in: nil), [])
        XCTAssertEqual(f.model.callCards(in: nil), [f.shop.id])
    }
}
