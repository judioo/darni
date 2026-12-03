import XCTest
@testable import SidebarModel

/// A closed tab in the Task Manager: what the close freed, measured from the
/// readings around it, and a process the tab left running listed as the
/// closed tab's ("Closed tab: Mail, still running"), not in Darni's own stack.
/// Sites and titles are invented.
final class TaskManagerClosedTabsTests: XCTestCase {
    private let mb: UInt64 = 1 << 20
    private let mail = "sidebar/A"
    private let news = "sidebar/B"

    /// Tabs 1 (sidebar A, pid 10) and 2 (B, pid 20); Darni's own browser and GPU processes.
    private struct Engine {
        var processes: [TaskManagerProcess] = []
        var directory = TaskManagerDirectory()

        /// The reading's stacks as the controller makes them: the history's closed tabs named first.
        func stacks(_ history: TaskManagerHistory) -> [TaskManagerStack] {
            var directory = directory
            directory.closedTabs = history.closedTabProcesses
            return TaskManagerRows.stacks(TaskManagerRows.groups(processes: processes, directory: directory), directory: directory)
        }

        /// The tab's page is gone: the engine lists no tab in its process, which runs on with `bytes`.
        mutating func closeTab(_ tabID: UInt64, pid: Int32, leaving bytes: UInt64?) {
            directory.tabs[tabID] = nil
            guard let index = processes.firstIndex(where: { $0.pid == pid }) else { return }
            guard let bytes else { return processes.removeAll { $0.pid == pid } }
            processes[index].tabIDs.removeAll { $0 == tabID }
            processes[index].details?.mainFrameTabIDs.removeAll { $0 == tabID }
            processes[index].memoryFootprint = bytes
        }
    }

    private func tab(_ title: String, _ sidebar: String, state: TaskManagerTabState = .active, isPrivate: Bool = false) -> TaskManagerDirectory.Tab {
        .init(title: title, isPrivate: isPrivate, sleep: .init(state: state, idle: 0), sidebarID: sidebar,
              pageURL: "https://\(title.lowercased()).example/")
    }

