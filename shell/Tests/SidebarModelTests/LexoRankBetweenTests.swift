import XCTest
@testable import SidebarModel

/// `LexoRank.between` gives a rank strictly between its bounds, in the String
/// order every list is sorted by, and rows that already share a rank (saved
/// by builds up to 1807) keep the order they are shown in and get ranks of
/// their own when the sidebar loads (2026-12-03).
final class LexoRankBetweenTests: XCTestCase {

    private static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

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

    /// `right` is `left` and nothing but zeros: the one case with no rank between.
    private func leavesNoRoom(_ left: String, _ right: String) -> Bool {
        right.hasPrefix(left) && right.dropFirst(left.count).allSatisfy { $0 == "0" }
    }

    /// What every answer must be: strictly between, at most a digit longer
    /// than the longer bound, and with room on both sides for the next one.
    private func assertBetween(_ left: String, _ right: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let middle = LexoRank.strictlyBetween(left, right) else {
            return XCTAssertTrue(leavesNoRoom(left, right), "no rank between \(left) and \(right)", file: file, line: line)
        }
        XCTAssertFalse(leavesNoRoom(left, right), "\(middle) between \(left) and \(right), which leave no room", file: file, line: line)
        XCTAssertTrue(left < middle && middle < right, "\(left) < \(middle) < \(right)", file: file, line: line)
        XCTAssertEqual(LexoRank.between(left, right), middle, file: file, line: line)
        XCTAssertLessThanOrEqual(middle.count, max(left.count, right.count) + 1, "\(left) \(middle) \(right)", file: file, line: line)
        XCTAssertFalse(middle.hasSuffix("0"), "\(middle) ends in the lowest digit", file: file, line: line)
        XCTAssertNotNil(LexoRank.strictlyBetween(left, middle), "room between \(left) and \(middle)", file: file, line: line)
        XCTAssertNotNil(LexoRank.strictlyBetween(middle, right), "room between \(middle) and \(right)", file: file, line: line)
    }

    // MARK: - Between

    func testTheReportedPairs() {
        // Each of these gave its left bound, or less, before the fix.
        XCTAssertEqual(LexoRank.between("cU", "d"), "cj")
        XCTAssertEqual(LexoRank.between("bzz", "c00"), "bzzU")
        XCTAssertEqual(LexoRank.between("UU", "V"), "Uj")
        for (left, right) in [("cU", "d"), ("bzz", "c00"), ("UU", "V")] { assertBetween(left, right) }
    }

    func testBoundsThatDifferOnlyInLength() {
        XCTAssertEqual(LexoRank.between("a", "a1"), "a0U")
        XCTAssertEqual(LexoRank.between("a", "a01"), "a00U")
        XCTAssertEqual(LexoRank.between("a", "aU"), "aF")
        XCTAssertEqual(LexoRank.between("a", "az"), "aU")
        for right in ["a1", "a01", "a001", "aU", "az", "azz", "a0U", "a2"] { assertBetween("a", right) }
        // "0" is the lowest digit, so nothing lies between a rank and that rank with zeros after it.
        for right in ["a0", "a00", "a000"] {
            XCTAssertNil(LexoRank.strictlyBetween("a", right))
            XCTAssertFalse(LexoRank.between("a", right).isEmpty, "never a trap and never an empty rank")
        }
        // A rank that ends in zeros (the old `after` carried: "az" to "b0") is a bound like any other.
        for (left, right) in [("a0", "a1"), ("a00", "a01"), ("a0", "a01"), ("a00", "a1"), ("az", "b0"), ("b0", "b1"), ("b00", "b0U")] {
            assertBetween(left, right)
        }
    }

    func testNeighbouringDigits() {
        XCTAssertEqual(LexoRank.between("a", "b"), "aU")
        XCTAssertEqual(LexoRank.between("a", "c"), "b")
        XCTAssertEqual(LexoRank.between("a", "b5"), "b", "the right bound cut short lies between")
        for index in 0 ..< Self.digits.count - 1 {
            let low = String(Self.digits[index]), high = String(Self.digits[index + 1])
            assertBetween(low, high)
            assertBetween(low + "z", high)
            assertBetween(low + "zz", high + "0")
            assertBetween(low + "0", high + "00")
            assertBetween("U" + low, "U" + high)
            assertBetween("U" + low + "zzz", "U" + high + "0001")
        }
    }

