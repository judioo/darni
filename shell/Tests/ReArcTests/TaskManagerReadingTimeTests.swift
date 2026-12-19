import XCTest
@testable import ReArc
@testable import SidebarModel

/// The owner's 12-16 question about the Darni row's CPU: a rate divides by
/// the time between two reads of the CPU, not by when the busy main thread
/// got round to a reading; and the window's own refresh is measured and shown.
@MainActor
final class TaskManagerReadingTimeTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "rearc-task-manager-time-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        ScratchDefaults.remove(named: suite, from: defaults)
    }

    private func makeSource() -> FakeTaskManagerSource {
        let source = FakeTaskManagerSource()
        source.directory = TaskManagerDirectory(tabs: [1: .init(title: "Mail")])
        source.processes = [
            TaskManagerProcess(pid: 100, kind: .browser, cpuMicros: 1_000_000),
            TaskManagerProcess(pid: 300, kind: .renderer, tabIDs: [1], cpuMicros: 2_000_000),
        ]
        return source
    }

    private func settle(_ what: String = "the reading", until condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func cpu(_ controller: TaskManagerController, _ title: String) -> String? {
        controller.rows.first { $0.title == title }?.text(for: .cpu)
    }

    /// One refresh, read at `readAt`, applied when the main thread gets to it (`appliedAt`).
    private func read(_ controller: TaskManagerController, _ source: FakeTaskManagerSource, readAt: TimeInterval,
                      appliedAt: TimeInterval, clock: inout TimeInterval) async {
        source.readTimes = [readAt]
        clock = appliedAt
        let revision = controller.historyRevision
        controller.refresh()
        await settle { controller.historyRevision != revision }
    }

    func testTheCPURateUsesTheTimeTheCPUWasReadNotWhenTheReadingWasApplied() async {
        let source = makeSource()
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 0
        controller.clock = { now }
        controller.afterDraw = { _ in }

        await read(controller, source, readAt: 10, appliedAt: 10.05, clock: &now)
        source.processes[1].cpuMicros += 500_000
        // The main thread was busy: the reading taken at 11 is applied at 11.65.
        await read(controller, source, readAt: 11, appliedAt: 11.65, clock: &now)
        XCTAssertEqual(cpu(controller, "Tab: Mail"), "50.0", "0.5 s of CPU between reads 1 s apart, not over 1.6 s (31.3)")
        XCTAssertEqual(controller.history.lastReading, 11, "the history is filed at the read, too")

        source.processes[1].cpuMicros += 500_000
        // The next one is applied at once: 0.5 s over the 1 s between reads, not over 0.4 s (125.0).
        await read(controller, source, readAt: 12, appliedAt: 12.05, clock: &now)
        XCTAssertEqual(cpu(controller, "Tab: Mail"), "50.0")
    }

    func testAReadingThatDoesNotSayWhenItWasReadIsStampedWhenApplied() async {
        let source = makeSource()
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 50
        controller.clock = { now }
        controller.afterDraw = { _ in }
        controller.refresh()
        await settle { controller.hasReading }
        source.processes[1].cpuMicros += 250_000
        now = 51
        controller.refresh()
        await settle { controller.history.lastReading == 51 }
        XCTAssertEqual(cpu(controller, "Tab: Mail"), "25.0")
    }

    func testAReadingOlderThanTheLastOneAppliedNeverMovesTheClockBack() async {
        let source = makeSource()
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 0
        controller.clock = { now }
        controller.afterDraw = { _ in }
        await read(controller, source, readAt: 20, appliedAt: 20, clock: &now)
        source.processes[1].cpuMicros += 500_000
        await read(controller, source, readAt: 19.5, appliedAt: 21, clock: &now)
        XCTAssertEqual(controller.history.lastReading, 20, "the history never goes back")
        XCTAssertEqual(cpu(controller, "Tab: Mail"), "–", "no time between the two: no rate rather than a wrong one")
    }

    func testTheBackgroundReadingIsFiledAtItsReadToo() async {
        let source = makeSource()
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 300
        controller.clock = { now }
        source.readTimes = [299.2]
        controller.engineDidAttach()
        await settle("the background reading") { controller.history.lastReading != nil }
        XCTAssertEqual(controller.history.lastReading, 299.2)
        now += 1
        controller.engineDidDetach()
    }

    func testTheShellsOwnReadingSaysWhenItWasRead() async {
        let before = ProcessInfo.processInfo.systemUptime
        let sample = await ShellTaskManagerSource().sample()
        let after = ProcessInfo.processInfo.systemUptime
        XCTAssertNotNil(sample.readAt, "the shell's own process: read and stamped together")
        XCTAssertGreaterThanOrEqual(sample.readAt ?? 0, before)
        XCTAssertLessThanOrEqual(sample.readAt ?? .infinity, after)
    }

    // MARK: The window's own cost

    func testTheWindowsOwnRefreshIsMeasuredAndShownWhileItIsOpen() async {
        let source = makeSource()
        source.shellCost = 0.004
        let controller = TaskManagerController(source: source, defaults: defaults)
        var now: TimeInterval = 0
        controller.clock = { now }
        // The main thread's CPU clock: each look moves it by 1 ms (building the rows).
        var cpu: TimeInterval = 100
        controller.threadCPUClock = {
            cpu += 0.001
            return cpu
        }
        var draws: [@MainActor () -> Void] = []
        controller.afterDraw = { draws.append($0) }
        func draw() {
            guard !draws.isEmpty else { return XCTFail("no drawing was measured") }
            draws.removeFirst()()
        }

        await read(controller, source, readAt: 10, appliedAt: 10, clock: &now)
        XCTAssertNil(controller.ownCostPercent, "one reading: nothing to divide by yet")
        XCTAssertEqual(draws.count, 1, "the drawing is measured after the reading's changes are drawn")
        cpu += 0.003 // drawing the table
        draw()

        await read(controller, source, readAt: 11, appliedAt: 11, clock: &now)
        // Source 4 ms + rows 1 ms + drawing 4 ms (3 ms + the look) for the reading at 10, over 1 s.
        XCTAssertEqual(controller.ownCostPercent ?? 0, 0.9, accuracy: 0.0001)
        cpu += 0.003
        draw()
        await read(controller, source, readAt: 12, appliedAt: 12, clock: &now)
        XCTAssertEqual(controller.ownCostPercent ?? 0, 0.9, accuracy: 0.0001)

        // The window goes away: the figure goes, and a drawing measured late counts for nothing.
        controller.stopPolling()
        XCTAssertNil(controller.ownCostPercent)
        cpu += 1
        draw()
        await read(controller, source, readAt: 30, appliedAt: 30, clock: &now)
        XCTAssertNil(controller.ownCostPercent, "a fresh start after the window comes back")
    }

    func testTheInspectorExplainsAnExtensionsProcessInTheEnginesTerms() {
        func member(_ pages: [String]) -> TaskManagerStack.Member {
            var task = TaskManagerTask(id: "extension/10/abcd/500", title: "Extension: Claude", icon: .browserExtension("abcd"),
                                       kind: .browserExtension)
            task.extensionPages = pages
            return TaskManagerStack.Member(task: task, pid: 500, processKind: .renderer, profile: "Akilu", memoryFootprint: 70 << 20,
                                           usage: .init(), isKillable: true, sharedBy: 1)
        }
        XCTAssertEqual(TaskManagerInspector.explanation(member([])),
                       TaskManagerHelp.extensionProcess(pages: []) + " · pid 500")
        XCTAssertEqual(TaskManagerInspector.explanation(member(["popup or side panel"])),
                       TaskManagerHelp.extensionProcess(pages: ["popup or side panel"]) + " · pid 500")
        XCTAssertFalse(TaskManagerInspector.explanation(member([])).contains("background page"))
    }
}
