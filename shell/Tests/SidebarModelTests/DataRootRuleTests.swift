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

    /// A verify copy (com.rearc.browser.verify) is never the person's own run: started with
    /// nothing said it is on its own default folder, and a mode or a given folder still comes first.
    @Test func aVerifyCopyIsNeverThePersonsLaunch() {
        func verify(_ arguments: [String], _ environment: [String: String] = [:], shipped: Bool = false) -> ShellDataLocation.Place {
            ShellDataLocation.place(arguments: ["/tmp/dist/Darni.app/Contents/MacOS/ReArc"] + arguments, environment: environment,
                                    honoursOverride: !shipped, testProcess: false, verifyCopy: true)
        }
        #expect(verify([]) == .verifyCopy)
        #expect(verify(["--no-onboarding", "https://example.com/"]) == .verifyCopy)
        #expect(verify(["--rearc-selftest", "--user-data-dir=/tmp/p"]) == .throwaway(.selfTest))
        #expect(verify(["--rearc-launch-probe=/tmp/r"]) == .throwaway(.launchProbe))
        #expect(verify([], [ShellDataLocation.environmentKey: "/tmp/qa-data"]) == .given("/tmp/qa-data"))
        // Whatever its Info.plist says (it refuses to start without its verification key).
        #expect(verify([], shipped: true) == .verifyCopy)
        #expect(verify([], [ShellDataLocation.environmentKey: "/tmp/qa-data"], shipped: true) == .verifyCopy)
        #expect(ShellDataLocation.Place.verifyCopy != .person, "so isOverridden is true: no iCloud, never the person's own run")
        // Every other copy: as before.
        #expect(place([]) == .person)
    }

    /// `isOverridden` is `place != .person` and nothing else: the gates that keep a run that
    /// is not the person's from iCloud read it (CloudKitSyncGate, CloudKitSyncTransport).
    @Test func theGatesReadThePlace() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/SidebarModel/ShellDataLocation.swift"), encoding: .utf8)
        #expect(source.contains("public static let isOverridden: Bool = place != .person"))
        #expect(source.contains("case .person, .verifyCopy: return defaultRoot"))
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

    // MARK: A throwaway root goes with its run

    private func scratch() throws -> URL {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("darni-root-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return parent
    }

    private func age(_ url: URL, hours: Double, from now: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-hours * 3600)], ofItemAtPath: url.path)
    }

    @Test func onlyAThrowawayRootsOwnNameIsOne() {
        #expect(ShellDataLocation.throwawayOwner(ofName: "darni-data-4242-9F431E1F") == 4242)
        #expect(ShellDataLocation.throwawayOwner(ofName: "darni-data-1-00000000") == 1)
        for name in ["darni-data-", "darni-data-4242", "darni-data-4242-", "darni-data--9F431E1F", "darni-data-4242-9F431E1", "darni-data-4242-9F431E1FA",
                     "darni-data-4242-9F431E1G", "darni-data-42x2-9F431E1F", "darni-data-4242-9F43-1E1F", "darni-data-99999999999-9F431E1F",
                     "Darni-data-4242-9F431E1F", "xdarni-data-4242-9F431E1F", "darni-owner-data-4242-9F431E1F", "ReArc", ".", ""] {
            #expect(ShellDataLocation.throwawayOwner(ofName: name) == nil, "\(name)")
        }
    }

    /// A root an ended run left behind more than a day ago is removed when the next one is made.
    @Test func rootsOlderThanADayOfEndedRunsAreSwept() throws {
        let parent = try scratch()
        defer { try? FileManager.default.removeItem(at: parent) }
        let now = Date()
        let fm = FileManager.default
        func make(_ name: String, hours: Double, file: Bool = true) throws -> URL {
            let url = parent.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: url.appendingPathComponent("rearc-selftest-shell-1"), withIntermediateDirectories: true)
            if file { try Data("{}".utf8).write(to: url.appendingPathComponent("rearc-selftest-shell-1/sidebar.json")) }
            try age(url, hours: hours, from: now)
            return url
        }
        let stale = try make("darni-data-101-AAAAAAAA", hours: 30)
        let fresh = try make("darni-data-2147483002-BBBBBBBB", hours: 23)
        let running = try make("darni-data-103-CCCCCCCC", hours: 72)
        let other = try make("darni-owner-data-104-DDDDDDDD", hours: 72)       // not a throwaway root's name
        let odd = try make("darni-data-105-EEEEEEE", hours: 72)                // seven digits: not one either
        let file = parent.appendingPathComponent("darni-data-106-FFFFFFFF")     // the name, but a file
        try Data("x".utf8).write(to: file)
        try age(file, hours: 72, from: now)
        let target = try make("kept-elsewhere", hours: 72)
        let link = parent.appendingPathComponent("darni-data-107-ABABABAB")     // the name, but a link
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        let removed = ShellDataLocation.sweepStaleThrowawayRoots(in: parent, now: now, isRunning: { $0 == 103 })
        #expect(removed == ["darni-data-101-AAAAAAAA"])
        #expect(!fm.fileExists(atPath: stale.path))
        for kept in [fresh, running, other, odd, file, target] {
            #expect(fm.fileExists(atPath: kept.path), "\(kept.lastPathComponent) was removed")
        }
        #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil, "a link is never followed or removed")
        #expect(fm.fileExists(atPath: target.appendingPathComponent("rearc-selftest-shell-1/sidebar.json").path))

        // Making a root sweeps first, and the new root is not swept by its own making.
        try age(fresh, hours: 25, from: Date())
        let made = ShellDataLocation.makeThrowawayRoot(in: parent, pid: 4242)
        #expect(!fm.fileExists(atPath: fresh.path))
        #expect(fm.fileExists(atPath: made.path))
    }

    /// Only a folder with a throwaway root's name is ever removed.
    @Test func onlyAThrowawayRootIsRemoved() throws {
        let parent = try scratch()
        defer { try? FileManager.default.removeItem(at: parent) }
        let fm = FileManager.default
        let root = ShellDataLocation.makeThrowawayRoot(in: parent, pid: 77)
        try Data("line".utf8).write(to: root.appendingPathComponent("debugger.log"))
        let other = parent.appendingPathComponent("ReArc", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let link = parent.appendingPathComponent("darni-data-78-ABCDEF12")
        try fm.createSymbolicLink(at: link, withDestinationURL: other)

        #expect(!ShellDataLocation.removeThrowawayRoot(other))
        #expect(!ShellDataLocation.removeThrowawayRoot(link), "a link with the name is not the folder")
        #expect(!ShellDataLocation.removeThrowawayRoot(parent))
        #expect(!ShellDataLocation.removeThrowawayRoot(ShellDataLocation.defaultRoot), "never the person's folder")
        #expect(fm.fileExists(atPath: other.path) && fm.fileExists(atPath: root.path))
        #expect(ShellDataLocation.removeThrowawayRoot(root))
        #expect(!fm.fileExists(atPath: root.path))
        #expect(!ShellDataLocation.removeThrowawayRoot(root), "gone already")
    }
}
