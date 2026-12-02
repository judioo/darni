import Foundation
import XCTest

/// The self-test has two limits: its own (`ChromiumSelfTest.watchdogSeconds`, compiled only with
/// the engine) and release.sh's (`SELFTEST_TIMEOUT`). Run 5 of the 12-03 engine (5d and 5f, 12-02)
/// was stopped by the self-test's own 300 s while release.sh's had been raised. The full self-test
/// now takes over 300 s; the self-test's limit stays below release.sh's, so its message comes first.
final class SelfTestWatchdogTests: XCTestCase {
    func testTheSelfTestsLimitIsAbove300SecondsAndBelowReleaseSh() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let selfTest = try String(contentsOf: shell.appendingPathComponent("Sources/ReArc/Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        let release = try String(contentsOf: shell.appendingPathComponent("scripts/release.sh"), encoding: .utf8)
        func number(after prefix: String, in text: String) throws -> Double {
            let start = try XCTUnwrap(text.range(of: prefix), "no \(prefix)")
            let digits = text[start.upperBound...].prefix { $0.isNumber || $0 == "." }
            return try XCTUnwrap(Double(digits), "\(prefix)\(digits)")
        }
        let own = try number(after: "static let watchdogSeconds = ", in: selfTest)
        let releaseLimit = try number(after: "\nSELFTEST_TIMEOUT=", in: release)
        XCTAssertGreaterThanOrEqual(own, 400, "the full self-test takes over 300 s")
        XCTAssertLessThan(own, releaseLimit, "release.sh's watchdog must stay above the self-test's own")
    }
}
