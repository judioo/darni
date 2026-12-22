import XCTest
@testable import SidebarModel

/// The Task Manager's one total (owner, 2026-12-22: the List's top row,
/// "Darni ≈ 1.7 GB", is only Darni's own processes and was read as the
/// whole): all of Darni, each process once, and what a filter or a search
/// leaves of it ("840 MB of 1.5 GB"). Sites and titles are invented.
final class TaskManagerTotalTests: XCTestCase {
    private let mb: UInt64 = 1 << 20

    /// Darni's own three processes (632 MB); a feed (500 MB) with an ad frame
    /// whose process the mail tab's frame shares (40 MB); mail and calendar,
    /// two tabs of one site in one renderer (300 MB), which also still holds
    /// an unloaded tab's emptied frame; an extension (96 MB); an unloaded tab
    /// and a tab not loaded since launch, with no process. 1,568 MB in all.
    private func fixture() -> (groups: [TaskManagerGroup], stacks: [TaskManagerStack]) {
        var directory = TaskManagerDirectory()
        func tab(_ title: String, _ sidebar: String, _ state: TaskManagerTabState = .active) -> TaskManagerDirectory.Tab {
            .init(title: title, sleep: .init(state: state, idle: 60), sidebarID: sidebar, pageURL: "https://\(sidebar.lowercased()).example/")
        }
        directory.tabs = [1: tab("Feed", "F"), 2: tab("Inbox – Mail", "M"), 3: tab("Calendar", "C"), 4: tab("Docs", "K", .unloaded)]
        directory.unloadedTabs = [
            TaskManagerUnloadedTab(id: "K", title: "Docs", idle: 1800, wasUnloaded: true),
            TaskManagerUnloadedTab(id: "R", title: "Recipes", idle: 3 * 86_400, wasUnloaded: false),
        ]
        let processes = [
            TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 400 * mb),
            TaskManagerProcess(pid: 2, kind: .gpu, memoryFootprint: 160 * mb),
            TaskManagerProcess(pid: 3, kind: .utility, name: "network.mojom.NetworkService", memoryFootprint: 72 * mb),
            TaskManagerProcess(pid: 10, kind: .renderer, tabIDs: [1], memoryFootprint: 500 * mb,
                               details: .init(mainFrameTabIDs: [1], site: "https://feed.example")),
            TaskManagerProcess(pid: 11, kind: .renderer, tabIDs: [1, 2], memoryFootprint: 40 * mb,
                               details: .init(subframeTabIDs: [1, 2], site: "https://ads.example")),
            TaskManagerProcess(pid: 20, kind: .renderer, tabIDs: [2, 3, 4], memoryFootprint: 300 * mb,
                               details: .init(mainFrameTabIDs: [2, 3, 4], site: "https://mail.example")),
            TaskManagerProcess(pid: 70, kind: .renderer, isExtension: true, memoryFootprint: 96 * mb,
                               details: .init(extensionID: "abc", extensionName: "Keeper")),
        ]
        let groups = TaskManagerRows.groups(processes: processes, directory: directory)
        return (groups, TaskManagerRows.stacks(groups, directory: directory))
    }

    private func total(_ filter: TaskManagerFilter = .all, search: String = "", view: TaskManagerViewMode = .list) -> TaskManagerMemoryTotal {
        let (groups, stacks) = fixture()
        return .make(groups: groups, stacks: stacks, filter: filter, search: search, view: view)
    }

    // MARK: All of Darni

    func testUnfilteredTheTotalIsEveryProcessOnce() {
        let (groups, stacks) = fixture()
        XCTAssertEqual(Set(stacks.map(\.kind)), [.browser, .tab, .browserExtension, .notLoaded], "the fixture has every kind of stack but a closed tab's")
        for view in TaskManagerViewMode.allCases {
            let total = TaskManagerMemoryTotal.make(groups: groups, stacks: stacks, filter: .all, search: "", view: view)
            XCTAssertEqual(total.all, 1568 * mb, "\(view)")
            XCTAssertNil(total.shown, "nothing narrows the \(view): no shown part")
            XCTAssertEqual(total.text, "Total 1.5 GB")
            XCTAssertEqual(total.accessibilityLabel, "Total memory: 1.5 GB")
        }
        // The owner's misreading: Darni's own row is a part of it, not the whole.
        let darni = stacks.first { $0.kind == .browser }?.memoryFootprint
        XCTAssertEqual(darni, 632 * mb)
    }

    func testTheTotalAgreesWithTheUnfilteredRows() {
        let (groups, stacks) = fixture()
        let rows = TaskManagerRows.rows(stacks).filter { $0.level == 0 }
        let sum = rows.compactMap(\.memoryFootprint).reduce(0, +)
        let total = TaskManagerMemoryTotal.make(groups: groups, stacks: stacks, filter: .all, search: "", view: .list)
        XCTAssertEqual(sum, total.all, "the List's top-level rows add up to the total")
        // Every process is under some stack: none is left out of the rows.
        XCTAssertEqual(Set(stacks.flatMap(\.pids)), Set(groups.map(\.pid)))
    }

    func testASharedProcessCountsOnce() {
        let (groups, stacks) = fixture()
        // The mail renderer works for two tabs, the ad frame's for two: each is under two stacks.
        XCTAssertEqual(stacks.filter { $0.pids.contains(20) }.count, 2)
        XCTAssertEqual(stacks.filter { $0.pids.contains(11) }.count, 2)
        let processSum = groups.reduce(0) { $0 + $1.memoryFootprint }
        XCTAssertEqual(total().all, processSum)
        let wholePerStack = stacks.flatMap(\.members).reduce(0) { $0 + $1.memoryFootprint }
        XCTAssertEqual(wholePerStack, processSum + 300 * mb + 40 * mb, "added per stack, the shared ones would count twice")
        // Under Subframes the ad frame's process is a row under each tab: counted once all the same.
        XCTAssertEqual(TaskManagerRows.rows(stacks, filter: .subframes).count, 2)
        XCTAssertEqual(total(.subframes).shown, 40 * mb)
    }

    func testUnloadedTabsAreLeftOut() {
        let (groups, stacks) = fixture()
        let unloaded = stacks.filter { $0.sleep?.state == .unloaded || $0.kind == .notLoaded }
        XCTAssertFalse(unloaded.isEmpty, "the fixture lists the unloaded tab and the not-loaded fold")
        XCTAssertTrue(unloaded.allSatisfy { $0.memoryFootprint == nil })
        // The same reading without them: the same total.
        var directory = TaskManagerDirectory()
        directory.tabs = [1: .init(title: "Feed", sleep: .init(state: .active, idle: 60), sidebarID: "F"),
                          2: .init(title: "Inbox – Mail", sleep: .init(state: .active, idle: 60), sidebarID: "M"),
                          3: .init(title: "Calendar", sleep: .init(state: .active, idle: 60), sidebarID: "C")]
        let without = TaskManagerRows.stacks(groups, directory: directory)
        XCTAssertEqual(TaskManagerMemoryTotal.make(groups: groups, stacks: without, filter: .all, search: "", view: .list).all, total().all)
        // Searching for the unloaded tab shows a row with no memory: 0 of the total.
        let docs = total(search: "Docs")
        XCTAssertEqual(docs.shown, 0)
        XCTAssertEqual(docs.text, "0 B of 1.5 GB")
        XCTAssertEqual(total(.tabs).shown, total(.tabs, view: .memoryMap).shown, "no ghost tile counts in the map")
    }

    // MARK: Narrowed: what is shown of it

    func testEachFilterSaysWhatItShowsOfTheTotal() {
        // Feed 500 + its share of the ad frame 20; mail 150 + 20; calendar 150.
        let tabs = total(.tabs)
        XCTAssertEqual(tabs.all, 1568 * mb, "the full total stays")
        XCTAssertEqual(tabs.shown, 840 * mb)
        XCTAssertEqual(tabs.text, "840 MB of 1.5 GB")
        XCTAssertEqual(tabs.accessibilityLabel, "Shown: 840 MB of 1.5 GB total memory")
        XCTAssertEqual(total(.extensions).shown, 96 * mb)
        XCTAssertEqual(total(.browser).shown, 632 * mb)
        XCTAssertEqual(total(.browser, view: .memoryMap).shown, 632 * mb)
        XCTAssertEqual(total(.subframes).shown, 40 * mb, "the List lists the frames' processes")
        XCTAssertEqual(total(.subframes).text, "40.0 MB of 1.5 GB")
        // The heat grid and the map show the tabs that have frames, whole.
        XCTAssertEqual(total(.subframes, view: .memoryMap).shown, 690 * mb)
        XCTAssertEqual(total(.subframes, view: .heatGrid).shown, 690 * mb)
        for filter in TaskManagerFilter.allCases where filter != .all {
            XCTAssertTrue(total(filter).help.contains("filter"), "\(filter): the tooltip says the figure is a part")
        }
    }

    func testASearchSaysWhatItShowsOfTheTotal() {
        let inbox = total(search: "inbox")
        XCTAssertEqual(inbox.shown, 170 * mb)
        XCTAssertEqual(inbox.text, "170 MB of 1.5 GB")
        XCTAssertEqual(total(search: "inbox", view: .memoryMap).shown, 170 * mb)
        // "mail" also finds the calendar, whose page shares the mail site's process.
        XCTAssertEqual(total(search: "mail").shown, 320 * mb)
        // A process's title finds its stacks: the ad frame is in two.
        XCTAssertEqual(total(search: "ads.example").shown, 690 * mb)
        XCTAssertEqual(total(.tabs, search: "calendar").shown, 150 * mb)
        XCTAssertEqual(total(search: "nothing like it").shown, 0)
        // Spaces alone narrow nothing.
        XCTAssertNil(total(search: "   ").shown)
        XCTAssertEqual(total(search: "   ").text, "Total 1.5 GB")
    }

    func testTheTooltipSaysWhatIsCountedAndHowFairItIs() {
        let help = total().help
        for words in ["app", "GPU", "tabs", "extensions", "once", "Unloaded", "Activity Monitor", "close"] {
            XCTAssertTrue(help.contains(words), "\(words) in “\(help)”")
        }
        XCTAssertFalse(help.contains("filter"), "nothing is narrowed")
    }

    // MARK: No data yet, and the cost

    func testNoProcessesNoTotal() {
        let total = TaskManagerMemoryTotal.make(groups: [], stacks: [], filter: .tabs, search: "x", view: .list)
        XCTAssertEqual(total.all, 0)
        XCTAssertEqual(total.shown, 0)
    }

    /// Once a second while the window is open: a few hundred stacks cost well under a millisecond in a release build.
    func testItIsCheapAtEachReading() {
        var directory = TaskManagerDirectory()
        var processes = [TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 400 * mb)]
        for index in 0 ..< 150 {
            let tabs = [UInt64(index * 2 + 1), UInt64(index * 2 + 2)]
            processes.append(TaskManagerProcess(pid: Int32(100 + index), kind: .renderer, tabIDs: tabs, memoryFootprint: 200 * mb,
                                                details: .init(mainFrameTabIDs: tabs, site: "https://site\(index).example")))
            for tab in tabs { directory.tabs[tab] = .init(title: "Tab \(tab)", sleep: .init(state: .active, idle: 60), sidebarID: "T\(tab)") }
        }
        let groups = TaskManagerRows.groups(processes: processes, directory: directory)
        let stacks = TaskManagerRows.stacks(groups, directory: directory)
        XCTAssertEqual(stacks.count, 301)
        var times: [Double] = []
        for round in 0 ..< 40 {
            let filter: TaskManagerFilter = round % 2 == 0 ? .all : .tabs
            let start = DispatchTime.now().uptimeNanoseconds
            let total = TaskManagerMemoryTotal.make(groups: groups, stacks: stacks, filter: filter, search: round % 4 == 1 ? "Tab 1" : "",
                                                    view: round % 3 == 0 ? .memoryMap : .list)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            XCTAssertEqual(total.all, 400 * mb + 150 * 200 * mb)
        }
        let median = times.sorted()[times.count / 2]
        print(String(format: "TM-TOTAL make: median %.3f ms, max %.3f ms (301 stacks)", median, times.max()!))
        XCTAssertLessThan(median, 20, "debug build, generous")
    }
}
