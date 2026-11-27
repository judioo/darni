import CoreGraphics
import XCTest
@testable import SidebarModel

/// What the clips of Darni 1485 showed, pinned (docs/TASK-MANAGER-INSIGHTS.md §4.5):
/// a tab the engine hasn't frozen is never counted asleep anywhere; an unload's
/// figure follows memory that comes back late, says plainly when nothing came
/// back, and names a fall of Darni's GPU process; the spare pages Darni keeps
/// are Darni's; map labels show only where they fit. Sites and titles are invented.
final class TaskManagerTabControlsTests: XCTestCase {
    private let mb: UInt64 = 1 << 20

    /// Darni (browser 1, GPU 2), tab 1 "Mail" (sidebar A) in renderer 10, tab 2 "Bread" (sidebar B) in renderer 20.
    private struct Fixture {
        var processes: [TaskManagerProcess] = []
        var directory = TaskManagerDirectory()

        var stacks: [TaskManagerStack] {
            TaskManagerRows.stacks(TaskManagerRows.groups(processes: processes, directory: directory), directory: directory)
        }

        mutating func set(_ pid: Int32, memory: UInt64) {
            if let index = processes.firstIndex(where: { $0.pid == pid }) { processes[index].memoryFootprint = memory }
        }

        mutating func addCPU(_ pid: Int32, percent: Double, over seconds: Double) {
            if let index = processes.firstIndex(where: { $0.pid == pid }) {
                processes[index].cpuMicros += Int64(percent / 100 * seconds * 1_000_000)
            }
        }
    }

    private func tab(_ title: String, _ sidebar: String, _ state: TaskManagerTabState = .active) -> TaskManagerDirectory.Tab {
        .init(title: title, sleep: .init(state: state, idle: 600), sidebarID: sidebar, pageURL: "https://\(title.lowercased()).example/")
    }