    func testTheEndsOfTheAlphabet() {
        for (left, right) in [("0", "1"), ("0", "01"), ("00", "01"), ("0z", "1"), ("y", "z"), ("yz", "z"), ("z", "zz"),
                              ("zz", "zzz"), ("z", "z1"), ("0", "z"), ("01", "02"), ("zy", "zz"), ("0", "00U")] {
            assertBetween(left, right)
        }
        XCTAssertNil(LexoRank.strictlyBetween("0", "00"))
        XCTAssertNil(LexoRank.strictlyBetween("z", "z0"))
    }

    func testAnOpenEndOnEitherSide() {
        XCTAssertEqual(LexoRank.between(nil, nil), LexoRank.initial)
        XCTAssertEqual(LexoRank.between("", ""), LexoRank.initial, "an empty rank is an open end")
        // One step at a time, so a list that grows at an end keeps short ranks.
        XCTAssertEqual(LexoRank.between("U", nil), "V")
        XCTAssertEqual(LexoRank.between(nil, "U"), "T")
        XCTAssertEqual(LexoRank.after("z"), "zU")
        XCTAssertEqual(LexoRank.after("az"), "azU", "no carry: \"b0\" would leave no room after \"b\"")
        XCTAssertEqual(LexoRank.before("1"), "0U", "never a rank ending in the lowest digit")
        XCTAssertEqual(LexoRank.before("a0"), "Z", "below the rank without its closing zeros")
        XCTAssertEqual(LexoRank.before("01"), "00U")
        for rank in ["0U", "1", "01", "001", "U", "z", "zz", "a0", "a00", "5z", "zzzz1"] {
            XCTAssertLessThan(LexoRank.before(rank), rank)
            XCTAssertGreaterThan(LexoRank.after(rank), rank)
            XCTAssertNotNil(LexoRank.strictlyBetween(LexoRank.before(rank), rank), "room above the rank before \(rank)")
            XCTAssertNotNil(LexoRank.strictlyBetween(rank, LexoRank.after(rank)), "room below the rank after \(rank)")
        }
        // Nothing sorts before zeros alone. The store repairs such a list when it loads.
        for zeros in ["0", "00", "0000"] {
            XCTAssertNil(LexoRank.strictlyBetween(nil, zeros))
            XCTAssertFalse(LexoRank.before(zeros).isEmpty)
            XCTAssertGreaterThan(LexoRank.after(zeros), zeros)
        }
    }

    func testAChainOfRanksBeforeOrAfterNeverTurnsBack() {
        var low = LexoRank.initial, high = LexoRank.initial
        for step in 0 ..< 2000 {
            let below = LexoRank.before(low), above = LexoRank.after(high)
            guard below < low, above > high else { return XCTFail("step \(step): \(below) before \(low), \(above) after \(high)") }
            low = below
            high = above
        }
        XCTAssertLessThanOrEqual(low.count, 2000 / 30 + 2, "a digit more every 30 steps down")
        XCTAssertLessThanOrEqual(high.count, 2000 / 31 + 2, "a digit more every 31 steps up")
    }

    func testBoundsInTheWrongOrderOrWithOtherCharactersNeverTrap() {
        XCTAssertNil(LexoRank.strictlyBetween("b", "a"))
        XCTAssertNil(LexoRank.strictlyBetween("a", "a"))
        XCTAssertNil(LexoRank.strictlyBetween("a", "é"))
        XCTAssertNil(LexoRank.strictlyBetween("a b", "c"))
        XCTAssertEqual(LexoRank.between("b", "a"), "c", "the rank right after the left bound, as before")
        XCTAssertEqual(LexoRank.between("a", "a"), "b")
        XCTAssertGreaterThan(LexoRank.after("é"), "é")
        XCTAssertFalse(LexoRank.before(" ").isEmpty)
        let long = String(repeating: "z", count: 20_000)
        XCTAssertEqual(LexoRank.after(long).count, 20_001, "any length, no recursion")
        XCTAssertEqual(LexoRank.strictlyBetween(long, nil)?.count, 20_001)
        XCTAssertNotNil(LexoRank.strictlyBetween("a" + long, "b"))
        XCTAssertNotNil(LexoRank.strictlyBetween(String(repeating: "0", count: 20_000) + "1", "1"))
    }

    // MARK: - Any pair

    private func randomRank(_ random: inout Seeded) -> String {
        let edges = Array("0001yzzU")
        return String((0 ..< Int.random(in: 1 ... 6, using: &random)).map { _ in
            Int.random(in: 0 ..< 3, using: &random) == 0 ? edges.randomElement(using: &random)! : Self.digits.randomElement(using: &random)!
        })
    }

