import XCTest
@testable import SidebarModel

/// When a video may leave its page by itself (security
/// PRE-video-leave-modes-tab-118.md §2): only one that plays with sound, that
/// began after the person acted on its page, in a tab the person took off
/// screen themselves. Each refusal leaves the video with its strip. And the
/// line Darni writes beside a video that is out of its page (§3, §4).
final class VideoLeaveRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let video = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let other = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    private let background = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
    private let heard = WebMediaState(isPlaying: true, isAudible: true, canPictureInPicture: true)

    private func plan(media: [UUID: WebMediaState], started: Set<UUID>, muted: Set<UUID> = [], byPerson: Bool = true,
                      inCall: Set<UUID> = [], from previous: Set<UUID>? = nil, to visible: Set<UUID>? = nil) -> AutoPiPTabSwitchPlan {
        AutoPiPPolicy.tabSwitchPlan(
            previouslyVisible: previous ?? [video], nowVisible: visible ?? [other], media: media,
            hosts: [video: "video.test", other: "news.test", background: "ads.test"],
            autoEntered: [], inCall: inCall, startedByPerson: started, mutedByPerson: muted, leftByPerson: byPerson,
            isEnabled: true, settings: AutoPiPPolicyState(), now: now
        )
    }

    func testAVideoThePersonStartedAndHearsLeavesWithThem() {
        XCTAssertEqual(plan(media: [video: heard], started: [video]).enter, video)
        XCTAssertNil(AutoPiPPolicy.refusal(state: heard, inCall: false, isMutedByPerson: false, startedByPerson: true))
    }

    // MARK: The refusals

    func testAMutedVideoStaysWithItsStrip() {
        var silent = heard
        silent.isAudible = false
        XCTAssertNil(plan(media: [video: silent], started: [video]).enter, "the page plays it without sound")
        XCTAssertEqual(AutoPiPPolicy.refusal(state: silent, inCall: false, isMutedByPerson: false, startedByPerson: true), .silent)
        XCTAssertNil(plan(media: [video: heard], started: [video], muted: [video]).enter, "the person muted its tab")
        XCTAssertEqual(AutoPiPPolicy.refusal(state: heard, inCall: false, isMutedByPerson: true, startedByPerson: true), .silent)
    }

    func testAnAutoplayingVideoStaysWithItsStrip() {
        XCTAssertNil(plan(media: [video: heard], started: []).enter, "it began with no act of the person on that page")
        XCTAssertEqual(AutoPiPPolicy.refusal(state: heard, inCall: false, isMutedByPerson: false, startedByPerson: false), .notStartedByPerson)
    }

    func testABackgroundTabsVideoNeverMoves() {
        // The person goes from the video's tab... no: from a quiet tab to another; a third tab plays behind them.
        XCTAssertNil(plan(media: [background: heard], started: [background], from: [other], to: [video]).enter,
                     "a tab that was not on screen did not leave it")
        // Nor does it ride along when another tab is left.
        var silent = heard
        silent.isAudible = false
        XCTAssertNil(plan(media: [video: silent, background: heard], started: [video, background]).enter,
                     "the tab left is silent; the one playing was never on screen")
    }

    func testATabChangeAProgramMadeMovesNothing() {
        XCTAssertNil(plan(media: [video: heard], started: [video], byPerson: false).enter,
                     "a page, an extension or another app took the tab off screen")
        // Coming back needs no reason: the video returns to its tab whoever shows it.
        var inPiP = heard
        inPiP.isPictureInPicture = true
        let back = AutoPiPPolicy.tabSwitchPlan(
            previouslyVisible: [other], nowVisible: [video], media: [video: inPiP], hosts: [video: "video.test"],
            autoEntered: [video], startedByPerson: [], mutedByPerson: [], leftByPerson: false,
            isEnabled: true, settings: AutoPiPPolicyState(), now: now)
        XCTAssertEqual(back.exit, [video])
    }

    func testNothingToShowIsRefusedFirst() {
        XCTAssertEqual(AutoPiPPolicy.refusal(state: nil, inCall: false, isMutedByPerson: false, startedByPerson: true), .noVideo)
        XCTAssertEqual(AutoPiPPolicy.refusal(state: WebMediaState(isPlaying: true, isAudible: true), inCall: false,
                                             isMutedByPerson: false, startedByPerson: true), .noVideo, "sound alone")
        var paused = heard
        paused.isPlaying = false
        XCTAssertEqual(AutoPiPPolicy.refusal(state: paused, inCall: false, isMutedByPerson: false, startedByPerson: true), .noVideo)
        var inPiP = heard
        inPiP.isPictureInPicture = true
        XCTAssertEqual(AutoPiPPolicy.refusal(state: inPiP, inCall: false, isMutedByPerson: false, startedByPerson: true), .noVideo)
    }

    func testACallStandsForTheSoundButNotForThePersonsAct() {
        let tiles = WebMediaState(isPlaying: false, isAudible: false, canPictureInPicture: true)
        XCTAssertNil(AutoPiPPolicy.refusal(state: tiles, inCall: true, isMutedByPerson: true, startedByPerson: true),
                     "camera or microphone live: its tiles need not play or sound")
        XCTAssertEqual(AutoPiPPolicy.refusal(state: tiles, inCall: true, isMutedByPerson: false, startedByPerson: false), .notStartedByPerson)
        XCTAssertEqual(plan(media: [video: tiles], started: [video], inCall: [video]).enter, video)
        XCTAssertNil(plan(media: [video: tiles], started: [video], byPerson: false, inCall: [video]).enter)
    }

    func testACoveredWindowAsksTheSameOfTheVideo() {
        func decision(_ refusal: AutoPiPPolicy.Refusal?) -> AutoPiPDecision {
            AutoPiPPolicy.shouldAutoPiP(host: "video.test", occlusionState: .fullyOccluded, now: now, refusal: refusal, settings: AutoPiPPolicyState())
        }
        XCTAssertEqual(decision(nil), .trigger)
        XCTAssertEqual(decision(.silent), .suppress(reason: "no sound"))
        XCTAssertEqual(decision(.notStartedByPerson), .suppress(reason: "not started by the person"))
        XCTAssertEqual(decision(.noVideo), .suppress(reason: "no playing video"))
    }

    // MARK: The person's act

    func testAnActCountsForTwoSecondsAndNeverWithoutOne() {
        XCTAssertFalse(AutoPiPPolicy.isPersonsAct(lastAct: nil, now: now), "no key, button or swipe on record")
        XCTAssertTrue(AutoPiPPolicy.isPersonsAct(lastAct: now, now: now))
        XCTAssertTrue(AutoPiPPolicy.isPersonsAct(lastAct: now.addingTimeInterval(-1.9), now: now))
        XCTAssertFalse(AutoPiPPolicy.isPersonsAct(lastAct: now.addingTimeInterval(-2), now: now))
        XCTAssertFalse(AutoPiPPolicy.isPersonsAct(lastAct: now.addingTimeInterval(5), now: now), "a clock that went back is not an act")
    }

    // MARK: Where a video comes from

    func testTheSourceLineIsThePagesHostAndNothingThePageSays() {
        XCTAssertEqual(VideoSourceLabel(url: URL(string: "https://www.youtube.com/watch?v=1")).text, "youtube.com")
        XCTAssertEqual(VideoSourceLabel(url: URL(string: "http://old.example/video")).text, "http://old.example", "an insecure page says so")
        XCTAssertEqual(VideoSourceLabel(url: URL(string: "https://localhost:8443/x")).text, "localhost:8443")
        XCTAssertEqual(VideoSourceLabel(url: URL(string: "file:///Users/someone/clip.html")).text, "A file on this Mac")
        XCTAssertEqual(VideoSourceLabel(url: URL(string: "about:blank")).text, "A page without a site")
        XCTAssertEqual(VideoSourceLabel(url: URL(string: "data:text/html,<title>youtube.com</title>")).text, "A page without a site")
        XCTAssertEqual(VideoSourceLabel(url: nil).text, "No address")
        let long = VideoSourceLabel(url: URL(string: "https://accounts.google.com.verify-session.signin.evil.example/")).site
        XCTAssertTrue(long.hasSuffix("evil.example") && long.count <= 36, "a long host keeps its real site: \(long)")
    }

    func testAPrivateWindowAndAContainerAreNamedFirst() {
        let url = URL(string: "https://video.test/")
        XCTAssertEqual(VideoSourceLabel(url: url, context: .privateWindow).text, "Private · video.test")
        XCTAssertEqual(VideoSourceLabel(url: url, context: .container("Mail")).text, "Mail · video.test")
        XCTAssertEqual(VideoSourceLabel(url: url).context, nil)
    }

    func testTheOriginIsSchemeHostAndPort() {
        func origin(_ text: String) -> String { VideoSourceLabel.origin(of: URL(string: text)) }
        XCTAssertEqual(origin("https://Video.Test/a?b#c"), "https://video.test")
        XCTAssertEqual(origin("https://video.test/other"), origin("https://video.test/"))
        XCTAssertNotEqual(origin("https://video.test/"), origin("http://video.test/"), "another scheme is another origin")
        XCTAssertNotEqual(origin("https://video.test/"), origin("https://video.test:8443/"))
        XCTAssertNotEqual(origin("https://video.test/"), origin("https://www.video.test/"))
        XCTAssertEqual(origin("about:blank"), "about:")
        XCTAssertEqual(VideoSourceLabel.origin(of: nil), "")
    }
}
