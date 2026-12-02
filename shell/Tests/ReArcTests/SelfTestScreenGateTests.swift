import Foundation
import XCTest
@testable import ReArc

/// Security, 12-02 (low should-fix after run 5 of the 12-03 engine failed partway on a locked
/// screen): the self-test refuses to start on a locked screen and says why.
final class SelfTestScreenGateTests: XCTestCase {
    func testALockedScreenRefusesTheStartAndSaysWhy() throws {
        let refusal = try XCTUnwrap(SelfTestScreenGate.refusal(session: ["CGSSessionScreenIsLocked": true, "kCGSSessionOnConsoleKey": true]))
        XCTAssertTrue(refusal.hasPrefix(SelfTestScreenGate.refusedLine), refusal)
        XCTAssertTrue(refusal.contains("CGSSessionScreenIsLocked"))
        XCTAssertNotNil(SelfTestScreenGate.refusal(session: ["CGSSessionScreenIsLocked": 1]), "the key as a number")
        XCTAssertEqual(SelfTestScreenGate.refusedStatus, 75)
    }

    func testAnUnlockedScreenStarts() {
        XCTAssertNil(SelfTestScreenGate.refusal(session: ["CGSSessionScreenIsLocked": false, "kCGSSessionOnConsoleKey": true]))
        XCTAssertNil(SelfTestScreenGate.refusal(session: ["kCGSSessionOnConsoleKey": true]), "no lock key: macOS leaves it out when unlocked")
        XCTAssertNil(SelfTestScreenGate.refusal(session: nil), "no session dictionary: nothing to go by")
    }

    /// ChromiumHost (compiled only with the engine) asks the gate before it makes the self-test,
    /// and release.sh names the refusal instead of reporting a failed run.
    func testTheLauncherAsksBeforeTheSelfTestStartsAndReleaseShNamesIt() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let host = try String(contentsOf: shell.appendingPathComponent("Sources/ReArc/Chromium/ChromiumHost.swift"), encoding: .utf8)
        let gate = try XCTUnwrap(host.range(of: "if options.selfTest, let refusal = SelfTestScreenGate.currentRefusal()"))
        let made = try XCTUnwrap(host.range(of: "let test = ChromiumSelfTest(runtime: runtime)"))
        XCTAssertLessThan(gate.lowerBound, made.lowerBound, "the gate runs before the self-test is made")
        let afterGate = host[gate.lowerBound...]
        let exitCall = try XCTUnwrap(afterGate.range(of: "exit(SelfTestScreenGate.refusedStatus)"))
        XCTAssertLessThan(exitCall.lowerBound, made.lowerBound, "a refused start exits before the engine runs")
        let release = try String(contentsOf: shell.appendingPathComponent("scripts/release.sh"), encoding: .utf8)
        XCTAssertTrue(release.contains("[[ $status != 75 ]] || die \"self-test not run: the screen is locked"))
    }
}
