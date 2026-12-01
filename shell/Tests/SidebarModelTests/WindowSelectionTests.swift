import Foundation
import Testing
@testable import SidebarModel

/// Two windows on one space are separate browsers (owner, 2026-11-17): each
/// keeps its own selected tab, and a tab shows in one window at a time.
@MainActor
struct WindowSelectionTests {
    private func url(_ host: String) -> URL { URL(string: "https://\(host)/")! }

    /// One space, two tabs, two windows on it; `a` is key.
    private func twoWindows() -> (SidebarStore, a: SidebarWindowID, b: SidebarWindowID, meet: Tab, mail: Tab) {
        let store = SidebarStore()
        let meet = store.addTab(kind: .today, title: "Meet", url: url("meet.test"))
        let mail = store.addTab(kind: .today, title: "Mail", url: url("mail.test"))
        let a = SidebarWindowID(), b = SidebarWindowID()
        store.registerWindow(a)
        store.windowBecameKey(a)
        store.selectTab(meet.id)
        store.registerWindow(b)
        return (store, a, b, meet, mail)
    }

    @Test func eachWindowKeepsItsOwnTab() {
        let (store, a, b, meet, mail) = twoWindows()
        #expect(store.selectedItemID(in: a) == meet.id)
        #expect(store.selectedItemID(in: b) == nil, "a second window on the space does not show the first one's tab")

        store.windowBecameKey(b)
        #expect(store.selectedItemID == nil)
        store.selectTab(mail.id)
        #expect(store.selectedItemID(in: b) == mail.id)
        #expect(store.selectedItemID(in: a) == meet.id, "a selection in one window does not move the other")
        #expect(store.focusedSpaceID(in: a) == store.focusedSpaceID(in: b))

        store.windowBecameKey(a)
        #expect(store.selectedItemID == meet.id, "a window that becomes key brings its own tab back")
        #expect(store.selectedItemID(in: b) == mail.id)
        #expect(store.selectedTab(in: b)?.id == mail.id)
    }

    @Test func choosingTheOtherWindowsTabLeavesItThereWithNothingSelected() {
        let (store, a, b, meet, mail) = twoWindows()
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        store.windowBecameKey(a)
        store.selectTab(mail.id)
        #expect(store.selectedItemID(in: a) == mail.id)
        #expect(store.selectedItemID(in: b) == nil, "the tab moves to the window that chose it")
        #expect(store.focusedSpaceID(in: b) == store.activeSpaceID, "the other window stays on the same space")
        #expect(store.isSelected(mail.id, inSpace: store.activeSpaceID, in: a))
        #expect(!store.isSelected(mail.id, inSpace: store.activeSpaceID, in: b))

        store.windowBecameKey(b)
        #expect(store.selectedItemID == nil, "and stays blank when it is key again")
        #expect(store.selectedItemID(in: a) == mail.id)
        _ = meet
    }

    @Test func aSplitTakesItsPanesFromTheOtherWindow() throws {
        let (store, a, b, meet, mail) = twoWindows()
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        store.windowBecameKey(a)
        let split = try #require(store.createSplit(tabIDs: [meet.id, mail.id], orientation: .horizontal))
        store.selectSplit(split.id)
        #expect(store.selectedItemID(in: b) == nil, "the split shows mail, so the other window lets it go")
    }

    @Test func aClosedTabLeavesTheOtherWindowsSelection() {
        let (store, a, b, meet, mail) = twoWindows()
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        store.windowBecameKey(a)
        store.closeTab(mail.id)
        #expect(store.selectedItemID(in: b) != mail.id)
        #expect(store.selectedItemID(in: b) != store.selectedItemID(in: a) || store.selectedItemID(in: a) == nil)
        _ = meet
    }

    @Test func windowsOnOtherSpacesAreUnchanged() {
        let store = SidebarStore()
        let home = store.activeSpaceID
        let pin = store.addTab(kind: .today, title: "Home tab", url: url("home.test"))
        let work = store.addSpace(name: "Work")
        let a = SidebarWindowID(), b = SidebarWindowID()
        store.registerWindow(a, spaceID: home)
        store.windowBecameKey(a)
        store.selectTab(pin.id)
        store.registerWindow(b, spaceID: work.id)
        store.windowBecameKey(b)
        let workTab = store.addTab(kind: .today, title: "Work tab", url: url("work.test"))
        store.selectTab(workTab.id)
        store.windowBecameKey(a)
        #expect(store.activeSpaceID == home)
        #expect(store.selectedItemID == pin.id)
        #expect(store.selectedItemID(in: b) == workTab.id)
        store.unregisterWindow(b)
        #expect(store.selectionByWindow[b] == nil)
    }

