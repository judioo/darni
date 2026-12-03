import Foundation

/// Fractional string indexing for zero-rewrite sidebar ordering (sync design §5.2).
public enum LexoRank: Equatable, Sendable {
    private static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    private static let minDigit = digits[0]
    /// Rebalance when rank strings exceed this length or keys collide.
    public static let rebalanceLengthThreshold = 48

    /// Midpoint rank for an empty list or seed value.
    public static let initial: String = "U"

    /// Generates `count` evenly spaced ranks, all one width, for migration
    /// from legacy array order and for imports. Any count stays in order
    /// (an import's folder can hold thousands of bookmarks).
    public static func initialSequence(count: Int) -> [String] {
        guard count > 0 else { return [] }
        if count == 1 { return [initial] }
        let base = digits.count
        var width = 1
        var span = base
        while span <= count, width < rebalanceLengthThreshold / 4 {
            width += 1
            span *= base
        }
        let step = Double(span) / Double(count + 1)
        return (1 ... count).map { i in
            var value = min(span - 1, max(1, Int((Double(i) * step).rounded())))
            var chars = [Character](repeating: minDigit, count: width)
            for position in stride(from: width - 1, through: 0, by: -1) {
                chars[position] = digits[value % base]
                value /= base
            }
            return String(chars)
        }
    }

    /// Rank strictly after `rank`, or the first rank when `rank` is nil. One
    /// step up, so a list that grows at its end gains a digit every 31 rows.
    public static func after(_ rank: String?) -> String {
        guard let rank, !rank.isEmpty else { return initial }
        // Not our digits (a record from elsewhere): a longer rank sorts after it.
        guard let values = values(rank) else { return rank + initial }
        return string(step(after: values))
    }

    /// Rank strictly before `rank`, or the first rank when `rank` is nil. One
    /// step down. Nothing sorts before a rank of zeros alone: the store repairs
    /// such a list when it loads (`repaired`), so this is not reached from it,
    /// and the answer is then the rank right after.
    public static func before(_ rank: String?) -> String {
        guard let rank, !rank.isEmpty else { return initial }
        return strictlyBetween(nil, rank) ?? after(rank)
    }

    /// Rank strictly between `left` and `right` (exclusive). Either bound may be nil (open end).
    /// Bounds that leave no room (a tie, the wrong order, `right` being `left`
    /// and zeros) never trap: the answer is then the rank right after `left`.
    public static func between(_ left: String?, _ right: String?) -> String {
        strictlyBetween(left, right) ?? (left.map { after($0) } ?? before(right))
    }

    /// A rank `r` with `left < r < right` in String order, the order every
    /// list is sorted by; nil when there is none. A nil or empty bound is an
    /// open end. The result is at most one digit longer than the longer bound,
    /// and never ends in "0" or is `right` without its closing zeros, so there
    /// is always room on both sides of it for the next one.
    ///
    /// There is none when `left` is not below `right`, when `right` is `left`
    /// followed only by zeros ("a" and "a0": "0" is the lowest digit), when
    /// `right` is zeros alone and `left` is open, or when a bound holds a
    /// character that is not a rank digit.
    public static func strictlyBetween(_ left: String?, _ right: String?) -> String? {
        let left = left.flatMap { $0.isEmpty ? nil : $0 }
        let right = right.flatMap { $0.isEmpty ? nil : $0 }
        switch (left, right) {
        case (nil, nil):
            return initial
        case (let left?, nil):
            return values(left).map { string(step(after: $0)) }
        case (nil, let right?):
            return values(right).flatMap(step(before:)).map(string)
        case (let left?, let right?):
            guard let low = values(left), let high = values(right) else { return nil }
            return midpoint(low, high).map(string)
        }
    }

    // MARK: - Lists

    /// Whether `ranks`, in the order their rows are shown, can stay as they
    /// are: every one is made of rank digits, sorts after the one before it,
    /// and leaves room before the first row and between each two neighbours.
    public static func isOrdered(_ ranks: [String]) -> Bool {
        var previous: [Int] = []
        for rank in ranks {
            guard let values = values(rank), hasRoom(previous, values) else { return false }
            previous = values
        }
        return true
    }

