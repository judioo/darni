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
/// JSON's tokens are not data and are not compared. A number is compared as it is written
/// (`1` is not `1.0`), and a file with a key twice in one object is not read at all. The
/// script's look does the same in each of these, and one set of cases holds both to it
/// (`scripts/release/tests/fixtures/owner-journal`).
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
    /// Nor is one with lists and objects inside one another deeper than this.
    static let depthLimit = 512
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
        // Nil at the end of the file is an empty file, which the rule itself judges (it is no
        // JSON); a throw is a file that could not be read.
        let data: Data?
        do { data = try handle.readToEnd() } catch { return .unreadable("it cannot be read") }
        return read(data ?? Data())
    }

    static func read(_ data: Data) -> Reading {
        guard data.count <= sizeLimit else { return .unreadable("it is over \(sizeLimit) bytes") }
        do {
            var parser = Parser(data)
            guard case .object(let root) = try parser.document() else { return .unreadable("its JSON is not an object") }
            guard let flushed = sequence(root.first { $0.key == Array(lastFlushedKey.utf8) }?.value) else {
                return .unreadable("it has no \(lastFlushedKey) that is a whole number")
            }
            guard case .array(let entries)? = root.first(where: { $0.key == Array(tailKey.utf8) })?.value else {
                return .unreadable("it has no \(tailKey) list")
            }
            var tail: [TailEntry] = []
            for (index, entry) in entries.enumerated() {
                guard case .object(let fields) = entry,
                      let sequence = sequence(fields.first { $0.key == Array(sequenceKey.utf8) }?.value),
                      let timestamp = number(fields.first { $0.key == Array(timestampKey.utf8) }?.value) else {
                    return .unreadable("\(tailKey)[\(index)] has no \(sequenceKey) and \(timestampKey) that are numbers")
                }
                tail.append(TailEntry(sequence: sequence, timestamp: timestamp))
            }
            var rest = Canonical()
            try rest.feedRoot(root)
            return .look(Look(fileDigest: hex(SHA256.hash(data: data)), restDigest: hex(SHA256.hash(data: rest.bytes)),
                              lastFlushedSequence: flushed, tail: tail))
        } catch let problem as Problem {
            return .unreadable(problem.why)
        } catch {
            return .unreadable(Problem.notJSON.why)
        }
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

    /// A whole number that is not negative, written with no sign, fraction or exponent.
    private static func sequence(_ value: Value?) -> UInt64? {
        guard case .number(let text)? = value, text.allSatisfy({ $0.isASCII && $0.isNumber }), text == "0" || !text.hasPrefix("0") else { return nil }
        return UInt64(text)
    }

    /// Any JSON number that a Double holds.
    private static func number(_ value: Value?) -> Double? {
        guard case .number(let text)? = value, let number = Double(text), number.isFinite else { return nil }
        return number
    }

    private static func seconds(_ interval: TimeInterval) -> String { String(format: "%.1f", interval) }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Reading JSON

    /// Why a file is not the sidebar file this rule knows. Never a value from the file.
    private struct Problem: Error {
        var why: String
        static let notJSON = Problem(why: "it cannot be read as JSON")
        static let keyTwice = Problem(why: "it has a key twice in one object")
        static let notUnicode = Problem(why: "it holds text that is not Unicode")
    }

    /// A JSON value as it is written: a number keeps its text, and an object its keys in order.
    private indirect enum Value {
        case null
        case bool(Bool)
        case number(String)
        /// The text's UTF-8, with its escapes resolved.
        case string([UInt8])
        case array([Value])
        case object([(key: [UInt8], value: Value)])
    }

    /// JSON as RFC 8259 has it, and no more: UTF-8 with no byte-order mark, the four kinds of
    /// white space, no comma before a closing bracket, no `NaN`. It also refuses what a JSON
    /// parser may let through and the watch must not: a key twice in one object (a parser
    /// keeps one of the two and says nothing), a `\u` escape that is half of a pair, and
    /// nesting past `depthLimit`. The script's look refuses the same, so the two cannot differ
    /// on what a file holds. (`JSONSerialization` takes a byte-order mark, UTF-16 and a comma
    /// before `}`, and gives no sign of a key twice: it is not used here.)
    private struct Parser {
        private let bytes: [UInt8]
        private var at = 0

        init(_ data: Data) { bytes = [UInt8](data) }

        mutating func document() throws -> Value {
            guard Self.isUTF8(bytes) else { throw Problem.notJSON }
            skipSpace()
            let value = try value(depth: 1)
            skipSpace()
            guard at == bytes.count else { throw Problem.notJSON }
            return value
        }

        private mutating func skipSpace() {
            while at < bytes.count, bytes[at] == 0x20 || bytes[at] == 0x09 || bytes[at] == 0x0A || bytes[at] == 0x0D { at += 1 }
        }

        private func next() throws -> UInt8 {
            guard at < bytes.count else { throw Problem.notJSON }
            return bytes[at]
        }

        private mutating func take(_ word: String) throws {
            let expected = Array(word.utf8)
            guard at + expected.count <= bytes.count, Array(bytes[at..<(at + expected.count)]) == expected else { throw Problem.notJSON }
            at += expected.count
        }

        private mutating func value(depth: Int) throws -> Value {
            switch try next() {
            case UInt8(ascii: "{"): return .object(try object(depth: depth))
            case UInt8(ascii: "["): return .array(try array(depth: depth))
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try take("true"); return .bool(true)
            case UInt8(ascii: "f"): try take("false"); return .bool(false)
            case UInt8(ascii: "n"): try take("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .number(try number())
            default: throw Problem.notJSON
            }
        }

        private mutating func object(depth: Int) throws -> [(key: [UInt8], value: Value)] {
            guard depth <= OwnerJournalSave.depthLimit else { throw Problem.notJSON }
            at += 1
            var members: [(key: [UInt8], value: Value)] = []
            var seen = Set<[UInt8]>()
            skipSpace()
            if try next() == UInt8(ascii: "}") { at += 1; return members }
            while true {
                skipSpace()
                guard try next() == UInt8(ascii: "\"") else { throw Problem.notJSON }
                let key = try string()
                guard seen.insert(key).inserted else { throw Problem.keyTwice }
                skipSpace()
                guard try next() == UInt8(ascii: ":") else { throw Problem.notJSON }
                at += 1
                skipSpace()
                members.append((key, try value(depth: depth + 1)))
                skipSpace()
                switch try next() {
                case UInt8(ascii: ","): at += 1
                case UInt8(ascii: "}"): at += 1; return members
                default: throw Problem.notJSON
                }
            }
        }

        private mutating func array(depth: Int) throws -> [Value] {
            guard depth <= OwnerJournalSave.depthLimit else { throw Problem.notJSON }
            at += 1
            var elements: [Value] = []
            skipSpace()
            if try next() == UInt8(ascii: "]") { at += 1; return elements }
            while true {
                skipSpace()
                elements.append(try value(depth: depth + 1))
                skipSpace()
                switch try next() {
                case UInt8(ascii: ","): at += 1
                case UInt8(ascii: "]"): at += 1; return elements
                default: throw Problem.notJSON
                }
            }
        }

        /// `-? (0 | 1-9 digits) (. digits)? ((e|E) (+|-)? digits)?`, as its text.
        private mutating func number() throws -> String {
            let start = at
            if bytes[at] == UInt8(ascii: "-") { at += 1 }
            if try next() == UInt8(ascii: "0") {
                at += 1
            } else {
                try digits()
            }
            if at < bytes.count, bytes[at] == UInt8(ascii: ".") {
                at += 1
                try digits()
            }
            if at < bytes.count, bytes[at] == UInt8(ascii: "e") || bytes[at] == UInt8(ascii: "E") {
                at += 1
                if at < bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") { at += 1 }
                try digits()
            }
            // What follows a number is a comma, a closing bracket, white space or the end; a
            // digit here is a number with a leading zero.
            if at < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[at]) { throw Problem.notJSON }
            return String(decoding: bytes[start..<at], as: UTF8.self)
        }

        private mutating func digits() throws {
            let start = at
            while at < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[at]) { at += 1 }
            guard at > start else { throw Problem.notJSON }
        }

        /// From the opening quote to past the closing one; the text's UTF-8 with escapes resolved.
        private mutating func string() throws -> [UInt8] {
            at += 1
            var text: [UInt8] = []
            while true {
                let byte = try next()
                at += 1
                switch byte {
                case UInt8(ascii: "\""):
                    return text
                case 0x00..<0x20:
                    throw Problem.notJSON
                case UInt8(ascii: "\\"):
                    let escape = try next()
                    at += 1
                    switch escape {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): text.append(escape)
                    case UInt8(ascii: "b"): text.append(0x08)
                    case UInt8(ascii: "f"): text.append(0x0C)
                    case UInt8(ascii: "n"): text.append(0x0A)
                    case UInt8(ascii: "r"): text.append(0x0D)
                    case UInt8(ascii: "t"): text.append(0x09)
                    case UInt8(ascii: "u"):
                        var scalar = try hexUnit()
                        if (0xD800...0xDBFF).contains(scalar) {
                            // The first half of a pair: the second must follow as its own escape.
                            guard at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") else { throw Problem.notUnicode }
                            at += 2
                            let low = try hexUnit()
                            guard (0xDC00...0xDFFF).contains(low) else { throw Problem.notUnicode }
                            scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                        } else if (0xDC00...0xDFFF).contains(scalar) {
                            throw Problem.notUnicode
                        }
                        guard let unicode = Unicode.Scalar(scalar) else { throw Problem.notUnicode }
                        text.append(contentsOf: Array(String(Character(unicode)).utf8))
                    default:
                        throw Problem.notJSON
                    }
                default:
                    text.append(byte)
                }
            }
        }

        /// Four hex digits.
        private mutating func hexUnit() throws -> UInt32 {
            guard at + 4 <= bytes.count else { throw Problem.notJSON }
            var unit: UInt32 = 0
            for byte in bytes[at..<(at + 4)] {
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): unit = unit << 4 | UInt32(byte - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): unit = unit << 4 | UInt32(byte - UInt8(ascii: "a") + 10)
                case UInt8(ascii: "A")...UInt8(ascii: "F"): unit = unit << 4 | UInt32(byte - UInt8(ascii: "A") + 10)
                default: throw Problem.notJSON
                }
            }
            at += 4
            return unit
        }

        /// Well-formed UTF-8: no stray or missing byte, no longer form of a shorter one, no
        /// half of a UTF-16 pair, nothing past U+10FFFF.
        static func isUTF8(_ bytes: [UInt8]) -> Bool {
            var index = 0
            while index < bytes.count {
                let lead = bytes[index]
                if lead < 0x80 { index += 1; continue }
                let more: Int
                var scalar: UInt32
                let least: UInt32
                switch lead {
                case 0xC2...0xDF: (more, scalar, least) = (1, UInt32(lead & 0x1F), 0x80)
                case 0xE0...0xEF: (more, scalar, least) = (2, UInt32(lead & 0x0F), 0x800)
                case 0xF0...0xF4: (more, scalar, least) = (3, UInt32(lead & 0x07), 0x10000)
                default: return false
                }
                guard index + more < bytes.count else { return false }
                for offset in 1...more {
                    let byte = bytes[index + offset]
                    guard byte & 0xC0 == 0x80 else { return false }
                    scalar = scalar << 6 | UInt32(byte & 0x3F)
                }
                guard scalar >= least, scalar <= 0x10FFFF, !(0xD800...0xDFFF).contains(scalar) else { return false }
                index += more + 1
            }
            return true
        }
    }

    // MARK: The rest of the file, in one fixed form

    /// A parsed file written out in one fixed form: every value with its kind and length, an
    /// object's keys in byte order, a list in its own order. Two files have the same form only
    /// when they hold the same data. Its SHA-256 is what a look keeps.
    private struct Canonical {
        private(set) var bytes: [UInt8] = []

        private mutating func put(_ text: String) { bytes.append(contentsOf: Array(text.utf8)) }

        private mutating func put(string: [UInt8]) {
            put("s\(string.count):")
            bytes.append(contentsOf: string)
        }

        /// The whole file without the three fields.
        mutating func feedRoot(_ root: [(key: [UInt8], value: Value)]) throws {
            let members = Self.inKeyOrder(root.filter { $0.key != Array(OwnerJournalSave.lastFlushedKey.utf8) })
            put("{\(members.count):")
            for member in members {
                put(string: member.key)
                let name = String(decoding: member.key, as: UTF8.self)
                if name == OwnerJournalSave.tailKey {
                    try feedTail(member.value)
                } else if OwnerJournalSave.dictionaryKeys.contains(name) {
                    try feedDictionaryList(member.value, named: name)
                } else {
                    feed(member.value)
                }
            }
            put("}")
        }

        /// The journal's entries, each without its sequence and timestamp.
        private mutating func feedTail(_ value: Value) throws {
            guard case .array(let entries) = value else { throw Problem(why: "it has no \(OwnerJournalSave.tailKey) list") }
            put("[\(entries.count):")
            for entry in entries {
                guard case .object(let fields) = entry else { throw Problem(why: "an entry of \(OwnerJournalSave.tailKey) is no object") }
                feed(.object(fields.filter {
                    $0.key != Array(OwnerJournalSave.sequenceKey.utf8) && $0.key != Array(OwnerJournalSave.timestampKey.utf8)
                }))
            }
            put("]")
        }

        /// A dictionary keyed by an id, written as `[key, value, key, value, …]`: its pairs in
        /// key order. Anything else under such a name is not the sidebar file this rule knows.
        private mutating func feedDictionaryList(_ value: Value, named name: String) throws {
            guard case .array(let list) = value, list.count % 2 == 0 else { throw Problem(why: "\(name) is no list of keys and values") }
            var pairs: [(key: [UInt8], value: Value)] = []
            var seen = Set<[UInt8]>()
            for index in stride(from: 0, to: list.count, by: 2) {
                guard case .string(let key) = list[index], seen.insert(key).inserted else {
                    throw Problem(why: "\(name) is no list of keys and values, each key once")
                }
                pairs.append((key, list[index + 1]))
            }
            put("<\(pairs.count):")
            for pair in Self.inKeyOrder(pairs) {
                put(string: pair.key)
                feed(pair.value)
            }
            put(">")
        }

        private mutating func feed(_ value: Value) {
            switch value {
            case .null: put("z")
            case .bool(let bool): put(bool ? "t" : "f")
            case .number(let text): put("n\(text);")
            case .string(let text): put(string: text)
            case .array(let list):
                put("[\(list.count):")
                for element in list { feed(element) }
                put("]")
            case .object(let members):
                put("{\(members.count):")
                for member in Self.inKeyOrder(members) {
                    put(string: member.key)
                    feed(member.value)
                }
                put("}")
            }
        }

        private static func inKeyOrder(_ members: [(key: [UInt8], value: Value)]) -> [(key: [UInt8], value: Value)] {
            members.sorted { $0.key.lexicographicallyPrecedes($1.key) }
        }
    }
}
