import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// The page area of a browser window as far as the keyboard goes: the shown tab's own
/// page view, one per tab, as `BrowserView` has it (`engine.makeView().id(tab.id)`).
/// Showing another tab takes the old page's view out of the window and puts the new in.
private struct ClickTestShownPage: View {
    let model: BrowserViewModel

    var body: some View {
        if let tab = model.selectedTab(in: nil), let engine = model.shownEngine(for: tab) {
            engine.makeView().id(tab.id)
        } else {
            Color.clear
        }
    }
}

/// The same for a private window.
private struct ClickTestPrivatePage: View {
    let window: PrivateWindowModel

    var body: some View {
        window.selectedTab.engine.makeView().id(window.selectedTabID)
    }
}

@MainActor
private func ephemeralPage() -> WKEngine {
    WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true))
}

/// Who has the keyboard in `window`, for a failure's words.
@MainActor
private func keyboardOwner(of window: NSWindow) -> String {
    guard let responder = window.firstResponder else { return "nobody" }
    return responder === window ? "the window itself" : NSStringFromClass(type(of: responder))
}

/// QA, 2026-12-03: with the page holding the keyboard, a click on another tab's row left
/// the keyboard with the window itself, and an arrow key then reached neither the page nor
/// the sidebar. The page that had the keyboard leaves the window with its tab, and nothing
/// gave the next page the keyboard (main did the same).
///
/// Real pages (WebKit's, kept in no profile) in a window off every screen that is never
/// ordered in. No event is posted: a click is the call the row's own click makes.
@MainActor
final class SidebarClickKeyboardTests: XCTestCase {
    @MainActor
    private struct Made {
        let model: BrowserViewModel
        let controller: SidebarListController
        let window: NSWindow
        let favorite: Tab
        let tea: Tab
        let coffee: Tab
        let group: TabGroupReference

        var keys: SidebarRowKeyView { controller.rowKeys }
        var row: UUID? { model.sidebarKeyboardRow(in: nil) }

        /// The page view of a tab, once the tab was loaded.
        func page(_ tab: Tab) -> WKWebView? { (model.shownEngine(for: tab) as? WKEngine)?.webView }

        func hasKeyboard(_ tab: Tab) -> Bool { page(tab).map { window.firstResponder === $0 } ?? false }

        /// A plain click on a tab's row.
        func click(_ tab: Tab) {
            model.handleRowClick(tab.id, in: nil, modifiers: []) { model.selectTab(tab.id) }
        }

        /// The view of `type` in the window, as Tab finds the sidebar's key views.
        func view<V: NSView>(_ type: V.Type) -> V? {
            func search(_ view: NSView) -> V? {
                if let match = view as? V { return match }
                for child in view.subviews { if let match = search(child) { return match } }
                return nil
            }
            return window.contentView.flatMap(search)
        }

        /// The tab the window shows.
        var shown: Tab? { model.selectedTab(in: nil) }

        /// Long enough for every time the model would still ask the page.
        func waitOutTheClick() {
            let asked = Double(BrowserViewModel.pageKeyboardAttempts) * BrowserViewModel.pageKeyboardInterval
            RunLoop.main.run(until: Date().addingTimeInterval(asked + 0.5))
        }
    }

    /// A browser window: one favourite; Today: Tea (shown and loaded), Coffee (not loaded
    /// yet) and the tab group Reading. The sidebar's list on the left, the page on the right.
    private func make() throws -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-sidebar-click-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.engineHost.makeEngineForTesting = { _, _, _, _ in ephemeralPage() }
        // No page of these loads anything from a network.
        func tab(_ kind: Tab.Kind, _ title: String) -> Tab { store.addTab(kind: kind, title: title, url: URL(string: "about:blank")!) }
        let favorite = tab(.favorite, "News")
        let tea = tab(.today, "Tea"), coffee = tab(.today, "Coffee")
        let grouped = tab(.today, "Grouped")
        let group = try XCTUnwrap(store.createTabGroup(name: "Reading", in: store.activeSpaceID, containing: [grouped.id]))
        model.selectTab(tea.id)

