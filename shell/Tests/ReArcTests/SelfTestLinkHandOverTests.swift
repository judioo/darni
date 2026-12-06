import AppKit
import XCTest
@testable import ReArc

/// Security QD-02: a test link goes to one process by its number, after a look that the
/// process is running and is the copy meant, and to nobody when it is not. On 2026-12-06
/// `open -g -a <copy path> <link>` with no copy running opened the link in the person's
/// own Darni, which LaunchServices found by the bundle identifier the two share.
@MainActor
final class SelfTestLinkHandOverTests: XCTestCase {
    private let own = ProcessInfo.processInfo.processIdentifier
    private let link = URL(string: "http://127.0.0.1:9/qd-02?n=1")!
    private let copy = URL(fileURLWithPath: "/tmp/qd-02/Darni.app", isDirectory: true)

    /// Records GetURL Apple Events this process receives, as `ExternalLinkRouter` does.
    private final class Receiver: NSObject {
        var links: [String] = []

        @objc func handle(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
            links.append(event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue ?? "")
        }

        func install() {
            NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handle(_:withReplyEvent:)),
                                                         forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        }

        func remove() {
            NSAppleEventManager.shared().removeEventHandler(forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        }
    }

    /// The folder this test's own program runs from: the "bundle" of a process with none.
    private var ownFolder: URL {
        URL(fileURLWithPath: SelfTestLinkHandOver.executablePath(of: own) ?? "/", isDirectory: false).deletingLastPathComponent()
    }

    /// A process number nothing has: a child that ran and was waited for.
    private func endedProcess() throws -> pid_t {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        return child.processIdentifier
    }

    // MARK: The look before a send

    func testACopyThatIsNotRunningIsRefused() throws {
        let gone = try endedProcess()
        XCTAssertNil(SelfTestLinkHandOver.executablePath(of: gone), "the child has ended")
        XCTAssertEqual(SelfTestLinkHandOver.refusal(toProcess: gone, runningFrom: copy), .notRunning(pid: gone))
        XCTAssertEqual(SelfTestLinkHandOver.refusal(toProcess: 0, runningFrom: copy), .notRunning(pid: 0))
        XCTAssertEqual(SelfTestLinkHandOver.refusal(toProcess: -1, runningFrom: copy), .notRunning(pid: -1))
    }

    /// The person's Darni has another path: a process number that is theirs, or a reused one,
    /// is never taken for the copy.
    func testAProcessRunningFromAnotherPlaceIsRefused() {
        let owners: (pid_t) -> String? = { _ in "/Applications/Darni.app/Contents/MacOS/ReArc" }
        XCTAssertEqual(SelfTestLinkHandOver.refusal(toProcess: 439, runningFrom: copy, executablePath: owners),
                       .notThatCopy(pid: 439, runsFrom: "/Applications/Darni.app/Contents/MacOS/ReArc", expected: copy.resolvingSymlinksInPath().path))
        // A folder whose name only starts the same is another place.
        let sibling: (pid_t) -> String? = { _ in "/tmp/qd-02/Darni.app.old/Contents/MacOS/ReArc" }
        XCTAssertNotNil(SelfTestLinkHandOver.refusal(toProcess: 7, runningFrom: URL(fileURLWithPath: "/tmp/qd-02/Darni.app"), executablePath: sibling))
        let inside: (pid_t) -> String? = { _ in "/tmp/qd-02/Darni.app/Contents/MacOS/ReArc" }
        XCTAssertNil(SelfTestLinkHandOver.refusal(toProcess: 7, runningFrom: URL(fileURLWithPath: "/tmp/qd-02/Darni.app"), executablePath: inside))
        XCTAssertNil(SelfTestLinkHandOver.refusal(toProcess: own, runningFrom: ownFolder), "this process, from its own folder")
    }

