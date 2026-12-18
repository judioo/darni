import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// The leftover page check (owner, 2026-12-18, build 2701): Darni's row in the
/// Task Manager listed ten "Leftover page" processes, mail pages of about 3 GB
/// together, alive for up to 36 hours after the unload had freed 8 GB. A
/// leftover is a page the engine still has open that nothing of Darni's holds;
/// its engine tab closes only when the engine object goes, and nothing else ever
/// closed it. Tab sleep and the unload looked only at the engines the sidebar's
/// tabs hold, so they never saw one (docs/releases/next/leftover-pages.md).
///
/// Now the automatic unload's check (`runAutoUnload`, every five minutes) drops
/// the tab engines no tab can show and closes a page left over at two checks in
/// a row, at least two minutes apart, unless a window shows it.
extension SleepEngine: LeftoverPageClosing {
    var pageShellID: UUID { leftoverShellID }
    var hasOpenPage: Bool { pageOpen }
    var isShownInAWindow: Bool { shownInAWindow }

    func closeLeftoverPage() -> Bool {
        guard pageOpen else { return false }
        calls.append("closeLeftover")
        pageOpen = false
        return true
    }
}

final class LeftoverPagesTests: XCTestCase {
    private var logFile: URL!

    override func setUp() {
        super.setUp()
        // A Peek notes the key window: the app must exist when this class runs alone.
        _ = NSApplication.shared
        logFile = FileManager.default.temporaryDirectory.appendingPathComponent("darni-leftover-\(UUID().uuidString).log")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: logFile)
        super.tearDown()
    }

    /// One space with two tabs, each with a stand-in page; the unload set to Never, so
    /// the check does nothing to the tabs themselves. `pages` is every page the engine
    /// has open (`livePages`): the tabs' and whatever a test adds.
    private func makeModel() -> (model: BrowserViewModel, front: Tab, back: Tab, pages: Box) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-leftover-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-leftover-tests")!
        model.tabUnloadThreshold = .never
        model.tabFreezeThreshold = .never
        model.tabSleepLog = TabSleepLog(url: logFile)
        let pages = Box()
        model.engineHost.makeEngineForTesting = { _, _, shellID, _ in
            let engine = SleepEngine(url: URL(string: "about:blank")!)
            engine.leftoverShellID = shellID
            pages.all.append(engine)
            return engine
        }
        model.livePages = { pages.all.filter(\.pageOpen).map { $0 as any WebEngine } }
        let front = store.addTab(kind: .today, title: "Front", url: URL(string: "https://front.test/")!)
        let back = store.addTab(kind: .today, title: "Back", url: URL(string: "https://back.test/")!)
        for tab in [front, back] { _ = model.engineHost.engine(for: tab, profileID: model.profileID(for: tab)) }
        model.selectTab(front.id)
        return (model, front, back, pages)
    }

    /// Every page the engine has open, as the runtime's registry is: it does not hold them.
    final class Box {
        var all: [SleepEngine] = []
    }

    private func engine(_ model: BrowserViewModel, _ tab: Tab) throws -> SleepEngine {
        try XCTUnwrap(model.engineHost.engine(forTabID: tab.id, profileID: model.profileID(for: tab)) as? SleepEngine)
    }

    /// A page the shell let go that something else still refers to (the owner's case):
    /// the engine has it open and nothing of Darni's holds it.
    private func strayPage(_ pages: Box, shellID: UUID = UUID()) -> SleepEngine {
        let stray = SleepEngine(url: URL(string: "https://mail.test/inbox")!)
        stray.pageTitle = "Inbox (3) - Mail"
        stray.leftoverShellID = shellID
        pages.all.append(stray)
        return stray
    }

    private var logLines: [String] {
        ((try? String(contentsOf: logFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    // MARK: Engines no tab can show

    /// The engine host kept an engine for a tab under a profile that is not the tab's
    /// now. Nothing looked it up: tab sleep never froze or unloaded it, and its page
    /// was a leftover. The check drops it (failed on main: still there after the check).
    func testATabsEngineOfAnotherProfileIsDroppedByTheCheck() throws {
        let (model, _, back, _) = makeModel()
        let current = try engine(model, back)
        let otherProfile = UUID()
        _ = model.engineHost.engine(for: back, profileID: otherProfile)

        model.runAutoUnload()

        let keys = model.engineHost.allTabEngines().map { "\($0.0)/\($0.1)" }
        XCTAssertFalse(keys.contains("\(back.id)/\(otherProfile)"), "the engine of the other profile was dropped: \(keys)")
        XCTAssertTrue(try engine(model, back) === current, "the tab's own page stays")
        XCTAssertTrue(logLines.contains { $0.contains("tab \(back.id.uuidString) engine of another profile than the tab's now dropped") },
                      logLines.joined(separator: "\n"))
    }

    /// A tab that left the sidebar without its engine going through `releaseEngine`.
    func testAnEngineOfATabThatLeftTheSidebarIsDroppedByTheCheck() throws {
        let (model, _, back, _) = makeModel()
        weak var gone = try engine(model, back)
        model.store.closeTab(back.id)
        XCTAssertNotNil(model.engineHost.engine(forTabID: back.id, profileID: model.store.activeProfileID), "precondition: the host still has it")

        model.runAutoUnload()

        XCTAssertNil(model.engineHost.engine(forTabID: back.id, profileID: model.store.activeProfileID))
        XCTAssertFalse(model.engineHost.allTabEngines().contains { $0.0 == back.id })
        XCTAssertTrue(logLines.contains { $0.contains("tab \(back.id.uuidString) engine of a tab no longer in the sidebar dropped") })
        _ = gone
    }

    /// A tab of another space (no window shows it) keeps its page: only an engine no tab
    /// can show is dropped, not one the unload's own rules leave alone.
    func testATabOfASpaceNoWindowShowsKeepsItsPage() throws {
        let (model, front, _, _) = makeModel()
        let other = model.store.addSpace(name: "Other")
        let away = model.store.addTab(kind: .today, title: "Away", url: URL(string: "https://away.test/")!, in: other.id)
        let page = model.engineHost.engine(for: away, profileID: model.profileID(for: away))
        model.selectTab(front.id)

        model.runAutoUnload()

        XCTAssertTrue(model.engineHost.engine(forTabID: away.id, profileID: model.profileID(for: away)) === page)
        XCTAssertFalse((page as? SleepEngine)?.calls.contains("closeLeftover") ?? true)
    }

    // MARK: Pages nothing of Darni's holds

    /// The owner's case: a mail page nothing holds is closed at the second check, at least
    /// two minutes after it was first seen left over, and the log says so by its id only.
    func testALeftoverPageIsClosedAtTheSecondCheck() throws {
        let (model, _, _, pages) = makeModel()
        let tabID = UUID()
        let stray = strayPage(pages, shellID: tabID)
        let start = Date()

        model.runAutoUnload(now: start)
        XCTAssertEqual(stray.count("closeLeftover"), 0, "first seen: not closed yet")
        XCTAssertNotNil(model.leftoverPages.leftoverSince(LeftoverPageKey(object: ObjectIdentifier(stray), shellID: tabID)))

        model.runAutoUnload(now: start.addingTimeInterval(300))
        XCTAssertEqual(stray.count("closeLeftover"), 1, "the next check closes it")
        XCTAssertFalse(stray.pageOpen)

        let line = try XCTUnwrap(logLines.first { $0.contains("page \(tabID.uuidString)") })
        XCTAssertTrue(line.contains("held by nothing of Darni's (tab page, not a sidebar tab, left over 300 s); closed"), line)
        XCTAssertFalse(line.contains("mail.test") || line.contains("Inbox"), "no address, no title: \(line)")

        model.runAutoUnload(now: start.addingTimeInterval(600))
        XCTAssertEqual(stray.count("closeLeftover"), 1, "a closed page is not closed again")
    }

    /// Two checks closer together than the grace (the unload's check also runs when a
    /// setting changes and after a window's close) do not close it.
    func testTwoChecksCloserThanTheGraceDoNotCloseIt() {
        let (model, _, _, pages) = makeModel()
        let stray = strayPage(pages)
        let start = Date()
        model.runAutoUnload(now: start)
        model.runAutoUnload(now: start.addingTimeInterval(LeftoverPageSweep<LeftoverPageKey>.grace - 1))
        XCTAssertEqual(stray.count("closeLeftover"), 0)
        model.runAutoUnload(now: start.addingTimeInterval(LeftoverPageSweep<LeftoverPageKey>.grace))
        XCTAssertEqual(stray.count("closeLeftover"), 1)
    }

    /// A page the shell takes again between two checks (a Peek becoming a tab, a popup
    /// adopted) is not closed, and its clock starts again if it is let go once more.
    func testAPageHeldAgainBeforeTheSecondCheckIsNotClosed() throws {
        let (model, _, _, pages) = makeModel()
        let tab = model.store.addTab(kind: .today, title: "Adopted", url: URL(string: "https://adopted.test/")!)
        let stray = strayPage(pages, shellID: tab.id)
        let start = Date()
        model.runAutoUnload(now: start)
        model.engineHost.adopt(stray, for: tab, profileID: model.profileID(for: tab))
        model.runAutoUnload(now: start.addingTimeInterval(300))
        XCTAssertEqual(stray.count("closeLeftover"), 0, "held again: kept")

        model.engineHost.evictEngines(forTabIDs: [tab.id])
        model.runAutoUnload(now: start.addingTimeInterval(600))
        XCTAssertEqual(stray.count("closeLeftover"), 0, "let go again: first seen again")
        model.runAutoUnload(now: start.addingTimeInterval(900))
        XCTAssertEqual(stray.count("closeLeftover"), 1)
        let line = try XCTUnwrap(logLines.first { $0.contains("page \(tab.id.uuidString)") })
        XCTAssertTrue(line.contains("tab page, its tab has no page, left over 300 s"), line)
    }

    /// The log says when the page's tab has another page by now (the stray one is an old engine of it).
    func testTheLogSaysWhenTheTabHasAnotherPage() throws {
        let (model, _, back, pages) = makeModel()
        _ = strayPage(pages, shellID: back.id)
        let start = Date()
        model.runAutoUnload(now: start)
        model.runAutoUnload(now: start.addingTimeInterval(300))
        let line = try XCTUnwrap(logLines.first { $0.contains("page \(back.id.uuidString)") })
        XCTAssertTrue(line.contains("tab page, its tab has another page"), line)
        XCTAssertEqual(try engine(model, back).count("closeLeftover"), 0, "the tab's own page is held: never closed")
    }

    /// Every page Darni holds on purpose is never closed, however many checks pass: the
    /// tabs' (also of a space no window shows), the open Peek's, a Little Darni window's,
    /// a private window's, the spares, a Developer Tools page.
    func testNoPageDarniHoldsIsEverClosed() throws {
        let (model, front, back, pages) = makeModel()
        model.showPeek(url: URL(string: "https://peek.test/")!)
        let record = model.openLittleArc(url: URL(string: "https://little.test/")!)
        _ = model.littleArcEngine(for: record.id)
        _ = model.openPrivateWindow(url: URL(string: "https://private.test/")!)
        model.engineHost.prepareTransientEngines(profileID: model.store.activeProfileID)
        let devTools = strayPage(pages)
        model.devToolsEngines[front.id] = devTools
        let toolbox = strayPage(pages)
        model.devToolsToolboxes[back.id] = (tabID: 42, engine: toolbox)
        XCTAssertGreaterThanOrEqual(pages.all.count, 7, "tabs, Peek, Little Darni, private, spares, two tools")

        let start = Date()
        for check in 0..<4 { model.runAutoUnload(now: start.addingTimeInterval(Double(check) * 300)) }

        let closed = pages.all.filter { $0.count("closeLeftover") > 0 }
        XCTAssertTrue(closed.isEmpty, "closed: \(closed.map(\.leftoverShellID))")
        XCTAssertTrue(model.leftoverPages.firstSeen.isEmpty, "none was even seen left over")
    }

    /// A page a visible window shows is kept, however long nothing of the model holds it,
    /// and the log says so once.
    func testALeftoverAWindowShowsIsKeptAndLoggedOnce() {
        let (model, _, _, pages) = makeModel()
        let stray = strayPage(pages)
        stray.shownInAWindow = true
        let start = Date()
        for check in 0..<3 { model.runAutoUnload(now: start.addingTimeInterval(Double(check) * 300)) }
        XCTAssertEqual(stray.count("closeLeftover"), 0)
        XCTAssertEqual(logLines.filter { $0.contains("page \(stray.leftoverShellID.uuidString)") && $0.hasSuffix("but a window shows it; kept") }.count, 1,
                       logLines.joined(separator: "\n"))
    }

    /// Without an engine to ask (WebKit, or nothing wired) the check looks at nothing.
    func testWithNoEngineToAskNothingIsClosed() {
        let (model, _, _, pages) = makeModel()
        let stray = strayPage(pages)
        model.livePages = nil
        let start = Date()
        model.runAutoUnload(now: start)
        model.runAutoUnload(now: start.addingTimeInterval(300))
        XCTAssertEqual(stray.count("closeLeftover"), 0)
    }

    /// The owner's ten pages: each closed at the second check, whatever its tab.
    func testManyLeftoversAllGoAtTheSecondCheck() {
        let (model, _, _, pages) = makeModel()
        let strays = (0..<10).map { _ in strayPage(pages) }
        let start = Date()
        model.runAutoUnload(now: start)
        model.runAutoUnload(now: start.addingTimeInterval(300))
        XCTAssertTrue(strays.allSatisfy { $0.count("closeLeftover") == 1 })
        XCTAssertEqual(logLines.filter { $0.hasSuffix("; closed") }.count, 10)
    }

    // MARK: One answer to "which pages does Darni hold"

    /// Consistency's should 1 (REVIEW-c2519635d-ae64b9af0): the Task Manager names a row
    /// "Leftover page" by the same walk the check closes by (`pageHolders`). Every page held
    /// for one is held for the other, and a page is a leftover row exactly when the check
    /// counts it as one: also a preview (an ephemeral page that is not the current Peek),
    /// Developer Tools' pages, a tab's engine of another profile, and a page a window shows.
    func testTheTaskManagerAndTheCheckHoldTheSamePages() throws {
        let (model, front, back, pages) = makeModel()
        model.showPeek(url: URL(string: "https://peek.test/")!)
        let preview = strayPage(pages)
        model.engineHost.adoptEphemeral(preview, id: UUID(), profileID: model.store.activeProfileID)
        let record = model.openLittleArc(url: URL(string: "https://little.test/")!)
        _ = model.littleArcEngine(for: record.id)
        _ = model.openPrivateWindow(url: URL(string: "https://private.test/")!)
        model.engineHost.prepareTransientEngines(profileID: model.store.activeProfileID)
        let devTools = strayPage(pages)
        model.devToolsEngines[front.id] = devTools
        let toolbox = strayPage(pages)
        model.devToolsToolboxes[back.id] = (tabID: 42, engine: toolbox)
        let otherProfile = try XCTUnwrap(model.engineHost.engine(for: back, profileID: UUID()) as? SleepEngine)
        let stray = strayPage(pages)
        let shown = strayPage(pages)
        shown.shownInAWindow = true

        let taskManager = model.taskManagerPageHolders(sleep: model.taskManagerTabSleep().byTab)
        XCTAssertEqual(Set(taskManager.keys), model.pagesHeldByDarni(), "the Task Manager's held pages and the check's")
        let leftovers = Set(model.leftoverPagesNow().keys.map(\.object))
        for page in pages.all where page.pageOpen {
            let id = ObjectIdentifier(page)
            XCTAssertEqual(taskManager[id] == nil, leftovers.contains(id),
                           "page \(page.leftoverShellID): Task Manager \(String(describing: taskManager[id])), check leftover \(leftovers.contains(id))")
        }
        XCTAssertEqual(leftovers, [ObjectIdentifier(stray), ObjectIdentifier(otherProfile)])
        XCTAssertEqual(taskManager[ObjectIdentifier(preview)], .page(.peek))
        XCTAssertEqual(taskManager[ObjectIdentifier(devTools)], .page(.devTools))
        XCTAssertEqual(taskManager[ObjectIdentifier(toolbox)], .page(.devTools))
        XCTAssertEqual(taskManager[ObjectIdentifier(shown)], .page(.inAWindow), "kept by the check, so never a leftover row")
        XCTAssertNil(taskManager[ObjectIdentifier(otherProfile)], "never the State of the tab's current page")
    }

    // MARK: The Task Manager's words

    /// A leftover page's process says why it is there and that Darni ends it, not
    /// "Engine work shared by every tab".
    func testTheInspectorSaysWhatALeftoverPageIs() {
        func member(_ title: String, leftover: Bool) -> TaskManagerStack.Member {
            var task = TaskManagerTask(id: "1/x", title: title, icon: .system, kind: .helper)
            task.isLeftoverPage = leftover
            return TaskManagerStack.Member(
                task: task, pid: 83101, processKind: .renderer, profile: "", memoryFootprint: 72 << 20, usage: .init(), isKillable: true, sharedBy: 1
            )
        }
        let leftover = TaskManagerInspector.explanation(member(TaskManagerRows.leftoverPagePrefix + "Inbox - Mail", leftover: true))
        XCTAssertEqual(leftover, "A page no tab, Peek or window holds any more. Darni closes it at its next check, within 10 minutes · pid 83101")
        XCTAssertEqual(TaskManagerInspector.explanation(member("GPU Process", leftover: false)), "Engine work shared by every tab · pid 83101")
        // The flag, not the title, says it (consistency's could 2).
        XCTAssertEqual(TaskManagerInspector.explanation(member("Leftover page: a page titled so", leftover: false)),
                       "Engine work shared by every tab · pid 83101")
    }
}
