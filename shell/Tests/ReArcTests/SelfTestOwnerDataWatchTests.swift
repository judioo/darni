import CryptoKit
import SidebarModel
import XCTest
@testable import ReArc

/// Security QD-01: the self-test reads the person's data folder before and
/// after the run (top-level names; each file's size, time, file number and
/// SHA-256) and fails on any difference. These tests use a folder of their
/// own that looks like one; the real folder is never read here.
final class SelfTestOwnerDataWatchTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Chromium/Default", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Favicons", isDirectory: true), withIntermediateDirectories: true)
        try Data("{\"spaces\":[]}".utf8).write(to: url.appendingPathComponent("sidebar.json"))
        try Data("{\"windows\":[]}".utf8).write(to: url.appendingPathComponent("window-session.json"))
        try Data("2026-12-03T18:01:02Z debugger attach extension=abc tab=T session=1\n".utf8).write(to: url.appendingPathComponent("debugger.log"))
        try Data("state".utf8).write(to: url.appendingPathComponent("Chromium/Local State"))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testAFolderLeftAloneIsNoProblem() throws {
        let folder = try folder()
        let watch = SelfTestOwnerDataWatch(folder: folder)
        XCTAssertNil(watch.finish(others: []))
        XCTAssertNil(watch.finish(others: [4242]), "another Darni running is no fault by itself")
        XCTAssertTrue(watch.summary.contains("5 name(s) at its top level, 3 file(s)"), watch.summary)
    }

    /// What happened until 2026-12-04: thirteen lines appended to the person's debugger.log.
    func testAnAppendedLogLineFailsTheRun() throws {
        let folder = try folder()
        let watch = SelfTestOwnerDataWatch(folder: folder)
        let file = folder.appendingPathComponent("debugger.log")
        let was = try Data(contentsOf: file).count
        let line = Data("2026-12-04T08:55:12Z debugger attach extension=hcpfgimmhnfcdifeelpokgedjohbkjmk tab=Q session=1\n".utf8)
        let handle = try FileHandle(forWritingTo: file)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.close()
        let problem = try XCTUnwrap(watch.finish(others: []))
        XCTAssertTrue(problem.contains("\"debugger.log\" has other contents (\(was) → \(was + line.count) bytes"), problem)
        XCTAssertTrue(problem.contains("security QD-01") && problem.contains("Nothing was put back"), problem)
        XCTAssertTrue(problem.contains("No other Darni with this bundle identifier is running"), problem)
        XCTAssertFalse(problem.contains("sidebar.json") || problem.contains("window-session.json"), "only what changed is named: \(problem)")
        XCTAssertFalse(problem.contains("hcpfgimmhnfcdifeelpokgedjohbkjmk"), "never a file's contents")
    }

    /// A file saved again with the same bytes (an atomic write) is still a write.
    func testAFileWrittenAgainWithTheSameContentsFailsTheRun() throws {
        let folder = try folder()
        let file = folder.appendingPathComponent("window-session.json")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_000_000)], ofItemAtPath: file.path)
        let watch = SelfTestOwnerDataWatch(folder: folder)
        try Data("{\"windows\":[]}".utf8).write(to: file, options: [.atomic])
        let problem = try XCTUnwrap(watch.finish(others: [99266]))
        XCTAssertTrue(problem.contains("\"window-session.json\" was written again with the same contents"), problem)
        XCTAssertTrue(problem.contains("Another Darni is running (pid 99266)") && problem.contains("cannot tell its saves from a write by the run"), problem)
    }

    /// Other bytes of the same length, with the file's time put back: only the contents tell.
    func testOtherContentsOfTheSameSizeAndTimeFailTheRun() throws {
        let folder = try folder()
        let file = folder.appendingPathComponent("sidebar.json")
        let time = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        let watch = SelfTestOwnerDataWatch(folder: folder)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("{\"spaces\":[7}".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        let problem = try XCTUnwrap(watch.finish(others: []))
        XCTAssertTrue(problem.contains("\"sidebar.json\" has other contents (13 → 13 bytes"), problem)
    }

    func testANewNameAndAMissingNameFailTheRun() throws {
        let folder = try folder()
        let watch = SelfTestOwnerDataWatch(folder: folder)
        try Data("x".utf8).write(to: folder.appendingPathComponent("scripting.log"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Logs", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("sidebar.json"))
        let problem = try XCTUnwrap(watch.finish(others: []))
        XCTAssertTrue(problem.contains("\"Logs\" is new") && problem.contains("\"scripting.log\" is new") && problem.contains("\"sidebar.json\" is gone"), problem)
    }

    /// Folders are listed by name and not looked into: the engine's profile changes all the time while a Darni runs.
    func testWhatIsInsideAFolderIsNotJudged() throws {
        let folder = try folder()
        let watch = SelfTestOwnerDataWatch(folder: folder)
        try Data("other".utf8).write(to: folder.appendingPathComponent("Chromium/Local State"), options: [.atomic])
        try Data("icon".utf8).write(to: folder.appendingPathComponent("Favicons/example.png"))
        XCTAssertNil(watch.finish(others: []))
    }

    func testTheFolderItselfMadeOrGone() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-watch-none-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: missing) }
        let watch = SelfTestOwnerDataWatch(folder: missing)
        XCTAssertNil(watch.finish(others: []))
        XCTAssertTrue(watch.summary.contains("there is no"), watch.summary)
        try FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        XCTAssertTrue(try XCTUnwrap(watch.finish(others: [])).contains("the folder itself was made"))

        let folder = try folder()
        let second = SelfTestOwnerDataWatch(folder: folder)
        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(try XCTUnwrap(second.finish(others: [])).contains("the folder itself is gone"))
    }

    /// Reading leaves every file as it was, and a link is never followed.
    func testTheWatchOnlyReads() throws {
        let folder = try folder()
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-watch-target-\(UUID().uuidString)")
        try Data("outside".utf8).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("linked.json"), withDestinationURL: outside)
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
        let watch = SelfTestOwnerDataWatch(folder: folder)
        XCTAssertNil(watch.finish(others: []))
        XCTAssertEqual(try facts(), before)
        let link = try XCTUnwrap(SelfTestOwnerDataWatch.snapshot(of: folder)?["linked.json"])
        XCTAssertFalse(link.isFile)
        XCTAssertNil(link.digest, "a link's target is not read")
        let file = try XCTUnwrap(SelfTestOwnerDataWatch.snapshot(of: folder)?["sidebar.json"])
        XCTAssertEqual(file.digest, SHA256.hash(data: Data("{\"spaces\":[]}".utf8)).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(file.size, 13)
    }

    func testANameWithControlCharactersStaysOnOneLine() {
        XCTAssertEqual(SelfTestOwnerDataWatch.printable("a\nb\u{1b}[0m"), "a?b?[0m")
    }

    // MARK: The launch's own data root

    func testASelfTestOnThePersonsFolderDoesNotRun() {
        let person = URL(fileURLWithPath: "/Users/someone/Library/Application Support/ReArc", isDirectory: true)
        let own = URL(fileURLWithPath: "/private/var/folders/xx/T/darni-data-77-abcd1234", isDirectory: true)
        XCTAssertNil(SelfTestOwnerDataWatch.rootProblem(root: own, place: .throwaway(.selfTest), personRoot: person))
        XCTAssertNil(SelfTestOwnerDataWatch.rootProblem(root: URL(fileURLWithPath: "/tmp/qa-data"), place: .given("/tmp/qa-data"), personRoot: person))
        let refused: [(URL, ShellDataLocation.Place)] = [
            (person, .person), (person, .given(person.path)), (person.appendingPathComponent("Logs"), .given(person.path + "/Logs")), (own, .person),
        ]
        for (root, place) in refused {
            let problem = SelfTestOwnerDataWatch.rootProblem(root: root, place: place, personRoot: person)
            XCTAssertTrue(problem?.contains("Nothing was run") == true, "\(root.path) \(place)")
        }
        // A folder that only begins with the same letters is another folder.
        XCTAssertNil(SelfTestOwnerDataWatch.rootProblem(root: URL(fileURLWithPath: person.path + "-qa"), place: .given(person.path + "-qa"), personRoot: person))
        XCTAssertTrue(SelfTestOwnerDataWatch.rootSummary(root: own, place: .throwaway(.selfTest)).contains("made for the self-test"))
        // This test process's own root is one a self-test could run on.
        XCTAssertNil(SelfTestOwnerDataWatch.rootProblem())
    }

    func testOtherCopiesAreFoundByBundleIdentifierWithoutThisProcess() {
        XCTAssertEqual(SelfTestOwnerDataWatch.otherInstances(bundleIdentifier: nil), [])
        XCTAssertEqual(SelfTestOwnerDataWatch.otherInstances(bundleIdentifier: "com.rearc.browser.no-such-app-\(UUID().uuidString)"), [])
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(SelfTestOwnerDataWatch.otherInstances(bundleIdentifier: "com.apple.finder", own: own).contains(own))
    }
}
