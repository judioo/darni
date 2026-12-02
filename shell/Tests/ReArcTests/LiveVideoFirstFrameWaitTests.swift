import AppKit
import XCTest
@testable import ReArc

/// Run 5i of the 12-03 engine (12-03 01:30): the private tab's panel was checked 0.24 s before the
/// engine's first frame there and read `noRemoteLayer`. The check now waits for the remote layer,
/// bounded, and a view still without it after the wait still fails.
@MainActor
final class LiveVideoFirstFrameWaitTests: XCTestCase {
    func testItWaitsUntilTheLayerArrives() async {
        var calls = 0
        let start = Date()
        let presentation = await LiveVideoPresentation.awaitingFirstFrame(timeout: 5, poll: 0.01) {
            calls += 1
            return calls < 4 ? .noRemoteLayer : .inView
        }
        XCTAssertEqual(presentation, .inView)
        XCTAssertEqual(calls, 4)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testANeverArrivingLayerIsStillNoRemoteLayerAfterTheBoundedWait() async {
        var calls = 0
        let start = Date()
        let presentation = await LiveVideoPresentation.awaitingFirstFrame(timeout: 0.3, poll: 0.02) {
            calls += 1
            return .noRemoteLayer
        }
        let waited = Date().timeIntervalSince(start)
        XCTAssertEqual(presentation, .noRemoteLayer, "a panel still black after the wait still fails the check")
        XCTAssertGreaterThanOrEqual(waited, 0.3)
        XCTAssertLessThan(waited, 2, "the wait is bounded")
        XCTAssertGreaterThan(calls, 2)
    }

    func testAnyOtherAnswerEndsTheWaitAtOnceAndIsKept() async {
        for answer in [LiveVideoPresentation.inView, .hidden, .outsideView(origin: .zero, expected: CGPoint(x: 0, y: 10))] {
            var calls = 0
            let presentation = await LiveVideoPresentation.awaitingFirstFrame(timeout: 5, poll: 0.01) {
                calls += 1
                return answer
            }
            XCTAssertEqual(presentation, answer)
            XCTAssertEqual(calls, 1, "no wait when the layer is there: a misplaced or hidden picture fails at once")
        }
    }

    func testTheDefaultBoundIsAbout12Seconds() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: shell.appendingPathComponent("Sources/ReArc/Engine/LiveVideo.swift"), encoding: .utf8)
        XCTAssertNotNil(source.range(of: "static func awaitingFirstFrame(timeout: TimeInterval = 12,"))
        let selfTest = try String(contentsOf: shell.appendingPathComponent("Sources/ReArc/Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        let wait = try XCTUnwrap(selfTest.range(of: "let firstFrame = await LiveVideoPresentation.awaitingFirstFrame { LiveVideoPresentation.of(video.view) }"))
        let check = try XCTUnwrap(selfTest.range(of: "try presentedInView(video.view, label: \"the private tab's panel\")"))
        XCTAssertLessThan(wait.lowerBound, check.lowerBound, "the private panel's check runs after the wait")
    }
}
