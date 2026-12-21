import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A stack's clicks and its menu, the same in the List, the Heat grid and the
/// Memory map (owner, build 1545: a tile of the map could not be acted on).
/// The views are laid out in a window that is never on screen; a click is an
/// event handed to the view, none is posted.
@MainActor
final class TaskManagerStackMenuTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var source: FakeTaskManagerSource!
    private var controller: TaskManagerController!
    private var now: TimeInterval = 50

    /// Darni, five tabs of the sidebar (Mail on screen, News hidden, Bank
    /// asleep, Docs and Maps sharing a process, Shop about to be unloaded), a
    /// private window's page and an extension.
    override func setUp() async throws {
        suite = "rearc-task-manager-menu-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        source = FakeTaskManagerSource()
        source.directory = TaskManagerDirectory(tabs: [
            1: .init(title: "Mail", sleep: .init(state: .active, idle: 0, isOnScreen: true), sidebarID: "S1"),
            2: .init(title: "News", sleep: .init(state: .active, idle: 60), sidebarID: "S2"),
            3: .init(title: "Bank", sleep: .init(state: .sleeping, idle: 2400), sidebarID: "S3"),
            4: .init(title: "Docs", sleep: .init(state: .active, idle: 120), sidebarID: "S4"),
            5: .init(title: "Maps", sleep: .init(state: .active, idle: 180), sidebarID: "S5"),
            6: .init(title: "Shop", sleep: .init(state: .active, idle: 600), sidebarID: "S6"),
            7: .init(title: "Secret", isPrivate: true),
        ])
        func renderer(_ pid: Int32, _ tabs: [UInt64], megabytes: UInt64 = 100) -> TaskManagerProcess {
            var process = TaskManagerProcess(pid: pid, kind: .renderer, tabIDs: tabs)
            process.memoryFootprint = megabytes << 20
            return process
        }
        var browser = TaskManagerProcess(pid: 100, kind: .browser), gpu = TaskManagerProcess(pid: 200, kind: .gpu)
        browser.memoryFootprint = 200 << 20
        gpu.memoryFootprint = 150 << 20
        var readerMode = TaskManagerProcess(pid: 400, kind: .renderer, isExtension: true,
                                            details: .init(extensionID: "abcd", extensionName: "Reader Mode"))
        readerMode.memoryFootprint = 40 << 20
        source.processes = [browser, gpu, renderer(310, [1]), renderer(320, [2]), renderer(330, [3]), renderer(340, [4, 5]),
                            renderer(360, [6], megabytes: 300), renderer(370, [7]), readerMode]
        source.showable = [.engine(1), .engine(2), .engine(3), .engine(4), .engine(5), .engine(6), .sidebar("S6")]
        source.sleepable = [.engine(2), .engine(4)]
        source.unloadable = [.engine(2), .engine(3), .engine(6)]
        controller = TaskManagerController(source: source, defaults: defaults)
        source.controller = controller
        now = 50
        controller.clock = { [unowned self] in self.now }
        controller.startPolling()
        for _ in 0 ..< 200 where !controller.hasReading { await Task.yield() }
        XCTAssertTrue(controller.hasReading)
        // Shop is unloaded and its memory measured: the map draws its dashed ghost.
        read(at: 51)
        controller.unload(stack("Shop"))
        source.processes.removeAll { $0.pid == 360 }
        source.directory.tabs[6] = nil
        source.directory.unloadedTabs = [.init(id: "S6", title: "Shop")]
        read(at: 60)
    }

    override func tearDown() async throws {
        controller.stopPolling()
        ScratchDefaults.remove(named: suite, from: defaults)
    }

    private func read(at time: TimeInterval) {
        now = time
        controller.apply(TaskManagerSample(processes: source.processes, directory: source.directory), at: time)
    }

    private func stack(_ name: String) -> TaskManagerStack {
        controller.allStacks.first { $0.name == name }!
    }

    private func menu(_ name: String) -> NSMenu { TaskManagerStackMenu.menu(for: stack(name), controller: controller) }

    /// "Show Tab+", "Sleep Tab-", "": each item with whether it is on, a separator as "".
    private func look(_ items: [NSMenuItem]) -> [String] {
        items.map { $0.isSeparatorItem ? "" : $0.title + ($0.isEnabled ? "+" : "-") }
    }

    private func choose(_ title: String, in menu: NSMenu) throws {
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title }, title)
        menu.performActionForItem(at: index)
    }

    private func settle(_ what: String, until condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func mouse(_ type: NSEvent.EventType, clicks: Int = 1, flags: NSEvent.ModifierFlags = [], in window: NSWindow? = nil) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                           context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    /// The Memory map or the Heat grid laid out off screen: its click areas by stack name.
    private func areas(of view: some View, _ body: ([String: TaskManagerStackClickView], NSWindow) throws -> Void) throws {
        // Type-erased: the helper over the view's own type crashed the compiler (Swift 6.4.2, IR verifier).
        let sized = AnyView(view.frame(width: 900, height: 620))
        try Build1164TestSupport.hosted(sized, size: NSSize(width: 900, height: 620)) { host, window in
            let found = Build1164TestSupport.subviews(of: host).compactMap { $0 as? TaskManagerStackClickView }
            try body(Dictionary(found.compactMap { area in area.stack.map { ($0.name, area) } }, uniquingKeysWith: { first, _ in first }), window)
        }
    }

    // MARK: The menu

    func testTheMenuOffersWhatAppliesToALiveTabASleepingTabAGhostAnExtensionAndDarni() throws {
        XCTAssertEqual(look(menu("News").items), ["Show Tab+", "Sleep Tab+", "Unload Tab+", "", "End Task+"], "a live, hidden tab")
        XCTAssertEqual(look(menu("Mail").items), ["Show Tab+", "Sleep Tab-", "Unload Tab-", "", "End Task+"], "the tab on screen")
        XCTAssertEqual(look(menu("Bank").items), ["Show Tab+", "Sleep Tab-", "Unload Tab+", "", "End Task+"], "asleep already: it can still unload")
        XCTAssertEqual(look(menu("Shop").items), ["Show and Load Tab+"], "an unloaded ghost: nothing in memory to sleep, unload or end")
        XCTAssertEqual(look(menu("Extension: Reader Mode").items), ["Show Tab-", "", "End Task+"], "an extension is no tab")
        XCTAssertEqual(look(menu(Brand.name).items), ["Show Tab-", "", "End Task-"], "Darni itself is never ended")
        XCTAssertEqual(look(menu("Secret").items), ["Show Tab-", "Sleep Tab-", "Unload Tab-", "", "End Task+"],
                       "a private window's page is not a tab of a space")

        // An item that is off says why, in the inspector's words; one that is on says what it does.
        func tip(_ name: String, _ title: String) -> String? { menu(name).items.first { $0.title == title }?.toolTip }
        XCTAssertEqual(tip("News", "Sleep Tab"), TabSleepUnavailable.sleepHelp)
        XCTAssertEqual(tip("News", "Unload Tab"), TabSleepUnavailable.unloadHelp)
        XCTAssertEqual(tip("Mail", "Unload Tab"), "On screen. A tab unloads once you leave it.")
        XCTAssertEqual(tip("Bank", "Sleep Tab"), TaskManagerTabControlsCard.unavailable(stack("Bank"), action: "sleep"))
        XCTAssertEqual(tip("News", "End Task"), TaskManagerStackMenu.endHelp)
        XCTAssertEqual(tip(Brand.name, "End Task"), "Nothing here can be ended: Darni's own processes keep running.")

        // Darni's own menu: its items alone, each as on or off as it was made.
        let news = menu("News")
        XCTAssertFalse(news.allowsContextMenuPlugIns, "no Services, no system items")
        XCTAssertFalse(news.autoenablesItems)
        XCTAssertFalse(news.items.contains { $0.submenu != nil })
    }

    func testSleepAndUnloadFromTheMenuGoThroughTheControllerAsTheTaskManager() throws {
        controller.isInspectorCollapsed = true
        try choose("Sleep Tab", in: menu("News"))
        XCTAssertEqual(source.actions.last, "sleep engine(2)")
        XCTAssertEqual(controller.history["sidebar/S2"]?.events.map(\.kind), [.fellAsleep])
        XCTAssertEqual(controller.history["sidebar/S2"]?.events.last?.cause, .taskManager)
        XCTAssertEqual(controller.focusedKey, "sidebar/S2", "the inspector's Tab controls show what it changed")
        XCTAssertTrue(controller.isInspectorShown)

        now = 61
        try choose("Unload Tab", in: menu("Bank"))
        XCTAssertEqual(source.actions.last, "unload engine(3)")
        XCTAssertEqual(controller.history["sidebar/S3"]?.events.map(\.kind), [.unloaded])
        XCTAssertEqual(controller.history["sidebar/S3"]?.events.last?.cause, .taskManager)
        XCTAssertEqual(controller.focusedKey, "sidebar/S3")

        // An item that is off does nothing, chosen or run: the controller asks the shell again.
        let before = source.actions
        let mail = menu("Mail")
        try choose("Sleep Tab", in: mail)
        try choose("Unload Tab", in: mail)
        for entry in TaskManagerStackMenu.sections(for: TaskManagerMenuTarget(stack: stack("Mail")), controller: controller).joined()
            where entry.action == .sleep || entry.action == .unload {
            entry.perform()
        }
        XCTAssertEqual(source.actions, before)
        XCTAssertNil(controller.history["sidebar/S1"]?.events.last)
    }

    func testShowTabFromTheMenuShowsTheTabAndLoadsAnUnloadedOne() throws {
        try choose("Show Tab", in: menu("News"))
        try choose("Show and Load Tab", in: menu("Shop"))
        try choose("Show Tab", in: menu("Extension: Reader Mode"))
        try choose("Show Tab", in: menu("Secret"))
        XCTAssertEqual(source.shown, [.engine(2), .sidebar("S6")])
    }

    func testEndTaskFromTheMenuTakesTheButtonsPathWithItsQuestion() async throws {
        // A tab with its process to itself: selected, ended, nothing asked.
        try choose("End Task", in: menu("News"))
        XCTAssertEqual(controller.selection, [.row("tab/2")], "what ends is what the window shows selected")
        XCTAssertEqual(controller.focusedStack?.name, "News")
        XCTAssertNil(controller.endQuestion)
        await settle("the end of News") { source.ended == [320] }

        // Docs shares its page's process with Maps: Darni's sheet asks first, as for the button.
        try choose("End Task", in: menu("Docs"))
        XCTAssertEqual(controller.selection, [.row("tab/4")])
        let question = try XCTUnwrap(controller.endQuestion)
        XCTAssertTrue(question.message.contains("Maps"), question.message)
        XCTAssertEqual(source.ended, [320], "nothing ends before the answer")

        // While it asks, the map and the grid take no click and open no menu.
        try areas(of: TaskManagerMemoryMapView(controller: controller)) { areas, window in
            let maps = try XCTUnwrap(areas["Maps"])
            XCTAssertNil(maps.menu(for: mouse(.rightMouseDown, in: window)))
            maps.mouseDown(with: mouse(.leftMouseDown, in: window))
            maps.mouseDown(with: mouse(.leftMouseDown, clicks: 2, in: window))
            XCTAssertEqual(controller.focusedStack?.name, "Docs")
            XCTAssertEqual(source.shown, [])
        }
        controller.answerEndQuestion(false)
        XCTAssertEqual(source.ended, [320], "Cancel ends nothing")
        try choose("End Task", in: menu("Docs"))
        controller.answerEndQuestion(true)
        await settle("the end of Docs's process") { source.ended == [320, 340] }

        // Darni's own stack: off, and nothing ends when it is run all the same.
        try choose("End Task", in: menu(Brand.name))
        for entry in TaskManagerStackMenu.sections(for: TaskManagerMenuTarget(stack: stack(Brand.name)), controller: controller).joined()
            where entry.action == .endTask {
            entry.perform()
        }
        for _ in 0 ..< 20 { await Task.yield() }
        XCTAssertEqual(source.ended, [320, 340])
        XCTAssertNil(controller.endQuestion)
    }

    // MARK: Clicks in the Memory map

    func testAClickOnAMapTileInspectsItAndADoubleClickShowsItsTab() throws {
        try areas(of: TaskManagerMemoryMapView(controller: controller)) { areas, window in
            XCTAssertEqual(Set(areas.keys), ["Darni", "Mail", "News", "Bank", "Docs", "Maps", "Shop", "Secret", "Extension: Reader Mode"],
                           "every tile, the dashed ghost of the unloaded tab too")
            let news = try XCTUnwrap(areas["News"])
            XCTAssertNil(controller.focusedKey)
            news.mouseDown(with: mouse(.leftMouseDown, in: window))
            XCTAssertEqual(controller.focusedKey, "sidebar/S2")
            XCTAssertEqual(controller.selection, [.row("tab/2")])
            XCTAssertTrue(controller.isInspectorShown)
            XCTAssertEqual(source.shown, [], "one click only inspects")
            news.mouseUp(with: mouse(.leftMouseUp, in: window))
            XCTAssertEqual(source.shown, [])

            news.mouseDown(with: mouse(.leftMouseDown, clicks: 2, in: window))
            XCTAssertEqual(source.shown, [.engine(2)], "the second click of a double-click shows the tab")
            XCTAssertEqual(controller.focusedKey, "sidebar/S2")
            news.mouseDown(with: mouse(.leftMouseDown, clicks: 3, in: window))
            XCTAssertEqual(source.shown, [.engine(2)], "a third click is not another double-click")

            // The ghost of an unloaded tab: inspected, then shown, which loads it.
            let shop = try XCTUnwrap(areas["Shop"])
            XCTAssertEqual(shop.stack?.id, "unloaded/S6")
            shop.mouseDown(with: mouse(.leftMouseDown, in: window))
            XCTAssertEqual(controller.focusedKey, "sidebar/S6")
            shop.mouseDown(with: mouse(.leftMouseDown, clicks: 2, in: window))
            XCTAssertEqual(source.shown, [.engine(2), .sidebar("S6")])

            // What is no tab of a space is inspected and has nothing to show.
            for name in ["Darni", "Extension: Reader Mode", "Secret"] {
                let area = try XCTUnwrap(areas[name])
                area.mouseDown(with: mouse(.leftMouseDown, in: window))
                XCTAssertEqual(controller.focusedStack?.name, name)
                area.mouseDown(with: mouse(.leftMouseDown, clicks: 2, in: window))
            }
            XCTAssertEqual(source.shown, [.engine(2), .sidebar("S6")])

            // A right-click, or a click with Control, opens the menu and inspects nothing.
            controller.focus(nil)
            var popped: [NSMenu] = []
            news.popUp = { menu, _, _ in popped.append(menu) }
            news.mouseDown(with: mouse(.leftMouseDown, flags: .control, in: window))
            XCTAssertEqual(popped.map { self.look($0.items) }, [look(menu("News").items)])
            XCTAssertTrue(news.shownMenu === popped.first, "kept while it is open: its items are their own targets")
            XCTAssertNil(controller.focusedKey)
            XCTAssertEqual(source.shown, [.engine(2), .sidebar("S6")])
            // No event is being handled here: hover and scrolling pass through to the tile.
            XCTAssertNil(news.hitTest(NSPoint(x: news.frame.midX, y: news.frame.midY)))
        }
        // What the area takes: a click and the click that asks for a menu.
        XCTAssertTrue(TaskManagerStackClickView.takes(mouse(.leftMouseDown)))
        XCTAssertTrue(TaskManagerStackClickView.takes(mouse(.leftMouseDown, flags: .control)))
        XCTAssertTrue(TaskManagerStackClickView.takes(mouse(.rightMouseDown)))
        XCTAssertFalse(TaskManagerStackClickView.takes(mouse(.leftMouseUp)))
        XCTAssertFalse(TaskManagerStackClickView.takes(mouse(.leftMouseDragged)))
        XCTAssertFalse(TaskManagerStackClickView.takes(mouse(.mouseMoved)))
        XCTAssertFalse(TaskManagerStackClickView.takes(nil))
    }

    func testATabsTooltipSaysADoubleClickShowsIt() {
        XCTAssertEqual(TaskManagerStackMenu.doubleClickHelp(stack("News"), controller: controller), "Double-click to show the tab")
        XCTAssertEqual(TaskManagerStackMenu.doubleClickHelp(stack("Shop"), controller: controller), "Double-click to show and load the tab")
        for name in ["Darni", "Extension: Reader Mode", "Secret"] {
            XCTAssertNil(TaskManagerStackMenu.doubleClickHelp(stack(name), controller: controller), name)
        }
        XCTAssertEqual(TaskManagerMapTile.tooltip("News, 100 MB, 1 process", hint: "Double-click to show the tab"),
                       "News, 100 MB, 1 process\nDouble-click to show the tab")
        XCTAssertEqual(TaskManagerMapTile.tooltip("Darni, ≈ 350 MB, 2 processes", hint: nil), "Darni, ≈ 350 MB, 2 processes")

        // In the views as VoiceOver reads them: the existing words, and the hint on the tabs.
        let map = Build1164TestSupport.accessibilityTexts(of: TaskManagerMemoryMapView(controller: controller).frame(width: 900, height: 620),
                                                           size: NSSize(width: 900, height: 620))
        XCTAssertTrue(map.contains("Tab: News, 100 MB, 1 process"), "\(map)")
        XCTAssertTrue(map.contains("Tab: Shop, unloaded: freed 300 MB"), "\(map)")
        XCTAssertEqual(map.filter { $0 == "Double-click to show the tab" }.count, 5, "Mail, News, Bank, Docs and Maps: \(map)")
        XCTAssertEqual(map.filter { $0 == "Double-click to show and load the tab" }.count, 1, "\(map)")
        let grid = Build1164TestSupport.accessibilityTexts(of: TaskManagerHeatGridView(controller: controller).frame(width: 900, height: 620),
                                                            size: NSSize(width: 900, height: 620))
        XCTAssertEqual(grid.filter { $0 == "Double-click to show the tab" }.count, 5, "\(grid)")
        XCTAssertEqual(grid.filter { $0 == "Double-click to show and load the tab" }.count, 1, "\(grid)")
    }

    /// VoiceOver has no double-click: a tab's tile and its row in the grid carry Show Tab as an action.
    func testVoiceOverShowsATabFromItsTileOrItsRowInTheGrid() throws {
        func actions(_ label: String, in host: NSView) throws -> [NSAccessibilityCustomAction] {
            let element = try XCTUnwrap(AccessibilityTree.element(labelled: label, in: host), label)
            return (element.accessibilityCustomActions?() as [NSAccessibilityCustomAction]?) ?? []
        }
        func read(_ view: AnyView, _ body: (NSView) throws -> Void) throws {
            try Build1164TestSupport.hosted(view, size: NSSize(width: 900, height: 620)) { host, _ in
                AccessibilityTree.setAssistiveClient(true)
                defer { AccessibilityTree.setAssistiveClient(false) }
                _ = host.accessibilityChildren()
                Build1164TestSupport.settle(host)
                try body(host)
            }
        }
        try read(AnyView(TaskManagerMemoryMapView(controller: controller).frame(width: 900, height: 620))) { host in
            let news = try actions("Tab: News, 100 MB, 1 process", in: host)
            XCTAssertEqual(news.map(\.name), ["Show Tab"])
            XCTAssertEqual(news.first?.handler?(), true)
            XCTAssertEqual(source.shown, [.engine(2)])
            let shop = try actions("Tab: Shop, unloaded: freed 300 MB", in: host)
            XCTAssertEqual(shop.map(\.name), ["Show and Load Tab"])
            XCTAssertEqual(shop.first?.handler?(), true)
            XCTAssertEqual(source.shown, [.engine(2), .sidebar("S6")])
            XCTAssertEqual(try actions("Private tab: Secret, 100 MB, 1 process", in: host).map(\.name), [], "a private window's page: no tab to show")
            XCTAssertEqual(try actions("Extension: Reader Mode, 40.0 MB, 1 process", in: host).map(\.name), [])
        }
        try read(AnyView(TaskManagerHeatGridView(controller: controller).frame(width: 900, height: 620))) { host in
            let label = TaskManagerAccessibility.heatRow(
                name: "Tab: Bank", cells: controller.history.recentCells("sidebar/S3", now: controller.timeline.now), timeline: controller.timeline
            )
            let bank = try actions(label, in: host)
            XCTAssertEqual(bank.map(\.name), ["Show Tab"])
            XCTAssertEqual(bank.first?.handler?(), true)
            XCTAssertEqual(source.shown, [.engine(2), .sidebar("S6"), .engine(3)])
        }
    }

    // MARK: The Heat grid, and one menu for the three views

    func testAHeatGridRowTakesTheSameClicksAndOffersTheSameMenu() throws {
        try areas(of: TaskManagerHeatGridView(controller: controller)) { areas, window in
            XCTAssertEqual(Set(areas.keys), Set(controller.visibleStacks.map(\.name)), "a click area per row")
            XCTAssertEqual(areas.count, 9)
            for name in areas.keys.sorted() {
                let menu = try XCTUnwrap(areas[name]?.menu(for: mouse(.rightMouseDown, in: window)), name)
                XCTAssertEqual(look(menu.items), look(self.menu(name).items), name)
                XCTAssertFalse(menu.allowsContextMenuPlugIns, name)
            }
            let bank = try XCTUnwrap(areas["Bank"])
            bank.mouseDown(with: mouse(.leftMouseDown, in: window))
            XCTAssertEqual(controller.focusedKey, "sidebar/S3")
            XCTAssertEqual(source.shown, [])
            bank.mouseDown(with: mouse(.leftMouseDown, clicks: 2, in: window))
            XCTAssertEqual(source.shown, [.engine(3)])
            // Unload from the grid's menu: the same item, the same path.
            let menu = try XCTUnwrap(bank.menu(for: mouse(.rightMouseDown, in: window)))
            try choose("Unload Tab", in: menu)
            XCTAssertEqual(source.actions.last, "unload engine(3)")
            XCTAssertEqual(controller.history["sidebar/S3"]?.events.last?.cause, .taskManager)
        }
    }

    func testTheListTheHeatGridAndTheMemoryMapShareOneMenu() throws {
        let table = TaskManagerTableController(controller: controller)
        _ = table.makeScrollView()
        defer { table.invalidate() }
        var list: [String: [String]] = [:]
        for (index, row) in table.rows.enumerated() where row.level == 0 {
            let menu = NSMenu.darniContextMenu()
            table.fillRowMenu(menu, row: index)
            let items = look(menu.items)
            XCTAssertEqual(Array(items.suffix(3)), ["", "Expand All+", "Collapse All-"], "\(row.title): the table's own items come last")
            list[row.title] = Array(items.dropLast(3))
        }
        XCTAssertEqual(list.count, 9)
        var map: [String: [String]] = [:], grid: [String: [String]] = [:]
        try areas(of: TaskManagerMemoryMapView(controller: controller)) { areas, window in
            for (name, area) in areas { map[stack(name).title] = look(try XCTUnwrap(area.menu(for: mouse(.rightMouseDown, in: window))).items) }
        }
        try areas(of: TaskManagerHeatGridView(controller: controller)) { areas, window in
            for (name, area) in areas { grid[stack(name).title] = look(try XCTUnwrap(area.menu(for: mouse(.rightMouseDown, in: window))).items) }
        }
        XCTAssertEqual(map, list, "a tile's menu is its row's in the List")
        XCTAssertEqual(grid, list, "and its row's in the Heat grid")
        XCTAssertEqual(list["Tab: News"], ["Show Tab+", "Sleep Tab+", "Unload Tab+", "", "End Task+"])
        XCTAssertEqual(list["Tab: Shop"], ["Show and Load Tab+"])
        for (title, items) in list {
            let stack = try XCTUnwrap(controller.allStacks.first { $0.title == title })
            XCTAssertEqual(items, look(TaskManagerStackMenu.items(for: TaskManagerMenuTarget(stack: stack), controller: controller)), title)
        }
    }

    func testAListRowInsideTheSelectionSpeaksForItAndAProcessRowForItsProcess() async throws {
        controller.expanded = [TaskManagerRows.browserStackID]
        let rows = controller.rows
        func row(_ title: String) throws -> TaskManagerRow { try XCTUnwrap(rows.first { $0.title == title }, title) }
        // A process of Darni's own stack: no tab, and End Task ends that process.
        let gpu = TaskManagerMenuTarget(row: try row("GPU Process"), controller: controller)
        XCTAssertEqual(look(TaskManagerStackMenu.items(for: gpu, controller: controller)), ["Show Tab-", "", "End Task+"])
        XCTAssertEqual(gpu.endKeys, [.process(200)])
        XCTAssertEqual(look(TaskManagerStackMenu.items(for: TaskManagerMenuTarget(row: try row("Browser"), controller: controller),
                                                       controller: controller)), ["Show Tab-", "", "End Task-"])
        // Two rows selected, the menu opened on one of them: End Task is the button's, for both.
        controller.selection = [.row("tab/1"), .row("tab/2")]
        let mail = TaskManagerMenuTarget(row: try row("Tab: Mail"), controller: controller)
        XCTAssertEqual(mail.endKeys, [.row("tab/1"), .row("tab/2")])
        // Security's wording: the item names how many tasks it ends.
        XCTAssertEqual(mail.endCount, 2)
        XCTAssertTrue(look(TaskManagerStackMenu.items(for: mail, controller: controller)).contains("End 2 Tasks+"))
        // Opened on a row outside the selection: that row alone, which becomes the selection.
        let bank = TaskManagerMenuTarget(row: try row("Tab: Bank"), controller: controller)
        XCTAssertEqual(bank.endKeys, [.row("tab/3")])
        XCTAssertEqual(bank.endCount, 1)
        XCTAssertEqual(TaskManagerStackMenu.endTitle(1), "End Task")
        let menu = NSMenu.darniContextMenu()
        for item in TaskManagerStackMenu.items(for: bank, controller: controller) { menu.addItem(item) }
        try choose("End Task", in: menu)
        XCTAssertEqual(controller.selection, [.row("tab/3")])
        XCTAssertEqual(controller.focusedStack?.name, "Bank")
        await settle("the end of Bank") { source.ended == [330] }
    }
}