    private func engine() -> Engine {
        var engine = Engine()
        engine.directory.tabs = [1: tab("Mail", "A"), 2: tab("News", "B")]
        engine.processes = [
            TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 200 * mb, cpuMicros: 1_000_000),
            TaskManagerProcess(pid: 2, kind: .gpu, memoryFootprint: 150 * mb, cpuMicros: 500_000),
            TaskManagerProcess(pid: 10, kind: .renderer, tabIDs: [1], memoryFootprint: 300 * mb, cpuMicros: 4_000_000,
                               details: .init(mainFrameTabIDs: [1], site: "https://mail.example")),
            TaskManagerProcess(pid: 20, kind: .renderer, tabIDs: [2], memoryFootprint: 100 * mb, cpuMicros: 2_000_000,
                               details: .init(mainFrameTabIDs: [2], site: "https://news.example")),
        ]
        return engine
    }

    private func timeline(_ now: TimeInterval) -> TaskManagerTimeline {
        TaskManagerTimeline(now: now, wallNow: Date(timeIntervalSinceReferenceDate: 800_000_000 + now))
    }

    /// Two readings a second apart, then Mail closes at 1001.2.
    private func closedMail(leaving bytes: UInt64?) -> (Engine, TaskManagerHistory) {
        var engine = engine()
        var history = TaskManagerHistory()
        history.record(engine.stacks(history), at: 1000, source: .window)
        history.record(engine.stacks(history), at: 1001, source: .window)
        XCTAssertNotNil(history.note(.closed, key: mail, cause: .closed, at: 1001.2))
        engine.closeTab(1, pid: 10, leaving: bytes)
        return (engine, history)
    }

    private func closeEvent(_ history: TaskManagerHistory, _ key: String) throws -> TaskManagerTabEvent {
        try XCTUnwrap(history[key]?.closeEvent)
    }

    private func note(_ history: TaskManagerHistory, at now: TimeInterval) -> String? {
        TaskManagerEventText.closeNote(history.recentCloses(at: now), at: now)
    }

    // MARK: A process the closed tab left running

    func testAProcessAClosedTabLeftRunningIsListedAsTheClosedTabsNotInDarni() throws {
        var (engine, history) = closedMail(leaving: 40 * mb)
        let stacks = engine.stacks(history)
        let closed = try XCTUnwrap(stacks.first { $0.kind == .closedTab })
        XCTAssertEqual(closed.id, "closed/sidebar/A")
        XCTAssertEqual(closed.title, "Closed tab: Mail, still running")
        XCTAssertEqual(closed.name, "Mail")
        XCTAssertEqual(closed.memoryFootprint, 40 * mb, "with its memory")
        XCTAssertEqual(closed.pids, [10])
        XCTAssertFalse(closed.isEstimate)
        XCTAssertFalse(closed.hasChildren, "one process: a row by itself")
        XCTAssertNil(closed.tab, "no tab to show, sleep or unload")
        XCTAssertNil(closed.sleep)
        XCTAssertEqual(closed.historyKey, mail, "filed under the tab's own history")
        XCTAssertEqual(closed.icon, .closedTab, "its own picture, not a tab's or a helper's")

        let darni = try XCTUnwrap(stacks.first { $0.kind == .browser })
        XCTAssertEqual(darni.pids, [1, 2], "the process is not one of Darni's own")
        XCTAssertEqual(darni.memoryFootprint, 350 * mb, "and Darni's figure does not grow by the closed tab")
        XCTAssertEqual(stacks.map(\.title), ["Darni", "Tab: News", "Closed tab: Mail, still running"], "after the open tabs")
        XCTAssertEqual(stacks.compactMap(\.memoryFootprint).reduce(0, +), 490 * mb, "the stacks add up to the processes")

        // The list shows it under All only: it is no tab, no extension, and not Darni's.
        let all = TaskManagerRows.rows(stacks)
        let row = try XCTUnwrap(all.first { $0.id == closed.id })
        XCTAssertEqual(row.text(for: .task), "Closed tab: Mail, still running")
        XCTAssertEqual(row.text(for: .memoryFootprint), "40.0 MB")
        XCTAssertEqual(row.text(for: .processID), "10")
        XCTAssertEqual(row.text(for: .state), "")
        XCTAssertEqual(row.kind, .closedTab)
        XCTAssertTrue(row.isKillable)
        for filter in [TaskManagerFilter.tabs, .browser, .extensions, .subframes] {
            XCTAssertFalse(TaskManagerRows.rows(stacks, filter: filter).contains { $0.pids == [10] }, filter.title)
        }
        XCTAssertEqual(TaskManagerRows.rows(stacks, search: "closed tab").map(\.id), [closed.id], "found by its words")

        // The history goes on under the tab's key, with what is left of it.
        history.record(stacks, at: 1002, source: .window)
        let track = try XCTUnwrap(history[mail])
        XCTAssertEqual(track.kind, .closedTab)
        XCTAssertEqual(track.closedName, "Mail")
        XCTAssertEqual(history.recentCells(mail, now: 1002).last??.memoryPeak, 300 * mb, "the same cell saw the page before the close")

        // When the process ends, the row goes.
        engine.closeTab(1, pid: 10, leaving: nil)
        XCTAssertFalse(engine.stacks(history).contains { $0.kind == .closedTab })
    }

    func testWithoutACloseNotedARendererWithNoTabIsStillDarnisRenderer() throws {
        var engine = engine()
        var history = TaskManagerHistory()
        history.record(engine.stacks(history), at: 1000, source: .window)
        engine.closeTab(1, pid: 10, leaving: 40 * mb)
        let stacks = engine.stacks(history)
        XCTAssertFalse(stacks.contains { $0.kind == .closedTab })
        let darni = try XCTUnwrap(stacks.first { $0.kind == .browser })
        XCTAssertEqual(darni.members.map(\.task.title), ["Browser", "GPU Process", "Renderer"])
    }

    func testAClosedTabsProcessWithSeveralProcessesIsOneStack() throws {
        var engine = engine()
        engine.processes.append(TaskManagerProcess(
            pid: 11, kind: .renderer, tabIDs: [1], memoryFootprint: 60 * mb, cpuMicros: 100_000,
            details: .init(subframeTabIDs: [1], site: "https://ads.example")
        ))
        var history = TaskManagerHistory()
        history.record(engine.stacks(history), at: 1000, source: .window)
        history.note(.closed, key: mail, cause: .closed, at: 1000.5)
        engine.closeTab(1, pid: 10, leaving: 30 * mb)
        engine.closeTab(1, pid: 11, leaving: 20 * mb)
        engine.processes[engine.processes.firstIndex { $0.pid == 11 }!].details?.subframeTabIDs = []
        let closed = try XCTUnwrap(engine.stacks(history).first { $0.kind == .closedTab })
        XCTAssertEqual(closed.pids, [10, 11])
        XCTAssertEqual(closed.memoryFootprint, 50 * mb)
        XCTAssertTrue(closed.hasChildren)
        XCTAssertEqual(closed.members.map(\.task.title), ["Process: https://mail.example", "Process: https://ads.example"])
        XCTAssertEqual(closed.endablePIDs, [10, 11], "End task ends what the closed tab left")
    }

    /// Security (merge review, 2026-12-03): a closed tab of a container says which container, so
    /// the same site closed in a container and in its profile is not taken for the other.
    func testAClosedTabOfAContainerSaysWhichContainer() throws {
        var engine = engine()
        // Mail is a tab of the container "Shopping" (engine profile 7) of the profile "Personal"; News is the profile's own (5).
        engine.processes[2].profileID = 7
        engine.processes[3].profileID = 5
        engine.directory.profiles = [5: "Personal", 7: "Personal"]
        engine.directory.containers = [7: "Shopping"]
        var history = TaskManagerHistory()
        history.record(engine.stacks(history), at: 1000, source: .window)
        history.record(engine.stacks(history), at: 1001, source: .window)
        XCTAssertEqual(engine.stacks(history).filter { $0.kind == .tab }.map(\.profile), ["Personal", "Personal"],
                       "open: the Profile column has the profile for both")
        XCTAssertNotNil(history.note(.closed, key: mail, cause: .closed, at: 1001.2))
        XCTAssertNotNil(history.note(.closed, key: news, cause: .closed, at: 1001.2))
        engine.closeTab(1, pid: 10, leaving: 40 * mb)
        engine.closeTab(2, pid: 20, leaving: 30 * mb)

        let stacks = engine.stacks(history)
        let closed = stacks.filter { $0.kind == .closedTab }
        XCTAssertEqual(closed.map(\.title), ["Closed tab: Mail (Container: Shopping), still running", "Closed tab: News, still running"])
        XCTAssertEqual(closed.map(\.profile), ["Personal", "Personal"], "the Profile column is as for the open tabs")
        XCTAssertEqual(closed.map(\.name), ["Mail", "News"], "the tab's own name: the strip and the history use it")
        XCTAssertEqual(closed.map(\.pids), [[10], [20]])
        let rows = TaskManagerRows.rows(stacks, filter: .all)
        XCTAssertTrue(rows.contains { $0.title == "Closed tab: Mail (Container: Shopping), still running" && $0.text(for: .profile) == "Personal" })
        XCTAssertTrue(rows.contains { $0.title == "Closed tab: News, still running" })
        XCTAssertTrue(TaskManagerRows.rows(stacks, filter: .all, search: "shopping").contains { $0.pids == [10] }, "found by the container's name")
        XCTAssertEqual(TaskManagerEndPlan(selection: [.row("closed/\(mail)")], stacks: stacks).pids, [10], "End task as for any closed tab")

        // The container was removed meanwhile: no name to give, the plain title.
        engine.directory.containers = [:]
        XCTAssertEqual(engine.stacks(history).filter { $0.kind == .closedTab }.map(\.title),
                       ["Closed tab: Mail, still running", "Closed tab: News, still running"])
        // A tab with no title.
        XCTAssertEqual(TaskManagerClosedTab(key: "k", name: "").title(container: "Shopping"), "Closed tab (Container: Shopping), still running")
        XCTAssertEqual(TaskManagerClosedTab(key: "k", name: "Mail").title(container: ""), "Closed tab: Mail, still running")
    }

    func testAProcessAnotherTabStillUsesStaysThatTabs() throws {
        // Mail and News in one process (two tabs of one site).
        var engine = engine()
        engine.processes.removeAll { $0.pid == 20 }
        engine.processes[2].tabIDs = [1, 2]
        engine.processes[2].details?.mainFrameTabIDs = [1, 2]
        var history = TaskManagerHistory()
        history.record(engine.stacks(history), at: 1000, source: .window)
        history.note(.closed, key: mail, cause: .closed, at: 1000.5)
        engine.closeTab(1, pid: 10, leaving: 280 * mb)
        let stacks = engine.stacks(history)
        XCTAssertFalse(stacks.contains { $0.kind == .closedTab }, "the process has a page of the person's")
        XCTAssertEqual(stacks.first { $0.kind == .tab }?.pids, [10])
        history.record(stacks, at: 1006, source: .window)
        let event = try closeEvent(history, mail)
        XCTAssertEqual(event.effect, .freed(bytes: 20 * mb, approximate: true), "only the measured drop")
        XCTAssertEqual(event.stillRunning, 1)
        XCTAssertEqual(note(history, at: 1006), "Closed “Mail” · freed ≈ 20.0 MB: 1 process still running")
    }

    func testAnotherProcessWithTheClosedTabsPidIsNotItsProcess() throws {
        var (engine, history) = closedMail(leaving: 40 * mb)
        // The pid again, for a process that started since: its CPU total starts from nothing.
        engine.processes[engine.processes.firstIndex { $0.pid == 10 }!].cpuMicros = 10_000
        let stacks = engine.stacks(history)
        XCTAssertFalse(stacks.contains { $0.kind == .closedTab })
        XCTAssertEqual(stacks.first { $0.kind == .browser }?.members.last?.task.title, "Renderer")
        history.record(stacks, at: 1002, source: .window)
        XCTAssertEqual(try closeEvent(history, mail).effect, .freed(bytes: 300 * mb, approximate: false), "the tab's own process ended")
    }

    func testAProcessDarniHasANameForKeepsIt() throws {
        var (engine, history) = closedMail(leaving: 40 * mb)
        let index = engine.processes.firstIndex { $0.pid == 10 }!
        // Chromium's spare.
        engine.processes[index].details?.isSpare = true
        XCTAssertEqual(engine.stacks(history).first { $0.kind == .browser }?.members.last?.task.title, "Spare renderer")
        // A leftover page (a page nothing of Darni's holds) is named as before.
        engine.processes[index].details?.isSpare = false
        engine.processes[index].tabIDs = [7]
        engine.directory.tabs[7] = .live(title: "Old", holder: nil)
        XCTAssertEqual(engine.stacks(history).first { $0.kind == .browser }?.members.last?.task.title, "Leftover page: Old")
        // An extension's process is the extension's.
        engine.processes[index].tabIDs = []
        engine.processes[index].isExtension = true
        XCTAssertFalse(engine.stacks(history).contains { $0.kind == .closedTab })
        history.record(engine.stacks(history), at: 1002, source: .window)
    }

    func testEndTaskOnAClosedTabsRowEndsItsProcessAndAsksNothing() throws {
        let (engine, history) = closedMail(leaving: 40 * mb)
        let stacks = engine.stacks(history)
        let plan = TaskManagerEndPlan(selection: [.row("closed/sidebar/A")], stacks: stacks)
        XCTAssertEqual(plan.pids, [10])
        XCTAssertNil(plan.confirmation, "no tab of the person's stops")
        XCTAssertEqual(TaskManagerEndPlan(selection: [.row(TaskManagerRows.browserStackID)], stacks: stacks).pids, [], "Darni's row still ends nothing")
    }

    /// Security's must-fix (merge review, 2026-12-03): the row is up to a second old, and Chromium
    /// can put a newly opened tab of the site in the process its service worker keeps alive.
    func testEndTaskLooksAgainAtAClosedTabsProcess() throws {
        var (engine, history) = closedMail(leaving: 40 * mb)
        history.record(engine.stacks(history), at: 1002, source: .window)
        func check() -> TaskManagerEndRecheck {
            var directory = engine.directory
            directory.closedTabs = history.closedTabProcesses
            return TaskManagerEndRecheck(pid: 10, processes: engine.processes, directory: directory)
        }
        XCTAssertEqual(check(), .closedTab)
        XCTAssertTrue(check().mayEnd)
        XCTAssertNil(check().notice(closedTab: "Mail"))

        // A new tab of the site, in the kept process.
        let index = try XCTUnwrap(engine.processes.firstIndex { $0.pid == 10 })
        engine.processes[index].tabIDs = [3]
        engine.processes[index].details?.mainFrameTabIDs = [3]
        engine.directory.tabs[3] = tab("Drafts", "C")
        XCTAssertEqual(check(), .servesOpenTabs(["Drafts"]))
        XCTAssertFalse(check().mayEnd)
        XCTAssertEqual(check().notice(closedTab: "Mail"),
                       "Not ended: the process “Mail” left running now runs the open tab “Drafts”. End task on that tab's row stops it.")
        XCTAssertEqual(check().notice(closedTab: ""),
                       "Not ended: the process a closed tab left running now runs the open tab “Drafts”. End task on that tab's row stops it.")
        XCTAssertEqual(engine.stacks(history).first { $0.pids == [10] }?.title, "Tab: Drafts", "the row made from that reading is the open tab's")
        // Two of them; a private window's page is not named outside its own row.
        engine.processes[index].tabIDs = [3, 4]
        engine.processes[index].details?.mainFrameTabIDs = [3, 4]
        engine.directory.tabs[4] = tab("Sent", "D")
        XCTAssertEqual(check().notice(closedTab: "Mail"),
                       "Not ended: the process “Mail” left running now runs the open tabs “Drafts” and “Sent”. End task on those tabs' row stops it.")
        engine.processes[index].tabIDs = [3]
        engine.processes[index].details?.mainFrameTabIDs = [3]
        engine.directory.tabs[4] = nil
        engine.directory.tabs[3] = tab("Drafts", "C", isPrivate: true)
        XCTAssertEqual(check(), .servesOpenTabs([""]))
        XCTAssertEqual(check().notice(closedTab: "Mail"),
                       "Not ended: the process “Mail” left running now runs an open private tab. End task on that tab's row stops it.")

        // Another process got the pid (its CPU total starts again): not the closed tab's, and not ended as one.
        engine.processes[index].tabIDs = []
        engine.processes[index].details?.mainFrameTabIDs = []
        engine.directory.tabs[3] = nil
        XCTAssertEqual(check(), .closedTab)
        engine.processes[index].cpuMicros = 10
        XCTAssertEqual(check(), .otherProcess)
        XCTAssertFalse(check().mayEnd)
        XCTAssertEqual(check().notice(closedTab: "Mail"), "Not ended: the process “Mail” left running is no longer that tab's.")

        // It ended by itself: nothing to end and nothing to say.
        engine.processes.remove(at: index)
        XCTAssertEqual(check(), .gone)
        XCTAssertFalse(check().mayEnd)
        XCTAssertNil(check().notice(closedTab: "Mail"))
    }

    // MARK: What the close freed

    func testACloseIsMeasuredAtOnceWhenEveryProcessHasEnded() throws {
        let (engine, noted) = closedMail(leaving: nil)
        var history = noted
        XCTAssertEqual(try closeEvent(history, mail).effect, .measuring)
        XCTAssertEqual(note(history, at: 1001.2), "Closed “Mail” · measuring…")
        history.record(engine.stacks(history), at: 1002, source: .window)
        let event = try closeEvent(history, mail)
        XCTAssertEqual(event.effect, .freed(bytes: 300 * mb, approximate: false), "no wait: nothing more can come back")
        XCTAssertEqual(event.stillRunning, 0)
        XCTAssertEqual(note(history, at: 1002), "Closed “Mail” · freed 300 MB")
        let track = try XCTUnwrap(history[mail])
        XCTAssertTrue(TaskManagerEventText.line(event, track: track, history: history, timeline: timeline(1002)).hasSuffix("· freed 300 MB"))
        XCTAssertTrue(TaskManagerEventText.line(event, track: track, history: history, timeline: timeline(1002)).hasPrefix("Closed at "))
        XCTAssertTrue(history.closedTabProcesses.isEmpty, "nothing of it runs: no process to name")
        XCTAssertEqual(history.freedThisSession.count, 0, "a close is not an unload: the strip's unload total is unchanged")

        // The GPU process shrank with it: said, never added.
        var (engine2, history2) = closedMail(leaving: nil)
        engine2.processes[1].memoryFootprint = 90 * mb
        history2.record(engine2.stacks(history2), at: 1002, source: .window)
        XCTAssertEqual(note(history2, at: 1002), "Closed “Mail” · freed 300 MB; Darni's graphics process fell 60.0 MB at the same time")
    }

    func testACloseWhoseProcessStaysCountsItsMeasuredDropAndSaysItStillRuns() throws {
        var (engine, history) = closedMail(leaving: 40 * mb)
        history.record(engine.stacks(history), at: 1002, source: .window)
        XCTAssertEqual(try closeEvent(history, mail).effect, .measuring, "a process still runs: its footprint has not settled")
        history.record(engine.stacks(history), at: 1007, source: .window)
        var event = try closeEvent(history, mail)
        XCTAssertEqual(event.effect, .freed(bytes: 260 * mb, approximate: true))
        XCTAssertEqual(event.stillRunning, 1)
        XCTAssertEqual(note(history, at: 1007), "Closed “Mail” · freed ≈ 260 MB: 1 process still running")
        XCTAssertEqual(history.closedTabProcesses[10], TaskManagerClosedTab(key: mail, name: "Mail", cpuMicros: 4_000_000))

        // The service worker's process ends half a minute later: the whole figure, and nothing left to name.
        engine.closeTab(1, pid: 10, leaving: nil)
        history.record(engine.stacks(history), at: 1035, source: .window)
        event = try closeEvent(history, mail)
        XCTAssertEqual(event.effect, .freed(bytes: 300 * mb, approximate: false))
        XCTAssertEqual(event.stillRunning, 0)
        XCTAssertEqual(note(history, at: 1035), "Closed “Mail” · freed 300 MB")
        XCTAssertTrue(history.closedTabProcesses.isEmpty)
        // Shown for 90 seconds after the close.
        XCTAssertNotNil(note(history, at: 1001.2 + TaskManagerHistory.closeNoteShown))
        XCTAssertNil(note(history, at: 1001.2 + TaskManagerHistory.closeNoteShown + 1))
    }

    func testAProcessThatGivesNothingBackIsSaidPlainly() throws {
        var (engine, history) = closedMail(leaving: 310 * mb)
        history.record(engine.stacks(history), at: 1007, source: .window)
        XCTAssertEqual(try closeEvent(history, mail).effect, .freed(bytes: 0, approximate: true))
        XCTAssertEqual(note(history, at: 1007), "Closed “Mail” · freed nothing yet: its process is still running")
        // Past the measuring window the figure stands, and the process is still the closed tab's.
        let late = 1001.2 + TaskManagerHistory.closeRemeasureWindow + 5
        history.record(engine.stacks(history), at: late, source: .window)
        let event = try closeEvent(history, mail)
        let track = try XCTUnwrap(history[mail])
        XCTAssertTrue(TaskManagerEventText.line(event, track: track, history: history, timeline: timeline(late))
            .hasSuffix("· freed nothing: its process is still running"))
        XCTAssertTrue(engine.stacks(history).contains { $0.kind == .closedTab })
    }

    func testSeveralClosesAddUpInOneNote() throws {
        var (engine, history) = closedMail(leaving: nil)
        history.note(.closed, key: news, cause: .closed, at: 1001.4)
        engine.closeTab(2, pid: 20, leaving: 30 * mb)
        XCTAssertEqual(note(history, at: 1001.5), "Closed 2 tabs · measuring…")
        history.record(engine.stacks(history), at: 1002, source: .window)
        XCTAssertEqual(note(history, at: 1002), "Closed 2 tabs · freed 300 MB so far")
        history.record(engine.stacks(history), at: 1007, source: .window)
        XCTAssertEqual(note(history, at: 1007), "Closed 2 tabs · freed ≈ 370 MB: 1 process still running")
        XCTAssertEqual(engine.stacks(history).filter { $0.kind == .closedTab }.map(\.title), ["Closed tab: News, still running"])
    }

    // MARK: What is not a close to measure

    func testAClosedTabIsNotedOnceAndOnlyWithAPageInMemory() throws {
        var engine = engine()
        var history = TaskManagerHistory()
        XCTAssertNil(history.note(.closed, key: mail, cause: .closed, at: 999), "no reading saw the tab")
        XCTAssertNil(history[mail], "and nothing is kept of it")
        history.record(engine.stacks(history), at: 1000, source: .window)
        XCTAssertNotNil(history.note(.closed, key: mail, cause: .closed, at: 1000.5))
        XCTAssertNil(history.note(.closed, key: mail, cause: .closed, at: 1000.6), "once")
        XCTAssertNil(history.note(.closed, key: TaskManagerRows.browserStackID, cause: .closed, at: 1000.6), "Darni is no tab")

        // An unloaded tab's close frees nothing more: its unload was measured.
        history.note(.unloaded, key: news, cause: .sidebar, at: 1000.7)
        XCTAssertNil(history.note(.closed, key: news, cause: .closed, at: 1000.8))
        engine.directory.tabs[2] = tab("News", "B", state: .unloaded)
        history.record(engine.stacks(history), at: 1010, source: .window)
        XCTAssertNil(history.note(.closed, key: news, cause: .closed, at: 1011))
        XCTAssertNil(history[news]?.closeEvent)
    }

    func testACloseEndsTheTabsSleepAndWithNoReadingBeforeItIsNotMeasured() throws {
        let engine = engine()
        var history = TaskManagerHistory()
        history.record(engine.stacks(history), at: 1000, source: .background)
        history.note(.fellAsleep, key: mail, cause: .automatic, at: 1001)
        let event = try XCTUnwrap(history.note(.closed, key: mail, cause: .closed, at: 1000 + TaskManagerHistory.beforeMaxAge + 10))
        XCTAssertEqual(event.effect, .notMeasured("No reading in the minute before it."))
        XCTAssertNotNil(history[mail]?.events.first?.endedAt, "the sleep ended with the tab")
        XCTAssertTrue(history.closedTabProcesses.isEmpty, "no process is named from a reading that old")
        XCTAssertEqual(note(history, at: 1101), "Closed “Mail” · not measured: No reading in the minute before it.")
    }

    // MARK: Forgetting

    func testClearingHistoryForgetsAClosedTabWhoseProcessStillRuns() throws {
        let (engine, old) = closedMail(leaving: 40 * mb)
        var history = old
        history.record(engine.stacks(history), at: 1002, source: .window)
        XCTAssertEqual(history[mail]?.title, "Closed tab: Mail, still running")
        history.forgetGone()
        XCTAssertNil(history[mail], "its title goes with the closed tabs'")
        XCTAssertNotNil(history[news], "an open tab keeps its history")
        XCTAssertTrue(history.closedTabProcesses.isEmpty)
        XCTAssertNil(note(history, at: 1002))
        let stacks = engine.stacks(history)
        XCTAssertFalse(stacks.contains { $0.kind == .closedTab })
        XCTAssertEqual(stacks.first { $0.kind == .browser }?.members.last?.task.title, "Renderer", "a renderer with no name again")
    }

    func testAPrivateTabsCloseNamesNoProcess() throws {
        var engine = engine()
        engine.directory.tabs[1] = tab("Bank", "A", isPrivate: true)
        var history = TaskManagerHistory()
        history.record(engine.stacks(history), at: 1000, source: .window)
        history.note(.closed, key: mail, cause: .closed, at: 1000.5)
        XCTAssertTrue(history.closedTabProcesses.isEmpty, "a private page's title is never in another row")
        engine.closeTab(1, pid: 10, leaving: 40 * mb)
        let stacks = engine.stacks(history)
        XCTAssertFalse(stacks.contains { $0.title.contains("Bank") })
        history.record(stacks, at: 1001, source: .window)
        XCTAssertNil(history[mail], "and its history goes as it closes")
        XCTAssertNil(note(history, at: 1001))
    }

    func testTheClosedTabsHistoryIsDroppedTenMinutesAfterItsLastProcess() throws {
        var (engine, history) = closedMail(leaving: 40 * mb)
        history.record(engine.stacks(history), at: 1007, source: .window)
        history.record(engine.stacks(history), at: 2000, source: .window)
        XCTAssertNotNil(history[mail], "kept while its process runs")
        engine.closeTab(1, pid: 10, leaving: nil)
        history.record(engine.stacks(history), at: 2001, source: .window)
        history.record(engine.stacks(history), at: 2001 + TaskManagerHistory.goneKeep - 1, source: .window)
        XCTAssertNotNil(history[mail])
        history.record(engine.stacks(history), at: 2001 + TaskManagerHistory.goneKeep + 2, source: .window)
        XCTAssertNil(history[mail])
        XCTAssertTrue(history.closedTabProcesses.isEmpty)
    }

    // MARK: Words

    func testTheClosedTabsWords() {
        XCTAssertEqual(TaskManagerClosedTab(key: mail, name: "Mail").title, "Closed tab: Mail, still running")
        XCTAssertEqual(TaskManagerClosedTab(key: mail, name: "").title, "Closed tab, still running")
        XCTAssertEqual(TaskManagerTabEvent.Kind.closed.title, "Closed")
        XCTAssertNil(TaskManagerEventText.closeNote([], at: 0))
        XCTAssertTrue(TaskManagerInsights.closedRule.contains("service worker"))
        XCTAssertFalse(TaskManagerInsights.closedRule.contains("AI"), "a measurement, not a rule that guesses")
    }
}
