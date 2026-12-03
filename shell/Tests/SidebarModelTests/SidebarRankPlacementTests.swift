import XCTest
@testable import SidebarModel

/// A row lands where it is put (2026-12-03). Up to build 1807
/// `LexoRank.between` could answer with its left bound ("cU" between "cU"
/// and "d"), so two rows shared a rank and the next drop between them landed
/// below both; `LexoRank.before` had nothing below "0", so the 31st new tab
/// in a row opened second; and a new tab's rank was worked out from the saved
/// list, which keeps a moved row at its end.
///
/// Every test here goes through the store's own drop and move calls and
/// reads the order the sidebar shows.
final class SidebarRankPlacementTests: XCTestCase {

    // MARK: - A seeded sidebar

    /// Spaces whose Today rows have the ranks given, as a saved sidebar has.
    private final class Board {
        let store: SidebarStore
        let spaces: [Space.ID]
        private var ids: [String: UUID] = [:]

        /// `today`: one list of (title, rank) per space, top to bottom.
        init(today: [[(String, String)]]) {
            let ranks = ["U", "V", "W", "X"]
            store = SidebarStore(spaces: today.indices.map { Space(name: "Space \($0 + 1)", sortRank: ranks[$0]) })
            spaces = store.spaces.map(\.id)
            var rankByID: [UUID: String] = [:]
            for (space, rows) in zip(spaces, today) {
                for (title, rank) in rows {
                    let tab = store.appendTodayTab(title: title, url: URL(string: "https://example.com/\(title)")!, in: space)
                    ids[title] = tab.id
                    rankByID[tab.id] = rank
                }
            }
            var snapshot = store.makeSnapshot()
            for (id, rank) in rankByID { snapshot.tabsByID[id]?.sortRank = rank }
            store.applySnapshot(snapshot)
        }

        func id(_ title: String) -> UUID { ids[title]! }

        func today(_ space: Int = 0) -> [String] {
            store.content(for: spaces[space]).today.map(Self.title)
        }

        func todayRanks(_ space: Int = 0) -> [String] {
            store.content(for: spaces[space]).today.map(store.rank(of:))
        }

        /// A drop on a row's upper or lower edge: the store's drop call.
        @discardableResult
        func drop(_ row: String, below target: String) -> Bool {
            !store.moveEntries([id(row)], to: .beside(id(target), after: true)).isEmpty
        }

        @discardableResult
        func drop(_ row: String, above target: String) -> Bool {
            !store.moveEntries([id(row)], to: .beside(id(target), after: false)).isEmpty
        }

        static func title(_ entry: SidebarEntry) -> String {
            switch entry {
            case .tab(let tab): return tab.title
            case .folder(let folder): return folder.title
            case .split, .easel, .tabGroup: return "?"
            }
        }
    }

    /// Where a drop is aimed: `row` taken out, then put beside `target`.
    private func aimed(_ order: [String], _ row: String, _ target: String, after: Bool) -> [String] {
        var order = order.filter { $0 != row }
        let index = order.firstIndex(of: target)!
        order.insert(row, at: after ? index + 1 : index)
        return order
    }

