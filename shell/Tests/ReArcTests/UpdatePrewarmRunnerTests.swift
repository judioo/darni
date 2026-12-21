import Security
import SidebarModel
import XCTest
@testable import ReArc

/// Running a staged update once before restart (UpdatePrewarmRunner.swift):
/// the program starts suspended and runs only if its signature meets the
/// requirement; it gets no environment, file or folder of ReArc's, and it
/// cannot outlive its time.
final class UpdatePrewarmRunnerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("UpdatePrewarmRunnerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func requirement(_ text: String) throws -> SecRequirement {
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &requirement), errSecSuccess)
        return try XCTUnwrap(requirement)
    }

    private func run(_ executable: String, _ arguments: [String], requirement text: String = "anchor apple",
                     environment: [String: String] = [:], timeout: TimeInterval = 10) throws -> UpdatePrewarmRunner.Outcome {
        UpdatePrewarmRunner.run(executable: URL(fileURLWithPath: executable), arguments: arguments, environment: environment,
                                workingDirectory: folder, requirement: try requirement(text), timeout: timeout)
    }

    func testAProgramMeetingTheRequirementRuns() throws {
        let outcome = try run("/usr/bin/touch", ["ran"])
        guard case .exited(0, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ran").path))
    }

    func testAProgramNotMeetingTheRequirementNeverRuns() throws {
        let outcome = try run("/usr/bin/touch", ["ran"], requirement: #"identifier "com.rearc.browser" and anchor apple generic"#)
        guard case .refused = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("ran").path),
                       "killed while suspended: not one instruction of it ran")
    }

    func testAMissingProgramIsReported() throws {
        let outcome = try run(folder.appendingPathComponent("gone/ReArc").path, [])
        guard case .spawnFailed(ENOENT) = outcome else { return XCTFail("\(outcome)") }
    }

    func testTheProgramGetsOnlyTheGivenEnvironment() throws {
        setenv("UPDATE_PREWARM_TEST_SECRET", "parent", 1)
        defer { unsetenv("UPDATE_PREWARM_TEST_SECRET") }
        let outcome = try run("/bin/sh", ["-c", "/usr/bin/env > env.txt"], environment: ["REARC_DATA_DIR": "/var/empty"])
        guard case .exited(0, _) = outcome else { return XCTFail("\(outcome)") }
        let lines = try String(contentsOf: folder.appendingPathComponent("env.txt"), encoding: .utf8).split(separator: "\n")
        XCTAssertTrue(lines.contains("REARC_DATA_DIR=/var/empty"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("UPDATE_PREWARM_TEST_SECRET=") }, "nothing of ReArc's environment")
        XCTAssertFalse(lines.contains { $0.hasPrefix("HOME=") || $0.hasPrefix("DYLD_") || $0.hasPrefix("TMPDIR=") }, "\(lines)")
    }

    func testTheProgramGetsNoOpenFileOfReArcs() throws {
        let held = folder.appendingPathComponent("held.txt")
        FileManager.default.createFile(atPath: held.path, contents: Data())
        let fd = open(held.path, O_RDONLY) // no O_CLOEXEC: as a profile file might be
        XCTAssertGreaterThan(fd, 2)
        defer { close(fd) }
        let outcome = try run("/bin/sh", ["-c", "for n in 3 4 5 6 7 8 9 \(fd); do (: <&$n) 2>/dev/null && echo $n; done > fds.txt; exit 0"])
        guard case .exited(0, _) = outcome else { return XCTFail("\(outcome)") }
        let open = try String(contentsOf: folder.appendingPathComponent("fds.txt"), encoding: .utf8)
        XCTAssertEqual(open.trimmingCharacters(in: .whitespacesAndNewlines), "", "only standard input, output and error (/dev/null)")
    }

    func testTheProgramRunsInTheGivenFolder() throws {
        let outcome = try run("/bin/sh", ["-c", "/bin/pwd -P > where.txt"])
        guard case .exited(0, _) = outcome else { return XCTFail("\(outcome)") }
        let path = try String(contentsOf: folder.appendingPathComponent("where.txt"), encoding: .utf8)
        let real = try XCTUnwrap(realpath(folder.path, nil))
        defer { free(real) }
        XCTAssertEqual(path.trimmingCharacters(in: .whitespacesAndNewlines), String(cString: real), "/var is /private/var")
    }

    func testAProgramThatOutlivesItsTimeIsKilled() throws {
        let start = Date()
        let outcome = try run("/bin/sleep", ["30"], timeout: 0.5)
        guard case .timedOut = outcome else { return XCTFail("\(outcome)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testThePrewarmFolderIsNotWritable() {
        // The default folder: a program that ignored both exits could not write where it starts.
        XCTAssertEqual(UpdatePrewarmRunner.defaultWorkingDirectory.path, "/var/empty")
        XCTAssertFalse(FileManager.default.isWritableFile(atPath: UpdatePrewarmRunner.defaultWorkingDirectory.path))
    }
}

/// When the prewarm runs and what waits for it (UpdatePrewarmer): once per
/// build, in the background, and Restart and Update waits for it, never
/// longer than its limit.
@MainActor
final class UpdatePrewarmerTests: XCTestCase {
    private final class Work: @unchecked Sendable {
        let lock = NSLock()
        var versions: [String] = []
        var gate = DispatchSemaphore(value: 0)
        var blocks = false
        func run(_ version: String) -> String {
            lock.withLock { versions.append(version) }
            if blocks { gate.wait() }
            return "ran \(version)"
        }
    }

    private func prewarmer(_ work: Work, cap: TimeInterval = 10) -> (UpdatePrewarmer, () -> [String]) {
        var lines: [String] = []
        let prewarmer = UpdatePrewarmer(cap: cap, log: { lines.append($0) }, work: { work.run($0) })
        return (prewarmer, { lines })
    }

    private func turn(until condition: () -> Bool, timeout: TimeInterval = 5) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    func testNothingRunningLetsTheInstallGoAtOnce() {
        let (prewarmer, _) = prewarmer(Work())
        var installed = false
        prewarmer.whenReady { installed = true }
        XCTAssertTrue(installed)
    }

    func testABuildIsPreparedOnceInTheBackground() {
        let work = Work()
        let (prewarmer, lines) = prewarmer(work)
        prewarmer.prepare(version: "2856")
        prewarmer.prepare(version: "2856")
        turn { !prewarmer.isRunning }
        prewarmer.prepare(version: "2856")
        turn { !prewarmer.isRunning }
        XCTAssertEqual(work.lock.withLock { work.versions }, ["2856"])
        XCTAssertEqual(lines(), ["ran 2856"])
        prewarmer.prepare(version: "2857")
        turn { !prewarmer.isRunning }
        XCTAssertEqual(work.lock.withLock { work.versions }, ["2856", "2857"], "a later build is prepared too")
    }

    func testTheInstallWaitsForTheRunningPrewarm() {
        let work = Work()
        work.blocks = true
        let (prewarmer, _) = prewarmer(work)
        prewarmer.prepare(version: "2856")
        XCTAssertTrue(prewarmer.isRunning, "on the main thread nothing waits: the run is on another queue")
        var installed = 0
        prewarmer.whenReady { installed += 1 }
        prewarmer.whenReady { installed += 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(installed, 0)
        work.gate.signal()
        turn { installed == 2 }
        XCTAssertEqual(installed, 2)
        XCTAssertFalse(prewarmer.isRunning)
    }

    func testTheInstallWaitsNoLongerThanTheCap() {
        let work = Work()
        work.blocks = true
        let (prewarmer, _) = prewarmer(work, cap: 0.3)
        prewarmer.prepare(version: "2856")
        var installed = 0
        let start = Date()
        prewarmer.whenReady { installed += 1 }
        turn { installed == 1 }
        XCTAssertEqual(installed, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        work.gate.signal()
        turn { !prewarmer.isRunning }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(installed, 1, "the install goes once")
    }
}

/// Where the prewarm is wired: its exit is main's first statement, and
/// Sparkle's two "staged and verified" moments start it.
final class UpdatePrewarmWiringTests: XCTestCase {
    private let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: shell.appendingPathComponent(path), encoding: .utf8)
    }

    func testThePrewarmRunExitsBeforeAnythingElseInMain() throws {
        let main = try source("Sources/ReArc/ReArcMain.swift")
        let body = try XCTUnwrap(main.range(of: "static func main() {")).upperBound
        let firstStatement = main[body...].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("//") }
        XCTAssertEqual(firstStatement, "UpdatePrewarm.exitIfPrewarmRun()")
    }

    func testSparklesStagedAndVerifiedMomentsStartThePrewarm() throws {
        let updater = try source("Sources/ReArc/Chromium/AppUpdater.swift")
        // Automatic Updates: Sparkle calls this only after its installer's first stage, which follows
        // the archive's EdDSA check and the extracted app's code-signature check.
        XCTAssertTrue(updater.contains("UpdatePrewarmer.shared.prepare(version: item.versionString)"))
        // The other route: showReady also follows that first stage.
        XCTAssertTrue(updater.contains("UpdatePrewarmer.shared.prepare(version: stagedVersion)"))
        // Sparkle's didExtractUpdate comes when its installer starts, before any check: never a trigger.
        let extract = try XCTUnwrap(updater.range(of: "didExtractUpdate item: SUAppcastItem) {"))
        let extractBody = updater[extract.upperBound...].prefix { $0 != "}" }
        XCTAssertFalse(extractBody.contains("Prewarm"))
    }

    func testEveryInstallWaitsForThePrewarm() throws {
        let updater = try source("Sources/ReArc/Chromium/AppUpdater.swift")
        XCTAssertTrue(updater.contains("immediateInstall = { UpdatePrewarmer.shared.whenReady(install) }"))
        XCTAssertTrue(updater.contains("let reply = UpdatePrewarmer.gated(reply)"), "showReady's Install, on both routes")
    }
}
