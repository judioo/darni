import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// The automatic unload keeps a tab's back and forward history (owner, 2026-12-14;
/// docs/releases/next/tab-unload-keep-history.md, security PRE-tab-discard-asking-page.md).
/// A page the engine will not discard as it is (a handler for leaving it) used to be asked
/// to close, which took its history with it. An engine that can ask the page first
/// (`TabDiscardAsking`, Chromium ABI 1.84) now discards it in place once the page agrees.
/// The close stays only as the fallback, for an engine without the call; the holds
/// (unsaved changes, Keep) apply on both paths.
final class TabUnloadKeepHistoryTests: XCTestCase {
    private static let domain = "darni-unload-keep-history-tests"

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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-keep-history-\(UUID().uuidString)")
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

    private func engine(_ model: BrowserViewModel, _ tab: Tab) -> SleepEngine? {
        model.engineHost.engine(forTabID: tab.id, profileID: model.profileID(for: tab)) as? SleepEngine
    }

    private func events(_ model: BrowserViewModel, _ tab: Tab) -> [String] {
        (model.taskManager.history[TaskManagerStack.historyKey(sidebarID: tab.id.uuidString)]?.events ?? [])
            .map { "\($0.kind.rawValue) \($0.cause.rawValue)" }
    }

    @discardableResult
    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return condition()
    }

    private func settle(_ seconds: TimeInterval = 0.3) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// One space, one implied window: "front" on screen and `names` behind it, each loaded
    /// and last shown five hours ago. The engine refuses to discard every page but "front"
    /// as it is (a handler for leaving it), and asks it first with `answer`.
    private func makeOneWindow(_ names: [String], answer: AskedDiscardOutcome?, now: Date)
        -> (model: BrowserViewModel, tabs: [String: Tab], engines: [String: SleepEngine]) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let model = makeModel(store)
        var tabs: [String: Tab] = [:]
        var engines: [String: SleepEngine] = [:]
        for name in ["front"] + names {
            let tab = store.addTab(kind: .today, title: name, url: URL(string: "https://\(name).test/")!)
            tabs[name] = tab
            let engine = SleepEngine(url: tab.url)
            model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
            engines[name] = engine
            if name != "front" {
                engine.discardAnswer = .refusedForNow
                engine.discardAskingAnswer = answer
                // Never used while the engine can ask: it would take the history.
                engine.pageCloseAnswer = true
            }
            model.tabLastShown[tab.id] = now.addingTimeInterval(-5 * 3600)
        }
        model.selectTab(tabs["front"]!.id)
        for engine in engines.values { engine.calls = [] }
        return (model, tabs, engines)
    }

    // MARK: The page agrees

    /// The owner's ask: unloaded, the tab keeps its page's engine and with it the back and
    /// forward list; nothing closes, nothing is shown, nothing loads.
    func testAPageTheEngineWillNotDiscardIsDiscardedAfterAskingAndKeepsItsHistory() throws {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail"], answer: .discarded, now: now)
        let mail = tabs["mail"]!, page = engines["mail"]!
        page.canGoBack = true
        let order = model.store.displayTabs().map(\.id)
        model.taskManager.startPolling()
        defer { model.taskManager.stopPolling() }

        XCTAssertEqual(model.runAutoUnload(now: now), [mail.id])
        XCTAssertFalse(model.isTabUnloaded(mail.id), "it waits for its page's answer")
        XCTAssertTrue(waitUntil { model.isTabUnloaded(mail.id) })

        XCTAssertTrue(engine(model, mail) === page, "the same engine: discarded in place, not dropped")
        XCTAssertTrue(page.isDiscarded)
        XCTAssertTrue(page.canGoBack, "its back and forward list is still there")
        XCTAssertEqual(page.count("discard"), 4, "the engine was asked, and three more times")
        XCTAssertEqual(page.count("discardAsking"), 1, "then once more, asking the page")
        XCTAssertEqual(page.count("closeQuietly") + page.count("close"), 0, "the page was not asked to close")
        XCTAssertEqual(page.questionsShown, 0)
        XCTAssertFalse(model.canUnloadTab(mail.id))
        XCTAssertEqual(events(model, mail), ["unloaded automatic"], "the Task Manager files it as an automatic unload")
        XCTAssertEqual(model.store.displayTabs().map(\.id), order, "the tab stays where it is")
        XCTAssertEqual(model.store.selectedItemID, tabs["front"]!.id)
        XCTAssertEqual(engines["front"]!.calls, [], "nothing loaded")
        XCTAssertTrue(model.tabsAskedToCloseForUnload.isEmpty)

        // Checked again: nothing left to do.
        XCTAssertEqual(model.runAutoUnload(now: now.addingTimeInterval(300)), [])
        settle()
        XCTAssertEqual(page.count("discardAsking"), 1)

        // Chosen: the same engine, which reloads its own page with its history (Chromium
        // reloads a discarded page it shows); the shell loads nothing over it.
        model.selectTab(mail.id)
        model.noteVisibleTabsShown(at: now.addingTimeInterval(600))
        XCTAssertTrue(engine(model, mail) === page)
        XCTAssertEqual(page.count("load"), 0, "no load of its address: that would start a new history")
        // Chromium's reload of the shown page clears its discard (kind 6); the stand-in does that here.
        page.isDiscarded = false
        XCTAssertFalse(model.isTabUnloaded(mail.id))
    }

    // MARK: The page asks to stay

    /// Unsaved input: the engine answers Stay for the page with nothing shown; the page
    /// stays and is not asked again until it has been shown.
    func testAPageThatAsksToStayIsLeftLoadedAndNotAskedAgainUntilItIsShown() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["draft"], answer: .askedToStay, now: now)
        let draft = tabs["draft"]!, page = engines["draft"]!

        XCTAssertEqual(model.runAutoUnload(now: now), [draft.id])
        XCTAssertTrue(waitUntil { model.tabsThatAskedToStay.contains(draft.id) })
        XCTAssertTrue(engine(model, draft) === page)
        XCTAssertFalse(page.isDiscarded)
        XCTAssertFalse(model.isTabUnloaded(draft.id))
        XCTAssertEqual(page.questionsShown, 0)
        XCTAssertEqual(page.count("closeQuietly"), 0, "a page that asked to stay is not asked to close either")
        XCTAssertEqual(model.taskManagerTabSleep(now: now).byTab[draft.id]?.unloadHold, .unsavedChanges)

        page.calls = []
        for check in 1...12 {
            XCTAssertEqual(model.runAutoUnload(now: now.addingTimeInterval(Double(check) * 300)), [])
        }
        settle()
        XCTAssertEqual(page.calls, [], "asked nothing for an hour")

        // Shown, then left for the threshold again: asked again, and this time it agrees.
        let later = now.addingTimeInterval(2 * 3600)
        model.selectTab(draft.id)
        model.noteVisibleTabsShown(at: later)
        XCTAssertFalse(model.tabsThatAskedToStay.contains(draft.id))
        model.selectTab(tabs["front"]!.id)
        page.discardAskingAnswer = .discarded
        XCTAssertEqual(model.runAutoUnload(now: later.addingTimeInterval(4 * 3600 + 1)), [draft.id])
        XCTAssertTrue(waitUntil { model.isTabUnloaded(draft.id) })
        XCTAssertTrue(engine(model, draft) === page)
    }

    // MARK: The tab changed

    /// Shown, loading or another page by the time the page answered: nothing is noted, and
    /// the next check decides.
    func testATabThatChangedDuringTheAskIsLeftToTheNextCheck() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail"], answer: .changed, now: now)
        let mail = tabs["mail"]!, page = engines["mail"]!

        XCTAssertEqual(model.runAutoUnload(now: now), [mail.id])
        XCTAssertTrue(waitUntil { page.count("discardAsking") == 1 && model.tabsAskedToCloseForUnload.isEmpty })
        XCTAssertFalse(model.isTabUnloaded(mail.id))
        XCTAssertFalse(model.tabsThatAskedToStay.contains(mail.id), "it did not ask to stay")
        XCTAssertEqual(page.count("closeQuietly"), 0)

        page.discardAskingAnswer = .discarded
        XCTAssertEqual(model.runAutoUnload(now: now.addingTimeInterval(300)), [mail.id], "due again at the next check")
        XCTAssertTrue(waitUntil { model.isTabUnloaded(mail.id) })
        XCTAssertEqual(page.count("discardAsking"), 2)
    }

    // MARK: One question at a time, and a tab that goes

    func testThePageIsAskedOnceUntilItAnswersAndATabClosedMeanwhileStaysClosed() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail"], answer: .discarded, now: now)
        let mail = tabs["mail"]!, page = engines["mail"]!
        page.holdsDiscardAsking = true
        model.runAutoUnload(now: now)
        XCTAssertTrue(waitUntil { page.pendingDiscardAsks.count == 1 })
        model.runAutoUnload(now: now.addingTimeInterval(300))
        settle()
        XCTAssertEqual(page.count("discardAsking"), 1, "a page that has not answered is not asked again")

        model.deleteTabNow(mail.id)
        page.pendingDiscardAsks.removeFirst()()
        XCTAssertNil(model.store.tab(withID: mail.id))
        XCTAssertFalse(model.unloadedTabIDs.contains(mail.id), "no unloaded mark for a tab that is gone")
        XCTAssertFalse(model.tabsAskedToCloseForUnload.contains(mail.id))
        XCTAssertTrue(events(model, mail).isEmpty)
    }

    // MARK: The fallback and the holds (security condition 4)

    /// An engine without the call (an older Chromium): the page is asked to close, as
    /// before, and its history goes with its engine.
    func testWithoutTheCallThePageIsAskedToCloseAsBefore() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail"], answer: nil, now: now)
        let mail = tabs["mail"]!, page = engines["mail"]!
        XCTAssertEqual(model.runAutoUnload(now: now), [mail.id])
        XCTAssertTrue(waitUntil { self.engine(model, mail) == nil }, "the page closed, and its engine went")
        XCTAssertEqual(page.count("discardAsking"), 0)
        XCTAssertEqual(page.count("closeQuietly"), 1)
        XCTAssertTrue(model.isTabUnloaded(mail.id))
    }

    /// Keep from Auto-Archive: the page is not asked, before or during the retries; a page
    /// that asked to stay is held for its unsaved changes (above).
    func testAKeptTabsPageIsNotAsked() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["kept", "late"], answer: .discarded, now: now)
        model.discardRetryDelays = [0.05, 0.05, 0.05]
        XCTAssertNotNil(model.store.toggleKeptFromAutoArchive(for: [tabs["kept"]!.id]))
        XCTAssertEqual(model.runAutoUnload(now: now), [tabs["late"]!.id], "the kept tab is not due")
        XCTAssertNotNil(model.store.toggleKeptFromAutoArchive(for: [tabs["late"]!.id]))
        settle(0.6)
        XCTAssertEqual(engines["kept"]!.calls, [])
        XCTAssertEqual(engines["late"]!.count("discardAsking"), 0, "kept during the retries: not asked")
        for name in ["kept", "late"] { XCTAssertFalse(model.isTabUnloaded(tabs[name]!.id), name) }
    }

    /// A tab in use (a call) or back on screen by the time of the ask is not asked.
    func testThePageIsNotAskedOnceTheTabIsInUseOrOnScreen() {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["call", "chosen"], answer: .discarded, now: now)
        model.discardRetryDelays = [0.05, 0.05, 0.05]
        XCTAssertEqual(Set(model.runAutoUnload(now: now)), [tabs["call"]!.id, tabs["chosen"]!.id])
        model.captureStateByTab[tabs["call"]!.id] = MediaCaptureState(isCapturingAudio: true)
        model.selectTab(tabs["chosen"]!.id)
        settle(0.6)
        for name in ["call", "chosen"] {
            XCTAssertEqual(engines[name]!.count("discardAsking"), 0, name)
            XCTAssertFalse(model.isTabUnloaded(tabs[name]!.id), name)
        }
    }

    // MARK: The file log

    func testTheFileLogSaysWhatBecameOfThePageWithTheTabIdOnly() throws {
        let now = Date()
        let (model, tabs, engines) = makeOneWindow(["mail", "draft"], answer: .discarded, now: now)
        engines["draft"]!.discardAskingAnswer = .askedToStay
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("darni-keep-history-\(UUID().uuidString).log")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        model.tabSleepLog = TabSleepLog(url: file)
        model.runAutoUnload(now: now)
        XCTAssertTrue(waitUntil { model.isTabUnloaded(tabs["mail"]!.id) && model.tabsThatAskedToStay.contains(tabs["draft"]!.id) })
        let log = try String(contentsOf: file, encoding: .utf8)
        let mail = tabs["mail"]!.id.uuidString, draft = tabs["draft"]!.id.uuidString
        for line in ["tab \(mail) not discarded by the engine; its page asked before a discard for the unload",
                     "tab \(mail) discarded after asking its page; unloaded, history kept",
                     "tab \(draft) not discarded by the engine; its page asked before a discard for the unload",
                     "tab \(draft) asked to stay (unsaved changes); left loaded until it is shown"] {
            XCTAssertTrue(log.contains(line), line)
        }
        XCTAssertFalse(log.contains("asked to close"), "no page was asked to close")
        XCTAssertFalse(log.contains(".test"), "no address")
    }

    // MARK: The engine's capability

    func testTheCallIsUsedFromABI184WithTheFeatureAndTabDiscard() {
        let all = ChromiumCapabilities(abiMinorVersion: 84, hasFeature: { _ in true })
        XCTAssertTrue(all.tabDiscardAsking)
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 83, hasFeature: { _ in true }).tabDiscardAsking, "an 1.83 engine")
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 84, hasFeature: { $0 != "tab_discard_asking" }).tabDiscardAsking)
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 84, hasFeature: { $0 != "tab_discard" }).tabDiscardAsking,
                       "it is a discard: no discard, no asking one")
        XCTAssertEqual(ChromiumCapabilities.introducedIn[ChromiumCapabilities.tabDiscardAskingFeature], 84)
    }
}
