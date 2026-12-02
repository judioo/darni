import Foundation
import XCTest
@testable import ReArc
import SidebarModel

/// Security, 12-02 15:19: the self-test reads the screen only when the person running it opts in.
/// A capture raised macOS's screen-access prompt in run 5b of the 12-03 engine although the
/// preflight said yes.
final class SelfTestScreenCaptureTests: XCTestCase {
    private let release: [String: Any] = [ShippedBuild.releaseKey: true, ShippedBuild.verificationKey: true]
    private let shipped: [String: Any] = [ShippedBuild.releaseKey: true]
    private let optedIn = [SelfTestScreenCapture.optInKey: "1"]

    func testNoOptInMeansNoCaptureEvenWithScreenRecordingGranted() throws {
        var asked = 0
        for info in [release, [:]] as [[String: Any]] {
            for environment in [[:], [SelfTestScreenCapture.optInKey: "0"], ["REARC_RELEASE_VERIFICATION": "1"]] {
                let why = try XCTUnwrap(SelfTestScreenCapture.skipReason(environment: environment, infoDictionary: info,
                                                                        preflight: { asked += 1; return true }))
                XCTAssertTrue(why.contains("not opted in"), why)
            }
        }
        XCTAssertEqual(asked, 0, "without the opt-in the preflight is not even called")
    }

    func testAnOptedInUnshippedBundleCapturesOnlyWithAccess() {
        XCTAssertNil(SelfTestScreenCapture.skipReason(environment: optedIn, infoDictionary: release, preflight: { true }))
        XCTAssertNil(SelfTestScreenCapture.skipReason(environment: optedIn, infoDictionary: [:], preflight: { true }), "a development build")
        XCTAssertEqual(SelfTestScreenCapture.skipReason(environment: optedIn, infoDictionary: release, preflight: { false }),
                       "no Screen Recording access")
    }

    func testAShippedBundleNeverReadsTheOptIn() {
        var asked = 0
        XCTAssertEqual(SelfTestScreenCapture.skipReason(environment: optedIn, infoDictionary: shipped, preflight: { asked += 1; return true }),
                       "a shipped bundle never reads the screen")
        XCTAssertEqual(asked, 0)
    }

    /// ScreenCaptureKit is used by the self-test only behind the helper, in `onScreenVideo`; the
    /// opt-in is read only by the helper; release.sh and the screen-run guard never name it.
    func testScreenCaptureKitOnlyBehindTheHelperAndTheOptInNamedNowhereElse() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func read(_ path: String) throws -> String { try String(contentsOf: shell.appendingPathComponent(path), encoding: .utf8) }
        let selfTest = try read("Sources/ReArc/Chromium/ChromiumSelfTest.swift")
        let start = try XCTUnwrap(selfTest.range(of: "private func onScreenVideo("))
        let gate = try XCTUnwrap(selfTest.range(of: "if let why = SelfTestScreenCapture.currentSkipReason() {", range: start.upperBound..<selfTest.endIndex))
        let end = try XCTUnwrap(selfTest.range(of: "\n    }\n", range: gate.upperBound..<selfTest.endIndex))
        for name in ["SCShareableContent", "SCScreenshotManager", "SCStream", "CGWindowListCreateImage", "CGDisplayCreateImage", "CGRequestScreenCaptureAccess"] {
            var from = selfTest.startIndex
            while let found = selfTest.range(of: name, range: from..<selfTest.endIndex) {
                XCTAssertTrue(found.lowerBound > gate.upperBound && found.upperBound < end.lowerBound,
                              "\(name) used in the self-test outside onScreenVideo's gated part")
                from = found.upperBound
            }
        }
        XCTAssertNil(selfTest.range(of: "CGPreflightScreenCaptureAccess"), "the preflight is the helper's")
        XCTAssertNil(selfTest.range(of: SelfTestScreenCapture.optInKey))
        for path in ["scripts/release.sh", "scripts/release/screen-run-guard.sh"] {
            XCTAssertNil(try read(path).range(of: SelfTestScreenCapture.optInKey), "\(path) names the opt-in")
        }
        let helper = try read("Sources/ReArc/Engine/SelfTestScreenCapture.swift")
        XCTAssertNotNil(helper.range(of: "environment[optInKey] == \"1\""))
        let sources = try FileManager.default.subpathsOfDirectory(atPath: shell.appendingPathComponent("Sources").path)
            .filter { $0.hasSuffix(".swift") && $0 != "ReArc/Engine/SelfTestScreenCapture.swift" }
        for path in sources {
            XCTAssertNil(try read("Sources/" + path).range(of: "REARC_SELFTEST_SCREEN_CAPTURE"), "\(path) reads the opt-in")
        }
    }
}
