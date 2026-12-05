import CryptoKit
import Foundation

/// Everything in the sidebar zone as iCloud returned it, kept on this Mac ("Save a Copy of
/// What's in iCloud", Settings › Account; security/PRE-mac-icloud-save-a-copy.md). Making one
/// reads iCloud and changes nothing there, and the copy is never sent anywhere.
///
/// The file is this value as JSON. `records` is what a look reads, in the shape everything
/// that rebuilds a sidebar takes (`SidebarSyncCoordinator.apply(_:from:)`,
/// `SidebarSyncProjection.apply`, and the copy a profile's delete keeps,
/// `SidebarBackup.writeCloudRecords`): each record's name, its kind, every field with the
/// stamp of its last write, its tombstone, the server's tag and the writing build's schema
/// version. It holds the person's titles and addresses, so nothing logs it.
public struct CloudSidebarCopy: Codable, Equatable, Sendable {
    public static let currentFormat = 1

    public var format: Int
    public var savedAt: Date
    /// The iCloud account it was read from (CloudKit's user record name).
    public var accountID: String
    /// One per record name, in name order.
    public var records: [SyncWireRecord]

    /// `records` as read: a name read twice keeps its later copy. The time is kept to the
    /// second, as the file and its name hold it.
    public init(savedAt: Date, accountID: String, records: [SyncWireRecord]) {
        format = Self.currentFormat
        self.savedAt = Date(timeIntervalSince1970: savedAt.timeIntervalSince1970.rounded(.down))
        self.accountID = accountID
        self.records = Dictionary(records.map { ($0.recordName, $0) }) { _, later in later }.values.sorted { $0.recordName < $1.recordName }
    }

    /// "Saved a copy of 1,234 items from iCloud.": a count, never a title or an address.
    public static func savedText(_ count: Int) -> String {
        "Saved a copy of \(count.formatted()) \(count == 1 ? "item" : "items") from iCloud."
    }

    /// "Reading iCloud… 1,200 items", while the copy is read.
    public static func readingText(_ count: Int?) -> String {
        count.map { "Reading iCloud… \($0.formatted()) items" } ?? "Reading iCloud…"
    }

    /// Under the list of copies: where they are and how many are kept.
    public static func keptText(backupFolder: String) -> String {
        "Saving a copy changes nothing in iCloud. Copies stay on this Mac, in \(backupFolder), and Darni keeps the last \(SidebarBackup.cloudCopiesKept)."
    }

    public static let syncOffNote = "Turn Sync Sidebar on to save a copy."
    public static let button = "Save a Copy of What's in iCloud"

    /// Settings' Delete for one saved copy, and its question. `saved` is when, as the row shows it.
    public static let deleteButton = "Delete…"
    public static let deleteTitle = "Delete this copy?"
    public static let deleteConfirm = "Delete Copy"
    public static func deleteLabel(saved: String) -> String { "Delete the copy saved \(saved)" }
    public static func deleteMessage(saved: String) -> String {
        "The copy saved \(saved) is deleted from this Mac. Nothing changes in iCloud."
    }
}

// MARK: - Comparing two sets of records without reading them

extension CloudSidebarCopy {
    /// Each record's name with a hash of all it holds: its kind, every field with its stamp,
    /// and its tombstone. Two reads of an unchanged zone give the same answer.
    public static func fingerprints(of records: [SyncWireRecord]) -> [String: String] {
        Dictionary(records.map { ($0.recordName, hash((try? $0.payload.encoded()) ?? Data())) }) { _, later in later }
    }

    /// Each live record's name with a hash of its kind and its fields' values, without their
    /// stamps: what a restore has to bring back. A record marked deleted is left out, and so
    /// is a field that holds nothing. Replacing iCloud with a sidebar stamps what it changes
    /// again and marks what it removes, so stamps and deleted records differ after a restore
    /// where these don't.
    public static func liveFingerprints(of records: [SyncWireRecord]) -> [String: String] {
        var result: [String: String] = [:]
        for wire in records where wire.payload.isAlive {
            let body = SyncRecordBody(kind: wire.payload.kind, values: wire.payload.values.filter { $0.value != .null })
            let text = body.kind.rawValue + "\n" + SyncValue.object(body.values).canonicalText
            result[wire.recordName] = hash(Data(text.utf8))
        }
        return result
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// How one set of fingerprints differs from another, in counts only: fit for a log.
    public struct Difference: Equatable, Sendable, CustomStringConvertible {
        public var same = 0
        /// In both, holding something else.
        public var changed = 0
        /// In the first only.
        public var missing = 0
        /// In the second only.
        public var added = 0

        public var isNone: Bool { changed == 0 && missing == 0 && added == 0 }

        public var description: String {
            "\(same) the same, \(changed) changed, \(missing) missing, \(added) added"
        }
    }

    public static func difference(from first: [String: String], to second: [String: String]) -> Difference {
        var result = Difference()
        for (name, hash) in first {
            switch second[name] {
            case hash?: result.same += 1
            case nil: result.missing += 1
            default: result.changed += 1
            }
        }
        result.added = second.keys.filter { first[$0] == nil }.count
        return result
    }
}

// MARK: - Reading the zone for a copy

/// Why no copy of iCloud was made. Each case has its words here.
public enum CloudSidebarCopyRefusal: Equatable, Sendable {
    /// A test or QA run (`ShellDataLocation.isOverridden`) never reads the person's iCloud.
    case notThePersonsRun
    /// Sync Sidebar is off: a copy is made only while this Mac syncs.
    case syncOff
    /// Not signed in to iCloud.
    case signedOut(String)
    /// iCloud could not be reached, or refused.
    case unreachable(String)
    /// This build cannot look at iCloud.
    case unavailable
    /// The zone is missing or holds no record.
    case nothingInICloud
    /// The read stopped at its limit (`SidebarSyncCoordinator.maxRecords`), so a copy would
    /// be a part passed off as the whole.
    case tooMany
    /// The file could not be written, or could not be kept private.
    case notSaved

