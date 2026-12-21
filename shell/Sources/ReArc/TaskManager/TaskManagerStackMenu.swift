import AppKit
import SidebarModel
import SwiftUI

/// What a right-click or a double-click in the Task Manager is about: a row
/// of the List, a row of the Heat grid or a tile of the Memory map.
struct TaskManagerMenuTarget {
    /// The tab Show Tab shows: the stack's own, or the tab a frame's row sits in.
    var tab: TaskManagerTabRef?
    /// No page in memory (unloaded or not loaded): Show Tab loads it.
    var isUnloaded: Bool
    /// The stack Sleep and Unload act on, and the one the inspector shows after.
    var stack: TaskManagerStack?
    var stackID: String
    /// It has a process: End task is offered.
    var hasProcess: Bool
    /// What End task ends, as a selection (`TaskManagerEndPlan`).
    var endKeys: Set<TaskManagerSelectionKey>
    /// How many stacks End task acts on: "End N Tasks" when it is more than one.
    var endCount: Int

    /// A row of the List: a stack's, or a process's under it. A row inside
    /// the selection speaks for all of it, as the End task button does;
    /// another row for itself.
    init(row: TaskManagerRow, controller: TaskManagerController) {
        tab = row.tab
        isUnloaded = row.isUnloaded
        stack = controller.allStacks.first { $0.id == row.stackID }
        stackID = row.stackID
        hasProcess = !row.pids.isEmpty
        let own = Set(row.selectionKeys)
        endKeys = own.isSubset(of: controller.selection) ? controller.selection : own
        let keys = endKeys
        endCount = max(1, controller.allStacks.filter { !keys.isDisjoint(with: $0.selectionKeys) }.count)
    }

    /// Show Tab's title: it loads a tab with no page in memory, and says so.
    var showTabTitle: String { isUnloaded ? "Show and Load Tab" : "Show Tab" }

    /// A row of the Heat grid or a tile of the Memory map: always that stack alone.
    init(stack: TaskManagerStack) {
        tab = stack.tab
        isUnloaded = stack.sleep?.hasNoPage == true
        self.stack = stack
        stackID = stack.id
        hasProcess = !stack.members.isEmpty
        endKeys = Set(stack.selectionKeys)
        endCount = 1
    }
}

/// The one menu of a stack, wherever it is drawn: Show Tab, Sleep Tab and
/// Unload Tab for a tab, End Task. The List adds Expand All and Collapse All
/// under it (`TaskManagerTableController`). An item that cannot apply at all
/// is left out (Sleep for an extension, Unload for a tab with no page in
/// memory, End Task for a tab with no process); one that cannot apply now is
/// off, with the reason in its tooltip.
@MainActor
enum TaskManagerStackMenu {
    enum Action: Equatable {
        case showTab, sleep, unload, endTask
    }

    struct Entry {
        var action: Action
        var title: String
        var isEnabled: Bool
        var help: String?
        var perform: () -> Void
    }

    /// The menu in sections; a divider goes between them.
    static func sections(for target: TaskManagerMenuTarget, controller: TaskManagerController) -> [[Entry]] {
        var tabItems = [Entry(action: .showTab, title: target.showTabTitle,
                              isEnabled: controller.canShowTab(target.tab), help: nil) { [weak controller] in
            guard let controller, controller.endQuestion == nil else { return }
            controller.showTab(target.tab)
        }]
        // Tab sleep from here: the inspector's Tab controls card shows what it changed.
        if let stack = target.stack, stack.kind == .tab, !stack.members.isEmpty {
            let canSleep = controller.canSleep(stack), canUnload = controller.canUnload(stack)
            tabItems.append(Entry(
                action: .sleep, title: "Sleep Tab", isEnabled: canSleep,
                help: canSleep ? TabSleepUnavailable.sleepHelp : TaskManagerTabControlsCard.unavailable(stack, action: "sleep")
            ) { [weak controller] in
                guard let controller, controller.endQuestion == nil else { return }
                controller.focus(stack)
                controller.sleep(stack)
            })
            tabItems.append(Entry(
                action: .unload, title: "Unload Tab", isEnabled: canUnload,
                help: canUnload ? (stack.sleep?.unloadHelp(TabSleepUnavailable.unloadHelp) ?? TabSleepUnavailable.unloadHelp) : TaskManagerTabControlsCard.unavailable(stack, action: "unload")
            ) { [weak controller] in
                guard let controller, controller.endQuestion == nil else { return }
                controller.focus(stack)
                controller.unload(stack)
            })
        }
        guard target.hasProcess else { return [tabItems] }
        let canEnd = controller.canEnd(target.endKeys)
        let end = Entry(action: .endTask, title: endTitle(target.endCount), isEnabled: canEnd,
                        help: canEnd ? endHelp : "Nothing here can be ended: \(Brand.name)'s own processes keep running.") { [weak controller] in
            controller?.endTask(selecting: target.endKeys, stackID: target.stackID)
        }
        return [tabItems, [end]]
    }