    private func assertRanksSayTheOrder(_ ranks: [String], _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Set(ranks).count, ranks.count, "no two rows share a rank \(ranks) \(message)", file: file, line: line)
        XCTAssertEqual(ranks, ranks.sorted(), "ranks rise down the list \(message)", file: file, line: line)
    }

    private func letters(_ prefix: String, _ count: Int, from first: Character) -> [(String, String)] {
        let start = Int(first.asciiValue!)
        return (0 ..< count).map { ("\(prefix)\($0 + 1)", String(UnicodeScalar(UInt8(start + $0)))) }
    }

    // MARK: - The owner's sequence (on-screen QA, 2026-12-03)

    func testADropBetweenTwoRowsThatWereDroppedThereLandsBetweenThem() {
        // Today T1…T6 with ranks "c" to "h".
        let board = Board(today: [letters("T", 6, from: "c")])
        XCTAssertEqual(board.todayRanks(), ["c", "d", "e", "f", "g", "h"])

        XCTAssertTrue(board.drop("T5", below: "T1"))
        XCTAssertEqual(board.today(), ["T1", "T5", "T2", "T3", "T4", "T6"])
        XCTAssertTrue(board.drop("T6", below: "T5"))
        XCTAssertEqual(board.today(), ["T1", "T5", "T6", "T2", "T3", "T4"])
        assertRanksSayTheOrder(board.todayRanks(), "T5 and T6 shared \"cU\" before the fix")

        XCTAssertTrue(board.drop("T4", below: "T5"))
        XCTAssertEqual(board.today(), ["T1", "T5", "T4", "T6", "T2", "T3"], "between T5 and T6, not below both")
        assertRanksSayTheOrder(board.todayRanks())
    }

    // MARK: - Two windows (the multi-drag QA script `rseq.sh`, 2026-12-03)

    /// Window 1 shows space 1 (T1…T8), window 2 shows space 2 (U1, U2): the
    /// seed `mkseed.py` wrote, with its ranks. Three rows go from window 1
    /// into window 2, then eight drops inside window 2. On-screen, on main,
    /// three of the eight landed a row off or at the end of the section.
    private func twoWindows() -> Board {
        let board = Board(today: [letters("T", 8, from: "b"), letters("U", 2, from: "b")])
        board.store.registerWindow(SidebarWindowID(), spaceID: board.spaces[0])
        board.store.registerWindow(SidebarWindowID(), spaceID: board.spaces[1])
        return board
    }

    /// The drops the script made on main, row by row as its log names them.
    func testTheTwoWindowSequenceLandsEveryRowWhereItWasAimed() {
        let board = twoWindows()
        let drops: [(name: String, row: String, target: String, after: Bool)] = [
            ("X1", "T2", "U1", true), ("X2", "T3", "T2", true), ("X3", "T4", "T3", true),
            ("P1", "T3", "U2", true), ("P2", "T3", "U2", false), ("P3", "T2", "T4", true), ("P4", "T4", "T2", true),
            ("P5", "U2", "T3", false), ("P6", "U1", "T3", true), ("P7", "T2", "T3", false), ("P8", "T2", "U1", false),
        ]
        var landed: [String] = []
        for drop in drops {
            let want = aimed(board.today(1), drop.row, drop.target, after: drop.after)
            if drop.after { board.drop(drop.row, below: drop.target) } else { board.drop(drop.row, above: drop.target) }
            let got = board.today(1)
            landed.append("\(drop.name): \(got.joined(separator: " "))")
            XCTAssertEqual(got, want, "\(drop.name): \(drop.row) \(drop.after ? "below" : "above") \(drop.target)")
            assertRanksSayTheOrder(board.todayRanks(1), drop.name)
        }
        XCTAssertEqual(board.today(0), ["T1", "T5", "T6", "T7", "T8"], "window 1 keeps the rest in order")
        print("two-window sequence:\n" + landed.joined(separator: "\n"))
    }

    /// The same script by position, as it picks its rows (the n-th row onto the m-th).
    func testTheTwoWindowSequenceByPositionLandsEveryRowWhereItWasAimed() {
        let board = twoWindows()
        board.drop("T2", below: "U1")
        board.drop("T3", below: "T2")
        board.drop("T4", below: "T3")
        XCTAssertEqual(board.today(1), ["U1", "T2", "T3", "T4", "U2"])
        // (row, target, lower edge); a negative position counts from the end.
        let steps: [(Int, Int, Bool)] = [(3, 5, true), (-1, -2, false), (2, 3, true), (2, 4, true), (-1, 2, false), (1, 3, true), (4, 2, false), (2, -1, false)]
        for (number, step) in steps.enumerated() {
            let order = board.today(1)
            func at(_ position: Int) -> String { position > 0 ? order[position - 1] : order[order.count + position] }
            let row = at(step.0), target = at(step.1)
            let want = aimed(order, row, target, after: step.2)
            if step.2 { board.drop(row, below: target) } else { board.drop(row, above: target) }
            XCTAssertEqual(board.today(1), want, "P\(number + 1): \(row) \(step.2 ? "below" : "above") \(target) from \(order)")
            assertRanksSayTheOrder(board.todayRanks(1), "P\(number + 1)")
        }
    }

    // MARK: - Any drop

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testThousandsOfDropsEachLandWhereAimed() {
        let board = Board(today: [letters("T", 8, from: "c")])
        var random = Seeded(state: 0x5EED)
        var order = board.today()
        var longest = 0
        for step in 0 ..< 3000 {
            let row = order.randomElement(using: &random)!
            let target = order.filter { $0 != row }.randomElement(using: &random)!
            let after = Bool.random(using: &random)
            order = aimed(order, row, target, after: after)
            if after { board.drop(row, below: target) } else { board.drop(row, above: target) }
            guard board.today() == order else {
                return XCTFail("step \(step): \(row) \(after ? "below" : "above") \(target) gave \(board.today()), aimed for \(order); ranks \(board.todayRanks())")
            }
            longest = max(longest, board.todayRanks().map(\.count).max() ?? 0)
        }
        assertRanksSayTheOrder(board.todayRanks())
        // Rows dropped next to each other end up with ranks close together: about a digit more for
        // every 60 drops in a list this small. Nothing rebalances a list (that would re-rank every row).
        XCTAssertLessThanOrEqual(longest, 3000 / 50 + 8, "ranks grow slowly under drops all over a list")
    }

    func testDropsAtOneSpotKeepLandingThere() {
        // Always right below T1, the spot whose gap closes fastest.
        let board = Board(today: [letters("T", 6, from: "c")])
        var order = board.today()
        for step in 0 ..< 240 {
            let row = order[2 + step % 4]
            order = aimed(order, row, "T1", after: true)
            board.drop(row, below: "T1")
            guard board.today() == order else { return XCTFail("step \(step): \(board.today()) for \(order); ranks \(board.todayRanks())") }
        }
        assertRanksSayTheOrder(board.todayRanks())
    }

    // MARK: - New tabs

    func testEveryNewTabOpensAtTheTopOfToday() {
        // 31 new tabs in a row took `before` down to "0", which nothing sorted before.
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        var newest: [String] = []
        for number in 1 ... 200 {
            let tab = store.addTab(kind: .today, title: "N\(number)", url: URL(string: "https://example.com/\(number)")!)
            newest.insert(tab.title, at: 0)
            guard store.content(for: store.activeSpaceID).today.map(Board.title) == newest else {
                return XCTFail("new tab \(number) is not at the top: \(store.content(for: store.activeSpaceID).today.map(Board.title).prefix(4))")
            }
        }
        let ranks = store.content(for: store.activeSpaceID).today.map(store.rank(of:))
        assertRanksSayTheOrder(ranks)
        XCTAssertLessThanOrEqual(ranks.map(\.count).max() ?? 0, 8, "a digit more every 30 tabs or so")
    }

    func testANewTabAfterARowWasDraggedToTheTopGetsARankOfItsOwn() {
        let board = Board(today: [[("A", "S"), ("B", "T"), ("C", "U")]])
        XCTAssertTrue(board.drop("C", above: "A"))
        XCTAssertEqual(board.today(), ["C", "A", "B"])
        let tab = board.store.addTab(kind: .today, title: "New", url: URL(string: "https://example.com/new")!)
        XCTAssertEqual(board.today(), ["New", "C", "A", "B"])
        assertRanksSayTheOrder(board.todayRanks(), "the new tab took its rank from the saved list's first row, not the one shown first")
        // And a row dropped between the new tab and the dragged one lands there.
        XCTAssertEqual(board.store.moveEntries([board.id("B")], to: .beside(tab.id, after: true)), [board.id("B")])
        XCTAssertEqual(board.today(), ["New", "B", "C", "A"])
    }

    func testATabAddedAtTheEndAfterARowWasDraggedToTheTopLandsLast() {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let space = store.activeSpaceID
        func add(_ title: String) -> Tab { store.addTab(kind: .pinned, title: title, url: URL(string: "https://example.com/\(title)")!) }
        let a = add("A"), b = add("B"), c = add("C")
        XCTAssertTrue(store.moveItem(c.id, to: .section(spaceID: space, section: .pinned), index: 0))
        let d = add("D")
        XCTAssertEqual(store.content(for: space).pinned.map(\.id), [c.id, a.id, b.id, d.id], "a new pinned tab goes last")
        assertRanksSayTheOrder(store.content(for: space).pinned.map(store.rank(of:)))

        let top = store.appendTodayTab(title: "T1", url: URL(string: "https://example.com/t1")!)
        let next = store.appendTodayTab(title: "T2", url: URL(string: "https://example.com/t2")!)
        let last = store.appendTodayTab(title: "T3", url: URL(string: "https://example.com/t3")!)
        XCTAssertTrue(store.moveItem(last.id, to: .section(spaceID: space, section: .unpinned), index: 0))
        let appended = store.appendTodayTab(title: "T4", url: URL(string: "https://example.com/t4")!)
        XCTAssertEqual(store.content(for: space).today.map(\.id), [last.id, top.id, next.id, appended.id])
        assertRanksSayTheOrder(store.content(for: space).today.map(store.rank(of:)))
    }

    // MARK: - Remove Folder, Keep Tabs

    func testRemoveFolderKeepTabsOnTheFirstPinnedRowKeepsItsRowsInOrder() {
        for count in [2, 3, 4, 9, 40] {
            let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
            let space = store.activeSpaceID
            func add(_ title: String) -> Tab { store.addTab(kind: .pinned, title: title, url: URL(string: "https://example.com/\(title)")!) }
            let inside = (1 ... count).map { add("In\($0)") }
            let after = add("After")
            let folder = store.createFolder(title: "Work", containing: inside.map(\.id))!
            XCTAssertTrue(store.moveItem(folder.id, to: .section(spaceID: space, section: .pinned), index: 0))
            XCTAssertEqual(store.content(for: space).pinned.map(\.id), [folder.id, after.id], "the folder is the first pinned row")
            XCTAssertEqual(store.folder(withID: folder.id)?.children.map(\.id), inside.map(\.id))

            XCTAssertEqual(store.deleteFolder(folder.id, keepingChildren: true), [])
            XCTAssertEqual(store.content(for: space).pinned.map(Board.title), inside.map(\.title) + ["After"],
                           "\(count) rows: they take the folder's place, in the order they had in it")
            assertRanksSayTheOrder(store.content(for: space).pinned.map(store.rank(of:)), "\(count) rows")
        }
    }

    /// The on-screen case (2026-12-03): the folder first in Pinned with rank
    /// "c00", the next row "c01". Its first row got "bzz" and the others
    /// "bU", so they went above it.
    func testRemoveFolderKeepTabsWithTheRanksSeenOnScreen() {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let space = store.activeSpaceID
        func add(_ title: String) -> Tab { store.addTab(kind: .pinned, title: title, url: URL(string: "https://example.com/\(title)")!) }
        let inside = ["FooA", "FooB", "FooC"].map(add)
        let pin = add("Pin1")
        let folder = store.createFolder(title: "foo", containing: inside.map(\.id))!
        XCTAssertTrue(store.moveItem(folder.id, to: .section(spaceID: space, section: .pinned), index: 0))
        var snapshot = store.makeSnapshot()
        snapshot.foldersByID[folder.id]?.sortRank = "c00"
        snapshot.tabsByID[pin.id]?.sortRank = "c01"
        store.applySnapshot(snapshot)
        XCTAssertEqual(store.content(for: space).pinned.map(store.rank(of:)), ["c00", "c01"], "ranks in order are left as saved")

        store.deleteFolder(folder.id, keepingChildren: true)
        XCTAssertEqual(store.content(for: space).pinned.map(Board.title), ["FooA", "FooB", "FooC", "Pin1"])
        assertRanksSayTheOrder(store.content(for: space).pinned.map(store.rank(of:)))
    }

    func testRemoveFolderKeepTabsBetweenTwoRowsKeepsItsRowsInOrder() {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        let space = store.activeSpaceID
        func add(_ title: String) -> Tab { store.addTab(kind: .pinned, title: title, url: URL(string: "https://example.com/\(title)")!) }
        let before = add("Before")
        let inside = (1 ... 6).map { add("In\($0)") }
        _ = add("After")
        let folder = store.createFolder(title: "Work", containing: inside.map(\.id))!
        XCTAssertTrue(store.moveItem(folder.id, relativeTo: before.id, after: true))
        store.deleteFolder(folder.id, keepingChildren: true)
        XCTAssertEqual(store.content(for: space).pinned.map(Board.title), ["Before"] + inside.map(\.title) + ["After"])
        assertRanksSayTheOrder(store.content(for: space).pinned.map(store.rank(of:)))
    }

    // MARK: - Spaces

    func testSpacesMovedAnyNumberOfTimesStayInTheOrderGiven() {
        let store = SidebarStore(spaces: (1 ... 5).map { Space(name: "S\($0)", sortRank: String(UnicodeScalar(UInt8(96 + $0)))) })
        let profile = store.activeProfileID
        var random = Seeded(state: 7)
        var order = store.spaces(in: profile).map(\.name)
        for step in 0 ..< 600 {
            let name = order.randomElement(using: &random)!
            let index = Int.random(in: 0 ..< order.count, using: &random)
            let id = store.spaces.first { $0.name == name }!.id
            store.moveSpace(id, toIndex: index)
            order.removeAll { $0 == name }
            order.insert(name, at: index)
            guard store.spaces(in: profile).map(\.name) == order else {
                return XCTFail("step \(step): \(store.spaces(in: profile).map(\.name)) for \(order)")
            }
        }
        assertRanksSayTheOrder(store.spaces(in: profile).map(\.sortRank))
    }
}
