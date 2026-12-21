import AppKit
import CryptoKit
import Onboarding
import SidebarModel
import XCTest
@testable import ReArc

/// Security QD-01. Real-ID QA copies ran the whole self-test with only an
/// engine folder given, and their shell data root stayed the person's
/// `~/Library/Application Support/ReArc`: each run appended thirteen lines
/// to the person's `debugger.log` and read the file back.
///
/// The whole-run tests start this test bundle again as a child process whose
/// home folder is a temporary one holding a real-looking Darni folder. The
/// child drives every writer and reader through its default path (no file is
/// handed to it), and the folder must be exactly as it was afterwards, with
/// none of what it held seen by the child. No test here touches the real home.
final class OwnerDataIsolationTests: XCTestCase {
    // MARK: The modes and the data rule cannot part

    /// Every launch the options call a self-test, a launch probe or a bench gets a data root of
    /// its own, and so does the launch `FirstRunOnboarding` calls automated.
    @MainActor
    func testEveryLaunchThatIsNotThePersonsHasADataRootOfItsOwn() {
        let launches: [[String]] = [
            [EngineLaunchOptions.selfTestFlag, "--user-data-dir=/tmp/run/profile"],
            [EngineLaunchOptions.selfTestFlag],
            [EngineLaunchOptions.selfTestFlag, SelfTestBlockingFixture.coldLaunchFlag, "--user-data-dir=/tmp/cold"],
            [EngineLaunchOptions.launchProbeFlagPrefix + "/tmp/result", "--user-data-dir=/tmp/work/profile"],
            [EngineLaunchOptions.launchProbeFlagPrefix + "/tmp/result"],
            [EngineLaunchOptions.benchFlag],
            [EngineLaunchOptions.benchFlag + "=ui,page", "--user-data-dir=/tmp/bench"],
        ]
        for arguments in launches {
            let argv = ["/tmp/Darni.app/Contents/MacOS/ReArc"] + arguments
            let options = EngineLaunchOptions.parse(arguments: argv, environment: [:], infoDictionary: nil)
            XCTAssertTrue(options.selfTest || options.launchProbePath != nil || options.bench != nil, "\(arguments) is one of the modes")
            XCTAssertTrue(FirstRunOnboarding.isAutomated(argv))
            guard case .throwaway = ShellDataLocation.place(arguments: argv, environment: [:], honoursOverride: true, testProcess: false) else {
                return XCTFail("\(arguments): the launch would keep its files in the person's folder")
            }
        }
        XCTAssertEqual(ChromiumLaunchArguments.userDataDirFlag, ShellDataLocation.userDataDirFlag + "=")
        XCTAssertEqual(ChromiumLaunchArguments.userDataDir(in: ["ReArc", "--user-data-dir=/tmp/p"]), "/tmp/p")
        // A release bundle being verified, started as scripts/release.sh starts its self-test.
        let verification: [String: Any] = [ShippedBuild.releaseKey: true, ShippedBuild.verificationKey: true]
        XCTAssertFalse(ShippedBuild.isShipped(infoDictionary: verification), "it honours the rule (a shipped bundle has no self-test)")
    }

    /// The logs of other apps' commands and of extensions' debugger sessions are files of the data root.
    func testTheLocalLogsAreInTheDataRoot() {
        XCTAssertEqual(RotatingLog.debuggerURL, ShellDataLocation.root.appendingPathComponent("debugger.log"))
        XCTAssertEqual(RotatingLog.scriptingURL, ShellDataLocation.root.appendingPathComponent("scripting.log"))
    }

    // MARK: A whole run with a temporary home

    /// The launch was given a data folder (`REARC_DATA_DIR`): everything lands in it.
    func testAWholeRunOnAGivenFolderLeavesTheHomesDarniFolderUntouched() throws {
        let scratch = try makeScratch()
        let given = scratch.appendingPathComponent("given-data", isDirectory: true)
        let run = try wholeRun(in: scratch, dataDirectory: given)
        XCTAssertEqual(run.report.root, given.path)
        XCTAssertEqual(run.report.place, "given")
        // A folder the launch was given is the giver's: it stays, with what the run wrote.
        XCTAssertTrue(FileManager.default.fileExists(atPath: given.appendingPathComponent("debugger.log").path))
    }