    /// A window's ⇧/⌘-click selection is its own too: it stays when another
    /// window on the same space becomes key and shows a different tab.
    @Test func aWindowKeepsItsMultiSelectionWhenAnotherOnItsSpaceBecomesKey() {
        let (store, a, b, meet, mail) = twoWindows()
        let space = store.activeSpaceID
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        store.extendMultiSelection(to: meet.id, inSpace: space, visibleOrder: [meet.id, mail.id], in: b)
        #expect(store.multiSelectedIDs(in: b).map(Set.init) == [meet.id, mail.id])

        store.windowBecameKey(a)
        #expect(store.selectedItemID(in: b) == mail.id)
        #expect(store.multiSelectedIDs(in: b).map(Set.init) == [meet.id, mail.id], "b still shows mail, so its selection stands")
    }

    /// A collapsed folder shows its selected tab. In a window that is not
    /// key that is the window's own tab, not the key window's.
    @Test func aCollapsedFolderShowsEachWindowsOwnTab() throws {
        let (store, a, b, meet, mail) = twoWindows()
        let space = store.activeSpaceID
        let folder = try #require(store.createFolder(withSelection: [mail.id], in: space))
        store.setFolderExpanded(folder.id, false)
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        store.setFolderExpanded(folder.id, false)
        store.windowBecameKey(a)
        #expect(store.selectedItemID(in: a) == meet.id)
        #expect(store.selectedItemID(in: b) == mail.id)

        func shown(in window: SidebarWindowID) -> [SidebarListRow.ID] {
            SidebarListRow.rows(outline: store.outline(for: space), expanded: store.expandedFolderIDs, pinnedCollapsed: false,
                                isDragging: false) { store.selection(among: $0, inSpace: space, in: window) }.map(\.id)
        }
        #expect(shown(in: b).contains(.item(mail.id)), "b's own tab shows under its closed folder")
        #expect(!shown(in: a).contains(.item(mail.id)), "a shows another tab, so the folder stays shut there")
    }

    // MARK: A window left blank (unloading the tab on screen, 2026-11-30)

    /// The store alone counts every page open; the shell answers from its engines.
    @Test func theKeyWindowGoesBlankAndNoOtherRowIsSelected() {
        let (store, a, _, meet, mail) = twoWindows()
        #expect(store.showBlank(inWindowsShowing: meet.id) == [a])
        #expect(store.selectedItemID == nil)
        #expect(store.selectedTab == nil)
        #expect(store.selectedItemID(in: a) == nil)
        #expect(store.tab(withID: meet.id) != nil, "the tab stays in the sidebar")
        #expect(store.displayTabs().map(\.id) == [mail.id, meet.id], "where it was")
        #expect(store.focusedSpaceID(in: a) == store.activeSpaceID, "the window keeps its space")

        #expect(store.showBlank(inWindowsShowing: meet.id).isEmpty, "a window that shows nothing has nothing to give up")
        #expect(!store.showBlank(in: a))
        store.selectTab(meet.id)
        #expect(store.selectedItemID == meet.id, "choosing it again selects it")
    }

    @Test func aTabNoWindowShowsChangesNoSelection() {
        let (store, a, b, meet, mail) = twoWindows()
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        let other = store.addTab(kind: .today, title: "Other", url: url("other.test"))
        #expect(store.showBlank(inWindowsShowing: other.id).isEmpty)
        #expect(store.selectedItemID(in: a) == meet.id)
        #expect(store.selectedItemID(in: b) == mail.id)
    }

    @Test func aWindowThatIsNotKeyGoesBlankAndTheKeyWindowKeepsItsTab() {
        let (store, a, b, meet, mail) = twoWindows()
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        // b is key and shows mail; a keeps meet as a selection of its own.
        #expect(store.showBlank(inWindowsShowing: meet.id) == [a])
        #expect(store.selectedItemID(in: a) == nil)
        #expect(store.selectedItemID(in: b) == mail.id)
        #expect(store.selectedItemID == mail.id)

        store.windowBecameKey(a)
        #expect(store.selectedItemID == nil, "and it is blank when it is key again")
        #expect(store.selectedItemID(in: b) == mail.id)
    }

