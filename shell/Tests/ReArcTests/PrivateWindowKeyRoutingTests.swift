import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A private tab's page that records what a command asked of it.
private final class RoutedEngine: WebEngine, PageSelectionReading {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = false
    var loadProgress = 1.0
    var isCrashed = false
    var canGoBack = true
    var canGoForward = true
    var securityState = WebSecurityState.secure
    var faviconData: Data?
    var pageColor: PageColor?
    var mediaState = WebMediaState.silent
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
    var linkPeekHandler: ((URL) -> Void)?
    var automaticPeekSourceURL: URL?
    var zoomFactor = 1.0
    let pagePrompts = PagePromptCenter()
    var calls: [String] = []

    init(url: URL?, title: String? = nil) {
        currentURL = url
        pageTitle = title
    }

    func load(_ url: URL) { currentURL = url }
    func reload(ignoringCache: Bool) { calls.append(ignoringCache ? "reload-hard" : "reload") }
    func stopLoading() { calls.append("stop") }
    func goBack() { calls.append("back") }
    func goForward() { calls.append("forward") }
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) { calls.append("pip") }
    func setZoomFactor(_ factor: Double) { zoomFactor = factor }
    func makeView() -> AnyView { AnyView(Color.clear) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data {
        calls.append("snapshot")
        return Data()
    }
    func selectedText() async -> String? { nil }
    func scrollSelectionIntoView() async -> Bool {
        calls.append("jump")
        return true
    }
}

/// The owner's recording of build 1615 (2026-12-01): a browser window and a
/// private window side by side; ⌘S in the private window hid and showed the
/// browser window's sidebar, and the private window's could not be hidden.
/// A command with no window of its own went to `store.keyWindowID`, the last
/// browser window that was key. Each command now acts on the window that has
/// the keyboard, or is off there.
@MainActor
final class PrivateWindowKeyRoutingTests: XCTestCase {
    private var pasteboard = NSPasteboard(name: NSPasteboard.Name("darni-private-keys-\(UUID().uuidString)"))

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    private struct Fixture {
        let model: BrowserViewModel
        let presenter: RecordingWindowPresenter
        /// The browser window, and the tab it shows.
        let browser: SidebarWindowID
        let browserHost: NSWindow
        let browserTab: SidebarModel.Tab.ID
        /// The private window, its NSWindow and its first tab's page.
        let window: PrivateWindowModel
        let host: NSWindow
        let engine: RoutedEngine
    }

