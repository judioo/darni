import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The window's total (`TaskManagerController.memoryTotal`, owner 2026-12-22):
/// none before the first reading, then one figure for every view, which
/// follows the filter, the search and the view.
@MainActor
final class TaskManagerTotalControllerTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private let mb: UInt64 = 1 << 20

    override func setUp() async throws {
        suite = "rearc-task-manager-total-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        ScratchDefaults.remove(named: suite, from: defaults)
    }

    private func reading() -> TaskManagerSample {
        let directory = TaskManagerDirectory(tabs: [
            1: .init(title: "Mail", sleep: .init(state: .active, idle: 60), sidebarID: "M"),
            2: .init(title: "News", sleep: .init(state: .active, idle: 60), sidebarID: "N"),
        ])
        return TaskManagerSample(processes: [
            TaskManagerProcess(pid: 100, kind: .browser, memoryFootprint: 300 * mb),
            TaskManagerProcess(pid: 200, kind: .gpu, memoryFootprint: 100 * mb),
            TaskManagerProcess(pid: 300, kind: .renderer, tabIDs: [1], memoryFootprint: 250 * mb,
                               details: .init(mainFrameTabIDs: [1], site: "https://mail.example")),
            TaskManagerProcess(pid: 310, kind: .renderer, tabIDs: [1, 2], memoryFootprint: 50 * mb,
                               details: .init(subframeTabIDs: [1, 2], site: "https://ads.example")),
            TaskManagerProcess(pid: 320, kind: .renderer, tabIDs: [2], memoryFootprint: 324 * mb,
                               details: .init(mainFrameTabIDs: [2], site: "https://news.example")),
        ], directory: directory)
    }

    func testNoTotalBeforeTheFirstReading() {
        let controller = TaskManagerController(source: FakeTaskManagerSource(), defaults: defaults)
        XCTAssertNil(controller.memoryTotal, "no figure until the processes are read: no “Total 0 B”")
        controller.apply(reading(), at: 10)
        let total = controller.memoryTotal
        XCTAssertEqual(total?.all, 1024 * mb)
        XCTAssertEqual(total?.text, "Total 1.0 GB")
    }

    func testOneTotalInEveryViewThatFollowsTheFilterAndTheSearch() {
        let controller = TaskManagerController(source: FakeTaskManagerSource(), defaults: defaults)
        controller.apply(reading(), at: 10)
        for mode in TaskManagerViewMode.allCases {
            controller.viewMode = mode
            XCTAssertEqual(controller.memoryTotal?.text, "Total 1.0 GB", "\(mode)")
        }
        controller.viewMode = .list
        controller.filter = .tabs
        XCTAssertEqual(controller.memoryTotal?.text, "624 MB of 1.0 GB")
        controller.search = "news"
        XCTAssertEqual(controller.memoryTotal?.text, "349 MB of 1.0 GB")
        controller.search = ""
        controller.filter = .subframes
        XCTAssertEqual(controller.memoryTotal?.shown, 50 * mb, "the List: the frame's process, once")
        controller.viewMode = .memoryMap
        XCTAssertEqual(controller.memoryTotal?.shown, 624 * mb, "the map: the tabs with frames")
        XCTAssertEqual(controller.memoryTotal?.shown,
                       controller.visibleStacks.compactMap(\.memoryFootprint).reduce(0, +), "what the map's tiles add up to")
    }

    /// At the window's minimum width the toolbar is no wider than the window. Wider, it widened
    /// the whole layout, which the window then cut on both sides: the bottom bar's total and End
    /// task were off screen (found in the total's snapshots, 2026-12-22).
    func testTheToolbarFitsTheWindowAtEveryWidth() {
        let controller = TaskManagerController(source: FakeTaskManagerSource(), defaults: defaults)
        controller.apply(reading(), at: 10)
        let hosting = NSHostingController(rootView: TaskManagerToolbar(controller: controller))
        for search in ["", "a search long enough to fill the field"] {
            controller.search = search
            for width in [TaskManagerMetrics.minimumSize.width, 700, TaskManagerMetrics.windowSize.width] {
                let size = hosting.sizeThatFits(in: NSSize(width: width, height: 100))
                XCTAssertLessThanOrEqual(size.width, width, "the toolbar at \(width) pt, search “\(search)”")
            }
        }
    }
}
