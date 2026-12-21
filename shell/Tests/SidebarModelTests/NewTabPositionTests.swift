import XCTest
@testable import SidebarModel

/// Settings › General › New tabs open (owner, 2026-12-13): where `SidebarStore.addNewTab`
/// puts a new tab's row for each of the four choices, by the tab on show or the tab whose
/// page opened it.
final class NewTabPositionTests: XCTestCase {

    private func url(_ name: String) -> URL { URL(string: "https://example.com/\(name)")! }

    /// A space with Today tabs A, B, C from the top, B on show.
    private func makeStore(_ position: NewTabPosition) -> (store: SidebarStore, a: Tab, b: Tab, c: Tab) {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
        let c = store.addTab(kind: .today, title: "C", url: url("c"))
        let b = store.addTab(kind: .today, title: "B", url: url("b"))
        let a = store.addTab(kind: .today, title: "A", url: url("a"))
        store.selectTab(b.id)
        store.newTabPosition = position
        return (store, a, b, c)
    }

    private func today(_ store: SidebarStore, in space: Space.ID? = nil) -> [String] {
        store.content(for: space ?? store.activeSpaceID).today.map(title)
    }

    private func pinned(_ store: SidebarStore) -> [String] {
        store.content(for: store.activeSpaceID).pinned.map(title)
    }

    private func title(_ entry: SidebarEntry) -> String {
        switch entry {
        case .tab(let tab): return tab.title
        case .split(let split): return "[" + split.tabs.map(\.title).joined(separator: "|") + "]"
        case .folder(let folder): return folder.title + "{" + folder.children.map(title).joined(separator: ",") + "}"
        case .tabGroup(let reference): return "(" + reference.group.members.map { title($0.entry) }.joined(separator: ",") + ")"
        case .easel: return "easel"
        }
    }

    private func assertRanksSayTheOrder(_ entries: [SidebarEntry], _ store: SidebarStore, file: StaticString = #filePath, line: UInt = #line) {
        let ranks = entries.map(store.rank(of:))
        XCTAssertTrue(LexoRank.isOrdered(ranks), "ranks \(ranks) do not say the order shown", file: file, line: line)
    }

    // MARK: - The setting

    func testTheDefaultIsAtTheTopAndAChoiceIsKeptPerMac() throws {
        let suite = "darni-new-tab-position-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { ScratchDefaults.remove(named: suite, from: defaults) }
        XCTAssertEqual(NewTabPosition.load(from: defaults), .top, "nothing saved: Arc's place")
        XCTAssertNil(defaults.object(forKey: NewTabPosition.defaultsKey), "reading writes nothing")
        for position in NewTabPosition.allCases {
            position.save(to: defaults)
            XCTAssertEqual(NewTabPosition.load(from: defaults), position)
            XCTAssertEqual(defaults.string(forKey: "rearc.newTabPosition"), position.rawValue)
        }
        defaults.set("sideways", forKey: NewTabPosition.defaultsKey)
        XCTAssertEqual(NewTabPosition.load(from: defaults), .top, "a value this build does not know reads as the default")
        defaults.set(3, forKey: NewTabPosition.defaultsKey)
        XCTAssertEqual(NewTabPosition.load(from: defaults), .top)
    }

    func testTheMenuHasTheFourChoicesInOrderWithTheDefaultFirst() {
        XCTAssertEqual(NewTabPosition.allCases.map(\.title),
                       ["At the top", "Below the current tab", "Above the current tab", "At the bottom"])
        XCTAssertEqual(NewTabPosition.allCases.map(\.rawValue), ["top", "belowCurrent", "aboveCurrent", "bottom"],
                       "the saved values: a rename would lose a person's choice")
        XCTAssertEqual(NewTabPosition.settingLabel, "New tabs open")
        XCTAssertEqual(NewTabPosition.allCases.filter(\.showsNewTabRowLast), [.bottom])
        XCTAssertEqual(SidebarStore(spaces: [Space(name: "Home", sortRank: "a")]).newTabPosition, .top)
    }

    // MARK: - At the top: as before the setting

    func testAtTheTopIsExactlyAddTabForEveryCurrentTab() throws {
        // Two stores built the same way: one opens its tabs with `addTab`, as every build before
        // the setting did, the other with `addNewTab` at the default.
        func build() throws -> (SidebarStore, [Tab.ID?]) {
            let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
            let today = store.addTab(kind: .today, title: "Today", url: url("today"))
            let pin = store.addTab(kind: .pinned, title: "Pin", url: url("pin"))
            let inFolder = store.addTab(kind: .pinned, title: "In folder", url: url("in-folder"))
            _ = try XCTUnwrap(store.createFolder(title: "Folder", containing: [inFolder.id]))
            let grouped = store.addTab(kind: .today, title: "Grouped", url: url("grouped"))
            _ = try XCTUnwrap(store.createTabGroup(name: "Group", containing: [grouped.id]))
            let left = store.addTab(kind: .today, title: "Left", url: url("left"))
            let right = store.addTab(kind: .today, title: "Right", url: url("right"))
            _ = try XCTUnwrap(store.createSplit(tabIDs: [left.id, right.id], orientation: .horizontal))
            return (store, [today.id, pin.id, inFolder.id, grouped.id, left.id, nil])
        }
        let (old, oldCurrents) = try build()
        let (new, newCurrents) = try build()
        XCTAssertEqual(new.newTabPosition, .top)
        for (index, (oldCurrent, newCurrent)) in zip(oldCurrents, newCurrents).enumerated() {
            if let oldCurrent, let newCurrent {
                XCTAssertTrue(old.focusTab(oldCurrent))
                XCTAssertTrue(new.focusTab(newCurrent))
            }
            let before = old.mutationJournal.allEntries().count
            let newBefore = new.mutationJournal.allEntries().count
            let was = old.addTab(kind: .today, title: "New \(index)", url: url("new-\(index)"))
            // The person's own new tab and a page's alike, by turns.
            let now = new.addNewTab(title: "New \(index)", url: url("new-\(index)"), opener: newCurrent, joinsGroup: index % 2 == 0)
            XCTAssertEqual(now.kind, .today)
            XCTAssertEqual(now.sortRank, was.sortRank, "the same rank as before the setting (current tab \(index))")
            XCTAssertEqual(today(new), today(old))
            XCTAssertEqual(today(new).first, "New \(index)", "the top of Today")
            XCTAssertEqual(pinned(new), pinned(old), "nothing joins Pinned, a folder or a group at the default")
            XCTAssertNil(new.tabGroupID(holding: now.id))
            // One journal entry, the same insert.
            let oldEntries = old.mutationJournal.allEntries().dropFirst(before).map(\.mutation)
            let newEntries = new.mutationJournal.allEntries().dropFirst(newBefore).map(\.mutation)
            XCTAssertEqual(oldEntries.count, 1)
            XCTAssertEqual(newEntries, [.insertItem(id: now.id, spaceID: new.activeSpaceID, container: .unpinned, sortRank: now.sortRank)])
        }
    }

