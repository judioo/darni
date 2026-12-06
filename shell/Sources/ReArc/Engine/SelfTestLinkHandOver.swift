import AppKit
import Darwin

/// How the self-test hands its own copy a link as another app would (security QD-02).
///
/// Until 2026-12-06 the self-test ran `open -g -a <this bundle> <link>`. LaunchServices
/// chooses who gets such a link: the copy running at that path, and when none is, a running
/// app with the same bundle identifier. A QA copy has the person's own Darni's identifier, so
/// on 2026-12-06 at 07:19 a clip agent's `open -g -a <copy path> <link>`, sent after its copy
/// had refused to start, opened the link in the person's Darni. The self-test's sends reached
/// its own copy only because that copy was up; nothing checked it.
///
/// A link is now a GetURL Apple Event addressed to one process number: the event
/// `ExternalLinkRouter` gets from LaunchServices for another app's link, with nobody choosing
/// a receiver. An event to a process number that has gone fails (procNotFound, -600) and
/// reaches nobody, so the person's Darni cannot answer it. Before each event the process is
/// looked at again: still running, and running from the bundle the sender means.
///
/// Not behind `REARC_CHROMIUM`, so `swift test` runs it: the refusals, and a real event to
/// the test's own process and to one that has gone.
enum SelfTestLinkHandOver {
    /// Why a link was not sent. Nothing was sent to anyone when one of these is thrown
    /// for that link.
    enum Refusal: Error, Equatable, CustomStringConvertible {
        /// No process has that number any more.
        case notRunning(pid: pid_t)
        /// The process runs from somewhere else: its number was reused, or it never was the copy.
        case notThatCopy(pid: pid_t, runsFrom: String, expected: String)
        /// The Apple Event manager refused the event (`status`), so nobody got it.
        case notSent(pid: pid_t, status: Int)

        var description: String {
            switch self {
            case .notRunning(let pid):
                return "no link sent: process \(pid) is not running"
            case .notThatCopy(let pid, let runsFrom, let expected):
                return "no link sent: process \(pid) runs \(runsFrom), not the copy at \(expected)"
            case .notSent(let pid, let status):
                return "the link reached nobody: the Apple Event to process \(pid) failed (\(status))"
            }
        }
    }

    /// The path of the program a process runs, or nil when the process has gone.
    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Why nothing may be sent to `pid` as the copy at `bundle`, or nil when it is that copy
    /// and running now. `bundle` is the copy's `.app`, or the folder a bare program runs from.
    static func refusal(toProcess pid: pid_t, runningFrom bundle: URL,
                        executablePath: (pid_t) -> String? = SelfTestLinkHandOver.executablePath(of:)) -> Refusal? {
        guard pid > 0, let path = executablePath(pid) else { return .notRunning(pid: pid) }
        let folder = bundle.resolvingSymlinksInPath().standardizedFileURL.path
        let program = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        guard program.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") else {
            return .notThatCopy(pid: pid, runsFrom: program, expected: folder)
        }
        return nil
    }

    /// One GetURL Apple Event to `pid` and no other process. No reply is waited for: an event
    /// to this process itself is handled before this returns, one to another process when its
    /// event loop next turns.
    static func postGetURL(_ link: URL, toProcess pid: pid_t) throws {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
                                           targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: link.absoluteString), forKeyword: keyDirectObject)
        do {
            _ = try event.sendEvent(options: [.noReply, .neverInteract], timeout: 5)
        } catch {
            throw Refusal.notSent(pid: pid, status: (error as NSError).code)
        }
    }

    /// Sends each link to `pid`, looking at the process again right before each one. The first
    /// refusal stops it: that link and the ones after it are sent to nobody. Returns how the
    /// links went, for the step's log line: it names the process.
    @discardableResult
    static func send(_ links: [URL], toProcess pid: pid_t, runningFrom bundle: URL,
                     executablePath: (pid_t) -> String? = SelfTestLinkHandOver.executablePath(of:),
                     post: (URL, pid_t) throws -> Void = SelfTestLinkHandOver.postGetURL) throws -> String {
        for link in links {
            if let refusal = refusal(toProcess: pid, runningFrom: bundle, executablePath: executablePath) { throw refusal }
            try post(link, pid)
        }
        return "GetURL Apple Event to process \(pid), checked running from \(bundle.lastPathComponent) before each"
    }
}
