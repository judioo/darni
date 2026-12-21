import CryptoKit
import SidebarModel
import XCTest
@testable import ReArc

/// Security QD-01: the self-test reads the person's data folder before and
/// after the run (top-level names; each file's size, time, file number and
/// SHA-256). A change fails the run, but for the two files a running Darni
/// of the person's saves by itself, which are reported. These tests use a
/// folder of their own that looks like one; the real folder is never read here.
final class SelfTestOwnerDataWatchTests: XCTestCase {
    private typealias Watch = SelfTestOwnerDataWatch

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Chromium/Default", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Favicons", isDirectory: true), withIntermediateDirectories: true)
        try Data("{\"spaces\":[]}".utf8).write(to: url.appendingPathComponent("sidebar.json"))
        try Data("{\"windows\":[]}".utf8).write(to: url.appendingPathComponent("window-session.json"))
        try Data("{\"enabled\":false}".utf8).write(to: url.appendingPathComponent("sync-state.json"))
        try Data("2026-12-03T18:01:02Z debugger attach extension=abc tab=T session=1\n".utf8).write(to: url.appendingPathComponent("debugger.log"))
        try Data("state".utf8).write(to: url.appendingPathComponent("Chromium/Local State"))
        try Data("cookies".utf8).write(to: url.appendingPathComponent("Chromium/Default/Cookies"))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The person's Darni, as the watch is told of it: a process and when it started.
    private final class Owner {
        var process: Watch.OwnerProcess?
        init(_ process: Watch.OwnerProcess?) { self.process = process }
    }

    private static let darni = Watch.OwnerProcess(pid: 99266, started: 1_796_343_329_000_000, executable: personsExecutable)
    static let personsExecutable = "/Applications/ReArc.app/Contents/MacOS/ReArc"

    /// No process is read here: a process gone, and pauses not waited.
    static let nothingRead = SelfTestOwnerDataWatch.ProcessReads(started: { _ in nil }, executable: { _ in nil }, cdhash: { _ in nil }, pause: { _ in })

    private func watch(_ folder: URL, owner: Owner = Owner(nil), reads: Watch.ProcessReads = SelfTestOwnerDataWatchTests.nothingRead) -> Watch {
        Watch(folder: folder, owner: { _ in owner.process }, reads: reads)
    }

    private func rewrite(_ name: String, in folder: URL, _ text: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: [.atomic])
    }

    // MARK: A folder left alone, and a write by the run

    func testAFolderLeftAloneIsNoProblem() throws {
        let folder = try folder()
        let watch = watch(folder)
        XCTAssertNil(watch.finish())
        XCTAssertEqual(watch.reported, [])
        XCTAssertTrue(watch.summary.contains("6 name(s) at its top level, 4 file(s), all with the same contents"), watch.summary)
        XCTAssertTrue(watch.summary.contains("no Darni of the person's was running"), watch.summary)
        let beside = self.watch(folder, owner: Owner(Self.darni))
        XCTAssertNil(beside.finish(), "a Darni running is no fault by itself")
        XCTAssertTrue(beside.summary.contains("the person's Darni (pid 99266) ran from before the run to after it"), beside.summary)
    }

    /// What happened until 2026-12-04: thirteen lines appended to the person's debugger.log.
    func testAnAppendedLogLineFailsTheRunEvenBesideARunningDarni() throws {
        for owner in [Owner(nil), Owner(Self.darni)] {
            let folder = try folder()
            let watch = watch(folder, owner: owner)
            let file = folder.appendingPathComponent("debugger.log")
            let was = try Data(contentsOf: file).count
            let line = Data("2026-12-04T08:55:12Z debugger attach extension=hcpfgimmhnfcdifeelpokgedjohbkjmk tab=Q session=1\n".utf8)
            let handle = try FileHandle(forWritingTo: file)
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.close()
            let problem = try XCTUnwrap(watch.finish())
            XCTAssertTrue(problem.contains("\"debugger.log\" has other contents (\(was) → \(was + line.count) bytes"), problem)
            XCTAssertTrue(problem.contains("security QD-01") && problem.contains("Nothing was put back"), problem)
            XCTAssertTrue(problem.contains("Only sync-state.json and window-session.json may change"), problem)
            XCTAssertFalse(problem.contains("sidebar.json"), "only what changed is named: \(problem)")
            XCTAssertFalse(problem.contains("hcpfgimmhnfcdifeelpokgedjohbkjmk"), "never a file's contents")
            XCTAssertEqual(watch.reported, [])
        }
    }

    /// Other bytes of the same length, with the file's time put back: only the contents tell.
    func testOtherContentsOfTheSameSizeAndTimeFailTheRun() throws {
        let folder = try folder()
        let file = folder.appendingPathComponent("sidebar.json")
        let time = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        let watch = watch(folder, owner: Owner(Self.darni))
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("{\"spaces\":[7}".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("\"sidebar.json\" has other contents (13 → 13 bytes"), problem)
    }

    func testANewNameAndAMissingNameFailTheRun() throws {
        let folder = try folder()
        let watch = watch(folder, owner: Owner(Self.darni))
        try Data("x".utf8).write(to: folder.appendingPathComponent("scripting.log"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Logs", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("sidebar.json"))
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("\"Logs\" is new") && problem.contains("\"scripting.log\" is new (1 bytes") && problem.contains("\"sidebar.json\" is gone"), problem)
    }

    func testTheFolderItselfMadeOrGone() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-watch-none-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: missing) }
        let watch = watch(missing, owner: Owner(Self.darni))
        XCTAssertNil(watch.finish())
        XCTAssertTrue(watch.summary.contains("there is no"), watch.summary)
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        XCTAssertTrue(try XCTUnwrap(watch.finish()).contains("the folder itself was made"))

        let folder = try folder()
        let second = self.watch(folder, owner: Owner(Self.darni))
        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(try XCTUnwrap(second.finish()).contains("the folder itself is gone"))
    }

    // MARK: The two files a running Darni saves by itself

    /// Security MERGE-2bc5a20fe..cdf447605, decision 1: reported in the run's log, not failed.
    func testTheTwoFilesOfARunningDarniAreReportedNotFailed() throws {
        let folder = try folder()
        let session = folder.appendingPathComponent("window-session.json")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_000_000)], ofItemAtPath: session.path)
        let watch = watch(folder, owner: Owner(Self.darni))
        try rewrite("window-session.json", in: folder, "{\"windows\":[]}")           // the same bytes, as at 12:56:10
        try rewrite("sync-state.json", in: folder, "{\"enabled\":false,\"token\":1}")
        XCTAssertNil(watch.finish())
        XCTAssertEqual(watch.reported.count, 2)
        XCTAssertTrue(watch.reported[0].hasPrefix("\"sync-state.json\" has other contents (17 → 27 bytes, written at "), watch.reported[0])
        XCTAssertTrue(watch.reported[1].hasPrefix("\"window-session.json\" was written again with the same contents (14 bytes, at "), watch.reported[1])
        for line in watch.reported {
            XCTAssertTrue(line.hasSuffix("the person's Darni (pid 99266) ran from before the run to after it, which saves that file by itself"), line)
        }
        XCTAssertTrue(watch.summary.contains("4 file(s), 2 of them with the same contents"), watch.summary)
    }

    func testThoseTwoFilesFailWhenNoDarniOfThePersonsWasRunning() throws {
        let folder = try folder()
        let watch = watch(folder)
        try rewrite("window-session.json", in: folder, "{\"windows\":[]}")
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("\"window-session.json\" was written again with the same contents"), problem)
        XCTAssertTrue(problem.contains("no Darni of the person's was running, before or after"), problem)
        XCTAssertEqual(watch.reported, [])
    }

    /// "Alive for the whole run": the same process before and after. One that ended, started
    /// during the run, or was started again is not that.
    func testThoseTwoFilesFailWhenThePersonsDarniDidNotRunThroughout() throws {
        let again = Watch.OwnerProcess(pid: 99266, started: Self.darni.started + 60_000_000)
        let other = Watch.OwnerProcess(pid: 4711, started: Self.darni.started + 60_000_000)
        let cases: [(Watch.OwnerProcess?, Watch.OwnerProcess?, String)] = [
            (Self.darni, nil, "the person's Darni (pid 99266) ended during the run"),
            (nil, Self.darni, "a Darni of the person's (pid 99266) started during the run"),
            (Self.darni, other, "the person's Darni was started again during the run (pid 99266, then 4711)"),
            (Self.darni, again, "the person's Darni was started again during the run (pid 99266, then 99266)"),
        ]
        for (before, after, said) in cases {
            let folder = try folder()
            let owner = Owner(before)
            let watch = watch(folder, owner: owner)
            owner.process = after
            try rewrite("sync-state.json", in: folder, "{\"enabled\":true}")
            let problem = try XCTUnwrap(watch.finish(), said)
            XCTAssertTrue(problem.contains("\"sync-state.json\" has other contents") && problem.contains(said), problem)
            XCTAssertEqual(watch.reported, [])
        }
        XCTAssertTrue(Watch.ranThroughout(Self.darni, Self.darni, reads: Self.nothingRead))
        XCTAssertFalse(Watch.ranThroughout(nil, nil, reads: Self.nothingRead))
    }

    /// Beside a running Darni, another file's change still fails, and the two files are still only said.
    func testAnyOtherChangeFailsBesideTheTwoFiles() throws {
        let folder = try folder()
        let watch = watch(folder, owner: Owner(Self.darni))
        try rewrite("window-session.json", in: folder, "{\"windows\":[1]}")
        try rewrite("sidebar.json", in: folder, "{\"spaces\":[1]}")
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("\"sidebar.json\" has other contents"), problem)
        XCTAssertFalse(problem.contains("\"window-session.json\""), "not among the failures: \(problem)")
        XCTAssertEqual(watch.reported.count, 1)
    }

    /// One of the two names that is no plain file any more (a link, a folder) is not a save of Darni's.
    func testOneOfTheTwoNamesThatIsNoPlainFileFails() throws {
        let folder = try folder()
        let watch = watch(folder, owner: Owner(Self.darni))
        let file = folder.appendingPathComponent("sync-state.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: folder.appendingPathComponent("sidebar.json"))
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("\"sync-state.json\" is no longer the kind of thing it was"), problem)
        XCTAssertEqual(watch.reported, [])
    }

    func testOnlyThoseTwoNames() {
        XCTAssertEqual(Watch.filesOfARunningDarni, ["window-session.json", "sync-state.json"])
    }

    // MARK: What is read

    /// Security's condition: top-level files only, and nothing under `Chromium/` is ever opened.
    func testOnlyPlainFilesDirectlyInTheFolderAreRead() throws {
        let folder = try folder()
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("linked.json"),
                                                   withDestinationURL: folder.appendingPathComponent("Chromium/Local State"))
        var read: [String] = []
        let snapshot = try XCTUnwrap(Watch.snapshot(of: folder) { path in
            read.append(path)
            return Watch.digest(ofFileAt: path)
        })
        XCTAssertEqual(read.sorted(), ["debugger.log", "sidebar.json", "sync-state.json", "window-session.json"].map { folder.appendingPathComponent($0).path })
        XCTAssertFalse(read.contains { $0.contains("/Chromium") })
        XCTAssertEqual(snapshot["Chromium"]?.isFile, false)
        XCTAssertNil(try XCTUnwrap(snapshot["Chromium"]).digest)
        XCTAssertNil(try XCTUnwrap(snapshot["linked.json"]).digest, "a link is listed, never followed")
        XCTAssertEqual(snapshot["sidebar.json"]?.digest, SHA256.hash(data: Data("{\"spaces\":[]}".utf8)).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(snapshot["sidebar.json"]?.size, 13)
    }

    /// Whatever the engine profile's name is, it is not read: a plain file called `Chromium` too.
    func testThePlainFileNamedAsTheEngineFolderIsNotReadEither() throws {
        let folder = try folder()
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Chromium"))
        try Data("not a folder".utf8).write(to: folder.appendingPathComponent("Chromium"))
        var read: [String] = []
        let snapshot = try XCTUnwrap(Watch.snapshot(of: folder) { path in
            read.append((path as NSString).lastPathComponent)
            return "digest"
        })
        XCTAssertFalse(read.contains("Chromium"))
        XCTAssertEqual(snapshot["Chromium"]?.isFile, true)
        XCTAssertNil(try XCTUnwrap(snapshot["Chromium"]).digest)
    }

    /// What is inside a folder is not judged, and with the folder unreadable the watch works the same.
    func testWhatIsInsideAFolderIsNotLookedAt() throws {
        let folder = try folder()
        let watch = watch(folder)
        try Data("other".utf8).write(to: folder.appendingPathComponent("Chromium/Local State"), options: [.atomic])
        try Data("icon".utf8).write(to: folder.appendingPathComponent("Favicons/example.png"))
        XCTAssertNil(watch.finish())

        let engine = folder.appendingPathComponent("Chromium").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: engine)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: engine) }
        let closed = self.watch(folder)
        XCTAssertNil(closed.finish(), "nothing under the engine profile had to be opened")
    }

    /// Reading leaves every file as it was.
    func testTheWatchOnlyReads() throws {
        let folder = try folder()
        func facts() throws -> [String: [FileAttributeKey: NSObject]] {
            var all: [String: [FileAttributeKey: NSObject]] = [:]
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) + ["."] {
                let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                all[name] = [.modificationDate: attributes[.modificationDate] as! NSDate, .size: attributes[.size] as! NSNumber,
                             .systemFileNumber: attributes[.systemFileNumber] as! NSNumber, .posixPermissions: attributes[.posixPermissions] as! NSNumber]
            }
            return all
        }
        let before = try facts()
        let watch = watch(folder, owner: Owner(Self.darni))
        XCTAssertNil(watch.finish())
        XCTAssertEqual(try facts(), before)
    }

    func testANameWithControlCharactersStaysOnOneLine() {
        XCTAssertEqual(Watch.printable("a\nb\u{1b}[0m"), "a?b?[0m")
    }

    // MARK: The person's own Darni

    /// The process that holds the person's engine profile, from the engine's own link there.
    func testThePersonsDarniIsTheProcessTheProfilesLockNames() throws {
        let folder = try folder()
        let lock = folder.appendingPathComponent("Chromium/SingletonLock")
        XCTAssertNil(Watch.ownerProcess(of: folder), "no lock: no Darni holds the profile")
        try FileManager.default.createSymbolicLink(atPath: lock.path, withDestinationPath: "MacBook-Pro.local-99266")
        XCTAssertEqual(Watch.ownerProcess(of: folder, own: 1, started: { $0 == 99266 ? 42 : nil }, executable: { _ in nil }, cdhash: { _ in nil }),
                       Watch.OwnerProcess(pid: 99266, started: 42))
        XCTAssertNil(Watch.ownerProcess(of: folder, own: 1, started: { _ in nil }), "a lock left by a process that is gone")
        XCTAssertNil(Watch.ownerProcess(of: folder, own: 99266, started: { _ in 42 }), "never this process itself")
        // A real process: this one's parent runs through the whole test, and has one start time.
        let parent = getppid()
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createSymbolicLink(atPath: lock.path, withDestinationPath: "host-\(parent)")
        let first = try XCTUnwrap(Watch.ownerProcess(of: folder))
        XCTAssertEqual(first.pid, parent)
        XCTAssertGreaterThan(first.started, 0)
        XCTAssertEqual(Watch.ownerProcess(of: folder), first, "the same process later is the same")
        XCTAssertNil(Watch.startTime(of: 0x3FFF_FFF0), "no such process")
    }

    func testTheLocksTargetIsReadStrictly() {
        XCTAssertEqual(Watch.lockHolder("MacBook-Pro-Widi.local-99266"), 99266)
        XCTAssertEqual(Watch.lockHolder("a-b-c-17"), 17)
        for target in ["nodash", "host-", "host-12x", "host-1", "host-0", "host-9999999999", "host-१२", ""] {
            XCTAssertNil(Watch.lockHolder(target), target)
        }
    }

    // MARK: The launch's own data root

    func testASelfTestOnThePersonsFolderDoesNotRun() {
        let person = URL(fileURLWithPath: "/Users/someone/Library/Application Support/ReArc", isDirectory: true)
        let own = URL(fileURLWithPath: "/private/var/folders/xx/T/darni-data-77-ABCD1234", isDirectory: true)
        XCTAssertNil(Watch.rootProblem(root: own, place: .throwaway(.selfTest), personRoot: person))
        XCTAssertNil(Watch.rootProblem(root: URL(fileURLWithPath: "/tmp/qa-data"), place: .given("/tmp/qa-data"), personRoot: person))
        let refused: [(URL, ShellDataLocation.Place)] = [
            (person, .person), (person, .given(person.path)), (person.appendingPathComponent("Logs"), .given(person.path + "/Logs")), (own, .person),
        ]
        for (root, place) in refused {
            let problem = Watch.rootProblem(root: root, place: place, personRoot: person)
            XCTAssertTrue(problem?.contains("Nothing was run") == true, "\(root.path) \(place)")
        }
        // A folder that only begins with the same letters is another folder.
        XCTAssertNil(Watch.rootProblem(root: URL(fileURLWithPath: person.path + "-qa"), place: .given(person.path + "-qa"), personRoot: person))
        XCTAssertTrue(Watch.rootSummary(root: own, place: .throwaway(.selfTest)).contains("made for the self-test"))
        // This test process's own root is one a self-test could run on.
        XCTAssertNil(Watch.rootProblem())
    }

    /// The folder watched is the person's, named outright: `~/Library/Application Support/ReArc`.
    /// In a verify copy "this copy's default folder" is the copy's own, and a watch on that would
    /// leave the person's unwatched without a word (security/PRE-verify-bundle-identifier.md, 8).
    func testTheFolderWatchedIsThePersonsInEveryCopy() throws {
        XCTAssertEqual(Watch.personsFolder, ShellDataLocation.personRoot)
        XCTAssertEqual(Watch.personsFolder.lastPathComponent, "ReArc")
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
        let verifyDefault = ShellDataLocation.defaultRoot(bundleIdentifier: BundleIdentity.verifyIdentifier, applicationSupport: support)
        XCTAssertEqual(verifyDefault.lastPathComponent, "com.rearc.browser.verify", "a verify copy's default folder is another one")
        XCTAssertNotEqual(verifyDefault, ShellDataLocation.defaultRoot(bundleIdentifier: BundleIdentity.productIdentifier, applicationSupport: support))
        // Where the default folder is not the person's, the watch still looks at the person's: a watch
        // made as the self-test makes it (no folder named), with the copy's default folder beside it.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-watch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let persons = home.appendingPathComponent("ReArc", isDirectory: true)
        let copys = ShellDataLocation.defaultRoot(bundleIdentifier: BundleIdentity.verifyIdentifier, applicationSupport: home)
        for folder in [persons, copys] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("{}".utf8).write(to: persons.appendingPathComponent("sidebar.json"))
        let watch = Watch(folder: persons, owner: { _ in nil }, personsApp: { _ in (nil, nil) })
        XCTAssertEqual(watch.folder, persons)
        try Data("a line".utf8).write(to: copys.appendingPathComponent("debugger.log"))
        XCTAssertNil(watch.finish(), "a write to the copy's own default folder is not a write to the person's")
        let judged = Watch(folder: persons, owner: { _ in nil }, personsApp: { _ in (nil, nil) })
        try Data("a line".utf8).write(to: persons.appendingPathComponent("debugger.log"))
        XCTAssertNotNil(judged.finish(), "and the person's folder is still judged")
        // A verify copy on its own default folder is not on the person's; a self-test still never runs there.
        let person = support.appendingPathComponent("ReArc", isDirectory: true)
        XCTAssertTrue(Watch.rootSummary(root: verifyDefault, place: .verifyCopy).contains("a verify copy's own default folder"))
        XCTAssertNil(Watch.rootProblem(root: verifyDefault, place: .verifyCopy, personRoot: person))
        XCTAssertNotNil(Watch.rootProblem(root: person, place: .verifyCopy, personRoot: person))
        // Neither default names the copy's own default folder.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ReArc/Engine/SelfTestOwnerDataWatch.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("= ShellDataLocation.defaultRoot"), "the watch must name ShellDataLocation.personRoot")
        XCTAssertTrue(source.contains("init(folder: URL = SelfTestOwnerDataWatch.personsFolder"))
        XCTAssertTrue(source.contains("personRoot: URL = SelfTestOwnerDataWatch.personsFolder"))
    }

    // MARK: The same process at both looks (the 2819 nightly's false alarm 1)

    /// Chromium's code-sign clone gives the program of a running Darni a second name, a hard
    /// link; the system names whichever was looked up last (docs/releases/2819/rc/GATE-FIX-BRIEF.md).
    static let clone = "/private/var/folders/77/gm57ynl17sjf45q91d238kk40000gn/X/com.rearc.browser.code_sign_clone/"
        + "code_sign_clone.dSYpdM/ReArc.app.bundle/Contents/MacOS/ReArc"
    static let cdhash = "12021a672434141206c0a393082460c0767d25c4"
    static let otherCDHash = "9f0c1b2a3d4e5f60718293a4b5c6d7e8f9001122"
    private static let signed = Watch.OwnerProcess(pid: 99266, started: darni.started, executable: personsExecutable, cdhash: cdhash)

    /// The process as read again: `paths` in order, then the last of them again.
    private final class Again {
        var paths: [String?]
        var running: String?
        var started: Int64?
        var pauses: [TimeInterval] = []
        var asked: [pid_t] = []
        init(paths: [String?] = [], running: String? = nil, started: Int64?) {
            self.paths = paths
            self.running = running
            self.started = started
        }

        var reads: Watch.ProcessReads {
            Watch.ProcessReads(started: { self.asked.append($0); return self.started },
                               executable: { self.asked.append($0); return self.paths.count > 1 ? self.paths.removeFirst() : self.paths.first ?? nil },
                               cdhash: { self.asked.append($0); return self.running },
                               pause: { self.pauses.append($0) })
        }
    }

    private struct SharedCase: Decodable {
        struct Look: Decodable {
            var pid: Int32
            var started: Int64?
            var executable: String?
            var cdhash: String?

            /// Swift has no look without a start time: `ownerProcess` gives none for it.
            var process: Watch.OwnerProcess? {
                started.map { Watch.OwnerProcess(pid: pid, started: $0, executable: executable, cdhash: cdhash) }
            }
        }

        var what: String
        var before: Look?
        var after: Look?
        var reads: [String?]
        var running: String?
        var startedNow: Int64??
        var same: Bool
        var pauses: Int

        enum CodingKeys: String, CodingKey { case what, before, after, reads, running, startedNow, same, pauses }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            what = try values.decode(String.self, forKey: .what)
            before = try values.decodeIfPresent(Look.self, forKey: .before)
            after = try values.decodeIfPresent(Look.self, forKey: .after)
            reads = try values.decode([String?].self, forKey: .reads)
            running = try values.decodeIfPresent(String.self, forKey: .running)
            // Absent: the first look's start time; null: the process is gone.
            startedNow = values.contains(.startedNow) ? .some(try values.decodeIfPresent(Int64.self, forKey: .startedNow)) : nil
            same = try values.decode(Bool.self, forKey: .same)
            pauses = try values.decode(Int.self, forKey: .pauses)
        }
    }

    private static let sharedCases = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/release/tests/fixtures/ran-throughout.json")

    /// The cases the script's suite reads too (consistency REVIEW-f338f3b81-e0517acaa could 3):
    /// the two rules give the same verdict, after the same number of pauses.
    func testTheSharedSameProcessCases() throws {
        struct File: Decodable { var cases: [SharedCase] }
        let cases = try JSONDecoder().decode(File.self, from: Data(contentsOf: Self.sharedCases)).cases
        XCTAssertGreaterThan(cases.count, 20)
        XCTAssertEqual(Set(cases.map(\.same)), [true, false])
        for shared in cases {
            let again = Again(paths: shared.reads, running: shared.running, started: shared.startedNow ?? shared.before?.started)
            let same = Watch.ranThroughout(shared.before?.process, shared.after?.process, reads: again.reads)
            XCTAssertEqual(same, shared.same, shared.what)
            XCTAssertEqual(again.pauses, Array(repeating: 0.05, count: shared.pauses), shared.what)
            if let pid = shared.before?.pid { XCTAssertTrue(again.asked.allSatisfy { $0 == pid }, shared.what) }
        }
    }

    func testTheScriptReadsAgainAsOftenAndAsLongApart() throws {
        let module = Self.sharedCases.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("running_program.py")
        let text = try String(contentsOf: module, encoding: .utf8)
        XCTAssertTrue(text.contains("\nRE_READS = \(Watch.reReads)\n"), "running_program.py RE_READS")
        XCTAssertTrue(text.contains("\nRE_READ_PAUSE = \(Watch.reReadPause)\n"), "running_program.py RE_READ_PAUSE")
    }

    /// The person's Darni ran from its clone between the two looks: the same process.
    func testThePersonsDarniOnItsCloneRanThroughout() throws {
        for (after, again) in [
            // Read again: the first look's path once more.
            (Watch.OwnerProcess(pid: 99266, started: Self.darni.started, executable: Self.clone, cdhash: Self.cdhash),
             Again(paths: [Self.clone, Self.personsExecutable], running: Self.otherCDHash, started: Self.darni.started)),
            // Still the clone: the same CDHash.
            (Watch.OwnerProcess(pid: 99266, started: Self.darni.started, executable: Self.clone, cdhash: Self.cdhash),
             Again(paths: [Self.clone], running: Self.cdhash, started: Self.darni.started)),
        ] {
            let folder = try folder()
            let owner = Owner(Self.signed)
            let watch = watch(folder, owner: owner, reads: again.reads)
            owner.process = after
            try rewrite("sync-state.json", in: folder, "{\"enabled\":true}")
            XCTAssertNil(watch.finish())
            XCTAssertEqual(watch.reported.count, 1)
            XCTAssertTrue(watch.reported.first?.contains("the person's Darni (pid 99266) ran from before the run to after it") == true, "\(watch.reported)")
            XCTAssertTrue(watch.summary.contains("ran from before the run to after it"), watch.summary)
            XCTAssertFalse(again.pauses.isEmpty, "read again")
            XCTAssertTrue(again.asked.allSatisfy { $0 == 99266 })
        }
    }

    /// A real start again, another program in the same process, or another pid still fails.
    func testAStartAgainOrAnotherProgramStillFails() throws {
        let cases: [(Watch.OwnerProcess, Again, String)] = [
            (Watch.OwnerProcess(pid: 99266, started: Self.darni.started + 60_000_000, executable: Self.personsExecutable, cdhash: Self.cdhash),
             Again(paths: [Self.personsExecutable], running: Self.cdhash, started: Self.darni.started + 60_000_000),
             "the person's Darni was started again during the run (pid 99266, then 99266)"),
            (Watch.OwnerProcess(pid: 4711, started: Self.darni.started, executable: Self.personsExecutable, cdhash: Self.cdhash),
             Again(paths: [Self.personsExecutable], running: Self.cdhash, started: Self.darni.started),
             "the person's Darni was started again during the run (pid 99266, then 4711)"),
            (Watch.OwnerProcess(pid: 99266, started: Self.darni.started, executable: Self.personsExecutable, cdhash: Self.otherCDHash),
             Again(paths: [Self.personsExecutable], running: Self.otherCDHash, started: Self.darni.started),
             "the person's Darni (pid 99266, the same start time) runs another program than at the first look, or one that could not be "
                + "checked (CDHash 12021a67…, then 9f0c1b2a…)"),
            (Watch.OwnerProcess(pid: 99266, started: Self.darni.started, executable: Self.clone, cdhash: Self.cdhash),
             Again(paths: [Self.clone], running: Self.otherCDHash, started: Self.darni.started),
             "the person's Darni (pid 99266, the same start time) runs another program than at the first look"),
        ]
        for (after, again, said) in cases {
            let folder = try folder()
            let owner = Owner(Self.signed)
            let watch = watch(folder, owner: owner, reads: again.reads)
            owner.process = after
            try rewrite("sync-state.json", in: folder, "{\"enabled\":true}")
            let problem = try XCTUnwrap(watch.finish(), said)
            XCTAssertTrue(problem.contains("\"sync-state.json\" has other contents") && problem.contains(said), problem)
            XCTAssertEqual(watch.reported, [])
        }
    }

    /// `==` is the record less its CDHash; whether two looks are one process is `ranThroughout`'s.
    func testTheRecordsEqualityIsNotTheRule() {
        let onClone = Watch.OwnerProcess(pid: 99266, started: Self.darni.started, executable: Self.clone, cdhash: Self.cdhash)
        XCTAssertNotEqual(Self.signed, onClone)
        XCTAssertTrue(Watch.ranThroughout(Self.signed, onClone, reads: Again(paths: [Self.clone], running: Self.cdhash, started: Self.darni.started).reads))
        let otherCode = Watch.OwnerProcess(pid: 99266, started: Self.darni.started, executable: Self.personsExecutable, cdhash: Self.otherCDHash)
        XCTAssertEqual(Self.signed, otherCode)
        XCTAssertFalse(Watch.ranThroughout(Self.signed, otherCode, reads: Self.nothingRead))
        XCTAssertEqual(Watch.ownerLine(Self.signed, onClone, same: true), "the person's Darni (pid 99266) ran from before the run to after it")
        XCTAssertTrue(Watch.ownerLine(Self.signed, otherCode).contains("runs another program than at the first look"), "a look compared by its record")
    }

    func testTheOwnerLookKeepsTheCDHash() throws {
        let folder = try folder()
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("Chromium/SingletonLock").path,
                                                   withDestinationPath: "MacBook-Pro.local-99266")
        let found = try XCTUnwrap(Watch.ownerProcess(of: folder, own: 1, started: { _ in 42 }, executable: { _ in Self.clone }, cdhash: { _ in Self.cdhash }))
        XCTAssertEqual(found.cdhash, Self.cdhash)
        XCTAssertEqual(found.executable, Self.clone)
    }

    // MARK: What the system says of a process and a file

    /// The kernel's CDHash of a process, through `csops` (what the script reads): the test's
    /// check that the Security framework's answer is that number.
    private static func kernelCDHash(of pid: pid_t) -> String? {
        typealias Csops = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer?, Int) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops") else { return nil }
        let csops = unsafeBitCast(symbol, to: Csops.self)
        var bytes = [UInt8](repeating: 0, count: 20)
        guard csops(pid, 5, &bytes, bytes.count) == 0 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    func testTheRunningCDHashOfAProcessThisTestStarts() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }
        let running = try XCTUnwrap(Watch.runningCDHash(of: child.processIdentifier))
        XCTAssertNotNil(running.range(of: "^[0-9a-f]{40}$", options: .regularExpression), running)
        XCTAssertEqual(running, Self.kernelCDHash(of: child.processIdentifier), "the CDHash the kernel holds for it")
        let onDisk = Watch.cdhashesOnDisk(of: "/bin/sleep")
        XCTAssertTrue(onDisk.contains(running), "the running code is the file's: \(onDisk)")
        XCTAssertNil(Watch.runningCDHash(of: 0x3FFF_FFF0), "no such process")
        let folder = try folder()
        XCTAssertEqual(Watch.cdhashesOnDisk(of: folder.appendingPathComponent("sidebar.json").path), [], "no signature")
        XCTAssertEqual(Watch.cdhashesOnDisk(of: folder.appendingPathComponent("none").path), [])
    }

    func testAFileIsKnownByItsDeviceAndNumber() throws {
        let folder = try folder()
        let file = folder.appendingPathComponent("sidebar.json").path
        let link = folder.appendingPathComponent("hard-link").path
        try FileManager.default.linkItem(atPath: file, toPath: link)
        let soft = folder.appendingPathComponent("soft-link").path
        try FileManager.default.createSymbolicLink(atPath: soft, withDestinationPath: file)
        let identity = try XCTUnwrap(Watch.fileIdentity(of: file))
        XCTAssertEqual(Watch.fileIdentity(of: link), identity, "another name of the same file")
        XCTAssertNotEqual(Watch.fileIdentity(of: folder.appendingPathComponent("debugger.log").path), identity)
        XCTAssertNil(Watch.fileIdentity(of: soft), "a link is not followed")
        XCTAssertNil(Watch.fileIdentity(of: folder.appendingPathComponent("Favicons").path), "no plain file")
        XCTAssertNil(Watch.fileIdentity(of: folder.appendingPathComponent("none").path))
    }

    func testTheMainProgramIsTheOneTheBundleNames() throws {
        let folder = try folder()
        func app(_ executable: Any?) throws -> String {
            let bundle = folder.appendingPathComponent("\(UUID().uuidString).app/Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            var plist: [String: Any] = ["CFBundleIdentifier": "com.example.test"]
            plist["CFBundleExecutable"] = executable
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: bundle.appendingPathComponent("Info.plist"))
            return bundle.deletingLastPathComponent().path
        }
        let named = try app("Darni")
        XCTAssertEqual(Watch.mainExecutable(ofAppAt: named), named + "/Contents/MacOS/Darni")
        for wrong: Any? in [nil, "", "..", ".", "a/b", 7] {
            XCTAssertNil(Watch.mainExecutable(ofAppAt: try app(wrong)), String(describing: wrong))
        }
        XCTAssertNil(Watch.mainExecutable(ofAppAt: folder.appendingPathComponent("None.app").path))
    }
}
