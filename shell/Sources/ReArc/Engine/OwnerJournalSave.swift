import CryptoKit
import Foundation

/// The one save of the person's own Darni that the owner-data watch knows by its contents
/// (security ruling 2026-12-07, RC-2026.1207-nightly.md, "the owner-data watch and the owner's
/// 5-minute saves").
///
/// A running Darni of the person's journals a change to its sidebar and saves `sidebar.json`
/// again. When that change changed nothing (an `upsertItem` of a tab that is as it was), the
/// file's data differs in three numbers only:
///
/// - `lastFlushedSequence`
/// - `journalPersistedTail[].sequence`
/// - `journalPersistedTail[].timestamp`
///
/// This type says whether two looks at the file differ in exactly that, and nothing else. It is
/// pure: bytes in, a verdict out. `SelfTestOwnerDataWatch` decides what the verdict means for a
/// run (only beside the person's own Darni, running throughout). The deciding look,
/// `scripts/release/owner-data-watch.py`, has the same rules.
///
/// **How two files are compared.** Each is parsed as JSON. The three fields are taken out, and
/// must be numbers (the sequences whole and not negative). Everything left must be the same
/// data: every key, every value, and the order of every list. One thing is not an order: the
/// sidebar's dictionaries keyed by an id (`dictionaryKeys`) are written as flat lists
/// `[key, value, key, value, …]` in whatever order the dictionary's storage gives, and that
/// order changes from one save to the next with no change to the data (measured on the person's
/// file 2026-12-07: `foldersByID`, `spaceContainers`, `splitsByID`, `topAppsContainersByProfileID`
/// and `tabsByID` all moved between saves seconds apart). Those keys, at the top level only, are
/// compared as what they are: the same keys with the same values. Spaces and line breaks between
/// JSON's tokens are not data and are not compared.
///
/// Of the three fields: no sequence may fall, at least one must rise, and an entry whose
/// sequence rose must carry a time within the run (`slack` seconds either side).
///
/// A look keeps two digests and the three fields' numbers. The file's contents are not kept.
enum OwnerJournalSave {
    static let fileName = "sidebar.json"
    static let lastFlushedKey = "lastFlushedSequence"
    static let tailKey = "journalPersistedTail"
    static let sequenceKey = "sequence"
    static let timestampKey = "timestamp"

    /// The top-level keys `SidebarSnapshot` declares as dictionaries keyed by a UUID. JSONEncoder
    /// writes such a dictionary as a flat list of keys and values, in the dictionary's own order.
    static let dictionaryKeys: Set<String> = [
        "autoArchiveThresholdByProfile", "boostLibrariesByProfileID", "capturesByID", "easelRefsByID", "foldersByID",
        "lastActiveSpaceByProfile", "selectionBySpace", "spaceContainers", "splitsByID", "tabsByID",
        "topAppsContainersByProfileID",
    ]

    /// A file over this size is not parsed: a change to it is then no known save.
    static let sizeLimit = 64 * 1024 * 1024
    /// Seconds a journal entry's time may lie outside the run. An entry is stamped when the
    /// change is made, and the file is written a moment later.
    static let slack: TimeInterval = 5
    /// `Date` is saved as seconds since 2001-01-01 (JSONEncoder's default).
    static let timestampEpoch: TimeInterval = Date.timeIntervalBetween1970AndReferenceDate

    struct TailEntry: Equatable {
        var sequence: UInt64
        /// As saved: seconds since 2001-01-01.
        var timestamp: Double
    }

    /// What one look keeps of the file.
    struct Look: Equatable {
        /// Hex SHA-256 of the bytes read: the same as the watch's own digest when the file did
        /// not change between the two reads.
        var fileDigest: String
        /// Hex SHA-256 of the file's data without the three fields.
        var restDigest: String
        var lastFlushedSequence: UInt64
        var tail: [TailEntry]
    }

    enum Reading: Equatable {
        case look(Look)
        /// Why the file is not the sidebar file this rule knows. Never a value from the file.
        case unreadable(String)
    }

    enum Verdict: Equatable {
        /// The two looks differ in the three fields only. `fields` names each one that moved,
        /// with its number before and after.
        case journalOnly(fields: String)
        /// Anything else, and why. Never a value from the file but the three fields' numbers.
        case other(String)
    }

    // MARK: One look

