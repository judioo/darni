import XCTest
@testable import SidebarModel

/// Wave 32: Arc's media strip rules (MINI-PLAYER.md §3.2) and the live
/// video's placement and size.
final class Wave32MediaControlsTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    private let playing = WebMediaState(isPlaying: true, isAudible: true)
    private let paused = WebMediaState(isPaused: true)

    /// The owner's report on 2103: the tab on screen has its strip too, so
    /// the strips are every tab that plays (Arc's has none while on screen).
    func testAPlayingTabHasItsStripWhereverItIs() {
        var model = MediaControlsModel()
        model.update(media: [a: playing])
        XCTAssertEqual(model.strips(), [a], "from the moment it plays, on screen or not")
        XCTAssertTrue(model.contains(a))
        model.update(media: [a: playing, b: playing])
        XCTAssertEqual(model.strips(), [b, a], "nothing about which one is looked at changes the list")
    }

    func testAPausedStripStaysAndAnEndedSessionRemovesIt() {
        var model = MediaControlsModel()
        model.update(media: [a: playing])
        model.update(media: [a: paused])
        XCTAssertEqual(model.strips(), [a], "pause keeps the strip, with the play glyph")
        model.update(media: [a: .silent])
        XCTAssertEqual(model.strips(), [], "the session ended")
        model.update(media: [a: paused])
        XCTAssertEqual(model.strips(), [], "a paused tab that never played here has no strip")
    }

    func testClosingTheTabRemovesItsStrip() {
        var model = MediaControlsModel()
        model.update(media: [a: playing, b: playing])
        model.update(media: [b: playing])
        XCTAssertFalse(model.contains(a))
        XCTAssertEqual(model.strips(), [b])
    }

    func testCloseHidesTheStripUntilTheTabPlaysAgain() {
        var model = MediaControlsModel()
        model.update(media: [a: playing])
        model.dismiss(a)
        XCTAssertEqual(model.strips(), [])
        model.update(media: [a: playing])
        XCTAssertEqual(model.strips(), [], "still the same playback")
        model.update(media: [a: paused])
        model.update(media: [a: playing])
        XCTAssertEqual(model.strips(), [a], "playing again brings it back")
    }

    // MARK: - Every source has a strip (owner report 2026-12-05, Darni 2103)

    func testSeveralSourcesStackNewestFirstAndNoneIsDropped() {
        var model = MediaControlsModel()
        model.update(media: [a: playing])
        model.update(media: [a: playing, b: playing])
        model.update(media: [a: playing, b: playing, c: playing])
        model.update(media: [a: playing, b: playing, c: playing, d: playing])
        XCTAssertEqual(model.strips(), [d, c, b, a], "most recently started first, and all four")
        model.update(media: [a: paused, b: playing, c: playing, d: playing])
        model.update(media: [a: playing, b: playing, c: playing, d: playing])
        XCTAssertEqual(model.strips(), [a, d, c, b], "resuming makes it the most recent")
        XCTAssertEqual(model.order, [a, d, c, b])
    }

    /// The cut to three took the strip of the one tab still making sound:
    /// music first, then three videos watched and paused.
    func testATabStillPlayingKeepsItsStripBehindThreeNewerPausedOnes() {
        var model = MediaControlsModel()
        model.update(media: [a: playing])
        for started in [b, c, d] {
            var media = [a: playing, b: WebMediaState.silent, c: .silent, d: .silent]
            for id in [b, c, d] where model.contains(id) { media[id] = paused }
            media[started] = playing
            model.update(media: media)
            media[started] = paused
            model.update(media: media)
        }
        XCTAssertEqual(model.strips(), [d, c, b, a])
        XCTAssertTrue(model.strips().contains(a), "the tab that plays has its strip")
    }

    /// Three tabs with sound, one of them a page that names no track (a
    /// plain <audio>: no title, artist or album from the page): a strip each.
    func testThreeAudibleTabsEachHaveAStripWithOrWithoutTrackMetadata() {
        let named = WebMediaState(isPlaying: true, isAudible: true, title: "Track", artist: "Artist", album: "Album")
        let unnamed = WebMediaState(isPlaying: true, isAudible: true)
        XCTAssertNil(unnamed.title)
        var model = MediaControlsModel()
        model.update(media: [a: named])
        model.update(media: [a: named, b: named])
        model.update(media: [a: named, b: named, c: unnamed])
        XCTAssertEqual(model.strips(), [c, b, a], "the one without metadata started last, so it is in front")
        model.update(media: [a: named, c: unnamed])
        XCTAssertEqual(model.strips(), [c, a], "one of the named ones closed: the unnamed one is still there")
        model.update(media: [c: unnamed])
        XCTAssertEqual(model.strips(), [c], "and when it is the only one playing")
    }

    func testOrderIsByStartNeverBySite() {
        // The same three tabs started in each of the six orders: the strips follow the starts.
        let ids = [a, b, c]
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            var model = MediaControlsModel()
            var media: [UUID: WebMediaState] = [:]
            for index in order {
                media[ids[index]] = playing
                model.update(media: media)
            }
            XCTAssertEqual(model.strips(), order.reversed().map { ids[$0] })
        }
        // Seen playing in one snapshot: by tab id, the same on every launch.
        var together = MediaControlsModel()
        together.update(media: [a: playing, b: playing, c: playing])
        XCTAssertEqual(together.strips(), ids.sorted { $0.uuidString > $1.uuidString })
    }

    func testTheClosedPileDrawsThreeAndTheOpenListHasEveryStrip() {
        XCTAssertEqual((0 ... 6).map(MediaStripPile.drawnClosed), [0, 1, 2, 3, 3, 3, 3], "the front card and at most two edges")
        XCTAssertEqual((0 ... 6).map(MediaStripPile.scrolls), [false, false, false, false, false, true, true])
        XCTAssertEqual(MediaStripPile.openHeight(of: 0), 0)
        XCTAssertEqual(MediaStripPile.openHeight(of: 1), 75)
        XCTAssertEqual(MediaStripPile.openHeight(of: 4), 4 * 75 + 3 * 6, "four cards open in full")
        XCTAssertEqual(MediaStripPile.openHeight(of: 5), 4 * 81 + 37.5, "five scroll: four and half of the fifth")
        XCTAssertEqual(MediaStripPile.openHeight(of: 30), MediaStripPile.openHeight(of: 5), "and the list grows no taller")
    }

    func testMediaKeysGoToTheMostRecentlyStartedTabThatSounds() {
        var model = MediaControlsModel()
        var media = [a: playing]
        model.update(media: media)
        media[b] = playing
        model.update(media: media)
        media[c] = playing
        model.update(media: media)
        func primary(selected: UUID?) -> UUID? {
            MediaSessionRouting.primaryMediaTab(mediaByTab: media, selectedTabID: selected, order: model.order)
        }
        XCTAssertEqual(primary(selected: a), a, "the selected tab when it plays")
        XCTAssertEqual(primary(selected: d), c, "else the most recent start")
        media[c] = paused
        model.update(media: media)
        XCTAssertEqual(primary(selected: nil), b, "a paused one is passed over")
        // With no order given the answer is still the same on every call and launch.
        let ids = [a, b, c, d]
        let all = Dictionary(uniqueKeysWithValues: ids.map { ($0, playing) })
        XCTAssertEqual(MediaSessionRouting.primaryMediaTab(mediaByTab: all, selectedTabID: nil),
                       ids.min { $0.uuidString < $1.uuidString })
    }

    // MARK: - Sound with no media session

    private let soundOnly = WebMediaState(isAudible: true)

    func testSoundWithNoSessionGetsAStripOnceItHasLasted() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var model = MediaControlsModel()
        let next = model.update(media: [a: soundOnly], now: start)
        XCTAssertEqual(model.strips(), [], "not at the first sound: a ping makes no strip")
        XCTAssertEqual(next, start.addingTimeInterval(MediaControlsModel.soundOnlyAfter), "the model says when to look again")
        XCTAssertNotNil(model.update(media: [a: soundOnly], now: start.addingTimeInterval(1.9)))
        XCTAssertEqual(model.strips(), [])
        XCTAssertNil(model.update(media: [a: soundOnly], now: start.addingTimeInterval(2)), "nothing left to wait for")
        XCTAssertEqual(model.strips(), [a])
        XCTAssertEqual(model.entries.first?.isSoundOnly, true)
    }

    func testAPingMakesNoStrip() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var model = MediaControlsModel()
        model.update(media: [a: soundOnly], now: start)
        XCTAssertNil(model.update(media: [a: .silent], now: start.addingTimeInterval(1)), "over before it lasted: nothing to wait for")
        model.update(media: [a: .silent], now: start.addingTimeInterval(10))
        XCTAssertEqual(model.strips(), [])
        // A second ping later starts its own count.
        model.update(media: [a: soundOnly], now: start.addingTimeInterval(11))
        model.update(media: [a: soundOnly], now: start.addingTimeInterval(12))
        XCTAssertEqual(model.strips(), [])
    }

    func testASoundOnlyStripLingersAfterTheSoundStopsAndGoesWithItsTab() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var model = MediaControlsModel()
        model.update(media: [a: soundOnly], now: start)
        model.update(media: [a: soundOnly], now: start.addingTimeInterval(2))
        let quiet = start.addingTimeInterval(60)
        XCTAssertEqual(model.update(media: [a: .silent], now: quiet), quiet.addingTimeInterval(MediaControlsModel.soundOnlyLinger))
        XCTAssertEqual(model.strips(), [a], "sound that comes and goes keeps its strip")
        XCTAssertNil(model.update(media: [a: soundOnly], now: quiet.addingTimeInterval(3)), "it sounds again: no deadline")
        model.update(media: [a: .silent], now: quiet.addingTimeInterval(4))
        model.update(media: [a: .silent], now: quiet.addingTimeInterval(8.9))
        XCTAssertEqual(model.strips(), [a], "the linger counts from the last time it went quiet")
        XCTAssertNil(model.update(media: [a: .silent], now: quiet.addingTimeInterval(9)))
        XCTAssertEqual(model.strips(), [])

        model.update(media: [b: soundOnly], now: start)
        model.update(media: [b: soundOnly], now: start.addingTimeInterval(2))
        model.update(media: [b: .silent], now: start.addingTimeInterval(3))
        XCTAssertEqual(model.strips(), [b])
        XCTAssertNil(model.update(media: [:], now: start.addingTimeInterval(3)))
        XCTAssertEqual(model.strips(), [], "a closed tab's strip does not linger")
    }

    func testASessionThatEndsStillTakesItsStripAtOnce() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var model = MediaControlsModel()
        model.update(media: [a: playing], now: start)
        XCTAssertEqual(model.entries.first?.isSoundOnly, false)
        XCTAssertNil(model.update(media: [a: .silent], now: start.addingTimeInterval(1)))
        XCTAssertEqual(model.strips(), [], "no linger for a session: only for sound alone")
    }

    func testASoundOnlyTabThatStartsASessionIsAnOrdinaryEntryAndTheNewest() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var model = MediaControlsModel()
        model.update(media: [a: soundOnly, b: playing], now: start)
        model.update(media: [a: soundOnly, b: playing], now: start.addingTimeInterval(2))
        XCTAssertEqual(model.strips(), [a, b], "sound that lasted is the most recent start")
        model.update(media: [a: soundOnly, b: playing, c: playing], now: start.addingTimeInterval(3))
        model.update(media: [a: playing, b: playing, c: playing], now: start.addingTimeInterval(4))
        XCTAssertEqual(model.strips(), [a, c, b])
        XCTAssertEqual(model.entries.first, MediaControlsModel.Entry(tabID: a))
        XCTAssertNil(model.update(media: [a: .silent, b: playing, c: playing], now: start.addingTimeInterval(5)))
        XCTAssertEqual(model.strips(), [c, b], "and ends as a session does")
    }

    /// Three tabs sound at once: two sessions and a page with none (the brief's "every audible tab").
    func testEveryAudibleTabHasAStripSessionOrNot() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var model = MediaControlsModel()
        let media = [a: playing, b: WebMediaState(isPlaying: true, isAudible: true, title: "Named"), c: soundOnly]
        model.update(media: media, now: start)
        model.update(media: media, now: start.addingTimeInterval(MediaControlsModel.soundOnlyAfter))
        XCTAssertEqual(Set(model.strips()), [a, b, c])
        XCTAssertEqual(model.strips().first, c)
    }

    func testAFloatingPanelSuppressesItsStripAndMinimizeBringsItBack() {
        var model = MediaControlsModel()
        model.update(media: [a: playing])
        XCTAssertTrue(LiveVideoPlacement.panel.suppressesStrip)
        XCTAssertEqual(model.strips(suppressed: [a]), [])
        XCTAssertFalse(LiveVideoPlacement.minimized.suppressesStrip)
        // "Open Picture in Picture" in the strip (Arc `isBackToPIPButtonEnabled`): a minimized video can pop out again.
        XCTAssertTrue(VideoLeaveMode.moves(from: .current(isPictureInPicture: true, placement: .minimized),
                                           canShowVideo: true, sidebarVideoAvailable: true).contains(.pictureInPicture))
    }

    func testPlacementFollowsTheSettingAndNeedsAVisibleSidebar() {
        XCTAssertEqual(LiveVideoPlacement.initial(mode: .sidebar), .sidebar)
        XCTAssertEqual(LiveVideoPlacement.initial(mode: .pictureInPicture), .panel, "Arc mode")
        XCTAssertEqual(LiveVideoPlacement.initial(mode: .controlsOnly), .panel, "a video started by hand: the floating panel")
        XCTAssertEqual(LiveVideoPlacement.initial(mode: .sidebar, requested: .panel), .panel, "Open Picture in Picture")
        XCTAssertEqual(LiveVideoPlacement.initial(mode: .pictureInPicture, requested: .sidebar), .sidebar, "Show in Sidebar")
        XCTAssertEqual(LiveVideoPlacement.sidebar.effective(sidebarVisible: false), .panel)
        XCTAssertEqual(LiveVideoPlacement.minimized.effective(sidebarVisible: false), .minimized)
    }

    func testTheLiveVideoIsSixteenByNineAtTheSidebarWidth() {
        XCTAssertEqual(LiveVideoLayout.videoHeight(sidebarWidth: 228, naturalSize: nil), 119, "212 pt wide")
        XCTAssertEqual(LiveVideoLayout.videoHeight(sidebarWidth: 228, naturalSize: (1920, 1080)), 119)
        XCTAssertEqual(LiveVideoLayout.videoHeight(sidebarWidth: 228, naturalSize: (300, 528)), 160, "portrait clamps")
        XCTAssertEqual(LiveVideoLayout.videoHeight(sidebarWidth: 120, naturalSize: nil), 90)
    }

    func testOlderMediaSnapshotsDecodeWithoutTheWave32Fields() throws {
        let json = #"{"isPlaying":false,"isAudible":false,"canPictureInPicture":true}"#
        let state = try JSONDecoder().decode(WebMediaState.self, from: Data(json.utf8))
        XCTAssertFalse(state.isPaused)
        XCTAssertFalse(state.canNextTrack)
        XCTAssertFalse(state.hasLiveVideo)
        XCTAssertTrue(state.canPictureInPicture)
    }
}
