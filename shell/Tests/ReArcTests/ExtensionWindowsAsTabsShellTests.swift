import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Open New Windows as Tabs on the shell side (agent integration step 2).
///
/// The Chromium host is not compiled here (it needs the engine), so `Host`
/// makes `ChromiumExtensionHost.handleTabRequest`'s and `logicalWindows`'
/// calls in the host's order, as `ExtensionTabFloodTests` does. Every sidebar
/// tab stands for a tab with an engine; its bridge ID is given on first sight.
@MainActor
final class ExtensionWindowsAsTabsShellTests: XCTestCase {
    private static let claude = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func makeModel() throws -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Work", sortRank: "a")])
        let user = store.addTab(kind: .today, title: "Mine", url: URL(string: "https://a.test/")!)
        store.selectTab(user.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-windows-as-tabs-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-wat-\(UUID().uuidString)"))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-wat-links-\(UUID().uuidString)"))
        model.extensions.defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-wat-ext-\(UUID().uuidString)"))
        model.windowPresenter = RecordingWindowPresenter()
        model.appIsActive = { true }
        model.requestDockAttention = {}
        model.keyWindowProvider = { nil }
        return model
    }

    /// What an extension's call came back with.
    private enum Answer: Equatable {
        /// A tab, and the window ID the extension is given with it.
        case tab(Tab.ID, window: Int32)
        case littleArc(LittleArcWindow.ID)
        case declined(String)
    }

    @MainActor
    private final class Host {
        let model: BrowserViewModel
        var clock: () -> Date
        private var reporter = ExtensionWindowReporter()
        private var bridgeIDs: [Tab.ID: UInt64] = [:]
        private var nextRequest: UInt64 = 1

        init(model: BrowserViewModel, clock: @escaping () -> Date) {
            self.model = model
            self.clock = clock
        }

        func bridge(_ tab: Tab.ID) -> UInt64 {
            if let id = bridgeIDs[tab] { return id }
            let id = UInt64(bridgeIDs.count + 1)
            bridgeIDs[tab] = id
            return id
        }

        /// `ChromiumExtensionHost.logicalWindows`, spaces only.
        func logicalWindows() -> [ExtensionLogicalWindow] {
            let store = model.store
            let active = store.activeSpaceID
            return ([active] + store.visibleSpaces.map(\.id).filter { $0 != active }).flatMap { space in
                model.extensionSpaceWindows.logicalWindows(
                    space: space, tabs: store.displayTabs(in: space).map(\.id), selected: store.selectedTab(inSpace: space)?.id,
                    focused: space == active && model.keyLittleArcID == nil
                ) { self.bridge($0) }
            }
        }

        /// `reconcileWindows`: windows get their IDs.
        func reconcile() -> [ExtensionLogicalWindow] {
            model.pruneExtensionSpaceWindows()
            let windows = logicalWindows()
            _ = reporter.plan(windows)
            return windows
        }

        /// The window the extension is told `tab` is in, as `windows.get(id, {populate: true})` lists it.
        func window(of tab: Tab.ID) -> (id: Int32, tabs: [UInt64])? {
            guard let window = reconcile().first(where: { $0.tabs.contains(bridge(tab)) }) else { return nil }
            return (reporter.windowID(for: window.key), window.tabs)
        }

        /// `chrome.windows.create` (kind 1) or `chrome.tabs.create({windowId})` (kind 0; 0 = current window).
        func request(_ kind: ExtensionTabRequestKind, by extensionID: String, profile: Profile.ID, windowID: Int32 = 0) -> Answer {
            let store = model.store
            let request = ExtensionTabRequest(id: nextRequest, profileID: 1, windowID: windowID, kind: kind,
                                              url: "https://claude.test/task", extensionID: extensionID)
            nextRequest += 1
            _ = reconcile()
            let windowKey = windowID > 0 ? reporter.key(forWindowID: windowID) : nil
            let windowSpace = windowKey.flatMap { store.listedSpace(withID: model.extensionSpaceWindows.window(withID: $0)?.space ?? $0)?.id }
            let active = store.activeSpaceID
            let placement = ExtensionTabPlacement.resolve(
                request, currentSpace: active, windowSpace: windowSpace,
                spaces: [active] + store.visibleSpaces.map(\.id).filter { $0 != active },
                windowTabSpace: kind == .createWindow ? model.extensionWindowTabSpace(for: extensionID) : nil
            ) { store.space(withID: $0)?.profileID == profile }
            switch placement {
            case .newTab(let space):
                if let refusal = model.extensionTabRefusal(for: request, in: space, at: clock()) { return .declined(refusal) }
                // `adoptBlankTab`; the engine then loads the extension's address.
                let tab = store.addTab(kind: .today, title: "New Tab", url: URL(string: "about:blank")!, in: space)
                model.noteExtensionOpenedTab(tab.id, for: request, in: space)
                model.fileExtensionTab(tab.id, for: request, in: space, window: windowKey)
                if kind == .createWindow {
                    model.extensionWindowTabShown(tab.id, at: clock())
                } else {
                    model.extensionActivatedTab(tab.id, newlyOpened: true, at: clock())
                }
                return .tab(tab.id, window: window(of: tab.id)?.id ?? 0)
            case .littleArc:
                if let refusal = model.extensionWindowRefusal(for: request, profile: profile, at: clock()) { return .declined(refusal) }
                let record = store.createLittleArcWindow(url: URL(string: "about:blank")!, profileID: profile)
                model.presentExtensionLittleArc(record, by: extensionID, at: clock())
                return .littleArc(record.id)
            case .decline(let reason):
                return .declined(reason)
            case .backgroundTab, .activate:
                return .declined("not asked for here")
            }
        }
    }

    private func turnOn(_ model: BrowserViewModel) {
        model.extensions.toggleWindowsAsTabs(Self.claude)
    }

    // MARK: Off by default

    func testOffByDefaultAWindowIsALittleDarniWindow() throws {
        let model = try makeModel()
        let host = Host(model: model) { [unowned self] in self.clock }
        XCTAssertFalse(model.extensions.windowsAsTabs.isOn(Self.claude))
        XCTAssertNil(model.extensionWindowTabSpace(for: Self.claude))
        guard case .littleArc = host.request(.createWindow, by: Self.claude, profile: model.store.activeProfileID) else {
            return XCTFail("a Little Darni window, as before")
        }
        XCTAssertTrue(model.extensionSpaceWindows.windows.isEmpty)
    }

    // MARK: On

    func testOnTheWindowIsATabOfTheSpaceAndHoldsOnlyThatTab() throws {
        let model = try makeModel()
        let store = model.store
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        let mine = try XCTUnwrap(store.selectedTabID)
        let before = store.displayTabs(in: store.activeSpaceID).count
        guard case .tab(let agent, let windowID) = host.request(.createWindow, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab of the space on screen")
        }
        XCTAssertEqual(store.displayTabs(in: store.activeSpaceID).count, before + 1, "an ordinary tab of the space")
        XCTAssertEqual(store.spaceContaining(tabID: agent), store.activeSpaceID)
        XCTAssertEqual(store.selectedTabID, mine, "no key or click started it: the person's tab stays selected (FX-02)")
        XCTAssertTrue(store.littleArcLiveWindows.isEmpty, "no Little Darni window")
        let window = try XCTUnwrap(host.window(of: agent))
        XCTAssertEqual(window.id, windowID)
        XCTAssertEqual(window.tabs, [host.bridge(agent)], "tabs[0] is the new tab: the extension never takes the user's tab for its own")
        XCTAssertNotEqual(host.window(of: mine)?.id, windowID, "the user's tabs are in the space's own window")
    }

    // MARK: The selection (security merge review of dbdb0c55..f430d496: FX-02's rule)

    func testWithoutThePersonsInputTheNewTabIsNotSelected() throws {
        let model = try makeModel()
        let store = model.store
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        let mine = try XCTUnwrap(store.selectedTabID)
        // A key six seconds ago is too old to have started it.
        model.noteUserInput(at: clock.addingTimeInterval(-6))
        guard case .tab(let agent, let windowID) = host.request(.createWindow, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab")
        }
        XCTAssertEqual(store.selectedTabID, mine, "the person's tab stays on screen")
        XCTAssertEqual(store.spaceContaining(tabID: agent), store.activeSpaceID, "the tab is there, unselected")
        // The engine still gets what it needs: the new tab is its window's active tab.
        let window = try XCTUnwrap(host.logicalWindows().first { $0.tabs.contains(host.bridge(agent)) })
        XCTAssertEqual(window.activeTab, host.bridge(agent))
        XCTAssertFalse(window.focused, "the person's space window keeps the focus")
        XCTAssertEqual(host.window(of: agent)?.id, windowID)
    }

    func testThePersonsClickWithinFiveSecondsSelectsItOnce() throws {
        let model = try makeModel()
        let store = model.store
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        // The person clicked the extension's button 2 s ago, as for tabs.create({active: true}).
        model.noteUserInput(at: clock.addingTimeInterval(-2))
        guard case .tab(let first, _) = host.request(.createWindow, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab")
        }
        XCTAssertEqual(store.selectedTabID, first, "the person started it: selected")
        let window = try XCTUnwrap(host.logicalWindows().first { $0.tabs.contains(host.bridge(first)) })
        XCTAssertTrue(window.focused)
        // The click is spent: a second window in the same burst does not take the selection.
        guard case .tab(let second, _) = host.request(.createWindow, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab")
        }
        XCTAssertNotEqual(store.selectedTabID, second)
        XCTAssertEqual(store.selectedTabID, first)
    }

    func testTheGateRuleItself() {
        var gate = ExtensionFocusGate()
        let now = clock
        XCTAssertFalse(gate.mayTakeSelection(at: now), "no input at all")
        gate.noteUserInput(at: now.addingTimeInterval(-ExtensionFocusGate.userInputWindow - 0.1))
        XCTAssertFalse(gate.mayTakeSelection(at: now), "older than 5 s")
        gate.noteUserInput(at: now.addingTimeInterval(-ExtensionFocusGate.userInputWindow))
        XCTAssertTrue(gate.mayTakeSelection(at: now), "5 s exactly")
        XCTAssertFalse(gate.mayTakeSelection(at: now), "spent")
        gate.noteUserInput(at: now.addingTimeInterval(1))
        XCTAssertFalse(gate.mayTakeSelection(at: now), "input from the future (a clock that went back)")
    }

    func testTheExtensionsNextTabJoinsItsWindow() throws {
        let model = try makeModel()
        let store = model.store
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        guard case .tab(let first, let windowID) = host.request(.createWindow, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab")
        }
        // Before step 2 this was declined: a Little Darni window's ID is "not a space".
        guard case .tab(let second, let sameWindow) = host.request(.createTab, by: Self.claude, profile: store.activeProfileID,
                                                                  windowID: windowID) else {
            return XCTFail("tabs.create({windowId}) on its window opens a tab")
        }
        XCTAssertEqual(sameWindow, windowID)
        XCTAssertEqual(store.spaceContaining(tabID: second), store.activeSpaceID)
        XCTAssertEqual(host.window(of: first)?.tabs, [host.bridge(first), host.bridge(second)])
        // tabs.create with no window while the extension's tab is on screen: Chrome's current window is its window.
        guard case .tab(let third, let current) = host.request(.createTab, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab")
        }
        XCTAssertEqual(current, windowID)
        XCTAssertEqual(host.window(of: first)?.tabs.count, 3)
        // With the user's own tab on screen, a tab for the current window is the space's, as before.
        let mine = try XCTUnwrap(store.displayTabs(in: store.activeSpaceID).first { $0.title == "Mine" }).id
        store.selectTab(mine)
        guard case .tab(let fourth, let spaceWindow) = host.request(.createTab, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab")
        }
        XCTAssertNotEqual(spaceWindow, windowID)
        XCTAssertNil(model.extensionSpaceWindows.window(containing: fourth))
        XCTAssertNotNil(model.extensionSpaceWindows.window(containing: third))
    }

    func testAWindowCountsTowardsTheTabRateCap() throws {
        let model = try makeModel()
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        var opened = 0
        for _ in 0..<(ExtensionTabRate.limit + 5) {
            if case .tab = host.request(.createWindow, by: Self.claude, profile: model.store.activeProfileID) { opened += 1 }
        }
        XCTAssertEqual(opened, ExtensionTabRate.limit, "FX-01 holds: a window made as a tab is counted as one")
    }

    func testTheUserMovingTheTabTakesItOutOfTheExtensionsWindow() throws {
        let model = try makeModel()
        let store = model.store
        let other = store.addSpace(name: "Home", profileID: store.activeProfileID)
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        guard case .tab(let agent, let windowID) = host.request(.createWindow, by: Self.claude, profile: store.activeProfileID) else {
            return XCTFail("a tab")
        }
        XCTAssertTrue(store.moveTab(agent, toSpace: other.id))
        XCTAssertNotEqual(host.window(of: agent)?.id, windowID, "in the space it went to, as the user's tab")
        XCTAssertTrue(model.extensionSpaceWindows.windows.isEmpty)
        guard case .declined(let reason) = host.request(.createTab, by: Self.claude, profile: store.activeProfileID, windowID: windowID) else {
            return XCTFail("its window is gone")
        }
        XCTAssertEqual(reason, "window \(windowID) is not a space")
    }

    // MARK: Where it does not apply

    func testAContainerOnScreenKeepsTheParentProfilesExtensionOut() throws {
        let model = try makeModel()
        let store = model.store
        let personal = store.activeProfileID
        let bank = store.addSpace(name: "Bank", profileID: personal)
        let container = try XCTUnwrap(store.createContainer(forSpace: bank.id))
        store.selectSpace(bank.id)
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        XCTAssertEqual(model.extensionWindowTabSpace(for: Self.claude), bank.id, "a browser window's space has the keyboard")
        let bankTabs = store.displayTabs(in: bank.id).count
        guard case .littleArc = host.request(.createWindow, by: Self.claude, profile: personal) else {
            return XCTFail("the container is another engine profile: a Little Darni window of the extension's own profile")
        }
        XCTAssertEqual(store.displayTabs(in: bank.id).count, bankTabs, "nothing added to the container")
        // The container's own copy of the extension sees its space.
        guard case .tab(let tab, _) = host.request(.createWindow, by: Self.claude, profile: container.id) else {
            return XCTFail("a tab in the container")
        }
        XCTAssertEqual(store.spaceContaining(tabID: tab), bank.id)
    }

    func testALittleDarniWindowWithTheKeyboardKeepsLittleDarni() throws {
        let model = try makeModel()
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        let record = model.store.createLittleArcWindow(url: URL(string: "https://b.test/")!, profileID: model.store.activeProfileID)
        model.keyLittleArcID = record.id
        XCTAssertNil(model.extensionWindowTabSpace(for: Self.claude), "a Little Darni window is not a space")
        guard case .littleArc = host.request(.createWindow, by: Self.claude, profile: model.store.activeProfileID) else {
            return XCTFail("a Little Darni window")
        }
    }

    func testAPrivateWindowWithTheKeyboardKeepsTheProfilesTabsOut() throws {
        let model = try makeModel()
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        let privateWindow = model.openPrivateWindow()
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
        privateWindow.hostWindow = window
        model.keyWindowProvider = { window }
        // As the private window's view reports it taking the keyboard: extensions
        // see it as the focused window (`extensionWindowFocus`) from then on.
        model.privateWindowBecameKey(privateWindow.id)
        XCTAssertNil(model.extensionWindowTabSpace(for: Self.claude), "a private window is not a space of the profile")
        let tabs = model.store.displayTabs(in: model.store.activeSpaceID).count
        guard case .littleArc = host.request(.createWindow, by: Self.claude, profile: model.store.activeProfileID) else {
            return XCTFail("as before the switch")
        }
        XCTAssertEqual(model.store.displayTabs(in: model.store.activeSpaceID).count, tabs)
        // A browser window takes the keyboard back (`windowBecameKey` clears the private window's).
        model.keyWindowProvider = { nil }
        model.keyPrivateWindowID = nil
        XCTAssertEqual(model.extensionWindowTabSpace(for: Self.claude), model.store.activeSpaceID)
    }

    func testAnotherExtensionIsNotChangedByClaudesSwitch() throws {
        let model = try makeModel()
        let host = Host(model: model) { [unowned self] in self.clock }
        turnOn(model)
        guard case .littleArc = host.request(.createWindow, by: "aaaabbbbccccddddeeeeffffgggghhhh", profile: model.store.activeProfileID) else {
            return XCTFail("per extension")
        }
    }

    // MARK: The menu item

    func testTheMenuItemIsSavedAndThePreviewNeverWrites() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-wat-menu-\(UUID().uuidString)"))
        let controller = ExtensionsController(defaults: defaults)
        controller.toggleWindowsAsTabs(Self.claude)
        XCTAssertEqual(defaults.stringArray(forKey: ExtensionWindowsAsTabs.defaultsKey), [Self.claude])
        XCTAssertTrue(ExtensionsController(defaults: defaults).windowsAsTabs.isOn(Self.claude), "a relaunch keeps it")
        let preview = ExtensionsController(defaults: defaults)
        preview.usePinsInMemory(ExtensionPins())
        preview.toggleWindowsAsTabs(Self.claude)
        XCTAssertFalse(preview.windowsAsTabs.isOn(Self.claude))
        XCTAssertEqual(defaults.stringArray(forKey: ExtensionWindowsAsTabs.defaultsKey), [Self.claude], "the preview writes nothing")
    }
}