    private func makeHost() -> NSWindow {
        let host = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in host.close() }
        return host
    }

    /// A browser window showing a tab, and a private window opened from it. Neither is key yet.
    private func fixture(opening: PrivateWindowPlacement.Opening = .page) -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let tab = store.addTab(kind: .today, title: "Browser page", url: URL(string: "https://browser.test/page")!)
        store.selectTab(tab.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-private-keys-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-private-keys-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-private-keys-links-\(UUID().uuidString)")!
        model.linkPasteboard = pasteboard
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter

        // The browser window, as `BrowserView` brings one up.
        let browser = SidebarWindowID()
        model.openSidebarMode(for: browser)
        store.registerWindow(browser)
        let browserHost = makeHost()
        model.noteBrowserWindow(browserHost, id: browser)
        model.windowBecameKey(browser)

        let engine = RoutedEngine(url: URL(string: "https://private.test/secret?utm_source=mail")!, title: "Private page")
        let window = model.openPrivateWindow(engine: engine, opening: opening)
        let host = makeHost()
        window.hostWindow = host
        return Fixture(model: model, presenter: presenter, browser: browser, browserHost: browserHost, browserTab: tab.id,
                       window: window, host: host, engine: engine)
    }

    private func makePrivateKey(_ f: Fixture) {
        let host = f.host
        f.model.keyWindowProvider = { host }
        f.model.privateWindowBecameKey(f.window.id)
    }

    private func makeBrowserKey(_ f: Fixture) {
        let host = f.browserHost
        f.model.keyWindowProvider = { host }
        f.model.windowBecameKey(f.browser)
    }

    // MARK: ⌘S

    func testCommandSInAPrivateWindowHidesItsOwnSidebarAndNotTheBrowserWindows() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        XCTAssertEqual(model.store.keyWindowID, f.browser, "the store's key window is still the browser window: the cause of the bug")
        XCTAssertEqual(model.sidebarCommandTarget, .privateWindow(f.window.sidebarID))
        XCTAssertEqual(model.sidebarMenuTitle, "Hide Sidebar")

        model.toggleSidebar()
        XCTAssertFalse(model.isSidebarVisible(in: f.window.sidebarID), "⌘S hides the private window's sidebar")
        XCTAssertFalse(model.isSidebarLaidOut(in: f.window.sidebarID), "and its page goes wide")
        XCTAssertEqual(model.sidebarVisibility.state(in: f.browser), .shown, "the browser window beside it keeps its sidebar")
        XCTAssertEqual(model.sidebarMenuTitle, "Show Sidebar", "the View menu follows the window that has the keyboard")

        // The recording's presses: the browser window never moves.
        model.toggleSidebar()
        XCTAssertTrue(model.isSidebarVisible(in: f.window.sidebarID), "⌘S again shows it")
        _ = model.executeCommand(.toggleSidebar, commandID: nil)
        XCTAssertFalse(model.isSidebarVisible(in: f.window.sidebarID))
        XCTAssertEqual(model.sidebarVisibility.state(in: f.browser), .shown)
    }

    func testCommandSInABrowserWindowLeavesThePrivateWindowsSidebar() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        makeBrowserKey(f)
        XCTAssertNil(model.keyPrivateWindow)
        XCTAssertEqual(model.sidebarCommandTarget, .browserWindow(f.browser))

        model.toggleSidebar()
        XCTAssertFalse(model.isSidebarVisible(in: f.browser), "⌘S hides the browser window's sidebar")
        XCTAssertEqual(model.sidebarVisibility.state(in: f.window.sidebarID), .shown, "the private window keeps its own")
        XCTAssertEqual(model.sidebarMenuTitle, "Show Sidebar")

        // Back in the private window the title is its own again.
        makePrivateKey(f)
        XCTAssertEqual(model.sidebarMenuTitle, "Hide Sidebar")
        model.toggleSidebar()
        XCTAssertFalse(model.isSidebarVisible(in: f.window.sidebarID))
        XCTAssertFalse(model.isSidebarVisible(in: f.browser), "the browser window stays as its own ⌘S left it")
    }

    func testEachPrivateWindowHasItsOwnSidebar() {
        let f = fixture()
        let model = f.model
        let other = model.openPrivateWindow(engine: RoutedEngine(url: nil))
        other.hostWindow = makeHost()
        makePrivateKey(f)
        model.toggleSidebar()
        XCTAssertFalse(model.isSidebarVisible(in: f.window.sidebarID))
        XCTAssertTrue(model.isSidebarVisible(in: other.sidebarID), "another private window keeps its sidebar")
    }

    func testAPrivateWindowStartsWithItsSidebarShownAndIsForgottenWhenItCloses() {
        let f = fixture()
        let model = f.model
        // The browser window it is opened from has its sidebar hidden.
        makeBrowserKey(f)
        model.toggleSidebar()
        let opened = model.openPrivateWindow()
        XCTAssertTrue(model.sidebarVisibility.isRegistered(opened.sidebarID))
        XCTAssertEqual(model.sidebarVisibility.state(in: opened.sidebarID), .shown,
                       "its address field is in the sidebar: it starts shown whatever the window it came from has")
        model.privateWindowClosed(opened.id)
        XCTAssertFalse(model.sidebarVisibility.isRegistered(opened.sidebarID), "a closed private window's sidebar is forgotten")
    }

    func testCommandSInAPrivatePopupDoesNothing() {
        let f = fixture(opening: .popup)
        let model = f.model
        makePrivateKey(f)
        XCTAssertEqual(model.sidebarCommandTarget, .none, "a popup shows one page: it has no sidebar")
        XCTAssertFalse(model.canToggleSidebar)
        XCTAssertFalse(model.sidebarVisibility.isRegistered(f.window.sidebarID))
        model.toggleSidebar()
        XCTAssertEqual(model.sidebarVisibility.state(in: f.browser), .shown, "and ⌘S there never reaches the browser window")
        XCTAssertFalse(ShellMenus.sidebar(model)[0][0].isEnabledNow, "the menu item is off")
    }

    func testTheMiniSidebarKeyIsABrowserWindowsOwn() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        model.toggleMiniSidebar()
        XCTAssertFalse(model.isMiniSidebar(in: f.browser), "⇧⌘S in a private window leaves the browser window's sidebar full")
        XCTAssertFalse(model.isMiniSidebar(in: f.window.sidebarID), "a private window's sidebar has no mini column")
        let item = ShellMenus.miniSidebar(model)[0]
        XCTAssertFalse(item.isEnabledNow, "its menu item is off there")
        item.action()
        XCTAssertFalse(model.isMiniSidebar(in: f.browser))

        makeBrowserKey(f)
        XCTAssertTrue(ShellMenus.miniSidebar(model)[0].isEnabledNow)
        model.toggleMiniSidebar()
        XCTAssertTrue(model.isMiniSidebar(in: f.browser), "in a browser window it works as before")
    }

    // MARK: ⌘L and ⌘T with the sidebar hidden

    func testTheAddressKeysBringAHiddenPrivateSidebarBack() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        model.toggleSidebar()
        XCTAssertFalse(model.isSidebarVisible(in: f.window.sidebarID))

        // ⌘L: the address field is in the sidebar.
        let requests = f.window.addressFocusRequest
        model.focusLocation()
        XCTAssertTrue(model.isSidebarVisible(in: f.window.sidebarID), "⌘L brings the sidebar back for the address field")
        XCTAssertEqual(f.window.addressFocusRequest, requests + 1)
        XCTAssertNotEqual(f.window.addressFocusHandled, f.window.addressFocusRequest, "the field that appears has a request to answer")
        XCTAssertFalse(model.isCommandBarPresented, "the browser window's command bar stays shut")

        // ⌘T.
        model.toggleSidebar()
        model.newTab()
        XCTAssertTrue(model.isSidebarVisible(in: f.window.sidebarID), "⌘T brings it back too")
        XCTAssertEqual(f.window.tabs.count, 2)
        XCTAssertFalse(model.isCommandBarPresented)
        XCTAssertEqual(model.sidebarVisibility.state(in: f.browser), .shown)

        // Shown already: ⌘L leaves it shown.
        model.focusLocation()
        XCTAssertTrue(model.isSidebarVisible(in: f.window.sidebarID))
    }

    // MARK: The page commands, each way

    func testThePageCommandsActOnThePrivateWindowWhenItIsKey() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        let browserSelection = model.store.selectedTabID

        // ⌘[ ⌘] ⌘R ⇧⌘R ⌘.
        model.goBack()
        model.goForward()
        model.reload()
        model.reload(ignoringCache: true)
        model.stopLoading()
        XCTAssertEqual(f.engine.calls, ["back", "forward", "reload", "reload-hard", "stop"], "navigation goes to the private tab's page")

        // ⌘= ⌘- ⌘0.
        model.zoom(.zoomIn)
        XCTAssertFalse(PageZoom.isDefault(f.engine.zoomFactor))
        XCTAssertTrue(PageZoomIndicator.isFor(model.pageZoomChange, engine: f.engine), "the private page's zoom badge shows the new percent")
        model.zoom(.reset)
        XCTAssertTrue(PageZoom.isDefault(f.engine.zoomFactor))
        XCTAssertTrue(PageZoom.isDefault(model.focusedEngine?.zoomFactor ?? 1), "the browser window's page keeps its zoom")

        // ⌘F acts on the private page where it can find (the engines here cannot: nothing opens anywhere).
        model.showFindBar()
        XCTAssertFalse(model.findBar.isPresented, "⌘F did not open the bar on the browser window's page")

        // ⌘J.
        model.jumpToSelection()
        TestWait.until("⌘J reached the private page") { f.engine.calls.contains("jump") }

        // Picture in Picture.
        model.togglePictureInPicture()
        XCTAssertTrue(f.engine.calls.contains("pip"))

        // ⇧⌘C: the private page's link, clean, and no toast in the browser window.
        model.copyURL()
        XCTAssertEqual(model.lastCopiedLinkText, "https://private.test/secret", "⇧⌘C copies the private page's link, without trackers")
        XCTAssertNil(model.toast, "the browser window beside it shows no toast for it")
        model.copyURL(format: .markdown)
        XCTAssertEqual(model.lastCopiedLinkText, "[Private page](https://private.test/secret)")

        XCTAssertEqual(model.store.selectedTabID, browserSelection, "none of it moved the browser window's selection")
    }

    func testThePageCommandsActOnTheBrowserWindowWhenItIsKey() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        makeBrowserKey(f)

        model.goForward()
        model.reload()
        model.stopLoading()
        model.zoom(.zoomIn)
        model.jumpToSelection()
        model.togglePictureInPicture()
        XCTAssertEqual(f.engine.calls, [], "with a browser window key nothing reaches the private tab's page")
        XCTAssertTrue(PageZoom.isDefault(f.engine.zoomFactor))

        model.copyURL()
        XCTAssertEqual(model.lastCopiedLinkText, "https://browser.test/page", "⇧⌘C copies the browser window's page")

        model.newTab()
        XCTAssertEqual(f.window.tabs.count, 1, "⌘T opens no private tab")
        XCTAssertTrue(model.isCommandBarPresented)
        model.dismissCommandBar()
        model.focusLocation()
        XCTAssertTrue(model.isCommandBarPresented, "⌘L opens the browser window's command bar")
        XCTAssertEqual(f.window.addressFocusRequest, 0)
        model.dismissCommandBar()
    }

    func testACopyOnABlankPrivateTabCopiesNothing() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        model.newTab()
        model.copyURL()
        XCTAssertNil(model.lastCopiedLinkText, "a blank private tab has no link, and the browser window's is not copied instead")
    }

    // MARK: ⌘W

    func testCommandWClosesThePrivateTabAndWithOneLeftTheWindow() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        XCTAssertEqual(PrivateWindowClose.resolve(f.window), .window, "one tab: ⌘W closes the window and its session")
        let second = model.openPrivateTab(in: f.window)
        XCTAssertEqual(PrivateWindowClose.resolve(f.window), .tab(second.id), "two tabs: ⌘W closes the selected one")
        f.window.select(f.window.tabs[0].id)
        XCTAssertEqual(PrivateWindowClose.resolve(f.window), .tab(f.window.tabs[0].id))

        model.closeSelectedTabOrPrivateWindow()
        XCTAssertEqual(f.window.tabs.map(\.id), [second.id])
        XCTAssertNotNil(model.privateWindows[f.window.id], "the window stays")
        XCTAssertNotNil(model.store.tab(withID: f.browserTab), "and no tab of the browser window closed")
    }

    // MARK: A popover or a sheet of the private window has the keyboard

    func testAPopoverOrSheetOfAPrivateWindowKeepsItsCommands() {
        let f = fixture()
        let model = f.model
        // A popover is a child window of the window it is shown from.
        let popover = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 200, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        popover.isReleasedWhenClosed = false
        f.host.addChildWindow(popover, ordered: .above)
        addTeardownBlock { @MainActor [host = f.host] in
            host.removeChildWindow(popover)
            popover.close()
        }
        model.keyWindowProvider = { popover }
        XCTAssertTrue(model.keyPrivateWindow === f.window, "the key window alone said no private window had the keyboard")
        model.newTab()
        XCTAssertEqual(f.window.tabs.count, 2, "⌘T with a popover of the private window open is a private tab")
        XCTAssertFalse(model.isCommandBarPresented, "and not the command bar of the browser window behind")
        model.toggleSidebar()
        XCTAssertFalse(model.isSidebarVisible(in: f.window.sidebarID))
        XCTAssertEqual(model.sidebarVisibility.state(in: f.browser), .shown)

        // A panel of no private window (an extension's popup over a browser window) changes nothing.
        let stray = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 200, height: 200), styleMask: [.borderless],
                            backing: .buffered, defer: true)
        stray.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in stray.close() }
        model.keyWindowProvider = { stray }
        XCTAssertNil(model.keyPrivateWindow)
        f.browserHost.addChildWindow(stray, ordered: .above)
        addTeardownBlock { @MainActor [host = f.browserHost] in host.removeChildWindow(stray) }
        XCTAssertNil(model.keyPrivateWindow, "a browser window's popover is a browser window's")
    }

    // MARK: Capture

    /// Security's rule (review of aac560107..381302a90): a private page is
    /// never area-captured. Capture works from the browser windows' store,
    /// and a private tab is not in it. Its menu items are off while a private
    /// window has the keyboard (below). Whatever way a capture is started
    /// then, the private page is never read and never shown in a capture.
    func testAPrivatePageIsNeverAreaCaptured() throws {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        let privateTab = f.window.selectedTabID
        XCTAssertNil(model.store.tab(withID: privateTab), "a private tab is not in the store capture reads")
        XCTAssertFalse(try item("Capture", in: ShellMenus.capture(model)).isEnabledNow)

        // Named with the private window's sidebar, and with no window (the command bar's way).
        for start in [{ model.beginPageCapture(in: f.window.sidebarID) }, { model.executeCommand(.captureAreaOrElement, commandID: nil) }] {
            _ = start()
            if let session = model.pageCaptureSession {
                XCTAssertNotEqual(session.tabID, privateTab)
                XCTAssertNotNil(model.store.tab(withID: session.tabID), "only a browser window's tab")
            }
            XCTAssertNil(model.pageCaptureResult)
            model.cancelPageCapture()
        }
        XCTAssertFalse(f.engine.calls.contains("snapshot"), "the private page was never read")
        XCTAssertTrue(model.store.captures.isEmpty)
    }

    // MARK: The menu bar

    /// The first item of a group with this title.
    private func item(_ title: String, in groups: [[ShellMenuItem]], file: StaticString = #filePath, line: UInt = #line) throws -> ShellMenuItem {
        try XCTUnwrap(groups.joined().first { $0.title == title }, "no menu item \(title)", file: file, line: line)
    }

    func testABrowserWindowsCommandsAreOffWhileAPrivateWindowHasTheKeyboard() throws {
        let f = fixture()
        let model = f.model
        // Every group of a browser window's own commands, and one of the routed and app-wide ones.
        let own: [(String, () -> [[ShellMenuItem]])] = [
            ("Reopen Closed Tab", { ShellMenus.reopenClosedTab(model) }),
            ("Peek at URL", { ShellMenus.peek(model) }),
            ("New Note, New Easel, ⌘O", { ShellMenus.documents(model) }),
            ("Capture", { ShellMenus.capture(model) }),
            ("Split view", { ShellMenus.split(model) }),
            ("Downloads tray", { ShellMenus.downloads(model) }),
            ("Library", { ShellMenus.library(model) }),
            ("Developer", { ShellMenus.developer(model) }),
            ("View Page Source", { ShellMenus.viewSource(model) }),
            ("Pin, folders, archive, boosts", { ShellMenus.sidebarItems(model) }),
            ("Spaces", { ShellMenus.spaces(model) }),
            ("Mini sidebar", { [ShellMenus.miniSidebar(model)] }),
        ]
        let routed: [(String, () -> [[ShellMenuItem]])] = [
            ("Back, forward, reload", { ShellMenus.navigation(model) }),
            ("Find", { ShellMenus.find(model) }),
            ("Zoom", { ShellMenus.zoom(model) }),
            ("Next and previous tab", { ShellMenus.tabNavigation(model) }),
            ("Tab switcher", { ShellMenus.tabSwitcher(model) }),
            ("⌘1…9", { ShellMenus.tabPositions(model) }),
            ("Copy URL", { ShellMenus.copyLink(model) }),
            ("Print", { ShellMenus.printing(model) }),
            ("Picture in Picture", { ShellMenus.pictureInPicture(model) }),
            ("History and the other pages", { ShellMenus.browserPages(model) }),
            ("Task Manager", { ShellMenus.taskManager(model) }),
            ("Little Darnis", { ShellMenus.littleArcs(model) }),
            ("Import", { ShellMenus.importing(model, chromiumImporter: true) }),
        ]

        makePrivateKey(f)
        for (name, groups) in own {
            let items = groups().joined()
            XCTAssertFalse(items.isEmpty, name)
            XCTAssertTrue(items.allSatisfy { !$0.isEnabledNow }, "\(name): off in a private window (\(items.filter(\.isEnabledNow).map(\.title)))")
        }
        for (name, groups) in routed {
            XCTAssertTrue(groups().joined().allSatisfy(\.isEnabledNow), "\(name): stays on in a private window")
        }
        XCTAssertTrue(ShellMenus.sidebar(model)[0][0].isEnabledNow, "Show/Hide Sidebar is the private window's own")

        makeBrowserKey(f)
        for (name, groups) in own {
            // Some are off for their own reasons (no split to move a pane in): at least one of each group is on.
            XCTAssertTrue(groups().joined().contains(where: \.isEnabledNow), "\(name): on again in a browser window")
        }
    }

    func testAKeyOfABrowserWindowsCommandDoesNothingToTheBrowserWindowBehind() throws {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        // A second space to switch to; the browser window stays on its own, showing its tab.
        let home = model.store.activeSpaceID
        XCTAssertNotNil(model.store.createSpace(from: SpaceDraft.suggested(in: model.store, containerPolicy: model.newSpaceContainerPolicy)))
        XCTAssertEqual(model.store.spacesInActiveProfile.count, 2)
        model.selectSpace(home)
        model.store.selectTab(f.browserTab)
        let active = model.store.activeSpaceID
        XCTAssertEqual(active, home)

        // The actions themselves refuse, whatever asked for them (a key that reaches one although its item is off).
        try item("Pin/Unpin Tab", in: ShellMenus.sidebarItems(model)).action()
        XCTAssertEqual(model.store.tab(withID: f.browserTab)?.kind, .today, "⌘D in a private window pinned the browser window's tab")
        try item("Clear Unpinned Tabs", in: ShellMenus.sidebarItems(model)).action()
        XCTAssertNotNil(model.store.tab(withID: f.browserTab), "⇧⌘K in a private window cleared the browser window's tabs")
        try item("Next Space", in: ShellMenus.spaces(model)).action()
        XCTAssertEqual(model.store.activeSpaceID, active, "⌥⌘→ in a private window switched the browser window's space")
        try item("Peek at URL…", in: ShellMenus.peek(model)).action()
        XCTAssertFalse(model.isCommandBarPresented, "⇧⌘P in a private window opened the browser window's command bar")
        try item("Show Downloads", in: ShellMenus.downloads(model)).action()
        XCTAssertFalse(model.downloads.isTrayPresented)
        try item("View Library", in: ShellMenus.library(model)).action()
        XCTAssertNil(model.librarySection(in: f.browser), "⇧⌘L in a private window opened the browser window's Library")
        try item("Add Split View", in: ShellMenus.split(model)).action()
        XCTAssertFalse(model.isCommandBarPresented)
        XCTAssertNil(model.store.splitContaining(tabID: f.browserTab))
        let tabs = model.store.displayTabs().count
        try item("New Note", in: ShellMenus.documents(model)).action()
        try item("View Page Source", in: ShellMenus.viewSource(model)).action()
        try item("Reopen Closed Tab", in: ShellMenus.reopenClosedTab(model)).action()
        XCTAssertEqual(model.store.displayTabs().count, tabs)
        XCTAssertTrue(model.store.allEaselRefs().isEmpty, "⌃⇧N in a private window made a note in the browser window")

        // In the browser window the same items act.
        makeBrowserKey(f)
        try item("Pin/Unpin Tab", in: ShellMenus.sidebarItems(model)).action()
        XCTAssertEqual(model.store.tab(withID: f.browserTab)?.kind, .pinned)
        try item("Next Space", in: ShellMenus.spaces(model)).action()
        XCTAssertNotEqual(model.store.activeSpaceID, active)
    }

    func testAChromiumPageAskedForFromAPrivateWindowBringsTheBrowserWindowForward() {
        let f = fixture()
        let model = f.model
        makePrivateKey(f)
        model.bringBrowserWindowForward()
        XCTAssertEqual(f.presenter.focused, [f.browser], "the browser window that was last key comes forward")
        // The Web Store is a tab of a browser window: from a private window that window comes forward with it.
        let privateTabs = f.window.tabs.count
        model.openChromeWebStoreFromMenu()
        XCTAssertEqual(f.window.tabs.count, privateTabs, "it is no private tab")
        XCTAssertEqual(f.presenter.focused, [f.browser, f.browser])
        XCTAssertEqual(model.store.selectedTab?.url, ExtensionsController.webStoreURL)

        makeBrowserKey(f)
        model.openChromeWebStoreFromMenu()
        XCTAssertEqual(f.presenter.focused.count, 2, "from a browser window nothing has to come forward")
    }

    // MARK: The window's layout

    func testThePrivateWindowsLayoutFollowsItsSidebar() {
        let width: CGFloat = 228
        let inset = PrivateBrowserWindowView.cardInset

        let shown = PrivateWindowLayout(sidebar: .shown, sidebarWidth: width, pageFullscreen: false)
        XCTAssertTrue(shown.showsSidebar && shown.showsTrafficLights && !shown.showsFloatingSidebar && !shown.watchesEdge)
        XCTAssertEqual(shown.sidebarOffset, 0)
        XCTAssertEqual(shown.pageLeading, width, "the page starts where the sidebar ends")
        XCTAssertEqual(shown.slide, SidebarSlide())

        let hidden = PrivateWindowLayout(sidebar: .hidden, sidebarWidth: width, pageFullscreen: false)
        XCTAssertFalse(hidden.showsSidebar || hidden.showsTrafficLights || hidden.showsFloatingSidebar)
        XCTAssertTrue(hidden.watchesEdge, "the pointer at the left edge floats it")
        XCTAssertEqual(hidden.pageLeading, inset, "the page has the window, inset on every side")
        XCTAssertEqual(hidden.slide, SidebarSlide())

        // Hiding, half way: the page is wide already and the strip the sidebar still covers is cut.
        var state = SidebarVisibilityState.hidden
        state.isSliding = true
        state.reveal = 0.5
        let hiding = PrivateWindowLayout(sidebar: state, sidebarWidth: width, pageFullscreen: false)
        XCTAssertTrue(hiding.showsSidebar, "the sidebar is in the window until it has slid out")
        XCTAssertEqual(hiding.sidebarOffset, -width / 2)
        XCTAssertEqual(hiding.pageLeading, inset)
        XCTAssertEqual(hiding.slide.cut, width / 2 - inset)
        XCTAssertEqual(hiding.slide.offset, 0)

        // Showing, half way: the wide page slides with the sidebar's edge and is laid out narrow at the end.
        state = .shown
        state.isSliding = true
        state.isLaidOut = false
        state.reveal = 0.5
        let showing = PrivateWindowLayout(sidebar: state, sidebarWidth: width, pageFullscreen: false)
        XCTAssertTrue(showing.showsSidebar)
        XCTAssertEqual(showing.pageLeading, inset)
        XCTAssertEqual(showing.slide.offset, (width - inset) / 2)
        XCTAssertEqual(showing.slide.cut, 0)

        // Floating.
        state = .hidden
        state.isPeeking = true
        let floating = PrivateWindowLayout(sidebar: state, sidebarWidth: width, pageFullscreen: false)
        XCTAssertTrue(floating.showsFloatingSidebar && floating.showsTrafficLights && !floating.showsSidebar)
        XCTAssertEqual(floating.pageLeading, inset, "the floating sidebar is over the page: the page does not move")

        // A page in HTML fullscreen has the whole window, whatever the sidebar is.
        for sidebar in [SidebarVisibilityState.shown, .hidden, state] {
            let fullscreen = PrivateWindowLayout(sidebar: sidebar, sidebarWidth: width, pageFullscreen: true)
            XCTAssertFalse(fullscreen.showsSidebar || fullscreen.showsFloatingSidebar || fullscreen.showsTrafficLights || fullscreen.watchesEdge)
            XCTAssertEqual([fullscreen.pageLeading, fullscreen.pageInset, fullscreen.pageRadius], [0, 0, 0])
        }
    }

    /// The window as it is drawn: ⌘S takes the sidebar's controls out of it
    /// and brings them back, and the window beside it keeps its own.
    func testCommandSTakesTheSidebarOutOfThePrivateWindowsView() throws {
        let f = fixture()
        let model = f.model
        let view = NSHostingView(rootView: PrivateBrowserWindowView(model: model, window: f.window))
        let offscreen = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1000, height: 700),
                                        styleMask: [.borderless], backing: .buffered, defer: false)
        offscreen.isReleasedWhenClosed = false
        defer { offscreen.close() }
        offscreen.contentView = view
        func settle() {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        func hasAddress() -> Bool {
            _ = view.accessibilityChildren()
            return !AccessibilityTree.elements(labelled: "Address", in: view, maxDepth: 24).isEmpty
        }
        settle()
        AccessibilityTree.setAssistiveClient(true)
        defer { AccessibilityTree.setAssistiveClient(false) }
        settle()
        XCTAssertTrue(f.window.hostWindow === offscreen)
        model.keyWindowProvider = { offscreen }
        XCTAssertTrue(hasAddress(), "the sidebar, with the address field, is shown")

        model.toggleSidebar()
        TestWait.until("the private window's sidebar slid out") {
            settle()
            return !model.isSidebarSliding(in: f.window.sidebarID)
        }
        XCTAssertEqual(model.sidebarVisibility.state(in: f.window.sidebarID), .hidden)
        settle()
        XCTAssertFalse(hasAddress(), "⌘S took the sidebar out of the private window")

        model.toggleSidebar()
        TestWait.until("the private window's sidebar slid back") {
            settle()
            return !model.isSidebarSliding(in: f.window.sidebarID)
        }
        XCTAssertEqual(model.sidebarVisibility.state(in: f.window.sidebarID), .shown)
        settle()
        XCTAssertTrue(hasAddress(), "⌘S again brought it back")
    }
}
