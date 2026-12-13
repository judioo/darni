import AppKit
import Carbon.HIToolbox
import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Wave 26: sidebar polish (pinned collapse, + menu, Copy URL formats,
/// unread, loading and crashed tabs).
@MainActor
final class Wave26ShellTests: XCTestCase {

    private func makeModel(_ configure: (SidebarStore) -> Void = { _ in }) -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        configure(store)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-w26-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-w26-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-w26-links-\(UUID().uuidString)")!
        model.linkPasteboard = NSPasteboard(name: NSPasteboard.Name("rearc-w26-\(UUID().uuidString)"))
        return model
    }

    private func titles(_ groups: [[ShellMenuItem]]) -> [String] { groups.flatMap { $0.map(\.title) } }

    // MARK: Pinned section

    func testPinnedSectionCollapsesPerWindowFromMenuAndCommand() {
        let model = makeModel()
        let windowA = SidebarWindowID(), windowB = SidebarWindowID()
        model.store.registerWindow(windowA)
        model.store.registerWindow(windowB)
        model.windowBecameKey(windowA)
        let space = model.store.activeSpaceID
        model.store.addTab(kind: .pinned, title: "P", url: URL(string: "https://p.test")!)

        let items = ShellMenus.sidebarItems(model).flatMap { $0 }
        items.first { $0.title == "Collapse Pinned Section" }!.action()
        XCTAssertTrue(model.isPinnedSectionCollapsed(spaceID: space, in: windowA), "the key window collapses")
        XCTAssertFalse(model.isPinnedSectionCollapsed(spaceID: space, in: windowB))

        _ = model.executeCommand(.expandPinnedSection, commandID: nil)
        XCTAssertFalse(model.isPinnedSectionCollapsed(spaceID: space, in: windowA))
        model.togglePinnedSection(spaceID: space, in: windowB)
        XCTAssertTrue(model.isPinnedSectionCollapsed(spaceID: space, in: windowB))
        XCTAssertFalse(model.isPinnedSectionCollapsed(spaceID: space, in: windowA))

        let context = CommandBarContext(store: model.store, isSidebarVisible: true, closedTabStack: ClosedTabStack())
        let commands = AppCommandRegistry.all(in: context)
        XCTAssertTrue(commands.first { $0.action == .collapsePinnedSection }!.isEnabled(in: context))
    }

    // MARK: + menu

    func testNewBoostCreatesForThePageOrOpensTheLibrary() {
        let model = makeModel()
        model.newBoost()
        XCTAssertTrue(model.isBoostLibraryPresented, "no page: the library's New Boost")
        model.isBoostLibraryPresented = false

        let tab = model.store.addTab(kind: .today, title: "Site", url: URL(string: "https://boost.test/page")!)
        model.store.selectTab(tab.id)
        let before = model.store.boostsMatchingPage(tab.url).count
        model.newBoost()
        XCTAssertEqual(model.store.boostsMatchingPage(tab.url).count, before + 1, "a boost for the page on screen")
        XCTAssertFalse(model.isBoostLibraryPresented)
        XCTAssertTrue(titles(ShellMenus.sidebarItems(model)).contains("New Boost"))
    }

    // MARK: Copy URL

    func testCopyURLFormatsWriteThePasteboardAndToast() {
        let model = makeModel()
        let tab = model.store.addTab(kind: .today, title: "Docs (v2)", url: URL(string: "https://docs.test/a")!)
        model.store.selectTab(tab.id)

        model.copyURL()
        XCTAssertEqual(model.linkPasteboard.string(forType: .string), "https://docs.test/a")
        XCTAssertEqual(model.toast?.message, "Copied Current URL")

        model.copyURL(format: .markdown)
        XCTAssertEqual(model.linkPasteboard.string(forType: .string), "[Docs (v2)](https://docs.test/a)")
        XCTAssertEqual(model.toast?.message, "Copied Current URL")

        _ = model.executeCommand(.copyAsQuote, commandID: nil)
        XCTAssertEqual(model.linkPasteboard.string(forType: .string), "> [Docs (v2)](https://docs.test/a)",
                       "a tab without a live page quotes the link")

        let menu = ShellMenus.copyLink(model).flatMap { $0 }
        let markdown = menu.first { $0.title == "Copy URL as Markdown" }
        XCTAssertEqual(markdown?.menuKeyEquivalent, "c")
        XCTAssertEqual(markdown?.modifiers, [.command, .shift, .option])
        XCTAssertNotNil(menu.first { $0.title == "Copy URL as Quote" })
    }

    // MARK: Unread

    func testBackgroundTitleChangeMarksAPinnedTabUnread() {
        let model = makeModel()
        let pinned = model.store.addTab(kind: .pinned, title: "Inbox", url: URL(string: "https://mail.test/")!)
        let other = model.store.addTab(kind: .today, title: "Other", url: URL(string: "https://other.test/")!)
        let engine = model.engineHost.engine(for: pinned, profileID: model.profileID(for: pinned))
        model.observedPageTitles[pinned.id] = "Inbox"
        model.store.selectTab(other.id)

        model.lastNavigationAt[pinned.id] = Date()
        model.pageTitleChanged("(1) Inbox", engine: engine, tabID: pinned.id)
        XCTAssertEqual(model.store.tab(withID: pinned.id)?.isUnread, false, "right after a load the title is settling")

        model.lastNavigationAt[pinned.id] = Date(timeIntervalSinceNow: -30)
        model.pageTitleChanged("(2) Inbox", engine: engine, tabID: pinned.id)
        XCTAssertEqual(model.store.tab(withID: pinned.id)?.isUnread, true)

        model.selectTab(pinned.id)
        XCTAssertEqual(model.store.tab(withID: pinned.id)?.isUnread, false, "seeing it clears the dot")
        model.pageTitleChanged("(3) Inbox", engine: engine, tabID: pinned.id)
        XCTAssertEqual(model.store.tab(withID: pinned.id)?.isUnread, false, "a title change on screen is seen")
    }

    // MARK: Loading and crashed tabs

    func testWebKitCrashShowsTheSadTabUntilReload() throws {
        let model = makeModel()
        let tab = model.store.addTab(kind: .today, title: "Page", url: URL(string: "about:blank")!)
        let engine = try XCTUnwrap(model.engineHost.engine(for: tab, profileID: model.profileID(for: tab)) as? WKEngine)
        XCTAssertEqual(model.tabActivity(tab.id), .idle)
        XCTAssertEqual(model.tabActivity(UUID()), .idle, "a tab without an engine is idle")

        engine.webViewWebContentProcessDidTerminate(engine.webView)
        XCTAssertEqual(model.tabActivity(tab.id), .crashed)
        XCTAssertFalse(engine.isLoading)

        engine.webView(engine.webView, didStartProvisionalNavigation: nil)
        XCTAssertEqual(model.tabActivity(tab.id), .loading(progress: engine.loadProgress), "Reload starts a new page")
    }

    // MARK: Split View

    func testFlipAndExpandCurrentSplitFromMenuAndCommandBar() throws {
        let model = makeModel()
        let window = SidebarWindowID()
        model.store.registerWindow(window)
        model.windowBecameKey(window)
        let a = model.store.addTab(kind: .today, title: "A", url: URL(string: "https://a.test")!)
        model.store.selectTab(a.id)
        model.addSplitView(orientation: .horizontal)
        let split = try XCTUnwrap(model.activeSplit(in: window))
        XCTAssertEqual(split.orientation, .horizontal)

        let items = ShellMenus.sidebarItems(model).flatMap { $0 }
        items.first { $0.title == "Flip Split Orientation" }!.action()
        XCTAssertEqual(model.store.split(withID: split.id)?.orientation, .vertical)
        _ = model.executeCommand(.flipSplitOrientation, commandID: nil)
        XCTAssertEqual(model.store.split(withID: split.id)?.orientation, .horizontal)

        items.first { $0.title == "Expand Current Split" }!.action()
        let current = try XCTUnwrap(model.store.split(withID: split.id))
        XCTAssertEqual(model.expandedSplitPane(current, in: window), current.focusTabID)
        XCTAssertEqual(model.visibleSplitPanes(current, in: window).map(\.id), [current.focusTabID])
        XCTAssertEqual(model.visibleSplitPanes(current, in: SidebarWindowID()).count, 2, "another window keeps the split")
        _ = model.executeCommand(.expandSplitPane, commandID: nil)
        XCTAssertNil(model.expandedSplitPane(current, in: window))

        let context = CommandBarContext(store: model.store, isSidebarVisible: true, closedTabStack: ClosedTabStack())
        let commands = AppCommandRegistry.all(in: context)
        XCTAssertTrue(commands.first { $0.action == .expandSplitPane }!.isEnabled(in: context))
        model.unsplit(split.id)
        XCTAssertFalse(commands.first { $0.action == .flipSplitOrientation }!.isEnabled(in: context), "no split, no flip")
    }

    // MARK: Command bar

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ characters: String = "\t") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func flags(_ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)!
    }

    func testTheCompletionIsARowAndTabTakesIt() {
        let model = makeModel()
        model.newTab()
        model.commandBarText = "git"
        XCTAssertEqual(model.commandBarCompletion, "github.com")
        XCTAssertEqual(model.commandBarCompletionSuffix, "hub.com")
        XCTAssertEqual(model.commandBarText, "git", "the field holds what was typed")
        XCTAssertEqual(model.commandBarResults.first?.kind, .search, "Return searches \"git\"")
        XCTAssertEqual(model.commandBarResults[1].destinationURL, URL(string: "https://github.com/"), "github.com is one ↓ away")
        XCTAssertNotNil(model.commandBarSiteSearchSuggestion, "the field offers Search GitHub: Tab is that")
        XCTAssertNil(model.commandBarTabCompletionRowID, "so no row shows a Tab keycap")
        model.commandBarText = "gi"
        XCTAssertEqual(model.commandBarCompletionSuffix, "thub.com", "a row stays through a deletion: nothing is filled in to fight it")
        model.commandBarText = "gith"
        XCTAssertEqual(model.commandBarCompletionSuffix, "ub.com")
        XCTAssertTrue(model.acceptCommandBarCompletion())
        XCTAssertEqual(model.commandBarText, "github.com")
        XCTAssertEqual(model.commandBarResults.first?.kind, .openURL, "now the typed text is the address")
        XCTAssertNil(model.commandBarTabCompletionRowID)
        XCTAssertFalse(model.acceptCommandBarCompletion())
        model.commandBarText = ">git"
        XCTAssertNil(model.commandBarCompletion, "commands do not complete")
    }

    func testRoutingModifiersOpenNewTabSplitAndLittleArc() throws {
        let model = makeModel()
        let page = model.store.addTab(kind: .today, title: "Page", url: URL(string: "https://page.test/")!)
        model.store.selectTab(page.id)

        // ⌘L then ⌘↩: the page stays, the result opens in a new tab.
        model.focusLocation()
        model.commandBarText = "https://one.test/"
        model.submitCommandBar(route: .newTab)
        XCTAssertFalse(model.isCommandBarPresented)
        XCTAssertEqual(model.store.tab(withID: page.id)?.url.absoluteString, "https://page.test/")
        XCTAssertEqual(model.store.selectedTab?.url.absoluteString, "https://one.test/")
        let one = try XCTUnwrap(model.store.selectedTab)

        // ⌘T then ⌥↩: the new tab becomes a pane next to the tab shown before.
        model.newTab()
        model.commandBarText = "https://two.test/"
        model.submitCommandBar(route: .splitView)
        let split = try XCTUnwrap(model.store.splitContaining(tabID: one.id)?.split)
        XCTAssertEqual(Set(split.tabs.map(\.url.absoluteString)), ["https://one.test/", "https://two.test/"])
        XCTAssertEqual(model.store.selectedItemID, split.id)

        // ⌘T then ⇧↩: Little Arc, and the empty new tab goes away.
        model.selectTab(page.id)
        let tabsBefore = model.store.displayTabs().count
        model.newTab()
        model.commandBarText = "https://three.test/"
        model.submitCommandBar(route: .littleArc)
        XCTAssertEqual(model.store.littleArcLiveWindows.last?.url.absoluteString, "https://three.test/")
        XCTAssertEqual(model.store.displayTabs().count, tabsBefore, "no blank tab left behind")
        XCTAssertEqual(model.store.selectedTabID, page.id)
    }

    func testCtrlTabSwitcherCyclesRecentTabsAndCommitsOnRelease() {
        let model = makeModel()
        var clock = Date(timeIntervalSince1970: 5_000)
        model.store.now = { clock }
        let a = model.store.addTab(kind: .today, title: "A", url: URL(string: "https://a.test")!)
        let b = model.store.addTab(kind: .today, title: "B", url: URL(string: "https://b.test")!)
        let c = model.store.addTab(kind: .today, title: "C", url: URL(string: "https://c.test")!)
        for tab in [a, b, c] {
            clock += 5
            model.store.selectTab(tab.id)
        }

        XCTAssertTrue(model.handleTabSwitcherEvent(key(48, .control)))
        XCTAssertEqual(model.tabSwitcher?.highlighted.id, b.id)
        XCTAssertTrue(model.handleTabSwitcherEvent(key(48, .control)))
        XCTAssertEqual(model.tabSwitcher?.highlighted.id, a.id)
        XCTAssertTrue(model.handleTabSwitcherEvent(key(48, [.control, .shift], "\u{19}")))
        XCTAssertEqual(model.tabSwitcher?.highlighted.id, b.id, "Shift steps back")
        XCTAssertFalse(model.handleTabSwitcherEvent(flags([])), "the release passes through")
        XCTAssertNil(model.tabSwitcher)
        XCTAssertEqual(model.store.selectedTabID, b.id, "releasing Control picks the highlighted tab")

        XCTAssertTrue(model.handleTabSwitcherEvent(key(48, .control)))
        XCTAssertTrue(model.handleTabSwitcherEvent(key(53, .control, "\u{1b}")))
        XCTAssertNil(model.tabSwitcher, "Escape cancels")
        XCTAssertEqual(model.store.selectedTabID, b.id)
        XCTAssertFalse(model.handleTabSwitcherEvent(key(48, [])), "plain Tab is the page's")

        // The menu item (no Control held) switches at once to the previous tab.
        model.cycleRecentTabs(forward: true, controlHeld: false)
        XCTAssertNil(model.tabSwitcher)
        XCTAssertEqual(model.store.selectedTabID, c.id)
        XCTAssertEqual(titles(ShellMenus.tabSwitcher(model)), ["Tab Switcher (Forward)", "Tab Switcher (Backward)"])
    }

    // MARK: Little Arc

    func testBlankLittleArcFocusesItsAddressAndNavigates() throws {
        let model = makeModel()
        let record = model.openBlankLittleArc()
        XCTAssertEqual(record.url.absoluteString, "about:blank")
        XCTAssertEqual(model.littleArcFocusRequest, record.id, "the address field starts editing")
        XCTAssertTrue(model.navigateLittleArc(record.id, to: "https://little.test/page"))
        XCTAssertEqual(model.store.littleArcWindow(withID: record.id)?.url.absoluteString, "https://little.test/page")
        XCTAssertFalse(model.navigateLittleArc(record.id, to: "javascript:alert(1)"), "the URL policy still applies")
        XCTAssertFalse(model.navigateLittleArc(UUID(), to: "https://little.test/"))

        // ⌘L in a key Little Arc edits its address; Ctrl+Tab stays out of it.
        model.littleArcFocusRequest = nil
        model.keyLittleArcID = record.id
        model.focusLocation()
        XCTAssertEqual(model.littleArcFocusRequest, record.id)
        XCTAssertFalse(model.isCommandBarPresented)
        XCTAssertTrue(model.navigationEngine === model.littleArcEngine(for: record.id), "⌘[ / ⌘] act on the Little Darni")
        let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: 0, context: nil,
                                   characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        XCTAssertFalse(model.handleTabSwitcherEvent(tab))
        model.windowBecameKey(SidebarWindowID())
        XCTAssertNil(model.keyLittleArcID, "a browser window taking key ends it")
    }

    func testLittleArcProfileMenuMovesThePage() throws {
        let model = makeModel()
        let work = model.store.addProfile(name: "Work")
        let record = model.openLittleArc(url: URL(string: "https://little.test/")!)
        let before = model.littleArcEngine(for: record.id)
        model.changeLittleArcProfile(record.id, to: work.id)
        XCTAssertEqual(model.store.littleArcWindow(withID: record.id)?.profileID, work.id)
        XCTAssertNil(model.engineHost.existingLittleArcEngine(record.id, profileID: record.profileID), "the old profile's page is gone")
        XCTAssertFalse(model.littleArcEngine(for: record.id) === before)
        XCTAssertEqual((model.littleArcEngine(for: record.id) as? WKEngine)?.profileContext.profileID, work.id)
    }

    func testLittleArcMenusAndHotkeyPreference() {
        let model = makeModel()
        model.littleArcHotkeyDefaults = UserDefaults(suiteName: "rearc-w26-hotkey-\(UUID().uuidString)")!
        model.startLittleArcHotkey()
        XCTAssertFalse(model.isLittleArcHotkeyEnabled, "off until turned on")
        XCTAssertNil(model.littleArcHotkey)
        XCTAssertEqual(GlobalHotkey.carbonModifiers([.command, .option]), UInt32(cmdKey | optionKey))
    }

    func testOptionCommandClickIsTakenOnceWithinTwoSeconds() {
        let model = makeModel()
        let now = Date()
        model.noteMouseDown(modifiers: [.command, .option], at: now)
        XCTAssertTrue(model.takeLittleArcClick(now: now.addingTimeInterval(0.3)))
        XCTAssertFalse(model.takeLittleArcClick(now: now.addingTimeInterval(0.4)), "one click, one Little Darni")
        model.noteMouseDown(modifiers: [.command], at: now)
        XCTAssertFalse(model.takeLittleArcClick(now: now), "⌘-click stays a tab")
        model.noteMouseDown(modifiers: [.command, .option], at: now)
        XCTAssertFalse(model.takeLittleArcClick(now: now.addingTimeInterval(3)), "too late for that click")
    }

    /// Little ReArc opens at the owner's size, kept on smaller screens.
    func testLittleArcDefaultSizeFitsTheScreen() {
        XCTAssertEqual(LittleArcWindowView.defaultSize(within: nil), CGSize(width: 1270, height: 920))
        XCTAssertEqual(LittleArcWindowView.defaultSize(within: CGSize(width: 1728, height: 1079)), CGSize(width: 1270, height: 920))
        XCTAssertEqual(LittleArcWindowView.defaultSize(within: CGSize(width: 1280, height: 775)), CGSize(width: 1200, height: 695))
        XCTAssertEqual(LittleArcWindowView.defaultSize(within: CGSize(width: 300, height: 200)), CGSize(width: 420, height: 320))
    }

    // MARK: Air Traffic Control

    func testAirTrafficControlRoutesExternalLinksToASpace() throws {
        let model = makeModel { store in store.addSpace(name: "Work") }
        model.linkRouting = LinkRoutingState()
        model.externalLinkDestination = .littleArc
        let work = try XCTUnwrap(model.store.spaces.first { $0.name == "Work" })
        let page = model.store.addTab(kind: .today, title: "Here", url: URL(string: "https://here.test/")!)
        model.store.selectTab(page.id)

        let rule = model.addLinkRoutingRule()
        XCTAssertEqual(rule.pattern, "here.test", "a new rule starts from the page on screen")
        model.linkRouting.rules[0].pattern = "github.com"
        model.linkRouting.rules[0].destination = .space(work.id)
        XCTAssertEqual(LinkRoutingState.load(from: model.externalLinkDefaults).rules.first?.pattern, "github.com", "saved")
        XCTAssertEqual(model.describeExternalRoute("github.com/rearc"), "New tab in Work")
        XCTAssertNil(model.describeExternalRoute("  "))
        // The tester reads the text by the command bar's rule (`URLEntry.classify`): a host with a
        // port is http, as the bar opens it, and text that is no address is no link.
        // A rule only the http address matches.
        model.linkRouting.rules[0].matchType = .contains
        model.linkRouting.rules[0].pattern = "http://localhost:3000"
        XCTAssertEqual(model.describeExternalRoute("localhost:3000/admin"), "New tab in Work", "http, as the command bar opens it")
        XCTAssertEqual(model.describeExternalRoute("http://localhost:3000/admin"), "New tab in Work")
        let noLink = ExternalLinkRouting.describe(.rejected, in: model.store)
        for typed in ["red pandas", "javascript:alert(1)", "java\tscript:alert(1)", "facetime:+15550100", "someapp:x"] {
            XCTAssertEqual(model.describeExternalRoute(typed), noLink, typed)
        }
        model.linkRouting.rules[0].matchType = .domain
        model.linkRouting.rules[0].pattern = "github.com"

        model.openExternalURL(URL(string: "https://github.com/rearc")!)
        XCTAssertEqual(model.store.activeSpaceID, work.id, "the rule's space comes to the front")
        XCTAssertEqual(model.linkOrSavedAddress(of: model.store.selectedTab?.id)?.absoluteString, "https://github.com/rearc")
        XCTAssertTrue(model.store.littleArcLiveWindows.isEmpty)

        model.openExternalURL(URL(string: "https://elsewhere.test/")!)
        XCTAssertEqual(model.linkOrSavedAddress(of: model.store.littleArcLiveWindows.last?.id)?.absoluteString, "https://elsewhere.test/",
                       "other links use the default")

        model.removeLinkRoutingRule(rule.id)
        XCTAssertTrue(model.linkRouting.rules.isEmpty)
        var presented = 0
        model.presentAirTrafficControl = { presented += 1 }
        _ = model.executeCommand(.showAirTrafficControl, commandID: nil)
        XCTAssertEqual(presented, 1)
    }

    /// RC-802 AC-01: a rule's archived space comes back for the link, which
    /// opens there; the default route never takes it.
    func testAirTrafficControlRestoresAnArchivedSpaceForItsLink() throws {
        let model = makeModel { store in store.addSpace(name: "Work") }
        model.externalLinkDestination = .littleArc
        let work = try XCTUnwrap(model.store.spaces.first { $0.name == "Work" })
        model.linkRouting = LinkRoutingState(rules: [LinkRoutingRule(pattern: "github.com", destination: .space(work.id))])
        model.archiveSpace(work.id)
        XCTAssertEqual(model.store.space(withID: work.id)?.isArchived, true)

        model.openExternalURL(URL(string: "https://github.com/rearc")!)
        XCTAssertEqual(model.store.space(withID: work.id)?.isArchived, false, "restored for the link")
        XCTAssertEqual(model.store.activeSpaceID, work.id)
        XCTAssertEqual(model.linkOrSavedAddress(of: model.store.selectedTab?.id)?.absoluteString, "https://github.com/rearc")
        XCTAssertTrue(model.store.littleArcLiveWindows.isEmpty, "not the default route")
        XCTAssertEqual(model.toast?.message, "Restored Work for a link")
    }

    /// RC-802 AC-01, the rule's "already open" branch: the archived space's
    /// own tab at the link's URL is focused once the space is back.
    func testAirTrafficControlRestoresAnArchivedSpaceToFocusItsOpenTab() throws {
        let model = makeModel { store in store.addSpace(name: "Work") }
        model.externalLinkDestination = .littleArc
        let work = try XCTUnwrap(model.store.spaces.first { $0.name == "Work" })
        let link = URL(string: "https://github.com/rearc")!
        let open = model.store.addTab(kind: .pinned, title: "ReArc", url: link, in: work.id)
        model.linkRouting = LinkRoutingState(rules: [LinkRoutingRule(pattern: "github.com", destination: .space(work.id))])
        model.archiveSpace(work.id)

        model.openExternalURL(link)
        XCTAssertEqual(model.store.space(withID: work.id)?.isArchived, false, "restored for the link")
        XCTAssertEqual(model.store.activeSpaceID, work.id)
        XCTAssertEqual(model.store.selectedItemID, open.id, "the tab already there, not a new one")
        XCTAssertEqual(model.store.displayTabs(in: work.id).filter { $0.url == link }.count, 1)
        XCTAssertEqual(model.toast?.message, "Restored Work for a link")
    }

    // MARK: Site Control Center

    func testSiteControlCenterBoostsZoomAndSiteData() async throws {
        let model = makeModel()
        let url = URL(string: "https://docs.test/page")!
        let tab = model.store.addTab(kind: .today, title: "Docs", url: url)
        model.store.selectTab(tab.id)
        let engine = try XCTUnwrap(model.engineHost.engine(for: tab, profileID: model.profileID(for: tab)) as? WKEngine)

        XCTAssertTrue(model.store.boostsMatchingPage(url).isEmpty)
        model.newBoost()
        let boost = try XCTUnwrap(model.store.boostsMatchingPage(url).first)
        model.setBoostEnabled(boost.0.manifest.id, enabled: !boost.1.enabled)
        XCTAssertEqual(model.store.boostsMatchingPage(url).first?.1.enabled, !boost.1.enabled)
        XCTAssertTrue(model.store.boostsMatchingPage(URL(string: "about:blank")!).isEmpty)

        model.stepZoom(.zoomIn, on: engine)
        XCTAssertEqual(engine.zoomFactor, PageZoom.factor(after: .zoomIn, from: 1), accuracy: PageZoom.tolerance)
        model.stepZoom(.reset, on: engine)
        XCTAssertTrue(PageZoom.isDefault(engine.zoomFactor))

        // A page that never loaded is no site's page yet: nothing is cleared for the address it was asked for.
        XCTAssertTrue(engine.canClearSiteData)
        for kind in SiteDataKind.allCases {
            let outcome = await engine.clearSiteData(kind, origin: "https://docs.test")
            XCTAssertEqual(outcome, .pageChanged)
        }

        let before = model.siteControlCenterRequest
        _ = model.executeCommand(.showSiteControlCenter, commandID: nil)
        XCTAssertEqual(model.siteControlCenterRequest, before + 1)
        let context = CommandBarContext(store: model.store, isSidebarVisible: true, closedTabStack: ClosedTabStack())
        XCTAssertTrue(AppCommandRegistry.all(in: context).first { $0.action == .showSiteControlCenter }!.isEnabled(in: context))
    }
}