    func testAtTheTopStaysAtTheTopForTwoHundredTabs() {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
        var newest: [String] = []
        for number in 1 ... 200 {
            let tab = store.addNewTab(title: "N\(number)", url: url("\(number)"))
            store.selectTab(tab.id)
            newest.insert(tab.title, at: 0)
        }
        XCTAssertEqual(today(store), newest)
        assertRanksSayTheOrder(store.content(for: store.activeSpaceID).today, store)
    }

    // MARK: - At the bottom

    func testAtTheBottomGoesAfterTheLastUnpinnedTabWhateverIsOnShow() throws {
        let f = makeStore(.bottom)
        let pin = f.store.addTab(kind: .pinned, title: "Pin", url: url("pin"))
        let first = f.store.addNewTab(title: "N1", url: url("n1"))
        XCTAssertEqual(today(f.store), ["A", "B", "C", "N1"])
        XCTAssertEqual(first.kind, .today)
        // A pinned tab on show: still the end of Today.
        f.store.selectTab(pin.id)
        let second = f.store.addNewTab(title: "N2", url: url("n2"))
        XCTAssertEqual(today(f.store), ["A", "B", "C", "N1", "N2"], "the oldest tab stays the top one")
        XCTAssertEqual(second.kind, .today)
        XCTAssertEqual(pinned(f.store), ["Pin"])
        // Nothing on show.
        let other = SidebarStore(spaces: [Space(name: "Empty", sortRank: "a")])
        other.newTabPosition = .bottom
        XCTAssertEqual(other.addNewTab(title: "Only", url: url("only")).kind, .today)
        XCTAssertEqual(today(other), ["Only"])
        // After a group's row and a split's row too: the last row of the section.
        let grouped = f.store.addTab(kind: .today, title: "G", url: url("g"))
        let groupRow = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [grouped.id]))
        XCTAssertTrue(f.store.moveItem(groupRow.id, to: .section(spaceID: f.store.activeSpaceID, section: .unpinned), index: 99))
        _ = f.store.addNewTab(title: "N3", url: url("n3"))
        XCTAssertEqual(today(f.store), ["A", "B", "C", "N1", "N2", "(G)", "N3"])
        assertRanksSayTheOrder(f.store.content(for: f.store.activeSpaceID).today, f.store)
    }

    func testAtTheBottomInAnotherSpaceGoesToThatSpacesEnd() throws {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a"), Space(name: "Work", sortRank: "b")])
        let work = store.spaces[1].id
        _ = store.appendTodayTab(title: "W1", url: url("w1"), in: work)
        _ = store.appendTodayTab(title: "W2", url: url("w2"), in: work)
        store.newTabPosition = .bottom
        _ = store.addNewTab(title: "Link", url: url("link"), in: work)
        XCTAssertEqual(today(store, in: work), ["W1", "W2", "Link"])
        XCTAssertEqual(today(store), [])
    }

    // MARK: - Below and above the current tab

    func testBelowAndAboveGoNextToTheTabOnShow() {
        let below = makeStore(.belowCurrent)
        let first = below.store.addNewTab(title: "N1", url: url("n1"))
        XCTAssertEqual(today(below.store), ["A", "B", "N1", "C"])
        XCTAssertEqual(first.kind, .today)
        // The current tab has not changed (a background tab): the next one is right under it too.
        _ = below.store.addNewTab(title: "N2", url: url("n2"))
        XCTAssertEqual(today(below.store), ["A", "B", "N2", "N1", "C"])
        // The new tab on show, as after ⌘T: the next goes under it.
        below.store.selectTab(first.id)
        _ = below.store.addNewTab(title: "N3", url: url("n3"))
        XCTAssertEqual(today(below.store), ["A", "B", "N2", "N1", "N3", "C"])
        assertRanksSayTheOrder(below.store.content(for: below.store.activeSpaceID).today, below.store)

        let above = makeStore(.aboveCurrent)
        _ = above.store.addNewTab(title: "N1", url: url("n1"))
        XCTAssertEqual(today(above.store), ["A", "N1", "B", "C"])
        above.store.selectTab(above.a.id)
        _ = above.store.addNewTab(title: "N2", url: url("n2"))
        XCTAssertEqual(today(above.store), ["N2", "A", "N1", "B", "C"], "above the first row")
        above.store.selectTab(above.c.id)
        _ = above.store.addNewTab(title: "N3", url: url("n3"))
        XCTAssertEqual(today(above.store), ["N2", "A", "N1", "B", "N3", "C"])
        assertRanksSayTheOrder(above.store.content(for: above.store.activeSpaceID).today, above.store)
        // Below the last row.
        let last = makeStore(.belowCurrent)
        last.store.selectTab(last.c.id)
        _ = last.store.addNewTab(title: "N", url: url("n"))
        XCTAssertEqual(today(last.store), ["A", "B", "C", "N"])
    }

    func testALinkGoesNextToTheTabThatOpenedItNotTheTabOnShow() {
        let f = makeStore(.belowCurrent)
        // C's page opens a tab while B is on show.
        _ = f.store.addNewTab(title: "From C", url: url("from-c"), opener: f.c.id)
        XCTAssertEqual(today(f.store), ["A", "B", "C", "From C"])
        f.store.newTabPosition = .aboveCurrent
        _ = f.store.addNewTab(title: "From A", url: url("from-a"), opener: f.a.id)
        XCTAssertEqual(today(f.store), ["From A", "A", "B", "C", "From C"])
        // An opener that is no tab of the sidebar (a Little Darni window, a closed tab): the tab on show.
        _ = f.store.addNewTab(title: "From nowhere", url: url("nowhere"), opener: UUID())
        XCTAssertEqual(today(f.store), ["From A", "A", "From nowhere", "B", "C", "From C"])
    }

    func testWithNoCurrentTabItGoesToTheTop() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            // Nothing on show.
            let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
            _ = store.addTab(kind: .today, title: "B", url: url("b"))
            _ = store.addTab(kind: .today, title: "A", url: url("a"))
            store.newTabPosition = position
            XCTAssertNil(store.selectedItemID)
            let tab = store.addNewTab(title: "N", url: url("n"))
            XCTAssertEqual(today(store), ["N", "A", "B"], "\(position)")
            XCTAssertEqual(tab.kind, .today)

            // A Favorite on show: it has no row in the space's list, and a new tab is no Favorite.
            let favorites = makeStore(position)
            XCTAssertEqual(favorites.store.addTabsToFavorites([favorites.a.id]), [favorites.a.id])
            favorites.store.selectTab(favorites.a.id)
            let opened = favorites.store.addNewTab(title: "N", url: url("n"))
            XCTAssertEqual(today(favorites.store), ["N", "B", "C"], "\(position)")
            XCTAssertEqual(opened.kind, .today)
            XCTAssertEqual(favorites.store.favorites(in: favorites.store.activeProfileID).map(\.title), ["A"])
            // And a Favorite as the opener, with a Today tab on show: next to the tab on show.
            favorites.store.selectTab(favorites.b.id)
            _ = favorites.store.addNewTab(title: "L", url: url("l"), opener: favorites.a.id)
            XCTAssertEqual(today(favorites.store), position == .belowCurrent ? ["N", "B", "L", "C"] : ["N", "L", "B", "C"])

            // An easel on show: no tab is.
            let easel = makeStore(position)
            let ref = easel.store.addEaselSidebarItem(documentID: UUID())
            easel.store.selectEasel(ref.id)
            XCTAssertNil(easel.store.selectedTab)
            _ = easel.store.addNewTab(title: "N", url: url("n"))
            XCTAssertEqual(today(easel.store).first, "N", "\(position)")
        }
    }

    func testTheCurrentTabOfAnotherSpaceIsNotThisSpacesCurrentTab() {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a"), Space(name: "Work", sortRank: "b")])
        let work = store.spaces[1].id
        let home = store.addTab(kind: .today, title: "H", url: url("h"))
        store.selectTab(home.id)
        _ = store.appendTodayTab(title: "W1", url: url("w1"), in: work)
        _ = store.appendTodayTab(title: "W2", url: url("w2"), in: work)
        store.newTabPosition = .belowCurrent
        // A link sent to Work, which shows nothing of its own yet: the opener is Home's tab.
        _ = store.addNewTab(title: "Link", url: url("link"), in: work, opener: home.id)
        XCTAssertEqual(today(store), ["H"], "nothing joins the opener's space")
        XCTAssertEqual(today(store, in: work).count, 3)
        XCTAssertTrue(today(store, in: work).contains("Link"))
    }

    // MARK: - Pinned, folder, tab group, split

    /// What `addTab(kind: .today)` would have done in `store`: the top of Today, one insert.
    private func assertOpenedAtTheTopOfToday(_ tab: Tab, in store: SidebarStore, journalFrom before: Int, _ note: String,
                                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(store.content(for: store.activeSpaceID).today.first?.id, tab.id, "the top of Today: \(note)", file: file, line: line)
        XCTAssertEqual(store.kind(of: tab.id), .today, note, file: file, line: line)
        XCTAssertEqual(store.parent(of: tab.id), .section(spaceID: store.activeSpaceID, section: .unpinned), note, file: file, line: line)
        XCTAssertNil(store.tab(withID: tab.id)?.savedURL, "nothing is pinned: \(note)", file: file, line: line)
        XCTAssertNil(store.tabGroupID(holding: tab.id), note, file: file, line: line)
        XCTAssertEqual(store.mutationJournal.allEntries().dropFirst(before).map(\.mutation),
                       [.insertItem(id: tab.id, spaceID: store.activeSpaceID, container: .unpinned, sortRank: tab.sortRank)],
                       "one insert into Today, nothing for sync's Pinned list: \(note)", file: file, line: line)
    }

    private func pinnedTabs(_ store: SidebarStore) -> [Tab] {
        SidebarTree.tabs(store.content(for: store.activeSpaceID).pinned)
    }

    func testFromAPinnedTabBelowAndAboveOpenAtTheTopOfTodayNeverPinned() {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let f = makeStore(position)
            let p1 = f.store.addTab(kind: .pinned, title: "P1", url: url("p1"))
            _ = f.store.addTab(kind: .pinned, title: "P2", url: url("p2"))
            f.store.selectTab(p1.id)
            // The pinned tab on show (⌘T).
            var before = f.store.mutationJournal.allEntries().count
            let tab = f.store.addNewTab(title: "N", url: url("n"))
            assertOpenedAtTheTopOfToday(tab, in: f.store, journalFrom: before, "\(position), a pinned tab on show")
            XCTAssertEqual(today(f.store), ["N", "A", "B", "C"])
            XCTAssertEqual(pinned(f.store), ["P1", "P2"], "the Pinned section is as the person left it")
            // A pinned tab's page opens a tab while a Today tab is on show: still the top of
            // Today, not next to the tab on show (the opener is the current tab).
            f.store.selectTab(f.b.id)
            before = f.store.mutationJournal.allEntries().count
            let link = f.store.addNewTab(title: "L", url: url("l"), opener: p1.id)
            assertOpenedAtTheTopOfToday(link, in: f.store, journalFrom: before, "\(position), a pinned tab's link")
            XCTAssertEqual(today(f.store), ["L", "N", "A", "B", "C"])
            // With no page yet (a link on its way): a Today tab too.
            before = f.store.mutationJournal.allEntries().count
            let blank = f.store.addNewTab(title: BlankTab.title, url: BlankTab.url, opener: p1.id)
            assertOpenedAtTheTopOfToday(blank, in: f.store, journalFrom: before, "\(position), a blank tab")
            XCTAssertEqual(pinnedTabs(f.store).map(\.title), ["P1", "P2"])
        }
        // At the bottom is the bottom of Today from a pinned tab too.
        let bottom = makeStore(.bottom)
        let pin = bottom.store.addTab(kind: .pinned, title: "P", url: url("p"))
        bottom.store.selectTab(pin.id)
        let last = bottom.store.addNewTab(title: "N", url: url("n"))
        XCTAssertEqual(today(bottom.store), ["A", "B", "C", "N"])
        XCTAssertEqual(bottom.store.kind(of: last.id), .today)
        XCTAssertEqual(pinned(bottom.store), ["P"])
    }

    func testFromATabInAFolderBelowAndAboveOpenAtTheTopOfTodayNeverInTheFolder() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let f = makeStore(position)
            let f1 = f.store.addTab(kind: .pinned, title: "F1", url: url("f1"))
            let f2 = f.store.addTab(kind: .pinned, title: "F2", url: url("f2"))
            let folder = try XCTUnwrap(f.store.createFolder(title: "Folder", containing: [f1.id, f2.id]))
            _ = f.store.addTab(kind: .pinned, title: "P", url: url("p"))
            f.store.selectTab(f1.id)
            var before = f.store.mutationJournal.allEntries().count
            let tab = f.store.addNewTab(title: "N", url: url("n"))
            assertOpenedAtTheTopOfToday(tab, in: f.store, journalFrom: before, "\(position), a folder's tab on show")
            XCTAssertEqual(pinned(f.store), ["Folder{F1,F2}", "P"], "the folder is as the person left it")
            // A folder inside a folder, and a collapsed one.
            let inner = try XCTUnwrap(f.store.createFolder(title: "Inner", parentFolderID: folder.id, containing: [f2.id]))
            f.store.setFolderExpanded(inner.id, false)
            f.store.selectTab(f2.id)
            before = f.store.mutationJournal.allEntries().count
            let deep = f.store.addNewTab(title: "D", url: url("d"))
            assertOpenedAtTheTopOfToday(deep, in: f.store, journalFrom: before, "\(position), a tab two folders deep")
            XCTAssertEqual(f.store.folder(withID: inner.id)?.children.map(title), ["F2"])
            XCTAssertEqual(today(f.store), ["D", "N", "A", "B", "C"])
            XCTAssertEqual(pinnedTabs(f.store).map(\.title), ["F1", "F2", "P"])
        }
    }

    func testNoChoiceEverMakesAPinnedTab() throws {
        // Every choice, from every kind of row the Pinned section holds, as the tab on show and
        // as the opener: the Pinned section never gains a row and the new tab is never pinned.
        for position in NewTabPosition.allCases {
            let f = makeStore(position)
            let pin = f.store.addTab(kind: .pinned, title: "Pin", url: url("pin"))
            let inFolder = f.store.addTab(kind: .pinned, title: "In folder", url: url("in-folder"))
            _ = try XCTUnwrap(f.store.createFolder(title: "Folder", containing: [inFolder.id]))
            let left = f.store.addTab(kind: .pinned, title: "Left", url: url("left"))
            let right = f.store.addTab(kind: .pinned, title: "Right", url: url("right"))
            _ = try XCTUnwrap(f.store.createSplit(tabIDs: [left.id, right.id], orientation: .horizontal))
            let grouped = f.store.addTab(kind: .today, title: "Grouped", url: url("grouped"))
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Pinned group", containing: [grouped.id]))
            XCTAssertTrue(f.store.moveItem(row.id, to: .section(spaceID: f.store.activeSpaceID, section: .pinned), index: 0))
            let pinnedBefore = pinned(f.store)
            let pinnedTabsBefore = pinnedTabs(f.store).map(\.id)
            let journalBefore = f.store.mutationJournal.allEntries().count
            for (index, current) in [pin, inFolder, left, right, grouped].enumerated() {
                XCTAssertTrue(f.store.focusTab(current.id))
                let shown = f.store.addNewTab(title: "S\(index)", url: url("s\(index)"), joinsGroup: true)
                f.store.selectTab(f.a.id)
                let opened = f.store.addNewTab(title: "O\(index)", url: BlankTab.url, opener: current.id)
                for tab in [shown, opened] {
                    XCTAssertEqual(f.store.kind(of: tab.id), .today, "\(position), from \(current.title)")
                    XCTAssertEqual(f.store.parent(of: tab.id), .section(spaceID: f.store.activeSpaceID, section: .unpinned),
                                   "\(position), from \(current.title)")
                    XCTAssertNil(f.store.tab(withID: tab.id)?.savedURL)
                }
                let todayRows = f.store.content(for: f.store.activeSpaceID).today.map(\.id)
                if position == .bottom {
                    XCTAssertEqual(Array(todayRows.suffix(1)), [opened.id], "\(position), from \(current.title)")
                } else {
                    XCTAssertEqual(Array(todayRows.prefix(1)), [opened.id], "the top of Today (\(position), from \(current.title))")
                }
            }
            XCTAssertEqual(pinned(f.store), pinnedBefore, "\(position)")
            XCTAssertEqual(pinnedTabs(f.store).map(\.id), pinnedTabsBefore, "\(position)")
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.map(\.title), ["Grouped"], "a pinned group takes no new tab by itself")
            // Nothing was journalled for the Pinned list, a folder or the group: ten inserts into Today.
            let journal = f.store.mutationJournal.allEntries().dropFirst(journalBefore).map(\.mutation)
            XCTAssertEqual(journal.count, 10, "\(position): \(journal)")
            for mutation in journal {
                guard case .insertItem(_, _, .unpinned?, _) = mutation else {
                    XCTFail("\(position): \(mutation) is not an insert into Today")
                    continue
                }
            }
        }
    }

    func testThePersonsOwnNewTabJoinsTheGroupOfTheCurrentTab() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let f = makeStore(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.b.id, f.c.id]))
            f.store.selectTab(f.b.id)
            let before = f.store.mutationJournal.allEntries().count
            let tab = f.store.addNewTab(title: "N", url: url("n"), joinsGroup: true)
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["A", "(B,N,C)"] : ["A", "(N,B,C)"])
            XCTAssertEqual(f.store.tabGroupID(holding: tab.id), row.groupID)
            XCTAssertEqual(f.store.kind(of: tab.id), .today)
            XCTAssertEqual(f.store.profileID(ofTab: tab.id), f.store.activeProfileID)
            XCTAssertEqual(f.store.mutationJournal.allEntries().dropFirst(before).map(\.mutation), [.upsertItem(id: row.groupID)],
                           "journalled as the group's change, as New Tab in Group is")
            // The last member, and the first.
            let first = try XCTUnwrap(f.store.tabGroup(withID: row.groupID)?.tabs.first?.id)
            f.store.selectTab(position == .belowCurrent ? f.c.id : first)
            _ = f.store.addNewTab(title: "E", url: url("e"), joinsGroup: true)
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["A", "(B,N,C,E)"] : ["A", "(E,N,B,C)"])
            let ranks = try XCTUnwrap(f.store.tabGroup(withID: row.groupID)).tabs.map(\.sortRank)
            XCTAssertEqual(ranks, ranks.sorted())
            XCTAssertEqual(Set(ranks).count, ranks.count)
        }
    }

    /// Security NTP-01: the engine does not say whether a page or an extension made a tab, a
    /// group's tabs sync, and an extension must ask before it changes a group (tab/122). So a
    /// tab that is not the person's own is never made a member of a group by this setting.
    func testATabAPageOrAProgramOpenedNeverJoinsAGroupItGoesNextToTheGroupsRow() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let below = position == .belowCurrent
            let f = makeStore(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.b.id, f.c.id]))
            XCTAssertTrue(f.store.isTabGroupExpanded(row.id))
            let groupBefore = try XCTUnwrap(f.store.tabGroup(withID: row.groupID))
            // The opener is a member of the person's own open group, behind the tab on show.
            f.store.selectTab(f.a.id)
            var before = f.store.mutationJournal.allEntries().count
            let opened = f.store.addNewTab(title: "N", url: url("n"), opener: f.b.id)
            XCTAssertNil(f.store.tabGroupID(holding: opened.id), "\(position)")
            XCTAssertEqual(today(f.store), below ? ["A", "(B,C)", "N"] : ["A", "N", "(B,C)"], "next to the group's row, not in it")
            XCTAssertEqual(f.store.parent(of: opened.id), .section(spaceID: f.store.activeSpaceID, section: .unpinned))
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID), groupBefore, "the group is as it was: nothing of it to sync")
            XCTAssertEqual(f.store.mutationJournal.allEntries().dropFirst(before).map(\.mutation),
                           [.insertItem(id: opened.id, spaceID: f.store.activeSpaceID, container: .unpinned, sortRank: opened.sortRank)],
                           "an insert into Today; no change of the group is journalled")
            // No opener named (a noopener link), a member of the group on show: the same.
            f.store.selectTab(f.c.id)
            before = f.store.mutationJournal.allEntries().count
            let orphan = f.store.addNewTab(title: "M", url: url("m"))
            XCTAssertNil(f.store.tabGroupID(holding: orphan.id), "\(position)")
            XCTAssertEqual(today(f.store), below ? ["A", "(B,C)", "M", "N"] : ["A", "N", "M", "(B,C)"])
            // The same members with the same ranks (showing C moved its last-active time, nothing else).
            func members(_ group: TabGroup?) -> [[String]] {
                (group?.tabs ?? []).map { [$0.id.uuidString, $0.title, $0.url.absoluteString, $0.sortRank] }
            }
            XCTAssertEqual(members(f.store.tabGroup(withID: row.groupID)), members(groupBefore))
            XCTAssertEqual(f.store.mutationJournal.allEntries().dropFirst(before).map(\.mutation),
                           [.insertItem(id: orphan.id, spaceID: f.store.activeSpaceID, container: .unpinned, sortRank: orphan.sortRank)])
            // `joinsGroup` left out is a page's tab: the safe default.
            XCTAssertEqual(f.store.newTabSlot(position, opener: f.b.id, in: f.store.activeSpaceID)?.parent,
                           .section(spaceID: f.store.activeSpaceID, section: .unpinned))
            XCTAssertEqual(f.store.newTabSlot(position, opener: f.b.id, in: f.store.activeSpaceID, joinsGroup: true)?.parent,
                           .tabGroup(row.groupID))
            // A pane of a split inside the group as the opener: next to the group's row too, not next to the split.
            let split = try XCTUnwrap(f.store.createSplit(tabIDs: [f.b.id, f.c.id], orientation: .horizontal))
            XCTAssertEqual(f.store.parent(of: split.id), .tabGroup(row.groupID))
            let fromPane = f.store.addNewTab(title: "L", url: url("l"), opener: f.c.id)
            XCTAssertNil(f.store.tabGroupID(holding: fromPane.id))
            XCTAssertEqual(today(f.store), below ? ["A", "([B|C])", "L", "M", "N"] : ["A", "N", "M", "L", "([B|C])"])
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.map(\.title), ["B", "C"])
        }
        // At the bottom and at the top a group's tab as the opener changes nothing either.
        for position in [NewTabPosition.top, .bottom] {
            let f = makeStore(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.b.id]))
            for joins in [false, true] {
                let tab = f.store.addNewTab(title: "N", url: url("n"), opener: f.b.id, joinsGroup: joins)
                XCTAssertNil(f.store.tabGroupID(holding: tab.id), "\(position), joins \(joins)")
            }
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.map(\.title), ["B"])
        }
    }

    func testANewTabNeverJoinsAnExtensionsGroupOrAClosedGroup() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            // An extension's own group: a tab in it is the extension's to move and close.
            let f = makeStore(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Agent", containing: [f.b.id], extensionOwnerID: String(repeating: "c", count: 32)))
            f.store.selectTab(f.b.id)
            // The person's own new tab (⌘T) and a page's: neither is made a member.
            let tab = f.store.addNewTab(title: "N", url: url("n"), joinsGroup: true)
            XCTAssertNil(f.store.tabGroupID(holding: tab.id), "\(position)")
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.map(\.title), ["B"])
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["A", "(B)", "N", "C"] : ["A", "N", "(B)", "C"],
                           "next to the group's row instead")
            let pages = f.store.addNewTab(title: "L", url: url("l"), opener: f.b.id)
            XCTAssertNil(f.store.tabGroupID(holding: pages.id), "\(position)")
            XCTAssertEqual(f.store.tabGroup(withID: row.groupID)?.tabs.map(\.title), ["B"])
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["A", "(B)", "L", "N", "C"] : ["A", "N", "L", "(B)", "C"])
            XCTAssertNotNil(f.store.tabGroup(withID: row.groupID)?.extensionOwnerID, "and the group is still the extension's")

            // The person's own group, closed here, with one of its tabs as the opener.
            let closed = makeStore(position)
            let own = try XCTUnwrap(closed.store.createTabGroup(name: "Mine", containing: [closed.b.id]))
            closed.store.setTabGroupExpanded(own.id, false)
            let link = closed.store.addNewTab(title: "N", url: url("n"), opener: closed.b.id, joinsGroup: true)
            XCTAssertNil(closed.store.tabGroupID(holding: link.id), "a tab in a closed group has no row on screen")
            XCTAssertEqual(today(closed.store), position == .belowCurrent ? ["A", "(B)", "N", "C"] : ["A", "N", "(B)", "C"])
        }
    }

    func testANewTabNeverJoinsAGroupOfAnotherProfile() throws {
        // Nothing in the sidebar shows a group in a space of another profile (`addTabGroup`
        // refuses). Were one there all the same (a file written elsewhere), the space's new tab
        // stays a tab of the space's own profile, next to the group's row.
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let f = makeStore(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.b.id]))
            let other = f.store.addProfile(name: "Work", createInitialSpace: false)
            var group = try XCTUnwrap(f.store.tabGroup(withID: row.groupID))
            group.profileID = other.id
            f.store.writeTabGroup(group)
            XCTAssertEqual(f.store.profileID(ofTab: f.b.id), other.id)
            let tab = f.store.addNewTab(title: "N", url: url("n"), opener: f.b.id, joinsGroup: true)
            XCTAssertNil(f.store.tabGroupID(holding: tab.id), "\(position)")
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["A", "(B)", "N", "C"] : ["A", "N", "(B)", "C"])
            XCTAssertEqual(f.store.profileID(ofTab: tab.id), f.store.activeProfileID)
        }
    }

    func testFromATabOfAPinnedGroupBelowAndAboveOpenAtTheTopOfToday() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            // The person's own group, its row pinned in this space: the Pinned section takes no
            // new tab by itself, the group's tab on show or not.
            let f = makeStore(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.b.id]))
            XCTAssertTrue(f.store.moveItem(row.id, to: .section(spaceID: f.store.activeSpaceID, section: .pinned), index: 0))
            f.store.selectTab(f.b.id)
            let before = f.store.mutationJournal.allEntries().count
            let tab = f.store.addNewTab(title: "N", url: url("n"), joinsGroup: true)
            assertOpenedAtTheTopOfToday(tab, in: f.store, journalFrom: before, "\(position), a pinned group's tab on show")
            XCTAssertEqual(pinned(f.store), ["(B)"])
            XCTAssertEqual(today(f.store), ["N", "A", "C"])

            // A closed pinned group, with its tab as the opener: not next to its row either,
            // which is a row of the Pinned section.
            let closed = makeStore(position)
            let own = try XCTUnwrap(closed.store.createTabGroup(name: "Mine", containing: [closed.b.id]))
            XCTAssertTrue(closed.store.moveItem(own.id, to: .section(spaceID: closed.store.activeSpaceID, section: .pinned), index: 0))
            closed.store.setTabGroupExpanded(own.id, false)
            let count = closed.store.mutationJournal.allEntries().count
            let link = closed.store.addNewTab(title: "L", url: url("l"), opener: closed.b.id)
            assertOpenedAtTheTopOfToday(link, in: closed.store, journalFrom: count, "\(position), a closed pinned group's tab as the opener")
            XCTAssertEqual(pinned(closed.store), ["(B)"])
        }
    }

    func testNextToASplitNeverIntoIt() throws {
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            // In Today.
            let f = makeStore(position)
            let split = try XCTUnwrap(f.store.createSplit(tabIDs: [f.b.id, f.c.id], orientation: .horizontal))
            f.store.selectSplit(split.id, focusTabID: f.c.id)
            let tab = f.store.addNewTab(title: "N", url: url("n"))
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["A", "[B|C]", "N"] : ["A", "N", "[B|C]"])
            XCTAssertNil(f.store.paneSplitID(of: tab.id))
            XCTAssertEqual(f.store.split(withID: split.id)?.tabs.map(\.title), ["B", "C"])
            // A pane as the opener, another tab on show.
            f.store.selectTab(f.a.id)
            _ = f.store.addNewTab(title: "L", url: url("l"), opener: f.b.id)
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["A", "[B|C]", "L", "N"] : ["A", "N", "L", "[B|C]"])

            // A split in a folder, and one in the Pinned section: the top of Today.
            let inFolder = makeStore(position)
            let p1 = inFolder.store.addTab(kind: .pinned, title: "P1", url: url("p1"))
            let p2 = inFolder.store.addTab(kind: .pinned, title: "P2", url: url("p2"))
            let p3 = inFolder.store.addTab(kind: .pinned, title: "P3", url: url("p3"))
            let folder = try XCTUnwrap(inFolder.store.createFolder(title: "Folder", containing: [p1.id, p2.id, p3.id]))
            let folderSplit = try XCTUnwrap(inFolder.store.createSplit(tabIDs: [p1.id, p2.id], orientation: .horizontal))
            XCTAssertEqual(inFolder.store.parent(of: folderSplit.id), .folder(folder.id))
            inFolder.store.selectSplit(folderSplit.id, focusTabID: p1.id)
            var count = inFolder.store.mutationJournal.allEntries().count
            let folded = inFolder.store.addNewTab(title: "N", url: url("n"))
            assertOpenedAtTheTopOfToday(folded, in: inFolder.store, journalFrom: count, "\(position), a folder's split on show")
            XCTAssertEqual(pinned(inFolder.store), ["Folder{[P1|P2],P3}"])
            let q1 = inFolder.store.addTab(kind: .pinned, title: "Q1", url: url("q1"))
            let q2 = inFolder.store.addTab(kind: .pinned, title: "Q2", url: url("q2"))
            let pinnedSplit = try XCTUnwrap(inFolder.store.createSplit(tabIDs: [q1.id, q2.id], orientation: .horizontal))
            XCTAssertEqual(inFolder.store.parent(of: pinnedSplit.id), .section(spaceID: inFolder.store.activeSpaceID, section: .pinned))
            count = inFolder.store.mutationJournal.allEntries().count
            let fromPane = inFolder.store.addNewTab(title: "M", url: url("m"), opener: q2.id)
            assertOpenedAtTheTopOfToday(fromPane, in: inFolder.store, journalFrom: count, "\(position), a pinned split's pane as the opener")
            XCTAssertEqual(pinned(inFolder.store), ["Folder{[P1|P2],P3}", "[Q1|Q2]"])

            // In a tab group: a member next to the split.
            let inGroup = makeStore(position)
            let row = try XCTUnwrap(inGroup.store.createTabGroup(name: "Group", containing: [inGroup.a.id, inGroup.b.id, inGroup.c.id]))
            let groupSplit = try XCTUnwrap(inGroup.store.createSplit(tabIDs: [inGroup.a.id, inGroup.b.id], orientation: .horizontal))
            XCTAssertEqual(inGroup.store.parent(of: groupSplit.id), .tabGroup(row.groupID))
            inGroup.store.selectSplit(groupSplit.id, focusTabID: inGroup.b.id)
            let member = inGroup.store.addNewTab(title: "N", url: url("n"), joinsGroup: true)
            XCTAssertEqual(today(inGroup.store), position == .belowCurrent ? ["([A|B],N,C)"] : ["(N,[A|B],C)"])
            XCTAssertEqual(inGroup.store.tabGroupID(holding: member.id), row.groupID)
            XCTAssertNil(inGroup.store.paneSplitID(of: member.id))
            XCTAssertEqual(inGroup.store.split(withID: groupSplit.id)?.tabs.map(\.title), ["A", "B"], "the split keeps its panes")
            // The flat list of the group's tabs is in rank order (what the file and iCloud keep).
            let flat = try XCTUnwrap(inGroup.store.tabGroup(withID: row.groupID)).tabs
            XCTAssertEqual(flat.map(\.sortRank), flat.map(\.sortRank).sorted())
            XCTAssertEqual(flat.map(\.title), position == .belowCurrent ? ["A", "B", "N", "C"] : ["N", "A", "B", "C"])
        }
    }

    // MARK: - A tab's saved address

    func testANewTabsPagesSaveNoPinnedAddressAndAPinsStays() {
        // `updateTab` is as it was before the setting: a tab's pages never change what is pinned.
        let f = makeStore(.belowCurrent)
        let pin = f.store.addTab(kind: .pinned, title: "Pin", url: url("pin"))
        f.store.selectTab(pin.id)
        let tab = f.store.addNewTab(title: BlankTab.title, url: BlankTab.url)
        f.store.updateTab(tab.id, title: "Article", url: url("article"))
        XCTAssertEqual(f.store.kind(of: tab.id), .today)
        XCTAssertNil(f.store.tab(withID: tab.id)?.savedURL)
        XCTAssertNil(f.store.tab(withID: tab.id)?.savedTitle)
        f.store.updateTab(pin.id, title: "Away", url: url("away"))
        XCTAssertEqual(f.store.tab(withID: pin.id)?.savedURL, url("pin"))
        XCTAssertEqual(f.store.tab(withID: pin.id)?.savedTitle, "Pin")
        // A tab pinned with the blank page keeps it, as before (a blank pane added to a pinned split).
        let blankPin = f.store.addTab(kind: .pinned, title: BlankTab.title, url: BlankTab.url)
        f.store.updateTab(blankPin.id, title: "Page", url: url("page"))
        XCTAssertEqual(f.store.tab(withID: blankPin.id)?.savedURL, BlankTab.url)
    }

    // MARK: - Rows that share a rank

    /// Today's rows with the ranks given, top to bottom, the row named on show.
    private func tied(_ rows: [(String, String)], current: String, section: ItemContainerKind.SpaceSection = .unpinned) -> (SidebarStore, [String: UUID]) {
        let store = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
        var ids: [String: UUID] = [:]
        let entries = rows.map { row -> SidebarEntry in
            let tab = Tab(kind: section == .pinned ? .pinned : .today, title: row.0, url: url(row.0), sortRank: row.1)
            ids[row.0] = tab.id
            return .tab(tab)
        }
        store.setSectionEntries(entries, for: section, spaceID: store.activeSpaceID)
        store.selectTab(ids[current]!)
        return (store, ids)
    }

    func testBetweenRowsThatShareARankTheNewTabStillLandsNextToTheCurrentTab() {
        // A, B and C share a rank. What `rankForNewItem` gives between two of them is the rank
        // after the shared one: below every row that has it, two rows off.
        XCTAssertEqual(LexoRank.between("U", "U"), "V", "the rank a tie gets without the repair")
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            for current in ["A", "B", "C", "D"] {
                let (store, ids) = tied([("A", "U"), ("B", "U"), ("C", "U"), ("D", "V")], current: current)
                store.newTabPosition = position
                let before = store.mutationJournal.allEntries().count
                let tab = store.addNewTab(title: "N", url: url("n"))
                var expected = ["A", "B", "C", "D"]
                let index = expected.firstIndex(of: current)!
                let slot = position == .belowCurrent ? index + 1 : index
                expected.insert("N", at: slot)
                XCTAssertEqual(today(store), expected, "\(position) \(current)")
                // The slot is between two rows of one rank for slots 1 and 2 only.
                let betweenTiedRows = slot == 1 || slot == 2
                let journal = store.mutationJournal.allEntries().dropFirst(before).map(\.mutation)
                XCTAssertEqual(journal.last, .insertItem(id: tab.id, spaceID: store.activeSpaceID, container: .unpinned, sortRank: tab.sortRank))
                let moved = journal.dropLast().compactMap { mutation -> UUID? in
                    guard case .moveItem(let id, let space, .unpinned?, let rank) = mutation, space == store.activeSpaceID else { return nil }
                    XCTAssertEqual(store.tab(withID: id)?.sortRank, rank)
                    return id
                }
                XCTAssertEqual(moved.count, journal.count - 1, "nothing but the rows' own moves and the insert: \(journal)")
                XCTAssertFalse(moved.contains(tab.id))
                XCTAssertTrue(Set(moved).isSubset(of: Set(ids.values)))
                if betweenTiedRows {
                    // The rows took ranks that say the order they were shown in, each journalled
                    // where it already is, before the new tab's insert.
                    XCTAssertFalse(moved.isEmpty, "\(position) \(current)")
                    assertRanksSayTheOrder(store.content(for: store.activeSpaceID).today, store)
                } else {
                    XCTAssertTrue(moved.isEmpty, "a slot with room re-ranks no row (\(position) \(current))")
                }
                // And the next one lands right too.
                store.selectTab(tab.id)
                _ = store.addNewTab(title: "M", url: url("m"))
                expected.insert("M", at: position == .belowCurrent ? slot + 1 : slot)
                XCTAssertEqual(today(store), expected, "\(position) \(current), a second tab")
            }
        }
    }

    func testAtTheBottomAndAtTheTopOfRowsThatShareARank() {
        let (bottom, _) = tied([("A", "U"), ("B", "U"), ("C", "U")], current: "A")
        bottom.newTabPosition = .bottom
        _ = bottom.addNewTab(title: "N", url: url("n"))
        XCTAssertEqual(today(bottom), ["A", "B", "C", "N"], "after the last, whatever ranks the rows above share")
        // The default is `addTab`, which ranks above the lowest rank: still the top.
        let (top, _) = tied([("A", "U"), ("B", "U"), ("C", "U")], current: "B")
        _ = top.addNewTab(title: "N", url: url("n"))
        XCTAssertEqual(today(top), ["N", "A", "B", "C"])
    }

    func testAboveAFirstRowWhoseRankHasNothingBeforeIt() {
        // "0" is the lowest rank there is (builds up to 1807 could write it).
        let (store, _) = tied([("A", "0"), ("B", "1"), ("C", "2")], current: "A")
        store.newTabPosition = .aboveCurrent
        _ = store.addNewTab(title: "N", url: url("n"))
        XCTAssertEqual(today(store), ["N", "A", "B", "C"])
        assertRanksSayTheOrder(store.content(for: store.activeSpaceID).today, store)
    }

    func testSharedRanksInPinnedAndInAFolderAreLeftAlone() throws {
        // No new tab goes there, so nothing there is re-ranked or journalled for sync.
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let (store, _) = tied([("P1", "U"), ("P2", "U"), ("P3", "U")], current: "P2", section: .pinned)
            store.newTabPosition = position
            let before = store.mutationJournal.allEntries().count
            let tab = store.addNewTab(title: "N", url: url("n"))
            assertOpenedAtTheTopOfToday(tab, in: store, journalFrom: before, "\(position), tied pinned rows")
            XCTAssertEqual(pinned(store), ["P1", "P2", "P3"])
            XCTAssertEqual(store.content(for: store.activeSpaceID).pinned.map(store.rank(of:)), ["U", "U", "U"])

            let folders = SidebarStore(spaces: [Space(name: "Home", sortRank: "a")])
            var folder = SidebarFolder(title: "Folder")
            folder.sortRank = "U"
            let children = ["F1", "F2", "F3"].map { Tab(kind: .pinned, title: $0, url: url($0), sortRank: "U") }
            folder.children = children.map { .tab($0) }
            folders.setSectionEntries([.folder(folder)], for: .pinned, spaceID: folders.activeSpaceID)
            folders.setFolderExpanded(folder.id, true)
            folders.selectTab(children[1].id)
            folders.newTabPosition = position
            let count = folders.mutationJournal.allEntries().count
            let child = folders.addNewTab(title: "N", url: url("n"))
            assertOpenedAtTheTopOfToday(child, in: folders, journalFrom: count, "\(position), tied rows of a folder")
            XCTAssertEqual(pinned(folders), ["Folder{F1,F2,F3}"])
            XCTAssertEqual(try XCTUnwrap(folders.folder(withID: folder.id)).children.map(folders.rank(of:)), ["U", "U", "U"])
        }
    }

    func testARankBetweenTwoMembersOfATabGroupOfToday() throws {
        // A group gives its members ranks of their own each time it is written, so two of
        // them never share one: the slot between two members always has room.
        for position in [NewTabPosition.belowCurrent, .aboveCurrent] {
            let f = makeStore(position)
            let row = try XCTUnwrap(f.store.createTabGroup(name: "Group", containing: [f.a.id, f.b.id, f.c.id]))
            f.store.selectTab(f.b.id)
            let slot = try XCTUnwrap(f.store.newTabSlot(position, opener: nil, in: f.store.activeSpaceID, joinsGroup: true))
            XCTAssertEqual(slot, SidebarStore.NewTabSlot(parent: .tabGroup(row.groupID), index: position == .belowCurrent ? 2 : 1))
            let rank = f.store.rankMakingRoom(at: slot.index, in: slot.parent)
            let members = try XCTUnwrap(f.store.tabGroup(withID: row.groupID)).tabs.map(\.sortRank)
            XCTAssertTrue(members[slot.index - 1] < rank && rank < members[slot.index], "\(members) and \(rank)")
            _ = f.store.addNewTab(title: "N", url: url("n"), joinsGroup: true)
            XCTAssertEqual(today(f.store), position == .belowCurrent ? ["(A,B,N,C)"] : ["(A,N,B,C)"])
        }
    }

    // MARK: - A private window's list

    func testAFlatListKeepsNewTabsAtItsEndUnlessNextToTheCurrentTab() {
        // "New Tab" is under the last row there, where its tabs went before the setting.
        XCTAssertEqual(NewTabPosition.top.index(inFlatListOf: 3, current: 1), 3)
        XCTAssertEqual(NewTabPosition.bottom.index(inFlatListOf: 3, current: 1), 3)
        XCTAssertEqual(NewTabPosition.belowCurrent.index(inFlatListOf: 3, current: 1), 2)
        XCTAssertEqual(NewTabPosition.aboveCurrent.index(inFlatListOf: 3, current: 1), 1)
        XCTAssertEqual(NewTabPosition.belowCurrent.index(inFlatListOf: 3, current: 2), 3)
        XCTAssertEqual(NewTabPosition.aboveCurrent.index(inFlatListOf: 3, current: 0), 0)
        for position in NewTabPosition.allCases {
            XCTAssertEqual(position.index(inFlatListOf: 3, current: nil), 3, "no current tab: the end")
            XCTAssertEqual(position.index(inFlatListOf: 3, current: 7), 3, "a current tab that is not in the list")
            XCTAssertEqual(position.index(inFlatListOf: 0, current: nil), 0)
        }
    }

    // MARK: - "+ New Tab" in the list

    func testNewTabRowHeadsTodayUnlessNewTabsOpenAtTheBottom() throws {
        let f = makeStore(.top)
        _ = f.store.addTab(kind: .pinned, title: "Pin", url: url("pin"))
        let outline = f.store.outline(for: f.store.activeSpaceID)
        func ids(newTabRowLast: Bool?, dragging: Bool = false) -> [SidebarListRow.ID] {
            if let newTabRowLast {
                return SidebarListRow.rows(outline: outline, expanded: [], pinnedCollapsed: false, isDragging: dragging,
                                           newTabRowLast: newTabRowLast) { _ in nil }.map(\.id)
            }
            return SidebarListRow.rows(outline: outline, expanded: [], pinnedCollapsed: false, isDragging: dragging) { _ in nil }.map(\.id)
        }
        let pin = try XCTUnwrap(outline.pinned.first).id
        let top: [SidebarListRow.ID] = [.header, .item(pin), .todayDivider, .newTab, .item(f.a.id), .item(f.b.id), .item(f.c.id)]
        XCTAssertEqual(ids(newTabRowLast: nil), top, "as before the setting when nothing is said")
        XCTAssertEqual(ids(newTabRowLast: false), top)
        XCTAssertEqual(ids(newTabRowLast: true),
                       [.header, .item(pin), .todayDivider, .item(f.a.id), .item(f.b.id), .item(f.c.id), .newTab])
        // During a drag Today's drop row stays right under Today's last row.
        XCTAssertEqual(ids(newTabRowLast: true, dragging: true),
                       [.header, .item(pin), .sectionEnd(.pinned), .todayDivider, .item(f.a.id), .item(f.b.id), .item(f.c.id),
                        .sectionEnd(.unpinned), .newTab])
        XCTAssertEqual(ids(newTabRowLast: false, dragging: true),
                       [.header, .item(pin), .sectionEnd(.pinned), .todayDivider, .newTab, .item(f.a.id), .item(f.b.id), .item(f.c.id),
                        .sectionEnd(.unpinned)])
        // An empty Today: the row is still there to click.
        let empty = SidebarSpaceOutline(pinned: [], today: [])
        XCTAssertEqual(SidebarListRow.rows(outline: empty, expanded: [], pinnedCollapsed: false, isDragging: false,
                                           newTabRowLast: true) { _ in nil }.map(\.id), [.header, .todayDivider, .newTab])
        // The row the list is built from follows the choice.
        for position in NewTabPosition.allCases {
            let rows = SidebarListRow.rows(outline: outline, expanded: [], pinnedCollapsed: false, isDragging: false,
                                           newTabRowLast: position.showsNewTabRowLast) { _ in nil }
            XCTAssertEqual(rows.last == .newTab, position == .bottom, "\(position)")
            XCTAssertEqual(rows.filter { $0 == .newTab }.count, 1)
        }
    }
}