    func testAnyTwoRanksGetARankStrictlyBetween() {
        var random = Seeded(state: 0xDA21)
        var answered = 0, none = 0
        for _ in 0 ..< 60_000 {
            var left = randomRank(&random), right = randomRank(&random)
            // One in four: bounds that share a start, differ only in length, or are neighbours.
            switch Int.random(in: 0 ..< 12, using: &random) {
            case 0: right = left + String(repeating: "0", count: Int.random(in: 0 ... 3, using: &random)) + String(Self.digits[Int.random(in: 0 ... 2, using: &random)])
            case 1: right = left + randomRank(&random)
            case 2:
                let last = Self.digits.firstIndex(of: left.last!)!
                if last < 61 { right = left.dropLast() + String(Self.digits[last + 1]) + (Bool.random(using: &random) ? "" : "0") }
            default: break
            }
            guard left != right else { continue }
            if right < left { swap(&left, &right) }
            assertBetween(left, right)
            if LexoRank.strictlyBetween(left, right) == nil { none += 1 } else { answered += 1 }
        }
        XCTAssertGreaterThan(answered, 50_000)
        XCTAssertGreaterThan(none, 100, "the pairs with no room were among them")
    }

    /// A list built by nothing but `between`, at any place, stays in order,
    /// with no rank twice and none that blocks the next.
    func testAListBuiltByBetweenStaysInOrder() {
        var random = Seeded(state: 99)
        for round in 0 ..< 40 {
            var ranks: [String] = []
            for _ in 0 ..< 400 {
                // Mostly at one end or right below one row: the places a sidebar grows.
                let pick = Int.random(in: 0 ..< 10, using: &random)
                let index = ranks.isEmpty ? 0 : pick < 3 ? 0 : pick < 5 ? ranks.count : pick < 8 ? min(1, ranks.count) : Int.random(in: 0 ... ranks.count, using: &random)
                let left = index > 0 ? ranks[index - 1] : nil, right = index < ranks.count ? ranks[index] : nil
                guard let rank = LexoRank.strictlyBetween(left, right) else {
                    return XCTFail("round \(round): nothing between \(left ?? "the start") and \(right ?? "the end")")
                }
                ranks.insert(rank, at: index)
            }
            XCTAssertEqual(ranks, ranks.sorted(), "round \(round)")
            XCTAssertEqual(Set(ranks).count, ranks.count, "round \(round)")
            XCTAssertTrue(LexoRank.isOrdered(ranks), "round \(round)")
        }
    }

    func testRanksGrowByAtMostADigitForEachHalving() {
        // Always between the same row and the last answer: the gap halves each time.
        var right = "d"
        for _ in 0 ..< 300 {
            guard let next = LexoRank.strictlyBetween("c", right) else { return XCTFail("no rank between c and \(right)") }
            XCTAssertLessThanOrEqual(next.count, right.count + 1)
            right = next
        }
        XCTAssertLessThanOrEqual(right.count, 300 / 5 + 2, "62 ranks to a digit: about five halvings each")
        var left = "c"
        for _ in 0 ..< 300 {
            guard let next = LexoRank.strictlyBetween(left, "d") else { return XCTFail("no rank between \(left) and d") }
            XCTAssertLessThanOrEqual(next.count, left.count + 1)
            left = next
        }
        XCTAssertLessThanOrEqual(left.count, 300 / 5 + 2)
    }

    // MARK: - Lists that already hold a tie

    func testRepairKeepsTheOrderShownAndChangesOnlyTheRowsInTheWay() {
        XCTAssertEqual(LexoRank.repaired(["c", "d", "e"]), ["c", "d", "e"], "nothing to do")
        XCTAssertEqual(LexoRank.repaired([]), [])
        // The owner's sequence left T5 and T6 on "cU".
        XCTAssertEqual(LexoRank.repaired(["c", "cU", "cU", "d"]), ["c", "cU", "cj", "d"])
        XCTAssertEqual(LexoRank.repaired(["c", "cU", "cU", "cU", "d"]), ["c", "cU", "cj", "cr", "d"])
        // 31 new tabs and more: "0" on top, then every later tab on "00".
        XCTAssertEqual(LexoRank.repaired(["0", "00", "00", "5"]), ["2", "3", "4", "5"])
        XCTAssertEqual(LexoRank.repaired(["0", "5"]), ["2", "5"], "a rank nothing sorts before makes room")
        // "a0" right after "a" leaves no room between them.
        XCTAssertEqual(LexoRank.repaired(["a", "a0", "b"]), ["a", "aU", "b"])
        // Empty ranks and other characters are replaced; rows out of order move the fewest ranks.
        XCTAssertEqual(LexoRank.repaired(["", "é", "U", "U"]), ["F", "M", "U", "V"])
        XCTAssertEqual(LexoRank.repaired(["b", "c", "a", "d"]), ["b", "c", "cU", "d"])
        XCTAssertEqual(LexoRank.repaired(["U", "U", "U"]), ["U", "V", "W"])
    }