    /// `ranks`, in the order their rows are shown, with as few as possible
    /// replaced so that `isOrdered` holds: the order shown becomes the order
    /// of the ranks. Builds up to 1807 could give two rows one rank
    /// (`between` returned its left bound) or a rank nothing sorts before
    /// ("0", from `before`); such rows were shown in the order they were
    /// saved in, and keep it.
    ///
    /// `syncedRows`: for a list sync writes, which of its rows sync writes
    /// (not an easel). Sync already uploads such a list with its ties
    /// re-ranked (`SyncRanks.normalized`), so those rows take the ranks it
    /// uploaded first, and loading the list uploads nothing new for them.
    ///
    /// `list`: the kind of list, for the one line written if no gap fits and
    /// the whole list is re-ranked evenly (`SidebarRankLog`).
    public static func repaired(_ ranks: [String], syncedRows isSynced: ((Int) -> Bool)? = nil,
                                list: SidebarRankLog.List? = nil) -> [String] {
        repaired(ranks, syncedRows: isSynced, list: list, gap: nil)
    }

    /// The digits strictly between two ranks' digits, or nil when none fit.
    typealias Gap = ([Int], [Int]) -> [Int]?

    /// `gap`: nil for `midpoint`. Kept neighbours always have room, so
    /// `midpoint` always answers and the even re-rank is not reached; a test
    /// passes a `gap` that finds none, the only way to reach it.
    static func repaired(_ ranks: [String], syncedRows isSynced: ((Int) -> Bool)?, list: SidebarRankLog.List?, gap: Gap?) -> [String] {
        let gap = gap ?? midpoint
        if isOrdered(ranks) { return ranks }
        var ranks = ranks
        if let isSynced {
            let synced = ranks.indices.filter(isSynced)
            for (index, rank) in zip(synced, SyncRanks.normalized(synced.map { ranks[$0] })) { ranks[index] = rank }
            if isOrdered(ranks) { return ranks }
        }
        // Keep the longest run of ranks that are in order with room between them; a rank of
        // zeros alone or with other characters is never kept. The rest go between their kept neighbours.
        let values = ranks.map { rank in Self.values(rank).flatMap { $0.contains { $0 != 0 } ? $0 : nil } }
        let kept = longestOrderedRun(values)
        var result = values
        var index = 0
        while index < values.count {
            if kept.contains(index) {
                index += 1
                continue
            }
            var end = index
            while end < values.count, !kept.contains(end) { end += 1 }
            var current: [Int] = index > 0 ? result[index - 1] ?? [] : []
            let upper: [Int]? = end < values.count ? values[end] : nil
            for slot in index ..< end {
                let next: [Int]?
                if let upper {
                    next = gap(current, upper)
                } else {
                    next = current.isEmpty ? [middle] : step(after: current)
                }
                // No gap fits (not reached: kept neighbours have room): a fresh even spread, and a line to say so.
                guard let next else {
                    SidebarRankLog.respread(list, rows: ranks.count)
                    return initialSequence(count: ranks.count)
                }
                result[slot] = next
                current = next
            }
            index = end
        }
        return result.map { string($0 ?? [middle]) }
    }

    /// Indices of one longest run of usable ranks, each with room after the
    /// one before (the earliest such run, so every Mac keeps the same rows).
    private static func longestOrderedRun(_ values: [[Int]?]) -> Set<Int> {
        let count = values.count
        var length = [Int](repeating: 0, count: count)
        var previous = [Int](repeating: -1, count: count)
        for i in 0 ..< count {
            guard let value = values[i] else { continue }
            length[i] = 1
            for j in 0 ..< i where length[j] + 1 > length[i] {
                guard let earlier = values[j], hasRoom(earlier, value) else { continue }
                length[i] = length[j] + 1
                previous[i] = j
            }
        }
        guard let best = length.indices.max(by: { length[$0] < length[$1] || (length[$0] == length[$1] && $0 > $1) }),
              length[best] > 0 else { return [] }
        var result = Set<Int>()
        var cursor = best
        while cursor >= 0 {
            result.insert(cursor)
            cursor = previous[cursor]
        }
        return result
    }

    public static func needsRebalance(_ ranks: [String]) -> Bool {
        let sorted = ranks.filter { !$0.isEmpty }
        guard !sorted.isEmpty else { return false }
        if Set(sorted).count != sorted.count { return true }
        return sorted.contains { $0.count >= rebalanceLengthThreshold }
    }

