import Dispatch
import XCTest
@testable import SidebarModel

/// Tab sleep when the Mac runs low on memory, and Chromium's own reasons not
/// to freeze a page held by the unload too. The policy decides which tabs; the
/// shell asks the engine (`TabSleepMemoryPressureShellTests`).
final class TabSleepMemoryPressureTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    /// `count` hidden tabs, the first shown `newest` minutes ago and each next one a minute earlier.
    private func hidden(_ count: Int, newest: Double = 30) -> [TabUnloadCandidate] {
        (0..<count).map { TabUnloadCandidate(tabID: UUID(), lastActive: ago(newest + Double($0))) }
    }

    private func plan(_ candidates: [TabUnloadCandidate], _ level: MemoryPressureLevel, unloadsLeft: Int = 100,
                      freeze: TabFreezeThreshold = .thirtyMinutes, unload: TabUnloadThreshold = .fourHours) -> TabPressurePlan {
        TabUnloadPolicy.pressurePlan(candidates, level: level, freeze: freeze, unload: unload, now: now, unloadsLeft: unloadsLeft)
    }

    // MARK: macOS's levels

    func testTheLevelIsTheWorstTheEventSays() {
        XCTAssertEqual(MemoryPressureLevel(DispatchSource.MemoryPressureEvent.normal), .normal)
        XCTAssertEqual(MemoryPressureLevel(DispatchSource.MemoryPressureEvent.warning), .warning)
        XCTAssertEqual(MemoryPressureLevel(DispatchSource.MemoryPressureEvent.critical), .critical)
        XCTAssertEqual(MemoryPressureLevel([.warning, .critical]), .critical)
        XCTAssertEqual(MemoryPressureLevel([.normal, .warning]), .warning)
        XCTAssertTrue(MemoryPressureLevel.normal < .warning && MemoryPressureLevel.warning < .critical)
        XCTAssertEqual(MemoryPressureLevel.allCases.map(\.title), ["normal", "warning", "critical"])
    }

    // MARK: How far each level goes

    func testWarningAndCriticalHaveTheirOwnLimitsAndNormalDoesNothing() throws {
        XCTAssertNil(TabUnloadPolicy.pressureLimits(.normal))
        let warning = try XCTUnwrap(TabUnloadPolicy.pressureLimits(.warning))
        XCTAssertEqual(warning, MemoryPressureLimits(unloadsPerPass: 6, unloadsPerStep: 2, minimumUnseen: 5 * 60))
        let critical = try XCTUnwrap(TabUnloadPolicy.pressureLimits(.critical))
        XCTAssertEqual(critical, MemoryPressureLimits(unloadsPerPass: 20, unloadsPerStep: 5, minimumUnseen: 60))
        XCTAssertGreaterThan(critical.unloadsPerPass, warning.unloadsPerPass, "critical goes further")
        XCTAssertGreaterThan(critical.unloadsPerStep, warning.unloadsPerStep)
        XCTAssertLessThan(critical.minimumUnseen, warning.minimumUnseen)
        XCTAssertEqual(TabUnloadPolicy.pressureKeepRecent, 10)
        XCTAssertEqual(TabUnloadPolicy.pressureStepInterval, 2)
    }

    func testNormalPlansNothing() {
        XCTAssertEqual(plan(hidden(30), .normal), TabPressurePlan())
        XCTAssertTrue(TabPressurePlan().isEmpty)
    }

    // MARK: Freezing first, then unloading the least recently shown

    func testAWarningFreezesTheRestAndUnloadsTheLeastRecentlyShownFirst() {
        let tabs = hidden(14)
        // Shown in order: tabs[0] last, tabs[13] longest ago. The ten shown last stay as they are.
        let result = plan(tabs, .warning, unloadsLeft: 2)
        XCTAssertEqual(result.unload, [tabs[13].tabID, tabs[12].tabID], "the two shown longest ago")
        XCTAssertEqual(result.freeze, [tabs[11].tabID, tabs[10].tabID], "the others past the ten, least recently shown first")
        XCTAssertFalse(result.isEmpty)
    }

    func testTheTenShownLastStayLoadedHoweverLongAgoThatWas() {
        let tabs = hidden(10, newest: 6 * 60)
        XCTAssertEqual(plan(tabs, .warning), TabPressurePlan())
        XCTAssertEqual(plan(tabs, .critical), TabPressurePlan(), "at critical too")
        let eleven = hidden(11, newest: 6 * 60)
        XCTAssertEqual(plan(eleven, .critical).unload, [eleven[10].tabID])
    }

    func testTheTenAreTheSameTabsWhateverTheOrderWhenTimesAreEqual() {
        // Eleven tabs shown at the very same moment: one of them is past the ten. Which one
        // must not depend on the order the tabs come in (consistency's should: one "shown
        // last" order, `TabUnloadCandidate.isShownLater(than:)`, with its tab-id tie-break).
        let tabs = (0..<11).map { _ in TabUnloadCandidate(tabID: UUID(), lastActive: ago(60)) }
        let expected = tabs.max { $0.tabID.uuidString < $1.tabID.uuidString }!.tabID
        for order in [tabs, Array(tabs.reversed()), Array(tabs[5...] + tabs[..<5])] {
            XCTAssertEqual(plan(order, .critical).unload, [expected])
        }
        for (a, b) in zip(tabs, tabs.dropFirst()) {
            XCTAssertNotEqual(a.isShownLater(than: b), b.isShownLater(than: a), "a strict order: one of the two is shown later")
        }
        var onScreen = tabs[0]
        onScreen.isVisible = true
        onScreen.lastActive = ago(600)
        XCTAssertTrue(onScreen.isShownLater(than: tabs[1]), "on screen counts as shown now")
        XCTAssertTrue(tabs[1].isShownLater(than: TabUnloadCandidate(tabID: UUID(), lastActive: ago(61))))
    }

    func testTabsOnScreenCountAmongTheTenAndAreNeverTouched() {
        var tabs = hidden(12)
        // On screen in two windows, with an old last-shown time: still among the ten shown last.
        tabs[11].isVisible = true
        tabs[10].isVisible = true
        let result = plan(tabs, .critical)
        XCTAssertFalse(result.unload.contains(tabs[11].tabID) || result.freeze.contains(tabs[11].tabID))
        XCTAssertEqual(result.unload, [tabs[9].tabID, tabs[8].tabID], "the two on screen push two hidden tabs out of the ten")
    }

    func testOnlyLoadedTabsCountAmongTheTen() {
        var tabs = hidden(12)
        // Shown more recently than the rest, but already unloaded: not one of the ten.
        tabs[0].isUnloaded = true
        tabs[1].isUnloaded = true
        let result = plan(tabs, .warning)
        XCTAssertEqual(result.unload, [], "ten loaded tabs: all of them stay")
        XCTAssertEqual(result.freeze, [])
        XCTAssertFalse(plan(tabs, .critical).unload.contains(tabs[0].tabID), "an unloaded tab is not unloaded again")
    }

    func testAWarningLeavesATabHiddenUnderFiveMinutesAndCriticalAMinute() {
        // Twelve tabs shown in the last few minutes, the last two longest ago.
        let tabs = (0..<12).map { TabUnloadCandidate(tabID: UUID(), lastActive: ago(0.5 * Double($0))) }
        // tabs[10] was shown 5 minutes ago, tabs[11] 5.5.
        XCTAssertEqual(plan(tabs, .warning).unload, [tabs[11].tabID, tabs[10].tabID])
        let recent = (0..<12).map { TabUnloadCandidate(tabID: UUID(), lastActive: ago(0.25 * Double($0))) }
        // recent[10] 2.5 minutes, recent[11] 2.75.
        XCTAssertEqual(plan(recent, .warning), TabPressurePlan(), "under five minutes")
        XCTAssertEqual(plan(recent, .critical).unload, [recent[11].tabID, recent[10].tabID], "critical goes further")
        let seconds = (0..<12).map { TabUnloadCandidate(tabID: UUID(), lastActive: ago(0.05 * Double($0))) }
        XCTAssertEqual(plan(seconds, .critical), TabPressurePlan(), "never a tab hidden under a minute")
    }

    func testTheUnloadsLeftBoundTheUnloadsAndNotTheFreezes() {
        let tabs = hidden(15)
        let none = plan(tabs, .warning, unloadsLeft: 0)
        XCTAssertEqual(none.unload, [])
        XCTAssertEqual(none.freeze.count, 5, "every tab past the ten is still asked to freeze")
        XCTAssertEqual(plan(tabs, .warning, unloadsLeft: -3).unload, [])
    }

    func testATabAlreadyAskedToFreezeIsNotAskedAgainButMayBeUnloaded() {
        var tabs = hidden(12)
        tabs[11].isFrozen = true
        tabs[10].isFrozen = true
        let freezeOnly = plan(tabs, .warning, unloadsLeft: 0)
        XCTAssertEqual(freezeOnly.freeze, [])
        XCTAssertEqual(plan(tabs, .warning, unloadsLeft: 1).unload, [tabs[11].tabID])
    }

    // MARK: The person's settings

    func testUnloadNeverMeansNoUnloadUnderPressureEitherAndFreezeNeverNoFreeze() {
        let tabs = hidden(14)
        let noUnload = plan(tabs, .critical, unload: .never)
        XCTAssertEqual(noUnload.unload, [])
        XCTAssertEqual(noUnload.freeze.count, 4, "freezing loses nothing and still applies")
        let noFreeze = plan(tabs, .critical, freeze: .never)
        XCTAssertEqual(noFreeze.freeze, [])
        XCTAssertEqual(noFreeze.unload.count, 4)
        XCTAssertEqual(plan(tabs, .critical, freeze: .never, unload: .never), TabPressurePlan())
    }

    // MARK: Every hold still applies

    func testEveryExemptionHoldsUnderPressureAtBothLevels() {
        let holds: [(String, (inout TabUnloadCandidate) -> Void)] = [
            ("playing sound", { $0.isAudible = true }),
            ("in a call", { $0.isCapturing = true }),
            ("shared", { $0.isShared = true }),
            ("downloading", { $0.hasDownload = true }),
            ("waiting for an answer", { $0.hasPendingPrompt = true }),
            ("a Peek or Little Darni page", { $0.isTransient = true }),
            ("using a device", { $0.isUsingDevice = true }),
            ("allowed to notify", { $0.allowsNotifications = true }),
        ]
        for (name, hold) in holds {
            var tabs = hidden(11, newest: 9 * 60)
            hold(&tabs[10])
            for level in [MemoryPressureLevel.warning, .critical] {
                let result = plan(tabs, level)
                XCTAssertFalse(result.unload.contains(tabs[10].tabID), "\(name) at \(level.title): unloaded")
                XCTAssertFalse(result.freeze.contains(tabs[10].tabID), "\(name) at \(level.title): frozen")
            }
        }
    }

    func testUnsavedChangesAndKeepMayFreezeButAreNeverUnloadedUnderPressure() {
        for hold in [TabUnloadHold.unsavedChanges, .keptFromAutoArchive] {
            var tabs = hidden(12)
            if hold == .unsavedChanges { tabs[11].askedToStay = true } else { tabs[11].isKeptFromAutoArchive = true }
            let result = plan(tabs, .critical)
            XCTAssertEqual(result.unload, [tabs[10].tabID], "\(hold)")
            XCTAssertEqual(result.freeze, [tabs[11].tabID], "\(hold): it may sleep")
        }
    }

    // MARK: Chromium's reasons not to freeze, for the unload too

    func testATabUsingADeviceOrAllowedToNotifyIsKeptAwakeAndNeverUnloadedByTheClock() {
        var device = TabUnloadCandidate(tabID: UUID(), lastActive: ago(9 * 60))
        device.isUsingDevice = true
        var notifies = TabUnloadCandidate(tabID: UUID(), lastActive: ago(9 * 60))
        notifies.allowsNotifications = true
        let plain = TabUnloadCandidate(tabID: UUID(), lastActive: ago(9 * 60))
        XCTAssertEqual(device.keptAwakeReason, .usingDevice)
        XCTAssertEqual(notifies.keptAwakeReason, .notifications)
        XCTAssertEqual(device.hold, .keptAwake(.usingDevice))
        XCTAssertTrue(device.isInUse && notifies.isInUse)
        let candidates = [device, notifies, plain]
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(candidates, threshold: .fourHours, now: now), [plain.tabID])
        XCTAssertEqual(TabUnloadPolicy.tabsToFreeze(candidates, threshold: .thirtyMinutes, now: now), [plain.tabID])
        // A closed window's ten minutes don't unload them either.
        var left = device
        left.lastActive = ago(20)
        left.windowClosedAt = ago(15)
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload([left], threshold: .fourHours, now: now), [])
    }

    func testTheReasonsKeepTheirOrderAndAStrongerOneIsNamedFirst() {
        var tab = TabUnloadCandidate(tabID: UUID(), lastActive: ago(60))
        tab.allowsNotifications = true
        tab.isUsingDevice = true
        XCTAssertEqual(tab.keptAwakeReason, .usingDevice, "a device in use is named before a permission")
        tab.isCapturing = true
        XCTAssertEqual(tab.keptAwakeReason, .capturing)
        tab.isAudible = true
        XCTAssertEqual(tab.keptAwakeReason, .playingSound)
    }

    func testASiteUsingADeviceOrAllowedToNotifyIsReadFromTheEnginesSitePermissions() {
        XCTAssertFalse(SiteAccess(origin: "https://a.test").usesDevice)
        for device in ["usb", "hid", "serial", "bluetooth"] {
            XCTAssertTrue(SiteAccess(origin: "https://a.test", inUse: [device]).usesDevice, device)
        }
        for other in ["camera", "microphone", "screen", "location"] {
            XCTAssertFalse(SiteAccess(origin: "https://a.test", inUse: [other]).usesDevice, "\(other): the capture holds cover it, or no veto")
        }
        // A device the person granted but the page doesn't use now is not a reason.
        XCTAssertFalse(SiteAccess(origin: "https://a.test", devices: [.init(kind: "usb", key: "1", name: "Key")]).usesDevice)

        let allowed = SiteAccess(origin: "https://a.test", permissions: [.init(type: "notifications", setting: .allow)])
        XCTAssertTrue(allowed.allowsNotifications)
        XCTAssertFalse(SiteAccess(origin: "https://a.test", permissions: [.init(type: "notifications", setting: .ask)]).allowsNotifications)
        XCTAssertFalse(SiteAccess(origin: "https://a.test", permissions: [.init(type: "notifications", setting: .block)]).allowsNotifications)
        XCTAssertFalse(SiteAccess(origin: "https://a.test", permissions: [.init(type: "geolocation", setting: .allow)]).allowsNotifications)
        // The engine's JSON, as the site panel reads it.
        let json = #"{"origin":"https://chat.test","permissions":[{"type":"notifications","setting":"allow","default":"ask","source":"user","held":true,"changeable":true}],"in_use":["serial"]}"#
        let parsed = SiteAccess(json: json)
        XCTAssertEqual(parsed?.allowsNotifications, true)
        XCTAssertEqual(parsed?.usesDevice, true)
    }

    // MARK: A notifying site: only its tab shown last keeps the hold

    private func notifying(_ site: String, shown minutes: Double) -> TabUnloadCandidate {
        var tab = TabUnloadCandidate(tabID: UUID(), lastActive: ago(minutes))
        tab.allowsNotifications = true
        tab.notificationSite = site
        return tab
    }

    private func holds(_ candidates: [TabUnloadCandidate]) -> Set<UUID> {
        Set(TabUnloadPolicy.keepingNotificationsOnTheLastShown(candidates).filter(\.allowsNotifications).map(\.tabID))
    }

    func testOnlyTheTabShownLastOfANotifyingSiteKeepsTheHold() {
        let mail = "profile|https://mail.test"
        let newest = notifying(mail, shown: 250), older = notifying(mail, shown: 300), oldest = notifying(mail, shown: 400)
        let chat = notifying("profile|https://chat.test", shown: 500)
        let input = [older, newest, oldest, chat]
        let resolved = TabUnloadPolicy.keepingNotificationsOnTheLastShown(input)
        XCTAssertEqual(resolved.map(\.tabID), input.map(\.tabID), "the same tabs, in the same order")
        XCTAssertEqual(holds(input), [newest.tabID, chat.tabID], "one tab per site: each site's shown last")
        XCTAssertEqual(resolved.first { $0.tabID == older.tabID }?.keptAwakeReason, nil, "no special state for the others")
        // The clock unloads the site's other tabs as usual.
        XCTAssertEqual(Set(TabUnloadPolicy.tabsToUnload(resolved, threshold: .fourHours, now: now)), [older.tabID, oldest.tabID])
        XCTAssertEqual(Set(TabUnloadPolicy.tabsToFreeze(resolved, threshold: .thirtyMinutes, now: now)), [older.tabID, oldest.tabID])
        // And so does pressure, at every level: ten tabs shown more recently, then these.
        for level in [MemoryPressureLevel.warning, .critical] {
            let result = plan(hidden(10, newest: 10) + resolved, level)
            XCTAssertEqual(Set(result.unload), [older.tabID, oldest.tabID], level.title)
            XCTAssertFalse(result.freeze.contains(newest.tabID) || result.freeze.contains(chat.tabID), level.title)
        }
    }

    func testATabOnScreenIsItsSitesTabShownLast() {
        let mail = "profile|https://mail.test"
        var onScreen = notifying(mail, shown: 600)
        onScreen.isVisible = true
        let hidden = notifying(mail, shown: 5)
        XCTAssertEqual(holds([hidden, onScreen]), [onScreen.tabID], "on screen counts as shown now")
    }

    func testAnUnloadedOrPeekTabNeverTakesItsSitesHold() {
        let mail = "profile|https://mail.test"
        var unloaded = notifying(mail, shown: 1)
        unloaded.isUnloaded = true
        var peek = notifying(mail, shown: 2)
        peek.isTransient = true
        let loaded = notifying(mail, shown: 300)
        XCTAssertEqual(holds([unloaded, peek, loaded]), [loaded.tabID], "the site's last loaded tab keeps notifying")
    }

    func testTheSameTabKeepsTheHoldWhateverTheOrderAndATie() {
        let mail = "profile|https://mail.test"
        let a = notifying(mail, shown: 30), b = notifying(mail, shown: 30), c = notifying(mail, shown: 30)
        let one = holds([a, b, c])
        XCTAssertEqual(one.count, 1)
        XCTAssertEqual(holds([c, a, b]), one)
        XCTAssertEqual(holds([b, c, a]), one)
    }

    func testATabWithNoSiteOrNoPermissionIsLeftAsItIs() {
        var noSite = TabUnloadCandidate(tabID: UUID(), lastActive: ago(30))
        noSite.allowsNotifications = true
        let plain = TabUnloadCandidate(tabID: UUID(), lastActive: ago(10))
        XCTAssertEqual(holds([noSite, plain]), [noSite.tabID])
        XCTAssertEqual(TabUnloadPolicy.keepingNotificationsOnTheLastShown([plain]), [plain])
    }

    func testTheSiteIsTheProfileAndTheOriginTheSitePermissionsName() throws {
        let profile = UUID(), other = UUID()
        let allowed = SiteAccess(origin: "https://mail.test", permissions: [.init(type: "notifications", setting: .allow)])
        let key = try XCTUnwrap(allowed.notificationSite(profile: profile.uuidString))
        XCTAssertEqual(key, "\(profile.uuidString)|https://mail.test")
        XCTAssertNotEqual(allowed.notificationSite(profile: other.uuidString), key, "a site's permission is its profile's")
        XCTAssertNil(SiteAccess(origin: "https://mail.test").notificationSite(profile: profile.uuidString), "not allowed: no site")
    }

    // MARK: What the person reads

    func testTheNewReasonsHaveTheirWordsEverywhereAReasonIsShown() {
        XCTAssertEqual(TaskManagerTabState.keptAwake(.usingDevice).title, "Kept awake: device")
        XCTAssertEqual(TaskManagerTabState.keptAwake(.notifications).title, "Kept awake: notifications")
        XCTAssertEqual(TaskManagerTabState.keptAwake(.usingDevice).explanation,
                       "Doesn't sleep while it uses a USB, Bluetooth, HID or serial device.")
        XCTAssertEqual(TaskManagerTabState.keptAwake(.notifications).explanation,
                       "Doesn't sleep: it's the tab you used last on a site that may send you notifications, and a sleeping page can't. The site's other tabs sleep as usual.")
        XCTAssertEqual(TabBatchSkip.inUse(.usingDevice).phrase, "using a device")
        XCTAssertEqual(TabBatchSkip.inUse(.notifications).phrase, "notifications")
        XCTAssertEqual(TaskManagerInsights.doing(.usingDevice), "using a device")
        XCTAssertEqual(TaskManagerInsights.doing(.notifications), "allowed to send notifications")
        XCTAssertEqual(TabSleepUnavailable.inUse(.notifications).text, TaskManagerTabState.keptAwake(.notifications).explanation)
    }

    func testTheStateColumnSaysWhenATabSleptBecauseMemoryWasLow() {
        XCTAssertEqual(TaskManagerTabSleep(state: .unloaded, lowMemory: true).title, "Unloaded: low memory")
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping, lowMemory: true).title, "Sleeping: low memory")
        XCTAssertEqual(TaskManagerTabSleep(state: .fallingAsleep, lowMemory: true).title, "Falling asleep: low memory")
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping, lowMemory: true, unloadHold: .unsavedChanges).title,
                       "Sleeping: low memory, unsaved changes")
        XCTAssertEqual(TaskManagerTabSleep(state: .unloaded, lowMemory: true).explanation,
                       "Not in memory. Loads again when you show it. Unloaded early: your Mac was low on memory.")
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping, lowMemory: true).explanation,
                       TaskManagerTabState.sleeping.explanation + " Put to sleep early: your Mac was low on memory.")
        // Awake again, or on screen: nothing to say.
        XCTAssertEqual(TaskManagerTabSleep(state: .active, lowMemory: true).title, "Active")
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping, isOnScreen: true, lowMemory: true).title, "Sleeping")
        XCTAssertEqual(TaskManagerTabSleep(state: .unloaded).title, "Unloaded")
        XCTAssertEqual(TaskManagerTabSleep(state: .sleeping, unloadHold: .keptFromAutoArchive).title, "Sleeping: kept", "as before")
    }

    func testAnUnloadedTabsOwnRowSaysLowMemoryToo() {
        let directory = TaskManagerDirectory(unloadedTabs: [
            TaskManagerUnloadedTab(id: "low", title: "Low", lowMemory: true),
            TaskManagerUnloadedTab(id: "plain", title: "Plain"),
        ])
        let stacks = TaskManagerRows.stacks([], directory: directory)
        XCTAssertEqual(stacks.first { $0.id == "unloaded/low" }?.sleep?.title, "Unloaded: low memory")
        XCTAssertEqual(stacks.first { $0.id == "unloaded/plain" }?.sleep?.title, "Unloaded")
    }

    func testTheHistorySaysMemoryRanLow() {
        XCTAssertEqual(TaskManagerTabEvent.Cause.lowMemory.title, "by tab sleep, as memory ran low")
        XCTAssertEqual(TaskManagerTabEvent.Cause.lowMemory.rawValue, "lowMemory")
    }

    // MARK: Tab sleep's file log

    func testTheLogSaysWhatMemoryPressureDidWithTabIdsOnly() {
        var journal = TabFreezeJournal()
        let id = UUID()
        XCTAssertEqual(journal.freezeRequested(id, lowMemory: .warning), "tab \(id.uuidString) freeze requested (memory pressure: warning)")
        XCTAssertNil(journal.freezeRequested(id, lowMemory: .critical), "once")
        XCTAssertEqual(TabFreezeJournal.unloadedForLowMemory(id, level: .critical), "tab \(id.uuidString) unloaded (memory pressure: critical)")
        XCTAssertEqual(TabFreezeJournal.memoryPressureStarted(.warning),
                       "memory pressure warning: tab sleep starts; the 10 tabs shown last stay loaded")
        XCTAssertEqual(TabFreezeJournal.memoryPressureRose(to: .critical), "memory pressure critical: tab sleep goes further")
        XCTAssertEqual(TabFreezeJournal.memoryPressureEnded(.eased, frozen: 3, unloaded: 4),
                       "memory pressure pass ended (pressure eased): 3 asked to freeze, 4 unloaded")
        XCTAssertEqual(TabFreezeJournal.memoryPressureEnded(.limitReached, frozen: 0, unloaded: 6),
                       "memory pressure pass ended (its limit reached): 0 asked to freeze, 6 unloaded")
        XCTAssertEqual(TabFreezeJournal.memoryPressureEnded(.nothingLeft, frozen: 1, unloaded: 0),
                       "memory pressure pass ended (nothing left to put to sleep): 1 asked to freeze, 0 unloaded")
        XCTAssertEqual(TabFreezeJournal.wokeFromSleep(frozen: 2, unloaded: 5),
                       "the Mac woke: tab sleep checked at once: 2 asked to freeze, 5 unloaded")
    }
}