    func testRepairLeavesAnyListInOrderOnceAndForAll() {
        var random = Seeded(state: 0xBAD)
        for _ in 0 ..< 3000 {
            let count = Int.random(in: 0 ... 9, using: &random)
            var ranks = (0 ..< count).map { _ in randomRank(&random) }
            // Ties, empties, zeros alone and other characters, as old builds and other devices could leave.
            for index in ranks.indices {
                switch Int.random(in: 0 ..< 8, using: &random) {
                case 0 where index > 0: ranks[index] = ranks[index - 1]
                case 1: ranks[index] = ""
                case 2: ranks[index] = String(repeating: "0", count: Int.random(in: 1 ... 3, using: &random))
                case 3 where index > 0: ranks[index] = ranks[index - 1] + "0"
                case 4: ranks[index] = "é" + ranks[index]
                default: break
                }
            }
            if Bool.random(using: &random) { ranks.sort() }
            for synced in [false, true] {
                let repaired = LexoRank.repaired(ranks, syncedRows: synced ? { _ in true } : nil)
                XCTAssertEqual(repaired.count, ranks.count)
                XCTAssertTrue(LexoRank.isOrdered(repaired), "\(ranks) gave \(repaired)")
                XCTAssertEqual(repaired, repaired.sorted(), "\(ranks) gave \(repaired)")
                XCTAssertEqual(Set(repaired).count, repaired.count)
                XCTAssertEqual(LexoRank.repaired(repaired), repaired, "a second pass changes nothing")
                XCTAssertNotNil(LexoRank.strictlyBetween(nil, repaired.first), "room above the first row")
                for (left, right) in zip(repaired, repaired.dropFirst()) {
                    XCTAssertNotNil(LexoRank.strictlyBetween(left, right), "room between \(left) and \(right)")
                }
                if LexoRank.isOrdered(ranks) { XCTAssertEqual(repaired, ranks, "a list in order is left alone") }
            }
        }
    }

    func testAListSyncWritesTakesTheRanksSyncAlreadyUploaded() {
        let tied = ["c", "cU", "cU", "d", "d", "e"]
        XCTAssertEqual(LexoRank.repaired(tied, syncedRows: { _ in true }), SyncRanks.normalized(tied))
        // Row 2 is an easel, which sync leaves out: the rows it writes get what it uploads for them.
        let repaired = LexoRank.repaired(tied, syncedRows: { $0 != 2 })
        XCTAssertEqual([0, 1, 3, 4, 5].map { repaired[$0] }, SyncRanks.normalized(["c", "cU", "d", "d", "e"]))
        XCTAssertTrue(LexoRank.isOrdered(repaired))
    }

    // MARK: - The last resort: an even re-rank, and its line

    private func readingRankLines(_ body: () -> Void) -> [String] {
        var lines: [String] = []
        let sink = SidebarRankLog.sink
        SidebarRankLog.sink = { lines.append($0) }
        defer { SidebarRankLog.sink = sink }
        body()
        return lines
    }

    /// All a line may hold: the fixed words, one kind of list and one number.
    private func assertNamesOnlyKindAndCount(_ line: String, file: StaticString = #filePath, line number: UInt = #line) {
        let kinds = (SidebarRankLog.List.allCases.map(\.rawValue) + ["unnamed"]).joined(separator: "|")
        XCTAssertNotNil(line.range(of: "^no gap fits: (\(kinds)) list of [0-9]+ rows re-ranked evenly$", options: .regularExpression),
                        "\"\(line)\" says more than the kind of list and the row count", file: file, line: number)
    }