    /// Reads the plain file at `path` through a descriptor that follows no link.
    static func read(fileAt path: String) -> Reading {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return .unreadable("it cannot be opened") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return .unreadable("it is no plain file") }
        guard info.st_size <= sizeLimit else { return .unreadable("it is over \(sizeLimit) bytes") }
        guard let data = try? handle.readToEnd() else { return .unreadable("it is empty or cannot be read") }
        return read(data)
    }

    static func read(_ data: Data) -> Reading {
        guard data.count <= sizeLimit else { return .unreadable("it is over \(sizeLimit) bytes") }
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return .unreadable("it cannot be read as JSON") }
        guard let root = parsed as? NSDictionary else { return .unreadable("its JSON is not an object") }
        guard let flushed = sequence(root[lastFlushedKey]) else {
            return .unreadable("it has no \(lastFlushedKey) that is a whole number")
        }
        guard let entries = root[tailKey] as? NSArray else { return .unreadable("it has no \(tailKey) list") }
        var tail: [TailEntry] = []
        for (index, entry) in entries.enumerated() {
            guard let entry = entry as? NSDictionary, let sequence = sequence(entry[sequenceKey]), let timestamp = number(entry[timestampKey]) else {
                return .unreadable("\(tailKey)[\(index)] has no \(sequenceKey) and \(timestampKey) that are numbers")
            }
            tail.append(TailEntry(sequence: sequence, timestamp: timestamp))
        }
        var rest = Canonical()
        do { try rest.feedRoot(root) } catch let problem as Canonical.Problem { return .unreadable(problem.why) } catch { return .unreadable("it cannot be read") }
        return .look(Look(fileDigest: hex(SHA256.hash(data: data)), restDigest: rest.digest(), lastFlushedSequence: flushed, tail: tail))
    }

    // MARK: Two looks

    /// `window` is the run, in seconds since 1970, from just before the first look to just after
    /// the last.
    static func judge(before: Reading?, after: Reading?, window: ClosedRange<TimeInterval>) -> Verdict {
        guard let before, let after else { return .other("it was not read at both looks") }
        guard case .look(let was) = before else {
            if case .unreadable(let why) = before { return .other("at the first look \(why)") }
            return .other("it was not read")
        }
        guard case .look(let now) = after else {
            if case .unreadable(let why) = after { return .other("at the last look \(why)") }
            return .other("it was not read")
        }
        guard was.restDigest == now.restDigest, was.tail.count == now.tail.count else {
            return .other("more than \(lastFlushedKey) and \(tailKey)'s \(sequenceKey) and \(timestampKey) differs in its data")
        }
        var moved: [String] = []
        if now.lastFlushedSequence < was.lastFlushedSequence {
            return .other("\(lastFlushedKey) fell (\(was.lastFlushedSequence) → \(now.lastFlushedSequence))")
        }
        if now.lastFlushedSequence > was.lastFlushedSequence {
            moved.append("\(lastFlushedKey) \(was.lastFlushedSequence) → \(now.lastFlushedSequence)")
        }
        for (index, (old, new)) in zip(was.tail, now.tail).enumerated() where old != new {
            let name = "\(tailKey)[\(index)]"
            if new.sequence < old.sequence { return .other("\(name).\(sequenceKey) fell (\(old.sequence) → \(new.sequence))") }
            if new.sequence == old.sequence {
                return .other("\(name).\(timestampKey) moved (\(old.timestamp) → \(new.timestamp)) under the same \(sequenceKey) (\(old.sequence))")
            }
            let stamped = new.timestamp + timestampEpoch
            if stamped < window.lowerBound - slack {
                return .other("\(name).\(timestampKey) (\(new.timestamp)) is \(seconds(window.lowerBound - stamped)) s before the run began")
            }
            if stamped > window.upperBound + slack {
                return .other("\(name).\(timestampKey) (\(new.timestamp)) is \(seconds(stamped - window.upperBound)) s after the run ended")
            }
            moved.append("\(name).\(sequenceKey) \(old.sequence) → \(new.sequence)")
            moved.append("\(name).\(timestampKey) \(old.timestamp) → \(new.timestamp)")
        }
        guard !moved.isEmpty else { return .other("its bytes differ and no sequence rose: not a journal save") }
        return .journalOnly(fields: moved.joined(separator: ", "))
    }

    // MARK: The three fields' values

    /// A whole number that is not negative: a JSON number with no fraction or exponent.
    static func sequence(_ value: Any?) -> UInt64? {
        guard let number = plainNumber(value), !(number is NSDecimalNumber), !CFNumberIsFloatType(number as CFNumber) else { return nil }
        return UInt64(number.stringValue)
    }

    /// Any JSON number.
    static func number(_ value: Any?) -> Double? {
        guard let number = plainNumber(value), number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    /// A JSON number, and not `true` or `false` (which Foundation also gives as an NSNumber).
    private static func plainNumber(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    private static func seconds(_ interval: TimeInterval) -> String { String(format: "%.1f", interval) }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The rest of the file, as one digest

    /// Feeds a parsed file to SHA-256 in one fixed form: every value with its kind and length,
    /// an object's keys in byte order, a list in its own order. Two files have the same digest
    /// only when they hold the same data.
    private struct Canonical {
        struct Problem: Error { var why: String }

        private var hash = SHA256()

        mutating func digest() -> String { OwnerJournalSave.hex(hash.finalize()) }

        private mutating func put(_ text: String) { hash.update(data: Data(text.utf8)) }

        private mutating func put(string: NSString) {
            let bytes = Data((string as String).utf8)
            put("s\(bytes.count):")
            hash.update(data: bytes)
        }

        /// The whole file without the three fields.
        mutating func feedRoot(_ root: NSDictionary) throws {
            let keys = try sortedKeys(of: root).filter { $0 as String != OwnerJournalSave.lastFlushedKey }
            put("{\(keys.count):")
            for key in keys {
                put(string: key)
                guard let value = root[key] else { throw Problem(why: "it cannot be read") }
                if key as String == OwnerJournalSave.tailKey {
                    try feedTail(value)
                } else if OwnerJournalSave.dictionaryKeys.contains(key as String) {
                    try feedDictionaryList(value, named: key as String)
                } else {
                    try feed(value)
                }
            }
            put("}")
        }

        /// The journal's entries, each without its sequence and timestamp.
        private mutating func feedTail(_ value: Any) throws {
            guard let entries = value as? NSArray else { throw Problem(why: "it has no \(OwnerJournalSave.tailKey) list") }
            put("[\(entries.count):")
            for entry in entries {
                guard let entry = entry as? NSDictionary else { throw Problem(why: "an entry of \(OwnerJournalSave.tailKey) is no object") }
                let keys = try sortedKeys(of: entry).filter { $0 as String != OwnerJournalSave.sequenceKey && $0 as String != OwnerJournalSave.timestampKey }
                put("{\(keys.count):")
                for key in keys {
                    put(string: key)
                    guard let value = entry[key] else { throw Problem(why: "it cannot be read") }
                    try feed(value)
                }
                put("}")
            }
            put("]")
        }

        /// A dictionary keyed by an id, written as `[key, value, key, value, …]`: its pairs in
        /// key order. Anything else under such a name is not the sidebar file this rule knows.
        private mutating func feedDictionaryList(_ value: Any, named name: String) throws {
            guard let list = value as? NSArray, list.count % 2 == 0 else { throw Problem(why: "\(name) is no list of keys and values") }
            var pairs: [(key: NSString, value: Any)] = []
            var seen = Set<NSString>()
            for index in stride(from: 0, to: list.count, by: 2) {
                guard let key = list[index] as? NSString, seen.insert(key).inserted else {
                    throw Problem(why: "\(name) is no list of keys and values, each key once")
                }
                pairs.append((key, list[index + 1]))
            }
            pairs.sort { Self.inByteOrder($0.key, $1.key) }
            put("<\(pairs.count):")
            for pair in pairs {
                put(string: pair.key)
                try feed(pair.value)
            }
            put(">")
        }

        private mutating func feed(_ value: Any) throws {
            if value is NSNull {
                put("z")
            } else if let number = value as? NSNumber {
                if CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() {
                    put(number.boolValue ? "t" : "f")
                } else if number is NSDecimalNumber {
                    put("d\(number.stringValue);")
                } else if CFNumberIsFloatType(number as CFNumber) {
                    put("r\(number.doubleValue.bitPattern);")
                } else {
                    put("i\(number.stringValue);")
                }
            } else if let string = value as? NSString {
                put(string: string)
            } else if let list = value as? NSArray {
                put("[\(list.count):")
                for element in list { try feed(element) }
                put("]")
            } else if let object = value as? NSDictionary {
                let keys = try sortedKeys(of: object)
                put("{\(keys.count):")
                for key in keys {
                    put(string: key)
                    guard let value = object[key] else { throw Problem(why: "it cannot be read") }
                    try feed(value)
                }
                put("}")
            } else {
                throw Problem(why: "it holds a value that is not JSON")
            }
        }

        private func sortedKeys(of object: NSDictionary) throws -> [NSString] {
            guard let keys = object.allKeys as? [NSString] else { throw Problem(why: "it has a key that is no string") }
            return keys.sorted(by: Self.inByteOrder)
        }

        private static func inByteOrder(_ one: NSString, _ other: NSString) -> Bool {
            (one as String).utf8.lexicographicallyPrecedes((other as String).utf8)
        }
    }
}
