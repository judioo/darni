import XCTest
@testable import SidebarModel

/// The Task Manager's Tabs filter never lists a page with no State (pre-flight
/// of 2026-11-28: a Peek, a Little Darni window and pages nothing held any
/// more were "Tab: <title>" with an empty State). A tab of a space has tab
/// sleep's State; a page the person uses in another role is In use; a spare
/// page and a page nothing of Darni's holds are Darni's own. Titles are invented.
final class TaskManagerEveryPageStateTests: XCTestCase {
    private let mb: UInt64 = 1 << 20

    private func stacks(_ processes: [TaskManagerProcess], _ directory: TaskManagerDirectory) -> [TaskManagerStack] {
        TaskManagerRows.stacks(TaskManagerRows.groups(processes: processes, directory: directory), directory: directory)
    }

    private func renderer(_ pid: Int32, tab: UInt64) -> TaskManagerProcess {
        TaskManagerProcess(pid: pid, kind: .renderer, profileID: 1, tabIDs: [tab], memoryFootprint: 40 * mb,
                           details: .init(mainFrameTabIDs: [tab], site: "https://site\(tab).example"))
    }

    /// Darni (1), a tab of a space (tab 1), a Peek (2), a Little Darni window (3), a private
    /// window's page (4), Developer Tools (5), an extension's side panel (6), the Peek spare (7)
    /// and a page nothing holds any more (8), each in a renderer of its own.
    private func everyKindOfPage() -> (processes: [TaskManagerProcess], directory: TaskManagerDirectory) {
        var directory = TaskManagerDirectory()
        directory.tabs = [
            1: .live(title: "Mail", holder: .sidebarTab(TaskManagerTabSleep(state: .active, isOnScreen: true)), sidebarID: "A"),
            2: .live(title: "Wikipedia", holder: .page(.peek), sidebarID: "P"),
            3: .live(title: "Weather", holder: .page(.littleDarni), sidebarID: "L"),
            4: .live(title: "Bank", holder: .page(.privateWindow), isPrivate: true, sidebarID: "X"),
            5: .live(title: "Developer Tools", holder: .page(.devTools)),
            6: .live(title: "Notes panel", holder: .page(.extensionPage), sidebarID: "S"),
            7: .live(title: "New Tab", holder: .spare("Peek")),
            8: .live(title: "Closed page", holder: nil, sidebarID: "Z"),
        ]
        let processes = [TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 200 * mb)]
            + (1...8).map { renderer(Int32(10 + $0), tab: UInt64($0)) }
        return (processes, directory)
    }

    // MARK: The rule

    func testEveryRowOfTabsHasAState() {
        let (processes, directory) = everyKindOfPage()
        let rows = TaskManagerRows.rows(stacks(processes, directory), filter: .tabs)
        let topRows = rows.filter { $0.level == 0 && $0.stackID != TaskManagerRows.notLoadedStackID }
        XCTAssertEqual(topRows.filter { $0.sleep == nil }.map(\.title), [], "a page with no State in Tabs")
        XCTAssertEqual(topRows.map(\.title), [
            "Tab: Mail", "Peek: Wikipedia", "Little Darni: Weather", "Private tab: Bank", "Tab: Developer Tools",
            "Extension page: Notes panel",
        ])
    }

    func testAPeekALittleDarniWindowAndTheOtherOpenPagesAreInUseAndSayWhyTheyNeverSleep() throws {
        let (processes, directory) = everyKindOfPage()
        let rows = TaskManagerRows.rows(stacks(processes, directory), filter: .tabs)
        func row(_ title: String) throws -> TaskManagerRow { try XCTUnwrap(rows.first { $0.title == title }, title) }
        for (title, page) in [("Peek: Wikipedia", TaskManagerPage.peek), ("Little Darni: Weather", .littleDarni),
                              ("Private tab: Bank", .privateWindow), ("Tab: Developer Tools", .devTools),
                              ("Extension page: Notes panel", .extensionPage)] {
            let row = try row(title)
            XCTAssertEqual(row.sleep?.state, .inUse(page), title)
            XCTAssertEqual(row.text(for: .state), "In use", title)
            XCTAssertTrue(row.sleep?.state.explanation.contains("Tab sleep doesn't put") == true, title)
            XCTAssertFalse(row.isUnloaded, title)
            XCTAssertEqual(row.text(for: .idle), "–", "\(title): no idle time is known for it")
        }
        XCTAssertEqual(try row("Peek: Wikipedia").sleep?.state.explanation,
                       "A Peek: runs while it's open and closes with it. Tab sleep doesn't put it to sleep.")
        XCTAssertEqual(try row("Little Darni: Weather").sleep?.state.explanation,
                       "A Little Darni window: runs while the window is open. Tab sleep doesn't put it to sleep.")
        // The tab of a space keeps tab sleep's own State.
        XCTAssertEqual(try row("Tab: Mail").text(for: .state), "Active")
    }

    func testAPageNothingHoldsAndASparePageAreDarnisOwn() throws {
        let (processes, directory) = everyKindOfPage()
        let all = stacks(processes, directory)
        let darni = try XCTUnwrap(all.first { $0.kind == .browser })
        XCTAssertTrue(darni.members.contains { $0.pid == 18 && $0.task.title == "Leftover page: Closed page" })
        XCTAssertTrue(darni.members.contains { $0.pid == 17 && $0.task.title == "Spare page: Peek" })
        XCTAssertFalse(all.contains { $0.kind == .tab && ($0.title.contains("Closed page") || $0.title.contains("New Tab")) })
        // Counted once, in Darni's total.
        XCTAssertEqual(darni.memoryFootprint, (200 + 40 + 40) * mb)
        XCTAssertFalse(directory.tabs[8]!.hasPage)
        XCTAssertTrue(directory.tabs[8]!.isLeftover)
    }

    /// Security TP-01: a private window's page can outlive its window for a
    /// moment (or while an unload handler holds it). Darni's stack is not
    /// private, so the leftover is never named by the page's title, nor is a
    /// private tab's renderer kept after an unload, and Copy figures on
    /// Darni's card carries no private title.
    func testAPrivatePageLeftInDarnisStackIsNeverNamedByItsTitle() throws {
        var directory = TaskManagerDirectory()
        directory.tabs = [
            1: .live(title: "Secret Bank", holder: nil, isPrivate: true, sidebarID: "X"),
            2: .live(title: "Public News", holder: nil, sidebarID: "Y"),
        ]
        let processes = [TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 200 * mb),
                         renderer(11, tab: 1), renderer(12, tab: 2)]
        let darni = try XCTUnwrap(stacks(processes, directory).first { $0.kind == .browser })
        XCTAssertTrue(darni.members.contains { $0.pid == 11 && $0.task.title == "Leftover page: Private tab" })
        XCTAssertTrue(darni.members.contains { $0.pid == 12 && $0.task.title == "Leftover page: Public News" })
        let figures = TaskManagerFigures.text(
            stack: darni, history: TaskManagerHistory(),
            timeline: TaskManagerTimeline(now: 1000, wallNow: Date(timeIntervalSinceReferenceDate: 800_001_000)))
        XCTAssertFalse(figures.contains("Secret Bank"), figures)

        var unloaded = TaskManagerDirectory()
        unloaded.tabs = [3: .live(title: "Secret Mail", holder: .sidebarTab(TaskManagerTabSleep(state: .unloaded)), isPrivate: true)]
        let kept = TaskManagerProcess(pid: 13, kind: .renderer, tabIDs: [3])
        XCTAssertEqual(TaskManagerRows.helperRendererTitle(kept, directory: unloaded), "Renderer kept after unload: Private tab")
    }

    func testALeftoverInATabsRendererIsLeftOutAndTheTabIsUntouched() throws {
        // Two pages of one site share a renderer: the tab's and one nothing holds any more.
        var directory = TaskManagerDirectory()
        directory.tabs = [
            1: .live(title: "Mail", holder: .sidebarTab(TaskManagerTabSleep(state: .active, isOnScreen: true)), sidebarID: "A"),
            2: .live(title: "Mail (closed)", holder: nil, sidebarID: "Z"),
        ]
        let processes = [
            TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 200 * mb),
            TaskManagerProcess(pid: 10, kind: .renderer, profileID: 1, tabIDs: [1, 2], memoryFootprint: 90 * mb,
                               details: .init(mainFrameTabIDs: [1, 2], site: "https://mail.example")),
        ]
        let all = stacks(processes, directory)
        let tabs = all.filter { $0.kind == .tab }
        XCTAssertEqual(tabs.map(\.title), ["Tab: Mail"])
        XCTAssertEqual(tabs.first?.members.first?.sharedBy, 1, "the leftover takes no share of the tab's process")
        XCTAssertEqual(tabs.first?.memoryFootprint, 90 * mb)
    }

    // MARK: Where a page's entry comes from

    func testALivePageIsListedByWhatHoldsIt() {
        let sleep = TaskManagerTabSleep(state: .sleeping, idle: 3600)
        let tab = TaskManagerDirectory.Tab.live(title: "Mail", holder: .sidebarTab(sleep), sidebarID: "A", pageURL: "https://mail.example/")
        XCTAssertEqual(tab.sleep, sleep)
        XCTAssertEqual(tab.label, "Tab")
        XCTAssertNil(tab.page)
        XCTAssertTrue(tab.hasPage)
        XCTAssertEqual(tab.pageURL, "https://mail.example/")

        let peek = TaskManagerDirectory.Tab.live(title: "Wikipedia", holder: .page(.peek))
        XCTAssertEqual(peek.sleep?.state, .inUse(.peek))
        XCTAssertEqual(peek.label, "Peek")
        XCTAssertTrue(peek.hasPage)

        XCTAssertEqual(TaskManagerDirectory.Tab.live(title: "New Tab", holder: .spare("Little Darni")), .spare("Little Darni"))

        let leftover = TaskManagerDirectory.Tab.live(title: "Gone", holder: nil)
        XCTAssertNil(leftover.sleep)
        XCTAssertTrue(leftover.isLeftover)
        XCTAssertFalse(leftover.hasPage)

        // A private window's page keeps its old title, now with a State.
        let bank = TaskManagerDirectory.Tab.live(title: "Bank", holder: .page(.privateWindow), isPrivate: true)
        XCTAssertEqual(bank.label, "Private tab")
        XCTAssertEqual(bank.sleep?.state, .inUse(.privateWindow))
        // A private page held by nothing still says it is private.
        XCTAssertEqual(TaskManagerDirectory.Tab.live(title: "Bank", holder: nil, isPrivate: true).label, "Private tab")
    }

    // MARK: In use elsewhere

    func testInUseCountsAsAwakeAndNeverAsAsleepOrUnloaded() {
        let state = TaskManagerTabState.inUse(.littleDarni)
        XCTAssertFalse(state.isAsleep)
        XCTAssertEqual(TaskManagerHistoryCell.State(state), .awake)
        XCTAssertEqual(state.rank, TaskManagerTabState.active.rank, "sorts with the pages that run")
        let stack = TaskManagerStack(id: "tab/3", kind: .tab, title: "Little Darni: Weather", name: "Weather", icon: .tab(3), profile: "",
                                     members: [], sleep: TaskManagerTabSleep(state: state), tab: .engine(3))
        let summary = TaskManagerTabSleepSummary(stacks: [stack], history: TaskManagerHistory())
        XCTAssertEqual(summary.asleep + summary.fallingAsleep + summary.unloaded, 0)
    }

    func testTheStateColumnsHelpSaysWhatInUseMeans() {
        let help = TaskManagerHelp.state(nil)
        XCTAssertTrue(help.contains("In use: a Peek, a Little Darni window, a private window's page, Developer Tools or an extension's popup or side panel."))
        XCTAssertTrue(help.contains("tab sleep doesn't put them to sleep"))
    }
}
