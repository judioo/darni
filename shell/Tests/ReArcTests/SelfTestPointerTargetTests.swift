import CoreGraphics
import Foundation
import XCTest
@testable import ReArc

/// Security, 12-02 19:30: the self-test posts a down, drag or up only onto one of its own windows.
final class SelfTestPointerTargetTests: XCTestCase {
    private let point = CGPoint(x: 120, y: 340)
    private let own: Set<Int> = [41, 42, 57]

    func testADownDragOrUpOnAnotherAppsWindowIsNotPosted() throws {
        for type in [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseUp] {
            let why = try XCTUnwrap(SelfTestPointerTarget.refusal(type: type, at: point, topmost: 9001, ownWindows: own), "\(type.rawValue)")
            XCTAssertTrue(why.contains("window 9001, not one of the self-test's own"), why)
            XCTAssertTrue(why.contains("(120, 340)"), why)
        }
    }

    func testNoWindowAtThePointIsNotPostedEither() throws {
        let why = try XCTUnwrap(SelfTestPointerTarget.refusal(type: .leftMouseDown, at: point, topmost: 0, ownWindows: own))
        XCTAssertTrue(why.hasPrefix("no window at (120, 340)"), why)
    }

    func testOnItsOwnWindowItIsPosted() {
        for type in [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            XCTAssertNil(SelfTestPointerTarget.refusal(type: type, at: point, topmost: 42, ownWindows: own))
        }
    }

    func testAMoveIsNotChecked() {
        XCTAssertNil(SelfTestPointerTarget.refusal(type: .mouseMoved, at: point, topmost: 9001, ownWindows: own))
        XCTAssertNil(SelfTestPointerTarget.refusal(type: .mouseMoved, at: point, topmost: 0, ownWindows: []))
    }

    /// The self-test's one poster checks the window before it posts, and every post goes through it.
    func testNoPostedPointerEventWithoutTheCheck() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: shell.appendingPathComponent("Sources/ReArc/Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        let poster = try XCTUnwrap(text.range(of: "private func postSessionMouse(_ type: CGEventType, atScreen point: NSPoint) throws {"))
        let end = try XCTUnwrap(text.range(of: "\n    }\n", range: poster.upperBound..<text.endIndex))
        let body = text[poster.upperBound..<end.lowerBound]
        let topmost = try XCTUnwrap(body.range(of: "NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)"))
        let check = try XCTUnwrap(body.range(of: "if let why = SelfTestPointerTarget.refusal(type: type, at: point, topmost: topmost, ownWindows: own) {"))
        let thrown = try XCTUnwrap(body.range(of: "throw Failure("))
        let post = try XCTUnwrap(body.range(of: ".post(tap: .cgSessionEventTap)"))
        XCTAssertLessThan(topmost.lowerBound, check.lowerBound)
        XCTAssertLessThan(check.lowerBound, thrown.lowerBound)
        XCTAssertLessThan(thrown.lowerBound, post.lowerBound, "the check fails the step before anything is posted")
        // The only post in the self-test is that one, and every call of the poster can fail the step.
        XCTAssertEqual(text.components(separatedBy: ".post(tap:").count - 1, 1)
        XCTAssertEqual(text.components(separatedBy: "CGEvent(mouseEventSource:").count - 1, 1)
        XCTAssertNil(text.range(of: "CGEvent(keyboardEventSource"))
        let calls = text.components(separatedBy: "postSessionMouse(").count - 1
        let tried = text.components(separatedBy: "try postSessionMouse(").count - 1
        XCTAssertEqual(calls, tried + 1, "every call but the definition is a try")
    }
}
