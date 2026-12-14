import XCTest
import SidebarModel
@testable import ReArc

/// The self-test's first log lines name the copy, its keychain and the steps it skips rather
/// than ask macOS for a permission (security/PRE-verify-bundle-identifier.md, 5 and "Tests and records").
final class SelfTestIdentityTests: XCTestCase {
    private let all = SelfTestPermissions(screenRecording: true, postsInput: true)
    private let none = SelfTestPermissions(screenRecording: false, postsInput: false)

    func testTheFirstLinesAreBundleKeychainAndSkippedSteps() {
        let lines = SelfTestIdentity.lines(bundleIdentifier: BundleIdentity.verifyIdentifier, keychain: .verifyMock,
                                           safeStorageItem: "ReArc Safe Storage", permissions: none)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasPrefix("bundle: com.rearc.browser.verify (verify copy"), lines[0])
        XCTAssertTrue(lines[0].contains("never becomes the default browser"), lines[0])
        XCTAssertTrue(lines[0].contains("data folder"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("keychain: MOCK (--use-mock-keychain, verify copy"), lines[1])
        XCTAssertTrue(lines[1].contains("'ReArc Safe Storage' is never read"), lines[1])
        XCTAssertTrue(lines[1].contains("real Keychain path is not tested here"), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("TCC steps skipped: the screen read of the live video (not asked for with "
                + "REARC_SELFTEST_SCREEN_CAPTURE=1, or no Screen Recording grant); clicks and drags through the window server (no Accessibility grant)."), lines[2])
    }

    func testTheProductsIdentifierSaysWhatItShares() {
        let lines = SelfTestIdentity.lines(bundleIdentifier: BundleIdentity.productIdentifier, keychain: .system,
                                           safeStorageItem: "ReArc Safe Storage", permissions: all)
        XCTAssertTrue(lines[0].hasPrefix("bundle: com.rearc.browser (the product's identifier"), lines[0])
        XCTAssertFalse(lines[0].contains("verify copy"))
        XCTAssertEqual(lines[1], "keychain: macOS Keychain ('ReArc Safe Storage')")
        XCTAssertTrue(lines[2].hasPrefix("TCC steps skipped: none."), lines[2])
    }

    func testEveryKeychainModeHasItsLine() {
        XCTAssertTrue(SelfTestIdentity.keychainLine(.devMock, safeStorageItem: "x").contains("development bundle"))
        XCTAssertTrue(SelfTestIdentity.keychainLine(.devMockRefused, safeStorageItem: "x").hasPrefix("keychain: macOS Keychain (mock keychain refused"))
        XCTAssertEqual(SelfTestIdentity.bundleLine(nil), "bundle: none (no bundle)")
        XCTAssertEqual(SelfTestIdentity.bundleLine("com.example.other"), "bundle: com.example.other")
    }

    func testAStepRunsOnlyWithAGrantAlreadyThere() {
        XCTAssertEqual(all.skippedSteps, [])
        XCTAssertEqual(SelfTestPermissions(screenRecording: false, postsInput: true).skippedSteps,
                       ["the screen read of the live video (not asked for with REARC_SELFTEST_SCREEN_CAPTURE=1, or no Screen Recording grant)"])
        XCTAssertEqual(SelfTestPermissions(screenRecording: true, postsInput: false).skippedSteps,
                       ["clicks and drags through the window server (no Accessibility grant)"])
        XCTAssertEqual(none.skippedSteps.count, 2)
    }

    func testPermissionsAreReadOnceFromThePreflightsGiven() {
        var screenReads = 0, inputReads = 0
        let found = SelfTestPermissions.current(screenRecording: { screenReads += 1; return false }, postsInput: { inputReads += 1; return true })
        XCTAssertEqual(found, SelfTestPermissions(screenRecording: false, postsInput: true))
        XCTAssertEqual([screenReads, inputReads], [1, 1])
    }

    /// The self-test asks macOS for nothing: its two grants are read through
    /// `SelfTestPermissions` (preflight calls only), and no call that shows a prompt is in it.
    func testTheSelfTestSourceNeverRequestsAPermission() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let selfTest = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        for call in ["CGRequestScreenCaptureAccess", "CGRequestPostEventAccess", "CGRequestListenEventAccess", "AXIsProcessTrustedWithOptions",
                     "AVCaptureDevice.requestAccess", "requestAuthorization", "requestWhenInUseAuthorization", "NSAppleScript(",
                     "CGPreflightScreenCaptureAccess", "CGPreflightPostEventAccess", "ScreenRecordingSettings.open"] {
            XCTAssertFalse(selfTest.contains(call), "ChromiumSelfTest.swift calls \(call); read grants through SelfTestPermissions")
        }
        // The screen is read only through `SelfTestScreenCapture` (the opt-in first, then the
        // preflight); posting input through `SelfTestPermissions`.
        XCTAssertTrue(selfTest.contains("SelfTestScreenCapture.currentSkipReason()") && selfTest.contains("permissions.postsInput"))
        let identity = try String(contentsOf: sources.appendingPathComponent("Engine/SelfTestIdentity.swift"), encoding: .utf8)
        XCTAssertTrue(identity.contains("SelfTestScreenCapture.currentSkipReason() == nil") && identity.contains("CGPreflightPostEventAccess()"))
        let capture = try String(contentsOf: sources.appendingPathComponent("Engine/SelfTestScreenCapture.swift"), encoding: .utf8)
        XCTAssertTrue(capture.contains("CGPreflightScreenCaptureAccess()"))
        XCTAssertFalse(capture.contains("CGRequest"))
        // In code, not in its comment, which names the call it must not make.
        let code = identity.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        XCTAssertFalse(code.contains("CGRequest"))
    }

    /// security/PRE-verify-bundle-identifier.md, 8. The self-test's watch on the person's
    /// defaults (`SelfTestDefaultsWatch`) arrives with the 159 engine branch. Wherever it is,
    /// it names the person's domain outright: with the bundle's own identifier it would
    /// watch a verify copy's domain instead, and say nothing. (No file: nothing to check yet.)
    func testADefaultsWatchNamesThePersonsDomain() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc/Engine/SelfTestDefaultsWatch.swift")
        guard let watch = try? String(contentsOf: file, encoding: .utf8) else { return }
        XCTAssertFalse(watch.contains("domain: String = Bundle.main.bundleIdentifier"),
                       "SelfTestDefaultsWatch takes its domain from the running bundle; name \(BundleIdentity.ownerDefaultsDomain) "
                           + "(branch t3/verify-bundle-id-159 has the change)")
        XCTAssertTrue(watch.contains("\"\(BundleIdentity.ownerDefaultsDomain)\"") || watch.contains("BundleIdentity.ownerDefaultsDomain"),
                      "SelfTestDefaultsWatch does not name the person's domain")
    }
}
