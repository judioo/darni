import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security PRE-video-leave-modes-tab-118.md §2 on the model: leaving a tab
/// asks the engine for Picture in Picture only for a video that plays with
/// sound, that began after the person acted on its page, in a tab the person
/// took off screen themselves. Every other case asks the engine for nothing:
/// the video stays with its strip. Checked on what the engine is asked.
@MainActor
final class VideoLeaveRulesShellTests: XCTestCase {

    // MARK: Muted

    func testAVideoWithoutSoundStaysWithItsStrip() {
        let f = VideoFixture(.pictureInPicture, plays: false)
        f.model.mediaStateByTab[f.video.id] = WebMediaState(isPlaying: true, isAudible: false, canPictureInPicture: true)
        XCTAssertEqual(f.model.videoLeaveRefusal(for: f.video.id), .silent)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [], "a muted video moved")
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id], "Controls only for this one")
        XCTAssertEqual(f.model.videoPlace(of: f.video.id), .controlsOnly)
    }

    func testAVideoInATabThePersonMutedStaysWithItsStrip() {
        let f = VideoFixture(.sidebar, sidebarVideo: true)
        f.model.muteTab(f.video.id)
        XCTAssertEqual(f.model.videoLeaveRefusal(for: f.video.id), .silent)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [])
        // Unmuted and left again: it moves.
        f.comeBack()
        f.model.toggleMute(f.video.id)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true])
    }

    // MARK: Autoplay

    func testAVideoThatStartedByItselfStaysWithItsStrip() {
        let f = VideoFixture(.pictureInPicture, personActed: false)
        XCTAssertEqual(f.engine.activationQuestions, 1, "asked when the playback started")
        XCTAssertEqual(f.model.videoLeaveRefusal(for: f.video.id), .notStartedByPerson)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [], "an autoplaying video moved")
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.video.id])

        // The person clicks somewhere on the page later; the video that started by itself is still not theirs.
        f.comeBack()
        f.engine.personActed = true
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [], "it began before the person's act")

        // Paused and played again, now on a page the person has acted on: theirs.
        f.comeBack()
        f.model.mediaStateByTab[f.video.id] = WebMediaState(isPaused: true, canPictureInPicture: true)
        XCTAssertFalse(f.model.videosStartedByPerson.contains(f.video.id))
        f.model.mediaStateByTab[f.video.id] = VideoMedia.heard
        XCTAssertEqual(f.engine.activationQuestions, 2)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true])
    }

    func testAnEngineThatCannotSayLeavesTheVideoWithItsStrip() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let video = store.addTab(kind: .today, title: "Video", url: URL(string: "https://video.test")!)
        let other = store.addTab(kind: .today, title: "News", url: URL(string: "https://news.test")!)
        store.selectTab(video.id)
        let model = VideoFixture.makeModel(store)
        let plain = PlainEngine(url: video.url)
        model.engineHost.adopt(plain, for: video, profileID: model.profileID(for: video))
        model.videoLeaveMode = .pictureInPicture
        model.loadSelectedIfNeeded()
        model.mediaStateByTab[video.id] = VideoMedia.heard
        XCTAssertEqual(model.videoLeaveRefusal(for: video.id), .notStartedByPerson, "no answer is no")
        model.noteUserInput()
        model.selectTab(other.id)
        XCTAssertTrue(model.autoPiPEnteredTabIDs.isEmpty)
    }

    func testPlayPressedInDarnisOwnControlsIsThePersonsStart() {
        let f = VideoFixture(.pictureInPicture, personActed: false, plays: false)
        f.model.mediaStateByTab[f.video.id] = WebMediaState(isPaused: true, canPictureInPicture: true)
        f.model.mediaTogglePlayPause(f.video.id)
        f.model.mediaStateByTab[f.video.id] = VideoMedia.heard
        XCTAssertEqual(f.engine.activationQuestions, 0, "the press is the person's: the page is not asked")
        XCTAssertNil(f.model.videoLeaveRefusal(for: f.video.id))
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true])

        // A press long before the playback is no start of it.
        let g = VideoFixture(.pictureInPicture, personActed: false, plays: false)
        g.model.notePersonPressedPlay(g.video.id, at: Date().addingTimeInterval(-10))
        g.model.mediaStateByTab[g.video.id] = VideoMedia.heard
        XCTAssertEqual(g.model.videoLeaveRefusal(for: g.video.id), .notStartedByPerson)
        // Nor is a press while it already plays (that press pauses).
        g.model.notePersonPressedPlay(g.video.id)
        XCTAssertTrue(g.model.personPlayRequests.isEmpty)
    }

    // MARK: A background tab

    func testAVideoInATabThatWasNeverOnScreenDoesNotMove() {
        let f = VideoFixture(.pictureInPicture, plays: false)
        // An ad starts in a tab behind the person, with sound, on a page they once clicked.
        f.model.mediaStateByTab[f.background.id] = VideoMedia.heard
        XCTAssertNil(f.model.videoLeaveRefusal(for: f.background.id), "nothing wrong with the video itself")
        f.leave()
        f.comeBack()
        f.leave()
        XCTAssertEqual(f.backgroundEngine.pipRequests, [], "a tab that was not on screen did not leave it")
        XCTAssertEqual(f.engine.pipRequests, [])
        XCTAssertEqual(f.model.mediaStrips(in: nil), [f.background.id], "it has its strip, and no more")
    }

    // MARK: A program's tab change

    func testATabChangeAProgramMakesMovesNothing() throws {
        // Whatever a program does inside `asProgram`, with the person's key fresh.
        let scripted = VideoFixture(.pictureInPicture)
        scripted.model.noteUserInput()
        scripted.model.asProgram { scripted.model.selectTab(scripted.other.id) }
        XCTAssertEqual(scripted.engine.pipRequests, [], "a scripted tab change moved the video")
        XCTAssertEqual(scripted.model.programActDepth, 0)
        XCTAssertEqual(scripted.model.mediaStrips(in: nil), [scripted.video.id])

        // A tab a page opened by itself and that takes the screen (a popup, target=_blank).
        let popup = VideoFixture(.pictureInPicture)
        popup.model.noteUserInput()
        popup.model.selectPageOpenedTab(popup.other.id, in: popup.model.store.activeSpaceID)
        XCTAssertEqual(popup.model.store.selectedTabID, popup.other.id)
        XCTAssertEqual(popup.engine.pipRequests, [], "a page's own new tab moved the video")

        // An extension activating another tab (tabs.update, tabs.create).
        for newlyOpened in [false, true] {
            let ext = VideoFixture(.sidebar, sidebarVideo: true)
            ext.model.noteUserInput()
            XCTAssertEqual(ext.model.extensionActivatedTab(ext.other.id, newlyOpened: newlyOpened), .onScreen)
            XCTAssertEqual(ext.model.store.selectedTabID, ext.other.id)
            XCTAssertEqual(ext.engine.pipRequests, [], "an extension's tab change moved the video")
        }

        // The tab was taken off screen by a program: the person switching about afterwards does not move it either.
        scripted.model.noteUserInput()
        scripted.model.selectTab(scripted.background.id)
        XCTAssertEqual(scripted.engine.pipRequests, [], "it was already off screen")
    }

    func testAProgramsRequestThatThrowsLeavesNoMark() {
        struct Stop: Error {}
        let f = VideoFixture(.pictureInPicture)
        XCTAssertThrowsError(try f.model.asProgram { throw Stop() })
        XCTAssertEqual(f.model.programActDepth, 0)
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true], "the person's own switch afterwards counts")
    }

    // MARK: The person's own act

    func testATabChangeWithNoActOfThePersonMovesNothing() {
        let quiet = VideoFixture(.pictureInPicture)
        XCTAssertNil(quiet.model.lastPersonAct)
        quiet.model.selectTab(quiet.other.id)
        XCTAssertEqual(quiet.engine.pipRequests, [], "nothing of the person's on record")

        let stale = VideoFixture(.pictureInPicture)
        stale.model.noteUserInput(at: Date().addingTimeInterval(-AutoPiPPolicy.personActWindow - 1))
        stale.model.selectTab(stale.other.id)
        XCTAssertEqual(stale.engine.pipRequests, [], "their last key was long ago")

        let swipe = VideoFixture(.pictureInPicture)
        swipe.model.notePersonAct()
        swipe.model.selectTab(swipe.other.id)
        XCTAssertEqual(swipe.engine.pipRequests, [true], "a swipe is theirs as a key is")
    }

    func testComingBackNeedsNoReason() {
        let f = VideoFixture(.pictureInPicture)
        f.leave()
        f.enterReported(live: false)
        f.model.lastPersonAct = nil
        f.model.asProgram { f.model.selectTab(f.video.id) }
        XCTAssertEqual(f.engine.pipRequests, [true, false], "the video returns to its tab whoever shows it")
    }

    // MARK: A call

    func testACallIsAskedForThePersonsActToo() {
        let tiles = WebMediaState(isPlaying: false, isAudible: false, canPictureInPicture: true)
        for acted in [true, false] {
            let f = VideoFixture(.pictureInPicture, personActed: acted, plays: false)
            f.model.mediaStateByTab[f.video.id] = tiles
            f.model.captureStateByTab[f.video.id] = MediaCaptureState(isCapturingVideo: true, isCapturingAudio: true)
            f.model.askWhetherPersonStarted(f.video.id)
            f.leave()
            XCTAssertEqual(f.engine.pipRequests, acted ? [true] : [], "person acted on the call's page: \(acted)")
        }
    }

    // MARK: A covered window

    func testACoveredWindowMovesOnlyAVideoThePersonStartedAndHears() {
        let auto = VideoFixture(.pictureInPicture, sidebarVideo: true, personActed: false)
        auto.model.handleWindowOcclusion(.fullyOccluded)
        XCTAssertNil(auto.model.livePlacementRequests[auto.video.id], "an autoplaying video stays in its page")

        let silent = VideoFixture(.pictureInPicture, sidebarVideo: true, plays: false)
        silent.model.mediaStateByTab[silent.video.id] = WebMediaState(isPlaying: true, canPictureInPicture: true)
        silent.model.handleWindowOcclusion(.fullyOccluded)
        XCTAssertNil(silent.model.livePlacementRequests[silent.video.id], "a silent one too")
    }

    // MARK: The test-only vouching

    func testVouchingStandsInForSoundAndThePersonsStartOnly() {
        let f = VideoFixture(.pictureInPicture, personActed: false, plays: false)
        f.model.mediaStateByTab[f.video.id] = WebMediaState(isPlaying: true, canPictureInPicture: true)
        XCTAssertEqual(f.model.videoLeaveRefusal(for: f.video.id), .silent)
        f.model.vouchedVideos.insert(f.video.id)
        XCTAssertNil(f.model.videoLeaveRefusal(for: f.video.id))
        // It does not stand in for the person leaving the tab.
        f.model.selectTab(f.other.id)
        XCTAssertEqual(f.engine.pipRequests, [])
        f.comeBack()
        f.model.noteUserInput()
        f.model.asProgram { f.model.selectTab(f.other.id) }
        XCTAssertEqual(f.engine.pipRequests, [])
        f.comeBack()
        f.leave()
        XCTAssertEqual(f.engine.pipRequests, [true])
    }
}
