import XCTest

/// The waits the tests share (`TestWait`): each ends when what it waits for
/// has happened, and one that never happens is a failure with its name, not a
/// test that never ends.
@MainActor
final class TestWaitSupportTests: XCTestCase {
    private final class Flag: @unchecked Sendable {
        var isSet = false
    }

    func testTheMainQueuesTurnComesAfterWhatWasQueuedBeforeIt() {
        let ran = Flag()
        DispatchQueue.main.async { ran.isSet = true }
        XCTAssertFalse(ran.isSet, "queued, not run yet")
        XCTAssertTrue(TestWait.forMainQueue())
        XCTAssertTrue(ran.isSet)
    }

    func testSeveralTurnsFollowWorkThatQueuesItsNextStep() {
        let ran = Flag()
        DispatchQueue.main.async { DispatchQueue.main.async { ran.isSet = true } }
        XCTAssertTrue(TestWait.forMainQueue(turns: 2))
        XCTAssertTrue(ran.isSet)
    }

    /// One pass of the run loop that takes longer than a fixed sleep would
    /// have allowed: the wait is still there when the queue gets its turn.
    func testASlowPassOfTheRunLoopDoesNotEndTheWait() {
        let ran = Flag()
        let slow = Timer(timeInterval: 0, repeats: false) { _ in Thread.sleep(forTimeInterval: 0.3) }
        RunLoop.main.add(slow, forMode: .default)
        DispatchQueue.main.async { ran.isSet = true }
        XCTAssertTrue(TestWait.forMainQueue())
        XCTAssertTrue(ran.isSet)
    }

    func testAWaitEndsAsSoonAsItsConditionHolds() {
        let done = Flag()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { done.isSet = true }
        let began = Date()
        XCTAssertTrue(TestWait.until("the flag") { done.isSet })
        XCTAssertLessThan(Date().timeIntervalSince(began), TestWait.limit / 2, "it did not wait out its limit")
    }

    func testAConditionThatNeverHoldsIsAFailureWithItsName() {
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.compactDescription.contains("timed out after 0.2 s waiting for what never happens") }
        XCTExpectFailure("the wait reports what it waited for", options: options)
        XCTAssertFalse(TestWait.until("what never happens", timeout: 0.2) { false })
    }

    func testAnAnswerIsHandedOn() async throws {
        let answer = try await TestWait.answer("a quick answer") {
            try await Task.sleep(nanoseconds: 10_000_000)
            return 7
        }
        XCTAssertEqual(answer, 7)
    }

    func testAnErrorIsHandedOn() async {
        struct Refused: Error {}
        do {
            _ = try await TestWait.answer("a refusal") { () async throws -> Int in throw Refused() }
            XCTFail("the error was not thrown")
        } catch {
            XCTAssertTrue(error is Refused)
        }
    }

    /// What a completion handler that is never called does to an `await`: here it ends, as a failure.
    func testAnAnswerThatNeverComesIsAFailureWithItsNameAndTheTestGoesOn() async {
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.compactDescription.contains("no answer in 0.2 s: an answer that never comes") }
        XCTExpectFailure("the wait reports what did not answer", options: options)
        do {
            _ = try await TestWait.answer("an answer that never comes", timeout: 0.2) {
                await withUnsafeContinuation { (_: UnsafeContinuation<Int, Never>) in }
            }
            XCTFail("it returned without an answer")
        } catch {
            XCTAssertTrue(error is TestWait.TimedOut)
        }
    }
}