    /// The launch was given none, as a self-test is: it makes a folder of its own.
    func testAWholeRunGivenNoFolderLeavesTheHomesDarniFolderUntouched() throws {
        let scratch = try makeScratch()
        let run = try wholeRun(in: scratch, dataDirectory: nil)
        XCTAssertEqual(run.report.place, "throwaway")
        let root = URL(fileURLWithPath: run.report.root, isDirectory: true)
        XCTAssertTrue(root.lastPathComponent.hasPrefix("darni-data-"), "the launch's own folder: \(root.path)")
        XCTAssertFalse(root.path.hasPrefix(scratch.appendingPathComponent("home").path + "/"), "not in the home folder at all")
        // The folder the launch made for itself goes with the launch: its sidebar, history and logs are not left behind.
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "the run's own folder \(root.path) outlived the run")
    }

    private func makeScratch() throws -> URL {
        // Resolved: the child compares paths it gets from the system with these.
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-data-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let scratch = made.resolvingSymlinksInPath()
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        return scratch
    }

    /// What `OwnerDataIsolationChildProcess` wrote about its run.
    struct Report: Codable {
        var home: String
        var personRoot: String
        var root: String
        var place: String
        /// The steps that ran to their end, by name.
        var steps: [String]
        /// What the child read through the default paths before it wrote anything.
        var sidebarWasThere: Bool
        var sessionWasThere: Bool
        var debuggerLogBefore: String
        var spaceNames: [String]
        var tabTitles: [String]
        var isFirstRun: Bool
    }

    /// A marker in everything the home's Darni folder holds: seen by the child, the child read the person's data.
    static let ownerMarker = "OWNER-ONLY-7F3A"

    private func wholeRun(in scratch: URL, dataDirectory: URL?) throws -> (report: Report, root: URL) {
        let home = scratch.appendingPathComponent("home", isDirectory: true)
        let owner = home.appendingPathComponent("Library/Application Support/ReArc", isDirectory: true)
        try seedOwnerFolder(owner)
        let before = try Self.tree(of: home)
        XCTAssertGreaterThan(before.count, 12, "the home's folder looks like a person's")

        let reportURL = scratch.appendingPathComponent("report.json")
        let log = scratch.appendingPathComponent("child.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        let child = Process()
        child.executableURL = try XCTUnwrap(Bundle.main.executableURL, "the test runner's own executable")
        child.arguments = ["-XCTest", "ReArcTests.OwnerDataIsolationChildProcess/testRunsOnlyAsTheChildOfOwnerDataIsolationTests",
                           Bundle(for: Self.self).bundlePath]
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["CFFIXED_USER_HOME"] = home.path
        environment[OwnerDataIsolationChildProcess.reportKey] = reportURL.path
        environment[ShellDataLocation.environmentKey] = dataDirectory?.path
        child.environment = environment
        child.standardOutput = output
        child.standardError = output
        try child.run()
        let deadline = Date().addingTimeInterval(180)
        while child.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if child.isRunning {
            child.terminate()
            XCTFail("the child run was still going after 180 s")
        }
        let said = String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self)
        XCTAssertEqual(child.terminationStatus, 0, "the child run failed:\n\(said.suffix(3000))")
        let report = try JSONDecoder().decode(Report.self, from: try Data(contentsOf: reportURL))

        // It ran in the temporary home, and through to the end.
        XCTAssertEqual(report.home, home.path)
        XCTAssertEqual(report.personRoot, owner.path)
        XCTAssertEqual(report.steps, OwnerDataIsolationChildProcess.allSteps, "every writer was driven")

        // 1. Nothing written: the home is file for file what it was (names, sizes, times, contents).
        let after = try Self.tree(of: home, ignoring: OwnerDataIsolationChildProcess.homePlacesOfTheSystem)
        let was = before.filter { !OwnerDataIsolationChildProcess.isSystemPlace($0.key) }
        XCTAssertEqual(after.keys.sorted(), was.keys.sorted(), "a run added or removed files in the home folder")
        for (path, fact) in was where after[path] != nil {
            XCTAssertEqual(after[path], fact, "\(path) in the home folder was written")
        }

        // 2. Nothing read: the child saw none of what the home's folder holds.
        XCTAssertFalse(report.sidebarWasThere, "the run found a sidebar file at its default path before it saved one")
        XCTAssertFalse(report.sessionWasThere, "the run found the person's window session")
        XCTAssertEqual(report.debuggerLogBefore, "", "the run read the person's debugger.log")
        XCTAssertTrue(report.isFirstRun, "an empty data root is a first run: the person's sidebar was not opened")
        XCTAssertFalse((report.spaceNames + report.tabTitles).contains { $0.contains(Self.ownerMarker) },
                       "the person's spaces or tabs came into the run: \(report.spaceNames) \(report.tabTitles)")

        // 3. What the run wrote is in its own root, so the writers did run. Read from the copy the
        //    child made of its root as it ended: a root the launch made for itself is gone by now.
        let reported = URL(fileURLWithPath: report.root, isDirectory: true)
        let person = owner.path + "/"
        XCTAssertFalse((reported.path + "/").hasPrefix(person) || reported.path == owner.path, "the run's data root is the person's folder")
        let root = scratch.appendingPathComponent(OwnerDataIsolationChildProcess.rootCopyName, isDirectory: true)
        func text(_ name: String) -> String { String(decoding: (try? Data(contentsOf: root.appendingPathComponent(name))) ?? Data(), as: UTF8.self) }
        XCTAssertTrue(text("debugger.log").contains("debugger attach extension=hcpfgimmhnfcdifeelpokgedjohbkjmk"), "the debugger log line")
        XCTAssertFalse(text("debugger.log").contains(Self.ownerMarker))
        XCTAssertTrue(text("scripting.log").contains("whole-run scripting line"), "the scripting log line")
        XCTAssertTrue(text("window-session.json").contains("\"windows\""), "the window session")
        XCTAssertTrue(text("sidebar.json").contains("Whole Run Tab"), "the sidebar")
        XCTAssertTrue(text("History.json").contains("whole-run.example"), "the history")
        for folder in ["Favicons", "Captures", "easels"] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
            XCTAssertFalse(names.isEmpty, "\(folder) in the run's own root")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: WelcomePageAddress.fileURL(in: root).path), "the welcome page")
        // And none of it holds anything of the person's: a sidebar loaded from their file would have been saved with it.
        XCTAssertEqual(SelfTestDiskScan.files(containing: Self.ownerMarker, in: [root]), [], "the person's data was copied into the run's folder")
        return (report, reported)
    }

    /// A Darni folder as a person's looks: the files the shell keeps at its top level, its
    /// folders, an engine profile. Every file holds the marker.
    private func seedOwnerFolder(_ owner: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        // A real sidebar file, as the shell writes one, with a space and a tab named by the marker.
        let store = SidebarStore(spaces: [Space(name: "\(Self.ownerMarker) Space", sortRank: "a")])
        let tab = store.addTab(kind: .today, title: "\(Self.ownerMarker) Tab", url: URL(string: "https://owner.example/\(Self.ownerMarker)")!)
        store.selectTab(tab.id)
        let persistence = SidebarFilePersistence(fileURL: owner.appendingPathComponent("sidebar.json"))
        persistence.start(autoSave: store)
        persistence.flush()
        persistence.stop()
        XCTAssertTrue(fm.fileExists(atPath: owner.appendingPathComponent("sidebar.json").path), "the seed sidebar was written")
        let frame = CGRect(x: 40, y: 60, width: 1200, height: 800)
        let display = SavedDisplay(uuid: Self.ownerMarker, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                   visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1079))
        try WindowSessionFile.save(WindowSessionSnapshot(windows: [SavedBrowserWindow(frame: frame, display: display)]),
                                   to: owner.appendingPathComponent("window-session.json"))
        let line = "2026-12-01T03:15:36Z debugger attach extension=\(Self.ownerMarker) tab=4A0E session=1\n"
        try Data(String(repeating: line, count: 40).utf8).write(to: owner.appendingPathComponent("debugger.log"))
        for name in ["scripting.log", "History.json", "Downloads.json", "SitePermissions.json", "sync-state.json", "TabOpened.json"] {
            try Data("{\"owner\":\"\(Self.ownerMarker)\",\"file\":\"\(name)\"}\n".utf8).write(to: owner.appendingPathComponent(name))
        }
        let folders = ["Favicons": "owner.example.png", "Captures": "A1.png", "easels": "B2.json", "Logs": "tab-sleep.log",
                       "Backups": "sidebar-20261201.json", "Blocklists": "state.json", "Welcome": "index.html",
                       "Chromium": "Local State", "Chromium/Default": "Preferences"]
        for (folder, file) in folders {
            let url = owner.appendingPathComponent(folder, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("\(Self.ownerMarker) \(folder)/\(file)\n".utf8).write(to: url.appendingPathComponent(file))
        }
        // Old times, so a rewrite with the same bytes shows as well.
        let old = Date(timeIntervalSince1970: 1_796_000_000)
        let all = fm.enumerator(at: owner, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for url in all + [owner] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
    }

    struct Fact: Equatable {
        var isDirectory: Bool
        var size: Int64
        var modified: Int64
        var digest: String
    }

    /// Every file and folder under `folder` by relative path: kind, size, time and contents.
    static func tree(of folder: URL, ignoring: [String] = []) throws -> [String: Fact] {
        var found: [String: Fact] = [:]
        let base = folder.path + "/"
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return found }
        for case let relative as String in walker {
            if isSystemPlace(relative, among: ignoring) { continue }
            var info = stat()
            guard lstat(base + relative, &info) == 0 else { continue }
            let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
            let isFile = (info.st_mode & S_IFMT) == S_IFREG
            let data = isFile ? (try Data(contentsOf: URL(fileURLWithPath: base + relative))) : Data()
            found[relative] = Fact(isDirectory: isDirectory, size: isDirectory ? 0 : Int64(info.st_size),
                                   modified: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec),
                                   digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        return found
    }

    static func isSystemPlace(_ relative: String, among places: [String] = OwnerDataIsolationChildProcess.homePlacesOfTheSystem) -> Bool {
        OwnerDataIsolationChildProcess.isSystemPlace(relative, among: places)
    }
}

