import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The engine's side as Chromium behaves (C-ABI.md, "Extension actions and
/// popups"): a tab's list holds the enabled extensions with an action, and
/// for an off-the-record tab only those allowed in Incognito. A click is
/// recorded with the page it was for.
private final class IncognitoAwareBackend: ExtensionToolbarBackend {
    struct Run: Equatable {
        var extensionID: String
        var engine: ObjectIdentifier
        var hadAnchor: Bool
    }

    weak var controller: ExtensionsController?
    var installed: [ExtensionActionItem] = []
    var allowedInIncognito: Set<String> = []
    private(set) var asked: [ObjectIdentifier] = []
    private(set) var runs: [Run] = []
    private(set) var anchors: [NSView] = []

    func refreshActions(for engine: any WebEngine, scale: CGFloat) {
        asked.append(ObjectIdentifier(engine))
        let isPrivate = engine.pagePrompts.privateSession != nil
        controller?.setActions(installed.filter { !isPrivate || allowedInIncognito.contains($0.id) }, for: engine)
    }

    func runAction(_ extensionID: String, for engine: any WebEngine, anchor: NSView?) {
        runs.append(Run(extensionID: extensionID, engine: ObjectIdentifier(engine), hadAnchor: anchor != nil))
        if let anchor { anchors.append(anchor) }
    }

    func selectedEngineChanged(_ engine: (any WebEngine)?) {}
}

/// Owner, 2026-11-30: 1Password was allowed in Incognito, and the private
/// window showed neither its icon nor any way to reach extensions.
@MainActor
final class PrivateWindowExtensionsTests: XCTestCase {
    private var backend = IncognitoAwareBackend()

    /// Three pinned extensions, the first not allowed in Incognito, and one that is allowed and not pinned.
    private func fixture(allowed: Set<String> = ["passwords", "translate", "shield"]) -> (model: BrowserViewModel, window: PrivateWindowModel) {
        let store = SidebarStore(spaces: [Space(name: "Main")])
        store.selectTab(store.addTab(kind: .today, title: "Start", url: URL(string: "https://a.test")!).id)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("unused-\(UUID().uuidString).json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file))
        let controller = model.extensions
        let defaults = UserDefaults(suiteName: "rearc-private-extensions-\(UUID())")!
        ExtensionPins(pinnedIDs: ["ad blocker", "passwords", "translate"]).save(to: defaults)
        controller.defaults = defaults
        controller.isAvailable = true
        backend = IncognitoAwareBackend()
        backend.controller = controller
        backend.installed = ["Ad Blocker", "Passwords", "Translate", "Shield"].map { ExtensionActionItem(id: $0.lowercased(), name: $0) }
        backend.allowedInIncognito = allowed
        controller.backend = backend
        return (model, model.openPrivateWindow())
    }

    private func mount<V: View>(_ view: V, size: NSSize = NSSize(width: 1000, height: 700)) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        addTeardownBlock { @MainActor in
            AccessibilityTree.setAssistiveClient(false)
            window.close()
        }
        settle(host)
        AccessibilityTree.setAssistiveClient(true)
        _ = host.accessibilityChildren()
        settle(host)
        return host
    }