    /// "End Task", or "End N Tasks" when a List row speaks for a selection of several stacks.
    static func endTitle(_ count: Int) -> String { count > 1 ? "End \(count) Tasks" : "End Task" }

    static let endHelp = "Ends its processes, leaving alone a frame's process another tab also uses. They stop until you reload them."

    /// The sections as menu items, a separator between them.
    static func items(for target: TaskManagerMenuTarget, controller: TaskManagerController) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for (index, section) in sections(for: target, controller: controller).enumerated() {
            if index > 0 { items.append(.separator()) }
            for entry in section {
                let item = ClosureMenuItem(entry.title, handler: entry.perform)
                item.isEnabled = entry.isEnabled
                item.toolTip = entry.help
                items.append(item)
            }
        }
        return items
    }

    /// Darni's own menu (no system items) for a row of the Heat grid or a tile of the Memory map.
    static func menu(for stack: TaskManagerStack, controller: TaskManagerController) -> NSMenu {
        let menu = NSMenu.darniContextMenu()
        for item in items(for: TaskManagerMenuTarget(stack: stack), controller: controller) { menu.addItem(item) }
        return menu
    }

    /// A click in the Heat grid or the Memory map: the first inspects the
    /// stack, the second of a double-click shows its tab, as a double-click
    /// on its row in the List does (`TaskManagerController.showTab`). An
    /// unloaded tab loads as it is shown.
    static func click(_ stack: TaskManagerStack, count: Int, controller: TaskManagerController) {
        guard controller.endQuestion == nil else { return }
        switch count {
        case 1: controller.focus(stack)
        case 2: controller.showTab(stack.tab)
        default: break
        }
    }

    /// The tooltip's last line, where a double-click does something.
    static func doubleClickHelp(_ stack: TaskManagerStack, controller: TaskManagerController) -> String? {
        guard controller.canShowTab(stack.tab) else { return nil }
        return TaskManagerMenuTarget(stack: stack).isUnloaded ? "Double-click to show and load the tab" : "Double-click to show the tab"
    }
}

extension View {
    /// A row of the Heat grid or a tile of the Memory map: a click inspects
    /// its stack, a double-click shows its tab and a right-click (or
    /// ⌃-click) opens the List's row menu (`TaskManagerStackMenu`). Hover and
    /// scrolling go to the view itself.
    func taskManagerStackClicks(_ stack: TaskManagerStack, controller: TaskManagerController) -> some View {
        overlay(TaskManagerStackClickArea(stack: stack, controller: controller))
    }
}

extension View {
    /// The double-click for VoiceOver's actions: "Show Tab" where the tab can be shown.
    func taskManagerShowTabAction(_ stack: TaskManagerStack, controller: TaskManagerController) -> some View {
        accessibilityActions {
            if controller.canShowTab(stack.tab) {
                Button(TaskManagerMenuTarget(stack: stack).showTabTitle) {
                    TaskManagerStackMenu.click(stack, count: 2, controller: controller)
                }
            }
        }
    }
}

private struct TaskManagerStackClickArea: NSViewRepresentable {
    let stack: TaskManagerStack
    let controller: TaskManagerController

    func makeNSView(context: Context) -> TaskManagerStackClickView {
        let view = TaskManagerStackClickView()
        view.stack = stack
        view.controller = controller
        return view
    }

    func updateNSView(_ view: TaskManagerStackClickView, context: Context) {
        view.stack = stack
        view.controller = controller
    }
}

/// Takes a click and the click that asks for a menu, by AppKit's click
/// count, as the List's table does; every other event passes through.
final class TaskManagerStackClickView: NSView {
    var stack: TaskManagerStack?
    var controller: TaskManagerController?
    /// The menu on screen. Its items are their own targets, held weakly
    /// (`ClosureMenuItem`): the view keeps the menu until the next one.
    private(set) var shownMenu: NSMenu?
    /// Shows a menu for a ⌃-click that arrives as a click; a test's stand-in does not block.
    var popUp: (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        Self.takes(NSApp.currentEvent) ? super.hitTest(point) : nil
    }

    /// A click, a right-click or a click with Control held.
    static func takes(_ event: NSEvent?) -> Bool {
        event?.type == .leftMouseDown || DarniContextMenuView.asksForMenu(event)
    }

    override func mouseDown(with event: NSEvent) {
        guard let stack, let controller else { return }
        if DarniContextMenuView.asksForMenu(event) {
            if let menu = menu(for: event) { popUp(menu, event, self) }
            return
        }
        TaskManagerStackMenu.click(stack, count: event.clickCount, controller: controller)
    }

    // The click ends here: the views under it never saw it begin.
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let stack, let controller, controller.endQuestion == nil else { return nil }
        let menu = TaskManagerStackMenu.menu(for: stack, controller: controller)
        shownMenu = menu
        return menu
    }
}