        let context = SidebarListCellContext(chrome: ThemeChromeColors(theme: .default, dark: false), window: nil, pager: nil,
                                             colorScheme: .light, tint: .blue)
        let controller = SidebarListController(model: model, spaceID: store.activeSpaceID, context: context)
        controller.reduceMotion = true
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 228, height: 700)
        let page = NSHostingView(rootView: ClickTestShownPage(model: model))
        page.frame = NSRect(x: 228, y: 0, width: 600, height: 700)
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 828, height: 700),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(page)
        model.keyWindowProvider = { [weak window] in window }
        addTeardownBlock { @MainActor in
            controller.invalidate()
            window.close()
        }
        scroll.layoutSubtreeIfNeeded()
        let made = Made(model: model, controller: controller, window: window, favorite: favorite, tea: tea, coffee: coffee, group: group)
        let shown = try XCTUnwrap(made.page(tea), "the shown tab has a page")
        XCTAssertTrue(TestWait.until("Tea's page is in the window") { shown.window === window })
        XCTAssertTrue(window.makeFirstResponder(shown), "and the page has the keyboard")
        XCTAssertTrue(ShortcutRouter.isWebContent(window.firstResponder))
        XCTAssertNil(made.row)
        return made
    }

    // MARK: The page had the keyboard

    func testAClickOnAnotherTabsRowGivesThatTabsPageTheKeyboard() throws {
        let made = try make()
        let tea = try XCTUnwrap(made.page(made.tea))
        XCTAssertNil(made.page(made.coffee), "Coffee has no page yet: the click loads it")

        made.click(made.coffee)
        XCTAssertEqual(made.model.store.selectedTabID, made.coffee.id)
        // The page that had the keyboard leaves the window with its tab …
        XCTAssertTrue(TestWait.until("Tea's page left the window") { tea.window == nil })
        // … and the keyboard is the shown page's, not the bare window's.
        XCTAssertTrue(TestWait.until("Coffee's page has the keyboard", timeout: 5) { made.hasKeyboard(made.coffee) },
                      "after the click the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertNil(made.row, "the sidebar did not take it: no ring")

        // A tab that is already loaded, the same.
        made.click(made.tea)
        XCTAssertTrue(TestWait.until("Tea's page has the keyboard again", timeout: 5) { made.hasKeyboard(made.tea) },
                      "after the click back the keyboard is with \(keyboardOwner(of: made.window))")
        made.waitOutTheClick()
        XCTAssertTrue(made.hasKeyboard(made.tea), "and it stays there")
        XCTAssertNil(made.row)
    }

    func testAClickOnAFavoritesTileGivesItsPageTheKeyboard() throws {
        let made = try make()
        // What the tile's tap does (`FavoriteIconView`).
        made.model.plainSidebarClick(on: made.favorite.id, in: nil) { made.model.selectTab(made.favorite.id) }
        XCTAssertTrue(TestWait.until("the favourite's page has the keyboard", timeout: 5) { made.hasKeyboard(made.favorite) },
                      "after the click the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertNil(made.row)
    }

    func testAClickOnTheShownTabsRowLeavesItsPageTheKeyboard() throws {
        let made = try make()
        made.click(made.tea)
        made.waitOutTheClick()
        XCTAssertTrue(made.hasKeyboard(made.tea))
        XCTAssertNil(made.row)
    }

    // MARK: Nobody had the keyboard

    func testAClickWhileTheWindowItselfHasTheKeyboardGivesItToTheShownPage() throws {
        let made = try make()
        XCTAssertTrue(made.window.makeFirstResponder(nil))
        XCTAssertTrue(made.window.firstResponder === made.window, "nobody has the keyboard")
        // A tab group's row opens and closes: the shown tab stays, and its page takes the keyboard.
        made.model.handleRowClick(made.group.id, in: nil, modifiers: []) { made.model.toggleTabGroupExpanded(made.group.id) }
        XCTAssertTrue(TestWait.until("the shown page has the keyboard", timeout: 5) { made.hasKeyboard(made.tea) },
                      "after the click the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertEqual(made.model.store.selectedTabID, made.tea.id)
    }

    // MARK: The sidebar had the keyboard

    func testAClickWhileTheSidebarHasTheKeyboardMovesTheRingAndTheSidebarKeepsIt() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.tea.id))
        XCTAssertTrue(made.window.firstResponder === made.keys, "the ring is showing")

        made.click(made.coffee)
        XCTAssertEqual(made.row, made.coffee.id, "the ring went to the clicked row")
        XCTAssertTrue(made.window.firstResponder === made.keys)
        // Its tab shows, and its page does not take the keyboard as it comes in.
        XCTAssertTrue(TestWait.until("Coffee's page is in the window") { made.page(made.coffee)?.window === made.window })
        made.waitOutTheClick()
        XCTAssertTrue(made.window.firstResponder === made.keys, "the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertEqual(made.row, made.coffee.id)
        // The arrow keys go on from the clicked row: Tea's row is the one next to it.
        let stops = made.controller.keyboardStops().rows.map(\.id)
        let clicked = try XCTUnwrap(stops.firstIndex(of: made.coffee.id)), other = try XCTUnwrap(stops.firstIndex(of: made.tea.id))
        XCTAssertEqual(abs(clicked - other), 1)
        made.keys.keyDown(with: KeyboardTestKeys.event(other < clicked ? KeyboardTestKeys.up : KeyboardTestKeys.down))
        XCTAssertEqual(made.row, made.tea.id)
        XCTAssertEqual(made.model.store.selectedTabID, made.coffee.id, "moving the ring shows no other tab")
    }

    // MARK: Tab had left the page: a sidebar key view has the keyboard and shows nothing

    /// QA, 2026-12-03: click on the page, press Tab, click another tab's row. The row key
    /// view had the keyboard with no row and no ring, the click showed the tab, and the
    /// keyboard stayed where no key did anything visible.
    func testAClickAfterTabLeftThePageGivesTheClickedTabsPageTheKeyboard() throws {
        let made = try make()
        // What Tab from the page's last field does: the list's key view is next in the loop.
        XCTAssertTrue(made.window.makeFirstResponder(made.keys))
        XCTAssertNil(made.row, "the sidebar has the keyboard with no row: nothing shows it")
        XCTAssertTrue(BrowserViewModel.keyboardIsNobodys(in: made.window))

        made.click(made.coffee)
        XCTAssertEqual(made.model.store.selectedTabID, made.coffee.id)
        XCTAssertTrue(TestWait.until("Coffee's page has the keyboard", timeout: 5) { made.hasKeyboard(made.coffee) },
                      "after the click the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertNil(made.row, "no ring: the page has the keyboard")
        made.waitOutTheClick()
        XCTAssertTrue(made.hasKeyboard(made.coffee), "and it stays there")
    }

    func testAClickOnTheShownTabsRowOrATileAfterTabGivesThePageTheKeyboard() throws {
        let made = try make()
        XCTAssertTrue(made.window.makeFirstResponder(made.keys))
        made.click(made.tea)
        XCTAssertTrue(TestWait.until("Tea's page has the keyboard", timeout: 5) { made.hasKeyboard(made.tea) },
                      "after the click on the shown tab's row the keyboard is with \(keyboardOwner(of: made.window))")

        XCTAssertTrue(made.window.makeFirstResponder(made.keys))
        made.model.plainSidebarClick(on: made.favorite.id, in: nil) { made.model.selectTab(made.favorite.id) }
        XCTAssertTrue(TestWait.until("the favourite's page has the keyboard", timeout: 5) { made.hasKeyboard(made.favorite) },
                      "after the click on a tile the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertNil(made.row)
    }

    /// The second stop Tab makes in the sidebar: the selection's key view, with nothing selected.
    func testTheSelectionsKeyViewWithNothingSelectedIsNobody() throws {
        let made = try make()
        let selection = try XCTUnwrap(made.view(SidebarSelectionKeyView.self), "the list has a key view for its selection")
        XCTAssertTrue(made.window.makeFirstResponder(selection))
        XCTAssertTrue(BrowserViewModel.keyboardIsNobodys(in: made.window), "nothing is selected: this view shows nothing")
        made.click(made.coffee)
        XCTAssertTrue(TestWait.until("Coffee's page has the keyboard", timeout: 5) { made.hasKeyboard(made.coffee) },
                      "after the click the keyboard is with \(keyboardOwner(of: made.window))")

        // With rows selected the keyboard is the selection's (⌘C copies their links, Esc drops them).
        _ = made.model.handleSelectionClick(on: made.tea.id, in: nil, modifiers: .command)
        XCTAssertNotNil(made.model.store.multiSelection(in: nil))
        XCTAssertTrue(made.window.makeFirstResponder(selection))
        XCTAssertFalse(BrowserViewModel.keyboardIsNobodys(in: made.window))
    }

    /// ↓ still starts the ring from the stop Tab reached: the way into the sidebar by keys stays.
    func testAnArrowKeyAfterTabStillStartsTheRing() throws {
        let made = try make()
        XCTAssertTrue(made.window.makeFirstResponder(made.keys))
        made.keys.keyDown(with: KeyboardTestKeys.event(KeyboardTestKeys.down))
        XCTAssertNotNil(made.row, "the ring is on a row")
        XCTAssertFalse(BrowserViewModel.keyboardIsNobodys(in: made.window), "and the sidebar has the keyboard for all to see")
        made.waitOutTheClick()
        XCTAssertTrue(made.window.firstResponder === made.keys, "nothing took it from the sidebar")
    }

    // MARK: A tab shown without a click

    /// QA, 2026-12-03: with a page holding the keyboard, ⌥⌘↓ showed the next tab and the
    /// keyboard was the bare window's. The same for every way a tab shows without a click.
    func testATabShownByNextAndPreviousTabTakesTheKeyboard() throws {
        let made = try make()
        // Coffee has a page too, so both ways show a loaded tab.
        made.click(made.coffee)
        XCTAssertTrue(TestWait.until("Coffee's page has the keyboard", timeout: 5) { made.hasKeyboard(made.coffee) })

        made.model.selectNextTab()
        var shown = try XCTUnwrap(made.shown)
        XCTAssertNotEqual(shown.id, made.coffee.id, "⌥⌘↓ showed another tab")
        XCTAssertTrue(TestWait.until("the tab ⌥⌘↓ showed has the keyboard", timeout: 5) { made.hasKeyboard(shown) },
                      "after ⌥⌘↓ the keyboard is with \(keyboardOwner(of: made.window))")

        made.model.selectPreviousTab()
        shown = try XCTUnwrap(made.shown)
        XCTAssertEqual(shown.id, made.coffee.id, "⌥⌘↑ went back")
        XCTAssertTrue(TestWait.until("the tab ⌥⌘↑ showed has the keyboard", timeout: 5) { made.hasKeyboard(shown) },
                      "after ⌥⌘↑ the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertNil(made.row, "the sidebar took nothing")
    }

    func testATabShownByItsNumberTheSwitcherOrACloseTakesTheKeyboard() throws {
        let made = try make()
        made.click(made.coffee)
        XCTAssertTrue(TestWait.until("Coffee's page has the keyboard", timeout: 5) { made.hasKeyboard(made.coffee) })

        // ⌘1: the first row, the favourite.
        made.model.selectItem(atPosition: 1)
        var shown = try XCTUnwrap(made.shown)
        XCTAssertNotEqual(shown.id, made.coffee.id, "⌘1 showed another tab")
        XCTAssertTrue(TestWait.until("the tab ⌘1 showed has the keyboard", timeout: 5) { made.hasKeyboard(shown) },
                      "after ⌘1 the keyboard is with \(keyboardOwner(of: made.window))")

        // ⌃Tab, Control let go on Coffee.
        made.model.tabSwitcher = TabSwitcherSession(items: made.model.store.recentTabSwitcherItems(), forward: true)
        XCTAssertNotNil(made.model.tabSwitcher, "the switcher is open")
        made.model.selectTabSwitcherItem(made.coffee.id)
        XCTAssertEqual(made.model.store.selectedTabID, made.coffee.id)
        XCTAssertTrue(TestWait.until("the tab ⌃Tab showed has the keyboard", timeout: 5) { made.hasKeyboard(made.coffee) },
                      "after ⌃Tab the keyboard is with \(keyboardOwner(of: made.window))")

        // ⌘W: Coffee closes, and the tab shown in its place has the keyboard.
        made.model.closeSelectedTab()
        XCTAssertNil(made.model.store.tab(withID: made.coffee.id))
        shown = try XCTUnwrap(made.shown, "another tab shows after ⌘W")
        XCTAssertTrue(TestWait.until("the tab shown after ⌘W has the keyboard", timeout: 5) { made.hasKeyboard(shown) },
                      "after ⌘W the keyboard is with \(keyboardOwner(of: made.window))")
    }

    func testASwitchOfSpaceGivesTheSpacesShownTabTheKeyboard() throws {
        let made = try make()
        let store = made.model.store
        let first = store.activeSpaceID
        let other = store.addSpace(name: "Other", profileID: store.activeProfileID)
        let away = store.addTab(kind: .today, title: "Away", url: URL(string: "about:blank")!, in: other.id)
        made.model.selectSpace(other.id)
        made.model.selectTab(away.id)
        XCTAssertEqual(store.activeSpaceID, other.id)
        XCTAssertEqual(store.selectedTabID, away.id)
        XCTAssertTrue(TestWait.until("Away's page has the keyboard", timeout: 5) { made.hasKeyboard(away) },
                      "in the other space the keyboard is with \(keyboardOwner(of: made.window))")

        made.model.selectSpace(first)
        XCTAssertEqual(store.selectedTabID, made.tea.id, "the first space shows the tab it showed last")
        XCTAssertTrue(TestWait.until("Tea's page has the keyboard after the switch", timeout: 5) { made.hasKeyboard(made.tea) },
                      "after the switch of space the keyboard is with \(keyboardOwner(of: made.window))")

        made.model.selectSpace(other.id)
        XCTAssertTrue(TestWait.until("Away's page has the keyboard after the switch back", timeout: 5) { made.hasKeyboard(away) },
                      "after the switch back the keyboard is with \(keyboardOwner(of: made.window))")
    }

    func testTheSidebarsRingAndAFieldKeepTheKeyboardWhenAnotherTabShowsWithoutAClick() throws {
        let made = try make()
        XCTAssertTrue(made.model.holdKeyboard(onSidebarRow: made.tea.id))
        made.model.selectNextTab()
        let shown = try XCTUnwrap(made.shown)
        XCTAssertTrue(TestWait.until("the next tab's page is in the window") { made.page(shown)?.window === made.window })
        made.waitOutTheClick()
        XCTAssertTrue(made.window.firstResponder === made.keys, "the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertEqual(made.row, made.tea.id, "the ring stays on its row")

        let field = NSTextField(frame: NSRect(x: 240, y: 10, width: 200, height: 24))
        made.window.contentView?.addSubview(field)
        XCTAssertTrue(made.window.makeFirstResponder(field))
        made.model.selectPreviousTab()
        XCTAssertTrue(TestWait.until("Tea's page is back in the window") { made.page(made.tea)?.window === made.window })
        made.waitOutTheClick()
        XCTAssertTrue(made.window.firstResponder is NSText, "the keyboard is with \(keyboardOwner(of: made.window))")
    }

    /// Showing the same tab again asks nothing: a window that has the keyboard itself for
    /// a reason of its own keeps it while nothing else shows.
    func testNothingIsAskedWhileTheSameTabShows() throws {
        let made = try make()
        made.model.loadSelectedIfNeeded()
        made.waitOutTheClick()
        XCTAssertTrue(made.window.makeFirstResponder(nil))
        made.model.loadSelectedIfNeeded()
        made.waitOutTheClick()
        XCTAssertTrue(made.window.firstResponder === made.window, "the keyboard is with \(keyboardOwner(of: made.window))")
    }

    // MARK: Something else had the keyboard

    func testAFieldThatHasTheKeyboardKeepsItThroughAClick() throws {
        let made = try make()
        let field = NSTextField(frame: NSRect(x: 240, y: 10, width: 200, height: 24))
        made.window.contentView?.addSubview(field)
        XCTAssertTrue(made.window.makeFirstResponder(field))
        XCTAssertTrue(made.window.firstResponder is NSText, "a field is being typed in")

        made.click(made.coffee)
        XCTAssertTrue(TestWait.until("Coffee's page is in the window") { made.page(made.coffee)?.window === made.window })
        made.waitOutTheClick()
        XCTAssertTrue(made.window.firstResponder is NSText, "the keyboard is with \(keyboardOwner(of: made.window))")
    }

    func testADialogOverTheShownPageKeepsTheKeyboardFromIt() throws {
        let made = try make()
        made.click(made.coffee)
        // Coffee's page opens a dialog as it shows: the keyboard is the dialog's, so the
        // page under it is not handed the keyboard (`PagePromptViews`).
        let coffee = try XCTUnwrap(made.model.shownEngine(for: made.coffee))
        coffee.pagePrompts.presentDialog(JavaScriptDialogRequest(id: 1, kind: .alert, message: "m", origin: "https://a.test")) { _ in }
        XCTAssertTrue(TestWait.until("Coffee's page is in the window") { made.page(made.coffee)?.window === made.window })
        made.waitOutTheClick()
        XCTAssertFalse(made.hasKeyboard(made.coffee), "the keyboard is with \(keyboardOwner(of: made.window))")
    }

    func testOnlyTheLatestClickStillHandsOverTheKeyboard() throws {
        let made = try make()
        made.click(made.coffee)
        made.click(made.tea)
        XCTAssertTrue(TestWait.until("Tea's page has the keyboard", timeout: 5) { made.hasKeyboard(made.tea) })
        made.waitOutTheClick()
        XCTAssertTrue(made.hasKeyboard(made.tea), "the first click's asking ended with the second")
    }

    // MARK: A private window

    func testAClickOnAPrivateWindowsRowGivesItsPageTheKeyboardOrMovesTheRing() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-private-click-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let engines = [ephemeralPage(), ephemeralPage()]
        let privateWindow = PrivateWindowModel(session: UUID(), parentProfileID: store.activeProfileID, tab: PrivateTab(engine: engines[0]))
        privateWindow.add(PrivateTab(engine: engines[1]), select: false)
        model.privateWindows[privateWindow.id] = privateWindow
        let tabs = privateWindow.tabs

        let keyboard = PrivateSidebarKeyboard(model: model, window: privateWindow)
        let page = NSHostingView(rootView: ClickTestPrivatePage(window: privateWindow))
        page.frame = NSRect(x: 228, y: 0, width: 600, height: 600)
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 828, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(keyboard.keys)
        window.contentView?.addSubview(page)
        privateWindow.hostWindow = window
        addTeardownBlock { @MainActor in
            keyboard.invalidate()
            window.close()
        }
        func hasKeyboard(_ index: Int) -> Bool { window.firstResponder === engines[index].webView }
        var row: UUID? { model.sidebarKeyboardRow(in: privateWindow.sidebarID) }
        XCTAssertTrue(TestWait.until("the first tab's page is in the window") { engines[0].webView.window === window })
        XCTAssertTrue(window.makeFirstResponder(engines[0].webView), "the page has the keyboard")

        // The page had the keyboard: the clicked tab's page has it after.
        model.clickPrivateTabRow(tabs[1].id, in: privateWindow)
        XCTAssertEqual(privateWindow.selectedTabID, tabs[1].id)
        XCTAssertTrue(TestWait.until("the second tab's page has the keyboard", timeout: 5) { hasKeyboard(1) },
                      "after the click the keyboard is with \(keyboardOwner(of: window))")
        XCTAssertNil(row)
        XCTAssertNil(model.sidebarKeyboardRow(in: nil), "the browser window's sidebar has no part in it")

        // The sidebar had the keyboard: the ring goes to the clicked row and stays.
        XCTAssertEqual(keyboard.holdKeyboard(onRow: tabs[1].id), .held)
        model.clickPrivateTabRow(tabs[0].id, in: privateWindow)
        XCTAssertEqual(row, tabs[0].id)
        XCTAssertTrue(TestWait.until("the first tab's page is back in the window") { engines[0].webView.window === window })
        RunLoop.main.run(until: Date().addingTimeInterval(Double(BrowserViewModel.pageKeyboardAttempts) * BrowserViewModel.pageKeyboardInterval + 0.5))
        XCTAssertTrue(window.firstResponder === keyboard.keys, "the keyboard is with \(keyboardOwner(of: window))")
        XCTAssertEqual(row, tabs[0].id)
    }

    // MARK: A private window: tabs shown without a click, and Return in its address field

    @MainActor
    private struct MadePrivate {
        let model: BrowserViewModel
        let privateWindow: PrivateWindowModel
        let window: NSWindow
        let engines: [WKEngine]
        let field: NSTextField

        func hasKeyboard(_ index: Int) -> Bool { window.firstResponder === engines[index].webView }
        func waitOut() {
            RunLoop.main.run(until: Date().addingTimeInterval(Double(BrowserViewModel.pageKeyboardAttempts) * BrowserViewModel.pageKeyboardInterval + 0.5))
        }
    }

    /// A private window with two tabs, the first shown with the keyboard in its page, and
    /// a text field standing for the window's address field.
    private func makePrivate() throws -> MadePrivate {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-private-keys-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let engines = [ephemeralPage(), ephemeralPage()]
        let privateWindow = PrivateWindowModel(session: UUID(), parentProfileID: store.activeProfileID, tab: PrivateTab(engine: engines[0]))
        privateWindow.add(PrivateTab(engine: engines[1]), select: false)
        model.privateWindows[privateWindow.id] = privateWindow

        let page = NSHostingView(rootView: ClickTestPrivatePage(window: privateWindow))
        page.frame = NSRect(x: 228, y: 0, width: 600, height: 600)
        let field = NSTextField(frame: NSRect(x: 10, y: 560, width: 200, height: 24))
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 828, height: 600),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(page)
        privateWindow.hostWindow = window
        addTeardownBlock { @MainActor in window.close() }
        let made = MadePrivate(model: model, privateWindow: privateWindow, window: window, engines: engines, field: field)
        XCTAssertTrue(TestWait.until("the first tab's page is in the window") { engines[0].webView.window === window })
        XCTAssertTrue(window.makeFirstResponder(engines[0].webView), "the page has the keyboard")
        return made
    }

    func testAPrivateWindowsTabShownWithoutAClickTakesTheKeyboard() throws {
        let made = try makePrivate()
        let tabs = made.privateWindow.tabs
        // ⌥⌘↓ and ⌃Tab in a private window (`selectNextTab`, `cycleTabHistory`).
        made.privateWindow.selectTab(offset: 1)
        XCTAssertEqual(made.privateWindow.selectedTabID, tabs[1].id)
        XCTAssertTrue(TestWait.until("the second tab's page has the keyboard", timeout: 5) { made.hasKeyboard(1) },
                      "after ⌥⌘↓ the keyboard is with \(keyboardOwner(of: made.window))")
        // ⌘1.
        made.privateWindow.selectTab(atPosition: 1)
        XCTAssertTrue(TestWait.until("the first tab's page has the keyboard", timeout: 5) { made.hasKeyboard(0) },
                      "after ⌘1 the keyboard is with \(keyboardOwner(of: made.window))")
        // ⌘W: the first tab closes and the one left has the keyboard.
        made.model.closePrivateTab(tabs[0].id, in: made.privateWindow)
        XCTAssertEqual(made.privateWindow.tabs.map(\.id), [tabs[1].id])
        XCTAssertTrue(TestWait.until("the tab left has the keyboard", timeout: 5) { made.hasKeyboard(1) },
                      "after ⌘W the keyboard is with \(keyboardOwner(of: made.window))")
        XCTAssertNil(made.model.sidebarKeyboardRow(in: made.privateWindow.sidebarID))
    }

    /// QA, 2026-12-03: Return in a private window's address field loaded the page and left
    /// the keyboard with the window itself.
    func testReturnInAPrivateWindowsAddressFieldGivesThePageTheKeyboard() throws {
        let made = try makePrivate()
        XCTAssertTrue(made.window.makeFirstResponder(made.field))
        XCTAssertTrue(made.window.firstResponder is NSText, "the address is being typed")
        made.privateWindow.addressText = "about:blank"

        made.model.submitPrivateAddress(in: made.privateWindow)
        XCTAssertNil(made.privateWindow.addressError)
        XCTAssertTrue(TestWait.until("the page has the keyboard", timeout: 5) { made.hasKeyboard(0) },
                      "after Return the keyboard is with \(keyboardOwner(of: made.window))")
        made.waitOut()
        XCTAssertTrue(made.hasKeyboard(0), "and it stays there")
    }

    func testAnAddressThatCannotBeReadKeepsTheKeyboardInTheField() throws {
        let made = try makePrivate()
        XCTAssertTrue(made.window.makeFirstResponder(made.field))
        made.privateWindow.addressText = "   "

        made.model.submitPrivateAddress(in: made.privateWindow)
        XCTAssertNotNil(made.privateWindow.addressError, "nothing to load")
        made.waitOut()
        XCTAssertTrue(made.window.firstResponder is NSText, "the keyboard is with \(keyboardOwner(of: made.window))")
    }

    /// The fields say what Return does through the model, so both of them do it (the
    /// sidebar's field and a popup's header field).
    func testBothPrivateAddressFieldsSubmitThroughTheModel() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc/Private")
        for file in ["PrivateBrowserView.swift", "PrivateWindow.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains("model.submitPrivateAddress(in: window)"), "\(file): Return in the address field goes through the model")
            XCTAssertFalse(text.contains("window.submitAddress("), "\(file): no field submits past the model")
        }
    }
}
