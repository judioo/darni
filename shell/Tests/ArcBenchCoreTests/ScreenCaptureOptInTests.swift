import ArcBenchCore
import Foundation
import XCTest

/// Security, 12-02: ArcBench reads the screen only when the person running it opts in for that
/// run. A capture raised macOS's screen-access prompt on the owner's screen although the
/// preflight said yes (the Darni self-test, 12-02 15:11:13).
final class ScreenCaptureOptInTests: XCTestCase {
    private let optedIn = [ScreenCaptureOptIn.optInKey: "1"]

    func testNoOptInMeansNoCaptureEvenWithScreenRecordingGranted() throws {
        var asked = 0
        for environment in [[:], [ScreenCaptureOptIn.optInKey: "0"], [ScreenCaptureOptIn.optInKey: "yes"],
                            ["REARC_SELFTEST_SCREEN_CAPTURE": "1"]] {
            let why = try XCTUnwrap(ScreenCaptureOptIn.skipReason(environment: environment, preflight: { asked += 1; return true }))
            XCTAssertTrue(why.contains("not opted in"), why)
        }
        XCTAssertEqual(asked, 0, "without the opt-in the preflight is not even called")
    }

    func testAnOptedInRunReadsTheScreenOnlyWithAccess() {
        XCTAssertNil(ScreenCaptureOptIn.skipReason(environment: optedIn, preflight: { true }))
        XCTAssertEqual(ScreenCaptureOptIn.skipReason(environment: optedIn, preflight: { false }), "no Screen Recording access")
    }

    // MARK: sources

    private static let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let repo = shell.deletingLastPathComponent()

    private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func files(under folder: URL, suffix: String) -> [URL] {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.path.hasSuffix(suffix) && !$0.path.contains("/.build") }
    }

    /// Every ScreenCaptureKit or screen-image call in ArcBench comes after `try
    /// ScreenCaptureGate.require()` in the same function, so nothing is captured and no
    /// shareable-content list is read without the opt-in.
    func testEveryScreenReadInArcBenchSitsBehindTheGate() throws {
        let names = ["SCShareableContent", "SCStream(", "SCScreenshotManager", ".startCapture(", "CGWindowListCreateImage",
                     "CGDisplayCreateImage", "CGDisplayStream", "CGRequestScreenCaptureAccess"]
        let sources = files(under: Self.shell.appendingPathComponent("Sources/ArcBench"), suffix: ".swift")
        XCTAssertFalse(sources.isEmpty)
        var found = 0
        for url in sources {
            let text = try read(url)
            for name in names {
                var from = text.startIndex
                while let hit = text.range(of: name, range: from..<text.endIndex) {
                    from = hit.upperBound
                    let lineStart = text[..<hit.lowerBound].lastIndex(of: "\n") ?? text.startIndex
                    if text[lineStart..<hit.lowerBound].contains("//") { continue }      // a comment
                    found += 1
                    let function = try XCTUnwrap(text.range(of: "func ", options: .backwards, range: text.startIndex..<hit.lowerBound),
                                                 "\(name) outside any function in \(url.lastPathComponent)")
                    let before = text[function.lowerBound..<hit.lowerBound]
                    XCTAssertTrue(before.contains("try ScreenCaptureGate.require()"),
                                  "\(name) in \(url.lastPathComponent) is not behind ScreenCaptureGate.require()")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(found, 6, "the window capture and the recorder are both checked")
    }

    /// A frame-timed key press reads the screen before it posts the key: without the opt-in the
    /// probe stops at the capture and posts nothing.
    func testAFrameTimedKeyCapturesBeforeItPostsAnything() throws {
        let probe = try read(Self.shell.appendingPathComponent("Sources/ArcBench/Probe.swift"))
        let frames = try XCTUnwrap(probe.range(of: "case .frames:"))
        let capture = try XCTUnwrap(probe.range(of: "capture.start(", range: frames.upperBound..<probe.endIndex))
        for posting in ["ensureKey()", "Keyboard.press("] {
            let post = try XCTUnwrap(probe.range(of: posting, range: frames.upperBound..<probe.endIndex))
            XCTAssertLessThan(capture.lowerBound, post.lowerBound, "\(posting) before the capture in the frames probe")
        }
    }

    /// The preflight is only the gate's; the opt-in is read only by `ScreenCaptureOptIn`; no
    /// script or harness sets it (the weekly run is unattended).
    func testTheOptInIsReadOnceAndSetByNoScript() throws {
        for url in files(under: Self.shell.appendingPathComponent("Sources"), suffix: ".swift") {
            let text = try read(url)
            if url.lastPathComponent != "ScreenCaptureGate.swift", url.path.contains("/Sources/ArcBench/") {
                XCTAssertNil(text.range(of: "CGPreflightScreenCaptureAccess"), "\(url.lastPathComponent) calls the preflight itself")
            }
            if url.lastPathComponent != "ScreenCaptureOptIn.swift" {
                XCTAssertNil(text.range(of: ScreenCaptureOptIn.optInKey), "\(url.lastPathComponent) names the opt-in")
            }
        }
        let scripts = files(under: Self.shell.appendingPathComponent("scripts"), suffix: ".sh")
            + files(under: Self.shell.appendingPathComponent("scripts"), suffix: ".py")
            + files(under: Self.repo.appendingPathComponent("perf"), suffix: ".py")
        XCTAssertFalse(scripts.isEmpty)
        for url in scripts {
            XCTAssertNil(try read(url).range(of: ScreenCaptureOptIn.optInKey), "\(url.path) sets or names the opt-in")
        }
    }
}
