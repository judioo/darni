import Foundation
import Testing
@testable import SidebarModel

/// Security QD-01: a launch that is not the person's own never resolves its
/// data root to the person's folder. The self-test, a launch probe and the
/// bench are given only an engine folder (`--user-data-dir`), and until
/// 2026-12-04 their shell data root stayed `~/Library/Application
/// Support/ReArc`: the self-test's debugger sessions were appended to the
/// person's `debugger.log`.
struct DataRootRuleTests {
    private let userRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ReArc", isDirectory: true)

    private func place(_ arguments: [String], _ environment: [String: String] = [:], shipped: Bool = false) -> ShellDataLocation.Place {
        ShellDataLocation.place(arguments: ["/Applications/Darni.app/Contents/MacOS/ReArc"] + arguments, environment: environment,
                                honoursOverride: !shipped, testProcess: false)
    }

    @Test func aPersonsLaunchRunsOnTheirOwnFolder() {
        #expect(place([]) == .person)
        #expect(place(["--no-onboarding"]) == .person)
        #expect(place(["https://example.com/"]) == .person)
        #expect(place([], [ShellDataLocation.environmentKey: ""]) == .person)
    }

    /// The release self-test's own command line (scripts/release.sh), and the forms beside it.
    @Test func theSelfTestGetsAFolderOfItsOwn() {
        #expect(place(["--rearc-selftest", "--user-data-dir=/tmp/run/profile"]) == .throwaway(.selfTest))
        #expect(place(["--user-data-dir=/tmp/run/profile", "--rearc-selftest"]) == .throwaway(.selfTest), "the mode, whatever the order")
        #expect(place(["--rearc-selftest"]) == .throwaway(.selfTest), "with no engine folder either")
        // The self-test's cold launches for blocking run this executable again.
        #expect(place(["--rearc-selftest", "--rearc-selftest-cold-blocking", "--user-data-dir=/tmp/cold",
                       "--rearc-selftest-cold-step=first"]) == .throwaway(.selfTest))
        #expect(place(["--rearc-selftest-cold-blocking"]) == .throwaway(.selfTest), "a cold launch's flag alone")
    }

    @Test func aLaunchProbeAndTheBenchGetAFolderOfTheirOwn() {
        #expect(place(["--rearc-launch-probe=/tmp/result", "--user-data-dir=/tmp/work/profile-open"]) == .throwaway(.launchProbe))
        #expect(place(["--rearc-launch-probe=/tmp/result"]) == .throwaway(.launchProbe))
        #expect(place(["--rearc-bench"]) == .throwaway(.bench))
        #expect(place(["--rearc-bench=ui,page", "--user-data-dir=/tmp/bench"]) == .throwaway(.bench))
        #expect(place(["--rearc-benchmark"]) == .person, "not the bench's flag")
    }

    /// An engine folder that is not the person's, and no shell folder: the
    /// person's sidebar and windows must not open on it.
    @Test func anotherEngineFolderAloneIsNotThePersonsLaunch() {
        #expect(place(["--user-data-dir=/tmp/elsewhere"]) == .throwaway(.engineFolder))
        #expect(place(["--user-data-dir", "/tmp/elsewhere"]) == .throwaway(.engineFolder))
        #expect(place(["--user-data-dir="]) == .throwaway(.engineFolder))
        // The person's own engine folder, named: where a launch without the flag runs anyway.
        let own = userRoot.appendingPathComponent("Chromium").path
        #expect(place(["--user-data-dir=\(own)"]) == .person)
        #expect(place(["--user-data-dir=\(own)/"]) == .person)
        #expect(place(["--user-data-dir=\(own)/Default"]) == .throwaway(.engineFolder), "a folder inside it is not it")
        #expect(place(["--user-data-dir=\(own)", "--rearc-selftest"]) == .throwaway(.selfTest), "a mode is never the person's launch")
        #expect(place(["--user-data-dirs=/tmp/x"]) == .person, "another switch")
    }

    @Test func aGivenFolderComesFirst() {
        let given = [ShellDataLocation.environmentKey: "/tmp/qa-data"]
        #expect(place([], given) == .given("/tmp/qa-data"))
        #expect(place(["--rearc-selftest", "--user-data-dir=/tmp/p"], given) == .given("/tmp/qa-data"))
        #expect(place(["--user-data-dir=/tmp/p"], given) == .given("/tmp/qa-data"))
        #expect(place([], [ShellDataLocation.environmentKey: "~/qa-data"]) == .given(NSHomeDirectory() + "/qa-data"))
    }

    /// RC-0.1.0-602 T-04: a shipped bundle runs on the person's folder and nothing
    /// in its arguments or environment moves it (it refuses to start with them).
    @Test func aShippedBundleIsAlwaysThePersons() {
        let given = [ShellDataLocation.environmentKey: "/tmp/prepared"]
        #expect(place([], given, shipped: true) == .person)
        #expect(place(["--rearc-selftest", "--user-data-dir=/tmp/p"], shipped: true) == .person)
        #expect(place(["--user-data-dir=/tmp/p"], given, shipped: true) == .person)
        #expect(ShellDataLocation.place(arguments: ["ReArc"], environment: [:], honoursOverride: false, testProcess: true) == .person)
    }

    @Test func theProgramsOwnPathIsNotAFlag() {
        #expect(ShellDataLocation.throwaway(arguments: ["--rearc-selftest"]) == nil)
        #expect(ShellDataLocation.throwaway(arguments: ["/tmp/--user-data-dir=/x/ReArc", "--no-onboarding"]) == nil)
        #expect(ShellDataLocation.throwaway(arguments: []) == nil)
    }

    @Test func aTestProcessNeverRunsOnThePersonsFolder() {
        #expect(ShellDataLocation.place(arguments: ["xctest"], environment: [:], honoursOverride: true, testProcess: true) == .throwaway(.testProcess))
        // This very process, unless the run was given a folder.
        if ProcessInfo.processInfo.environment[ShellDataLocation.environmentKey]?.isEmpty ?? true {
            #expect(ShellDataLocation.place == .throwaway(.testProcess))
        }
        #expect(ShellDataLocation.isOverridden)
        let root = ShellDataLocation.root.resolvingSymlinksInPath().path
        let person = userRoot.resolvingSymlinksInPath().path
        #expect(root != person && !root.hasPrefix(person + "/"), "the test process's data root \(root) is the person's")
    }

    /// Every default path the shell reads or writes derives from the one root.
    @Test func everyDefaultPathIsUnderTheRoot() {
        let root = ShellDataLocation.root.path + "/"
        let paths = [
            SidebarFilePersistence.defaultFileURL, WindowSessionFile.defaultFileURL, EaselFilePersistence.defaultDirectoryURL,
            CaptureFileStore.defaultDirectoryURL, WelcomePageAddress.directory(), WelcomePageAddress.fileURL(),
        ]
        for path in paths {
            #expect(path.path.hasPrefix(root), "\(path.path) is outside the data root")
        }
    }

    @Test func aThrowawayRootIsNewPrivateAndNeverReused() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("darni-root-rule-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let first = ShellDataLocation.makeThrowawayRoot(in: parent, pid: 4242)
        let second = ShellDataLocation.makeThrowawayRoot(in: parent, pid: 4242)
        #expect(first != second, "the same process number later is another run: it must not find this run's files")
        #expect(first.lastPathComponent.hasPrefix("darni-data-4242-"))
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int)
        #expect(mode == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: first.path).isEmpty)
    }
}