    /// No gap is ever missing between kept ranks, so the even re-rank is
    /// reached here the only way it can be: a gap finder that finds none.
    func testAnEvenReRankWritesOneLineWithTheKindOfListAndTheRowCountOnly() {
        func tab(_ title: String, _ address: String, _ rank: String) -> Tab {
            Tab(kind: .pinned, title: title, url: URL(string: address)!, sortRank: rank)
        }
        let inside = [tab("Payslip March", "https://payroll.example/slip?employee=4411", "0"), tab("Clinic results", "https://clinic.example/r/77", "4")]
        let folder = SidebarFolder(title: "Private papers", children: inside.map { .tab($0) }, sortRank: "5")
        // "0" first: nothing sorts before it, so each list needs a new rank for its first row.
        let rows: [SidebarEntry] = [.tab(tab("Secret Bank", "https://bank.example/account?id=12345", "0")), .folder(folder),
                                    .tab(tab("Mail", "https://mail.example/u/someone@example.com", "9"))]
        let store = SidebarStore()
        let noGap: LexoRank.Gap = { _, _ in nil }

        var repaired: [SidebarEntry] = []
        let lines = readingRankLines { repaired = store.repairRanks(of: rows, synced: true, list: .pinned, gap: noGap) }
        XCTAssertEqual(lines, ["no gap fits: pinned list of 3 rows re-ranked evenly", "no gap fits: folder list of 2 rows re-ranked evenly"],
                       "one line for each list re-ranked, with its kind and its row count")
        XCTAssertEqual(repaired.map(\.id), rows.map(\.id), "the rows keep their order")
        XCTAssertEqual(repaired.map(store.rank(of:)), LexoRank.initialSequence(count: 3))
        guard case .folder(let repairedFolder) = repaired[1] else { return XCTFail("the folder") }
        XCTAssertEqual(repairedFolder.children.map(\.id), inside.map(\.id))
        XCTAssertEqual(repairedFolder.children.map(store.rank(of:)), LexoRank.initialSequence(count: 2))

        // Nothing of the rows is in a line: no title, address, id or rank.
        let named = ["Secret", "Bank", "Payslip", "March", "Clinic", "results", "Private", "papers", "Mail", "https", "example", "bank", "payroll",
                     "clinic", "mail", "account", "12345", "4411", "77", "someone", "@", "/", "?"]
            + rows.map(\.id.uuidString) + inside.map(\.id.uuidString) + [folder.id.uuidString]
            + (rows.map(\.id.uuidString) + inside.map(\.id.uuidString)).map { String($0.prefix(8)) }
        for line in lines {
            assertNamesOnlyKindAndCount(line)
            for word in named {
                XCTAssertNil(line.range(of: word, options: .caseInsensitive), "\"\(word)\" in \"\(line)\"")
            }
        }

        // The lists sync writes whole, and Today.
        let favorites = [tab("Secret Bank", "https://bank.example/account?id=12345", "0"), tab("Mail", "https://mail.example/", "9")]
        var spaces = [Space(name: "Tax office", sortRank: "0"), Space(name: "Family", sortRank: "9")]
        spaces[0].iconName = "lock.fill"
        let other = readingRankLines {
            XCTAssertEqual(SidebarStore.repairRanks(of: favorites, list: .favorites, gap: noGap).map(\.sortRank), LexoRank.initialSequence(count: 2))
            XCTAssertEqual(SidebarStore.repairRanks(of: spaces, list: .spaces, gap: noGap).map(\.sortRank), LexoRank.initialSequence(count: 2))
            _ = store.repairRanks(of: [rows[0], rows[2]], synced: false, list: .today, gap: noGap)
        }
        XCTAssertEqual(other, ["no gap fits: favorites list of 2 rows re-ranked evenly", "no gap fits: spaces list of 2 rows re-ranked evenly",
                               "no gap fits: today list of 2 rows re-ranked evenly"])
        other.forEach { assertNamesOnlyKindAndCount($0) }
        for kind in SidebarRankLog.List.allCases { assertNamesOnlyKindAndCount(SidebarRankLog.line(kind, rows: 12)) }
        assertNamesOnlyKindAndCount(SidebarRankLog.line(nil, rows: 0))
    }

    func testARepairThatFindsItsGapsWritesNoLine() {
        // The same rows with the real gap finder: the first row of each list gets a rank, and nothing is logged.
        let rows: [SidebarEntry] = ["0", "5", "9"].map { .tab(Tab(kind: .pinned, title: "T\($0)", url: URL(string: "https://example.com/\($0)")!, sortRank: $0)) }
        let store = SidebarStore()
        var lines = readingRankLines {
            XCTAssertEqual(store.repairRanks(of: rows, synced: true, list: .pinned).map(store.rank(of:)), ["2", "5", "9"])
        }
        XCTAssertEqual(lines, [])
        // A whole sidebar of ties, and thousands of lists of every kind of fault.
        lines = readingRankLines {
            _ = load(tied().snapshot)
            var random = Seeded(state: 0x106)
            for _ in 0 ..< 2000 {
                var ranks = (0 ..< Int.random(in: 0 ... 8, using: &random)).map { _ in randomRank(&random) }
                for index in ranks.indices where Int.random(in: 0 ..< 3, using: &random) == 0 {
                    ranks[index] = ["", "0", "00", index > 0 ? ranks[index - 1] : "U", index > 0 ? ranks[index - 1] + "0" : "é"].randomElement(using: &random)!
                }
                _ = LexoRank.repaired(ranks, list: .today)
                _ = LexoRank.repaired(ranks, syncedRows: { _ in true }, list: .pinned)
            }
        }
        XCTAssertEqual(lines, [], "the even re-rank is not reached by any list")
    }