    private func fixture() -> Fixture {
        var f = Fixture()
        f.directory.tabs = [1: tab("Mail", "A"), 2: tab("Bread", "B")]
        f.processes = [
            TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 280 * mb, cpuMicros: 1_000_000),
            TaskManagerProcess(pid: 2, kind: .gpu, memoryFootprint: 700 * mb, cpuMicros: 1_000_000),
            TaskManagerProcess(pid: 10, kind: .renderer, tabIDs: [1], memoryFootprint: 170 * mb, cpuMicros: 1_000,
                               details: .init(mainFrameTabIDs: [1], site: "https://mail.example")),
            TaskManagerProcess(pid: 20, kind: .renderer, tabIDs: [2], memoryFootprint: 150 * mb, cpuMicros: 1_000,
                               details: .init(mainFrameTabIDs: [2], site: "https://bread.example")),
        ]
        return f
    }

    private let mail = "sidebar/A"
    private let bread = "sidebar/B"

    private func timeline(_ now: TimeInterval) -> TaskManagerTimeline {
        TaskManagerTimeline(now: now, wallNow: Date(timeIntervalSinceReferenceDate: 800_000_000 + now))
    }

    private func line(_ history: TaskManagerHistory, _ key: String, at now: TimeInterval, event index: Int? = nil) throws -> String {
        let track = try XCTUnwrap(history[key])
        let event = try XCTUnwrap(index.map { track.events[$0] } ?? track.events.last)
        return TaskManagerEventText.line(event, track: track, history: history, timeline: timeline(now))
    }

    // MARK: 1. Falling asleep is not asleep, anywhere

    func testTheStateColumnTheHeatGridAndTheStripCountTheSameTabsAsleep() throws {
        let states: [TaskManagerTabState] = [.active, .keptAwake(.playingSound), .fallingAsleep, .sleeping, .unloaded]
        for state in states {
            var f = fixture()
            f.directory.tabs[2] = tab("Bread", "B", state)
            if state == .unloaded { f.directory.unloadedTabs = [.init(id: "B", title: "Bread")] }
            var history = TaskManagerHistory()
            history.record(f.stacks, at: 1000, source: .window)
            history.record(f.stacks, at: 1001, source: .window)
            let cell = try XCTUnwrap(history.recentCells(bread, now: 1001).last ?? nil)
            let summary = TaskManagerTabSleepSummary(stacks: f.stacks, history: history)
            let row = try XCTUnwrap(TaskManagerRows.rows(f.stacks, filter: .tabs).first { $0.title == "Tab: Bread" })

            // One rule for all three: asleep is frozen.
            XCTAssertEqual(state.isAsleep, state == .sleeping, "\(state)")
            XCTAssertEqual(cell.state == .asleep, state.isAsleep, "heat grid cell, \(state)")
            XCTAssertEqual(TaskManagerHeat.level(of: cell) == .asleep, state.isAsleep, "heat grid hatch, \(state)")
            XCTAssertEqual(summary.asleep, state.isAsleep ? 1 : 0, "strip, \(state)")
            XCTAssertEqual(summary.fallingAsleep, state == .fallingAsleep ? 1 : 0, "strip, \(state)")
            XCTAssertEqual(row.text(for: .state), state.title)
        }
    }

    func testAFallingAsleepTabShowsItsCPUAndTheStripCountsItApart() throws {
        var f = fixture()
        f.directory.tabs[2] = tab("Bread", "B", .fallingAsleep)
        var history = TaskManagerHistory()
        history.record(f.stacks, at: 1000, source: .window)
        f.addCPU(20, percent: 6, over: 1)
        history.record(f.stacks, at: 1001, source: .window)
        let cell = try XCTUnwrap(history.recentCells(bread, now: 1001).last ?? nil)
        XCTAssertEqual(cell.state, .awake, "it still runs")
        XCTAssertEqual(try XCTUnwrap(cell.cpuPercent), 6, accuracy: 0.001)
        XCTAssertEqual(TaskManagerTabSleepSummary(stacks: f.stacks, history: history).text, "Tab sleep now: 0 asleep, 1 falling asleep, 0 unloaded")
        XCTAssertTrue(TaskManagerTabState.fallingAsleep.explanation.contains("5 minutes after it was on screen"),
                      "the State cell says why the engine holds it")
        XCTAssertTrue(TaskManagerHelp.state(nil).contains("Falling asleep: "))
    }

    // MARK: 1. A sleep the engine holds

    func testASleepTheEngineHoldsCountsNothingUntilItFreezesThenCountsFromThere() throws {
        var f = fixture()
        var history = TaskManagerHistory()
        var time: TimeInterval = 50_000
        history.record(f.stacks, at: time, source: .window)
        for _ in 0 ..< 300 {  // 10 minutes at 4 % of a core
            f.addCPU(20, percent: 4, over: 2)
            time += 2
            history.record(f.stacks, at: time, source: .window)
        }
        let asked = time
        history.note(.fellAsleep, key: bread, cause: .sidebar, at: asked)
        // The engine holds the request for 5 minutes (shown just before): the page still runs.
        f.directory.tabs[2] = tab("Bread", "B", .fallingAsleep)
        for _ in 0 ..< 150 {
            f.addCPU(20, percent: 4, over: 2)
            time += 2
            history.record(f.stacks, at: time, source: .window)
        }
        var track = try XCTUnwrap(history[bread])
        var event = try XCTUnwrap(track.events.last)
        XCTAssertNil(event.frozenAt)
        XCTAssertNil(history.sleepEffect(of: event, in: track), "nothing of a sleep to count")
        XCTAssertNil(TaskManagerEventText.avoided(event, track: track, history: history, now: time), "no CPU avoided claimed")
        XCTAssertNil(TaskManagerInsights.asleep(track, in: history, now: time))
        XCTAssertTrue(try line(history, bread, at: time).hasPrefix("Asked to sleep at "))
        XCTAssertTrue(try line(history, bread, at: time).hasSuffix("from the sidebar · not frozen yet: the page still runs"))

        // Frozen at last: the sleep counts from here, and both times show.
        f.directory.tabs[2] = tab("Bread", "B", .sleeping)
        let froze = time + 2
        for _ in 0 ..< 301 {  // 10 minutes asleep
            time += 2
            history.record(f.stacks, at: time, source: .window)
        }
        track = try XCTUnwrap(history[bread])
        event = try XCTUnwrap(track.events.last)
        XCTAssertEqual(event.frozenAt, froze)
        let effect = try XCTUnwrap(history.sleepEffect(of: event, in: track))
        XCTAssertEqual(effect.since, froze)
        XCTAssertEqual(try XCTUnwrap(effect.cpuSince), 0, accuracy: 0.0001, "the 5 running minutes are not counted as asleep")
        XCTAssertEqual(try XCTUnwrap(effect.avoided(now: time)), 0.04 * (time - froze), accuracy: 0.05)
        let text = try line(history, bread, at: time)
        XCTAssertTrue(text.hasPrefix("Asleep since \(timeline(time).clock(froze)) from the sidebar (asked at \(timeline(time).clock(asked))) · 0 s CPU since"),
                      text)
        XCTAssertEqual(TaskManagerInsights.asleep(track, in: history, now: time)?.text, "Has slept for 10 min and used no CPU since.")
    }

    func testASleepThatEndsBeforeItFrozeSaysItNeverFroze() throws {
        var f = fixture()
        var history = TaskManagerHistory()
        history.record(f.stacks, at: 1000, source: .window)
        history.note(.fellAsleep, key: bread, cause: .taskManager, at: 1000)
        f.directory.tabs[2] = tab("Bread", "B", .fallingAsleep)
        history.record(f.stacks, at: 1010, source: .window)
        history.note(.woke, key: bread, cause: .shown, at: 1200)
        let text = try line(history, bread, at: 1200, event: 0)
        XCTAssertTrue(text.hasPrefix("Asked to sleep "), text)
        XCTAssertTrue(text.hasSuffix("from the Task Manager · it never froze"), text)
    }

    func testAPageThatFreezesAtOnceSleepsFromTheRequestAsBefore() throws {
        var f = fixture()
        var history = TaskManagerHistory()
        history.record(f.stacks, at: 1000, source: .window)
        history.note(.fellAsleep, key: bread, cause: .taskManager, at: 1000)
        f.directory.tabs[2] = tab("Bread", "B", .sleeping)
        history.record(f.stacks, at: 1001, source: .window)
        XCTAssertEqual(history[bread]?.events.last?.frozenAt, 1000)
        XCTAssertFalse(try line(history, bread, at: 1001).contains("asked at"))
    }

    // MARK: 2. Unload: late memory, a process that stays, the wording

    func testAnUnloadWhoseMemoryComesBackLateIsMeasuredAgainUpToThirtySeconds() throws {
        var f = fixture()
        var history = TaskManagerHistory()
        history.record(f.stacks, at: 1000, source: .window)
        history.note(.unloaded, key: mail, cause: .taskManager, at: 1000)
        f.directory.tabs[1] = tab("Mail", "A", .unloaded)
        f.set(10, memory: 160 * mb)  // 5 s on: the renderer has given back only 10 MB
        history.record(f.stacks, at: 1006, source: .window)
        XCTAssertEqual(history[mail]?.events.last?.effect, .freed(bytes: 10 * mb, approximate: true))
        XCTAssertEqual(history.freedThisSession.bytes, 10 * mb)

        f.set(10, memory: 50 * mb)  // 20 s on: the rest arrives
        history.record(f.stacks, at: 1020, source: .window)
        XCTAssertEqual(history[mail]?.events.last?.effect, .freed(bytes: 120 * mb, approximate: true), "the later, bigger drop")
        XCTAssertEqual(history.freedThisSession.bytes, 120 * mb, "the strip follows, once per unload")
        XCTAssertEqual(history.freedThisSession.count, 1)

        f.set(10, memory: 80 * mb)  // it grew back a little: the figure never shrinks
        history.record(f.stacks, at: 1025, source: .window)
        XCTAssertEqual(history[mail]?.events.last?.effect, .freed(bytes: 120 * mb, approximate: true))

        f.set(10, memory: 10 * mb)  // after the window: not counted
        history.record(f.stacks, at: 1031, source: .window)
        XCTAssertEqual(history[mail]?.events.last?.effect, .freed(bytes: 120 * mb, approximate: true))
        XCTAssertTrue(try line(history, mail, at: 1031).hasSuffix("from the Task Manager · freed ≈ 120 MB"))
        XCTAssertTrue(TaskManagerInsights.freedRule.contains("5 to 30 seconds"))
    }

    func testAnUnloadWhoseProcessStaysSaysSoPlainlyAndClaimsNothing() throws {
        var f = fixture()
        var history = TaskManagerHistory()
        history.record(f.stacks, at: 1000, source: .window)
        history.note(.unloaded, key: mail, cause: .taskManager, at: 1000)
        f.directory.tabs[1] = tab("Mail", "A", .unloaded)
        f.directory.unloadedTabs = [.init(id: "A", title: "Mail")]  // its own row, as the shell lists it
        history.record(f.stacks, at: 1006, source: .window)  // same 170 MB: the engine kept the emptied frame
        XCTAssertEqual(history[mail]?.events.last?.effect, .freed(bytes: 0, approximate: true))
        XCTAssertTrue(try line(history, mail, at: 1006)
            .hasSuffix("from the Task Manager · freed nothing yet: its process is still running (shared or kept by the engine)"))
        history.record(f.stacks, at: 1040, source: .window)
        XCTAssertTrue(try line(history, mail, at: 1040)
            .hasSuffix("from the Task Manager · freed nothing: its process is still running (shared or kept by the engine)"),
                      "measured to the end of the window: no \"yet\"")
        XCTAssertEqual(TaskManagerTabSleepSummary(stacks: f.stacks, history: history).text,
                       "Tab sleep now: 0 asleep, 1 unloaded · nothing freed by unloading this session", "never \"freed ≈ 0 B\"")

        // The process it left behind is Darni's helper now, and says whose it was.
        let darni = try XCTUnwrap(f.stacks.first { $0.kind == .browser })
        XCTAssertTrue(darni.members.contains { $0.pid == 10 && $0.task.title == "Renderer kept after unload: Mail" })
        XCTAssertNil(f.stacks.first { $0.title == "Tab: Mail" && !$0.members.isEmpty }, "no figures under the unloaded tab")
    }

    // MARK: 6. Darni's total falls when the GPU process gives a page's graphics back

    func testAnUnloadSaysHowMuchDarnisGPUProcessFellAndCountsItNowhereElse() throws {
        var f = fixture()
        var history = TaskManagerHistory()
        history.record(f.stacks, at: 1000, source: .window)
        let darniBefore = try XCTUnwrap(f.stacks.first { $0.kind == .browser }?.memoryFootprint)
        history.note(.unloaded, key: bread, cause: .taskManager, at: 1000)
        // The renderer stays with its emptied frame; the WebGL and decoded images go from the GPU process.
        f.directory.tabs[2] = tab("Bread", "B", .unloaded)
        f.set(20, memory: 110 * mb)
        f.set(2, memory: 600 * mb)
        history.record(f.stacks, at: 1006, source: .window)
        f.set(2, memory: 450 * mb)  // more of it, later
        history.record(f.stacks, at: 1018, source: .window)
        let event = try XCTUnwrap(history[bread]?.events.last)
        XCTAssertEqual(event.effect, .freed(bytes: 40 * mb, approximate: true), "the tab's own figure: its process's drop only")
        XCTAssertEqual(event.gpuDrop, 250 * mb)
        XCTAssertTrue(try line(history, bread, at: 1018)
            .hasSuffix("freed ≈ 40.0 MB; Darni's graphics process fell 250 MB at the same time"))
        XCTAssertEqual(history.freedThisSession.bytes, 40 * mb, "the strip counts the tab's figure only")

        // Darni's stack: the GPU's fall shows there; the kept renderer moves in (+110 MB), so its total is honest.
        let darniAfter = try XCTUnwrap(f.stacks.first { $0.kind == .browser }?.memoryFootprint)
        XCTAssertEqual(Int64(darniAfter) - Int64(darniBefore), Int64(110 * mb) - Int64(250 * mb))
        XCTAssertTrue(TaskManagerInsights.freedRule.contains("graphics process"))
    }

    func testASmallFallOfTheGPUProcessIsNotWorthAWord() throws {
        var f = fixture()
        var history = TaskManagerHistory()
        history.record(f.stacks, at: 1000, source: .window)
        history.note(.unloaded, key: mail, cause: .taskManager, at: 1000)
        f.processes.removeAll { $0.pid == 10 }
        f.directory.tabs[1] = nil
        f.directory.unloadedTabs = [.init(id: "A", title: "Mail")]
        f.set(2, memory: 697 * mb)
        history.record(f.stacks, at: 1006, source: .window)
        XCTAssertEqual(history[mail]?.events.last?.gpuDrop, 3 * mb)
        XCTAssertTrue(try line(history, mail, at: 1006).hasSuffix("from the Task Manager · freed 170 MB"))
    }

    // MARK: 3. The spare pages are Darni's

    func testTheSparePagesForPeekAndLittleDarniAreInDarnisStackNotInTabs() throws {
        var f = fixture()
        f.directory.tabs[5] = .spare("Peek")
        f.directory.tabs[6] = .spare("Little Darni")
        f.processes += [
            TaskManagerProcess(pid: 30, kind: .renderer, profileID: 1, tabIDs: [5], memoryFootprint: 13 * mb),
            TaskManagerProcess(pid: 31, kind: .renderer, profileID: 1, tabIDs: [6], memoryFootprint: 13 * mb,
                               details: .init(mainFrameTabIDs: [6])),
            TaskManagerProcess(pid: 32, kind: .renderer, memoryFootprint: 13 * mb, details: .init(isSpare: true)),
        ]
        let stacks = f.stacks
        let darni = try XCTUnwrap(stacks.first { $0.kind == .browser })
        XCTAssertEqual(Set(darni.members.map(\.task.title)).intersection(["Spare page: Peek", "Spare page: Little Darni", "Spare renderer"]),
                       ["Spare page: Peek", "Spare page: Little Darni", "Spare renderer"])
        XCTAssertEqual(stacks.filter { $0.kind == .tab }.map(\.title).sorted(), ["Tab: Bread", "Tab: Mail"], "no \"Tab: New Tab\"")
        let tabRows = TaskManagerRows.rows(stacks, filter: .tabs)
        XCTAssertFalse(tabRows.contains { $0.title.contains("Peek") || $0.title.contains("New Tab") })
        XCTAssertTrue(tabRows.allSatisfy { $0.sleep != nil }, "every row in Tabs has a State")
        XCTAssertEqual(darni.memoryFootprint, (280 + 700 + 39) * mb, "counted once, in Darni's total")
    }

    // MARK: 4. Map labels only where they fit

    /// 6 pt a character: a stand-in for the 10 pt system font.
    private func measure(_ text: String) -> CGFloat { CGFloat(text.count) * 6 }

    func testAMapLabelIsTheFullestThatFitsAndNoneWhenNothingFits() {
        let line: CGFloat = 13
        let full = "Frame · captcha.example 33.7 MB", short = "Frame · captcha.example"
        // Wide enough for the figure too.
        XCTAssertEqual(TaskManagerTreemap.label([full, short], in: CGRect(x: 0, y: 0, width: 220, height: 40), lineHeight: line, measure: measure), full)
        // Room for the name alone.
        XCTAssertEqual(TaskManagerTreemap.label([full, short], in: CGRect(x: 0, y: 0, width: 150, height: 40), lineHeight: line, measure: measure), short)
        // Too narrow or too low: no label at all.
        XCTAssertNil(TaskManagerTreemap.label([full, short], in: CGRect(x: 0, y: 0, width: 100, height: 40), lineHeight: line, measure: measure))
        XCTAssertNil(TaskManagerTreemap.label([full, short], in: CGRect(x: 0, y: 0, width: 400, height: 20), lineHeight: line, measure: measure))
    }

    func testLabelsOnATreemapStayInsideTheirOwnTilesAndNeverOverlap() {
        // A news page with two small frames and Darni's helpers, in tiles of several sizes.
        let items: [TaskManagerTreemap.Item] = [
            .init(id: "Page 110.0 MB", value: 110), .init(id: "Frame · captcha.example 33.7 MB", value: 33.7),
            .init(id: "Frame · pay.example 30.6 MB", value: 30.6), .init(id: "Utility: Network Service 24.1 MB", value: 24.1),
            .init(id: "Spare page: Peek 13.6 MB", value: 13.6), .init(id: "Frame · tiny.example 1.0 MB", value: 1),
        ]
        for size in [CGSize(width: 260, height: 330), CGSize(width: 520, height: 300), CGSize(width: 140, height: 120), CGSize(width: 900, height: 700)] {
            let tiles = TaskManagerTreemap.layout(items, in: CGRect(origin: .zero, size: size))
            var drawn: [(id: String, rect: CGRect)] = []
            for tile in tiles {
                let name = tile.id, short = String(tile.id.split(separator: " ").dropLast(2).joined(separator: " "))
                guard let label = TaskManagerTreemap.label([name, short], in: tile.rect, lineHeight: 13, measure: measure) else { continue }
                let rect = TaskManagerTreemap.labelRect(label, in: tile.rect, lineHeight: 13, measure: measure)
                XCTAssertTrue(tile.rect.contains(rect), "\(label) in its tile at \(size)")
                drawn.append((tile.id, rect))
            }
            for a in drawn {
                for b in drawn where a.id != b.id { XCTAssertFalse(a.rect.intersects(b.rect), "\(a.id) and \(b.id) at \(size)") }
                for tile in tiles where tile.id != a.id { XCTAssertFalse(tile.rect.intersects(a.rect.insetBy(dx: 0.01, dy: 0.01)), "\(a.id) over \(tile.id)") }
            }
            if size.width >= 900 { XCTAssertEqual(drawn.count, items.count - 1, "big enough: all but the 1 MB sliver are labelled") }
        }
    }
}
