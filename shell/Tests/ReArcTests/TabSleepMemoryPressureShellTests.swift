import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// Tab sleep when the Mac runs low on memory, at wake, and Chromium's own
/// reasons not to freeze a page held by the unload too, as the model drives
/// the engines (`SleepEngine`). The policy's own cases: `TabSleepMemoryPressureTests`.
final class TabSleepMemoryPressureShellTests: XCTestCase {
    private let now = Date()

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    private static let domain = "darni-sleep-pressure-shell-tests"

    private static func clearDefaults() {
        ScratchDefaults.remove(named: domain)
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
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(domain).plist")
        try? FileManager.default.removeItem(at: file)
        super.tearDown()
    }

    /// A pressure pass's later steps, run by the test when it says.
    private var steps: [() -> Void] = []

    private func runNextStep() {
        guard !steps.isEmpty else { return XCTFail("no step was scheduled") }
        steps.removeFirst()()
    }

    /// A model with "front" selected (on screen) and the tabs `old` behind it,
    /// shown `minutes` ago in order: the first `minutes` ago, each next one a
    /// minute earlier. `recent` more tabs were shown 6 minutes ago, so with
    /// "front" they can make up the ten tabs shown last.
    private func makeModel(old: [String], shown minutes: Double = 60, recent: Int = 9)
        -> (model: BrowserViewModel, tabs: [String: Tab], engines: [String: SleepEngine]) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-pressure-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: Self.domain)!
        model.tabFreezeThreshold = .thirtyMinutes
        model.tabUnloadThreshold = .fourHours
        model.discardRetryDelays = []
        model.scheduleMemoryPressureStep = { [unowned self] _, work in steps.append(work) }
        var tabs: [String: Tab] = [:]
        var engines: [String: SleepEngine] = [:]
        let recentNames = (0..<recent).map { "recent\($0)" }
        for (index, name) in (["front"] + recentNames + old).enumerated() {
            let url = URL(string: "https://\(name).test/")!
            let tab = store.addTab(kind: .today, title: name, url: url)
            let engine = SleepEngine(url: url)
            model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
            tabs[name] = tab
            engines[name] = engine
            let oldIndex = index - 1 - recent
            model.tabLastShown[tab.id] = oldIndex >= 0 ? ago(minutes + Double(oldIndex)) : ago(6)
        }
        model.selectTab(tabs["front"]!.id)
        for engine in engines.values { engine.calls = [] }
        return (model, tabs, engines)
    }

    private func names(_ count: Int) -> [String] { (0..<count).map { "old\($0)" } }

    private func unloaded(_ model: BrowserViewModel, _ tabs: [String: Tab]) -> Set<String> {
        Set(tabs.filter { model.isTabUnloaded($0.value.id) }.keys)
    }

    private func frozen(_ model: BrowserViewModel, _ tabs: [String: Tab]) -> Set<String> {
        Set(tabs.filter { model.isTabFrozen($0.value.id) }.keys)
    }

    private func events(_ model: BrowserViewModel, _ tab: Tab) -> [String] {
        (model.taskManager.history[TaskManagerStack.historyKey(sidebarID: tab.id.uuidString)]?.events ?? [])
            .map { "\($0.kind.rawValue) \($0.cause.rawValue)" }
    }

    private func logLines(_ file: URL) -> [String] {
        ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map { line in
            // "<time> pid <pid> <text>"
            line.split(separator: " ", maxSplits: 3).dropFirst(3).joined()
        }
    }

    private func scratchLog(_ model: BrowserViewModel) -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("darni-pressure-log-\(UUID().uuidString)/Logs/tab-sleep.log")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent()) }
        model.tabSleepLog = TabSleepLog(url: file)
        return file
    }

    // MARK: A warning: freeze first, then unload in steps up to the limit

    func testAWarningFreezesTheRestAndUnloadsTheOldestInStepsUntilItsLimit() {
        let (model, tabs, engines) = makeModel(old: names(11))
        model.taskManager.startPolling()
        defer { model.taskManager.stopPolling() }

        model.memoryPressureChanged(to: .warning)
        XCTAssertEqual(model.memoryPressureLevel, .warning)
        // old10 was shown longest ago, old0 most recently.
        XCTAssertEqual(unloaded(model, tabs), ["old10", "old9"], "two at a warning's first step")
        XCTAssertEqual(frozen(model, tabs), Set((0...8).map { "old\($0)" }), "the others past the ten are asked to freeze")
        XCTAssertEqual(engines["old10"]!.calls, ["discard"], "not frozen first: it goes at once")
        XCTAssertEqual(engines["old8"]!.calls, ["freeze"], "the rule's own request: Chromium keeps its wait")
        for name in ["front"] + (0..<9).map({ "recent\($0)" }) {
            XCTAssertEqual(engines[name]!.calls, [], "\(name): one of the ten shown last")
        }
        XCTAssertEqual(steps.count, 1, "pressure stays: another step is due")

        runNextStep()
        XCTAssertEqual(unloaded(model, tabs), ["old10", "old9", "old8", "old7"])
        XCTAssertEqual(engines["old8"]!.calls, ["freeze", "discard"])
        runNextStep()
        XCTAssertEqual(unloaded(model, tabs).count, 6, "a warning's limit")
        XCTAssertNil(model.memoryPressurePass, "the pass ends at its limit")
        XCTAssertTrue(steps.isEmpty)
        XCTAssertEqual(model.memoryPressureLevel, .warning, "macOS has not said it eased")

        XCTAssertEqual(events(model, tabs["old10"]!), ["unloaded lowMemory"])
        XCTAssertEqual(events(model, tabs["old8"]!), ["fellAsleep lowMemory", "unloaded lowMemory"])
        XCTAssertEqual(events(model, tabs["old0"]!), ["fellAsleep lowMemory"])
    }

    func testThePassStopsWhenPressureEases() {
        let (model, tabs, _) = makeModel(old: names(11))
        model.memoryPressureChanged(to: .warning)
        XCTAssertEqual(unloaded(model, tabs).count, 2)
        model.memoryPressureChanged(to: .normal)
        XCTAssertNil(model.memoryPressurePass)
        XCTAssertEqual(model.memoryPressureLevel, .normal)
        // The step scheduled before belongs to the pass that ended.
        runNextStep()
        XCTAssertEqual(unloaded(model, tabs).count, 2, "nothing more once it eased")
        // What slept stays asleep: frozen costs nothing and wakes when shown.
        XCTAssertEqual(frozen(model, tabs).count, 9)
    }

    func testAPassWithNothingLeftEndsAtOnce() {
        let (model, _, engines) = makeModel(old: [])
        model.memoryPressureChanged(to: .critical)
        XCTAssertNil(model.memoryPressurePass, "ten tabs: all of them stay")
        XCTAssertTrue(steps.isEmpty)
        for engine in engines.values { XCTAssertEqual(engine.calls, []) }
    }

    // MARK: Critical goes further

    func testCriticalUnloadsMoreAtEachStepAndInAll() {
        let (model, tabs, _) = makeModel(old: names(30))
        model.memoryPressureChanged(to: .critical)
        XCTAssertEqual(unloaded(model, tabs).count, 5)
        for _ in 0..<3 { runNextStep() }
        XCTAssertEqual(unloaded(model, tabs).count, 20, "critical's limit")
        XCTAssertNil(model.memoryPressurePass)
        XCTAssertTrue(steps.isEmpty)
        XCTAssertFalse(unloaded(model, tabs).contains("old0"), "the twenty shown longest ago")
    }

    func testAWarningThatTurnsCriticalGoesOnFurtherAndKeepsItsCount() {
        let (model, tabs, _) = makeModel(old: names(30))
        model.memoryPressureChanged(to: .warning)
        XCTAssertEqual(unloaded(model, tabs).count, 2)
        model.memoryPressureChanged(to: .critical)
        XCTAssertEqual(model.memoryPressurePass?.level, .critical)
        XCTAssertEqual(unloaded(model, tabs).count, 2, "the next step goes further, not a second pass")
        runNextStep()
        XCTAssertEqual(unloaded(model, tabs).count, 7)
        for _ in 0..<3 { runNextStep() }
        XCTAssertEqual(unloaded(model, tabs).count, 20, "the two already unloaded count towards critical's limit")
        XCTAssertNil(model.memoryPressurePass)
        // Back down to a warning: pressure is easing, so no new pass; the five-minute check decides.
        model.memoryPressureChanged(to: .warning)
        XCTAssertEqual(unloaded(model, tabs).count, 20, "a lower level starts no pass of its own after a higher one ended")
    }

    // MARK: Every hold, as the model reads it

    func testUnderPressureEveryHoldStillAppliesAndOnlyAPlainOldTabGoes() {
        let held = ["sound", "call", "callMuted", "shared", "prompt", "device", "notifies", "kept", "unsaved", "plain"]
        let (model, tabs, engines) = makeModel(old: held, shown: 300)
        let id = { (name: String) in tabs[name]!.id }
        model.mediaStateByTab[id("sound")] = WebMediaState(isAudible: true)
        model.captureStateByTab[id("call")] = MediaCaptureState(isCapturingAudio: true)
        // A call with camera and microphone turned off: the page still reports both (its media session).
        model.captureStateByTab[id("callMuted")] = MediaCaptureState(camera: .off, microphone: .off)
        let prompts = PagePromptCenter()
        prompts.ownerTabID = id("call")
        model.screenShareStarted(ScreenShare(kind: .tab, target: id("shared")), site: "call.test", from: prompts)
        engines["prompt"]!.pagePrompts.presentDialog(
            JavaScriptDialogRequest(id: 1, kind: .confirm, message: "Sure?", origin: "https://prompt.test")) { _ in }
        engines["device"]!.answerSiteAccess(SiteAccess(origin: "https://device.test", inUse: ["usb"]))
        engines["notifies"]!.answerSiteAccess(SiteAccess(origin: "https://notifies.test",
                                                         permissions: [.init(type: "notifications", setting: .allow)]))
        XCTAssertEqual(model.store.setKeptFromAutoArchive(true, for: [id("kept")]), [id("kept")])
        model.tabsThatAskedToStay.insert(id("unsaved"))
        for engine in engines.values { engine.calls = [] }

        model.memoryPressureChanged(to: .critical)
        XCTAssertEqual(unloaded(model, tabs), ["plain"])
        for name in ["sound", "call", "callMuted", "shared", "prompt", "device", "notifies"] {
            XCTAssertEqual(engines[name]!.calls, [], "\(name): neither frozen nor unloaded")
        }
        XCTAssertEqual(engines["kept"]!.calls, ["freeze"], "a kept tab may sleep, never unload")
        XCTAssertEqual(engines["unsaved"]!.calls, ["freeze"], "unsaved changes: the same")
    }

    func testThePersonsNeverHoldsUnderPressure() {
        let (model, tabs, engines) = makeModel(old: names(4))
        model.tabUnloadThreshold = .never
        model.memoryPressureChanged(to: .critical)
        XCTAssertEqual(unloaded(model, tabs), [], "Unload: Never")
        XCTAssertEqual(frozen(model, tabs).count, 4, "freezing still applies")
        model.memoryPressureChanged(to: .normal)
        model.tabFreezeThreshold = .never
        for engine in engines.values { engine.calls = [] }
        model.memoryPressureChanged(to: .critical)
        for engine in engines.values { XCTAssertFalse(engine.calls.contains("freeze") || engine.calls.contains("discard")) }
    }

    func testAPageTheEngineWillNotDiscardIsAskedAndAPageThatAsksToStayStays() {
        let (model, tabs, engines) = makeModel(old: ["mail", "plain"], shown: 300)
        engines["mail"]!.discardAnswer = .refusedForNow
        engines["mail"]!.discardAskingAnswer = .askedToStay
        engines["mail"]!.holdsDiscardAsking = true
        model.memoryPressureChanged(to: .warning)
        XCTAssertEqual(engines["mail"]!.calls, ["discard", "discardAsking"])
        engines["mail"]!.pendingDiscardAsks.removeFirst()()
        XCTAssertFalse(model.isTabUnloaded(tabs["mail"]!.id), "never dropped behind the person's back")
        XCTAssertTrue(model.tabsThatAskedToStay.contains(tabs["mail"]!.id))
        XCTAssertTrue(model.isTabUnloaded(tabs["plain"]!.id))
    }

    // MARK: Chromium's reasons not to freeze, for the clock's unload too

    func testTheClockNoLongerUnloadsATabThatMayNotifyUsesADeviceOrIsInACallWithEverythingOff() {
        let (model, tabs, engines) = makeModel(old: ["notifies", "device", "callMuted", "plain"], shown: 5 * 60, recent: 0)
        engines["device"]!.answerSiteAccess(SiteAccess(origin: "https://device.test", inUse: ["bluetooth"]))
        engines["notifies"]!.answerSiteAccess(SiteAccess(origin: "https://notifies.test",
                                                         permissions: [.init(type: "notifications", setting: .allow)]))
        model.captureStateByTab[tabs["callMuted"]!.id] = MediaCaptureState(camera: .off, microphone: .off)
        XCTAssertEqual(model.runAutoFreeze(now: now), [tabs["plain"]!.id])
        XCTAssertEqual(model.runAutoUnload(now: now), [tabs["plain"]!.id])
        for name in ["notifies", "device", "callMuted"] { XCTAssertEqual(engines[name]!.calls, [], name) }

        let sleep = model.taskManagerTabSleep(now: now).byTab
        XCTAssertEqual(sleep[tabs["notifies"]!.id]?.state, .keptAwake(.notifications))
        XCTAssertEqual(sleep[tabs["device"]!.id]?.state, .keptAwake(.usingDevice))
        XCTAssertEqual(sleep[tabs["callMuted"]!.id]?.state, .keptAwake(.capturing))
        XCTAssertEqual(model.sleepTabUnavailable(tabs["notifies"]!.id), .inUse(.notifications), "the person's Sleep says why too")

        // The permission taken back: the next check unloads it.
        engines["notifies"]!.answerSiteAccess(SiteAccess(origin: "https://notifies.test",
                                                         permissions: [.init(type: "notifications", setting: .ask)]))
        XCTAssertEqual(model.runAutoUnload(now: now), [tabs["notifies"]!.id])
    }

    // MARK: A notifying site: only its tab shown last keeps the hold

    private func allowNotifications(_ engine: SleepEngine, site: String) {
        engine.answerSiteAccess(SiteAccess(origin: site, permissions: [.init(type: "notifications", setting: .allow)]))
    }

    func testOnlyTheMailTabShownLastStaysAndTheSitesOtherTabsUnloadOnTheClock() {
        let (model, tabs, engines) = makeModel(old: ["mail1", "mail2", "mail3", "chat", "plain"], shown: 5 * 60, recent: 0)
        let id = { (name: String) in tabs[name]!.id }
        // mail1 was shown most recently of the three.
        for name in ["mail1", "mail2", "mail3"] { allowNotifications(engines[name]!, site: "https://mail.test") }
        allowNotifications(engines["chat"]!, site: "https://chat.test")

        XCTAssertEqual(Set(model.runAutoUnload(now: now)), [id("mail2"), id("mail3"), id("plain")])
        XCTAssertEqual(engines["mail1"]!.calls, [])
        XCTAssertEqual(engines["chat"]!.calls, [], "its site's only tab")
        let sleep = model.taskManagerTabSleep(now: now).byTab
        XCTAssertEqual(sleep[id("mail1")]?.title, "Kept awake: notifications")
        XCTAssertEqual(sleep[id("mail2")]?.title, "Unloaded", "no special state")
        XCTAssertEqual(model.sleepTabUnavailable(id("mail1")), .inUse(.notifications))

        // Shown again, mail3 becomes the site's tab shown last: the hold moves to it, and mail1 unloads.
        model.selectTab(id("mail3"))
        engines["mail3"]!.isDiscarded = false
        model.selectTab(id("front"))
        XCTAssertEqual(model.runAutoUnload(now: now), [id("mail1")])
        XCTAssertEqual(model.taskManagerTabSleep(now: now).byTab[id("mail3")]?.state, .keptAwake(.notifications))
        XCTAssertEqual(model.taskManagerTabSleep(now: now).byTab[id("mail1")]?.title, "Unloaded")
        model.tabLastShown[id("mail3")] = ago(5 * 60)
        XCTAssertEqual(model.runAutoUnload(now: now), [], "the site's last tab keeps its hold however long ago")
    }

    func testUnderPressureAtEveryLevelOnlyTheSitesTabShownLastIsKept() {
        for level in [MemoryPressureLevel.warning, .critical] {
            steps = []
            let (model, tabs, engines) = makeModel(old: ["mail1", "mail2", "mail3"], shown: 300)
            for name in ["mail1", "mail2", "mail3"] { allowNotifications(engines[name]!, site: "https://mail.test") }
            model.memoryPressureChanged(to: level)
            XCTAssertEqual(unloaded(model, tabs), ["mail2", "mail3"], level.title)
            XCTAssertEqual(engines["mail1"]!.calls, [], level.title)
        }
    }

    // MARK: What slept for low memory stays asleep, and says so

    func testATabFrozenForLowMemoryIsNotWokenAsNoLongerDueAndWakesWhenShown() {
        // Hidden 6 to 10 minutes: past a warning's five, short of the rule's thirty.
        let (model, tabs, engines) = makeModel(old: names(5), shown: 7, recent: 9)
        for name in (0..<9).map({ "recent\($0)" }) { model.tabLastShown[tabs[name]!.id] = ago(2) }
        model.tabUnloadThreshold = .never
        model.memoryPressureChanged(to: .warning)
        XCTAssertEqual(frozen(model, tabs).count, 5)
        XCTAssertEqual(model.tabsSleptForLowMemory.count, 5)
        model.memoryPressureChanged(to: .normal)

        model.runAutoFreeze(now: now)
        XCTAssertEqual(frozen(model, tabs).count, 5, "the five-minute check leaves them asleep")
        XCTAssertFalse(engines["old0"]!.calls.contains("unfreeze"))

        model.selectTab(tabs["old0"]!.id)
        XCTAssertFalse(model.isTabFrozen(tabs["old0"]!.id), "shown: awake")
        XCTAssertFalse(model.tabsSleptForLowMemory.contains(tabs["old0"]!.id))

        // Freezing turned off: the rest wake too.
        model.tabFreezeThreshold = .never
        XCTAssertEqual(frozen(model, tabs), [])
        XCTAssertTrue(model.tabsSleptForLowMemory.isEmpty)
    }

    func testTheTaskManagerSaysWhichTabsSleptForLowMemoryUntilTheyWake() {
        let (model, tabs, engines) = makeModel(old: names(3))
        model.memoryPressureChanged(to: .warning)
        let sleep = model.taskManagerTabSleep(now: now)
        let gone = tabs["old2"]!.id, asleep = tabs["old0"]!.id
        XCTAssertEqual(sleep.byTab[gone]?.title, "Unloaded: low memory")
        XCTAssertEqual(sleep.byTab[asleep]?.title, "Sleeping: low memory")
        XCTAssertEqual(sleep.byTab[tabs["front"]!.id]?.title, "Active")
        XCTAssertEqual(sleep.unloaded.first { $0.id == gone.uuidString }?.lowMemory, true)

        model.selectTab(gone)
        // As Chromium does when it shows a discarded page: it loads again.
        engines["old2"]!.isDiscarded = false
        model.selectTab(tabs["front"]!.id)
        XCTAssertNil(model.taskManagerTabSleep(now: now).unloaded.first { $0.id == gone.uuidString }, "loaded again")
        XCTAssertEqual(model.taskManagerTabSleep(now: now).byTab[gone]?.title, "Active")

        // An unload by the person is the person's, not low memory's.
        model.unloadTab(asleep)
        XCTAssertEqual(model.taskManagerTabSleep(now: now).byTab[asleep]?.title, "Unloaded")
    }

    func testTheLogSaysWhatThePassDidWithTabIdsOnly() throws {
        let (model, tabs, _) = makeModel(old: names(3))
        let file = scratchLog(model)
        model.memoryPressureChanged(to: .warning)
        model.memoryPressureChanged(to: .normal)
        let lines = logLines(file)
        XCTAssertEqual(lines.first, "memory pressure warning: tab sleep starts; the 10 tabs shown last stay loaded")
        XCTAssertTrue(lines.contains("tab \(tabs["old2"]!.id.uuidString) unloaded (memory pressure: warning)"), "\(lines)")
        XCTAssertTrue(lines.contains("tab \(tabs["old1"]!.id.uuidString) unloaded (memory pressure: warning)"), "\(lines)")
        XCTAssertTrue(lines.contains("tab \(tabs["old0"]!.id.uuidString) freeze requested (memory pressure: warning)"), "\(lines)")
        XCTAssertEqual(lines.last, "memory pressure pass ended (pressure eased): 1 asked to freeze, 2 unloaded")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains(".test") || text.contains("old"), "no address and no title: \(text)")
    }

    // MARK: While memory stays low

    func testTheFiveMinuteCheckStartsAnotherPassWhileMemoryStaysLow() {
        let (model, tabs, _) = makeModel(old: names(14))
        model.memoryPressureChanged(to: .warning)
        runNextStep()
        runNextStep()
        XCTAssertEqual(unloaded(model, tabs).count, 6)
        XCTAssertNil(model.memoryPressurePass)
        model.continueMemoryPressureIfStillLow()
        XCTAssertEqual(unloaded(model, tabs).count, 8, "a new pass, with a new limit")
        model.memoryPressureChanged(to: .normal)
        model.continueMemoryPressureIfStillLow()
        XCTAssertEqual(unloaded(model, tabs).count, 8, "eased: nothing")
    }

    // MARK: Waking from sleep

    func testWakingFromSleepRunsTheChecksAtOnce() {
        let (model, tabs, _) = makeModel(old: ["overdue", "sleepy", "fresh"], shown: 0, recent: 0)
        model.tabLastShown[tabs["overdue"]!.id] = ago(5 * 60)
        model.tabLastShown[tabs["sleepy"]!.id] = ago(45)
        model.tabLastShown[tabs["fresh"]!.id] = ago(10)
        let file = scratchLog(model)
        let done = model.systemDidWake(now: now)
        XCTAssertEqual(done.unloaded, [tabs["overdue"]!.id])
        XCTAssertEqual(done.frozen, [tabs["sleepy"]!.id])
        XCTAssertTrue(model.isTabUnloaded(tabs["overdue"]!.id))
        XCTAssertTrue(model.isTabFrozen(tabs["sleepy"]!.id))
        XCTAssertFalse(model.isTabFrozen(tabs["fresh"]!.id))
        XCTAssertEqual(logLines(file).last, "the Mac woke: tab sleep checked at once: 1 asked to freeze, 1 unloaded")
    }

    // MARK: Listening to macOS

    func testTheWatchTurnsMacOSEventsIntoLevelsAndHearsTheWake() {
        let center = NotificationCenter()
        var levels: [MemoryPressureLevel] = []
        var wakes = 0
        let watch = TabSleepSystemWatch(center: center, onPressure: { levels.append($0) }, onWake: { wakes += 1 })
        watch.handlePressure(.warning)
        watch.handlePressure(.critical)
        watch.handlePressure(.normal)
        XCTAssertEqual(levels, [.warning, .critical, .normal])
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(wakes, 1)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(wakes, 1, "only the wake")
        watch.stop()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        watch.handlePressure(.critical)
        XCTAssertEqual(wakes, 1, "stopped")
        XCTAssertEqual(levels.count, 3)
    }

    func testTheModelsWatchReachesThePassAndTheWakeCheck() {
        let (model, tabs, _) = makeModel(old: names(3), shown: 5 * 60)
        let center = NotificationCenter()
        model.startTabSleepSystemWatch(center: center)
        XCTAssertNotNil(model.tabSleepSystemWatch)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(unloaded(model, tabs).count, 3, "overdue at wake: unloaded at once")
        model.tabSleepSystemWatch?.handlePressure(.critical)
        XCTAssertEqual(model.memoryPressureLevel, .critical)
        // Starting it again replaces the watch; it never doubles.
        let first = model.tabSleepSystemWatch
        model.startTabSleepSystemWatch(center: center)
        XCTAssertFalse(first === model.tabSleepSystemWatch)
        XCTAssertTrue(first?.isStopped == true)
    }

    // MARK: Settings

    func testTheSettingsSayLowMemoryAndTheNewHolds() {
        XCTAssertTrue(TabSleepSettings.unloadDetail.contains("When your Mac runs low on memory"), TabSleepSettings.unloadDetail)
        XCTAssertTrue(TabSleepSettings.unloadDetail.contains("the 10 you used last"), TabSleepSettings.unloadDetail)
        XCTAssertTrue(TabSleepSettings.freezeDetail.contains("uses a device") && TabSleepSettings.freezeDetail.contains("notifications"),
                      TabSleepSettings.freezeDetail)
    }
}