    func testNothingIsSentToACopyThatIsNotRunning() throws {
        let gone = try endedProcess()
        var posted: [URL] = []
        XCTAssertThrowsError(try SelfTestLinkHandOver.send([link, link], toProcess: gone, runningFrom: copy, post: { link, _ in posted.append(link) })) {
            XCTAssertEqual($0 as? SelfTestLinkHandOver.Refusal, .notRunning(pid: gone))
        }
        XCTAssertEqual(posted, [], "no link left for anybody")
    }

    /// The look is made again before every link, not once for the batch: a copy that ends
    /// after the first link gets the first and nobody gets the rest.
    func testEachLinkIsCheckedRightBeforeItIsSent() {
        var looks = 0
        let endsAfterOne: (pid_t) -> String? = { _ in
            looks += 1
            return looks == 1 ? "/tmp/qd-02/Darni.app/Contents/MacOS/ReArc" : nil
        }
        var posted: [String] = []
        let links = (1 ... 3).map { URL(string: "http://127.0.0.1:9/qd-02?n=\($0)")! }
        XCTAssertThrowsError(try SelfTestLinkHandOver.send(links, toProcess: 4242, runningFrom: copy, executablePath: endsAfterOne,
                                                           post: { link, pid in posted.append("\(pid) \(link.query ?? "")") })) {
            XCTAssertEqual($0 as? SelfTestLinkHandOver.Refusal, .notRunning(pid: 4242))
        }
        XCTAssertEqual(posted, ["4242 n=1"])
        XCTAssertEqual(looks, 2, "one look per link, and the refusal ended it")
    }

    func testTheResultNamesTheProcessItSentTo() throws {
        let how = try SelfTestLinkHandOver.send([link], toProcess: own, runningFrom: ownFolder, post: { _, _ in })
        XCTAssertTrue(how.contains("process \(own)"), how)
    }

    // MARK: The event itself

    /// The route end to end, with no LaunchServices: the event arrives as the GetURL event
    /// another app's link is, with the link whole.
    func testALinkReachesThisProcessAsAGetURLEvent() throws {
        _ = NSApplication.shared
        let receiver = Receiver()
        receiver.install()
        defer { receiver.remove() }
        let links = [link, URL(string: "http://127.0.0.1:9/qd-02?n=2&q=a%20b#part")!]
        try SelfTestLinkHandOver.send(links, toProcess: own, runningFrom: ownFolder)
        XCTAssertTrue(TestWait.until("both links arrived", timeout: 5) { receiver.links.count == 2 })
        XCTAssertEqual(receiver.links, links.map(\.absoluteString))
    }

    /// What `open -a` could not promise: an event to a process that has gone fails, and no
    /// other process gets it. This one has a GetURL handler, as the person's Darni has, and
    /// gets nothing.
    func testAnEventToAProcessThatHasGoneReachesNobody() throws {
        _ = NSApplication.shared
        let receiver = Receiver()
        receiver.install()
        defer { receiver.remove() }
        let gone = try endedProcess()
        XCTAssertThrowsError(try SelfTestLinkHandOver.postGetURL(link, toProcess: gone)) { error in
            guard case .notSent(let pid, let status)? = error as? SelfTestLinkHandOver.Refusal else { return XCTFail("\(error)") }
            XCTAssertEqual(pid, gone)
            XCTAssertEqual(status, Int(procNotFound), "procNotFound: no eligible process")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(receiver.links, [], "the event went to nobody")
    }

    /// The self-test sends its links this way and no other: no `open` in the Chromium host.
    func testTheSelfTestNeverAsksLaunchServicesToChooseAReceiver() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc", isDirectory: true)
        var read = 0
        for case let file as URL in FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)! where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            read += 1
            // Comments may tell the story; code may not run `open`.
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            XCTAssertFalse(code.contains("/usr/bin/open"), "\(file.lastPathComponent) runs open: a link by path or bundle id can reach the person's Darni")
        }
        XCTAssertGreaterThan(read, 100, "the shell's sources were read")
        let selfTest = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        XCTAssertTrue(selfTest.contains("SelfTestLinkHandOver.send(links, toProcess: ProcessInfo.processInfo.processIdentifier"))
    }
}