    /// Two windows on a space that is not the key window's show that space's
    /// tab, both of them: both go blank, and neither goes on to another row.
    @Test func everyWindowThatShowsTheTabGoesBlank() {
        let store = SidebarStore()
        let home = store.activeSpaceID
        let homeTab = store.addTab(kind: .today, title: "Home tab", url: url("home.test"))
        let work = store.addSpace(name: "Work")
        let shared = store.addTab(kind: .today, title: "Shared", url: url("shared.test"), in: work.id)
        let older = store.addTab(kind: .today, title: "Older", url: url("older.test"), in: work.id)
        let key = SidebarWindowID(), b = SidebarWindowID(), c = SidebarWindowID()
        store.registerWindow(b, spaceID: work.id)
        store.windowBecameKey(b)
        store.selectTab(older.id)
        store.selectTab(shared.id)
        store.registerWindow(c, spaceID: work.id)
        store.registerWindow(key, spaceID: home)
        store.windowBecameKey(key)
        store.selectTab(homeTab.id)
        #expect(store.selectedItemID(in: b) == shared.id)
        #expect(store.selectedItemID(in: c) == shared.id, "no selection of its own: the space's")

        #expect(Set(store.showBlank(inWindowsShowing: shared.id)) == [b, c])
        #expect(store.selectedItemID(in: b) == nil)
        #expect(store.selectedItemID(in: c) == nil, "not the space's next open tab")
        #expect(store.selectedTab(in: c) == nil)
        #expect(store.focusedSpaceID(in: b) == work.id)
        #expect(store.focusedSpaceID(in: c) == work.id)
        #expect(store.selectedItemID(in: key) == homeTab.id, "the key window is not touched")
        #expect(store.activeSpaceID == home)

        store.windowBecameKey(c)
        #expect(store.activeSpaceID == work.id)
        #expect(store.selectedItemID == nil, "blank when it is key, too")
        _ = older
    }

    /// A split on screen goes as a whole when one of its panes must leave the screen.
    @Test func aSplitPaneTakesItsSplitOffScreen() throws {
        let (store, a, _, meet, mail) = twoWindows()
        let other = store.addTab(kind: .today, title: "Other", url: url("other.test"))
        let split = try #require(store.createSplit(tabIDs: [meet.id, mail.id], orientation: .horizontal))
        #expect(store.selectedItemID == split.id)
        #expect(store.showBlank(inWindowsShowing: mail.id) == [a])
        #expect(store.selectedItemID == nil, "not the next row outside the split")
        #expect(store.split(withID: split.id)?.tabs.map(\.id) == [meet.id, mail.id], "the split is as it was")
        store.selectTab(mail.id)
        #expect(store.selectedItemID == split.id, "choosing the pane shows the split again")
        #expect(store.split(withID: split.id)?.focusTabID == mail.id)
        _ = other
    }

    /// A space left blank stays blank when the window comes back to it.
    @Test func theSpaceIsStillBlankWhenTheWindowComesBack() {
        let store = SidebarStore()
        let home = store.activeSpaceID
        let first = store.addTab(kind: .today, title: "First", url: url("first.test"))
        let second = store.addTab(kind: .today, title: "Second", url: url("second.test"))
        let work = store.addSpace(name: "Work")
        store.selectTab(second.id)
        store.selectTab(first.id)
        #expect(store.showBlank(inWindowsShowing: first.id) == [nil], "no window registered: the only one")
        store.selectSpace(work.id)
        store.selectSpace(home)
        #expect(store.selectedItemID == nil, "not the tab focused before it")
    }

    @Test func aWindowWithNoRegistrationIsTheKeyWindow() {
        let store = SidebarStore()
        let tab = store.addTab(kind: .today, title: "Only", url: url("only.test"))
        store.selectTab(tab.id)
        var changes: [[UUID?]] = []
        store.onSelectionChange = { changes.append([$0, $1]) }
        #expect(store.showBlank(in: nil))
        #expect(store.selectedItemID == nil)
        #expect(changes == [[tab.id, nil]])
    }

