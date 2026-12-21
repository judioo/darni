import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// A closed tab in the Task Manager window (owner, 2026-12-03: "when I close
/// some heavy tabs, the total is not reduced, and the browser takes up most
/// of the memory that was used"). The engine keeps a closed tab's renderer for
/// a while; the shell listed it in Darni's own stack. Now the shell notes each
/// close, the window lists what the tab left running as "Closed tab: …, still
/// running", and its strip says what the close freed.
@MainActor
final class TaskManagerClosedTabsShellTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "darni-task-manager-closed-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        ScratchDefaults.remove(named: suite, from: defaults)
    }

    /// Mail (S1, on screen), News (S2) and Bank (S3, 300 MB), each in a process of its own.
    private func makeSource() -> FakeTaskManagerSource {
        let source = FakeTaskManagerSource()
        source.directory.tabs = [
            1: .init(title: "Mail", sleep: .init(state: .active, idle: 0, isOnScreen: true), sidebarID: "S1"),
            2: .init(title: "News", sleep: .init(state: .active, idle: 60), sidebarID: "S2"),
            3: .init(title: "Bank", sleep: .init(state: .active, idle: 600), sidebarID: "S3"),
        ]
        source.processes = [
            TaskManagerProcess(pid: 100, kind: .browser, memoryFootprint: 200 << 20, cpuMicros: 1_000_000),
            TaskManagerProcess(pid: 200, kind: .gpu, memoryFootprint: 100 << 20),
            TaskManagerProcess(pid: 300, kind: .renderer, tabIDs: [1], memoryFootprint: 80 << 20, cpuMicros: 2_000_000,
                               details: .init(mainFrameTabIDs: [1])),
            TaskManagerProcess(pid: 305, kind: .renderer, tabIDs: [2], memoryFootprint: 60 << 20, details: .init(mainFrameTabIDs: [2])),
            TaskManagerProcess(pid: 310, kind: .renderer, tabIDs: [3], memoryFootprint: 300 << 20, cpuMicros: 3_000_000,
                               details: .init(mainFrameTabIDs: [3])),
        ]
        return source
    }

    private func sample(_ source: FakeTaskManagerSource) -> TaskManagerSample {
        TaskManagerSample(processes: source.processes, directory: source.directory)
    }

    /// Bank's page is gone; its process runs on with `megabytes`, or has ended (nil).
    private func closeBank(in source: FakeTaskManagerSource, leaving megabytes: UInt64?) {
        source.directory.tabs[3] = nil
        guard let megabytes else { return source.processes.removeAll { $0.pid == 310 } }
        let index = source.processes.firstIndex { $0.pid == 310 }!
        source.processes[index].tabIDs = []
        source.processes[index].details = .init()
        source.processes[index].memoryFootprint = megabytes << 20
    }

    private func settle(_ what: String = "the reading", until condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    // MARK: The window

    func testAClosedTabsProcessIsARowOfItsOwnAndTheStripSaysWhatTheCloseFreed() async throws {
        let source = makeSource()
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 50
        controller.clock = { now }
        controller.startPolling()
        defer { controller.stopPolling() }
        await settle { controller.hasReading }
        /// A reading at `time`; the clock goes with it, so a reading of the window's own never goes back.
        let read = { (time: TimeInterval) in
            now = time
            controller.apply(self.sample(source), at: time)
        }
        read(51)
        XCTAssertNil(controller.closeNote, "no tab was closed")
        let darniBefore = try XCTUnwrap(controller.rows.first { $0.id == TaskManagerRows.browserStackID }?.memoryFootprint)

        now = 51.5
        controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
        XCTAssertEqual(controller.closeNote, "Closed “Bank” · measuring…")
        controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
        XCTAssertEqual(controller.history["sidebar/S3"]?.events.map(\.kind), [.closed], "noted once")

        // The engine keeps Bank's renderer: it has no tab any more.
        closeBank(in: source, leaving: 290)
        read(52)
        let row = try XCTUnwrap(controller.rows.first { $0.title == "Closed tab: Bank, still running" })
        XCTAssertEqual(row.pids, [310])
        XCTAssertEqual(row.text(for: .memoryFootprint), "290 MB")
        XCTAssertEqual(controller.rows.first { $0.id == TaskManagerRows.browserStackID }?.memoryFootprint, darniBefore,
                       "Darni's own figure did not take the closed tab's memory")
        XCTAssertFalse(controller.rows.contains { $0.title == "Tab: Bank" })
        XCTAssertEqual(controller.closeNote, "Closed “Bank” · measuring…", "not settled: its process still runs")
        XCTAssertTrue(controller.visibleStacks.contains { $0.kind == .closedTab }, "in the heat grid and the memory map too")

        read(57)
        XCTAssertEqual(controller.closeNote, "Closed “Bank” · freed ≈ 10.0 MB: 1 process still running")

        // Its row can be inspected, and End task ends the process with no question.
        let stack = try XCTUnwrap(controller.stacks.first { $0.kind == .closedTab })
        controller.focus(stack)
        XCTAssertEqual(controller.focusedStack?.id, "closed/sidebar/S3")
        XCTAssertFalse(controller.canSleep(stack))
        XCTAssertFalse(controller.canUnload(stack))
        XCTAssertFalse(controller.canShowTab(stack.tab))
        XCTAssertTrue(controller.canEndSelection)
        controller.endTask()
        XCTAssertNil(controller.endQuestion, "no tab of the person's stops")
        await settle("End task") { source.ended == [310] }

        // The engine let the process go (its keep-alive ran out): the whole figure, and the row is gone.
        closeBank(in: source, leaving: nil)
        read(75)
        XCTAssertEqual(controller.closeNote, "Closed “Bank” · freed 300 MB")
        XCTAssertFalse(controller.rows.contains { $0.title.hasPrefix("Closed tab") })
        XCTAssertNil(controller.focusedStack, "nothing left to inspect")

        // The strip's line leaves 90 seconds after the close.
        read(51.5 + TaskManagerHistory.closeNoteShown + 1)
        XCTAssertNil(controller.closeNote)
    }

    /// Security's must-fix (merge review, 2026-12-03). The row is up to a second old. Since that
    /// reading the person opened a tab of the same site, and the engine put its page in the process
    /// the site's service worker keeps alive. End task takes a reading of its own first: nothing is
    /// ended, the row is the open tab's, and the strip says why. By the closed tab's row, and by
    /// the process's row under it.
    func testEndTaskLooksAgainAndLeavesAProcessTheEngineGaveToANewTab() async throws {
        for byProcessRow in [false, true] {
            let source = makeSource()
            let controller = TaskManagerController(source: source, defaults: defaults)
            var now: TimeInterval = 50
            controller.clock = { now }
            var timers: [(delay: TimeInterval, work: @MainActor () -> Void)] = []
            controller.schedule = { timers.append(($0, $1)) }
            controller.startPolling()
            defer { controller.stopPolling() }
            await settle { controller.hasReading }
            controller.apply(sample(source), at: 51)
            now = 51.5
            controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
            closeBank(in: source, leaving: 290)
            now = 52
            controller.apply(sample(source), at: 52)
            let stack = try XCTUnwrap(controller.stacks.first { $0.kind == .closedTab })
            controller.focus(stack)
            if byProcessRow { controller.selection = [.process(310)] }
            XCTAssertTrue(controller.canEndSelection)
            XCTAssertNil(controller.endNotice)

            // Statements opens, in Bank's old process. The window has not read since.
            source.directory.tabs[4] = .init(title: "Statements", sleep: .init(state: .active, idle: 0, isOnScreen: true), sidebarID: "S4")
            let index = try XCTUnwrap(source.processes.firstIndex { $0.pid == 310 })
            source.processes[index].tabIDs = [4]
            source.processes[index].details = .init(mainFrameTabIDs: [4])
            XCTAssertTrue(controller.rows.contains { $0.title == "Closed tab: Bank, still running" }, "the row on screen is a reading old")
            let readings = source.samples

            now = 52.4
            controller.endTask()
            XCTAssertNil(controller.endQuestion)
            await settle("End task's own reading") { controller.endNotice != nil }
            XCTAssertGreaterThan(source.samples, readings, "End task read the engine again")
            XCTAssertEqual(source.ended, [], "the open tab's process was not ended (by \(byProcessRow ? "the process's row" : "the closed tab's row"))")
            XCTAssertTrue(source.processes.contains { $0.pid == 310 })
            XCTAssertEqual(controller.endNotice,
                           "Not ended: the process “Bank” left running now runs the open tab “Statements”. End task on that tab's row stops it.")
            XCTAssertFalse(controller.rows.contains { $0.title.hasPrefix("Closed tab") }, "the row was made again")
            XCTAssertEqual(controller.rows.first { $0.title == "Tab: Statements" }?.pids, [310])
            XCTAssertFalse(controller.selection.contains(.row("closed/sidebar/S3")), "the closed tab's row is no longer selected")

            // The line leaves by itself, and an older line's timer takes no newer line away.
            let timer = try XCTUnwrap(timers.last { $0.delay == TaskManagerController.endNoticeShown })
            timer.work()
            XCTAssertNil(controller.endNotice)

            // End task on the open tab's own row is the person's choice, as for any tab.
            controller.selection = [.row("tab/4")]
            controller.endTask()
            await settle("End task on the tab's row") { source.ended == [310] }
            XCTAssertNil(controller.endNotice)
        }
    }

    /// The process ended by itself between the reading and End task: nothing is ended and nothing is said.
    func testEndTaskOnAClosedTabsProcessThatIsGoneEndsNothing() async throws {
        let source = makeSource()
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 50
        controller.clock = { now }
        controller.startPolling()
        defer { controller.stopPolling() }
        await settle { controller.hasReading }
        controller.apply(sample(source), at: 51)
        now = 51.5
        controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
        closeBank(in: source, leaving: 290)
        now = 52
        controller.apply(sample(source), at: 52)
        controller.focus(try XCTUnwrap(controller.stacks.first { $0.kind == .closedTab }))
        closeBank(in: source, leaving: nil)
        let readings = source.samples
        controller.endTask()
        await settle("End task's own reading and the one after it") { source.samples >= readings + 2 }
        XCTAssertEqual(source.ended, [])
        XCTAssertNil(controller.endNotice)
        XCTAssertFalse(controller.rows.contains { $0.title.hasPrefix("Closed tab") })
    }

    func testClearingHistoryTakesTheClosedTabsNameOffItsProcess() async throws {
        let source = makeSource()
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 50
        controller.clock = { now }
        controller.startPolling()
        defer { controller.stopPolling() }
        await settle { controller.hasReading }
        controller.apply(sample(source), at: 51)
        now = 51.5
        controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
        closeBank(in: source, leaving: 290)
        controller.apply(sample(source), at: 52)
        XCTAssertTrue(controller.rows.contains { $0.title == "Closed tab: Bank, still running" })

        controller.forgetClosedTabs()
        XCTAssertNil(controller.closeNote)
        controller.apply(sample(source), at: 53)
        XCTAssertFalse(controller.rows.contains { $0.title.contains("Bank") }, "the closed tab's title is gone from the window")
        controller.expanded = [TaskManagerRows.browserStackID]
        XCTAssertTrue(controller.rows.contains { $0.title == "Renderer" && $0.pids == [310] }, "its process is a renderer with no name")
    }

    func testWithTheWindowClosedACloseIsReadAgainUntilItsMeasuringWindowEnds() async {
        let source = makeSource()
        source.live = false  // this test drives the readings itself
        let controller = TaskManagerController(source: source, defaults: defaults)
        var scheduled: [TimeInterval] = []
        controller.schedule = { delay, _ in scheduled.append(delay) }
        var now: TimeInterval = 1000
        controller.clock = { now }

        // No window and no background history yet: nothing is kept of a close.
        controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
        XCTAssertNil(controller.history["sidebar/S3"])

        controller.engineDidAttach()
        controller.applyInBackground(sample(source), at: 1000)
        controller.applyInBackground(sample(source), at: 1060)
        now = 1070
        controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
        XCTAssertEqual(controller.history["sidebar/S3"]?.closeEvent?.whileClosed, true)
        XCTAssertEqual(scheduled, [TaskManagerHistory.settleDelay + 0.5, TaskManagerHistory.remeasureWindow - 2,
                                   TaskManagerHistory.closeRemeasureWindow - 2],
                       "readings once the close settles, as after an unload, and one before its own window ends")

        // The background reading names the process too, so the window opens on the right rows.
        closeBank(in: source, leaving: 290)
        controller.applyInBackground(sample(source), at: 1076)
        XCTAssertEqual(controller.history["sidebar/S3"]?.title, "Closed tab: Bank, still running")
        XCTAssertEqual(controller.history["sidebar/S3"]?.closeEvent?.effect, .freed(bytes: 10 << 20, approximate: true))
        closeBank(in: source, leaving: nil)
        controller.applyInBackground(sample(source), at: 1098)
        XCTAssertEqual(controller.history["sidebar/S3"]?.closeEvent?.effect, .freed(bytes: 300 << 20, approximate: false))

        // A tab no reading saw has nothing to measure, and schedules nothing.
        scheduled = []
        controller.noteTabControl(.closed, sidebarID: "S9", cause: .closed)
        XCTAssertEqual(scheduled, [])
        XCTAssertNil(controller.history["sidebar/S9"])

        // Settings › Advanced off, window closed: nothing is noted.
        controller.setKeepsBackgroundHistory(false)
        controller.noteTabControl(.closed, sidebarID: "S2", cause: .closed)
        XCTAssertNil(controller.history["sidebar/S2"])
        controller.engineDidDetach()
    }

    // MARK: The shell tells the Task Manager

    private func makeModel(_ names: [String], kind: Tab.Kind = .today) -> (BrowserViewModel, [String: Tab]) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-closed-tabs-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: suite)!
        var tabs: [String: Tab] = [:]
        for name in names.reversed() {
            let tab = store.addTab(kind: kind, title: name, url: URL(string: "https://\(name).test/")!)
            tabs[name] = tab
            model.engineHost.adopt(SleepEngine(url: tab.url), for: tab, profileID: model.profileID(for: tab))
        }
        model.selectTab(tabs[names[0]]!.id)
        return (model, tabs)
    }

    /// One reading that lists each tab's page in a process of its own, as the engine would.
    private func read(_ model: BrowserViewModel, _ tabs: [Tab], at time: TimeInterval) {
        var directory = TaskManagerDirectory()
        var processes = [TaskManagerProcess(pid: 100, kind: .browser, memoryFootprint: 200 << 20)]
        for (index, tab) in tabs.enumerated() where model.store.tab(withID: tab.id) != nil {
            let id = UInt64(index + 1)
            directory.tabs[id] = .init(title: tab.title, sleep: .init(state: .active, idle: 0), sidebarID: tab.id.uuidString)
            processes.append(TaskManagerProcess(pid: Int32(300 + index), kind: .renderer, tabIDs: [id], memoryFootprint: 100 << 20,
                                                details: .init(mainFrameTabIDs: [id])))
        }
        model.taskManager.apply(TaskManagerSample(processes: processes, directory: directory), at: time)
    }

    private func events(_ model: BrowserViewModel, _ tab: Tab) -> [String] {
        (model.taskManager.history[TaskManagerStack.historyKey(sidebarID: tab.id.uuidString)]?.events ?? []).map(\.kind.rawValue)
    }

    func testClosingATabTellsTheTaskManagerAndUnloadingOneDoesNot() throws {
        let (model, tabs) = makeModel(["one", "two", "three", "four"])
        let all = ["one", "two", "three", "four"].map { tabs[$0]! }
        var now: TimeInterval = 100
        model.taskManager.clock = { now }
        model.taskManager.startPolling()
        defer { model.taskManager.stopPolling() }
        read(model, all, at: 100)
        now = 100.5

        // ⌘W on a Today tab: closed (to the archive), its engine released.
        model.closeTabWithoutAsking(all[1].id)
        XCTAssertNil(model.store.tab(withID: all[1].id))
        XCTAssertFalse(model.engineHost.allTabEngines().map(\.0).contains(all[1].id), "its engine is released")
        XCTAssertEqual(events(model, all[1]), ["closed"])
        XCTAssertEqual(model.taskManager.closeNote, "Closed “two” · measuring…")

        // Archive Tab is a close too.
        model.archiveTab(all[2].id)
        XCTAssertEqual(events(model, all[2]), ["closed"])
        XCTAssertEqual(model.taskManager.closeNote, "Closed 2 tabs · measuring…")

        // Unload Tab keeps the tab in the sidebar: an unload, never a close.
        model.unloadTab(all[3].id)
        XCTAssertNotNil(model.store.tab(withID: all[3].id))
        XCTAssertEqual(events(model, all[3]), ["unloaded"])
        XCTAssertEqual(events(model, all[0]), [], "the tab left open has no event")

        // The next reading has the closed tabs' processes gone: the strip says what they freed.
        read(model, all, at: 101)
        XCTAssertEqual(model.taskManager.closeNote, "Closed 2 tabs · freed 200 MB")
    }

    /// What the shell tells the Task Manager of a container (the engine source asks by the
    /// process's own profile): the name its chip shows, its space's. A profile is no container.
    func testTheShellNamesAContainerForAClosedTabsRow() async throws {
        let (model, _) = makeModel(["one"])
        let space = model.store.activeSpace
        let profile = space.profileID
        XCTAssertNil(model.taskManagerContainerName(forProfile: profile), "a profile's own session has no container to name")
        let container = try XCTUnwrap(model.store.createContainer(forSpace: space.id))
        XCTAssertEqual(model.taskManagerContainerName(forProfile: container.id), "Main")
        XCTAssertEqual(model.taskManagerContainerName(forProfile: container.id), model.store.containerLabel(forEngineProfile: container.id)?.name,
                       "the same name as the container's chip")
        XCTAssertNil(model.taskManagerContainerName(forProfile: profile), "its parent is still a profile")

        // In the window: the row of what a closed tab of that container left running.
        let source = makeSource()
        source.directory.profiles = [9: "Personal"]
        source.directory.containers = [9: try XCTUnwrap(model.taskManagerContainerName(forProfile: container.id))]
        let bank = try XCTUnwrap(source.processes.firstIndex { $0.pid == 310 })
        source.processes[bank].profileID = 9
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 50
        controller.clock = { now }
        controller.startPolling()
        defer { controller.stopPolling() }
        await settle { controller.hasReading }
        controller.apply(sample(source), at: 51)
        now = 51.5
        controller.noteTabControl(.closed, sidebarID: "S3", cause: .closed)
        closeBank(in: source, leaving: 290)
        now = 52
        controller.apply(sample(source), at: 52)
        let row = try XCTUnwrap(controller.rows.first { $0.pids == [310] })
        XCTAssertEqual(row.title, "Closed tab: Bank (Container: Main), still running")
        XCTAssertEqual(row.text(for: .profile), "Personal")
        XCTAssertEqual(controller.closeNote, "Closed “Bank” · measuring…")
    }

    /// What the self-test's closed-tab step asks of a renderer's pid: running, or ended
    /// (collected or not), and never true for a process that is not Darni's child.
    func testAChildIsRunningUntilItEndsCollectedOrNot() throws {
        var pid: pid_t = 0
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { arguments.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&pid, "/bin/sleep", nil, nil, arguments, nil), 0)
        XCTAssertTrue(TaskManagerProcessControl.isRunningChild(pid))
        XCTAssertTrue(TaskManagerProcessControl.terminate(pid), "End task's signal, to a child")
        // Ended, not collected: a zombie still has its pid.
        var info = siginfo_t()
        XCTAssertEqual(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT), 0)
        XCTAssertEqual(kill(pid, 0), 0, "the pid still answers")
        XCTAssertFalse(TaskManagerProcessControl.isRunningChild(pid), "an ended process is not running, collected or not")
        var status: Int32 = 0
        XCTAssertEqual(waitpid(pid, &status, 0), pid)
        XCTAssertFalse(TaskManagerProcessControl.isRunningChild(pid))
        XCTAssertFalse(TaskManagerProcessControl.isRunningChild(1), "launchd is running, and no child of this process")
        XCTAssertFalse(TaskManagerProcessControl.isRunningChild(getpid()))
        XCTAssertFalse(TaskManagerProcessControl.isRunningChild(0))
    }

    func testClosingAPinnedTabUnloadsItAndIsNoClose() throws {
        // "shown" is on screen; the pinned tab that closes is behind it.
        let (model, tabs) = makeModel(["shown", "pinned"], kind: .pinned)
        let pinned = tabs["pinned"]!
        var now: TimeInterval = 100
        model.taskManager.clock = { now }
        model.taskManager.startPolling()
        defer { model.taskManager.stopPolling() }
        read(model, [tabs["shown"]!, pinned], at: 100)
        now = 100.5
        model.closeTabWithoutAsking(pinned.id)
        XCTAssertNotNil(model.store.tab(withID: pinned.id), "a pinned tab stays in the sidebar")
        XCTAssertEqual(events(model, pinned), ["unloaded"])
        XCTAssertNil(model.taskManager.closeNote)
    }

    // MARK: The inspector's words

    func testTheInspectorsWordsForAClosedTab() {
        XCTAssertEqual(TaskManagerInspector.closedTabSubtitle(processes: 1), "Closed · 1 process still running")
        XCTAssertEqual(TaskManagerInspector.closedTabSubtitle(processes: 3), "Closed · 3 processes still running")
        XCTAssertTrue(TaskManagerInspector.closedTabExplanation.contains("End task ends it now"))
        XCTAssertTrue(TaskManagerInspector.closedTabExplanation.contains("not in Darni's own figure"))
        let member = TaskManagerStack.Member(
            task: TaskManagerTask(id: "closed/sidebar/A/10", title: "Process", icon: .frame, kind: .closedTab), pid: 10,
            processKind: .renderer, profile: "", memoryFootprint: 40 << 20, usage: .init(), isKillable: true, sharedBy: 1
        )
        XCTAssertEqual(TaskManagerInspector.explanation(member),
                       "Left running by the closed tab: a service worker or shared worker of the site, or the page's last work · pid 10")
        XCTAssertEqual(TaskManagerTabControlsCard.symbol(TaskManagerTabEvent.Kind.closed), "xmark.circle")
    }
}
