import XCTest
@testable import SidebarModel

/// Security's ruling of 2026-12-22 (d83037db7): an installed extension's
/// chrome.debugger attach counts as use of the tab for tab sleep, and
/// restarts its idle time (`TabUnloadCandidate.lastExtensionUse`). It is
/// no hold: an extension that dies without detaching leaves a tab that
/// sleeps after one idle period. Only the idle checks read it, never the
/// "shown last" order or the ten a memory pressure pass keeps.
final class TabSleepExtensionUseTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    private func tab(shown minutes: Double, extensionUse used: Double? = nil, frozen: Bool = false,
                     windowClosed closed: Double? = nil) -> TabUnloadCandidate {
        TabUnloadCandidate(tabID: UUID(), lastActive: ago(minutes), isFrozen: frozen, windowClosedAt: closed.map(ago),
                           lastExtensionUse: used.map(ago))
    }

    // MARK: The clock's checks

    func testAnAttachRestartsTheFreezeWait() {
        let used = tab(shown: 45, extensionUse: 5)
        let plain = tab(shown: 45)
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze([used, plain], threshold: .thirtyMinutes, now: now), [plain.tabID])
    }

    func testATabWhoseExtensionDiedSleepsAfterOneIdlePeriod() {
        // The extension attached 31 minutes ago and never detached (its worker died): no hold.
        let used = tab(shown: 45, extensionUse: 31)
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze([used], threshold: .thirtyMinutes, now: now), [used.tabID])
        XCTAssertNil(used.hold, "an attach is no hold")
        XCTAssertFalse(used.isInUse)
    }

    func testAnAttachRestartsTheUnloadWaitAndAClosedWindowsWait() {
        let used = tab(shown: 300, extensionUse: 60)
        let plain = tab(shown: 300)
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload([used, plain], threshold: .fourHours, now: now), [plain.tabID])
        // A closed window's tab unloads ten minutes after the close, unless an extension used it since.
        let closedUsed = tab(shown: 20, extensionUse: 2, windowClosed: 15)
        let closedPlain = tab(shown: 20, windowClosed: 15)
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload([closedUsed, closedPlain], threshold: .fourHours, now: now), [closedPlain.tabID])
    }

    func testAFrozenTabAnExtensionUsesAgainIsNoLongerDue() {
        let used = tab(shown: 45, extensionUse: 1, frozen: true)
        let plain = tab(shown: 45, frozen: true)
        XCTAssertEqual(TabUnloadPolicy.tabsToThaw([used, plain], threshold: .thirtyMinutes, now: now), [used.tabID])
    }

    // MARK: Memory pressure

    func testUnderPressureAnAttachRestartsTheWaitWithoutChangingTheTenKept() {
        // Twelve hidden tabs, tabs[0] shown last. The ten shown last stay; tabs[10] and tabs[11] are due.
        var tabs = (0..<12).map { tab(shown: 30 + Double($0)) }
        // The tab shown longest ago was used by an extension a minute ago (a warning waits five).
        tabs[11].lastExtensionUse = ago(1)
        let plan = TabUnloadPolicy.pressurePlan(tabs, level: .warning, freeze: .thirtyMinutes, unload: .fourHours, now: now,
                                                unloadsLeft: 0)
        // tabs[11] waits; it did not join the ten, so tabs[9] is still kept and tabs[10] still due.
        XCTAssertEqual(plan.freeze, [tabs[10].tabID])
        XCTAssertFalse(tabs[11].isShownLater(than: tabs[10]), "the shown-last order is the person's own")
    }

    // MARK: The Task Manager

    func testTheTaskManagerSaysAnExtensionUsedIt() {
        let awake = TaskManagerTabSleep(state: .active, idle: 2700, extensionUse: 180)
        XCTAssertEqual(awake.title, "Active: used by an extension 3 min ago")
        XCTAssertTrue(awake.explanation.hasPrefix("Running as usual. An extension used this tab"), awake.explanation)
        XCTAssertEqual(TaskManagerTabSleep(state: .active, idle: 2700, extensionUse: 20).title, "Active: used by an extension just now")
        // Other notes after a comma, as the other State titles have them.
        XCTAssertEqual(TaskManagerTabSleep(state: .active, idle: 2700, unloadHold: .keptFromAutoArchive, extensionUse: 180).title,
                       "Active: used by an extension 3 min ago, kept")
        XCTAssertEqual(TaskManagerTabSleep(state: .active, idle: 2700).title, "Active")
        XCTAssertEqual(TaskManagerTabSleep(state: .active, isOnScreen: true, extensionUse: 180).title, "Active", "on screen: in use by the person")
        XCTAssertEqual(TaskManagerTabSleep(state: .keptAwake(.playingSound), idle: 2700, extensionUse: 180).title, "Kept awake: sound",
                       "a hold says its own reason")
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping, idle: 2700, extensionUse: 180).title, "Sleeping")
    }
}