/// The child of `OwnerDataIsolationTests`: one run that drives every writer
/// and reader of the shell through its default path. It does something only
/// when its parent started it (`reportKey` in the environment), with a
/// temporary home; in the suite's own process it returns at once.
final class OwnerDataIsolationChildProcess: XCTestCase {
    static let reportKey = "DARNI_OWNER_DATA_CHILD_REPORT"
    /// Beside the report: the child's data root as it was when the run ended.
    static let rootCopyName = "root-as-the-run-left-it"
    static let allSteps = ["debugger log", "scripting log", "window session", "window session recorder", "sidebar", "history",
                           "favicon", "capture", "easel", "welcome page", "tab sleep log"]

    /// What macOS and its frameworks keep in any home folder a process runs in (preferences,
    /// caches, saved state): not Darni's data, and nothing a person's Darni folder is under.
    /// `Library/Application Support` is not one of them: nothing may appear there.
    static let homePlacesOfTheSystem = ["Library/Preferences", "Library/Caches", "Library/Saved Application State", "Library/HTTPStorages",
                                        "Library/WebKit", "Library/Cookies", "Library/Logs", "Library/Keychains", "Library/Containers",
                                        "Library/Group Containers", "Library/Application Scripts", "Library/Autosave Information",
                                        "Library/Developer", "Library/Metadata", ".CFUserTextEncoding", "Library/Application Support/CrashReporter",
                                        "Library/Application Support/com.apple.sharedfilelist"]

