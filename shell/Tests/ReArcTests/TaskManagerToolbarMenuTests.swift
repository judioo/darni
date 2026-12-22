import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The Task Manager's narrow toolbar (a window too narrow for the segmented
/// filter and view): Show and View are Darni pop-ups, never stock ones
/// (owner rule: every menu looks like Darni; consistency's should e6f3e5969).
/// Nothing is ever on screen (`DarniMenuTesting`).
@MainActor
final class TaskManagerToolbarMenuTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "rearc-task-manager-toolbar-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        ScratchDefaults.remove(named: suite, from: defaults)
    }

    private func makeController() -> TaskManagerController {
        let controller = TaskManagerController(source: FakeTaskManagerSource(), defaults: defaults)
        controller.apply(TaskManagerSample(processes: [TaskManagerProcess(pid: 1, kind: .browser, memoryFootprint: 300 << 20)]), at: 10)
        return controller
    }

    /// The toolbar at the window's minimum width, and its two pop-ups as VoiceOver finds them.
    private func narrowToolbar(_ controller: TaskManagerController, dark: Bool = false) throws -> (host: NSView, show: AnyObject, view: AnyObject) {
        let host = DarniMenuTesting.mount(TaskManagerToolbar(controller: controller),
                                          size: NSSize(width: TaskManagerMetrics.minimumSize.width, height: 60), dark: dark, test: self)
        // Checked before any press: a stock pop-up pressed here would open AppKit's own menu.
        XCTAssertEqual(DarniMenuTesting.menuHosts(in: host).count, 2, "Show and View are Darni pop-ups")
        guard DarniMenuTesting.menuHosts(in: host).count == 2 else { throw NoDarniPopUps() }
        func popUp(_ label: String) throws -> AnyObject {
            try XCTUnwrap(AccessibilityTree.elements(labelled: label, in: host, maxDepth: 30).first {
                DarniMenuTesting.value(of: $0).map { !$0.isEmpty } ?? false
            }, "the \(label) pop-up, with the choice in effect as its value")
        }
        return (host, try popUp("Show"), try popUp("View"))
    }

    // MARK: No stock pop-up

    func testTheNarrowRowUsesDarniPopUpsAndTheWideRowIsUnchanged() throws {
        let window = try DarniMenuTesting.code("ReArc/TaskManager/TaskManagerWindow.swift")
        let start = try XCTUnwrap(window.range(of: "private var compactPickers"), "the narrow row's pickers")
        let end = try XCTUnwrap(window.range(of: "private var widePickers", range: start.upperBound ..< window.endIndex))
        let compact = String(window[start.lowerBound ..< end.lowerBound])
        XCTAssertEqual(DarniMenuTesting.stockMenus(in: compact), [], "no stock menu or picker in the narrow row")
        XCTAssertEqual(compact.components(separatedBy: "SettingsPopUp(").count - 1, 2, "Show and View, each a SettingsPopUp (a DarniPopUpButton)")
        let wide = String(window[end.lowerBound...])
        XCTAssertTrue(wide.contains(".pickerStyle(.segmented)"), "the wide row keeps its segmented controls")
        XCTAssertFalse(window.contains(".pickerStyle(.menu)"))
    }

    // MARK: VoiceOver, the pointer and the keyboard

    func testVoiceOverReadsEachPopUpsLabelAndTheChoiceInEffect() throws {
        let controller = makeController()
        controller.filter = .extensions
        controller.viewMode = .memoryMap
        let (_, show, view) = try narrowToolbar(controller)
        XCTAssertEqual(DarniMenuTesting.value(of: show), "Extensions")
        XCTAssertEqual(DarniMenuTesting.value(of: view), "Memory map")
    }

    func testAPressOpensShowOnTheFilterInEffectAndTheKeysChooseAnother() throws {
        let controller = makeController()
        let (host, show, _) = try narrowToolbar(controller)
        XCTAssertNil(DarniMenuPresenter.shared.state)
        XCTAssertTrue((show.accessibilityPerformPress?() as Bool?) ?? false, "a click, Space and VoiceOver's press are the button's press")
        DarniMenuTesting.settle(host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state, "the press opened a Darni menu")
        let panel = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        XCTAssertEqual(menu.label, "Show")
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), TaskManagerFilter.allCases.map(\.title))
        XCTAssertEqual(menu.items.filter(\.isChecked).map(\.title), ["All"])
        XCTAssertEqual(menu.highlighted, 0, "it opens on the filter in effect")
        typealias T = DarniMenuTesting
        panel.sendEvent(T.key(T.down, in: panel))
        panel.sendEvent(T.key(T.returnKey, "\r", in: panel))
        XCTAssertEqual(controller.filter, .tabs, "↓ and Return chose Tabs")
        XCTAssertNil(DarniMenuPresenter.shared.state, "and closed the menu")
        DarniMenuTesting.settle(host)
        let (_, after, _) = try narrowToolbar(controller)
        XCTAssertEqual(DarniMenuTesting.value(of: after), "Tabs", "the pop-up shows the new filter")
    }

    func testShowMenuOpensViewAndAChoiceChangesTheView() throws {
        let controller = makeController()
        let (host, _, view) = try narrowToolbar(controller)
        XCTAssertTrue((view.accessibilityPerformShowMenu?() as Bool?) ?? false, "VoiceOver's Show Menu opens it too")
        DarniMenuTesting.settle(host)
        let menu = try XCTUnwrap(DarniMenuPresenter.shared.state)
        let panel = try XCTUnwrap(DarniMenuPresenter.shared.panel)
        XCTAssertEqual(menu.label, "View")
        XCTAssertEqual(DarniMenuTesting.titles(menu.items), ["List", "Heat grid", "Memory map"])
        XCTAssertEqual(menu.items.filter(\.isChecked).map(\.title), ["List"])
        typealias T = DarniMenuTesting
        panel.sendEvent(T.key(T.escape, "\u{1B}", in: panel))
        XCTAssertNil(DarniMenuPresenter.shared.state, "Esc closes it")
        XCTAssertEqual(controller.viewMode, .list, "and changes nothing")
        // A pointer's choice is the row's own action.
        XCTAssertTrue((view.accessibilityPerformPress?() as Bool?) ?? false)
        DarniMenuTesting.settle(host)
        let again = try XCTUnwrap(DarniMenuPresenter.shared.state)
        again.pick(2)
        XCTAssertEqual(controller.viewMode, .memoryMap)
        XCTAssertTrue(again.isClosed)
    }

    // MARK: Room

    /// Every filter with every view, so the longest pair of titles ("Extensions", "Memory map")
    /// is measured: the narrow row fits the minimum width with any of them.
    func testTheNarrowRowFitsTheMinimumWidthWithEveryChoice() {
        let controller = makeController()
        let hosting = NSHostingController(rootView: TaskManagerToolbar(controller: controller))
        let width = TaskManagerMetrics.minimumSize.width
        for filter in TaskManagerFilter.allCases {
            for mode in TaskManagerViewMode.allCases {
                controller.filter = filter
                controller.viewMode = mode
                XCTAssertLessThanOrEqual(hosting.sizeThatFits(in: NSSize(width: width, height: 100)).width, width, "\(filter.title), \(mode.title)")
            }
        }
    }

    // MARK: The look

    /// The narrow toolbar and its two open menus, light and dark, when `REARC_TM_DIR` names a folder.
    func testTheNarrowToolbarAndItsMenusInLightAndDark() throws {
        guard let path = ProcessInfo.processInfo.environment["REARC_TM_DIR"] else {
            throw XCTSkip("set REARC_TM_DIR to write the narrow toolbar's pictures")
        }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let controller = makeController()
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            let host = DarniMenuTesting.mount(TaskManagerToolbar(controller: controller).background(TaskManagerBackground(ink: TaskManagerInk(theme: .arcDefault, dark: dark))),
                                              size: NSSize(width: TaskManagerMetrics.minimumSize.width, height: 60), dark: dark, test: self)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("toolbar-narrow\(suffix).png"))
            for (name, items) in [("show", DarniPopUp.items(TaskManagerFilter.allCases.map { ($0, $0.title) }, selection: controller.filter) { _ in }),
                                  ("view", DarniPopUp.items(TaskManagerViewMode.allCases.map { ($0, $0.title) }, selection: controller.viewMode) { _ in })] {
                let menu = DarniMenuState(label: name, items: items, highlighted: items.firstIndex(where: \.isChecked))
                let picture = try DarniMenuTesting.picture(of: menu, dark: dark)
                try XCTUnwrap(picture.representation(using: .png, properties: [:]))
                    .write(to: directory.appendingPathComponent("toolbar-narrow-\(name)-menu\(suffix).png"))
            }
        }
    }
}

private struct NoDarniPopUps: Error {}
