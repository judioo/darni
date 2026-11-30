import Foundation
import XCTest

/// Waiting in a test for something the main run loop or another process still
/// has to do, without a fixed sleep.
///
/// A fixed sleep (`RunLoop.main.run(until:)` in a loop for 0.2 s, say) states
/// how long the work may take, and on a loaded Mac the work took longer. In
/// full runs (2026-11-29 and 11-30; on the 30th beside other `swift test`
/// runs) the sidebar table's queued rebuild had not run after 0.2 s of the
/// run loop (`Perf5ListTableTests`), and a popover's content had not moved
/// 0.1 s after the popover was given a size
/// (`PopoverContentSizeKeeperTests`). Each passed alone. The waits here end
/// when the work is done, and fail with a message when it is not done within
/// a limit far longer than the work ever takes: a wait can neither be too
/// short nor hold the run for good.
///
/// `forMainQueue` and `until` spin the main run loop, so they are for a
/// synchronous test, `setUp()` or `tearDown()`. An `async` one runs as a job
/// of the main queue, and the main queue runs none of its other blocks while a
/// run loop spins inside a job: there `forMainQueue` fails after its limit.
/// An `async` test waits with `await` (`answer`).
enum TestWait {
    /// Long enough for any Mac the tests run on; reached only when the awaited thing never happens.
    static let limit: TimeInterval = 30

    /// "30", "0.2": a limit as a message prints it.
    nonisolated static func seconds(_ interval: TimeInterval) -> String { String(format: "%g", interval) }

    /// Runs the main run loop until every block that is on the main queue now
    /// has run. The main queue runs in order, so a block queued here runs
    /// after them: once it has run, they have. `turns` repeats that for work
    /// that queues its next step from the main queue.
    @MainActor
    @discardableResult
    static func forMainQueue(turns: Int = 1, timeout: TimeInterval = limit,
                             file: StaticString = #filePath, line: UInt = #line) -> Bool {
        for turn in 1...max(turns, 1) {
            let ran = XCTestExpectation(description: "the main queue's turn \(turn)")
            DispatchQueue.main.async { ran.fulfill() }
            guard XCTWaiter().wait(for: [ran], timeout: timeout) == .completed else {
                XCTFail("the main queue did not run a block in \(seconds(timeout)) s", file: file, line: line)
                return false
            }
        }
        return true
    }

    /// Runs the main run loop until `condition` holds. False, with a failure
    /// naming `what`, when it does not hold within `timeout`.
    @MainActor
    @discardableResult
    static func until(_ what: String, timeout: TimeInterval = limit, file: StaticString = #filePath, line: UInt = #line,
                      _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out after \(seconds(timeout)) s waiting for \(what)", file: file, line: line)
                return false
            }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return true
    }

    @MainActor
    private final class Once {
        var settled = false
    }

    struct TimedOut: Error, CustomStringConvertible {
        let what: String
        let seconds: TimeInterval
        var description: String { "no answer in \(TestWait.seconds(seconds)) s: \(what)" }
    }

    /// `work`'s result, or a failure naming `what` and a thrown `TimedOut`
    /// when `work` has not ended within `timeout`.
    ///
    /// For an `await` on another process (WebKit's pages and its network
    /// process answer from their own): with no limit, an answer that does not
    /// come holds the test, and with it the whole `swift test`, for good.
    /// `work` is left running when its time is up; a completion handler that
    /// is never called cannot be cancelled.
    @MainActor
    static func answer<T>(_ what: String, timeout: TimeInterval = limit, file: StaticString = #filePath, line: UInt = #line,
                          _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            // Both tasks are on the main actor: whichever ends first settles it, and the other finds it settled.
            let once = Once()
            let job = Task { @MainActor in
                let result: Result<T, Error>
                do { result = .success(try await work()) } catch { result = .failure(error) }
                guard !once.settled else { return }
                once.settled = true
                continuation.resume(with: result)
            }
            Task { @MainActor in
                let deadline = Date().addingTimeInterval(timeout)
                while !once.settled, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
                guard !once.settled else { return }
                once.settled = true
                job.cancel()
                let timedOut = TimedOut(what: what, seconds: timeout)
                XCTFail(timedOut.description, file: file, line: line)
                continuation.resume(throwing: timedOut)
            }
        }
    }
}
