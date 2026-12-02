import XCTest
@testable import SidebarModel

/// "When you leave a playing video": Picture in Picture, in the sidebar or
/// the controls alone. The one choice that replaced two switches, its
/// migration from them, the fallback while the engine cannot show sidebar
/// video, and the places one video can be moved to from its strip.
final class VideoLeaveModeTests: XCTestCase {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "rearc-video-leave-\(UUID().uuidString)")!
    }

    func testTheThreeChoicesAndTheirNames() {
        XCTAssertEqual(VideoLeaveMode.allCases, [.pictureInPicture, .sidebar, .controlsOnly])
        XCTAssertEqual(VideoLeaveMode.allCases.map(\.title), ["Picture in Picture", "In the sidebar", "Controls only"])
        XCTAssertEqual(VideoLeaveMode.allCases.map(\.moveTitle), ["Pop Out", "Show in Sidebar", "Hide Video"])
        XCTAssertEqual(VideoLeaveMode.settingLabel, "When you leave a playing video")
        XCTAssertEqual(VideoLeaveMode.defaultValue, .pictureInPicture, "as the old switch's default")
        XCTAssertEqual(VideoLeaveMode.allCases.map(\.showsVideo), [true, true, false])
    }

    // MARK: Fallback

    func testTheSidebarFallsBackToPictureInPictureWhileTheEngineCannotShowItThere() {
        XCTAssertEqual(VideoLeaveMode.sidebar.effective(sidebarVideoAvailable: false), .pictureInPicture)
        XCTAssertEqual(VideoLeaveMode.sidebar.effective(sidebarVideoAvailable: true), .sidebar)
        for available in [false, true] {
            XCTAssertEqual(VideoLeaveMode.pictureInPicture.effective(sidebarVideoAvailable: available), .pictureInPicture)
            XCTAssertEqual(VideoLeaveMode.controlsOnly.effective(sidebarVideoAvailable: available), .controlsOnly,
                           "Controls only never becomes a window")
        }
    }

    func testSettingsShowsTheSidebarChoiceOffWithAReason() {
        let without = VideoLeaveMode.options(sidebarVideoAvailable: false)
        XCTAssertEqual(without.map(\.mode), VideoLeaveMode.allCases, "the choice stays in the list")
        XCTAssertEqual(without.map(\.isEnabled), [true, false, true])
        XCTAssertEqual(without[1].title, "In the sidebar (not available yet)")
        let with = VideoLeaveMode.options(sidebarVideoAvailable: true)
        XCTAssertEqual(with.map(\.isEnabled), [true, true, true])
        XCTAssertEqual(with.map(\.title), VideoLeaveMode.allCases.map(\.title))
    }

    func testTheNoteSaysWhatHappensAndWhyAStoredSidebarChoiceIsNotInEffect() {
        XCTAssertEqual(VideoLeaveMode.sidebar.settingDetail(sidebarVideoAvailable: false),
                       "Darni can’t show video in the sidebar yet, so the video moves to a floating window.")
        XCTAssertEqual(VideoLeaveMode.sidebar.settingDetail(sidebarVideoAvailable: true),
                       "The video plays in the sidebar, above its controls.")
        XCTAssertEqual(VideoLeaveMode.pictureInPicture.settingDetail(sidebarVideoAvailable: false), "The video moves to a floating window.")
        XCTAssertEqual(VideoLeaveMode.controlsOnly.settingDetail(sidebarVideoAvailable: false),
                       "No video. Play, pause, skip and mute stay in the sidebar.")
    }

    // MARK: Migration

    func testTheOldSwitchesBecomeOneChoice() {
        func migrated(_ automatic: Bool?, _ embeds: Bool?, _ available: Bool) -> VideoLeaveMode {
            VideoLeaveMode.migrated(automaticPictureInPicture: automatic, embedsVideoInSidebar: embeds, sidebarVideoAvailable: available)
        }
        XCTAssertEqual(migrated(nil, nil, false), .pictureInPicture, "a new install: the old switch was on by default")
        XCTAssertEqual(migrated(true, nil, false), .pictureInPicture)
        XCTAssertEqual(migrated(false, nil, false), .controlsOnly, "the switch off was the strip alone")
        XCTAssertEqual(migrated(false, false, true), .controlsOnly)
        for automatic in [nil, true, false] as [Bool?] {
            XCTAssertEqual(migrated(automatic, true, true), .sidebar, "Play video in the sidebar, on an engine that shows it")
        }
        XCTAssertEqual(migrated(true, true, false), .pictureInPicture, "the sidebar switch without sidebar video: the other switch decides")
        XCTAssertEqual(migrated(false, true, false), .controlsOnly, "and what the person sees today stays")
    }

    func testMigrationRunsOnceAndLeavesTheOldKeysAlone() {
        let suite = defaults()
        suite.set(false, forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey)
        XCTAssertEqual(VideoLeaveMode.load(from: suite), .controlsOnly, "read from the old switch before anything is stored")
        XCTAssertNil(VideoLeaveMode.stored(in: suite), "reading stores nothing")

        XCTAssertEqual(VideoLeaveMode.migrate(in: suite, sidebarVideoAvailable: false), .controlsOnly)
        XCTAssertEqual(suite.string(forKey: VideoLeaveMode.defaultsKey), "controlsOnly")
        XCTAssertEqual(suite.object(forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey) as? Bool, false,
                       "an older build still reads its own key")

        // Later changes to the old keys (an older build ran in between) change nothing.
        suite.set(true, forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey)
        suite.set(true, forKey: VideoLeaveMode.legacySidebarVideoKey)
        XCTAssertNil(VideoLeaveMode.migrate(in: suite, sidebarVideoAvailable: true), "once")
        XCTAssertEqual(VideoLeaveMode.load(from: suite), .controlsOnly)
    }

    func testMigrationTakesTheSidebarOnlyWhenTheEngineShowsVideoThere() {
        let with = defaults(), without = defaults()
        for suite in [with, without] { suite.set(true, forKey: VideoLeaveMode.legacySidebarVideoKey) }
        XCTAssertEqual(VideoLeaveMode.load(from: with), .pictureInPicture, "before startup knows the engine: no sidebar")
        XCTAssertEqual(VideoLeaveMode.migrate(in: with, sidebarVideoAvailable: true), .sidebar)
        XCTAssertEqual(VideoLeaveMode.migrate(in: without, sidebarVideoAvailable: false), .pictureInPicture)
        XCTAssertEqual(VideoLeaveMode.load(from: with), .sidebar)
        XCTAssertEqual(VideoLeaveMode.load(from: without), .pictureInPicture)
    }

    func testANewInstallStoresTheDefaultAndAStoredChoiceWins() {
        let suite = defaults()
        XCTAssertEqual(VideoLeaveMode.load(from: suite), .pictureInPicture)
        XCTAssertEqual(VideoLeaveMode.migrate(in: suite, sidebarVideoAvailable: false), .pictureInPicture)
        VideoLeaveMode.sidebar.save(to: suite)
        XCTAssertEqual(VideoLeaveMode.load(from: suite), .sidebar, "the stored choice, whatever the engine can do: effective() decides its use")
    }

    /// Security PRE-video-leave-modes-tab-118.md §1: an unknown or corrupt stored value is the
    /// default, never a crash, and never a reason to read the old switches again.
    func testAnUnknownOrCorruptStoredValueReadsAsTheDefault() {
        let broken: [Any] = ["somethingElse", "", "PictureInPicture", 7, true, 2.5, Data([0xFF, 0x00]), ["sidebar"], ["mode": "sidebar"], Date()]
        for value in broken {
            let suite = defaults()
            // The old switches say Controls only: a broken new value must not fall back to them.
            suite.set(false, forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey)
            suite.set(true, forKey: VideoLeaveMode.legacySidebarVideoKey)
            suite.set(value, forKey: VideoLeaveMode.defaultsKey)
            XCTAssertEqual(VideoLeaveMode.load(from: suite), .pictureInPicture, "\(type(of: value)) \(value)")
            XCTAssertNil(VideoLeaveMode.stored(in: suite))
            XCTAssertTrue(VideoLeaveMode.isStored(in: suite))
            XCTAssertNil(VideoLeaveMode.migrate(in: suite, sidebarVideoAvailable: true), "what is there is never written over")
            XCTAssertEqual(suite.object(forKey: VideoLeaveMode.defaultsKey) as? NSObject, value as? NSObject,
                           "another build's choice survives this one")
        }
    }

    /// The migration's marker is the key itself: once anything is stored, no later launch migrates,
    /// whatever the person chose since and whatever the old switches say by then.
    func testMigrationNeverOverwritesALaterChoice() {
        let suite = defaults()
        suite.set(true, forKey: VideoLeaveMode.legacySidebarVideoKey)
        XCTAssertEqual(VideoLeaveMode.migrate(in: suite, sidebarVideoAvailable: true), .sidebar)
        for choice in VideoLeaveMode.allCases {
            choice.save(to: suite)
            for available in [false, true] {
                XCTAssertNil(VideoLeaveMode.migrate(in: suite, sidebarVideoAvailable: available))
                XCTAssertEqual(VideoLeaveMode.load(from: suite), choice, "launch after launch")
            }
        }
        // Only these three keys exist, and the old two are as they were.
        XCTAssertEqual(suite.object(forKey: VideoLeaveMode.legacySidebarVideoKey) as? Bool, true)
        XCTAssertNil(suite.object(forKey: VideoLeaveMode.legacyAutomaticPictureInPictureKey))
    }

    // MARK: One video

    func testWhereAVideoShowsNow() {
        XCTAssertEqual(VideoLeaveMode.current(isPictureInPicture: false, placement: nil), .controlsOnly)
        XCTAssertEqual(VideoLeaveMode.current(isPictureInPicture: true, placement: nil), .pictureInPicture, "the engine's own window")
        XCTAssertEqual(VideoLeaveMode.current(isPictureInPicture: true, placement: .panel), .pictureInPicture)
        XCTAssertEqual(VideoLeaveMode.current(isPictureInPicture: true, placement: .sidebar), .sidebar)
        XCTAssertEqual(VideoLeaveMode.current(isPictureInPicture: true, placement: .minimized), .controlsOnly,
                       "hidden: the session lives, nothing shows it")
    }

    func testTheStripOffersEveryOtherPlaceTheVideoCanGo() {
        func moves(_ current: VideoLeaveMode, video: Bool = true, sidebar: Bool) -> [VideoLeaveMode] {
            VideoLeaveMode.moves(from: current, canShowVideo: video, sidebarVideoAvailable: sidebar)
        }
        XCTAssertEqual(moves(.controlsOnly, sidebar: false), [.pictureInPicture], "today's engine: Pop Out")
        XCTAssertEqual(moves(.pictureInPicture, sidebar: false), [.controlsOnly], "Hide Video")
        XCTAssertEqual(moves(.controlsOnly, sidebar: true), [.pictureInPicture, .sidebar])
        XCTAssertEqual(moves(.pictureInPicture, sidebar: true), [.sidebar, .controlsOnly])
        XCTAssertEqual(moves(.sidebar, sidebar: true), [.pictureInPicture, .controlsOnly])
        XCTAssertEqual(moves(.controlsOnly, video: false, sidebar: true), [], "sound alone: nothing to show or hide")
    }
}
