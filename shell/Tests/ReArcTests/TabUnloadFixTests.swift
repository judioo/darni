import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// The automatic unload did not give memory back (owner, 2026-12-10: 36.8 GB,
/// tabs idle for six hours to two days still "Sleeping" or "Falling asleep",
/// two unloaded, six mail tabs "Active / Now"). Two causes, each with its
/// test here, and the two rules added with the fix
/// (docs/releases/next/tab-unload-fix.md):
///
/// 1. Chromium refuses to discard a page with a handler for leaving it, and
///    the automatic unload left such a page loaded for good. It now asks the
///    page to close; a page with unsaved input stays.
/// 2. The tab a space off screen remembers counted as on screen. Tab sleep
///    now counts what a window shows.
/// 3. A tab still "falling asleep" at the unload threshold is unloaded.
/// 4. A window that closes leaves its tabs ten minutes.
final class TabUnloadFixTests: XCTestCase {
    private let hour: TimeInterval = 3600
    private let minute: TimeInterval = 60

    // MARK: Fixtures

    /// One domain for the class, emptied before and after each test and removed with its
    /// file at the end: the app's own defaults are never written, and nothing is left behind.
    private static let domain = "darni-unload-fix-tests"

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
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(domain).plist")
        try? FileManager.default.removeItem(at: file)
        super.tearDown()
    }

    private func makeModel(_ store: SidebarStore) -> BrowserViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-unload-fix-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: Self.domain)!
        model.tabFreezeThreshold = .thirtyMinutes
        model.tabUnloadThreshold = .fourHours
        model.discardRetryDelays = [0.01, 0.01, 0.01]
        // A page that comes back gets a stand-in, never a real engine and never the network.
        model.engineHost.makeEngineForTesting = { _, _, _, _ in SleepEngine(url: URL(string: "about:blank")!) }
        return model
    }

    @discardableResult
    private func adopt(_ model: BrowserViewModel, _ tab: Tab) -> SleepEngine {
        let engine = SleepEngine(url: tab.url)
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        return engine
    }

    private func engine(_ model: BrowserViewModel, _ tab: Tab) -> SleepEngine? {
        model.engineHost.engine(forTabID: tab.id, profileID: model.profileID(for: tab)) as? SleepEngine
    }

    private func events(_ model: BrowserViewModel, _ tab: Tab) -> [String] {
        (model.taskManager.history[TaskManagerStack.historyKey(sidebarID: tab.id.uuidString)]?.events ?? [])
            .map { "\($0.kind.rawValue) \($0.cause.rawValue)" }
    }

    /// Spins the main queue until `condition` holds (a refused discard is tried again a moment later,
    /// and a page answers a close on a later turn).
    @discardableResult
    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return condition()
    }

    /// Lets everything that is on its way arrive: the retries and a page's answer.
    private func settle(_ seconds: TimeInterval = 0.3) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// One space, one implied window: "front" on screen and `names` behind it, each loaded
    /// and last shown `shown` ago. The engine refuses to discard the pages in `guarded`, as
    /// Chromium refuses every page with a beforeunload, unload or pagehide handler.
    private func makeOneWindow(_ names: [String], guarded: Set<String> = [], shown: TimeInterval = 5 * 3600, now: Date)
        -> (model: BrowserViewModel, tabs: [String: Tab], engines: [String: SleepEngine]) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = makeModel(store)
        var tabs: [String: Tab] = [:]
        var engines: [String: SleepEngine] = [:]
        for name in ["front"] + names {
            let tab = store.addTab(kind: .today, title: name, url: URL(string: "https://\(name).test/")!)
            tabs[name] = tab
            engines[name] = adopt(model, tab)
            if guarded.contains(name) { engines[name]!.discardAnswer = .refusedForNow }
            model.tabLastShown[tab.id] = now.addingTimeInterval(-shown)
        }
        model.selectTab(tabs["front"]!.id)
        for engine in engines.values { engine.calls = [] }
        return (model, tabs, engines)
    }

    // MARK: 1. A page the engine will not discard

    /// The cause's test: on the code before the fix the tab was asked 1,152 times in a day
    /// and was still loaded. Now the page is asked to close, agrees, and the tab is unloaded.
    func testAPageTheEngineWillNotDiscardIsAskedToCloseAndItsTabIsUnloaded() throws {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail", "plain"], guarded: ["mail"], now: now)
        let mail = tabs["mail"]!, guarded = engines["mail"]!
        guarded.pageCloseAnswer = true
        let order = model.store.displayTabs().map(\.id)

        XCTAssertEqual(Set(model.runAutoUnload(now: now)), [mail.id, tabs["plain"]!.id], "both are due")
        XCTAssertTrue(engines["plain"]!.isDiscarded, "a page the engine discards goes as before, at once")
        XCTAssertFalse(model.isTabUnloaded(mail.id), "the refused one waits for its page's answer")
        XCTAssertTrue(waitUntil { self.engine(model, mail) == nil }, "the page closed, and its engine went")

        XCTAssertEqual(guarded.count("discard"), 4, "the engine was asked, and three more times")
        XCTAssertEqual(guarded.count("closeQuietly"), 1, "then the page, once, with nobody to answer")
        XCTAssertEqual(guarded.count("close"), 0)
        XCTAssertEqual(guarded.questionsShown, 0)
        XCTAssertTrue(model.isTabUnloaded(mail.id), "its row dims")
        XCTAssertFalse(model.canUnloadTab(mail.id))
        XCTAssertEqual(model.store.displayTabs().map(\.id), order, "the tab stays where it is in the sidebar")
        XCTAssertEqual(model.store.selectedItemID, tabs["front"]!.id, "the selection is as it was")
        XCTAssertEqual(engines["front"]!.calls, [], "and nothing loaded")

        // Checked again: nothing left to do, and nothing asked of anybody.
        XCTAssertEqual(model.runAutoUnload(now: now.addingTimeInterval(300)), [])
        settle()
        XCTAssertNil(engine(model, mail))

        // Chosen: it loads again, in a new engine.
        model.selectTab(mail.id)
        let fresh = try XCTUnwrap(engine(model, mail))
        XCTAssertFalse(fresh === guarded)
        XCTAssertFalse(model.isTabUnloaded(mail.id))
        XCTAssertEqual(fresh.count("load"), 1, "its address loads when it is chosen")
    }

    /// The Task Manager's history files the unload under "automatic", as a discard's.
    func testTheTaskManagersHistorySaysTheTabWasUnloadedAutomatically() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail"], guarded: ["mail"], now: now)
        engines["mail"]!.pageCloseAnswer = true
        model.taskManager.startPolling()
        defer { model.taskManager.stopPolling() }
        model.runAutoUnload(now: now)
        XCTAssertTrue(waitUntil { self.engine(model, tabs["mail"]!) == nil })
        XCTAssertEqual(events(model, tabs["mail"]!), ["unloaded automatic"])
    }

    /// Unsaved input: the page asks "Leave site?". Nobody is asked, nothing shows, the page
    /// stays, and it is left alone until it has been shown again.
    func testAPageWithUnsavedInputStaysLoadedAndIsNotAskedAgainUntilItIsShown() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["draft"], guarded: ["draft"], now: now)
        let draft = tabs["draft"]!, page = engines["draft"]!
        page.pageCloseAnswer = false

        XCTAssertEqual(model.runAutoUnload(now: now), [draft.id])
        XCTAssertTrue(waitUntil { model.tabsThatAskedToStay.contains(draft.id) })
        XCTAssertTrue(engine(model, draft) === page, "the same page, still loaded")
        XCTAssertFalse(model.isTabUnloaded(draft.id))
        XCTAssertEqual(page.questionsShown, 0, "no \"Leave site?\" was shown")
        XCTAssertFalse(page.pagePrompts.hasPendingPrompt)
        XCTAssertEqual(page.count("closeQuietly"), 1)
        XCTAssertEqual(model.store.selectedItemID, tabs["front"]!.id, "its window was not brought to it")

        // The next checks leave it: not due, not asked, the engine not asked either.
        page.calls = []
        for check in 1...12 {
            XCTAssertEqual(model.runAutoUnload(now: now.addingTimeInterval(Double(check) * 300)), [])
        }
        settle()
        XCTAssertEqual(page.calls, [], "asked nothing for an hour")
        // It may still sleep: a frozen page loses nothing.
        XCTAssertEqual(model.runAutoFreeze(now: now.addingTimeInterval(3600)), [draft.id])
        XCTAssertTrue(model.isTabFrozen(draft.id))

        // Shown, then left again for the threshold: it is asked again (the input may be saved by now).
        let later = now.addingTimeInterval(2 * hour)
        model.selectTab(draft.id)
        model.noteVisibleTabsShown(at: later)
        XCTAssertFalse(model.tabsThatAskedToStay.contains(draft.id))
        model.selectTab(tabs["front"]!.id)
        page.calls = []
        page.pageCloseAnswer = true
        XCTAssertEqual(model.runAutoUnload(now: later.addingTimeInterval(3 * hour)), [], "three hours unseen: not yet")
        XCTAssertEqual(model.runAutoUnload(now: later.addingTimeInterval(4 * hour + 1)), [draft.id])
        XCTAssertTrue(waitUntil { self.engine(model, draft) == nil })
        XCTAssertTrue(model.isTabUnloaded(draft.id))
    }

    /// The page is asked only when the tab would still be unloaded: not once it is in use
    /// (here a call that started during the retries), and not once a window shows it.
    func testThePageIsNotAskedOnceTheTabIsInUseOrOnScreen() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["call", "chosen"], guarded: ["call", "chosen"], now: now)
        model.discardRetryDelays = [0.05, 0.05, 0.05]
        for name in ["call", "chosen"] { engines[name]!.pageCloseAnswer = true }
        XCTAssertEqual(Set(model.runAutoUnload(now: now)), [tabs["call"]!.id, tabs["chosen"]!.id])
        model.captureStateByTab[tabs["call"]!.id] = MediaCaptureState(isCapturingAudio: true)
        model.selectTab(tabs["chosen"]!.id)
        settle(0.6)
        for name in ["call", "chosen"] {
            XCTAssertEqual(engines[name]!.count("closeQuietly"), 0, name)
            XCTAssertTrue(engine(model, tabs[name]!) === engines[name]!, "\(name) keeps its page")
            XCTAssertFalse(model.isTabUnloaded(tabs[name]!.id), name)
        }
        XCTAssertEqual(engines["chosen"]!.count("discard"), 1, "a tab back on screen is not asked again")
    }

    /// The person chooses the tab while its page is closing: it loads again, as a tab chosen
    /// after an unload does.
    func testATabChosenWhileItsPageIsClosingLoadsAgain() throws {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail"], guarded: ["mail"], now: now)
        let mail = tabs["mail"]!, page = engines["mail"]!
        page.pageCloseAnswer = true
        page.holdsPageClose = true
        model.runAutoUnload(now: now)
        XCTAssertTrue(waitUntil { page.pendingPageCloses.count == 1 }, "the page was asked and has not answered")
        // Asked once: the next check does not ask a page that has not answered.
        model.runAutoUnload(now: now.addingTimeInterval(300))
        settle()
        XCTAssertEqual(page.count("closeQuietly"), 1)

        model.selectTab(mail.id)
        XCTAssertTrue(engine(model, mail) === page)
        page.pendingPageCloses.removeFirst()()
        let fresh = try XCTUnwrap(engine(model, mail), "the tab on screen has a page again")
        XCTAssertFalse(fresh === page)
        XCTAssertEqual(fresh.count("load"), 1)
        XCTAssertFalse(model.isTabUnloaded(mail.id))
        XCTAssertEqual(model.store.selectedItemID, mail.id)
    }

    /// A tab closed while its page was being asked: the answer finds nothing to settle.
    func testATabClosedWhileItsPageIsAskedStaysClosed() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail"], guarded: ["mail"], now: now)
        let mail = tabs["mail"]!, page = engines["mail"]!
        page.pageCloseAnswer = true
        page.holdsPageClose = true
        model.runAutoUnload(now: now)
        XCTAssertTrue(waitUntil { page.pendingPageCloses.count == 1 })
        model.deleteTabNow(mail.id)
        page.pendingPageCloses.removeFirst()()
        XCTAssertNil(model.store.tab(withID: mail.id))
        XCTAssertFalse(model.unloadedTabIDs.contains(mail.id), "no unloaded mark for a tab that is gone")
        XCTAssertFalse(model.tabsAskedToCloseForUnload.contains(mail.id))
    }

    /// Never: nothing is unloaded, and no page is asked anything.
    func testWithTheUnloadSetToNeverNoPageIsAskedToClose() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail", "plain"], guarded: ["mail"], shown: 48 * 3600, now: now)
        engines["mail"]!.pageCloseAnswer = true
        model.tabUnloadThreshold = .never
        XCTAssertEqual(model.runAutoUnload(now: now), [])
        settle()
        for name in ["mail", "plain"] {
            XCTAssertEqual(engines[name]!.calls, [], name)
            XCTAssertFalse(model.isTabUnloaded(tabs[name]!.id), name)
        }
    }

    // MARK: The close in flight (the Chromium engine's rules)

    func testTheAutomaticUnloadsCloseAnswersLeaveSiteWithStayAndThePersonsDoesNot() {
        var flight = PageCloseInFlight()
        XCTAssertFalse(flight.answersLeaveSiteWithStay, "nothing is in flight")
        var heard: [String] = []
        XCTAssertEqual(flight.start(askingThePerson: false) { heard.append("unload \($0)") }, .ask)
        XCTAssertTrue(flight.isRequested)
        XCTAssertTrue(flight.answersLeaveSiteWithStay)
        flight.finished().forEach { $0(false) }
        XCTAssertEqual(heard, ["unload false"])
        XCTAssertFalse(flight.isRequested)
        XCTAssertFalse(flight.answersLeaveSiteWithStay)

        XCTAssertEqual(flight.start(askingThePerson: true) { heard.append("person \($0)") }, .ask)
        XCTAssertFalse(flight.answersLeaveSiteWithStay, "the person's \"Leave site?\" is theirs to answer")
        flight.finished().forEach { $0(true) }
        XCTAssertEqual(heard, ["unload false", "person true"])
    }

    func testOneCloseIsInFlightAtATime() {
        var heard: [String] = []
        // A second close of the person's changes nothing, and hears nothing.
        var flight = PageCloseInFlight()
        XCTAssertEqual(flight.start(askingThePerson: true) { heard.append("first \($0)") }, .ask)
        XCTAssertEqual(flight.start(askingThePerson: true) { heard.append("second \($0)") }, .waits)
        // The automatic unload does not join it, and does not make its question silent.
        XCTAssertEqual(flight.start(askingThePerson: false) { heard.append("unload \($0)") }, .refused)
        XCTAssertFalse(flight.answersLeaveSiteWithStay)
        flight.finished().forEach { $0(true) }
        XCTAssertEqual(heard, ["first true"])

        // The person's close while the automatic unload's waits: the question is theirs
        // now, and their close hears the answer first.
        heard = []
        XCTAssertEqual(flight.start(askingThePerson: false) { heard.append("unload \($0)") }, .ask)
        XCTAssertEqual(flight.start(askingThePerson: true) { heard.append("person \($0)") }, .waits)
        XCTAssertFalse(flight.answersLeaveSiteWithStay)
        XCTAssertEqual(flight.start(askingThePerson: true) { heard.append("again \($0)") }, .waits)
        flight.finished().forEach { $0(true) }
        XCTAssertEqual(heard, ["person true", "unload true"])

        // The engine did not take the request: nothing is in flight, nobody hears anything.
        heard = []
        XCTAssertEqual(flight.start(askingThePerson: false) { heard.append("unload \($0)") }, .ask)
        flight.rejected()
        XCTAssertFalse(flight.isRequested)
        XCTAssertTrue(flight.finished().isEmpty)
        XCTAssertEqual(heard, [])
    }

    func testTheFileLogSaysWhatBecameOfAPageTheEngineWouldNotDiscardWithTheTabIdOnly() throws {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail", "draft"], guarded: ["mail", "draft"], now: now)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("darni-unload-fix-\(UUID().uuidString).log")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        model.tabSleepLog = TabSleepLog(url: file)
        engines["mail"]!.pageCloseAnswer = true
        engines["draft"]!.pageCloseAnswer = false
        model.runAutoUnload(now: now)
        XCTAssertTrue(waitUntil { self.engine(model, tabs["mail"]!) == nil && model.tabsThatAskedToStay.contains(tabs["draft"]!.id) })
        let log = try String(contentsOf: file, encoding: .utf8)
        let mail = tabs["mail"]!.id.uuidString, draft = tabs["draft"]!.id.uuidString
        for line in ["tab \(mail) not discarded by the engine; asked to close for the unload", "tab \(mail) closed its page; unloaded",
                     "tab \(draft) not discarded by the engine; asked to close for the unload",
                     "tab \(draft) asked to stay (unsaved changes); left loaded until it is shown"] {
            XCTAssertTrue(log.contains(line), line)
        }
        XCTAssertFalse(log.contains(".test"), "no address")
        XCTAssertFalse(log.contains("mail ") || log.contains("draft "), "no title")
    }

    // MARK: 2. What is on screen

    /// The cause's test: a space no window shows remembers a tab, and tab sleep counted
    /// that tab as on screen ("Active / Now", marked shown at every check, never frozen,
    /// never unloaded). It is on no screen: it sleeps and unloads on the usual clock.
    func testTheTabASpaceOffScreenRemembersSleepsAndUnloadsOnTheUsualClock() throws {
        let store = SidebarStore(spaces: [Space(name: "A", sortRank: "a")])
        let model = makeModel(store)
        let a = store.activeSpaceID
        let b = store.addSpace(name: "B")
        let front = store.addTab(kind: .today, title: "Front", url: URL(string: "https://front.test/")!, in: a)
        let mail = store.addTab(kind: .today, title: "Mail", url: URL(string: "https://mail.test/")!, in: b.id)
        let frontEngine = adopt(model, front), mailEngine = adopt(model, mail)
        store.selectSpace(b.id)
        model.selectTab(mail.id)
        store.selectSpace(a)
        model.selectTab(front.id)
        for engine in [frontEngine, mailEngine] { engine.calls = [] }
        XCTAssertTrue(model.isTabShownOrRemembered(mail.id), "space B would show it when it comes back")
        XCTAssertFalse(model.isTabInAWindow(mail.id), "and no window shows space B")
        XCTAssertEqual(model.tabIDsInWindows, [front.id])

        let now = Date()
        let lastSeen = now.addingTimeInterval(-45 * minute)
        model.tabLastShown[mail.id] = lastSeen
        var sleep = try XCTUnwrap(model.taskManagerTabSleep(now: now).byTab[mail.id])
        XCTAssertFalse(sleep.isOnScreen, "the Task Manager said \"Active / Now\"")
        XCTAssertEqual(sleep.idle, 45 * minute)
        XCTAssertNil(model.sleepTabUnavailable(mail.id), "Sleep Tab applies to it")

        // 45 minutes unseen: frozen, not unloaded, and the checks do not mark it shown.
        XCTAssertEqual(model.runAutoUnload(now: now), [])
        XCTAssertEqual(model.runAutoFreeze(now: now), [mail.id])
        XCTAssertEqual(model.tabLastShown[mail.id], lastSeen)
        XCTAssertEqual(mailEngine.calls, ["freeze"])
        mailEngine.isPageFrozen = true
        sleep = try XCTUnwrap(model.taskManagerTabSleep(now: now).byTab[mail.id])
        XCTAssertEqual(sleep.state, .sleeping)

        // Four hours unseen: unloaded. The tab on screen never is.
        let later = lastSeen.addingTimeInterval(4 * hour)
        XCTAssertEqual(model.runAutoUnload(now: later), [mail.id])
        XCTAssertTrue(mailEngine.isDiscarded)
        XCTAssertTrue(model.isTabUnloaded(mail.id))
        XCTAssertEqual(model.runAutoUnload(now: later.addingTimeInterval(48 * hour)), [], "the tab a window shows stays")
        XCTAssertFalse(model.isTabUnloaded(front.id))

        // Back in space B: nothing loads by itself. The space is blank until a tab is chosen.
        mailEngine.calls = []
        model.selectSpace(b.id)
        XCTAssertNil(store.selectedItemID)
        XCTAssertEqual(mailEngine.calls, [], "its page is not loaded for the switch")
    }

    /// A tab a window that is not the key one shows is on screen, however long.
    func testATabShownInAnyWindowIsOnScreen() {
        let store = SidebarStore(spaces: [Space(name: "A", sortRank: "a")])
        let model = makeModel(store)
        let a = store.activeSpaceID
        let b = store.addSpace(name: "B")
        let front = store.addTab(kind: .today, title: "Front", url: URL(string: "https://front.test/")!, in: a)
        let behind = store.addTab(kind: .today, title: "Behind", url: URL(string: "https://behind.test/")!, in: b.id)
        let engines = [adopt(model, front), adopt(model, behind)]
        let key = SidebarWindowID(), other = SidebarWindowID()
        store.registerWindow(other, spaceID: b.id)
        model.windowBecameKey(other)
        model.selectTab(behind.id)
        store.registerWindow(key, spaceID: a)
        model.windowBecameKey(key)
        model.selectTab(front.id)
        for engine in engines { engine.calls = [] }
        XCTAssertEqual(model.tabIDsInWindows, [front.id, behind.id])
        XCTAssertEqual(model.tabLastShownWindow[behind.id], other)
        XCTAssertEqual(model.tabLastShownWindow[front.id], key)

        let now = Date()
        for id in [front.id, behind.id] { model.tabLastShown[id] = now.addingTimeInterval(-48 * hour) }
        XCTAssertEqual(model.runAutoUnload(now: now), [])
        XCTAssertEqual(model.runAutoFreeze(now: now), [])
        XCTAssertEqual(model.tabLastShown[behind.id], now, "on screen: seen now")
        for engine in engines { XCTAssertEqual(engine.calls, []) }
    }

    // MARK: 3. Falling asleep

    /// A page with a lock or a live connection is asked to freeze and never does: "Falling
    /// asleep" for days. At the unload threshold it is unloaded like any other, by a discard
    /// or, where the engine refuses, through its page; the holds still keep a tab in use.
    func testATabStillFallingAsleepAtTheUnloadThresholdIsUnloaded() throws {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["feed", "chat", "radio", "recent"], guarded: ["chat"], shown: 3 * 3600, now: now)
        model.tabLastShown[tabs["recent"]!.id] = now.addingTimeInterval(-40 * minute)
        engines["chat"]!.pageCloseAnswer = true
        // Asked to freeze 2.5 hours ago; none of the pages has stopped.
        XCTAssertEqual(Set(model.runAutoFreeze(now: now)), Set(["feed", "chat", "radio", "recent"].map { tabs[$0]!.id }))
        for name in ["feed", "chat", "radio", "recent"] { engines[name]!.isPageFrozen = false }
        let states = model.taskManagerTabSleep(now: now).byTab
        for name in ["feed", "chat", "radio", "recent"] { XCTAssertEqual(states[tabs[name]!.id]?.state, .fallingAsleep, name) }
        XCTAssertEqual(model.runAutoUnload(now: now), [], "three hours unseen: still falling asleep, not unloaded yet")

        // An hour on: unseen for the four hours. The radio started to play meanwhile.
        let due = now.addingTimeInterval(hour)
        model.mediaStateByTab[tabs["radio"]!.id] = WebMediaState(isAudible: true)
        XCTAssertEqual(Set(model.runAutoUnload(now: due)), [tabs["feed"]!.id, tabs["chat"]!.id])
        XCTAssertTrue(engines["feed"]!.isDiscarded, "discarded")
        XCTAssertTrue(waitUntil { self.engine(model, tabs["chat"]!) == nil }, "closed through its page")
        for name in ["feed", "chat"] {
            XCTAssertTrue(model.isTabUnloaded(tabs[name]!.id), name)
            XCTAssertEqual(model.taskManagerTabSleep(now: due).unloaded.first { $0.id == tabs[name]!.id.uuidString }?.wasUnloaded, true, name)
        }
        XCTAssertFalse(model.isTabUnloaded(tabs["radio"]!.id), "a tab that plays is kept, falling asleep or not")
        XCTAssertFalse(model.isTabUnloaded(tabs["recent"]!.id), "under the threshold")
        XCTAssertFalse(engines["radio"]!.calls.contains("discard"))
    }

    // MARK: 4. A window closes

    private struct Windows {
        let model: BrowserViewModel
        let first: SidebarWindowID
        let second: SidebarWindowID
        var tabs: [String: Tab]
        var engines: [String: SleepEngine]
        /// When the second window showed its last tab.
        let start: Date
    }

    /// Two windows on one space. The first (the key one, in the end) shows "kept" and
    /// showed "earlier" before it. The second showed `inSecond` one after the other, the
    /// last of them still on its screen. `kinds`: a tab's place, Today unless named.
    private func makeTwoWindows(inSecond: [String], kinds: [String: Tab.Kind] = [:], guarded: Set<String> = []) -> Windows {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = makeModel(store)
        var tabs: [String: Tab] = [:]
        var engines: [String: SleepEngine] = [:]
        for name in ["kept", "earlier"] + inSecond {
            let tab = store.addTab(kind: kinds[name] ?? .today, title: name, url: URL(string: "https://\(name).test/")!)
            tabs[name] = tab
            engines[name] = adopt(model, tab)
            if guarded.contains(name) {
                engines[name]!.discardAnswer = .refusedForNow
                engines[name]!.pageCloseAnswer = true
            }
        }
        let first = SidebarWindowID(), second = SidebarWindowID()
        let start = Date()
        store.registerWindow(first)
        model.windowBecameKey(first)
        model.selectTab(tabs["earlier"]!.id)
        model.selectTab(tabs["kept"]!.id)
        store.registerWindow(second)
        model.windowBecameKey(second)
        for name in inSecond { model.selectTab(tabs[name]!.id) }
        model.windowBecameKey(first)
        // Twenty minutes ago, all of it: nothing is near the four hours.
        for name in ["earlier"] + inSecond.dropLast() { model.tabLastShown[tabs[name]!.id] = start.addingTimeInterval(-20 * 60) }
        for engine in engines.values { engine.calls = [] }
        return Windows(model: model, first: first, second: second, tabs: tabs, engines: engines, start: start)
    }

    private func ids(_ windows: Windows, _ names: [String]) -> Set<Tab.ID> { Set(names.map { windows.tabs[$0]!.id }) }

    /// The owner's case: a window closes, and the tabs it showed last (the one on its
    /// screen and those before it) are unloaded ten minutes later, not four hours later.
    /// The other window's tabs are not touched: the one it shows, and one it showed before.
    func testClosingAWindowUnloadsTheTabsItShowedLastTenMinutesLater() {
        let w = makeTwoWindows(inSecond: ["one", "two", "three"])
        let model = w.model
        XCTAssertEqual(model.visibleTabIDs(in: w.second), [w.tabs["three"]!.id])
        for name in ["one", "two", "three"] { XCTAssertEqual(model.tabLastShownWindow[w.tabs[name]!.id], w.second, name) }
        for name in ["kept", "earlier"] { XCTAssertEqual(model.tabLastShownWindow[w.tabs[name]!.id], w.first, name) }

        let closed = w.start.addingTimeInterval(60)
        model.forgetBrowserWindow(w.second, at: closed)
        XCTAssertEqual(Set(model.tabWindowClosedAt.keys), ids(w, ["one", "two", "three"]))
        XCTAssertEqual(model.tabLastShown[w.tabs["three"]!.id], closed, "on screen until its window closed")

        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(9 * minute + 59)), [], "not before the ten minutes")
        for engine in w.engines.values { XCTAssertEqual(engine.calls, []) }
        XCTAssertEqual(Set(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute))), ids(w, ["one", "two", "three"]))
        for name in ["one", "two", "three"] {
            XCTAssertTrue(w.engines[name]!.isDiscarded, name)
            XCTAssertTrue(model.isTabUnloaded(w.tabs[name]!.id), name)
            XCTAssertNotNil(model.store.tab(withID: w.tabs[name]!.id), "\(name) stays in the sidebar")
        }
        for name in ["kept", "earlier"] {
            XCTAssertEqual(w.engines[name]!.calls, [], name)
            XCTAssertFalse(model.isTabUnloaded(w.tabs[name]!.id), name)
        }
        XCTAssertEqual(model.tabWindowClosedAt, [:], "settled")
        XCTAssertEqual(model.store.selectedItemID, w.tabs["kept"]!.id)
        // The first window's hidden tab keeps the usual clock: four hours after it was shown.
        XCTAssertEqual(model.runAutoUnload(now: w.start.addingTimeInterval(3 * hour)), [])
        XCTAssertEqual(model.runAutoUnload(now: w.start.addingTimeInterval(4 * hour)), [w.tabs["earlier"]!.id])
    }

    /// The model hears of the close from the window itself (`forgetBrowserWindow`).
    func testTheWindowsCloseStartsTheWait() {
        let w = makeTwoWindows(inSecond: ["one", "two"])
        let before = Date()
        w.model.forgetBrowserWindow(w.second)
        XCTAssertEqual(Set(w.model.tabWindowClosedAt.keys), ids(w, ["one", "two"]))
        for date in w.model.tabWindowClosedAt.values { XCTAssertGreaterThanOrEqual(date, before) }
        XCTAssertEqual(w.model.closedWindowUnloadWait, 600)
        XCTAssertEqual(Set(w.model.runAutoUnload(now: Date().addingTimeInterval(601))), ids(w, ["one", "two"]))
    }

    /// A page the engine will not discard goes through its page here too.
    func testAClosedWindowsTabTheEngineWillNotDiscardIsAskedToClose() {
        let w = makeTwoWindows(inSecond: ["mail"], guarded: ["mail"])
        let closed = Date()
        w.model.forgetBrowserWindow(w.second, at: closed)
        XCTAssertEqual(w.model.runAutoUnload(now: closed.addingTimeInterval(10 * minute)), [w.tabs["mail"]!.id])
        XCTAssertTrue(waitUntil { self.engine(w.model, w.tabs["mail"]!) == nil })
        XCTAssertTrue(w.model.isTabUnloaded(w.tabs["mail"]!.id))
        XCTAssertEqual(w.engines["mail"]!.count("closeQuietly"), 1)
    }

    /// The holds are the automatic unload's own: sound, a call, a share, a download, a
    /// question waiting. Each keeps its tab past the ten minutes; the idle one goes.
    func testTheHoldsKeepAClosedWindowsTabs() {
        let names = ["sound", "call", "sharing", "shared", "download", "question", "idle"]
        let w = makeTwoWindows(inSecond: names)
        let model = w.model
        func id(_ name: String) -> Tab.ID { w.tabs[name]!.id }
        model.mediaStateByTab[id("sound")] = WebMediaState(isAudible: true)
        model.captureStateByTab[id("call")] = MediaCaptureState(isCapturingAudio: true)
        let prompts = PagePromptCenter()
        prompts.ownerTabID = id("sharing")
        model.screenShareStarted(ScreenShare(kind: .tab, target: id("shared")), site: "sharing.test", from: prompts)
        model.screenShareCaptureChanged(id("sharing"), live: true)
        model.downloads.apply(DownloadEvent(kind: .created, guid: "one", url: "https://download.test/big.zip", targetPath: "/tmp/big.zip",
                                            totalBytes: 100), source: .webKit)
        model.downloads.noteOrigin(DownloadOrigin(page: TidyDownloads.Origin(), isPrivate: false,
                                                  engine: ObjectIdentifier(w.engines["download"]!)), for: "one")
        w.engines["question"]!.pagePrompts.presentDialog(
            JavaScriptDialogRequest(id: 1, kind: .confirm, message: "Sure?", origin: "https://question.test")) { _ in }

        let closed = Date()
        model.forgetBrowserWindow(w.second, at: closed)
        XCTAssertEqual(Set(model.tabWindowClosedAt.keys), ids(w, names), "every one of them was left by the window")
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute)), [id("idle")])
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(3 * hour)), [], "and they stay while they are in use")
        for name in names.dropLast() {
            XCTAssertFalse(model.isTabUnloaded(id(name)), name)
            XCTAssertFalse(w.engines[name]!.calls.contains("discard"), name)
        }
        // The call ends: its tab goes at the next check.
        model.captureStateByTab[id("call")] = nil
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(3 * hour + 300)), [id("call")])
    }

    /// A tab the closed window showed that another window shows is kept: one both showed
    /// as the window closed, and one the other window took before the ten minutes were over.
    func testATabShownInAnotherWindowIsKept() {
        let w = makeTwoWindows(inSecond: ["one", "two", "moved"])
        let model = w.model
        // "moved" was in the second window and is chosen in the first: an item shows in one window at a time.
        model.selectTab(w.tabs["moved"]!.id)
        XCTAssertEqual(model.tabLastShownWindow[w.tabs["moved"]!.id], w.first)
        XCTAssertNil(model.selectedItemID(in: w.second))
        let closed = Date()
        model.forgetBrowserWindow(w.second, at: closed)
        XCTAssertEqual(Set(model.tabWindowClosedAt.keys), ids(w, ["one", "two"]), "not the tab the first window shows")

        // Five minutes after the close the person chooses "one" in the first window.
        model.selectTab(w.tabs["one"]!.id)
        model.noteVisibleTabsShown(at: closed.addingTimeInterval(5 * minute))
        XCTAssertEqual(Set(model.tabWindowClosedAt.keys), ids(w, ["two"]))
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute)), [w.tabs["two"]!.id])
        XCTAssertFalse(model.isTabUnloaded(w.tabs["one"]!.id))
        // Left again, "one" has the usual four hours from when it was last shown.
        model.selectTab(w.tabs["kept"]!.id)
        model.tabLastShown[w.tabs["one"]!.id] = closed.addingTimeInterval(6 * minute)
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(2 * hour)).filter { $0 == w.tabs["one"]!.id }, [])
        XCTAssertFalse(model.isTabUnloaded(w.tabs["one"]!.id))
        XCTAssertFalse(model.isTabUnloaded(w.tabs["moved"]!.id))
    }

    /// Two windows show one tab (a window with no selection of its own follows its space):
    /// one of them closes, and the tab is still on the other's screen.
    func testATabTwoWindowsShowStaysWhenOneOfThemCloses() {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
        let model = makeModel(store)
        let homeSpace = store.activeSpaceID
        let work = store.addSpace(name: "Work")
        let home = store.addTab(kind: .today, title: "Home", url: URL(string: "https://home.test/")!, in: homeSpace)
        let shared = store.addTab(kind: .today, title: "Shared", url: URL(string: "https://shared.test/")!, in: work.id)
        let engines = [adopt(model, home), adopt(model, shared)]
        let key = SidebarWindowID(), b = SidebarWindowID(), c = SidebarWindowID()
        store.registerWindow(b, spaceID: work.id)
        model.windowBecameKey(b)
        model.selectTab(shared.id)
        store.registerWindow(c, spaceID: work.id)
        store.registerWindow(key, spaceID: homeSpace)
        model.windowBecameKey(key)
        model.selectTab(home.id)
        XCTAssertEqual(model.selectedTab(in: b)?.id, shared.id)
        XCTAssertEqual(model.selectedTab(in: c)?.id, shared.id, "two windows show the same tab")
        for engine in engines { engine.calls = [] }

        let closed = Date()
        model.forgetBrowserWindow(b, at: closed)
        XCTAssertEqual(model.tabWindowClosedAt, [:], "window c still shows it")
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute)), [])
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(48 * hour)), [])
        XCTAssertFalse(model.isTabUnloaded(shared.id))
        XCTAssertEqual(engines[1].calls, [])
    }

    /// Pinned tabs and Favourites are included: unloaded, they keep their rows.
    func testPinnedTabsAndFavouritesOfAClosedWindowAreUnloadedAndKeepTheirRows() {
        let w = makeTwoWindows(inSecond: ["pinned", "favourite", "today"], kinds: ["pinned": .pinned, "favourite": .favorite])
        let model = w.model
        XCTAssertEqual(model.store.kind(of: w.tabs["pinned"]!.id), .pinned)
        XCTAssertEqual(model.store.kind(of: w.tabs["favourite"]!.id), .favorite)
        let closed = Date()
        model.forgetBrowserWindow(w.second, at: closed)
        XCTAssertEqual(Set(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute))), ids(w, ["pinned", "favourite", "today"]))
        for name in ["pinned", "favourite", "today"] {
            XCTAssertTrue(model.isTabUnloaded(w.tabs[name]!.id), name)
            XCTAssertNotNil(model.store.tab(withID: w.tabs[name]!.id), name)
        }
        XCTAssertEqual(model.store.kind(of: w.tabs["pinned"]!.id), .pinned)
        XCTAssertEqual(model.store.kind(of: w.tabs["favourite"]!.id), .favorite)
    }

    /// Never: a closed window's tabs stay loaded, at ten minutes and a day later, and still
    /// have the usual wait if unloading is turned on afterwards.
    func testWithTheUnloadSetToNeverAClosedWindowUnloadsNothing() {
        let w = makeTwoWindows(inSecond: ["one", "two"])
        let model = w.model
        model.tabUnloadThreshold = .never
        let closed = Date()
        model.forgetBrowserWindow(w.second, at: closed)
        XCTAssertEqual(model.tabWindowClosedAt, [:])
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute)), [])
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(24 * hour)), [])
        for engine in w.engines.values { XCTAssertEqual(engine.calls, []) }

        model.tabUnloadThreshold = .fourHours
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(hour)), [], "no short wait was started under Never")
        XCTAssertEqual(Set(model.runAutoUnload(now: closed.addingTimeInterval(4 * hour))), ids(w, ["one", "two", "earlier"]))
    }

    /// Keep from Auto-Archive on a tab stops the automatic unload for it: not for its
    /// window's close, and not at the threshold. It may still sleep, the person's own Unload
    /// still applies, and once it is let go it is unloaded like any other.
    func testATabThePersonKeepsIsNeverUnloadedByItself() {
        let w = makeTwoWindows(inSecond: ["keeper", "plain"])
        let model = w.model
        let kept = w.tabs["keeper"]!
        XCTAssertNotNil(model.store.toggleKeptFromAutoArchive(for: [kept.id]))
        XCTAssertTrue(model.store.isKeptFromAutoArchive(kept.id))
        let closed = Date()
        model.forgetBrowserWindow(w.second, at: closed)
        XCTAssertEqual(Set(model.tabWindowClosedAt.keys), ids(w, ["keeper", "plain"]), "the close is noted; the policy keeps the tab")
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute)), [w.tabs["plain"]!.id])
        XCTAssertFalse(model.isTabUnloaded(kept.id))
        XCTAssertEqual(w.engines["keeper"]!.calls, [])

        // Past the four hours, and two days on: still loaded. Frozen, as any tab left unseen.
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(4 * hour)), [w.tabs["earlier"]!.id])
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(48 * hour)), [])
        XCTAssertEqual(model.runAutoFreeze(now: closed.addingTimeInterval(48 * hour)), [kept.id])
        XCTAssertEqual(w.engines["keeper"]!.calls, ["freeze"])
        XCTAssertFalse(model.isTabUnloaded(kept.id))
        XCTAssertTrue(model.canUnloadTab(kept.id), "the person's own Unload Tab is still offered")

        // Let go: unloaded at the next check.
        XCTAssertNotNil(model.store.toggleKeptFromAutoArchive(for: [kept.id]))
        XCTAssertFalse(model.store.isKeptFromAutoArchive(kept.id))
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(48 * hour + 300)), [kept.id])
        XCTAssertTrue(model.isTabUnloaded(kept.id))
    }

    /// A kept tab whose page the engine will not discard is not asked to close either,
    /// also when it is kept while the engine is still being asked.
    func testAKeptTabsPageIsNotAskedToClose() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail", "late"], guarded: ["mail", "late"], shown: 48 * 3600, now: now)
        model.discardRetryDelays = [0.05, 0.05, 0.05]
        for name in ["mail", "late"] { engines[name]!.pageCloseAnswer = true }
        XCTAssertNotNil(model.store.toggleKeptFromAutoArchive(for: [tabs["mail"]!.id]))
        XCTAssertEqual(model.runAutoUnload(now: now), [tabs["late"]!.id], "the kept tab is not due")
        // Kept during the retries.
        XCTAssertNotNil(model.store.toggleKeptFromAutoArchive(for: [tabs["late"]!.id]))
        settle(0.6)
        XCTAssertEqual(engines["mail"]!.calls, [])
        XCTAssertEqual(engines["late"]!.count("closeQuietly"), 0)
        for name in ["mail", "late"] { XCTAssertFalse(model.isTabUnloaded(tabs[name]!.id), name) }
    }

    // MARK: What the Task Manager says

    /// A tab whose page asked to stay, and a kept tab: the Task Manager's State says why
    /// each is still in memory, from the same candidate the checks read.
    func testTheTaskManagerSaysWhyATabTheUnloadLeftIsInMemory() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["draft", "kept", "plain"], guarded: ["draft"], now: now)
        engines["draft"]!.pageCloseAnswer = false
        XCTAssertNotNil(model.store.toggleKeptFromAutoArchive(for: [tabs["kept"]!.id]))
        XCTAssertEqual(Set(model.runAutoUnload(now: now)), [tabs["draft"]!.id, tabs["plain"]!.id])
        XCTAssertTrue(waitUntil { model.tabsThatAskedToStay.contains(tabs["draft"]!.id) })
        XCTAssertEqual(Set(model.runAutoFreeze(now: now)), [tabs["draft"]!.id, tabs["kept"]!.id])

        let byTab = model.taskManagerTabSleep(now: now).byTab
        let draft = byTab[tabs["draft"]!.id], kept = byTab[tabs["kept"]!.id]
        XCTAssertEqual(draft?.unloadHold, .unsavedChanges)
        XCTAssertEqual(draft?.title, "\(draft!.state.title): unsaved changes")
        XCTAssertEqual(kept?.unloadHold, .keptFromAutoArchive)
        XCTAssertEqual(kept?.title, "\(kept!.state.title): kept")
        XCTAssertEqual(byTab[tabs["plain"]!.id]?.state, .unloaded)
        XCTAssertNil(byTab[tabs["plain"]!.id]?.shownUnloadHold)
        XCTAssertNil(byTab[tabs["front"]!.id]?.unloadHold)

        // Shown again: the draft is no longer held. The kept tab is, but on screen says nothing of it.
        model.selectTab(tabs["draft"]!.id)
        model.noteVisibleTabsShown(at: now)
        XCTAssertNil(model.taskManagerTabSleep(now: now).byTab[tabs["draft"]!.id]?.unloadHold)
        model.selectTab(tabs["kept"]!.id)
        let shown = model.taskManagerTabSleep(now: now).byTab[tabs["kept"]!.id]
        XCTAssertEqual(shown?.unloadHold, .keptFromAutoArchive)
        XCTAssertEqual(shown?.title, "Active")
    }

    // MARK: Forgetting a tab

    /// `forgetTabSleepState`: a page that goes takes its notes with it (asked to stay, asked
    /// to close, its window's close); a tab that leaves the sidebar takes when and where it
    /// was last shown too. An unloaded tab keeps its idle time.
    func testTabSleepForgetsAPagesNotesWithItAndATabsWithTheTab() {
        let now = Date()
        let (model, tabs, _) = makeOneWindow(["draft", "gone"], now: now)
        let window = SidebarWindowID()
        func note(_ id: Tab.ID) {
            model.tabsThatAskedToStay.insert(id)
            model.tabsAskedToCloseForUnload.insert(id)
            model.tabWindowClosedAt[id] = now
            model.tabLastShownWindow[id] = window
        }
        let draft = tabs["draft"]!.id, gone = tabs["gone"]!.id
        note(draft)
        note(gone)

        // Unloaded by dropping its engine: the page's notes go, the tab's stay.
        model.dropEngineAsUnloaded(draft, cause: .automatic)
        XCTAssertFalse(model.tabsThatAskedToStay.contains(draft))
        XCTAssertFalse(model.tabsAskedToCloseForUnload.contains(draft))
        XCTAssertNil(model.tabWindowClosedAt[draft])
        XCTAssertEqual(model.tabLastShownWindow[draft], window)
        XCTAssertNotNil(model.tabLastShown[draft], "its idle time stays")

        // Closed: everything goes.
        model.deleteTabNow(gone)
        for (name, noted) in [("asked to stay", model.tabsThatAskedToStay.contains(gone)),
                              ("asked to close", model.tabsAskedToCloseForUnload.contains(gone)),
                              ("window closed", model.tabWindowClosedAt[gone] != nil),
                              ("last window", model.tabLastShownWindow[gone] != nil),
                              ("last shown", model.tabLastShown[gone] != nil)] {
            XCTAssertFalse(noted, name)
        }

        // A tab that left the sidebar some other way: the next check forgets it the same way.
        let other = model.store.addTab(kind: .today, title: "other", url: URL(string: "https://other.test/")!)
        note(other.id)
        model.tabLastShown[other.id] = now
        model.store.closeTab(other.id)
        model.runAutoUnload(now: now)
        XCTAssertFalse(model.tabsThatAskedToStay.contains(other.id))
        XCTAssertFalse(model.tabsAskedToCloseForUnload.contains(other.id))
        XCTAssertNil(model.tabWindowClosedAt[other.id])
        XCTAssertNil(model.tabLastShownWindow[other.id])
        XCTAssertNil(model.tabLastShown[other.id])
    }

    /// The last window closes: nothing is on screen, and the tab it showed goes with the others.
    func testClosingTheLastWindowLeavesNoTabOnScreen() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = makeModel(store)
        let shown = store.addTab(kind: .today, title: "Shown", url: URL(string: "https://shown.test/")!)
        let before = store.addTab(kind: .today, title: "Before", url: URL(string: "https://before.test/")!)
        let engines = [adopt(model, shown), adopt(model, before)]
        let only = SidebarWindowID()
        store.registerWindow(only)
        model.windowBecameKey(only)
        model.selectTab(before.id)
        model.selectTab(shown.id)
        for engine in engines { engine.calls = [] }
        XCTAssertEqual(model.tabIDsInWindows, [shown.id])

        let closed = Date()
        model.forgetBrowserWindow(only, at: closed)
        XCTAssertEqual(store.selectedItemID, shown.id, "the store still has it selected")
        XCTAssertEqual(model.tabIDsInWindows, [], "and no window shows it")
        XCTAssertFalse(model.isTabInAWindow(shown.id))
        XCTAssertEqual(model.runAutoUnload(now: closed.addingTimeInterval(5 * minute)), [])
        XCTAssertEqual(Set(model.runAutoUnload(now: closed.addingTimeInterval(10 * minute))), [shown.id, before.id])
        XCTAssertTrue(engines.allSatisfy(\.isDiscarded))

        // A window opens again and shows the tab: on screen, loaded again by the engine that shows it.
        let again = SidebarWindowID()
        store.registerWindow(again)
        model.windowBecameKey(again)
        XCTAssertEqual(model.tabIDsInWindows, [shown.id])
        XCTAssertEqual(model.tabLastShownWindow[shown.id], again)
    }
}