    // MARK: - Rows with one rank

    func testRowsWithOneRankKeepTheOrderTheyWereSavedIn() {
        func tab(_ title: String, _ rank: String) -> Tab { Tab(kind: .today, title: title, url: URL(string: "https://example.com/\(title)")!, sortRank: rank) }
        let rows = [tab("A", "U"), tab("B", "T"), tab("C", "U"), tab("D", "U"), tab("E", "A"), tab("F", "T")]
        XCTAssertEqual(RankedSortable.sortedTabs(rows).map(\.title), ["E", "B", "F", "A", "C", "D"])
        XCTAssertEqual(RankedSortable.sortedEntries(rows.map { .tab($0) }).map(\.id), RankedSortable.sortedTabs(rows).map(\.id))
        // Hundreds of rows on two ranks: the order within each rank is the order given.
        let many = (0 ..< 600).map { tab("\($0)", $0 % 2 == 0 ? "U" : "T") }
        let sorted = RankedSortable.sortedTabs(many).map { Int($0.title)! }
        XCTAssertEqual(sorted, Array(stride(from: 1, to: 600, by: 2)) + Array(stride(from: 0, to: 600, by: 2)))
    }

    // MARK: - A saved sidebar with ties

    /// Pinned: P1, a folder holding F1…F3, P2, P3. Today: T1…T4. Favorites: A, B, C.
    private struct Saved {
        var snapshot: SidebarSnapshot
        let pinned: [UUID], inFolder: [UUID], today: [UUID], favorites: [UUID], folder: UUID
        var space: Space.ID { snapshot.spaces[0].id }
    }

    private func saved() -> Saved {
        let store = SidebarStore(spaces: [Space(name: "Personal", sortRank: "a")])
        func url(_ name: String) -> URL { URL(string: "https://example.com/\(name)")! }
        let favorites = ["A", "B", "C"].map { store.addTab(kind: .favorite, title: $0, url: url($0)).id }
        let p1 = store.addTab(kind: .pinned, title: "P1", url: url("P1")).id
        let inFolder = ["F1", "F2", "F3"].map { store.addTab(kind: .pinned, title: $0, url: url($0)).id }
        let folder = store.createFolder(title: "Work", containing: inFolder)!.id
        let rest = ["P2", "P3"].map { store.addTab(kind: .pinned, title: $0, url: url($0)).id }
        let today = ["T1", "T2", "T3", "T4"].map { store.appendTodayTab(title: $0, url: url($0)).id }
        return Saved(snapshot: store.makeSnapshot(), pinned: [p1, folder] + rest, inFolder: inFolder, today: today, favorites: favorites, folder: folder)
    }

    /// The ranks builds up to 1807 could leave: ties everywhere, in the order the rows are shown.
    private func tied() -> Saved {
        var saved = saved()
        func rank(_ ids: [UUID], _ ranks: [String]) {
            for (id, rank) in zip(ids, ranks) {
                if saved.snapshot.tabsByID[id] != nil { saved.snapshot.tabsByID[id]?.sortRank = rank } else { saved.snapshot.foldersByID[id]?.sortRank = rank }
            }
        }
        rank(saved.favorites, ["U", "U", "V"])
        rank(saved.pinned, ["c", "cU", "cU", "d"])
        rank(saved.inFolder, ["TU", "TU", "TU"])
        rank(saved.today, ["0", "00", "00", "c"])
        return saved
    }

    private func load(_ snapshot: SidebarSnapshot) -> SidebarStore {
        let store = SidebarStore()
        store.applySnapshot(snapshot)
        return store
    }

