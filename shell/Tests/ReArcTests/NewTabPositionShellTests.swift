import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Settings › General › New tabs open (owner, 2026-12-13), through the shell: ⌘T and
/// "+ New Tab" (the command bar's new tab), the New Tab command, a link opened in a new tab,
/// a link from another app, a private window's own list, and the setting itself.
@MainActor
final class NewTabPositionShellTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(string: "https://\(name).test/")! }

    private struct Fixture {
        let model: BrowserViewModel
        let defaults: UserDefaults
        let a: Tab, b: Tab, c: Tab
        var store: SidebarStore { model.store }
    }

    /// Today tabs A, B, C from the top, B on show. The setting is kept in a scratch suite.
    private func make(_ position: NewTabPosition? = nil) throws -> Fixture {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
        let c = store.addTab(kind: .today, title: "C", url: url("c"))
        let b = store.addTab(kind: .today, title: "B", url: url("b"))
        let a = store.addTab(kind: .today, title: "A", url: url("a"))
        store.selectTab(b.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-new-tab-position-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        let suite = "darni-new-tab-position-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        model.externalLinkDefaults = defaults
        model.tabUnloadDefaults = try XCTUnwrap(UserDefaults(suiteName: suite + "-sleep"))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite + "-sleep") }
        model.commandBarServices = WebKitCommandBarServices(defaults: try XCTUnwrap(UserDefaults(suiteName: suite + "-bar")))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite + "-bar") }
        model.searchSuggestionsHeld = true
        model.commandBarCollapseHold = 0
        if let position { model.newTabPosition = position }
        return Fixture(model: model, defaults: defaults, a: a, b: b, c: c)
    }

    private func today(_ f: Fixture) -> [String] {
        f.store.content(for: f.store.activeSpaceID).today.map(title)
    }

    private func pinned(_ f: Fixture) -> [String] {
        f.store.content(for: f.store.activeSpaceID).pinned.map(title)
    }

    private func title(_ entry: SidebarEntry) -> String {
        switch entry {
        case .tab(let tab): return tab.url.host().map { String($0.dropLast(5)).uppercased() } ?? tab.title
        case .split(let split): return "[" + split.tabs.map { title(.tab($0)) }.joined(separator: "|") + "]"
        case .folder(let folder): return folder.title + "{" + folder.children.map(title).joined(separator: ",") + "}"
        case .tabGroup(let reference): return "(" + reference.group.members.map { title($0.entry) }.joined(separator: ",") + ")"
        case .easel: return "easel"
        }
    }

    /// ⌘T, or a click on "+ New Tab" (both are `newTab()`), then an address and Return.
    @discardableResult
    private func openFromCommandBar(_ f: Fixture, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Tab {
        let before = Set(f.store.displayTabs().map(\.id))
        f.model.newTab()
        XCTAssertTrue(f.model.isCommandBarPresented, file: file, line: line)
        XCTAssertEqual(Set(f.store.displayTabs().map(\.id)), before, "⌘T makes no tab until a page is chosen", file: file, line: line)
        f.model.commandBarText = url(name).absoluteString
        f.model.submitCommandBar()
        let tab = try XCTUnwrap(f.store.displayTabs().first { !before.contains($0.id) }, "no new tab", file: file, line: line)
        XCTAssertEqual(f.store.selectedTabID, tab.id, "⌘T's tab is shown", file: file, line: line)
        return tab
    }

    // MARK: - ⌘T and "+ New Tab"

    func testCommandTOpensWhereTheSettingSays() throws {
        let top = try make()
        XCTAssertEqual(top.model.newTabPosition, .top)
        try openFromCommandBar(top, "n")
        XCTAssertEqual(today(top), ["N", "A", "B", "C"], "the default: the top of Today, as before the setting")
        XCTAssertNil(top.model.sidebarRowReveal, "and nothing new asks the list to scroll")

        let below = try make(.belowCurrent)
        let first = try openFromCommandBar(below, "n")
        XCTAssertEqual(today(below), ["A", "B", "N", "C"])
        XCTAssertEqual(below.model.sidebarRowReveal?.id, first.id, "its row is scrolled into view")
        // The new tab is now the current one: the next goes under it.
        try openFromCommandBar(below, "m")
        XCTAssertEqual(today(below), ["A", "B", "N", "M", "C"])

        let above = try make(.aboveCurrent)
        try openFromCommandBar(above, "n")
        XCTAssertEqual(today(above), ["A", "N", "B", "C"])
        try openFromCommandBar(above, "m")
        XCTAssertEqual(today(above), ["A", "M", "N", "B", "C"])

        let bottom = try make(.bottom)
        let last = try openFromCommandBar(bottom, "n")
        try openFromCommandBar(bottom, "m")
        XCTAssertEqual(today(bottom), ["A", "B", "C", "N", "M"], "the top tab stays the oldest")
        XCTAssertNotNil(bottom.model.sidebarRowReveal)
        XCTAssertNotEqual(bottom.model.sidebarRowReveal?.id, last.id)
    }

    func testCommandTFromAPinnedTabAFolderAGroupAndASplit() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let below = position == .belowCurrent
            // Pinned: the top of Today, as at the default. A new tab is never pinned by itself.
            let pin = try make(position)
            let p = pin.store.addTab(kind: .pinned, title: "P", url: url("p"))
            pin.model.selectTab(p.id)
            let fromPin = try openFromCommandBar(pin, "n")
            XCTAssertEqual(today(pin), ["N", "A", "B", "C"], "\(position)")
            XCTAssertEqual(pinned(pin), ["P"], "\(position)")
            XCTAssertEqual(pin.store.kind(of: fromPin.id), .today)
            XCTAssertNil(pin.store.tab(withID: fromPin.id)?.savedURL)
            XCTAssertEqual(pin.model.closeKind(of: fromPin.id), .archive, "⌘W closes it, as any Today tab")

            // In a folder (folders are in the Pinned section): the top of Today too.
            let folder = try make(position)
            let inFolder = folder.store.addTab(kind: .pinned, title: "F", url: url("f"))
            _ = try XCTUnwrap(folder.store.createFolder(title: "Folder", containing: [inFolder.id]))
            folder.model.selectTab(inFolder.id)
            let fromFolder = try openFromCommandBar(folder, "n")
            XCTAssertEqual(today(folder), ["N", "A", "B", "C"], "\(position)")
            XCTAssertEqual(pinned(folder), ["Folder{F}"], "\(position)")
            XCTAssertEqual(folder.store.kind(of: fromFolder.id), .today)

            // In a tab group of Today: it joins the group.
            let group = try make(position)
            let row = try XCTUnwrap(group.store.createTabGroup(name: "Group", containing: [group.b.id, group.c.id]))
            group.model.selectTab(group.b.id)
            let member = try openFromCommandBar(group, "n")
            XCTAssertEqual(today(group), below ? ["A", "(B,N,C)"] : ["A", "(N,B,C)"], "\(position)")
            XCTAssertEqual(group.store.tabGroupID(holding: member.id), row.groupID)

            // The same group pinned: the top of Today.
            let pinnedGroup = try make(position)
            let pinnedRow = try XCTUnwrap(pinnedGroup.store.createTabGroup(name: "Group", containing: [pinnedGroup.b.id]))
            XCTAssertTrue(pinnedGroup.store.moveItem(pinnedRow.id, to: .section(spaceID: pinnedGroup.store.activeSpaceID, section: .pinned), index: 0))
            pinnedGroup.model.selectTab(pinnedGroup.b.id)
            let outside = try openFromCommandBar(pinnedGroup, "n")
            XCTAssertEqual(today(pinnedGroup), ["N", "A", "C"], "\(position)")
            XCTAssertEqual(pinned(pinnedGroup), ["(B)"], "\(position)")
            XCTAssertNil(pinnedGroup.store.tabGroupID(holding: outside.id))

            // In a split of Today: next to it.
            let split = try make(position)
            let made2 = try XCTUnwrap(split.store.createSplit(tabIDs: [split.a.id, split.b.id], orientation: .horizontal))
            split.model.selectSplit(made2.id, focusTabID: split.a.id)
            let beside = try openFromCommandBar(split, "n")
            XCTAssertEqual(today(split), below ? ["[A|B]", "N", "C"] : ["N", "[A|B]", "C"], "\(position)")
            XCTAssertNil(split.store.paneSplitID(of: beside.id))
        }
        // At the bottom, from a pinned tab: the bottom of Today.
        let bottom = try make(.bottom)
        let p = bottom.store.addTab(kind: .pinned, title: "P", url: url("p"))
        bottom.model.selectTab(p.id)
        let last = try openFromCommandBar(bottom, "n")
        XCTAssertEqual(today(bottom), ["A", "B", "C", "N"])
        XCTAssertEqual(pinned(bottom), ["P"])
        XCTAssertEqual(bottom.store.kind(of: last.id), .today)
    }

    func testCommandTWithNothingOnShowOpensAtTheTop() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
            _ = store.addTab(kind: .pinned, title: "P", url: url("p"))
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-new-tab-position-\(UUID().uuidString)")
            let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                         syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
            let suite = "darni-new-tab-position-\(UUID().uuidString)"
            model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
            model.newTabPosition = position
            // A window left blank: nothing is on show.
            _ = model.store.showBlank(in: nil)
            XCTAssertNil(model.store.selectedTab)
            let tab = model.openInNewTab(url("n"))
            XCTAssertEqual(store.content(for: store.activeSpaceID).today.map(\.id), [tab.id], "\(position)")
            XCTAssertEqual(store.kind(of: tab.id), .today)
            XCTAssertEqual(store.content(for: store.activeSpaceID).pinned.count, 1)
        }
    }

    func testNewTabInGroupStillJoinsThatGroupWhateverTheSetting() throws {
        for position in NewTabPosition.allCases {
            let f = try make(position)
            f.model.tabGroupsEnabled = true
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.c.id]))
            f.model.selectTab(f.a.id)
            f.model.newTab(inGroup: row.groupID)
            f.model.commandBarText = url("n").absoluteString
            f.model.submitCommandBar()
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.map { $0.url.host() }, ["c.test", "n.test"], "\(position)")
            XCTAssertEqual(today(f), ["A", "B", "(C,N)"], "\(position)")
        }
    }

    // MARK: - The New Tab command, Chromium's own pages, View Source

    func testTheNewTabCommandAndOtherPagesOpenedAsNewTabsFollowTheSetting() throws {
        let f = try make(.belowCurrent)
        XCTAssertNil(f.model.executeCommand(.newTab, commandID: nil))
        let blank = try XCTUnwrap(f.store.selectedTab)
        XCTAssertTrue(BlankTab.isBlank(blank.url))
        XCTAssertEqual(f.store.content(for: f.store.activeSpaceID).today.map(\.id), [f.a.id, f.b.id, blank.id, f.c.id])

        let bottom = try make(.bottom)
        XCTAssertNil(bottom.model.executeCommand(.newTab, commandID: nil))
        XCTAssertEqual(bottom.store.content(for: bottom.store.activeSpaceID).today.last?.id, bottom.store.selectedTabID)

        let top = try make()
        XCTAssertNil(top.model.executeCommand(.newTab, commandID: nil))
        XCTAssertEqual(top.store.content(for: top.store.activeSpaceID).today.first?.id, top.store.selectedTabID, "the default")

        // The command bar's ⌘↩ (a result in a new tab).
        let routed = try make(.aboveCurrent)
        routed.model.focusLocation()
        routed.model.routeCommandBar(to: url("n"), .newTab)
        XCTAssertEqual(today(routed), ["A", "N", "B", "C"])
    }

    // MARK: - A link opened in a new tab

    func testALinkOpenedInANewTabGoesNextToThePageThatOpenedIt() throws {
        func open(_ f: Fixture, from tab: Tab, _ name: String, inFront: Bool = false) {
            let prompts = f.model.engineHost.engine(for: tab, profileID: f.model.profileID(for: tab)).pagePrompts
            if inFront {
                f.model.searchWeb(for: name, from: prompts)
            } else {
                f.model.openLinkInNewTab(url(name), from: prompts)
            }
        }
        // The default: the top of Today, in the background, as before the setting.
        let top = try make()
        open(top, from: top.b, "l")
        XCTAssertEqual(today(top), ["L", "A", "B", "C"])
        XCTAssertEqual(top.store.selectedTabID, top.b.id)
        XCTAssertNil(top.model.sidebarRowReveal)

        let below = try make(.belowCurrent)
        open(below, from: below.b, "l")
        XCTAssertEqual(today(below), ["A", "B", "L", "C"])
        XCTAssertEqual(below.store.selectedTabID, below.b.id, "Open Link in New Tab stays behind the page")
        let link = try XCTUnwrap(below.store.displayTabs().first { $0.url == url("l") })
        XCTAssertEqual(below.model.sidebarRowReveal?.id, link.id, "a tab that opens behind the page is scrolled into view")
        XCTAssertNotNil(below.model.engineHost.engine(forTabID: link.id, profileID: below.model.profileID(for: link)), "and loads")
        // A background tab's page opens one: next to that tab, not the one on show.
        open(below, from: below.c, "m")
        XCTAssertEqual(today(below), ["A", "B", "L", "C", "M"])

        let above = try make(.aboveCurrent)
        open(above, from: above.b, "l")
        XCTAssertEqual(today(above), ["A", "L", "B", "C"])

        let bottom = try make(.bottom)
        open(bottom, from: bottom.a, "l")
        XCTAssertEqual(today(bottom), ["A", "B", "C", "L"])

        // A link that opens in front (Search the Web for…): the same place.
        let front = try make(.belowCurrent)
        open(front, from: front.a, "red pandas", inFront: true)
        XCTAssertEqual(front.store.content(for: front.store.activeSpaceID).today.map(\.id)[1], front.store.selectedTabID)
        XCTAssertEqual(front.store.selectedTab?.url.host(), "duckduckgo.com")
    }

    func testALinkFromAPinnedTabAFolderAGroupAndASplit() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let below = position == .belowCurrent
            func open(_ f: Fixture, from tab: Tab) {
                f.model.openLinkInNewTab(url("l"), from: f.model.engineHost.engine(for: tab, profileID: f.model.profileID(for: tab)).pagePrompts)
            }
            func link(_ f: Fixture) throws -> Tab { try XCTUnwrap(f.store.displayTabs().first { $0.url == url("l") }) }
            // A pinned tab's page opens a link, on show or behind another tab: a Today tab at
            // the top, never a pinned one (a page must not add to the list sync keeps).
            for onShow in [true, false] {
                let pin = try make(position)
                let p = pin.store.addTab(kind: .pinned, title: "P", url: url("p"))
                if onShow { pin.model.selectTab(p.id) }
                open(pin, from: p)
                XCTAssertEqual(today(pin), ["L", "A", "B", "C"], "\(position), on show \(onShow)")
                XCTAssertEqual(pinned(pin), ["P"], "\(position), on show \(onShow)")
                XCTAssertEqual(pin.store.kind(of: try link(pin).id), .today)
                XCTAssertNil(try link(pin).savedURL)
            }

            let folder = try make(position)
            let inFolder = folder.store.addTab(kind: .pinned, title: "F", url: url("f"))
            _ = try XCTUnwrap(folder.store.createFolder(title: "Folder", containing: [inFolder.id]))
            open(folder, from: inFolder)
            XCTAssertEqual(today(folder), ["L", "A", "B", "C"], "\(position)")
            XCTAssertEqual(pinned(folder), ["Folder{F}"], "\(position)")
            XCTAssertEqual(folder.store.kind(of: try link(folder).id), .today)

            // A link from a tab of a tab group: next to the group's row, never a member (a page
            // gave the address; security NTP-01).
            let group = try make(position)
            let row = try XCTUnwrap(group.store.createTabGroup(name: "Group", containing: [group.b.id]))
            open(group, from: group.b)
            XCTAssertEqual(today(group), below ? ["A", "(B)", "L", "C"] : ["A", "L", "(B)", "C"], "\(position)")
            XCTAssertNil(group.store.tabGroupID(holding: try link(group).id))
            XCTAssertEqual(group.store.tabGroup(withID: row.groupID)?.tabs.map(\.id), [group.b.id])
            XCTAssertEqual(group.model.profileID(for: try link(group)), group.store.activeProfileID)

            let split = try make(position)
            _ = try XCTUnwrap(split.store.createSplit(tabIDs: [split.b.id, split.c.id], orientation: .horizontal))
            open(split, from: split.c)
            XCTAssertEqual(today(split), below ? ["A", "[B|C]", "L"] : ["A", "L", "[B|C]"], "\(position)")
        }
    }

    // MARK: - Tab groups: only the person's own new tab joins (security NTP-01)

    func testATabTheEngineOpensForAPageOrAnExtensionNeverJoinsAGroup() throws {
        // `addPageOpenedTab` is what both engine paths call: contents a page or an extension had
        // the engine make (`adoptChromiumTab`) and a link opened in a new tab (the link-open request).
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let below = position == .belowCurrent
            let f = try make(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.b.id, f.c.id]))
            let groupBefore = try XCTUnwrap(f.store.tabGroup(withID: row.groupID))
            let journalBefore = f.store.mutationJournal.allEntries().count
            // The opener is in the person's open group and on show (B was selected).
            XCTAssertEqual(f.store.selectedTabID, f.b.id)
            let adopted = f.model.addPageOpenedTab(title: "Popup", url: url("n"), in: f.store.activeSpaceID, opener: f.b.id)
            XCTAssertNil(f.store.tabGroupID(holding: adopted.id), "\(position)")
            XCTAssertEqual(today(f), below ? ["A", "(B,C)", "N"] : ["A", "N", "(B,C)"], "beside the group's row, not in it (\(position))")
            // No opener named (noopener), an address still to come (a link-open request's blank tab).
            let blank = f.model.addPageOpenedTab(title: "New Tab", url: BlankTab.url, in: f.store.activeSpaceID, opener: nil)
            XCTAssertNil(f.store.tabGroupID(holding: blank.id), "\(position)")
            XCTAssertEqual(f.store.content(for: f.store.activeSpaceID).today.map(\.id),
                           below ? [f.a.id, row.id, blank.id, adopted.id] : [f.a.id, adopted.id, blank.id, row.id])
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID), groupBefore, "the person's group has the members it had")
            let journal = f.store.mutationJournal.allEntries().dropFirst(journalBefore).map(\.mutation)
            XCTAssertFalse(journal.contains(.upsertItem(id: row.groupID)), "nothing of the group goes to sync: \(journal)")
            XCTAssertEqual(f.model.sidebarRowReveal?.id, blank.id, "and the row is scrolled into view")

            // ⌘T from the same tab still joins, and so does the New Tab command.
            let own = try openFromCommandBar(f, "m")
            XCTAssertEqual(f.store.tabGroupID(holding: own.id), row.groupID, "\(position)")
            f.model.selectTab(f.b.id)
            XCTAssertNil(f.model.executeCommand(.newTab, commandID: nil))
            XCTAssertEqual(f.store.tabGroupID(holding: try XCTUnwrap(f.store.selectedTabID)), row.groupID, "\(position)")
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.count, 4)

            // A link from another app, a page of Darni's own and View Source are not the command bar's: beside the row.
            f.model.selectTab(f.b.id)
            let fromApp = f.model.openIncomingLinkTab(url("l"), in: f.store.activeSpaceID)
            XCTAssertNil(f.store.tabGroupID(holding: fromApp.id), "\(position)")
            f.model.selectTab(f.b.id)
            f.model.openPageInNewTab(url("w"))
            XCTAssertNil(f.store.tabGroupID(holding: try XCTUnwrap(f.store.selectedTabID)), "\(position)")
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.count, 4)
        }
    }

    func testAnExtensionsOwnGroupIsNeverJoinedNotEvenByCommandT() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let below = position == .belowCurrent
            let f = try make(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Agent", containing: [f.b.id], extensionOwnerID: String(repeating: "c", count: 32)))
            f.model.selectTab(f.b.id)
            let own = try openFromCommandBar(f, "n")
            XCTAssertNil(f.store.tabGroupID(holding: own.id), "\(position)")
            XCTAssertEqual(today(f), below ? ["A", "(B)", "N", "C"] : ["A", "N", "(B)", "C"], "\(position)")
            let adopted = f.model.addPageOpenedTab(title: "Popup", url: url("m"), in: f.store.activeSpaceID, opener: f.b.id)
            XCTAssertNil(f.store.tabGroupID(holding: adopted.id), "\(position)")
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.map(\.id), [f.b.id])
            XCTAssertNotNil(f.store.tabGroup(withID: row.groupID)?.extensionOwnerID)
        }
    }

    func testALinkFromAnotherAppFollowsTheSetting() throws {
        let top = try make()
        top.model.openIncomingLinkTab(url("l"), in: top.store.activeSpaceID)
        XCTAssertEqual(top.store.content(for: top.store.activeSpaceID).today.first?.id, top.store.selectedTabID, "the default: the top")

        let below = try make(.belowCurrent)
        let link = below.model.openIncomingLinkTab(url("l"), in: below.store.activeSpaceID)
        XCTAssertEqual(below.store.content(for: below.store.activeSpaceID).today.map(\.id), [below.a.id, below.b.id, link.id, below.c.id])
        XCTAssertEqual(below.store.selectedTabID, link.id)

        let bottom = try make(.bottom)
        let last = bottom.model.openIncomingLinkTab(url("l"), in: bottom.store.activeSpaceID)
        XCTAssertEqual(bottom.store.content(for: bottom.store.activeSpaceID).today.last?.id, last.id)

        // With a pinned tab on show the link's tab is a Today tab at the top, and stays one when its page comes.
        let pin = try make(.belowCurrent)
        let p = pin.store.addTab(kind: .pinned, title: "P", url: url("p"))
        pin.model.selectTab(p.id)
        let fromPin = pin.model.openIncomingLinkTab(url("l"), in: pin.store.activeSpaceID)
        XCTAssertEqual(pin.store.content(for: pin.store.activeSpaceID).today.first?.id, fromPin.id)
        XCTAssertEqual(pin.store.kind(of: fromPin.id), .today)
        pin.model.handleTabNavigationCommit(tabID: fromPin.id, url: url("l"), title: "Link")
        XCTAssertEqual(pin.store.kind(of: fromPin.id), .today)
        XCTAssertNil(pin.store.tab(withID: fromPin.id)?.savedURL)
        XCTAssertEqual(pinned(pin), ["P"])
    }

    // MARK: - The setting

    func testTheChoiceIsSavedPerMacAndReadByTheNextLaunch() throws {
        let f = try make()
        XCTAssertNil(f.defaults.object(forKey: NewTabPosition.defaultsKey), "nothing is written until the person chooses")
        XCTAssertEqual(f.store.newTabPosition, .top)
        for position in [NewTabPosition.bottom, .belowCurrent, .aboveCurrent, .top] {
            f.model.newTabPosition = position
            XCTAssertEqual(f.defaults.string(forKey: NewTabPosition.defaultsKey), position.rawValue)
            XCTAssertEqual(NewTabPosition.load(from: f.defaults), position, "what the next launch reads")
            XCTAssertEqual(f.store.newTabPosition, position, "and the sidebar's model places by it at once")
        }
        // Not in the sidebar's file, not in the journal: nothing of it syncs.
        let before = f.store.mutationJournal.allEntries().count
        f.model.newTabPosition = .bottom
        XCTAssertEqual(f.store.mutationJournal.allEntries().count, before)
        let saved = try JSONEncoder().encode(f.store.makeSnapshot())
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("newTabPosition"))
        // The same value again writes nothing.
        f.defaults.removeObject(forKey: NewTabPosition.defaultsKey)
        f.model.newTabPosition = .bottom
        XCTAssertNil(f.defaults.object(forKey: NewTabPosition.defaultsKey))
    }

    func testAModelNeverReadsOrWritesTheSettingOutsideItsOwnDefaults() throws {
        // A test's model starts from this process's own defaults, which hold no choice.
        XCTAssertNil(UserDefaults.standard.object(forKey: NewTabPosition.defaultsKey))
        let f = try make(.belowCurrent)
        XCTAssertEqual(f.defaults.string(forKey: NewTabPosition.defaultsKey), "belowCurrent")
        XCTAssertNil(UserDefaults.standard.object(forKey: NewTabPosition.defaultsKey), "the scratch suite took the write")
    }

    func testTheNewTabRowIsUnderTheLastTabOnlyAtTheBottom() throws {
        for position in NewTabPosition.allCases {
            let f = try make(position)
            let rows = SidebarListRow.rows(outline: f.store.outline(for: f.store.activeSpaceID), expanded: [], pinnedCollapsed: false,
                                           isDragging: false, newTabRowLast: f.model.newTabPosition.showsNewTabRowLast) { _ in nil }
            let index = try XCTUnwrap(rows.firstIndex(of: .newTab))
            if position == .bottom {
                XCTAssertEqual(index, rows.count - 1)
                XCTAssertEqual(rows[index - 1].id, .item(f.c.id), "right under the last tab")
            } else {
                XCTAssertEqual(rows[index - 1], .todayDivider, "\(position): at the head of Today, as in Arc")
            }
        }
    }

    // MARK: - A private window

    private func privateOrder(_ window: PrivateWindowModel, _ names: [PrivateTab.ID: String]) -> [String] {
        window.tabs.map { names[$0.id] ?? "?" }
    }

    func testAPrivateWindowsListFollowsTheSetting() throws {
        for position in NewTabPosition.allCases {
            let f = try make(position)
            let window = f.model.openPrivateWindow()
            var names = [window.tabs[0].id: "P1"]
            let second = f.model.openPrivateTab(in: window, select: false)
            names[second.id] = "P2"
            let third = f.model.openPrivateTab(in: window, select: false)
            names[third.id] = "P3"
            // P1 is on show for all three.
            let expectedStart: [String]
            switch position {
            case .top, .bottom: expectedStart = ["P1", "P2", "P3"]
            case .belowCurrent: expectedStart = ["P1", "P3", "P2"]
            case .aboveCurrent: expectedStart = ["P2", "P3", "P1"]
            }
            XCTAssertEqual(privateOrder(window, names), expectedStart, "\(position)")

            // ⌘T in the private window: a blank tab, shown, by the tab on show.
            window.select(second.id)
            let host = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
            host.isReleasedWhenClosed = false
            window.hostWindow = host
            f.model.keyWindowProvider = { host }
            addTeardownBlock { @MainActor in host.close() }
            let sidebarBefore = f.store.displayTabs().map(\.id)
            f.model.newTab()
            XCTAssertFalse(f.model.isCommandBarPresented, "a private window has its own address field")
            XCTAssertEqual(f.store.displayTabs().map(\.id), sidebarBefore, "and its tabs never reach the sidebar")
            let blank = window.selectedTab
            names[blank.id] = "N"
            let expected: [String]
            switch position {
            case .top, .bottom: expected = ["P1", "P2", "P3", "N"]
            case .belowCurrent: expected = ["P1", "P3", "P2", "N"]
            case .aboveCurrent: expected = ["N", "P2", "P3", "P1"]
            }
            XCTAssertEqual(privateOrder(window, names), expected, "\(position)")
        }
    }

    func testAPrivateLinkGoesNextToThePrivateTabThatOpenedIt() throws {
        func adopted(_ window: PrivateWindowModel) -> WKEngine {
            WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true), privateSession: window.session)
        }
        for position in NewTabPosition.allCases {
            let f = try make(position)
            f.model.windowPresenter = RecordingWindowPresenter()
            let window = f.model.openPrivateWindow()
            var names = [window.tabs[0].id: "P1"]
            let opener = window.tabs[0].engine
            let second = f.model.openPrivateTab(in: window)
            names[second.id] = "P2"
            // P2 is on show; P1's page opens a link behind it.
            let engine = adopted(window)
            f.model.openPrivateTabFromPage(session: window.session, parentProfileID: window.parentProfileID, opener: opener,
                                           engine: engine, select: false)
            names[try XCTUnwrap(window.tab(showing: engine)).id] = "L"
            let afterLink: [String]
            switch position {
            case .top, .bottom: afterLink = ["P1", "P2", "L"]
            case .belowCurrent: afterLink = ["P1", "L", "P2"]
            case .aboveCurrent: afterLink = ["P2", "L", "P1"]
            }
            XCTAssertEqual(privateOrder(window, names), afterLink, "\(position)")
            XCTAssertEqual(window.selectedTabID, second.id)
            // noopener: the engine names no opener; the tab on show stands in.
            let orphan = adopted(window)
            f.model.openPrivateTabFromPage(session: window.session, parentProfileID: window.parentProfileID, opener: nil, engine: orphan)
            let index = try XCTUnwrap(window.tabs.firstIndex { $0.engine === orphan })
            let shown = try XCTUnwrap(window.tabs.firstIndex { $0.id == second.id })
            switch position {
            case .top, .bottom: XCTAssertEqual(index, window.tabs.count - 1, "\(position)")
            case .belowCurrent: XCTAssertEqual(index, shown + 1, "\(position)")
            case .aboveCurrent: XCTAssertEqual(index, shown - 1, "\(position)")
            }
            XCTAssertEqual(f.store.displayTabs().count, 3, "nothing of the private window is in the sidebar")
        }
    }
}
