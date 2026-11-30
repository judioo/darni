import XCTest
@testable import SidebarModel

/// Open New Windows as Tabs (agent integration step 2): an extension's
/// `windows.create` opens a tab in the space on screen instead of a Little
/// Darni window, while the extension still sees a window holding only its own
/// tabs. Off for every extension until the user turns it on.
final class ExtensionWindowsAsTabsTests: XCTestCase {
    private static let claude = "fcoeoabgfenejglbffodgkkbkcdhcgfn"

    // MARK: The switch

    func testOffForEveryExtensionUntilTurnedOn() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-windows-as-tabs-\(UUID().uuidString)"))
        var setting = ExtensionWindowsAsTabs.load(from: defaults)
        XCTAssertFalse(setting.isOn(Self.claude), "absent key: off (a new install, or a profile from a build before the switch)")
        XCTAssertFalse(setting.isOn(""), "a request without an extension's id is never on")
        setting.toggle(Self.claude)
        XCTAssertTrue(setting.isOn(Self.claude))
        XCTAssertFalse(setting.isOn("aaaabbbbccccddddeeeeffffgggghhhh"), "per extension")
        setting.save(to: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: ExtensionWindowsAsTabs.defaultsKey), [Self.claude])
        XCTAssertTrue(ExtensionWindowsAsTabs.load(from: defaults).isOn(Self.claude), "survives a relaunch")
        setting.toggle(Self.claude)
        setting.save(to: defaults)
        XCTAssertNil(defaults.object(forKey: ExtensionWindowsAsTabs.defaultsKey), "all off leaves no key behind")
        setting.toggle("")
        XCTAssertTrue(setting.extensionIDs.isEmpty, "an empty id is never stored")
    }

    // MARK: Placement

    private let current = UUID(), other = UUID(), container = UUID()

    private func place(_ kind: ExtensionTabRequestKind, windowTabSpace: UUID?, current c: UUID? = nil, quiet: Bool = false,
                       spaces: [UUID]? = nil) -> ExtensionTabPlacement {
        let request = ExtensionTabRequest(id: 1, profileID: 1, kind: kind, extensionID: Self.claude)
        // The extension lives in the profile of `current` and `other`; `container` is its own engine profile.
        return ExtensionTabPlacement.resolve(request, currentSpace: c ?? current, windowSpace: nil,
                                             spaces: spaces ?? [current, other, container], quiet: quiet,
                                             windowTabSpace: windowTabSpace) { [container] in $0 != container }
    }

    func testOffAWindowIsALittleDarniWindowAsBefore() {
        XCTAssertEqual(place(.createWindow, windowTabSpace: nil), .littleArc)
    }

    func testOnAWindowIsATabOfTheSpaceOnScreen() {
        XCTAssertEqual(place(.createWindow, windowTabSpace: current), .newTab(space: current))
    }

    func testOnlyWindowsChange() {
        // tabs.create, options pages and activation keep their own rules, whatever the switch.
        XCTAssertEqual(place(.createTab, windowTabSpace: other), .newTab(space: current))
        XCTAssertEqual(place(.optionsPage, windowTabSpace: other), .newTab(space: current))
        XCTAssertEqual(place(.activate, windowTabSpace: current), .decline("no tab to activate"))
    }

    func testAContainerOnScreenKeepsAnotherProfilesExtensionOut() {
        // The container is a separate engine profile: the parent profile's extension cannot see it,
        // so its window stays a Little Darni window of its own profile, never a tab in the container.
        XCTAssertEqual(place(.createWindow, windowTabSpace: container, current: container), .littleArc)
    }

    func testTheContainersOwnExtensionOpensItsTabThere() {
        // A copy installed in the container's own profile sees the container's space (as tabs.create does).
        let request = ExtensionTabRequest(id: 1, profileID: 7, kind: .createWindow, extensionID: Self.claude)
        let placed = ExtensionTabPlacement.resolve(request, currentSpace: container, windowSpace: nil, spaces: [container, current],
                                                   windowTabSpace: container) { [container] in $0 == container }
        XCTAssertEqual(placed, .newTab(space: container))
    }

    func testASpaceThatIsNotListedGetsNoTab() {
        // Archived (or gone) between the request and the answer: nothing would show the tab.
        XCTAssertEqual(place(.createWindow, windowTabSpace: UUID()), .littleArc)
    }

    func testAnInstallingExtensionsWindowTabWaitsInTheBackground() {
        XCTAssertEqual(place(.createWindow, windowTabSpace: current, quiet: true), .backgroundTab(space: current))
        XCTAssertEqual(place(.createWindow, windowTabSpace: nil, quiet: true), .littleArc, "switch off: as before")
        XCTAssertEqual(place(.createTab, windowTabSpace: nil, quiet: true), .backgroundTab(space: current), "as before")
    }

    // MARK: The extension's window inside the space

    func testTheNewWindowHoldsOnlyItsOwnTabFirst() {
        // Claude in Chrome takes windows.create(...).tabs[0] as its tab and groups and drives it.
        let space = UUID(), mine = UUID(), yours = UUID(), agent = UUID()
        var windows = ExtensionSpaceWindows()
        let key = windows.open(tab: agent, in: space)
        let bridge = bridgeIDs([yours, mine, agent])
        let seen = windows.logicalWindows(space: space, tabs: [yours, mine, agent], selected: agent, focused: true, bridge: bridge)
        XCTAssertEqual(seen.map(\.key), [space, key])
        XCTAssertEqual(seen[1].tabs, [bridge(agent)!], "only the extension's tab, so tabs[0] is the new tab")
        XCTAssertEqual(seen[1].activeTab, bridge(agent))
        XCTAssertTrue(seen[1].focused, "the user is looking at it")
        XCTAssertEqual(seen[0].tabs, [bridge(yours)!, bridge(mine)!], "the user's tabs stay in the space's own window")
        XCTAssertNil(seen[0].activeTab, "its selected tab is the extension window's")
        XCTAssertFalse(seen[0].focused)
    }

    func testTabsJoinTheWindowAndLeaveWithTheSpace() {
        let space = UUID(), elsewhere = UUID(), first = UUID(), second = UUID(), user = UUID()
        var windows = ExtensionSpaceWindows()
        let key = windows.open(tab: first, in: space)
        XCTAssertTrue(windows.add(tab: second, to: key))
        XCTAssertFalse(windows.add(tab: user, to: UUID()), "no such window")
        let bridge = bridgeIDs([user, first, second])
        var seen = windows.logicalWindows(space: space, tabs: [user, first, second], selected: user, focused: true, bridge: bridge)
        XCTAssertEqual(seen[1].tabs, [bridge(first)!, bridge(second)!])
        XCTAssertEqual(seen[1].activeTab, bridge(second), "not on screen: its newest tab")
        XCTAssertTrue(seen[0].focused, "the user's own tab is on screen")
        XCTAssertEqual(seen[0].activeTab, bridge(user))

        // The user drags the first tab to another space: it is the user's now.
        seen = windows.logicalWindows(space: space, tabs: [user, second], selected: user, focused: true, bridge: bridge)
        XCTAssertEqual(seen[1].tabs, [bridge(second)!], "already left before pruning")
        windows.prune { $0 == first ? elsewhere : space }
        XCTAssertEqual(windows.window(withID: key)?.tabs, [second])
        windows.prune { $0 == second ? nil : space }
        XCTAssertNil(windows.window(withID: key), "closed: the window is gone with its last tab")
        XCTAssertTrue(windows.logicalWindows(space: space, tabs: [user], selected: user, focused: true, bridge: bridge).count == 1)
    }

    func testAnotherSpacesWindowsStayOut() {
        let space = UUID(), elsewhere = UUID(), agent = UUID(), user = UUID()
        var windows = ExtensionSpaceWindows()
        windows.open(tab: agent, in: elsewhere)
        let bridge = bridgeIDs([user, agent])
        let seen = windows.logicalWindows(space: space, tabs: [user], selected: user, focused: false, bridge: bridge)
        XCTAssertEqual(seen.map(\.key), [space])
        XCTAssertFalse(seen[0].focused, "not on screen")
    }

    func testATabIsInOneWindowOnly() {
        let space = UUID(), agent = UUID()
        var windows = ExtensionSpaceWindows()
        let first = windows.open(tab: agent, in: space)
        let second = windows.open(tab: agent, in: space)
        XCTAssertNil(windows.window(withID: first), "it moved to the new window, and the empty one went")
        XCTAssertEqual(windows.window(containing: agent)?.id, second)
    }

    func testUnloadedTabsAreInNoWindow() {
        // As before, only tabs with an engine are reported; the window is there without them.
        let space = UUID(), agent = UUID(), asleep = UUID()
        var windows = ExtensionSpaceWindows()
        let key = windows.open(tab: agent, in: space)
        windows.add(tab: asleep, to: key)
        let bridge = bridgeIDs([agent])
        let seen = windows.logicalWindows(space: space, tabs: [agent, asleep], selected: asleep, focused: true, bridge: bridge)
        XCTAssertEqual(seen[1].tabs, [bridge(agent)!])
        XCTAssertNil(seen[1].activeTab, "its selected tab has no engine")
        XCTAssertTrue(seen[1].focused)
    }

    /// Bridge tab IDs for the tabs that have an engine, in creation order.
    private func bridgeIDs(_ tabs: [UUID]) -> (UUID) -> UInt64? {
        let ids = Dictionary(uniqueKeysWithValues: tabs.enumerated().map { ($1, UInt64($0 + 1)) })
        return { ids[$0] }
    }

    /// Security's line under the switch (2026-11-30, with DB-01): it moves windows, it grants nothing.
    func testTheMenuSaysItGivesNoNewAccess() {
        XCTAssertEqual(ExtensionWindowsAsTabs.label, "Open New Windows as Tabs")
        XCTAssertEqual(ExtensionWindowsAsTabs.note,
                       "This only changes where the extension\u{2019}s windows open. It gives the extension no new access.")
    }
}