    func testASavedSidebarWithTiesLoadsInTheOrderItWasShownWithRanksOfItsOwn() {
        let saved = tied()
        let store = load(saved.snapshot)
        let content = store.content(for: saved.space)
        XCTAssertEqual(content.pinned.map(\.id), saved.pinned, "the order saved, which is the order it was shown in")
        XCTAssertEqual(store.folder(withID: saved.folder)?.children.map(\.id), saved.inFolder)
        XCTAssertEqual(content.today.map(\.id), saved.today)
        XCTAssertEqual(store.favorites.map(\.id), saved.favorites)

        // Only the rows in the way changed: the later row of each tie, and the rank nothing sorts before.
        XCTAssertEqual(content.pinned.map(store.rank(of:)), ["c", "cU", "cUU", "d"])
        XCTAssertEqual(store.folder(withID: saved.folder)?.children.map(store.rank(of:)), ["TU", "TUU", "TUUU"])
        XCTAssertEqual(store.favorites.map(\.sortRank), ["U", "UU", "V"])
        // Today is this Mac's alone. "0", "00", "00" make room; the row that was in order keeps its rank.
        XCTAssertEqual(content.today.map(store.rank(of:)), ["J", "S", "X", "c"])

        // A second load, and another Mac loading the same file, change nothing more.
        let again = load(store.makeSnapshot())
        XCTAssertEqual(again.makeSnapshot().tabsByID.mapValues(\.sortRank), store.makeSnapshot().tabsByID.mapValues(\.sortRank))
        let other = load(saved.snapshot)
        XCTAssertEqual(other.makeSnapshot().tabsByID.mapValues(\.sortRank), store.makeSnapshot().tabsByID.mapValues(\.sortRank))
        XCTAssertEqual(other.content(for: saved.space), content)
    }

    func testADropBetweenTwoRowsThatSharedARankLandsBetweenThem() {
        let saved = tied()
        let store = load(saved.snapshot)
        // P3 between the folder and P2, which shared "cU".
        XCTAssertEqual(store.moveEntries([saved.pinned[3]], to: .beside(saved.pinned[1], after: true)), [saved.pinned[3]])
        XCTAssertEqual(store.content(for: saved.space).pinned.map(\.id), [saved.pinned[0], saved.pinned[1], saved.pinned[3], saved.pinned[2]])
        // T4 between T2 and T3, which shared "00"; then a new tab above T1, which had "0".
        XCTAssertEqual(store.moveEntries([saved.today[3]], to: .beside(saved.today[1], after: true)), [saved.today[3]])
        XCTAssertEqual(store.content(for: saved.space).today.map(\.id), [saved.today[0], saved.today[1], saved.today[3], saved.today[2]])
        let new = store.addTab(kind: .today, title: "New", url: URL(string: "https://example.com/new")!, in: saved.space)
        XCTAssertEqual(store.content(for: saved.space).today.first?.id, new.id)
        // F1 between F2 and F3, in the folder.
        XCTAssertEqual(store.moveEntries([saved.inFolder[0]], to: .beside(saved.inFolder[1], after: true)), [saved.inFolder[0]])
        XCTAssertEqual(store.folder(withID: saved.folder)?.children.map(\.id), [saved.inFolder[1], saved.inFolder[0], saved.inFolder[2]])
    }

    func testLoadingTiesUploadsNothingSyncHadNotUploaded() {
        // Sync writes a list with its ties re-ranked. The store now holds those same ranks,
        // so what it would upload after the load is what it uploaded before.
        let saved = tied()
        let before = SidebarSyncProjection.extract(saved.snapshot)
        let after = SidebarSyncProjection.extract(load(saved.snapshot).makeSnapshot())
        XCTAssertEqual(after, before)
        let item = { (id: UUID) in SyncRecordKind.item.recordName(for: id) }
        XCTAssertEqual((saved.pinned + [saved.inFolder[1], saved.inFolder[2]]).map { before[item($0)]?.values["sortRank"] },
                       ["c", "cU", "cUU", "d", "TUU", "TUUU"].map { SyncValue.string($0) }, "the ties went up re-ranked")
        XCTAssertNil(before[item(saved.today[0])], "Today is not synced")
    }

    func testASidebarInOrderLoadsWithEveryRankAsSaved() {
        let saved = saved()
        let store = load(saved.snapshot)
        XCTAssertEqual(store.makeSnapshot().tabsByID.mapValues(\.sortRank), saved.snapshot.tabsByID.mapValues(\.sortRank))
        XCTAssertEqual(store.makeSnapshot().foldersByID.mapValues(\.sortRank), saved.snapshot.foldersByID.mapValues(\.sortRank))
        XCTAssertEqual(store.spaces.map(\.sortRank), saved.snapshot.spaces.map(\.sortRank))
    }

