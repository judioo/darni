import XCTest
import SidebarModel
@testable import ReArc

/// The self-test's first log lines name the copy, its keychain, its updater and the steps it skips
/// rather than ask macOS for a permission (security/PRE-verify-bundle-identifier.md, 5 and "Tests
/// and records"; security/RULING-verify-bundle-id-160-port.md, Q4).
final class SelfTestIdentityTests: XCTestCase {
    private let all = SelfTestPermissions(screenRecording: true, postsInput: true)
    private let none = SelfTestPermissions(screenRecording: false, postsInput: false)

    func testTheFirstLinesAreBundleKeychainAndSkippedSteps() {
        let lines = SelfTestIdentity.lines(bundleIdentifier: BundleIdentity.verifyIdentifier, keychain: .verifyMock,
                                           safeStorageItem: "ReArc Safe Storage", updaterStarted: false, permissions: none)
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[0].hasPrefix("bundle: com.rearc.browser.verify (verify copy"), lines[0])
        XCTAssertTrue(lines[0].contains("never becomes the default browser"), lines[0])
        XCTAssertTrue(lines[0].contains("data folder"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("keychain: MOCK (--use-mock-keychain, verify copy"), lines[1])
        XCTAssertTrue(lines[1].contains("'ReArc Safe Storage' is never read"), lines[1])
        XCTAssertTrue(lines[1].contains("real Keychain path is not tested here"), lines[1])
        XCTAssertEqual(lines[2], "updater: none (verify copy: Sparkle is not started and the update feed is never asked)")
        XCTAssertTrue(lines[3].hasPrefix("TCC steps skipped: the screen read of the live video (not asked for with "
                + "REARC_SELFTEST_SCREEN_CAPTURE=1, or no Screen Recording grant); clicks and drags through the window server (no Accessibility grant)."), lines[3])
    }

    /// Security's ruling, Q4: a verify copy has no updater and makes no feed request. The self-test
    /// says which it is in its first lines, and a copy that is not the product's and has an updater
    /// all the same stops the run before any step.
    func testACopyThatIsNotTheProductsStopsWhenItHasAnUpdater() {
        XCTAssertNil(SelfTestIdentity.updaterProblem(bundleIdentifier: "com.rearc.browser.verify", started: false))
        XCTAssertNil(SelfTestIdentity.updaterProblem(bundleIdentifier: "com.rearc.browser", started: true), "the product's own may")
        XCTAssertNil(SelfTestIdentity.updaterProblem(bundleIdentifier: "com.rearc.browser", started: false))
        for other in ["com.rearc.browser.verify", "com.rearc.browser.preview", "com.example.other", "", nil] as [String?] {
            let problem = SelfTestIdentity.updaterProblem(bundleIdentifier: other, started: true)
            XCTAssertTrue(problem?.contains("started the updater") == true, other ?? "nil")
        }
        XCTAssertEqual(SelfTestIdentity.updaterLine("com.rearc.browser", started: true), "updater: started (Sparkle; this copy asks the update feed)")
        XCTAssertEqual(SelfTestIdentity.updaterLine("com.rearc.browser", started: false), "updater: none")
        XCTAssertEqual(SelfTestIdentity.updaterLine("com.rearc.browser.verify", started: true), "updater: started (Sparkle; this copy asks the update feed)",
                       "said as it is, and then failed")
    }