    public var message: String {
        switch self {
        case .notThePersonsRun: return "A test run of Darni doesn't copy from iCloud."
        case .syncOff: return CloudSidebarCopy.syncOffNote
        case .signedOut(let message), .unreachable(let message): return message
        case .unavailable: return "This build can't look at iCloud."
        case .nothingInICloud: return "iCloud has no Darni sidebar to copy."
        case .tooMany: return "iCloud holds more than Darni reads at once, so no copy was saved."
        case .notSaved: return "Darni couldn't save the copy on this Mac, so nothing was kept."
        }
    }

    /// What stops a copy before iCloud is asked anything. A run that is not the person's
    /// own reads only a stand-in for iCloud (`SidebarCloudReading.isStandIn`); and a copy is
    /// made only while Sync Sidebar is on.
    public static func beforeReading(personsOwnRun: Bool, standIn: Bool, syncOn: Bool) -> CloudSidebarCopyRefusal? {
        if !personsOwnRun, !standIn { return .notThePersonsRun }
        return syncOn ? nil : .syncOff
    }
}

/// The result of reading iCloud for a copy.
public enum CloudSidebarCopyRead: Equatable, Sendable {
    case read(CloudSidebarCopy)
    case refused(CloudSidebarCopyRefusal)
}

// MARK: - The files

extension SidebarBackup {
    /// `Backups/icloud-copy-<time>.json`, the time in UTC (`20261205-163100Z`) so the names
    /// sort by when they were saved wherever the Mac is.
    static let cloudCopyPrefix = "icloud-copy-"
    /// A new copy removes the oldest beyond this many.
    public static let cloudCopiesKept = 3
    /// Extended attributes macOS puts on a file itself and lets no app remove: which app
    /// made the file, 11 bytes, nothing of the file's contents.
    public static let systemsOwnAttributes: Set<String> = ["com.apple.provenance"]

    /// One saved copy of iCloud, as Settings lists it.
    public struct CloudCopyFile: Hashable, Identifiable, Sendable {
        public var url: URL
        /// From the file's name.
        public var savedAt: Date
        /// The `-2` of a second copy saved within the same second, else 1.
        var ordinal: Int

        public var id: String { url.lastPathComponent }
    }

    private static let cloudCopyStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss'Z'"
        formatter.isLenient = false
        return formatter
    }()

    private static func cloudCopyName(_ date: Date, ordinal: Int) -> String {
        cloudCopyPrefix + cloudCopyStamp.string(from: date) + (ordinal > 1 ? "-\(ordinal)" : "") + ".json"
    }

    /// The copy a file name stands for; nil for any other name. Only exactly
    /// `icloud-copy-<yyyyMMdd-HHmmss>Z[-<n>].json` is one: nothing else is listed or removed.
    static func cloudCopyFile(_ url: URL) -> CloudCopyFile? {
        let name = url.lastPathComponent
        guard name.hasPrefix(cloudCopyPrefix), name.hasSuffix(".json") else { return nil }
        let middle = name.dropFirst(cloudCopyPrefix.count).dropLast(".json".count)
        let stampLength = 16
        guard middle.count >= stampLength, middle.allSatisfy(\.isASCII),
              let date = cloudCopyStamp.date(from: String(middle.prefix(stampLength))) else { return nil }
        let rest = middle.dropFirst(stampLength)
        var ordinal = 1
        if !rest.isEmpty {
            guard rest.first == "-", let n = Int(rest.dropFirst()), n > 1, rest.dropFirst().allSatisfy(\.isNumber) else { return nil }
            ordinal = n
        }
        guard name == cloudCopyName(date, ordinal: ordinal) else { return nil }
        return CloudCopyFile(url: url, savedAt: date, ordinal: ordinal)
    }