    func testSpacesThatShareARankKeepTheirOrderAndCanBeMoved() {
        var saved = saved()
        var second = Space(name: "Work", sortRank: "a"), third = Space(name: "Play", sortRank: "a")
        second.profileID = saved.snapshot.spaces[0].profileID
        third.profileID = saved.snapshot.spaces[0].profileID
        saved.snapshot.spaces += [second, third]
        let store = load(saved.snapshot)
        XCTAssertEqual(store.spaces.map(\.name), ["Personal", "Work", "Play"])
        XCTAssertEqual(store.spaces.map(\.sortRank), SyncRanks.normalized(["a", "a", "a"]), "the ranks sync uploads for them")
        XCTAssertTrue(store.moveSpace(third.id, toIndex: 1))
        XCTAssertEqual(store.spaces(in: store.activeProfileID).map(\.name), ["Personal", "Play", "Work"])
    }
}

// MARK: - Two Macs

/// Two Macs that each put a row in the same gap give both rows the same
/// rank; that tie must come out in one order on both, and stay there.
@MainActor
final class LexoRankTwoMacTests: XCTestCase {

    @MainActor
    private final class Mac {
        let store = SidebarStore(mutationJournal: SidebarMutationJournal(deviceID: UUID()))
        let coordinator: SidebarSyncCoordinator
        private let clock: () -> Date

        init(_ name: String, server: InMemorySyncServer, clock: @escaping () -> Date) {
            self.clock = clock
            coordinator = SidebarSyncCoordinator(transport: server.transport(account: "alice"), stateStore: InMemorySyncStateStore(),
                                                 deviceID: name, now: clock)
            store.now = clock
            coordinator.host = store
            coordinator.setEnabled(true)
        }

        func pinned(_ space: Space.ID) -> [String] {
            store.content(for: space).pinned.compactMap { if case .tab(let tab) = $0 { tab.title } else { nil } }
        }

        func ranks(_ space: Space.ID) -> [String] { store.content(for: space).pinned.map(store.rank(of:)) }
    }

    func testTwoMacsThatFillTheSameGapEndInOneOrderWithRanksOfTheirOwn() async {
        let server = InMemorySyncServer()
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        let clock: () -> Date = { time }
        func sync(_ mac: Mac) async -> SyncCycleOutcome {
            time = time.addingTimeInterval(1)
            let outcome = await mac.coordinator.sync()
            time = time.addingTimeInterval(1)
            return outcome
        }
        func url(_ name: String) -> URL { URL(string: "https://example.com/\(name)")! }

        let a = Mac("A", server: server, clock: clock)
        let space = a.store.spaces[0].id
        let top = a.store.addTab(kind: .pinned, title: "Top", url: url("top"), in: space)
        _ = a.store.addTab(kind: .pinned, title: "Bottom", url: url("bottom"), in: space)
        _ = await sync(a)
        let b = Mac("B", server: server, clock: clock)
        _ = await sync(b)
        XCTAssertEqual(b.pinned(space), ["Top", "Bottom"])

        // Offline, each Mac puts a new row right below Top: the same gap, so the same rank.
        for (mac, title) in [(a, "From A"), (b, "From B")] {
            let tab = mac.store.addTab(kind: .pinned, title: title, url: url(title), in: space)
            XCTAssertTrue(mac.store.moveItem(tab.id, relativeTo: top.id, after: true))
            mac.coordinator.captureLocalChanges()
        }
        XCTAssertEqual(a.ranks(space)[1], b.ranks(space)[1], "both chose the middle of one gap")

        for _ in 0 ..< 3 {
            _ = await sync(a)
            _ = await sync(b)
        }
        XCTAssertEqual(a.pinned(space).count, 4)
        XCTAssertEqual(a.pinned(space), b.pinned(space), "one order on both Macs")
        XCTAssertEqual(a.ranks(space), b.ranks(space))
        XCTAssertEqual(Set(a.ranks(space)).count, 4, "and no rank twice")
        XCTAssertTrue(LexoRank.isOrdered(a.ranks(space)))
        XCTAssertEqual(SidebarSyncProjection.extract(a.store.makeSnapshot()), SidebarSyncProjection.extract(b.store.makeSnapshot()))
        let quietA = await sync(a), quietB = await sync(b)
        XCTAssertEqual(quietA.pushed + quietB.pushed, 0, "nothing left to upload")

        // A row dropped between the two that tied lands between them, on both.
        let bottom = a.store.content(for: space).pinned.last!.id
        let second = a.store.content(for: space).pinned[1].id
        XCTAssertTrue(a.store.moveItem(bottom, relativeTo: second, after: true))
        a.coordinator.captureLocalChanges()
        _ = await sync(a)
        _ = await sync(b)
        XCTAssertEqual(a.pinned(space)[2], "Bottom")
        XCTAssertEqual(b.pinned(space), a.pinned(space))
    }
}