    /// Re-spreads ranks evenly; preserves relative order of input ids by rank sort.
    public static func rebalance(_ ranks: [String]) -> [String] {
        let ordered = ranks.sorted()
        return initialSequence(count: ordered.count)
    }

    // MARK: - Digits

    private static let valueOfDigit = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($0.element, $0.offset) })
    private static let top = digits.count - 1
    /// "U", the digit `initial` is.
    private static let middle = 30

    /// A rank's digits as numbers; nil when a character is not a rank digit.
    private static func values(_ rank: String) -> [Int]? {
        var values: [Int] = []
        values.reserveCapacity(rank.utf8.count)
        for character in rank {
            guard let value = valueOfDigit[character] else { return nil }
            values.append(value)
        }
        return values
    }

    private static func string(_ values: [Int]) -> String {
        String(values.map { digits[$0] })
    }

    /// Whether a rank fits strictly between: `low` sorts before `high`, and
    /// `high` is not `low` followed only by zeros. An empty `low` is the open
    /// start, which a rank of zeros alone leaves no room after.
    private static func hasRoom(_ low: [Int], _ high: [Int]) -> Bool {
        guard low.lexicographicallyPrecedes(high) else { return false }
        return !(high.starts(with: low) && high[low.count...].allSatisfy { $0 == 0 })
    }

    /// One step up: the last digit raised, or a digit added after a last "z".
    /// No carry, so the result never ends in "0".
    private static func step(after values: [Int]) -> [Int] {
        var values = values
        if let last = values.last, last < top {
            values[values.count - 1] = last + 1
        } else {
            values.append(middle)
        }
        return values
    }

    /// One step down, below the rank without its closing zeros; nil for zeros
    /// alone. A last "1" becomes "0U", never a closing "0".
    private static func step(before values: [Int]) -> [Int]? {
        var values = values
        while values.last == 0 { values.removeLast() }
        guard let last = values.last else { return nil }
        if last > 1 {
            values[values.count - 1] = last - 1
        } else {
            values[values.count - 1] = 0
            values.append(middle)
        }
        return values
    }

    /// Digits strictly between `low` and `high`; nil when `hasRoom` is false.
    /// A loop, not recursion: a synced rank can be any length (RC-0.1.0-602 T-03).
    private static func midpoint(_ low: [Int], _ high: [Int]) -> [Int]? {
        guard hasRoom(low, high) else { return nil }
        // The digits both start with, reading `low` as if zeros followed it.
        var shared = 0
        while shared < high.count, (shared < low.count ? low[shared] : 0) == high[shared] { shared += 1 }
        let below = shared < low.count ? low[shared] : 0
        let above = high[shared]
        var result = Array(high[..<shared])
        if above - below > 1 {
            result.append((below + above) / 2)
        } else if high[(shared + 1)...].contains(where: { $0 != 0 }) {
            // Neighbouring digits, and `high` goes on: `high` cut here is between.
            result.append(above)
        } else {
            // Neighbouring digits and nothing but zeros after: stay on `low`'s digit, above the rest of `low`.
            result.append(below)
            var settled = false
            for digit in low.dropFirst(shared + 1) where !settled {
                if digit < top {
                    result.append(max(digit + 1, (digit + top) / 2))
                    settled = true
                } else {
                    result.append(top)
                }
            }
            if !settled { result.append(middle) }
        }
        return result
    }
}

/// The line written when a whole list is re-ranked evenly, the last resort
/// of `LexoRank.repaired` (security merge review of 2026-12-03: if it ever
/// runs, it must be seen). All it can say is the kind of list and how many
/// rows it has: it is given nothing else, so no title, address, id or rank
/// can be in it.
public enum SidebarRankLog {
    public enum List: String, CaseIterable, Sendable {
        case favorites, spaces, pinned, today, folder
    }

    /// Tests read the lines here.
    nonisolated(unsafe) static var sink: (String) -> Void = { StandardError.write("[ReArc] sidebar ranks: \($0)\n") }

    static func line(_ list: List?, rows: Int) -> String {
        "no gap fits: \(list?.rawValue ?? "unnamed") list of \(rows) rows re-ranked evenly"
    }

    static func respread(_ list: List?, rows: Int) {
        sink(line(list, rows: rows))
    }
}