    static func isSystemPlace(_ relative: String, among places: [String] = homePlacesOfTheSystem) -> Bool {
        relative == "Library" || relative == "Library/Application Support"
            ? false
            : places.contains { relative == $0 || relative.hasPrefix($0 + "/") }
    }

    @MainActor
    func testRunsOnlyAsTheChildOfOwnerDataIsolationTests() async throws {
        guard let reportPath = ProcessInfo.processInfo.environment[Self.reportKey] else { return }
        let fm = FileManager.default
        // Before anything else: this process's home is the temporary one. If it is not, nothing is driven.
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"])
        let personRoot = ShellDataLocation.defaultRoot
        guard NSHomeDirectory() == home, personRoot.path == home + "/Library/Application Support/ReArc",
              home.contains("darni-owner-data-") else {
            return XCTFail("the child is not in its temporary home (home \(NSHomeDirectory()), data \(personRoot.path)): nothing was run")
        }
        let root = ShellDataLocation.root
        var steps: [String] = []

        // Readers first, through the default paths, before this run has written anything.
        let sidebarWasThere = fm.fileExists(atPath: SidebarFilePersistence.defaultFileURL.path) || SidebarFilePersistence().loadSnapshot() != nil
        let sessionWasThere = WindowSessionFile.load() != nil
        let debuggerLogBefore = (try? String(contentsOf: RotatingLog.debuggerURL, encoding: .utf8)) ?? ""

        // The model as a launch builds it: its own sidebar file and every file beside it by default.
        let model = BrowserViewModel(syncEngine: LocalSyncEngine())
        model.tabUnloadDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-owner-data-child-\(UUID().uuidString)"))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-owner-data-child-links-\(UUID().uuidString)"))
        let isFirstRun = model.isFirstRun
        let spaceNames = model.store.spaces.map(\.name)
        let tabTitles = [model.store.selectedTab?.displayTitle].compactMap { $0 } + model.store.favorites.map(\.displayTitle)

        // 1. An extension's debugger session, as ChromiumDebuggerSessions logs it.
        RotatingLog.debugger("debugger attach extension=hcpfgimmhnfcdifeelpokgedjohbkjmk tab=\(UUID().uuidString) session=1")
        steps.append("debugger log")
        // 2. Another app's command, through the controller's own default file.
        ScriptingController(model: model).writeLog("whole-run scripting line")
        steps.append("scripting log")
        // 3. The window session, by the file's default and by the recorder's.
        let frame = CGRect(x: 10, y: 20, width: 900, height: 700)
        let display = SavedDisplay(uuid: "whole-run", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                   visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 870))
        let session = WindowSessionSnapshot(windows: [SavedBrowserWindow(frame: frame, display: display)])
        try WindowSessionFile.save(session)
        steps.append("window session")
        let recorder = WindowSessionRecorder { session }
        recorder.saveNow()
        XCTAssertEqual(recorder.saveCount, 1)
        recorder.finish()
        steps.append("window session recorder")
        // 4. The sidebar.
        let tab = model.store.addTab(kind: .today, title: "Whole Run Tab", url: URL(string: "https://whole-run.example/")!)
        model.persistence.start(autoSave: model.store)
        model.persistence.flush()
        steps.append("sidebar")
        // 5. History.
        model.recordVisit(tabID: tab.id, url: tab.url, title: "Whole Run Tab")
        model.startVisitHistorySave()
        model.historySaveQueue.sync {}
        steps.append("history")
        // 6. A favicon, to the store the model made by default.
        let png = try XCTUnwrap(Self.png())
        XCTAssertTrue(model.faviconStore.store(png, for: tab.url))
        let favicons = root.appendingPathComponent("Favicons", isDirectory: true)
        let faviconDeadline = Date().addingTimeInterval(10)
        while ((try? fm.contentsOfDirectory(atPath: favicons.path)) ?? []).isEmpty {
            if Date() > faviconDeadline { throw TimedOut(what: "the favicon's file in \(favicons.path)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        steps.append("favicon")
        // 7. A capture, to the model's own store.
        try model.captureFileStore.savePNG(png, for: CaptureRecord(sourceURL: tab.url, sourceTitle: "Whole Run", scope: .visible))
        steps.append("capture")
        // 8. An easel.
        EaselFilePersistence().flushDocument(EaselDocument(title: "Whole Run Easel"))
        steps.append("easel")
        // 9. The welcome page.
        _ = WelcomePage.write(name: "Whole Run", colour: RGBA(0.2, 0.4, 0.6), spaces: 1, imported: nil)
        steps.append("welcome page")
        // 10. Tab sleep's log: nowhere in a test process, and its own writer makes no file by itself.
        XCTAssertNil(TabSleepLog.standard.url)
        TabSleepLog.standard.write("tab \(tab.id.uuidString) freeze requested")
        model.tabSleepLog.write("tab \(tab.id.uuidString) frozen")
        steps.append("tab sleep log")

        XCTAssertEqual(steps, Self.allSteps)
        let place: String
        switch ShellDataLocation.place {
        case .person: place = "person"
        case .given: place = "given"
        case .throwaway: place = "throwaway"
        case .verifyCopy: place = "verify copy"
        }
        let report = OwnerDataIsolationTests.Report(
            home: NSHomeDirectory(), personRoot: personRoot.path, root: root.path, place: place, steps: steps,
            sidebarWasThere: sidebarWasThere, sessionWasThere: sessionWasThere, debuggerLogBefore: debuggerLogBefore,
            spaceNames: spaceNames, tabTitles: tabTitles, isFirstRun: isFirstRun)
        try fm.copyItem(at: root, to: URL(fileURLWithPath: reportPath).deletingLastPathComponent().appendingPathComponent(Self.rootCopyName))
        try JSONEncoder().encode(report).write(to: URL(fileURLWithPath: reportPath))
    }

    static func png() -> Data? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:])
    }
}

/// A wait that ran out: a failure, with what it waited for.
private struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}