    private func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    }

    private func press(_ label: String, in host: NSView, file: StaticString = #filePath, line: UInt = #line) throws {
        let element = try XCTUnwrap(AccessibilityTree.element(labelled: label, in: host, maxDepth: 24), "no button \"\(label)\"", file: file, line: line)
        XCTAssertTrue((element.accessibilityPerformPress?() as Bool?) ?? false, "\"\(label)\" takes a press", file: file, line: line)
        settle(host)
    }

    // MARK: The header

    func testTheSidebarShowsThePinsThatAreAllowedInPrivateWindows() {
        let (model, window) = fixture()
        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        let controller = model.extensions

        XCTAssertTrue(backend.asked.contains(ObjectIdentifier(window.engine)), "the private tab's own list is asked for")
        XCTAssertEqual(controller.actions(for: window.engine).map(\.id), ["passwords", "translate", "shield"],
                       "the tab lists the extensions allowed in Incognito only")
        XCTAssertEqual(controller.pinnedActions(for: window.engine).map(\.id), ["passwords", "translate"],
                       "the same pins as a browser window, less the one that is not allowed")
        XCTAssertEqual(controller.pins.pinnedIDs, ["ad blocker", "passwords", "translate"], "the pins themselves are untouched")

        let named = PrivateWindowTabsTests.names(in: host)
        XCTAssertTrue(named.contains("Passwords") && named.contains("Translate"), "its pinned actions are in the sidebar")
        XCTAssertFalse(named.contains("Ad Blocker"), "an extension that is not allowed in Incognito does not appear")
        XCTAssertFalse(named.contains("Shield"), "an unpinned one is in the site controls, not the toolbar")
    }

    func testAnExtensionThatIsNotAllowedNeverAppearsHowEverItIsPinned() {
        let (model, window) = fixture(allowed: [])
        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        XCTAssertTrue(model.extensions.pinnedActions(for: window.engine).isEmpty)
        let named = PrivateWindowTabsTests.names(in: host)
        for name in ["Ad Blocker", "Passwords", "Translate", "Shield"] { XCTAssertFalse(named.contains(name), "\(name) is not allowed in Incognito") }
        XCTAssertTrue(named.contains("Site controls"), "the way to the extensions is there all the same")
    }

    func testEachTabOfTheWindowAsksForItsOwnList() {
        let (model, window) = fixture()
        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        let second = model.openPrivateTab(in: window)
        settle(host)
        XCTAssertTrue(backend.asked.contains(ObjectIdentifier(second.engine)), "actions are per tab: the new tab's are asked for when it shows")
        XCTAssertEqual(model.extensions.pinnedActions(for: second.engine).map(\.id), ["passwords", "translate"])
    }

    // MARK: A click

    func testAClickOnAPinnedActionRunsItOnThePrivateTabsPage() throws {
        let (model, window) = fixture()
        let host = mount(PrivateBrowserWindowView(model: model, window: window))
        let first = window.engine

        try press("Passwords", in: host)
        XCTAssertEqual(backend.runs, [.init(extensionID: "passwords", engine: ObjectIdentifier(first), hadAnchor: true)],
                       "the click runs the action, or opens its popup, against the private window's page")
        XCTAssertTrue(backend.anchors.last?.window === host.window, "anchored on its button, in the private window")
        XCTAssertNil(model.focusedEngine.map { ObjectIdentifier($0) }.flatMap { id in backend.runs.first { $0.engine == id } },
                     "never against the browser window's tab")

        // On another tab of the window, the click is for that tab.
        let second = model.openPrivateTab(in: window)
        settle(host)
        try press("Translate", in: host)
        XCTAssertEqual(backend.runs.last, .init(extensionID: "translate", engine: ObjectIdentifier(second.engine), hadAnchor: true))
    }

    func testAnOpenPopupLightsItsButtonInItsOwnWindowOnly() {
        let (model, window) = fixture()
        let controller = model.extensions
        let browserTab = WKEngine(context: EngineProfileContext(profileID: UUID()))
        controller.setOpenPopup("passwords", for: window.engine as AnyObject)
        XCTAssertTrue(controller.isActionHighlighted("passwords", for: window.engine, in: nil), "the private window's button is lit")
        XCTAssertFalse(controller.isActionHighlighted("passwords", for: browserTab, in: SidebarWindowID()),
                       "the browser window shows the same pin, and its button stays as it was")
        XCTAssertFalse(controller.isActionHighlighted("translate", for: window.engine, in: nil))
        controller.setOpenPopup(nil, for: nil)
        XCTAssertFalse(controller.isActionHighlighted("passwords", for: window.engine, in: nil))
        XCTAssertNil(controller.openPopupEngine)
        // A backend that names no page lights the button wherever it is, as before.
        controller.openPopupExtensionID = "passwords"
        XCTAssertTrue(controller.isActionHighlighted("passwords", for: browserTab, in: nil))
    }

    // MARK: The way to every extension, with no site

    func testEveryAllowedExtensionIsReachableOnABlankTab() throws {
        let (model, window) = fixture()
        XCTAssertNil(SiteControlCenter.site(for: window.engine.currentURL), "a new private tab has no site")
        var dismissed = 0
        let panel = PrivateSiteControlsView(model: model, window: window, engine: window.engine, site: nil) { dismissed += 1 }
        let host = mount(panel, size: NSSize(width: SiteControlCenterView.width + 20, height: 320))

        let named = PrivateWindowTabsTests.names(in: host)
        for name in ["Passwords", "Translate", "Shield"] { XCTAssertTrue(named.contains(name), "\(name) has a tile") }
        XCTAssertFalse(named.contains("Ad Blocker"), "an extension that is not allowed in Incognito has none")
        XCTAssertFalse(named.contains("Add Extensions"), "nothing is installed from a private window")
        XCTAssertTrue(named.contains("Manage Extensions"))
        XCTAssertTrue(named.contains(PrivateSiteControlsView.allowedNote))

        // The unpinned one runs from its tile, for this window's page.
        try press("Shield", in: host)
        XCTAssertEqual(dismissed, 1, "the panel closes first")
        XCTAssertEqual(backend.runs, [.init(extensionID: "shield", engine: ObjectIdentifier(window.engine), hadAnchor: false)])
    }

    func testThePanelSaysHowToAllowAnExtensionWhenNoneIs() {
        let (model, window) = fixture(allowed: [])
        let panel = PrivateSiteControlsView(model: model, window: window, engine: window.engine, site: nil) {}
        let host = mount(panel, size: NSSize(width: SiteControlCenterView.width + 20, height: 320))
        let named = PrivateWindowTabsTests.names(in: host)
        XCTAssertTrue(named.contains(PrivateSiteControlsView.noExtensionsNote), "it says where Allow in Incognito is")
        XCTAssertTrue(named.contains("Manage Extensions"))
        XCTAssertTrue(PrivateSiteControlsView.noExtensionsNote.contains("Allow in Incognito"))
    }

    func testThePanelHasTheSitesSettingsOnASite() throws {
        let (model, window) = fixture()
        let site = try XCTUnwrap(SiteControlCenter.site(for: URL(string: "https://example.com/")))
        let panel = PrivateSiteControlsView(model: model, window: window, engine: window.engine, site: site) {}
        let host = mount(panel, size: NSSize(width: SiteControlCenterView.width + 20, height: 420))
        let named = PrivateWindowTabsTests.names(in: host)
        XCTAssertTrue(named.contains("Settings"), "the site's settings under the extensions")
        XCTAssertTrue(named.contains("Shield"))
        XCTAssertFalse(model.siteControlSettingRows(for: window.engine, site: site).isEmpty)
    }

    func testThePrivateGridHasNoAddTile() {
        let actions = [ExtensionActionItem(id: "a", name: "A"), ExtensionActionItem(id: "b", name: "B")]
        let pins = ExtensionPins(pinnedIDs: ["b"])
        XCTAssertEqual(SiteControlCenter.extensionTiles(actions, pins: pins, includesAdd: false).map(\.id), ["b", "a"])
        XCTAssertEqual(SiteControlCenter.extensionTiles(actions, pins: pins).map(\.id), ["b", "a", "+"], "a browser window's keeps its +")
        XCTAssertTrue(SiteControlCenter.extensionTiles([], pins: pins, includesAdd: false).isEmpty)
    }

    // MARK: What extensions are told of private windows

    func testAPrivateWindowIsAnExtensionWindowOfItsOwnWithItsTabs() {
        let (model, window) = fixture()
        let second = model.openPrivateTab(in: window)
        let behind = model.openPrivateTab(in: window, select: false)
        let other = model.openPrivateWindow()
        // The engine's tab of each page, as the Chromium shell reads it; a page without one yet is left out.
        var bridge: [ObjectIdentifier: UInt64] = [:]
        for (index, tab) in (window.tabs + other.tabs).enumerated() { bridge[ObjectIdentifier(tab.engine)] = UInt64(100 + index) }
        bridge[ObjectIdentifier(behind.engine)] = nil
        model.privateWindowBecameKey(window.id)

        let reported = model.privateLogicalWindows { bridge[ObjectIdentifier($0)] }
        XCTAssertEqual(reported.count, 2, "each private window is a window of its own to extensions")
        let first = reported.first { $0.key == window.id }
        XCTAssertEqual(first?.tabs, [100, 101], "its tabs in the sidebar's order, less the one that has no engine tab yet")
        XCTAssertEqual(first?.activeTab, bridge[ObjectIdentifier(second.engine)], "the selected private tab is its active tab")
        XCTAssertEqual(first?.focused, true, "the private window that has the keyboard is the focused window")
        let second2 = reported.first { $0.key == other.id }
        XCTAssertEqual(second2?.tabs, [103])
        XCTAssertEqual(second2?.focused, false)

        // One focused window in all: the browser window's space is not focused meanwhile.
        XCTAssertEqual(model.extensionWindowFocus, .privateWindow(window.id))
        var reporter = ExtensionWindowReporter()
        let space = ExtensionLogicalWindow(key: UUID(), tabs: [1], activeTab: 1, focused: model.extensionWindowFocus == .space)
        let states = reporter.desiredStates([space] + reported)
        XCTAssertEqual(states[1]?.focused, false, "an allowed extension's popup asking for the current tab does not get the browser window's")
        XCTAssertEqual(states[101]?.focused, true)
        XCTAssertEqual(states[101]?.active, true)
        XCTAssertEqual(states[100]?.active, false)
        XCTAssertNotEqual(states[100]?.windowID, states[103]?.windowID, "two private windows are two windows")
        XCTAssertNotEqual(states[100]?.windowID, states[1]?.windowID)
    }

    func testTheFocusedWindowFollowsTheKeyboardBetweenWindows() {
        let (model, window) = fixture()
        XCTAssertEqual(model.extensionWindowFocus, .space, "a private window that never had the keyboard is not focused")
        model.privateWindowBecameKey(window.id)
        XCTAssertEqual(model.extensionWindowFocus, .privateWindow(window.id))

        // A browser window takes the keyboard.
        let browser = SidebarWindowID()
        model.store.registerWindow(browser, spaceID: model.store.activeSpaceID)
        model.windowBecameKey(browser)
        XCTAssertEqual(model.extensionWindowFocus, .space)

        // Back to the private window, then a Little Darni.
        model.privateWindowBecameKey(window.id)
        let little = UUID()
        model.keyLittleArcID = little
        XCTAssertEqual(model.extensionWindowFocus, .littleArc(little))
        XCTAssertNil(model.keyPrivateWindowID)
        model.privateWindowBecameKey(window.id)
        XCTAssertNil(model.keyLittleArcID, "one window has the keyboard")

        // The private window closes.
        model.privateWindowClosed(window.id)
        XCTAssertEqual(model.extensionWindowFocus, .space)
        model.privateWindowBecameKey(window.id)
        XCTAssertNil(model.keyPrivateWindowID, "a closed window takes no keyboard")
    }

    /// Security, MERGE-564830f4..a85f2835: from private window A to private window B,
    /// `keyPrivateWindowID` still names A until B's view reports; AppKit's key window
    /// (B's host) wins, so an agent's tab cannot land in A's session in between.
    func testTheKeyPrivateWindowWinsOverAStaleReportedOne() {
        let (model, a) = fixture()
        let b = model.openPrivateWindow()
        let hostA = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
        let hostB = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
        a.hostWindow = hostA
        b.hostWindow = hostB
        model.privateWindowBecameKey(a.id)
        model.keyWindowProvider = { hostB }
        XCTAssertEqual(model.extensionWindowFocus, .privateWindow(b.id), "the key window is B's host")
        // A's own extension popup has the keyboard: the key window is no private host, so the reported ID stands.
        model.keyWindowProvider = { nil }
        XCTAssertEqual(model.extensionWindowFocus, .privateWindow(a.id))
    }

    func testAnExtensionsTabRequestFromAPrivateSessionStaysInIt() {
        XCTAssertEqual(PrivateTabRequestRule.answer(for: .createTab), .openPrivateTab, "tabs.create opens a tab of the private window")
        XCTAssertEqual(PrivateTabRequestRule.answer(for: .activate), .activate)
        for kind in [ExtensionTabRequestKind.createWindow, .optionsPage] {
            guard case .decline = PrivateTabRequestRule.answer(for: kind) else {
                return XCTFail("\(kind) from a private session would open outside it")
            }
        }
    }

    func testManageExtensionsBringsABrowserWindowForward() {
        let (model, window) = fixture()
        let presenter = RecordingWindowPresenter()
        model.windowPresenter = presenter
        let privateTabs = window.tabs.count

        // No browser window is open: one opens for the page.
        model.manageExtensions(fromPrivateWindow: window)
        XCTAssertEqual(presenter.browserWindows, 1)
        XCTAssertEqual(window.tabs.count, privateTabs, "chrome://extensions is the profile's page: it is no private tab")

        let browser = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        browser.isReleasedWhenClosed = false
        let id = SidebarWindowID()
        model.store.registerWindow(id, spaceID: model.store.activeSpaceID)
        model.noteBrowserWindow(browser, id: id)
        model.windowBecameKey(id)
        model.manageExtensions(fromPrivateWindow: window)
        XCTAssertEqual(presenter.focused, [id], "the browser window that was last key comes forward")
        XCTAssertEqual(presenter.browserWindows, 1)
    }
}
