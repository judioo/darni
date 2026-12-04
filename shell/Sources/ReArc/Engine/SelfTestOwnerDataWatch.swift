import AppKit
import CryptoKit
import Foundation
import SidebarModel

/// Security QD-01: a self-test never reads or writes the person's data folder
/// (`~/Library/Application Support/ReArc`). Until 2026-12-04 a self-test launch resolved its own
/// data root to that folder, and each whole run appended its debugger sessions to the person's
/// `debugger.log` (and read the file back). `ShellDataLocation` now gives such a launch a folder
/// of its own; this watch is the check that it holds.
///
/// It takes the person's folder as it is before the engine starts and again when the run ends:
/// the names at its top level, and for each file there its size, modification time, file number
/// and SHA-256. Any difference fails the run: a name added or removed, or a file that is not the
/// same file with the same contents and time.
///
/// Read-only. Nothing in the folder is written, moved, deleted or put back: a failure names the
/// files and leaves them for a person. Names, sizes and times are reported; contents and digests
/// never leave the process. Folders are listed by name only and not looked into (the engine's
/// profile folder among them).
///
/// A Darni of the person's that is running saves its own files there (the sidebar, history, and
/// the window session whenever one of its windows is covered or uncovered, which a self-test on
/// the same screen causes). The watch cannot tell those saves from a write by the run, and the
/// run fails all the same; the failure says when another Darni is running.
///
/// Here, outside `REARC_CHROMIUM`, so the unit tests hold it.
final class SelfTestOwnerDataWatch {
    struct Entry: Equatable {
        /// A plain file: only those are read. A folder, link or anything else is listed by name.
        var isFile: Bool
        var size: Int64
        /// Nanoseconds since 1970.
        var modified: Int64
        var fileNumber: UInt64
        /// Hex SHA-256 of a plain file's contents; nil when it could not be read or is over `digestLimit`.
        var digest: String?
    }

    /// The folder's top level by name; nil when there is no such folder.
    typealias Snapshot = [String: Entry]?

    /// A file over this size is compared by size, time and file number only.
    static let digestLimit: Int64 = 256 * 1024 * 1024

    let folder: URL
    private let before: Snapshot
    private var after: Snapshot

    /// Takes the folder as it is now.
    init(folder: URL = ShellDataLocation.defaultRoot) {
        self.folder = folder
        before = Self.snapshot(of: folder)
        after = before
    }

    // MARK: Where this launch keeps its own files

    /// Why this launch must not run at all: its data root is the person's folder, or inside it.
    /// Nil for a launch on a folder of its own.
    static func rootProblem(root: URL = ShellDataLocation.root, place: ShellDataLocation.Place = ShellDataLocation.place,
                            personRoot: URL = ShellDataLocation.defaultRoot) -> String? {
        let own = SelfTestDiskScan.canonicalPath(root)
        let person = SelfTestDiskScan.canonicalPath(personRoot)
        if place == .person || own == person || own.hasPrefix(person.hasSuffix("/") ? person : person + "/") {
            return "the self-test's data root is the person's own folder (\(root.path)): it would write its logs and read theirs "
                + "(security QD-01). Nothing was run"
        }
        return nil
    }

    /// For the log of a run on a folder of its own.
    static func rootSummary(root: URL = ShellDataLocation.root, place: ShellDataLocation.Place = ShellDataLocation.place) -> String {
        let why: String
        switch place {
        case .person: why = "the person's own"
        case .given: why = "\(ShellDataLocation.environmentKey)"
        case .throwaway(let reason): why = "made for \(reason.rawValue)"
        }
        return "\(root.path) (\(why)); the person's folder is not this launch's"
    }

    // MARK: The person's folder, before and after

    static func snapshot(of folder: URL) -> Snapshot {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var entries: [String: Entry] = [:]
        for name in names {
            entries[name] = entry(at: folder.appendingPathComponent(name).path)
        }
        return entries
    }

