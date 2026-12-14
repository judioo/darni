import XCTest
@testable import SidebarModel

/// Tab sleep: a tab left unseen is frozen first and unloaded later. The
/// policy decides which tabs; the engine does the freezing and the unload.
final class TabSleepPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    /// One domain for the class, emptied before and after each test and removed
    /// with its file at the end: the app's own defaults are never written.
    private static let domain = "darni-sleep-policy-tests"

    private func scratchDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: Self.domain))
    }

    private static func clearDefaults() {
        UserDefaults.standard.removePersistentDomain(forName: domain)
        CFPreferencesAppSynchronize(domain as CFString)
    }

    override func setUp() {
        super.setUp()
        Self.clearDefaults()
    }

    override func tearDown() {
        Self.clearDefaults()
        super.tearDown()
    }

    override class func tearDown() {
        clearDefaults()
        #if os(macOS)
        let home = FileManager.default.homeDirectoryForCurrentUser
        #else
        let home = URL(fileURLWithPath: NSHomeDirectory())
        #endif
        let file = home.appendingPathComponent("Library/Preferences/\(domain).plist")
        try? FileManager.default.removeItem(at: file)
        super.tearDown()
    }

    // MARK: Thresholds

    func testTheFreezeChoicesAreNeverFifteenThirtyAndAnHour() {
        XCTAssertEqual(TabFreezeThreshold.allCases, [.never, .fifteenMinutes, .thirtyMinutes, .oneHour])
        XCTAssertEqual(TabFreezeThreshold.allCases.map(\.interval), [nil, 900, 1800, 3600])
        XCTAssertEqual(TabFreezeThreshold.allCases.map(\.title), ["Never", "After 15 Minutes", "After 30 Minutes", "After 1 Hour"])
    }

    func testTabsFreezeAfterThirtyMinutesAndUnloadAfterFourHoursByDefault() throws {
        let defaults = try scratchDefaults()
        XCTAssertEqual(TabFreezeThreshold.load(from: defaults), .thirtyMinutes)
        XCTAssertEqual(TabUnloadThreshold.load(from: defaults), .fourHours)
    }

    func testTheFreezeChoiceIsRememberedUnderItsOwnKey() throws {
        let defaults = try scratchDefaults()
        TabFreezeThreshold.oneHour.save(to: defaults)
        XCTAssertEqual(TabFreezeThreshold.load(from: defaults), .oneHour)
        XCTAssertEqual(defaults.string(forKey: "ReArcTabFreezeThreshold"), "oneHour")
        TabFreezeThreshold.never.save(to: defaults)
        XCTAssertEqual(TabFreezeThreshold.load(from: defaults), .never)
    }

    func testAnExistingUnloadChoiceIsKeptAndTheFreezeStartsAtItsDefault() throws {
        // What a build before tab freezing left behind: the unload key only.
        let defaults = try scratchDefaults()
        defaults.set("twelveHours", forKey: "ReArcTabUnloadThreshold")
        XCTAssertEqual(TabUnloadThreshold.load(from: defaults), .twelveHours)
        XCTAssertEqual(TabFreezeThreshold.load(from: defaults), .thirtyMinutes)
        // Saving the freeze choice leaves the unload choice as it was.
        TabFreezeThreshold.fifteenMinutes.save(to: defaults)
        XCTAssertEqual(defaults.string(forKey: "ReArcTabUnloadThreshold"), "twelveHours")
    }

    func testAnUnknownStoredValueFallsBackToTheDefault() throws {
        // A later build may store a choice this one does not know.
        let defaults = try scratchDefaults()
        defaults.set("twoMinutes", forKey: "ReArcTabFreezeThreshold")
        XCTAssertEqual(TabFreezeThreshold.load(from: defaults), .thirtyMinutes)
    }

    // MARK: Freeze, then unload

    func testATabIsFrozenAtTheFreezeThresholdAndUnloadedAtTheUnloadThreshold() {
        let young = Tab.ID(), idle = Tab.ID(), old = Tab.ID()
        let candidates = [
            TabUnloadCandidate(tabID: young, lastActive: ago(10)),
            TabUnloadCandidate(tabID: idle, lastActive: ago(45)),
            TabUnloadCandidate(tabID: old, lastActive: ago(5 * 60)),
        ]
        // Oldest first.
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(candidates, threshold: .thirtyMinutes, now: now), [old, idle])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(candidates, threshold: .fourHours, now: now), [old])
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(candidates, threshold: .fifteenMinutes, now: now), [old, idle])
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(candidates, threshold: .oneHour, now: now), [old])
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(candidates, threshold: .never, now: now), [])
    }

    func testTheThresholdIsReachedExactlyAtItsMinute() {
        let id = Tab.ID()
        let almost = [TabUnloadCandidate(tabID: id, lastActive: now.addingTimeInterval(-1799))]
        let exactly = [TabUnloadCandidate(tabID: id, lastActive: now.addingTimeInterval(-1800))]
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(almost, threshold: .thirtyMinutes, now: now), [])
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(exactly, threshold: .thirtyMinutes, now: now), [id])
    }

    func testAFrozenTabIsNotAskedAgainAndIsStillUnloadedLater() {
        let id = Tab.ID()
        let frozen = [TabUnloadCandidate(tabID: id, lastActive: ago(5 * 60), isFrozen: true)]
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(frozen, threshold: .thirtyMinutes, now: now), [])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(frozen, threshold: .fourHours, now: now), [id])
    }

    func testAnUnloadedOrLoadingTabIsNeitherFrozenNorUnloaded() {
        let unloaded = [TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(9 * 60), isUnloaded: true)]
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(unloaded, threshold: .fifteenMinutes, now: now), [])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(unloaded, threshold: .thirtyMinutes, now: now), [])
    }

    // MARK: Every exemption

    /// One candidate per reason a tab is in use, each unseen for nine hours.
    private func inUse() -> [(reason: String, candidate: TabUnloadCandidate)] {
        let long = ago(9 * 60)
        return [
            ("on screen", TabUnloadCandidate(tabID: Tab.ID(), lastActive: long, isVisible: true)),
            ("audible or playing", TabUnloadCandidate(tabID: Tab.ID(), lastActive: long, isAudible: true)),
            ("a prompt or passkey request waits", TabUnloadCandidate(tabID: Tab.ID(), lastActive: long, hasPendingPrompt: true)),
            ("camera, microphone, call or sharing", TabUnloadCandidate(tabID: Tab.ID(), lastActive: long, isCapturing: true)),
            ("shared by another page", TabUnloadCandidate(tabID: Tab.ID(), lastActive: long, isShared: true)),
            ("a download is running", TabUnloadCandidate(tabID: Tab.ID(), lastActive: long, hasDownload: true)),
            ("Peek or Little Darni", TabUnloadCandidate(tabID: Tab.ID(), lastActive: long, isTransient: true)),
        ]
    }

    func testATabInUseIsNeverFrozen() {
        for (reason, candidate) in inUse() {
            XCTAssertTrue(candidate.isInUse, reason)
            for threshold in TabFreezeThreshold.allCases {
                XCTAssertEqual(TabUnloadPolicy.tabsToFreeze([candidate], threshold: threshold, now: now), [], "\(reason), \(threshold)")
            }
        }
    }

    func testATabInUseIsNeverUnloaded() {
        for (reason, candidate) in inUse() {
            for threshold in TabUnloadThreshold.allCases {
                XCTAssertEqual(TabUnloadPolicy.tabsToUnload([candidate], threshold: threshold, now: now), [], "\(reason), \(threshold)")
            }
        }
    }

    func testATabThatIsOnlyIdleIsNotInUse() {
        let idle = TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(9 * 60))
        XCTAssertFalse(idle.isInUse)
        XCTAssertFalse(TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(9 * 60), isFrozen: true).isInUse, "frozen is not a use")
        XCTAssertFalse(TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(9 * 60), isUnloaded: true).isInUse)
    }

    func testOneTabInUseDoesNotKeepTheOthersAwake() {
        let busy = TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(120), isAudible: true)
        let idle = TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(120))
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze([busy, idle], threshold: .thirtyMinutes, now: now), [idle.tabID])
    }

    // MARK: Thawing

    func testAFrozenTabThatIsInUseAgainIsThawed() {
        for (reason, candidate) in inUse() {
            var frozen = candidate
            frozen.isFrozen = true
            XCTAssertEqual(TabUnloadPolicy.tabsToThaw([frozen], threshold: .thirtyMinutes, now: now), [frozen.tabID], reason)
        }
    }

    func testAFrozenTabThatIsStillIdleStaysFrozen() {
        let frozen = [TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(45), isFrozen: true)]
        XCTAssertEqual(TabUnloadPolicy.tabsToThaw(frozen, threshold: .thirtyMinutes, now: now), [])
        XCTAssertEqual(TabUnloadPolicy.tabsToThaw(frozen, threshold: .fifteenMinutes, now: now), [])
    }

    func testRaisingTheThresholdOrTurningItOffThawsTabsNoLongerDue() {
        let id = Tab.ID()
        let frozen = [TabUnloadCandidate(tabID: id, lastActive: ago(45), isFrozen: true)]
        XCTAssertEqual(TabUnloadPolicy.tabsToThaw(frozen, threshold: .oneHour, now: now), [id])
        XCTAssertEqual(TabUnloadPolicy.tabsToThaw(frozen, threshold: .never, now: now), [id])
    }

    func testATabThatIsNotFrozenIsNeverInTheThawList() {
        let running = inUse().map(\.candidate) + [TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(1))]
        XCTAssertEqual(TabUnloadPolicy.tabsToThaw(running, threshold: .never, now: now), [])
    }

    // MARK: The unload fix of 2026-12-14 (docs/releases/next/tab-unload-fix.md)

    /// "Falling asleep" (asked to freeze, the page still running) or frozen: the unload asks
    /// only how long the tab was unseen. A page that never freezes is unloaded all the same.
    func testATabStillFallingAsleepIsUnloadedAtTheThresholdLikeAFrozenOne() {
        let asked = TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(241), isFrozen: true)
        let neverAsked = TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(240))
        let young = TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(239), isFrozen: true)
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload([young, neverAsked, asked], threshold: .fourHours, now: now),
                       [asked.tabID, neverAsked.tabID], "least recently shown first")
        for (reason, candidate) in inUse() {
            var held = candidate
            held.isFrozen = true
            held.lastActive = ago(48 * 60)
            XCTAssertEqual(TabUnloadPolicy.tabsToUnload([held], threshold: .fourHours, now: now), [], "\(reason)")
        }
    }

    /// A tab a closed window left waits ten minutes from the close, not the threshold.
    func testAClosedWindowsTabIsUnloadedTenMinutesAfterTheClose() {
        XCTAssertEqual(TabUnloadPolicy.closedWindowWait, 600)
        let id = Tab.ID()
        func left(closed minutes: Double) -> [TabUnloadCandidate] {
            [TabUnloadCandidate(tabID: id, lastActive: ago(minutes + 1), windowClosedAt: ago(minutes))]
        }
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(left(closed: 9.9), threshold: .fourHours, now: now), [])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(left(closed: 10), threshold: .fourHours, now: now), [id])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(left(closed: 10), threshold: .thirtyMinutes, now: now), [id])
        // Another wait, as the tests of the shell set one.
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(left(closed: 2), threshold: .fourHours, now: now, closedWindowWait: 120), [id])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(left(closed: 2), threshold: .fourHours, now: now, closedWindowWait: 121), [])
        // A tab with no closed window has the threshold only.
        let plain = [TabUnloadCandidate(tabID: id, lastActive: ago(200))]
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(plain, threshold: .fourHours, now: now), [])
        // The close does not make a tab that is already due wait.
        let overdue = [TabUnloadCandidate(tabID: id, lastActive: ago(300), windowClosedAt: ago(1))]
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(overdue, threshold: .fourHours, now: now), [id])
    }

    func testNeverUnloadsNoClosedWindowsTab() {
        let left = [TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(3000), windowClosedAt: ago(2000))]
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(left, threshold: .never, now: now), [])
    }

    func testEveryHoldKeepsAClosedWindowsTab() {
        for (reason, candidate) in inUse() {
            var held = candidate
            held.windowClosedAt = ago(60)
            for threshold in TabUnloadThreshold.allCases {
                XCTAssertEqual(TabUnloadPolicy.tabsToUnload([held], threshold: threshold, now: now), [], "\(reason), \(threshold)")
            }
        }
        // Unloaded already, or loading: nothing to do.
        let gone = [TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(60), isUnloaded: true, windowClosedAt: ago(60))]
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(gone, threshold: .fourHours, now: now), [])
    }

    /// A page that answered "Leave site?" has something unsaved: frozen, yes; unloaded, no,
    /// whatever the wait and whatever window closed.
    func testATabThatAskedToStayIsFrozenAndNeverUnloaded() {
        let id = Tab.ID()
        let stays = [TabUnloadCandidate(tabID: id, lastActive: ago(3000), askedToStay: true, windowClosedAt: ago(2000))]
        for threshold in TabUnloadThreshold.allCases {
            XCTAssertEqual(TabUnloadPolicy.tabsToUnload(stays, threshold: threshold, now: now), [], "\(threshold)")
        }
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(stays, threshold: .thirtyMinutes, now: now), [id])
        XCTAssertNil(stays[0].hold, "it is not in use: Sleep Tab still applies")
    }

    /// Keep from Auto-Archive on a tab: frozen like any other, never unloaded by itself.
    func testATabThePersonKeepsIsFrozenAndNeverUnloaded() {
        let id = Tab.ID()
        let kept = [TabUnloadCandidate(tabID: id, lastActive: ago(3000), windowClosedAt: ago(2000), isKeptFromAutoArchive: true)]
        for threshold in TabUnloadThreshold.allCases {
            XCTAssertEqual(TabUnloadPolicy.tabsToUnload(kept, threshold: threshold, now: now), [], "\(threshold)")
        }
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(kept, threshold: .thirtyMinutes, now: now), [id])
        XCTAssertNil(kept[0].hold, "not in use: the person's own Sleep and Unload apply")
        XCTAssertEqual(kept[0].unloadHold, .keptFromAutoArchive)
        // Let go: its window's close counts again (50 minutes unseen, closed 33 minutes ago).
        var released = kept
        released[0].isKeptFromAutoArchive = false
        XCTAssertNil(released[0].unloadHold)
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(released, threshold: .fourHours, now: now), [id])
    }

    /// The unload's own holds, the first that holds: unsaved input, then Keep. Neither stops
    /// the freeze or makes the tab in use, and neither is a reason to keep it awake.
    func testTheUnloadHoldSaysWhyTheAutomaticUnloadLeavesATab() {
        func candidate(askedToStay: Bool = false, kept: Bool = false, visible: Bool = false) -> TabUnloadCandidate {
            TabUnloadCandidate(tabID: Tab.ID(), lastActive: ago(3000), isVisible: visible, askedToStay: askedToStay,
                               isKeptFromAutoArchive: kept)
        }
        XCTAssertNil(candidate().unloadHold)
        XCTAssertEqual(candidate(askedToStay: true).unloadHold, .unsavedChanges)
        XCTAssertEqual(candidate(kept: true).unloadHold, .keptFromAutoArchive)
        XCTAssertEqual(candidate(askedToStay: true, kept: true).unloadHold, .unsavedChanges)
        XCTAssertEqual(candidate(kept: true, visible: true).unloadHold, .keptFromAutoArchive)
        for held in [candidate(askedToStay: true), candidate(kept: true)] {
            XCTAssertNil(held.hold)
            XCTAssertNil(held.keptAwakeReason)
            XCTAssertFalse(held.isInUse)
            XCTAssertEqual(TabUnloadPolicy.tabsToUnload([held], threshold: .thirtyMinutes, now: now), [])
            XCTAssertEqual(TabUnloadPolicy.tabsToFreeze([held], threshold: .thirtyMinutes, now: now), [held.tabID])
        }
    }

    // MARK: The Task Manager's words for an unload hold

    /// A tab the automatic unload leaves in memory says why in the State cell, its tooltip
    /// and the inspector, whether it runs, falls asleep or sleeps.
    func testTheTaskManagerSaysWhyATabStaysInMemory() {
        let unsaved = TaskManagerTabSleep(state: .sleeping, idle: 7200, unloadHold: .unsavedChanges)
        XCTAssertEqual(unsaved.shownUnloadHold, .unsavedChanges)
        XCTAssertEqual(unsaved.title, "Sleeping: unsaved changes")
        XCTAssertEqual(unsaved.explanation, TaskManagerTabState.sleeping.explanation
            + " Kept in memory: the page has something unsaved. It unloads after you've shown it again.")
        XCTAssertEqual(unsaved.unloadHelp("Frees it."), "Frees it. The page has something unsaved: unloading it here loses it.")

        let kept = TaskManagerTabSleep(state: .fallingAsleep, idle: 7200, unloadHold: .keptFromAutoArchive)
        XCTAssertEqual(kept.title, "Falling asleep: kept")
        XCTAssertTrue(kept.explanation.hasSuffix("you chose Keep from Auto-Archive for this tab, so it isn't unloaded by itself."))
        XCTAssertEqual(kept.unloadHelp("Frees it."), "Frees it.", "nothing unsaved to lose")
        XCTAssertEqual(TaskManagerTabSleep(state: .active, idle: 600, unloadHold: .keptFromAutoArchive).title, "Active: kept")

        // Nothing to add: no hold, on screen, kept awake for its own reason, or no page.
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping).title, "Sleeping")
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping).unloadHelp("Frees it."), "Frees it.")
        let onScreen = TaskManagerTabSleep(state: .active, idle: 0, isOnScreen: true, unloadHold: .keptFromAutoArchive)
        XCTAssertNil(onScreen.shownUnloadHold)
        XCTAssertEqual(onScreen.title, "Active")
        for state in [TaskManagerTabState.keptAwake(.playingSound), .unloaded, .notLoaded, .inUse(.peek)] {
            let sleep = TaskManagerTabSleep(state: state, unloadHold: .unsavedChanges)
            XCTAssertNil(sleep.shownUnloadHold, "\(state)")
            XCTAssertEqual(sleep.title, state.title)
            XCTAssertEqual(sleep.explanation, state.explanation)
        }
    }

    // MARK: The shared tab

    func testATabChosenForAShareIsATargetBeforeItsStreamIsLiveAndUntilItEnds() {
        var ledger = ScreenShareLedger<Int>()
        XCTAssertEqual(ledger.chosenTargets, [])
        ledger.noteChosen(ScreenShare(kind: .tab, target: 2), by: 1)
        ledger.noteChosen(ScreenShare(kind: .window), by: 1)
        XCTAssertEqual(ledger.chosenTargets, [2], "chosen: the capture is about to start")
        ledger.captureChanged(1, isCapturingDisplay: true)
        XCTAssertEqual(ledger.chosenTargets, [2])
        ledger.captureChanged(1, isCapturingDisplay: false)
        XCTAssertEqual(ledger.chosenTargets, [], "the share is over")
    }

    func testAClosedTargetIsNoLongerOne() {
        var ledger = ScreenShareLedger<Int>()
        ledger.noteChosen(ScreenShare(kind: .tab, target: 2), by: 1)
        ledger.forget(2)
        XCTAssertEqual(ledger.chosenTargets, [])
    }
}
