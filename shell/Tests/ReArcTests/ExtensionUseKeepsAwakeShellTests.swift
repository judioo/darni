import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// Security's ruling of 2026-12-22 (d83037db7), in the shell: an installed
/// extension's chrome.debugger attach (the engine's `debugger_sessions`
/// event, `debuggerSessionAttached`) restarts the tab's idle time for tab
/// sleep. Nothing a page does can, and the person's own "shown last" time
/// is left as it was.
final class ExtensionUseKeepsAwakeShellTests: XCTestCase {
    /// Taken in setUp: XCTest makes every test object when the bundle loads, minutes before the
    /// test runs in a full suite, and the code under test compares with the real clock.
    private var now = Date()
    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    private static let domain = "darni-extension-use-shell-tests"

    override func setUp() {
        super.setUp()
        now = Date()
        ScratchDefaults.remove(named: Self.domain)
    }

    override func tearDown() {
        ScratchDefaults.remove(named: Self.domain)
        super.tearDown()
    }

    override class func tearDown() {
        ScratchDefaults.remove(named: domain)
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(domain).plist")
        try? FileManager.default.removeItem(at: file)
        super.tearDown()
    }

    /// A selected tab ("front") and a hidden tab ("idle") shown 45 minutes ago, each on a `SleepEngine`.
    private func makeModel() -> (model: BrowserViewModel, front: Tab, idle: Tab, engine: SleepEngine) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-extension-use-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: Self.domain)!
        model.tabFreezeThreshold = .thirtyMinutes
        model.tabUnloadThreshold = .fourHours
        var made: [String: (Tab, SleepEngine)] = [:]
        for name in ["front", "idle"] {
            let url = URL(string: "https://\(name).test/")!
            let tab = store.addTab(kind: .today, title: name, url: url)
            let engine = SleepEngine(url: url)
            model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
            model.tabLastShown[tab.id] = ago(45)
            made[name] = (tab, engine)
        }
        model.selectTab(made["front"]!.0.id)
        made["idle"]!.1.calls = []
        return (model, made["front"]!.0, made["idle"]!.0, made["idle"]!.1)
    }

    private func attach(_ id: UInt64, to tab: UUID?, extensionID: String = "fcoeoabgfenejglbffodgkkbkcdhcgfn",
                        minutesAgo: Double, in model: BrowserViewModel) {
        model.debuggerSessionAttached(DebuggerSession(id: id, tabID: tab, extensionID: extensionID, extensionName: "Claude",
                                                      startedAt: ago(minutesAgo)))
    }

    func testAnAttachRestartsTheTabsIdleTimeAndLeavesItsShownTimeAlone() {
        let (model, _, idle, engine) = makeModel()
        let shown = model.tabLastShown[idle.id]
        let lastActiveAt = model.store.tab(withID: idle.id)?.lastActiveAt
        attach(1, to: idle.id, minutesAgo: 5, in: model)
        model.debuggerSessionDetached(1)
        XCTAssertEqual(model.runAutoFreeze(now: now), [], "used by an extension five minutes ago")
        XCTAssertEqual(engine.calls, [])
        XCTAssertEqual(model.runAutoUnload(now: now.addingTimeInterval(4 * 3600 - 10 * 60)), [], "nor unloaded at four hours from the person's last look")
        XCTAssertEqual(model.tabLastShown[idle.id], shown, "the person's own shown time is untouched")
        XCTAssertEqual(model.store.tab(withID: idle.id)?.lastActiveAt, lastActiveAt, "and so is the sidebar's (auto-archive)")
        // The Task Manager says why it is awake.
        let sleep = model.taskManagerTabSleep(now: now).byTab[idle.id]
        XCTAssertEqual(sleep?.title, "Active: used by an extension 5 min ago")
    }

    func testATabWhoseExtensionDiedWithoutDetachingSleepsAfterOneIdlePeriod() {
        let (model, _, idle, engine) = makeModel()
        // Attached 31 minutes ago, never detached: the session is still in the list.
        attach(2, to: idle.id, minutesAgo: 31, in: model)
        XCTAssertTrue(model.debuggerSessions.isDebugged(idle.id))
        XCTAssertEqual(model.runAutoFreeze(now: now), [idle.id])
        XCTAssertEqual(engine.calls, ["freeze"])
    }

    /// Added with the fix: an attach is use, and a frozen page cannot answer
    /// the extension's commands, so the tab wakes as any use wakes it.
    func testAnAttachToASleepingTabWakesIt() {
        let (model, _, idle, engine) = makeModel()
        XCTAssertEqual(model.runAutoFreeze(now: now), [idle.id])
        attach(5, to: idle.id, minutesAgo: 0, in: model)
        XCTAssertEqual(engine.calls, ["freeze", "unfreeze"])
        XCTAssertFalse(model.isTabFrozen(idle.id))
        XCTAssertEqual(model.runAutoFreeze(now: now), [], "not due again until a wait from the attach")
    }

    /// Security (5b77aa3ff): an attach time in the future counts as now, so
    /// it can't hold a tab awake past one idle period from the real attach.
    func testAnAttachTimeInTheFutureCountsAsNow() {
        let (model, _, idle, engine) = makeModel()
        attach(6, to: idle.id, minutesAgo: -120, in: model)
        XCTAssertEqual(model.runAutoFreeze(now: now), [], "used just now")
        XCTAssertEqual(model.runAutoFreeze(now: now.addingTimeInterval(31 * 60)), [idle.id],
                       "one idle period after the real attach, not after the time it claimed")
        XCTAssertEqual(engine.calls, ["freeze"])
    }

    func testOnlyAnExtensionsAttachToTheTabCounts() {
        let (model, _, idle, engine) = makeModel()
        // A page's own doings on the hidden tab: a navigation and a title.
        model.handleTabNavigationCommit(tabID: idle.id, url: URL(string: "https://idle.test/next")!, title: "Next")
        // A session with no tab (another extension's worker), and one with no extension ID.
        attach(3, to: nil, minutesAgo: 1, in: model)
        attach(4, to: idle.id, extensionID: "", minutesAgo: 1, in: model)
        XCTAssertEqual(model.runAutoFreeze(now: now), [idle.id])
        XCTAssertEqual(engine.calls, ["freeze"])
    }
}
