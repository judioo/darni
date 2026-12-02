import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Records what would go to iCloud.
private final class RecordingSyncEngine: SyncEngine, @unchecked Sendable {
    var status: SyncEngineStatus = .local
    var onStatusChange: (@Sendable (SyncEngineStatus) -> Void)?
    var pushed: [SidebarJournalEntry] = []
    func start() {}
    func stop() {}
    func push(_ entries: [SidebarJournalEntry]) { pushed += entries }
    func pull(since sequence: UInt64) async throws -> SyncPullResult { throw CancellationError() }
}

/// A window the shell would host a private window in: never shown, and it
/// records a close request as the shell's window delegate would see one.
private final class HostWindow: NSWindow {
    var closeRequests = 0
    override func performClose(_ sender: Any?) { closeRequests += 1 }
}

/// Owner, 2026-11-30: a private window is a browser window of its own, with
/// a sidebar, so several tabs can be open in one private session.
@MainActor
final class PrivateWindowTabsTests: XCTestCase {
    private var sync = RecordingSyncEngine()
    private var sidebarFile = URL(fileURLWithPath: "/dev/null")

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        store.selectTab(store.addTab(kind: .today, title: "Start", url: URL(string: "https://a.test")!).id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-private-tabs-\(UUID().uuidString)")
        sidebarFile = directory.appendingPathComponent("sidebar.json")
        sync = RecordingSyncEngine()
        return BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: sidebarFile),
                                syncEngine: sync, faviconStore: FaviconStore(directory: nil))
    }

    private func host(_ window: PrivateWindowModel, key model: BrowserViewModel) -> HostWindow {
        let host = HostWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        window.hostWindow = host
        model.keyWindowProvider = { host }
        addTeardownBlock { @MainActor in host.close() }
        return host
    }

    /// The page's own `window.close()`, as the engine reports it (reason 1).
    private func pageClosedItself(_ model: BrowserViewModel, _ engine: AnyObject) {
        model.pageClosed(engine, PageClose(reason: 1, requestedByShell: false))
    }

    private func dataStore(_ tab: PrivateTab) throws -> WKWebsiteDataStore {
        try XCTUnwrap(tab.engine as? WKEngine).webView.configuration.websiteDataStore
    }

    private func adoptedEngine(session: UUID) -> WKEngine {
        WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true), privateSession: session)
    }

    // MARK: One session per window

    func testTheTabsOfAWindowShareItsSessionAndTwoWindowsDoNot() async throws {
        let model = makeModel()
        let first = model.openPrivateWindow()
        let second = model.openPrivateTab(in: first)
        let third = model.openPrivateTab(in: first, select: false)
        let other = model.openPrivateWindow()
        XCTAssertEqual(first.tabs.count, 3)
        XCTAssertNotEqual(first.session, other.session, "⇧⌘N starts a new session")

        let store = try dataStore(first.tabs[0])
        XCTAssertFalse(store.isPersistent, "nothing of a private session is on disk")
        XCTAssertTrue(try dataStore(second) === store && dataStore(third) === store, "every tab of the window is on the window's one store")
        XCTAssertFalse(try dataStore(other.tabs[0]) === store, "another private window has a session of its own")
        for tab in first.tabs + other.tabs {
            XCTAssertEqual(tab.engine.pagePrompts.privateSession, tab === other.tabs[0] ? other.session : first.session)
        }

        // A cookie set through the first tab's store is the second tab's too, and not the other window's.
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.name: "darni_private", .value: "one", .domain: "private.test", .path: "/"]))
        await store.httpCookieStore.setCookie(cookie)
        let inSecondTab = await (try dataStore(second)).httpCookieStore.allCookies()
        let inOtherWindow = await (try dataStore(other.tabs[0])).httpCookieStore.allCookies()
        XCTAssertTrue(inSecondTab.contains { $0.name == "darni_private" }, "a cookie set in tab 1 is visible in tab 2")
        XCTAssertFalse(inOtherWindow.contains { $0.name == "darni_private" }, "and not in a second private window")
    }

    func testANewTabIsSelectedGoesLastAndABackgroundOneStaysBehind() {
        let model = makeModel()
        let window = model.openPrivateWindow()
        let start = window.selectedTabID
        let second = model.openPrivateTab(in: window)
        XCTAssertEqual(window.selectedTabID, second.id)
        XCTAssertTrue(window.engine === second.engine, "the window's commands act on the selected tab's page")
        let background = model.openPrivateTab(in: window, select: false)
        XCTAssertEqual(window.selectedTabID, second.id, "⌘-click leaves the new tab in the background")
        XCTAssertEqual(window.tabs.map(\.id), [start, second.id, background.id], "new tabs go to the end of the list")
    }

    // MARK: Links and popups

    func testALinkThatOpensANewTabLandsInItsOpenersWindow() throws {
        let model = makeModel()
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        let window = model.openPrivateWindow()
        let elsewhere = model.openPrivateWindow()
        let opener = window.engine

        let foreground = adoptedEngine(session: window.session)
        let landed = model.openPrivateTabFromPage(session: window.session, parentProfileID: window.parentProfileID,
                                                  opener: opener, engine: foreground)
        XCTAssertTrue(landed === window, "target=_blank opens a tab of the same private window")
        XCTAssertEqual(window.tabs.count, 2)
        XCTAssertTrue(window.engine === foreground, "and shows it")
        XCTAssertEqual(foreground.pagePrompts.privateSession, window.session, "the adopted page is on the window's session")
        XCTAssertEqual(presenter.privateWindows.count, 2, "no new window opened for it")
        XCTAssertEqual(elsewhere.tabs.count, 1, "the other private window is untouched")

        let background = adoptedEngine(session: window.session)
        model.openPrivateTabFromPage(session: window.session, parentProfileID: window.parentProfileID,
                                     opener: opener, engine: background, select: false)
        XCTAssertEqual(window.tabs.count, 3)
        XCTAssertTrue(window.engine === foreground, "a ⌘-clicked link opens behind the page")

        // noopener: the engine names no opener. The session still decides the window.
        let orphan = adoptedEngine(session: window.session)
        let again = model.openPrivateTabFromPage(session: window.session, parentProfileID: window.parentProfileID, opener: nil, engine: orphan)
        XCTAssertTrue(again === window)
        XCTAssertEqual(window.tabs.count, 4)
    }

    func testWhatTheEngineOpenedIsATabUnlessItIsARealPopup() {
        // C-ABI.md: disposition 1 foreground tab, 2 background tab, 3 popup.
        XCTAssertTrue(PrivateTabOpening.opensAsTab(disposition: 1) && PrivateTabOpening.selects(disposition: 1))
        XCTAssertTrue(PrivateTabOpening.opensAsTab(disposition: 2))
        XCTAssertFalse(PrivateTabOpening.selects(disposition: 2), "a background tab is not selected")
        XCTAssertFalse(PrivateTabOpening.opensAsTab(disposition: 3), "window.open() with features keeps a window of its own")
    }

    func testAPopupIsAWindowOfItsOwnOnTheSameSession() {
        let model = makeModel()
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        let window = model.openPrivateWindow()
        let popup = model.openPrivateWindow(session: window.session, parentProfileID: window.parentProfileID,
                                            engine: adoptedEngine(session: window.session))
        XCTAssertEqual(popup.opening, .popup)
        XCTAssertEqual(popup.session, window.session, "a popup joins its opener's session")
        XCTAssertEqual(window.tabs.count, 1, "and is not a tab of its window")
        XCTAssertEqual(presenter.privateWindows.count, 2)

        // With only a popup of the session left, a new-tab link gets a window with a sidebar.
        model.privateWindowClosed(window.id)
        let made = model.openPrivateTabFromPage(session: popup.session, parentProfileID: popup.parentProfileID,
                                                opener: popup.engine, engine: adoptedEngine(session: popup.session))
        XCTAssertFalse(made === popup, "a popup shows one page: it takes no tabs")
        XCTAssertEqual(made.opening, .page)
        XCTAssertEqual(made.session, popup.session)
    }

    // MARK: Closing

    func testClosingATabKeepsTheWindowAndTheSession() {
        let model = makeModel()
        var ended: [UUID] = []
        model.onPrivateSessionEnded = { ended.append($0.session) }
        let window = model.openPrivateWindow()
        let first = window.selectedTabID
        let second = model.openPrivateTab(in: window)
        let third = model.openPrivateTab(in: window)
        window.select(second.id)

        model.closePrivateTab(second.id, in: window)
        XCTAssertEqual(window.tabs.map(\.id), [first, third.id])
        XCTAssertEqual(window.selectedTabID, third.id, "the tab below takes its place")
        XCTAssertNotNil(model.privateWindows[window.id])
        XCTAssertTrue(ended.isEmpty && WebKitProfileStores.hasPrivateSession(window.session), "the session lives on with its other tabs")

        model.closePrivateTab(third.id, in: window)
        XCTAssertEqual(window.selectedTabID, first, "closing the last row selects the one above")
    }

    func testClosingTheLastTabClosesTheWindowAndErasesTheSession() throws {
        let model = makeModel()
        var ended: [UUID] = []
        model.onPrivateSessionEnded = { ended.append($0.session) }
        let window = model.openPrivateWindow()
        let session = window.session
        let scope = SitePermissionStore.ephemeralPrefix + session.uuidString
        let request = PermissionPromptRequest(id: 0, origin: "https://private.test", types: [.geolocation])
        model.sitePermissions.record(.allow, remembered: true, request: request, scope: scope)
        XCTAssertFalse(model.sitePermissions.entries(origin: "https://private.test", scope: scope).isEmpty)
        let store = try dataStore(window.tabs[0])
        let second = model.openPrivateTab(in: window)

        model.closePrivateTab(second.id, in: window)
        XCTAssertTrue(ended.isEmpty)
        model.closePrivateTab(window.selectedTabID, in: window)
        XCTAssertNil(model.privateWindows[window.id], "the last tab takes the window with it")
        XCTAssertEqual(ended, [session], "the session's storage is released once, when its last tab closes")
        XCTAssertFalse(WebKitProfileStores.hasPrivateSession(session), "its WebKit store is the session's no longer")
        XCTAssertTrue(model.sitePermissions.entries(origin: "https://private.test", scope: scope).isEmpty, "what its sites were allowed goes too")
        // A page made for that session id now would start from nothing.
        XCTAssertFalse(adoptedEngine(session: session).webView.configuration.websiteDataStore === store)
        WebKitProfileStores.endPrivateSession(session)
    }

    func testTheSessionEndsWithItsLastWindowNotItsFirst() {
        let model = makeModel()
        var ended: [UUID] = []
        model.onPrivateSessionEnded = { ended.append($0.session) }
        let window = model.openPrivateWindow()
        let popup = model.openPrivateWindow(session: window.session, engine: adoptedEngine(session: window.session))
        model.closePrivateTab(window.selectedTabID, in: window)
        XCTAssertTrue(ended.isEmpty, "a popup of the session is still open")
        model.privateWindowClosed(popup.id)
        XCTAssertEqual(ended, [window.session])
    }

    // MARK: A page that closes itself (window.close())

    func testAPageThatClosesItselfTakesItsRowAndTheLastOneItsWindow() throws {
        let model = makeModel()
        var ended: [UUID] = []
        model.onPrivateSessionEnded = { ended.append($0.session) }
        let sidebarTabs = model.store.displayTabs().map(\.id)
        let visits = model.visitHistory.count
        let window = model.openPrivateWindow()
        let session = window.session
        let first = window.tabs[0]
        let second = model.openPrivateTab(in: window)
        let third = model.openPrivateTab(in: window, select: false)
        XCTAssertEqual(window.selectedTabID, second.id)

        // The selected tab's page calls window.close().
        pageClosedItself(model, second.engine)
        XCTAssertNil(window.tab(withID: second.id), "its row is gone: nothing is left to choose")
        XCTAssertNil(model.privateTab(withID: second.id))
        XCTAssertEqual(window.tabs.map(\.id), [first.id, third.id])
        XCTAssertEqual(window.selectedTabID, third.id, "the window shows the tab below, as after ⌘W")
        XCTAssertNotNil(model.privateWindows[window.id], "the window stays while it has a tab")
        XCTAssertTrue(ended.isEmpty && WebKitProfileStores.hasPrivateSession(session), "and so does its session")
        XCTAssertNil(model.taskManagerPageHolders(sleep: [:])[ObjectIdentifier(second.engine as AnyObject)], "the Task Manager forgets the closed page")

        // A tab behind closes itself: the selection stays.
        pageClosedItself(model, first.engine)
        XCTAssertEqual(window.tabs.map(\.id), [third.id])
        XCTAssertEqual(window.selectedTabID, third.id)

        // Twice for one page (the engine's event and a late one) is once.
        pageClosedItself(model, first.engine)
        XCTAssertEqual(window.tabs.count, 1)

        // The last page closes itself: the window goes, and the session with it, as with ⌘W.
        pageClosedItself(model, third.engine)
        XCTAssertNil(model.privateWindows[window.id], "the last tab's close closes the window")
        XCTAssertEqual(ended, [session], "and ends the session once")
        XCTAssertFalse(WebKitProfileStores.hasPrivateSession(session))

        // Nothing was opened anywhere else to stand in for the closed pages.
        XCTAssertEqual(model.store.displayTabs().map(\.id), sidebarTabs, "no sidebar tab in the profile")
        XCTAssertEqual(model.visitHistory.count, visits)
        XCTAssertTrue(model.privateWindows.isEmpty, "and no other private window")
        // A late close for a page whose window is gone does nothing.
        pageClosedItself(model, third.engine)
        XCTAssertEqual(ended, [session])
    }

    func testTheLastPageClosingItselfClosesTheWindowAsItsCloseButtonDoes() {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let window = model.openPrivateWindow()
        let host = host(window, key: model)
        let second = model.openPrivateTab(in: window)
        pageClosedItself(model, second.engine)
        XCTAssertEqual(host.closeRequests, 0)
        pageClosedItself(model, window.engine)
        XCTAssertEqual(host.closeRequests, 1, "the window is asked to close, so the shell detaches its page first")
    }

    func testOnlyAPageOfAPrivateWindowIsTaken() {
        let model = makeModel()
        let window = model.openPrivateWindow()
        let stranger = WKEngine(context: EngineProfileContext(profileID: UUID()))
        pageClosedItself(model, stranger)
        XCTAssertEqual(window.tabs.count, 1, "a page that is no private tab changes no private window")
        XCTAssertNotNil(model.privateWindows[window.id])
    }

    func testWhichEngineClosesTakeTheRow() {
        // C-ABI.md: closed reason 0 shell, 1 page, 2 engine. The shell marks the closes it asked for.
        XCTAssertFalse(PageClose(reason: 0, requestedByShell: true).isTheModelsToSettle, "the shell's own close has taken the row already")
        XCTAssertTrue(PageClose(reason: 0, requestedByShell: false).isTheModelsToSettle,
                      "reason 0 that the shell did not ask for: an extension's tabs.remove (PK-01)")
        XCTAssertTrue(PageClose(reason: 1, requestedByShell: false).isTheModelsToSettle, "window.close()")
        XCTAssertTrue(PageClose(reason: 2, requestedByShell: false).isTheModelsToSettle, "the engine")
        XCTAssertTrue(PageClose(reason: 1, requestedByShell: true).isTheModelsToSettle, "the page closed itself before the shell's close reached it")
        XCTAssertTrue(PageClose(reason: 7, requestedByShell: false).isTheModelsToSettle, "a reason the shell does not know is still a page gone")
    }

    func testAPrivateTabsPageIsAlwaysOfItsWindowsSession() throws {
        // What a private tab's engine can load, it loads off the record on the window's session:
        // the engine is made for that session and nothing else is ever put behind a row.
        let model = makeModel()
        let window = model.openPrivateWindow()
        let second = model.openPrivateTab(in: window)
        let adopted = adoptedEngine(session: window.session)
        model.openPrivateTabFromPage(session: window.session, parentProfileID: window.parentProfileID, opener: second.engine, engine: adopted)
        let sessionStore = try dataStore(window.tabs[0])
        for tab in window.tabs {
            let engine = try XCTUnwrap(tab.engine as? WKEngine)
            XCTAssertTrue(engine.profileContext.isEphemeral, "a private tab's engine is off the record")
            XCTAssertEqual(engine.pagePrompts.privateSession, window.session)
            XCTAssertEqual(engine.pagePrompts.role, .privateWindow)
            XCTAssertTrue(engine.webView.configuration.websiteDataStore === sessionStore)
            XCTAssertFalse(engine.webView.configuration.websiteDataStore.isPersistent)
        }
    }

    func testCommandWClosesThePrivateTabAndOnTheLastOneTheWindow() {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let sidebarTabs = model.store.displayTabs().map(\.id)
        let window = model.openPrivateWindow()
        let host = host(window, key: model)
        let second = model.openPrivateTab(in: window)
        XCTAssertEqual(model.closeTabMenuTitle, "Close Tab", "a private tab is closed, not archived")

        model.closeSelectedTabOrPrivateWindow()
        XCTAssertNil(window.tab(withID: second.id), "⌘W closes the selected private tab")
        XCTAssertEqual(window.tabs.count, 1)
        XCTAssertEqual(host.closeRequests, 0, "the window stays while it has a tab")
        XCTAssertEqual(model.store.displayTabs().map(\.id), sidebarTabs, "and the sidebar's selected tab is not what closed")

        model.closeSelectedTabOrPrivateWindow()
        XCTAssertEqual(host.closeRequests, 1, "⌘W on the last tab closes the window, as its close button does")
        // The shell's window delegate, on the close.
        model.privateWindowClosed(window.id)
        XCTAssertTrue(model.privateWindows.isEmpty)
    }

    // MARK: Nothing is kept

    func testNothingOfAPrivateWindowReachesTheStoreTheArchiveHistoryOrSync() {
        let model = makeModel()
        let store = model.store
        let tabs = store.displayTabs().map(\.id)
        let journal = store.mutationJournal.snapshotTail()
        let archived = store.archivedTabs.count
        let visits = model.visitHistory.count
        let selected = store.selectedTabID

        let window = model.openPrivateWindow(url: URL(string: "https://private.test/one")!)
        let second = model.openPrivateTab(in: window, url: URL(string: "https://private.test/two")!)
        model.openPrivateTabFromPage(session: window.session, parentProfileID: window.parentProfileID, opener: window.engine,
                                     engine: adoptedEngine(session: window.session))
        window.select(second.id)
        window.selectTab(offset: 1)
        model.closePrivateTab(second.id, in: window)
        XCTAssertNotNil(model.privateTab(withID: window.selectedTabID), "a private tab is found by its page id while it is open")
        XCTAssertNil(store.tab(withID: window.selectedTabID), "and it is no tab of the sidebar's store")
        model.privateWindowClosed(window.id)
        // Everything the shell saves is on disk when this returns (sidebar.json, History.json, …).
        model.prepareForQuit()

        XCTAssertEqual(store.displayTabs().map(\.id), tabs, "no private tab is a sidebar tab")
        XCTAssertEqual(store.selectedTabID, selected)
        XCTAssertEqual(store.archivedTabs.count, archived, "a closed private tab is not archived")
        let after = store.mutationJournal.snapshotTail()
        XCTAssertEqual(after.tail.count, journal.tail.count, "nothing is journalled for iCloud")
        XCTAssertEqual(after.lastFlushedSequence, journal.lastFlushedSequence)
        XCTAssertTrue(sync.pushed.isEmpty, "nothing is pushed to sync")
        XCTAssertEqual(model.visitHistory.count, visits, "no visit is recorded")
        let directory = sidebarFile.deletingLastPathComponent()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            guard let saved = try? Data(contentsOf: directory.appendingPathComponent(name)) else { continue }
            XCTAssertNil(saved.range(of: Data("private.test".utf8)), "\(name) names a private page")
        }
        try? FileManager.default.removeItem(at: directory)
        XCTAssertNil(model.privateTab(withID: second.id))
        XCTAssertFalse(model.taskManagerPageHolders(sleep: [:]).values.contains { $0 == .page(.privateWindow) },
                       "the Task Manager lists no private tab once its window has closed")
    }

    func testTheTaskManagerListsEveryPrivateTabWhileItIsOpen() {
        let model = makeModel()
        let window = model.openPrivateWindow()
        let second = model.openPrivateTab(in: window)
        var holders = model.taskManagerPageHolders(sleep: [:])
        XCTAssertEqual(holders[ObjectIdentifier(window.tabs[0].engine as AnyObject)], .page(.privateWindow))
        XCTAssertEqual(holders[ObjectIdentifier(second.engine as AnyObject)], .page(.privateWindow), "the tab behind is a private tab too")
        model.closePrivateTab(second.id, in: window)
        holders = model.taskManagerPageHolders(sleep: [:])
        XCTAssertNil(holders[ObjectIdentifier(second.engine as AnyObject)], "a closed private tab is forgotten")
    }

    // MARK: Shortcuts

    func testShortcutsGoToThePrivateWindowWhenItIsKey() {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let sidebarSelection = model.store.selectedTabID
        let sidebarTabs = model.store.displayTabs().count
        let window = model.openPrivateWindow()
        _ = host(window, key: model)
        let first = window.selectedTabID

        // ⌘T: a private tab in this window, the keyboard in its address field. Never the command bar.
        let focus = window.addressFocusRequest
        model.newTab()
        XCTAssertEqual(window.tabs.count, 2, "⌘T opens a private tab in the key private window")
        XCTAssertEqual(window.addressFocusRequest, focus + 1, "with its address field focused")
        XCTAssertFalse(model.isCommandBarPresented, "the command bar, with the profile's history and tabs, does not open")
        XCTAssertEqual(model.store.displayTabs().count, sidebarTabs)
        let second = window.selectedTabID
        XCTAssertNotEqual(second, first)
        model.newTab()
        let third = window.selectedTabID

        // ⌘L.
        model.focusLocation()
        XCTAssertEqual(window.addressFocusRequest, focus + 3)
        XCTAssertFalse(model.isCommandBarPresented)

        // ⌃Tab and ⌃⇧Tab step through its tabs, round the ends.
        model.cycleRecentTabs(forward: true, controlHeld: true)
        XCTAssertEqual(window.selectedTabID, first, "⌃Tab from the last tab goes to the first")
        model.cycleRecentTabs(forward: false, controlHeld: true)
        XCTAssertEqual(window.selectedTabID, third, "⌃⇧Tab goes back")
        XCTAssertNil(model.tabSwitcher, "the browser windows' switcher card does not open")

        // ⌘1…⌘9.
        model.selectItem(atPosition: 2)
        XCTAssertEqual(window.selectedTabID, second)
        model.selectItem(atPosition: 1)
        XCTAssertEqual(window.selectedTabID, first)
        model.selectItem(atPosition: 9)
        XCTAssertEqual(window.selectedTabID, third, "⌘9 is the last tab")
        model.selectItem(atPosition: 7)
        XCTAssertEqual(window.selectedTabID, third, "a position with no tab changes nothing")

        // Next and Previous Tab.
        model.selectPreviousTab()
        XCTAssertEqual(window.selectedTabID, second)
        model.selectNextTab()
        XCTAssertEqual(window.selectedTabID, third)

        // Navigation, zoom and find act on the selected private tab's page.
        XCTAssertTrue(model.navigationEngine === window.engine)
        model.zoom(.zoomIn)
        XCTAssertFalse(PageZoom.isDefault(window.engine.zoomFactor), "⌘= zooms the selected private tab")
        XCTAssertTrue(PageZoom.isDefault(window.tabs[0].engine.zoomFactor), "and no other")

        XCTAssertEqual(model.store.selectedTabID, sidebarSelection, "none of it moved the sidebar's selection")
    }

    func testTheControlTabKeyIsRecognised() {
        XCTAssertTrue(BrowserViewModel.isTabSwitcherKey(type: .keyDown, keyCode: 48, flags: [.control]))
        XCTAssertTrue(BrowserViewModel.isTabSwitcherKey(type: .keyDown, keyCode: 48, flags: [.control, .shift]))
        XCTAssertFalse(BrowserViewModel.isTabSwitcherKey(type: .keyDown, keyCode: 48, flags: [.control, .command]))
        XCTAssertFalse(BrowserViewModel.isTabSwitcherKey(type: .keyDown, keyCode: 48, flags: []))
        // ⌃1 is macOS's desktop switch: never a tab key here.
        XCTAssertFalse(BrowserViewModel.isTabSwitcherKey(type: .keyDown, keyCode: 18, flags: [.control]))
    }

    func testWithABrowserWindowKeyTheShortcutsAreTheSidebars() {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let window = model.openPrivateWindow()
        let other = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        window.hostWindow = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        model.keyWindowProvider = { other }
        XCTAssertNil(model.keyPrivateWindow)
        model.newTab()
        XCTAssertEqual(window.tabs.count, 1, "⌘T in a browser window opens no private tab")
        XCTAssertTrue(model.isCommandBarPresented, "it opens the command bar there, as before")
        model.dismissCommandBar()
    }

    func testCommandTInAPopupOpensAWindowWithASidebarOnItsSession() {
        let model = makeModel()
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        let session = UUID()
        let popup = model.openPrivateWindow(session: session, engine: adoptedEngine(session: session))
        _ = host(popup, key: model)
        model.newTab()
        XCTAssertEqual(popup.tabs.count, 1, "a popup shows one page")
        let made = presenter.privateWindows.last
        XCTAssertEqual(made?.opening, .page)
        XCTAssertEqual(made?.session, session, "the new window is on the popup's session")
    }

    // MARK: The reader

    func testTheReaderBelongsToThePrivateTab() {
        let model = makeModel()
        model.windowPresenter = RecordingWindowPresenter()
        let window = model.openPrivateWindow()
        let second = model.openPrivateTab(in: window)
        XCTAssertEqual(model.readerImageMode(forPage: second.id, engine: second.engine), .off, "a private tab's reader loads no picture")
        XCTAssertTrue(model.privateTab(withID: second.id)?.window === window)
    }

    // MARK: The address

    func testTheAddressFollowsTheSelectedTabAndABlankTabShowsNone() {
        let model = makeModel()
        let window = model.openPrivateWindow()
        XCTAssertEqual(window.addressText, "", "a new private tab shows no about:blank")
        XCTAssertEqual(window.tabs[0].title, "New Tab")
        window.addressText = "typed and not sent"
        let second = model.openPrivateTab(in: window)
        XCTAssertEqual(window.addressText, "", "the new tab starts with an empty field")
        window.addressText = "not an address at all ::"
        window.select(window.tabs[0].id)
        XCTAssertEqual(window.addressText, "", "what was typed in one tab does not follow to another")
        XCTAssertNotEqual(window.selectedTabID, second.id)
    }

    // MARK: The window's view

    func testTheSidebarListsTheWindowsTabsAndNewTab() throws {
        let model = makeModel()
        let window = model.openPrivateWindow()
        model.openPrivateTab(in: window)
        let host = NSHostingView(rootView: PrivateBrowserWindowView(model: model, window: window))
        let offscreen = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1000, height: 700),
                                        styleMask: [.borderless], backing: .buffered, defer: false)
        offscreen.isReleasedWhenClosed = false
        defer { offscreen.close() }
        offscreen.contentView = host
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        settle()
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        _ = host.accessibilityChildren()
        settle()

        XCTAssertTrue(window.hostWindow === offscreen, "the view tells the model which window it is in")
        let named = Self.names(in: host)
        XCTAssertEqual(AccessibilityTree.elements(labelled: "New Tab", in: host, maxDepth: 24).count, 3,
                       "two blank tabs' rows and the New Tab row under them")
        XCTAssertTrue(named.contains("Private window"), "the header with the eyes mark, in \(named)")
        XCTAssertTrue(named.contains("Back (⌘[)") && named.contains("Forward (⌘])"))
        XCTAssertTrue(named.contains("Reload (⌘R, ⇧⌘R ignores the cache)"))
        XCTAssertTrue(named.contains("Address"), "a plain address field")
        XCTAssertTrue(named.contains("Site controls"), "with no site in the tab")
    }

    /// The window as it is drawn, for a look at it: offscreen, in a borderless
    /// window far off any display that is never ordered in. `REARC_PRIVATE_WINDOW_DIR`
    /// names a directory to keep the pictures in.
    func testWindowSnapshots() throws {
        guard let path = ProcessInfo.processInfo.environment["REARC_PRIVATE_WINDOW_DIR"] else {
            throw XCTSkip("set REARC_PRIVATE_WINDOW_DIR to write the private window snapshots")
        }
        let model = makeModel()
        model.extensions.isAvailable = true
        let defaults = UserDefaults(suiteName: "rearc-private-window-snapshots-\(UUID())")!
        ExtensionPins(pinnedIDs: ["a", "b"]).save(to: defaults)
        model.extensions.defaults = defaults
        let window = model.openPrivateWindow()
        model.openPrivateTab(in: window)
        model.openPrivateTab(in: window)
        window.select(window.tabs[1].id)
        for tab in window.tabs {
            model.extensions.setActions([ExtensionActionItem(id: "a", name: "Passwords"), ExtensionActionItem(id: "b", name: "Translate"),
                                         ExtensionActionItem(id: "c", name: "Shield")], for: tab.engine)
        }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for dark in [false, true] {
            let size = NSSize(width: 1100, height: 700)
            let offscreen = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                            styleMask: [.borderless], backing: .buffered, defer: false)
            offscreen.isReleasedWhenClosed = false
            offscreen.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            defer { offscreen.close() }
            let host = NSHostingView(rootView: PrivateBrowserWindowView(model: model, window: window))
            host.sizingOptions = []
            offscreen.contentView = host
            offscreen.setContentSize(size)
            for _ in 0 ..< 3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent(dark ? "private-window-dark.png" : "private-window-light.png"))
            let panel = NSHostingView(rootView: PrivateSiteControlsView(model: model, window: window, engine: window.engine, site: nil) {}
                .background(dark ? Color(white: 0.16) : Color(white: 0.97)))
            offscreen.contentView = panel
            offscreen.setContentSize(NSSize(width: SiteControlCenterView.width + 20, height: 200))
            for _ in 0 ..< 2 {
                panel.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            let panelRep = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
            panel.cacheDisplay(in: panel.bounds, to: panelRep)
            try XCTUnwrap(panelRep.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent(dark ? "private-site-controls-dark.png" : "private-site-controls-light.png"))
        }
    }

    /// What every element under `root` is called: its label, and for a text what it says.
    static func names(in root: Any, maxDepth: Int = 24) -> [String] {
        var names: [String] = []
        func walk(_ root: Any, _ depth: Int) {
            let node = root as AnyObject
            guard depth < maxDepth else { return }
            if let label = node.accessibilityLabel?() as String?, !label.isEmpty { names.append(label) }
            if let element = node as? NSAccessibilityElement {
                if let value = element.accessibilityValue() as? String, !value.isEmpty { names.append(value) }
                if let title = element.accessibilityTitle(), !title.isEmpty { names.append(title) }
            }
            for child in (node.accessibilityChildren?() as [Any]?) ?? [] { walk(child, depth + 1) }
        }
        walk(root, 0)
        return names
    }
}