    /// The saved copies of iCloud, newest first: this person's own plain files in `Backups`
    /// with a copy's name. A link or a folder with such a name is not one.
    public static func cloudCopies(besides fileURL: URL) -> [CloudCopyFile] {
        let directory = folder(besides: fileURL)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> CloudCopyFile? in
            let url = directory.appendingPathComponent(name, isDirectory: false)
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else { return nil }
            return cloudCopyFile(url)
        }
        .sorted { ($0.savedAt, $0.ordinal) > ($1.savedAt, $1.ordinal) }
    }

    /// Saves `copy` as one new file in `Backups`, readable by this person only from its
    /// first byte and with no extended attribute an app can remove, then removes the copies
    /// beyond the newest `cloudCopiesKept` (the new one always stays). Nothing is left behind
    /// when it fails.
    @discardableResult
    public static func writeCloudCopy(_ copy: CloudSidebarCopy, besides fileURL: URL) throws -> CloudCopyFile {
        let directory = folder(besides: fileURL)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try cloudCopyEncoder.encode(copy)
        var ordinal = 1
        while true {
            let url = directory.appendingPathComponent(cloudCopyName(copy.savedAt, ordinal: ordinal), isDirectory: false)
            do {
                try writePrivately(data, to: url)
                guard let file = cloudCopyFile(url) else { throw CocoaError(.fileWriteUnknown) }
                pruneCloudCopies(besides: fileURL, keeping: file)
                return file
            } catch CocoaError.fileWriteFileExists where ordinal < 100 {
                ordinal += 1
            }
        }
    }

    /// Reads a saved copy back. A file from a newer build's format is refused.
    public static func readCloudCopy(at url: URL) throws -> CloudSidebarCopy {
        let copy = try cloudCopyDecoder.decode(CloudSidebarCopy.self, from: Data(contentsOf: url))
        guard copy.format <= CloudSidebarCopy.currentFormat else { throw CocoaError(.fileReadUnknown) }
        return copy
    }

    /// Settings' Delete: removes one saved copy. Only a file `cloudCopies(besides:)` lists.
    @discardableResult
    public static func deleteCloudCopy(_ file: CloudCopyFile, besides fileURL: URL) -> Bool {
        guard !isThePersonsFolderInATest(fileURL),
              let listed = cloudCopies(besides: fileURL).first(where: { $0.id == file.id }) else { return false }
        return unlink(listed.url.path) == 0
    }

    /// Removes the copies beyond the newest `cloudCopiesKept`. Returns the ones removed.
    @discardableResult
    static func pruneCloudCopies(besides fileURL: URL, keeping new: CloudCopyFile? = nil) -> [CloudCopyFile] {
        guard !isThePersonsFolderInATest(fileURL) else { return [] }
        var kept = new.map { [$0.id] } ?? []
        var removed: [CloudCopyFile] = []
        for file in cloudCopies(besides: fileURL) where !kept.contains(file.id) {
            if kept.count < cloudCopiesKept {
                kept.append(file.id)
            } else if unlink(file.url.path) == 0 {
                removed.append(file)
            }
        }
        return removed
    }

    /// A test never removes or rewrites the person's own files (security QD-01): the saved
    /// copies here, and Clear Browsing Data's rewrite of the sidebar's copies
    /// (`forgetForClear`). One test for both.
    static func isThePersonsFolderInATest(_ fileURL: URL) -> Bool {
        ShellFileLog.isTestProcess && fileURL.standardizedFileURL.path.hasPrefix(ShellDataLocation.defaultRoot.standardizedFileURL.path + "/")
    }

    /// The names of a file's extended attributes (a link is not followed).
    public static func extendedAttributes(of url: URL) -> [String] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        let read = listxattr(url.path, &buffer, size, XATTR_NOFOLLOW)
        guard read > 0 else { return [] }
        return buffer.prefix(read).split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    }

    /// A new file at `url`, never over another: written under a hidden name that only this
    /// person can read from the moment it exists (0600 at `open`, whatever the umask), its
    /// extended attributes removed, then given its name. Throws `fileWriteFileExists` when
    /// the name is taken, and leaves nothing behind when it fails.
    private static func writePrivately(_ data: Data, to url: URL) throws {
        let partial = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).partial", isDirectory: false)
        let fd = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        var done = false
        defer { if !done { unlink(partial.path) } }
        var written = fchmod(fd, 0o600) == 0
        if written {
            written = data.withUnsafeBytes { bytes -> Bool in
                var offset = 0
                while offset < bytes.count {
                    let n = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { return false }
                    offset += n
                }
                return true
            }
        }
        written = written && fsync(fd) == 0
        close(fd)
        guard written else { throw CocoaError(.fileWriteUnknown) }
        for name in extendedAttributes(of: partial) { removexattr(partial.path, name, XATTR_NOFOLLOW) }
        guard Set(extendedAttributes(of: partial)).isSubset(of: systemsOwnAttributes) else { throw CocoaError(.fileWriteUnknown) }
        guard renamex_np(partial.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            throw CocoaError(errno == EEXIST ? .fileWriteFileExists : .fileWriteUnknown)
        }
        done = true
    }

    private static let cloudCopyEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let cloudCopyDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