    /// The updater is made in one place, behind one rule: `BundleIdentity.startsUpdater`. Nothing
    /// else in the shell makes a Sparkle updater or names the feed, so a copy whose rule says no
    /// has no updater and asks no feed. (AppUpdater.swift is compiled only with the engine, so its
    /// source is read here; the self-test checks the running copy.)
    func testTheUpdaterStartsOnlyBehindTheOneRule() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let updater = try String(contentsOf: sources.appendingPathComponent("ReArc/Chromium/AppUpdater.swift"), encoding: .utf8)
        let rule = try XCTUnwrap(updater.range(of: "isEnabled = BundleIdentity.startsUpdater(infoDictionary: Bundle.main.infoDictionary, "
            + "bundleIdentifier: Bundle.main.bundleIdentifier)"))
        let stop = try XCTUnwrap(updater.range(of: "guard isEnabled else { return }"))
        let made = try XCTUnwrap(updater.range(of: "SPUUpdater(hostBundle:"))
        XCTAssertTrue(rule.upperBound < stop.lowerBound && stop.upperBound < made.lowerBound, "the rule, the stop, then the updater")
        XCTAssertEqual(updater.components(separatedBy: "SPUUpdater(").count, 2, "one updater, made once")
        // No other file makes one, starts a check or reads the feed's address.
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "AppUpdater.swift" }
        XCTAssertGreaterThan(files.count, 300)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for word in ["SPUUpdater(", "SPUStandardUpdaterController", "SUFeedURL", "checkForUpdatesInBackground"] {
                XCTAssertFalse(text.contains(word), "\(file.lastPathComponent) has \(word): the updater is AppUpdater's alone")
            }
        }
        let selfTest = try String(contentsOf: sources.appendingPathComponent("ReArc/Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        XCTAssertTrue(selfTest.contains("SelfTestIdentity.updaterProblem(bundleIdentifier: Bundle.main.bundleIdentifier, started: updaterStarted)"))
    }

    func testTheProductsIdentifierSaysWhatItShares() {
        let lines = SelfTestIdentity.lines(bundleIdentifier: BundleIdentity.productIdentifier, keychain: .system,
                                           safeStorageItem: "ReArc Safe Storage", updaterStarted: true, permissions: all)
        XCTAssertTrue(lines[0].hasPrefix("bundle: com.rearc.browser (the product's identifier"), lines[0])
        XCTAssertFalse(lines[0].contains("verify copy"))
        XCTAssertEqual(lines[1], "keychain: macOS Keychain ('ReArc Safe Storage')")
        XCTAssertEqual(lines[2], "updater: started (Sparkle; this copy asks the update feed)")
        XCTAssertTrue(lines[3].hasPrefix("TCC steps skipped: none."), lines[3])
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
        // A test process is not the person's run: the notifications grant is skipped.
        XCTAssertEqual(found, SelfTestPermissions(screenRecording: false, postsInput: true, notificationsSkipReason: "not the person's run"))
        XCTAssertEqual([screenReads, inputReads], [1, 1])
    }

    /// Security N1 (the verify copy's on-screen run of 2026-12-21): the permission step grants
    /// notifications only in the person's own run, so in a verify copy the engine never asks
    /// macOS for notification authorization, the step says "skipped: verify copy", the skipped
    /// step is named under "TCC steps skipped", and "No step asks macOS for a permission" holds.
    func testTheNotificationsGrantIsSkippedOutsideThePersonsRun() {
        XCTAssertEqual(SelfTestPermissions.notificationsSkipReason(bundleIdentifier: BundleIdentity.verifyIdentifier, personsRun: false),
                       "verify copy")
        XCTAssertEqual(SelfTestPermissions.notificationsSkipReason(bundleIdentifier: BundleIdentity.productIdentifier, personsRun: false),
                       "not the person's run")
        XCTAssertEqual(SelfTestPermissions.notificationsSkipReason(bundleIdentifier: "com.rearc.qa.noai", personsRun: false), "not the person's run")
        XCTAssertNil(SelfTestPermissions.notificationsSkipReason(bundleIdentifier: BundleIdentity.productIdentifier, personsRun: true))
        let verify = SelfTestPermissions(screenRecording: false, postsInput: true, notificationsSkipReason: "verify copy")
        let named = "the notifications grant in the permission prompts step (skipped: verify copy; no notifications grant reaches the "
            + "engine, so macOS is never asked for notification authorization)"
        XCTAssertEqual(verify.skippedSteps.last, named)
        let line = SelfTestIdentity.permissionsLine(verify)
        XCTAssertTrue(line.hasPrefix("TCC steps skipped: the screen read of the live video"), line)
        XCTAssertTrue(line.contains("; " + named + ". No step asks macOS for a permission:"), line)
        XCTAssertTrue(line.contains("notifications are never granted"), line)
        // In the person's own run the line does not claim it.
        let persons = SelfTestIdentity.permissionsLine(all)
        XCTAssertFalse(persons.contains("No step asks macOS for a permission"), persons)
        XCTAssertTrue(persons.contains("the engine may ask macOS for notification authorization"), persons)
    }

    /// The step and the engine's reply follow the rule: the self-test skips by
    /// `permissions.notificationsSkipReason`, and ChromiumEngine (compiled only with the engine,
    /// so its source is read) sends every permission answer through `EnginePermissionReply`.
    func testTheStepAndTheEngineReplyFollowTheRule() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc")
        let selfTest = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumSelfTest.swift"), encoding: .utf8)
        let skip = try XCTUnwrap(selfTest.range(of: "let notificationsSkip = permissions.notificationsSkipReason"))
        let said = try XCTUnwrap(selfTest.range(of: "log(\"SKIP permission prompts, notifications: skipped: \\(notificationsSkip)"))
        let asked = try XCTUnwrap(selfTest.range(of: "_ = try await engine.evaluate(\"notify()\", in: .page)"))
        XCTAssertTrue(skip.upperBound < said.lowerBound && said.upperBound < asked.lowerBound, "the skip comes before the page asks")
        let engine = try String(contentsOf: sources.appendingPathComponent("Chromium/ChromiumEngine.swift"), encoding: .utf8)
        XCTAssertTrue(engine.contains("let reply = EnginePermissionReply.reply(decision, persist: persist, types: types)"))
        XCTAssertTrue(engine.contains("runtime?.respondPermission(id, reply.decision, persist: reply.persist)"))
        XCTAssertEqual(engine.components(separatedBy: "respondPermission(").count, 2, "one permission reply in ChromiumEngine")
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