    // MARK: A window that has closed (2026-12-01, the release self-test of build 1611)

    /// A new window that never showed a page closes, and the first window is
    /// key again. The closed window's view is still there for a moment: it
    /// shows nothing. It used to show the key window's tab, as any unknown
    /// window does, and so took that tab's page from the window on screen.
    @Test func aClosedWindowShowsNothing() {
        let (store, a, b, meet, _) = twoWindows()
        let space = store.activeSpaceID
        store.windowBecameKey(b)
        #expect(store.selectedItemID(in: b) == nil)
        store.unregisterWindow(b)
        store.windowBecameKey(a)
        #expect(store.selectedItemID(in: a) == meet.id, "the first window has its tab back")
        #expect(store.selectedItemID(in: b) == nil, "the closed window does not show the key window's tab")
        #expect(store.selectedTab(in: b) == nil)
        #expect(!store.isSelected(meet.id, inSpace: space, in: b))
        #expect(store.selection(among: [meet.id], inSpace: space, in: b) == nil)
        #expect(!store.showBlank(in: b), "it shows nothing already")
        #expect(store.showBlank(inWindowsShowing: meet.id) == [a], "and is not among the windows showing the tab")
    }

    /// The self-test's order: two new windows, one opened from the other,
    /// both closed, the first window key again, then another new window.
    @Test func twoClosedWindowsAndANewOneLeaveTheFirstWindowsTab() {
        let (store, a, b, meet, _) = twoWindows()
        let c = SidebarWindowID(), d = SidebarWindowID()
        store.windowBecameKey(b)
        store.registerWindow(c)
        store.windowBecameKey(c)
        store.unregisterWindow(c)
        store.unregisterWindow(b)
        store.windowBecameKey(a)
        for closed in [b, c] {
            #expect(store.selectedItemID(in: closed) == nil)
        }
        store.registerWindow(d)
        store.windowBecameKey(d)
        #expect(store.selectedItemID(in: d) == nil, "a new window starts with nothing selected")
        #expect(store.selectedItemID(in: a) == meet.id, "the first window keeps its tab behind it")
        for closed in [b, c] {
            #expect(store.selectedItemID(in: closed) == nil)
        }
        #expect(store.closedWindows == [b, c])
    }

    /// The key window closed and no other took over yet (the app is not
    /// active, or AppKit has not said which): the closed one shows nothing.
    @Test func theClosedKeyWindowShowsNothingBeforeAnotherTakesOver() {
        let (store, a, b, meet, mail) = twoWindows()
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        store.unregisterWindow(b)
        #expect(store.keyWindowID == nil)
        #expect(store.selectedItemID(in: b) == nil, "not the tab it showed when it closed")
        store.windowBecameKey(a)
        #expect(store.selectedItemID(in: a) == meet.id)
        #expect(store.selectedItemID(in: b) == nil)
    }

    @Test func aLateKeyReportFromAClosedWindowChangesNothing() {
        let (store, a, b, meet, _) = twoWindows()
        store.windowBecameKey(b)
        store.unregisterWindow(b)
        store.windowBecameKey(a)
        store.windowBecameKey(b)
        #expect(store.keyWindowID == a)
        #expect(store.selectedItemID == meet.id)
        #expect(store.focusedSpaceByWindow[b] == nil, "it is not registered again by the report")
    }

    @Test func aWindowRegisteredAgainIsOpen() {
        let (store, a, b, meet, mail) = twoWindows()
        store.unregisterWindow(b)
        store.registerWindow(b)
        #expect(store.closedWindows.isEmpty)
        store.windowBecameKey(b)
        store.selectTab(mail.id)
        store.windowBecameKey(a)
        #expect(store.selectedItemID(in: b) == mail.id)
        #expect(store.selectedItemID(in: a) == meet.id)
    }

    /// The rule a closed window is the exception to: a window the store was
    /// never told of (a new window's first frame, a store with one window)
    /// shows the key window's tab.
    @Test func aWindowNeverRegisteredShowsTheKeyWindowsTab() {
        let (store, _, _, meet, _) = twoWindows()
        #expect(store.selectedItemID(in: SidebarWindowID()) == meet.id)
        #expect(store.selectedItemID(in: nil) == meet.id)
    }
}