    /// One name's facts, from `lstat`; a plain file is also read, through a descriptor that
    /// follows no link and is opened for reading only.
    static func entry(at path: String) -> Entry {
        var info = stat()
        guard lstat(path, &info) == 0 else { return Entry(isFile: false, size: 0, modified: 0, fileNumber: 0, digest: nil) }
        let isFile = (info.st_mode & S_IFMT) == S_IFREG
        let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        var entry = Entry(isFile: isFile, size: Int64(info.st_size), modified: modified, fileNumber: UInt64(info.st_ino), digest: nil)
        if isFile, entry.size <= digestLimit { entry.digest = digest(ofFileAt: path) }
        return entry
    }

    static func digest(ofFileAt path: String) -> String? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var hash = SHA256()
        while true {
            // Nil or empty at the end of the file; a throw is a file that could not be read.
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What differs, one phrase for each name, sorted by name. Empty when the folder is as it was.
    static func changes(before: Snapshot, after: Snapshot) -> [String] {
        switch (before, after) {
        case (nil, nil): return []
        case (nil, .some): return ["the folder itself was made"]
        case (.some, nil): return ["the folder itself is gone"]
        case let (was?, now?):
            var found: [String] = []
            for name in Set(was.keys).union(now.keys).sorted() {
                let label = "\"\(printable(name))\""
                guard let old = was[name] else {
                    found.append("\(label) is new")
                    continue
                }
                guard let new = now[name] else {
                    found.append("\(label) is gone")
                    continue
                }
                guard old.isFile || new.isFile else { continue }
                if old.isFile != new.isFile {
                    found.append("\(label) is no longer the kind of thing it was")
                } else if old.size != new.size || old.digest != new.digest {
                    found.append("\(label) has other contents (\(old.size) → \(new.size) bytes, written at \(clock(new.modified)))")
                } else if old.modified != new.modified || old.fileNumber != new.fileNumber {
                    found.append("\(label) was written again with the same contents (at \(clock(new.modified)))")
                }
            }
            return found
        }
    }

    /// Why the run fails, or nil when the folder is as it was. `others`: the process numbers of
    /// other running copies with this bundle identifier.
    static func problem(before: Snapshot, after: Snapshot, folder: URL, others: [pid_t]) -> String? {
        let found = changes(before: before, after: after)
        guard !found.isEmpty else { return nil }
        let running = others.isEmpty
            ? "No other Darni with this bundle identifier is running, so nothing else is known to write there."
            : "Another Darni is running (pid \(others.map(String.init).joined(separator: ", "))) and saves its own files there: "
                + "this check cannot tell its saves from a write by the run, so quit it and run again to know."
        return "the person's data folder \(folder.path) changed during the self-test (\(found.joined(separator: "; "))): a self-test "
            + "writes only to its own data root (security QD-01). \(running) Nothing was put back"
    }

    /// The second look. Nil when nothing changed; else why the run fails.
    func finish(others: [pid_t] = SelfTestOwnerDataWatch.otherInstances()) -> String? {
        after = Self.snapshot(of: folder)
        return Self.problem(before: before, after: after, folder: folder, others: others)
    }

    /// For the log of a run that passed. Counts only.
    var summary: String {
        guard let before else { return "there is no \(folder.path), before or after" }
        let files = before.values.filter(\.isFile).count
        return "\(folder.path): \(before.count) name(s) at its top level, \(files) file(s) with the same contents, size and time before and after"
    }

    /// Other running apps with this process's bundle identifier.
    static func otherInstances(bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                               own: pid_t = ProcessInfo.processInfo.processIdentifier) -> [pid_t] {
        guard let bundleIdentifier else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .map(\.processIdentifier).filter { $0 != own && $0 > 0 }.sorted()
    }

    /// A name with its control characters shown as "?", so a log line stays one line.
    static func printable(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? "?" : $0 }).prefix(120))
    }

    /// Local time of day, to the second.
    static func clock(_ nanoseconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(nanoseconds) / 1_000_000_000))
    }
}
