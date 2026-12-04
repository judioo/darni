import CryptoKit
import Darwin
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
/// and SHA-256. A name added or removed, or a file that is not the same file with the same
/// contents and time, is a change.
///
/// **What a change means** (security MERGE-2bc5a20fe..cdf447605, decision 1). A Darni of the
/// person's that is running saves two files by itself during a run: `window-session.json`
/// (whenever one of its windows is covered or uncovered, or the desktop changes, which a
/// self-test on the same screen causes) and `sync-state.json`. A change to one of those two,
/// while the process that holds the person's engine profile ran from before the run to after it,
/// is reported in the log and does not fail. Every other change fails, and so does a change to
/// either file when no such process ran throughout.
///
/// **Read-only.** Only the plain files directly in the folder are opened, for reading, through a
/// descriptor that follows no link. Folders are listed by name and never looked into: nothing
/// under `Chromium/`, the engine profile, is ever opened. The one thing read there is where the
/// link `SingletonLock` points (the engine's own note of which process holds the profile), which
/// opens no file. Nothing is written, moved, deleted or put back. Names, sizes and times are
/// reported; contents and digests never leave the process.
///
/// The run's own look is the early one. The deciding look is `scripts/release/owner-data-watch.py`,
/// which `release.sh` runs after this process and its helpers have gone, by the same rules.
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

    /// The process that holds the person's engine profile.
    struct OwnerProcess: Equatable {
        var pid: pid_t
        /// When it started, in microseconds since 1970: the same number later is the same process.
        var started: Int64
    }

    /// One difference between two looks. `name` is nil for the folder itself.
    struct Change: Equatable {
        var name: String?
        var text: String
    }

    /// What the two looks say of the run.
    struct Verdict: Equatable {
        /// Changes that fail the run.
        var failures: [Change] = []
        /// Changes a running Darni of the person's makes by itself: said in the log, not failed.
        var reported: [Change] = []
    }

    /// A file over this size is compared by size, time and file number only.
    static let digestLimit: Int64 = 256 * 1024 * 1024
    /// The engine profile's folder: never looked into, whatever it is.
    static let engineFolderName = ShellDataLocation.defaultEngineFolder.lastPathComponent
    /// The engine's own link in its profile folder, to "<host>-<pid>" of the process that holds it.
    static let profileLockName = "SingletonLock"
    /// The files a running Darni saves by itself while another app's windows come and go.
    static let filesOfARunningDarni: Set<String> = ["window-session.json", "sync-state.json"]

    let folder: URL
    private let before: Snapshot
    private let ownerBefore: OwnerProcess?
    private let owner: (URL) -> OwnerProcess?
    private(set) var verdict = Verdict()
    private(set) var ownerAfter: OwnerProcess?

    /// Takes the folder as it is now, and which process holds the person's engine profile
    /// (`owner`; tests give their own).
    init(folder: URL = ShellDataLocation.defaultRoot, owner: @escaping (URL) -> OwnerProcess? = { SelfTestOwnerDataWatch.ownerProcess(of: $0) }) {
        self.folder = folder
        self.owner = owner
        before = Self.snapshot(of: folder)
        ownerBefore = owner(folder)
        ownerAfter = ownerBefore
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

    /// The folder's top level. `digest` reads a file's contents: it is called only for a plain
    /// file directly in `folder`, and never for the engine profile's name.
    static func snapshot(of folder: URL, digest: (String) -> String? = SelfTestOwnerDataWatch.digest(ofFileAt:)) -> Snapshot {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var entries: [String: Entry] = [:]
        for name in names {
            entries[name] = entry(at: folder.appendingPathComponent(name).path, reads: name != engineFolderName, digest: digest)
        }
        return entries
    }

    /// One name's facts, from `lstat`; a plain file is also read, through a descriptor that
    /// follows no link and is opened for reading only.
    static func entry(at path: String, reads: Bool = true, digest: (String) -> String? = SelfTestOwnerDataWatch.digest(ofFileAt:)) -> Entry {
        var info = stat()
        guard lstat(path, &info) == 0 else { return Entry(isFile: false, size: 0, modified: 0, fileNumber: 0, digest: nil) }
        let isFile = (info.st_mode & S_IFMT) == S_IFREG
        let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        var entry = Entry(isFile: isFile, size: Int64(info.st_size), modified: modified, fileNumber: UInt64(info.st_ino), digest: nil)
        if reads, isFile, entry.size <= digestLimit { entry.digest = digest(path) }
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

    /// What differs, one for each name, sorted by name. Empty when the folder is as it was.
    static func changes(before: Snapshot, after: Snapshot) -> [Change] {
        switch (before, after) {
        case (nil, nil): return []
        case (nil, .some): return [Change(name: nil, text: "the folder itself was made")]
        case (.some, nil): return [Change(name: nil, text: "the folder itself is gone")]
        case let (was?, now?):
            var found: [Change] = []
            for name in Set(was.keys).union(now.keys).sorted() {
                let label = "\"\(printable(name))\""
                guard let old = was[name] else {
                    found.append(Change(name: name, text: "\(label) is new" + (now[name].map { $0.isFile ? " (\($0.size) bytes, written at \(clock($0.modified)))" : "" } ?? "")))
                    continue
                }
                guard let new = now[name] else {
                    found.append(Change(name: name, text: "\(label) is gone"))
                    continue
                }
                guard old.isFile || new.isFile else { continue }
                if old.isFile != new.isFile {
                    found.append(Change(name: name, text: "\(label) is no longer the kind of thing it was"))
                } else if old.size != new.size || old.digest != new.digest {
                    found.append(Change(name: name, text: "\(label) has other contents (\(old.size) → \(new.size) bytes, written at \(clock(new.modified)))"))
                } else if old.modified != new.modified || old.fileNumber != new.fileNumber {
                    found.append(Change(name: name, text: "\(label) was written again with the same contents (\(new.size) bytes, at \(clock(new.modified)))"))
                }
            }
            return found
        }
    }

    /// Whether the process that held the person's engine profile before the run still holds it:
    /// the same process number, started at the same moment.
    static func ranThroughout(_ before: OwnerProcess?, _ after: OwnerProcess?) -> Bool {
        before != nil && before == after
    }

    /// Sorts the changes. One of `filesOfARunningDarni` that is still a plain file (or is none
    /// yet, or no more), changed while the person's Darni ran throughout, is reported; all else fails.
    static func judge(before: Snapshot, after: Snapshot, ownerBefore: OwnerProcess?, ownerAfter: OwnerProcess?) -> Verdict {
        var verdict = Verdict()
        let darniRan = ranThroughout(ownerBefore, ownerAfter)
        for change in changes(before: before, after: after) {
            let plain = change.name.map { name in
                [before?[name], after?[name]].compactMap { $0 }.allSatisfy(\.isFile)
            } ?? false
            if darniRan, plain, let name = change.name, filesOfARunningDarni.contains(name) {
                verdict.reported.append(change)
            } else {
                verdict.failures.append(change)
            }
        }
        return verdict
    }

    /// What is known of the person's own Darni over the run, for the log and for a failure.
    static func ownerLine(_ before: OwnerProcess?, _ after: OwnerProcess?) -> String {
        switch (before, after) {
        case (nil, nil):
            return "no Darni of the person's was running, before or after"
        case let (was?, now?) where was == now:
            return "the person's Darni (pid \(was.pid)) ran from before the run to after it"
        case let (was?, nil):
            return "the person's Darni (pid \(was.pid)) ended during the run"
        case let (nil, now?):
            return "a Darni of the person's (pid \(now.pid)) started during the run"
        case let (was?, now?):
            return "the person's Darni was started again during the run (pid \(was.pid), then \(now.pid))"
        }
    }

    /// Why the run fails, or nil when nothing failed.
    static func problem(_ verdict: Verdict, folder: URL, ownerBefore: OwnerProcess?, ownerAfter: OwnerProcess?) -> String? {
        guard !verdict.failures.isEmpty else { return nil }
        let allowed = filesOfARunningDarni.sorted().joined(separator: " and ")
        return "the person's data folder \(folder.path) changed during the self-test (\(verdict.failures.map(\.text).joined(separator: "; "))): "
            + "a self-test writes only to its own data root (security QD-01). Only \(allowed) may change, and only while the "
            + "person's own Darni runs throughout; \(ownerLine(ownerBefore, ownerAfter)). Nothing was put back"
    }

    /// The second look. Nil when nothing failed; else why the run fails. `reported` then has the
    /// changes that are the person's own Darni's.
    func finish() -> String? {
        let after = Self.snapshot(of: folder)
        ownerAfter = owner(folder)
        verdict = Self.judge(before: before, after: after, ownerBefore: ownerBefore, ownerAfter: ownerAfter)
        return Self.problem(verdict, folder: folder, ownerBefore: ownerBefore, ownerAfter: ownerAfter)
    }

    /// For the log: each change that did not fail, with who made it.
    var reported: [String] {
        verdict.reported.map { "\($0.text): \(Self.ownerLine(ownerBefore, ownerAfter)), which saves that file by itself" }
    }

    /// For the log of a run that passed. Counts only.
    var summary: String {
        guard let before else { return "there is no \(folder.path), before or after" }
        let files = before.values.filter(\.isFile).count
        let left = verdict.reported.isEmpty ? "all" : "\(files - verdict.reported.count) of them"
        return "\(folder.path): \(before.count) name(s) at its top level, \(files) file(s), \(left) with the same contents, size and time before "
            + "and after; \(Self.ownerLine(ownerBefore, ownerAfter))"
    }

    // MARK: The person's own Darni

    /// The process that holds the engine profile in `folder`, from where the engine's own link
    /// there points ("<host>-<pid>"); nil when there is no such link, the process is gone, or it
    /// is this one. The link is read, never followed, and no file is opened.
    static func ownerProcess(of folder: URL, own: pid_t = ProcessInfo.processInfo.processIdentifier,
                             started: (pid_t) -> Int64? = SelfTestOwnerDataWatch.startTime(of:)) -> OwnerProcess? {
        let link = folder.appendingPathComponent(engineFolderName).appendingPathComponent(profileLockName).path
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link), let pid = lockHolder(target),
              pid != own, let began = started(pid) else { return nil }
        return OwnerProcess(pid: pid, started: began)
    }

    /// The process number at the end of the engine's lock target, "<host>-<pid>".
    static func lockHolder(_ target: String) -> pid_t? {
        guard let dash = target.lastIndex(of: "-") else { return nil }
        let digits = target[target.index(after: dash)...]
        guard !digits.isEmpty, digits.count <= 9, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let pid = pid_t(digits), pid > 1 else { return nil }
        return pid
    }

    /// When a process started, in microseconds since 1970; nil when there is none with that number.
    static func startTime(of pid: pid_t) -> Int64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let began = info.kp_proc.p_starttime
        return Int64(began.tv_sec) * 1_000_000 + Int64(began.tv_usec)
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
