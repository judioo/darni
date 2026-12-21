import CryptoKit
import Darwin
import Foundation
import Security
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
/// **The journal save** (security ruling 2026-12-07, RC-2026.1207-nightly.md). The person's
/// Darni also saves `sidebar.json` and `History.json` by itself, every few minutes, when it
/// journals a change that changed nothing. That save is reported and does not fail, only when
/// all of this holds:
///
/// - `sidebar.json`'s data differs in `lastFlushedSequence` and `journalPersistedTail`'s
///   `sequence` and `timestamp` and in nothing else, no sequence fell, and each new timestamp
///   lies within the run (`OwnerJournalSave` has the compare);
/// - `History.json` has the same bytes (it may have been written again);
/// - the process that holds the person's engine profile ran from before the run to after it,
///   is not this copy, and is the person's own app (`personsApp`, `personsBundleIdentifier`).
///
/// The report names the fields and their numbers before and after, and no contents. Anything
/// else in either file fails as before.
///
/// **Read-only.** Only the plain files directly in the folder are opened, for reading, through a
/// descriptor that follows no link. Folders are listed by name and never looked into: nothing
/// under `Chromium/`, the engine profile, is ever opened. The one thing read there is where the
/// link `SingletonLock` points (the engine's own note of which process holds the profile), which
/// opens no file. Nothing is written, moved, deleted or put back. Names, sizes and times are
/// reported; contents and digests never leave the process.
///
/// **One process at both looks** (security, GATE-FIX-BRIEF.md of the 2819 nightly; the
/// script's `ran_throughout`). The same process number and start time at both looks. A process
/// keeps both through an exec of another program, so the program counts as well: each look keeps
/// the path the system gives for the program (`proc_pidpath`) and the CDHash of the code it runs
/// (`runningCDHash`). That path is not fixed: Chromium's code-sign clone gives the program of
/// every running Darni a second name, a hard link in
/// `…/X/com.rearc.browser.code_sign_clone/code_sign_clone.XXXXXX/`, and the system names
/// whichever was looked up last (the person's Darni ran from one for 21 hours, 12-19 to 12-20).
/// So a path that differs is read again, and only the CDHash excuses it; a person's Darni on its
/// clone is the person's app only as the very file of `personsApp`'s program with that file's
/// CDHash (`personsAppCheck`). Nothing is excused by a bundle identifier or a process name. Both
/// suites read one table of cases (`scripts/release/tests/fixtures/ran-throughout.json`).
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

    /// The process that holds the person's engine profile. Whether two looks saw one process is
    /// `ranThroughout`'s rule, never this record's `==`, which is the record less its CDHash.
    struct OwnerProcess: Equatable {
        var pid: pid_t
        /// When it started, in microseconds since 1970: the same number later is the same process.
        var started: Int64
        /// The path of the file it runs; nil when the system does not say.
        var executable: String?
        /// The CDHash of the code it runs, as hex (`runningCDHash`); nil when the system does not
        /// say. Kept beside the path, and out of `==`.
        var cdhash: String?

        init(pid: pid_t, started: Int64, executable: String? = nil, cdhash: String? = nil) {
            self.pid = pid
            self.started = started
            self.executable = executable
            self.cdhash = cdhash
        }

        static func == (one: OwnerProcess, other: OwnerProcess) -> Bool {
            one.pid == other.pid && one.started == other.started && one.executable == other.executable
        }
    }

    /// What `ranThroughout` reads of the process again when the two looks differ in its path;
    /// tests give their own.
    struct ProcessReads {
        var started: (pid_t) -> Int64?
        var executable: (pid_t) -> String?
        var cdhash: (pid_t) -> String?
        var pause: (TimeInterval) -> Void

        static var system: ProcessReads {
            ProcessReads(started: SelfTestOwnerDataWatch.startTime(of:), executable: SelfTestOwnerDataWatch.executable(of:),
                         cdhash: SelfTestOwnerDataWatch.runningCDHash(of:), pause: { Thread.sleep(forTimeInterval: $0) })
        }
    }

    /// (device, file number) of a plain file: the same pair under two names is one file (a hard link).
    struct FileIdentity: Equatable {
        var device: UInt64
        var number: UInt64
    }

    /// One difference between two looks. `name` is nil for the folder itself.
    struct Change: Equatable {
        enum Kind: Equatable {
            /// A plain file before and after, with other bytes.
            case otherContents
            /// A plain file before and after, with the same bytes and another time or file number.
            case writtenAgain
            case other
        }

        var name: String?
        var text: String
        var kind: Kind = .other
    }

    /// What the journal save's rule needs beside the two looks at the folder.
    struct JournalLooks: Equatable {
        /// `sidebar.json` as read at each look; nil when there was no such plain file.
        var before: OwnerJournalSave.Reading?
        var after: OwnerJournalSave.Reading?
        /// The run, in seconds since 1970.
        var window: ClosedRange<TimeInterval>
        /// Why the process that holds the profile is not the person's own app; nil when it is.
        var notThePersonsApp: String?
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
    /// The folder that is watched: the person's own, named outright. Never "this copy's default
    /// folder" (`ShellDataLocation.defaultRoot`), which in a verify copy is the copy's own: the
    /// watch would have moved there without a word and the person's folder would have gone
    /// unwatched (the same slip as the defaults watch, security/PRE-verify-bundle-identifier.md, 8).
    static var personsFolder: URL { ShellDataLocation.personRoot }
    /// The engine's own link in its profile folder, to "<host>-<pid>" of the process that holds it.
    static let profileLockName = "SingletonLock"
    /// The files a running Darni saves by itself while another app's windows come and go.
    static let filesOfARunningDarni: Set<String> = ["window-session.json", "sync-state.json"]
    /// Written beside the sidebar by the person's Darni at each save; with the same bytes it is
    /// reported, not failed.
    static let historyFileName = "History.json"
    /// Where the person's own Darni is installed, and what it calls itself (the bundle kept its
    /// first name and identifier through the rename).
    static let personsApp = "/Applications/ReArc.app"
    static let personsBundleIdentifier = BundleIdentity.productIdentifier
    /// How often a path that differs is read again, and how far apart: the script's `RE_READS`
    /// and `RE_READ_PAUSE` (running_program.py).
    static let reReads = 3
    static let reReadPause: TimeInterval = 0.05

    let folder: URL
    private let before: Snapshot
    private let ownerBefore: OwnerProcess?
    private let owner: (URL) -> OwnerProcess?
    private let personsAppProblem: (OwnerProcess?) -> (why: String?, note: String?)
    private let reads: ProcessReads
    private let clock: () -> Date
    /// Just before the first look.
    private let began: Date
    private let sidebarBefore: OwnerJournalSave.Reading?
    private(set) var verdict = Verdict()
    private(set) var ownerAfter: OwnerProcess?
    /// `ranThroughout`'s answer at the last look; nil before it.
    private(set) var sameProcess: Bool?
    /// What `personsAppCheck` says of the person's Darni at the last look, for the log.
    private var personsAppNote: String?

    /// Takes the folder as it is now, and which process holds the person's engine profile
    /// (`owner`), whether that is the person's own app (`personsApp`: why not, or nil, and a
    /// note), what is read of that process again (`reads`) and the time (`clock`); tests give
    /// their own.
    init(folder: URL = SelfTestOwnerDataWatch.personsFolder, owner: @escaping (URL) -> OwnerProcess? = { SelfTestOwnerDataWatch.ownerProcess(of: $0) },
         personsApp: @escaping (OwnerProcess?) -> (why: String?, note: String?) = { SelfTestOwnerDataWatch.personsAppCheck($0) },
         reads: ProcessReads = .system, clock: @escaping () -> Date = { Date() }) {
        self.folder = folder
        self.owner = owner
        personsAppProblem = personsApp
        self.reads = reads
        self.clock = clock
        began = clock()
        before = Self.snapshot(of: folder)
        sidebarBefore = Self.journalReading(in: folder, of: before)
        ownerBefore = owner(folder)
        ownerAfter = ownerBefore
    }

    // MARK: Where this launch keeps its own files

    /// Why this launch must not run at all: its data root is the person's folder, or inside it.
    /// Nil for a launch on a folder of its own.
    static func rootProblem(root: URL = ShellDataLocation.root, place: ShellDataLocation.Place = ShellDataLocation.place,
                            personRoot: URL = SelfTestOwnerDataWatch.personsFolder) -> String? {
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
        case .verifyCopy: why = "a verify copy's own default folder"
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
                    found.append(Change(name: name, text: "\(label) has other contents (\(old.size) → \(new.size) bytes, written at \(clock(new.modified)))",
                                        kind: old.digest != nil && new.digest != nil ? .otherContents : .other))
                } else if old.modified != new.modified || old.fileNumber != new.fileNumber {
                    found.append(Change(name: name, text: "\(label) was written again with the same contents (\(new.size) bytes, at \(clock(new.modified)))",
                                        kind: new.digest != nil ? .writtenAgain : .other))
                }
            }
            return found
        }
    }

    /// Whether the process that held the person's engine profile before the run still holds it.
    /// The same process number and start time at both looks, and then:
    /// - a CDHash at either look that differs from the other look's (or is missing there) fails:
    ///   another program, run by an exec in the same process;
    /// - the same path is the same process;
    /// - another path is read again, `reReads` times `reReadPause` apart. A read that gives the
    ///   first look's path again, while the start time is still the same, is the same process.
    ///   Otherwise the CDHash now must equal the first look's (and the start time still be the
    ///   same): the same code, whatever its path says. Without a CDHash at the first look it fails.
    static func ranThroughout(_ before: OwnerProcess?, _ after: OwnerProcess?, reads: ProcessReads = .system) -> Bool {
        guard let before, let after, before.pid == after.pid, before.started > 0, before.started == after.started else { return false }
        let pid = before.pid
        let was = given(before.cdhash)
        if was != nil || given(after.cdhash) != nil, was != given(after.cdhash) { return false }
        let path = given(before.executable)
        if let path, path == after.executable { return true }
        if let path {
            // No path at the first look: nothing a re-read could match, so no pauses (the
            // script's read_again does the same).
            for _ in 0..<reReads {
                reads.pause(reReadPause)
                if reads.executable(pid) == path { return reads.started(pid) == before.started }
            }
        }
        guard let was else { return false }
        return reads.cdhash(pid) == was && reads.started(pid) == before.started
    }

    /// Nil for nothing or an empty text.
    private static func given(_ text: String?) -> String? {
        text?.isEmpty == false ? text : nil
    }

    /// Sorts the changes (`darniRan`: `ranThroughout`'s answer, when the caller has it).
    /// Reported, while the person's Darni ran throughout: one of
    /// `filesOfARunningDarni` that is still a plain file (or is none yet, or no more); and, with
    /// `journal` and the person's own app, `sidebar.json` changed in its journal's three numbers
    /// alone and `History.json` written again with the same bytes. All else fails.
    static func judge(before: Snapshot, after: Snapshot, ownerBefore: OwnerProcess?, ownerAfter: OwnerProcess?,
                      journal: JournalLooks? = nil, darniRan: Bool? = nil) -> Verdict {
        var verdict = Verdict()
        let darniRan = darniRan ?? ranThroughout(ownerBefore, ownerAfter)
        for change in changes(before: before, after: after) {
            let plain = change.name.map { name in
                [before?[name], after?[name]].compactMap { $0 }.allSatisfy(\.isFile)
            } ?? false
            if darniRan, plain, let name = change.name, filesOfARunningDarni.contains(name) {
                verdict.reported.append(change)
            } else if change.name == OwnerJournalSave.fileName, change.kind == .otherContents {
                switch journalSave(change, before: before, after: after, darniRan: darniRan, journal: journal) {
                case .journalOnly(let fields):
                    verdict.reported.append(Change(name: change.name, text: change.text + ", in its journal's numbers only (\(fields))", kind: change.kind))
                case .other(let why):
                    verdict.failures.append(Change(name: change.name, text: change.text + "; not the journal save of the person's Darni: \(why)", kind: change.kind))
                }
            } else if darniRan, plain, change.name == historyFileName, change.kind == .writtenAgain, let journal, journal.notThePersonsApp == nil {
                verdict.reported.append(change)
            } else {
                verdict.failures.append(change)
            }
        }
        return verdict
    }

    /// Whether a change to `sidebar.json`'s bytes is the journal save and nothing else.
    static func journalSave(_ change: Change, before: Snapshot, after: Snapshot, darniRan: Bool, journal: JournalLooks?) -> OwnerJournalSave.Verdict {
        guard darniRan else { return .other("no Darni of the person's ran from before the run to after it") }
        guard let journal else { return .other("the file was not read as JSON") }
        if let why = journal.notThePersonsApp { return .other(why) }
        // The digests are of the bytes each look judged: a save between the watch's read and
        // this rule's read of the same look is another file than the one compared.
        switch journal.before {
        case .look(let was)?:
            guard was.fileDigest == before?[OwnerJournalSave.fileName]?.digest else { return .other("it changed while the first look read it") }
        case .unreadable(let why)?: return .other("at the first look \(why)")
        case nil: return .other("the first look did not read it")
        }
        switch journal.after {
        case .look(let now)?:
            guard now.fileDigest == after?[OwnerJournalSave.fileName]?.digest else { return .other("it changed while the last look read it") }
        case .unreadable(let why)?: return .other("at the last look \(why)")
        case nil: return .other("the last look did not read it")
        }
        return OwnerJournalSave.judge(before: journal.before, after: journal.after, window: journal.window)
    }

    /// `sidebar.json` in `folder` as the journal save's rule reads it; nil when the look found
    /// no such plain file with a digest.
    static func journalReading(in folder: URL, of snapshot: Snapshot) -> OwnerJournalSave.Reading? {
        guard let entry = snapshot?[OwnerJournalSave.fileName], entry.isFile, entry.digest != nil else { return nil }
        return OwnerJournalSave.read(fileAt: folder.appendingPathComponent(OwnerJournalSave.fileName).path)
    }

    /// What is known of the person's own Darni over the run, for the log and for a failure.
    /// `same` is `ranThroughout`'s answer (the two records compared, CDHash too, when not given).
    static func ownerLine(_ before: OwnerProcess?, _ after: OwnerProcess?, same: Bool? = nil) -> String {
        let same = same ?? (before != nil && before == after && before?.cdhash == after?.cdhash)
        switch (before, after) {
        case (nil, nil):
            return "no Darni of the person's was running, before or after"
        case (let was?, _) where same:
            return "the person's Darni (pid \(was.pid)) ran from before the run to after it"
        case let (was?, nil):
            return "the person's Darni (pid \(was.pid)) ended during the run"
        case let (nil, now?):
            return "a Darni of the person's (pid \(now.pid)) started during the run"
        case let (was?, now?) where was.pid == now.pid && was.started == now.started:
            return "the person's Darni (pid \(was.pid), the same start time) runs another program than at the first look, or one that "
                + "could not be checked (CDHash \(short(was.cdhash)), then \(short(now.cdhash)))"
        case let (was?, now?):
            return "the person's Darni was started again during the run (pid \(was.pid), then \(now.pid))"
        }
    }

    /// A CDHash's first eight digits, for the log.
    static func short(_ cdhash: String?) -> String {
        given(cdhash).map { "\($0.prefix(8))…" } ?? "unread"
    }

    /// Why the run fails, or nil when nothing failed.
    static func problem(_ verdict: Verdict, folder: URL, ownerBefore: OwnerProcess?, ownerAfter: OwnerProcess?, same: Bool? = nil) -> String? {
        guard !verdict.failures.isEmpty else { return nil }
        let allowed = filesOfARunningDarni.sorted().joined(separator: " and ")
        return "the person's data folder \(folder.path) changed during the self-test (\(verdict.failures.map(\.text).joined(separator: "; "))): "
            + "a self-test writes only to its own data root (security QD-01). Only \(allowed) may change, and the sidebar's journal numbers "
            + "(\(OwnerJournalSave.lastFlushedKey), \(OwnerJournalSave.tailKey) \(OwnerJournalSave.sequenceKey) and \(OwnerJournalSave.timestampKey)) "
            + "with the history file written again unchanged, and only while the "
            + "person's own Darni runs throughout; \(ownerLine(ownerBefore, ownerAfter, same: same)). Nothing was put back"
    }

    /// The second look. Nil when nothing failed; else why the run fails. `reported` then has the
    /// changes that are the person's own Darni's.
    func finish() -> String? {
        let after = Self.snapshot(of: folder)
        let sidebarAfter = Self.journalReading(in: folder, of: after)
        ownerAfter = owner(folder)
        let ended = clock()
        let same = Self.ranThroughout(ownerBefore, ownerAfter, reads: reads)
        sameProcess = same
        let persons = personsAppProblem(ownerAfter)
        personsAppNote = persons.note
        let journal = JournalLooks(before: sidebarBefore, after: sidebarAfter,
                                   window: began.timeIntervalSince1970...max(began.timeIntervalSince1970, ended.timeIntervalSince1970),
                                   notThePersonsApp: persons.why)
        verdict = Self.judge(before: before, after: after, ownerBefore: ownerBefore, ownerAfter: ownerAfter, journal: journal, darniRan: same)
        return Self.problem(verdict, folder: folder, ownerBefore: ownerBefore, ownerAfter: ownerAfter, same: same)
    }

    /// The person's Darni over the run, with what `personsAppCheck` noted of it (its clone).
    private var who: String {
        Self.ownerLine(ownerBefore, ownerAfter, same: sameProcess) + (sameProcess == true ? personsAppNote.map { ", \($0)" } ?? "" : "")
    }

    /// For the log: each change that did not fail, with who made it.
    var reported: [String] {
        verdict.reported.map { "\($0.text): \(who), which saves that file by itself" }
    }

    /// For the log of a run that passed. Counts only.
    var summary: String {
        guard let before else { return "there is no \(folder.path), before or after" }
        let files = before.values.filter(\.isFile).count
        let left = verdict.reported.isEmpty ? "all" : "\(files - verdict.reported.count) of them"
        return "\(folder.path): \(before.count) name(s) at its top level, \(files) file(s), \(left) with the same contents, size and time before "
            + "and after; \(who)"
    }

    // MARK: The person's own Darni

    /// The process that holds the engine profile in `folder`, from where the engine's own link
    /// there points ("<host>-<pid>"); nil when there is no such link, the process is gone, or it
    /// is this one. The link is read, never followed, and no file is opened.
    static func ownerProcess(of folder: URL, own: pid_t = ProcessInfo.processInfo.processIdentifier,
                             started: (pid_t) -> Int64? = SelfTestOwnerDataWatch.startTime(of:),
                             executable: (pid_t) -> String? = SelfTestOwnerDataWatch.executable(of:),
                             cdhash: (pid_t) -> String? = SelfTestOwnerDataWatch.runningCDHash(of:)) -> OwnerProcess? {
        let link = folder.appendingPathComponent(engineFolderName).appendingPathComponent(profileLockName).path
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link), let pid = lockHolder(target),
              pid != own, let began = started(pid) else { return nil }
        return OwnerProcess(pid: pid, started: began, executable: executable(pid), cdhash: cdhash(pid))
    }

    /// The path of the file a process runs; nil when there is no such process or the system
    /// does not say.
    static func executable(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The CDHash of the code a running process runs, as hex; nil when there is no such process,
    /// or the system does not vouch for it. The Security framework finds the process's code by its
    /// pid (`SecCodeCopyGuestWithAttributes`); `SecCodeCheckValidity` then holds only when the
    /// kernel marks the process valid and the CDHash the kernel holds for it is that of the code
    /// on disk the framework found; `kSecCodeInfoUnique` is that CDHash. For a running process the
    /// check takes milliseconds and does not hash the bundle's sealed resources (checked
    /// 2026-12-20: it passes for a process whose bundle has a sealed resource changed, where the
    /// static check fails), so a code-sign clone, which holds few of them, still gives its CDHash.
    /// The flags that skip those checks are refused for a running process (errSecCSInvalidFlags).
    /// Nothing is opened for writing and the process is not signalled.
    static func runningCDHash(of pid: pid_t) -> String? {
        var found: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary, [], &found) == errSecSuccess,
              let code = found,
              SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        var onDisk: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk else { return nil }
        return uniqueHashes(of: onDisk).unique
    }

    /// The CDHash of every code directory signed into the file at `path` (every hash type, and
    /// every slice of a universal file), as hex. The kernel holds one of them for a process that
    /// runs the file. Empty when it is no plain file (a link is not followed) or has no signature.
    /// The signature is not checked here: `runningCDHash` checked the running code.
    static func cdhashesOnDisk(of path: String) -> Set<String> {
        guard fileIdentity(of: path) != nil else { return [] }
        let url = URL(fileURLWithPath: path) as CFURL
        var found = Set<String>()
        for offset in sliceOffsets(of: path) {
            var code: SecStaticCode?
            let attributes = offset.map { [kSecCodeAttributeUniversalFileOffset: NSNumber(value: $0)] as CFDictionary }
            guard SecStaticCodeCreateWithPathAndAttributes(url, [], attributes ?? ([:] as CFDictionary), &code) == errSecSuccess, let code else { continue }
            let hashes = uniqueHashes(of: code)
            found.formUnion(hashes.all)
        }
        return found
    }

    /// `kSecCodeInfoUnique` (the CDHash) and `kSecCodeInfoCdHashes` (one for each hash type) of a code.
    private static func uniqueHashes(of code: SecStaticCode) -> (unique: String?, all: Set<String>) {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &information) == errSecSuccess, let info = information as NSDictionary? else { return (nil, []) }
        let unique = (info[kSecCodeInfoUnique] as? Data).flatMap(cdhashText)
        var all = Set((info[kSecCodeInfoCdHashes] as? [Data] ?? []).compactMap(cdhashText))
        if let unique { all.insert(unique) }
        return (unique, all)
    }

    private static func cdhashText(_ data: Data) -> String? {
        data.count == 20 ? data.map { String(format: "%02x", $0) }.joined() : nil
    }

    /// Where each slice of a universal file starts; `[nil]` (the file as the system picks it)
    /// for any other file. The header is read through a descriptor that follows no link.
    static func sliceOffsets(of path: String) -> [Int?] {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return [nil] }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let head = try? handle.read(upToCount: 8 + 64 * 32), head.count >= 8 else { return [nil] }
        let bytes = [UInt8](head)
        func word(_ at: Int) -> UInt32 { bytes[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        func long(_ at: Int) -> UInt64 { bytes[at..<at + 8].reduce(0) { $0 << 8 | UInt64($1) } }
        let magic = word(0), count = Int(word(4))
        guard magic == 0xCAFE_BABE || magic == 0xCAFE_BABF, (1...64).contains(count) else { return [nil] }
        let size = magic == 0xCAFE_BABF ? 32 : 20
        guard bytes.count >= 8 + count * size else { return [nil] }
        return (0..<count).map { index in
            let at = 8 + index * size + 8
            return Int(magic == 0xCAFE_BABF ? long(at) : UInt64(word(at)))
        }
    }

    /// (device, file number) of the plain file at `path`, from `lstat`; nil for a link, anything
    /// that is not a plain file, or nothing.
    static func fileIdentity(of path: String) -> FileIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), number: UInt64(info.st_ino))
    }

    /// `bundle`/Contents/MacOS/<CFBundleExecutable>, from its Info.plist; nil when it names none
    /// that is a plain name.
    static func mainExecutable(ofAppAt bundle: String) -> String? {
        guard let name = NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist")?["CFBundleExecutable"] as? String,
              !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        return bundle + "/Contents/MacOS/" + name
    }

    /// Whether a process whose program the system names `path` runs the file `program`: `path`
    /// is that very file (another name of it, such as the code-sign clone's hard link), and the
    /// code it runs is that file's (`running`, its CDHash, is one signed into the file). Both are
    /// facts of the process and the file, never a name the process chose; a copy of the same
    /// build runs the same code, and only the file tells it apart.
    static func runsTheFile(path: String, program: String?, running: String?, fileIdentity: (String) -> FileIdentity?,
                            cdhashesOnDisk: (String) -> Set<String>) -> Bool {
        guard let program, let here = fileIdentity(path), here == fileIdentity(program), let running = given(running) else { return false }
        return cdhashesOnDisk(program).contains(running)
    }

    /// Why `process` is not the person's own Darni (nil when it is), and a note for the log. It is
    /// when it runs from `app`, that bundle calls itself `identifier`, and it is not a process of
    /// this copy (`ownBundle`). It runs from `app` when its program's path is in
    /// `app`/Contents/MacOS/, or is another name of `app`'s main program file (the same file)
    /// while its CDHash is that file's on disk (`runsTheFile`); the note then says so. The bundle
    /// identifier is a condition more, never the only one.
    static func personsAppCheck(_ process: OwnerProcess?, app: String = SelfTestOwnerDataWatch.personsApp,
                                identifier: String = SelfTestOwnerDataWatch.personsBundleIdentifier,
                                ownBundle: String = Bundle.main.bundlePath,
                                bundleIdentifier: (String) -> String? = SelfTestOwnerDataWatch.bundleIdentifier(ofAppAt:),
                                mainExecutable: (String) -> String? = SelfTestOwnerDataWatch.mainExecutable(ofAppAt:),
                                fileIdentity: (String) -> FileIdentity? = SelfTestOwnerDataWatch.fileIdentity(of:),
                                cdhashesOnDisk: (String) -> Set<String> = SelfTestOwnerDataWatch.cdhashesOnDisk(of:)) -> (why: String?, note: String?) {
        guard let process else { return ("no process holds the person's engine profile", nil) }
        let who = "the process that holds the person's engine profile (pid \(process.pid))"
        guard let path = given(process.executable) else { return ("\(who) does not say what it runs", nil) }
        var note: String?
        if !path.hasPrefix(app + "/Contents/MacOS/") {
            guard runsTheFile(path: path, program: mainExecutable(app), running: process.cdhash, fileIdentity: fileIdentity, cdhashesOnDisk: cdhashesOnDisk) else {
                return ("\(who) does not run from \(app) (its program is \(path), which is not \(app)'s program file with the CDHash on disk)", nil)
            }
            note = "running \(app)'s program under another name (\(path): the same file, and the CDHash \(short(process.cdhash)) of that file on disk)"
        }
        let own = ownBundle.hasSuffix("/") ? ownBundle : ownBundle + "/"
        guard !path.hasPrefix(own) else { return ("\(who) is one of this copy's", nil) }
        guard bundleIdentifier(app) == identifier else { return ("\(app) does not call itself \(identifier)", nil) }
        return (nil, note)
    }

    /// `personsAppCheck`'s why alone.
    static func whyNotThePersonsApp(_ process: OwnerProcess?, app: String = SelfTestOwnerDataWatch.personsApp,
                                    identifier: String = SelfTestOwnerDataWatch.personsBundleIdentifier,
                                    ownBundle: String = Bundle.main.bundlePath,
                                    bundleIdentifier: (String) -> String? = SelfTestOwnerDataWatch.bundleIdentifier(ofAppAt:),
                                    mainExecutable: (String) -> String? = SelfTestOwnerDataWatch.mainExecutable(ofAppAt:),
                                    fileIdentity: (String) -> FileIdentity? = SelfTestOwnerDataWatch.fileIdentity(of:),
                                    cdhashesOnDisk: (String) -> Set<String> = SelfTestOwnerDataWatch.cdhashesOnDisk(of:)) -> String? {
        personsAppCheck(process, app: app, identifier: identifier, ownBundle: ownBundle, bundleIdentifier: bundleIdentifier,
                        mainExecutable: mainExecutable, fileIdentity: fileIdentity, cdhashesOnDisk: cdhashesOnDisk).why
    }

    /// `CFBundleIdentifier` of the app at `path`, from its Info.plist.
    static func bundleIdentifier(ofAppAt path: String) -> String? {
        NSDictionary(contentsOfFile: path + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String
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
