import XCTest
@testable import ReArc

/// 12-01: the release self-test saved the Settings and Task Manager frames, and AppKit the spell
/// checker's substitutions panel, into the person's com.rearc.browser. A launch that isn't the
/// person's saves under ".isolated" names, and AppKit's own frames are put back.
final class WindowFrameIsolationTests: XCTestCase {
    override func tearDown() {
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false)
        super.tearDown()
    }

    func testTheSelfTestTheProbeAndTheBenchSaveNoFrameUnderThePersonsNames() {
        for (selfTest, probe, bench) in [(true, false, false), (false, true, false), (false, false, true)] {
            WindowFrameIsolation.decide(selfTest: selfTest, launchProbe: probe, bench: bench)
            XCTAssertEqual(SettingsWindowController.frameName, "ReArcSettings.isolated")
#if REARC_CHROMIUM
            XCTAssertEqual(TaskManagerWindow.frameName, "ReArcTaskManager.isolated")
#endif
            XCTAssertEqual(AirTrafficControlWindow.autosaveName, "ReArcAirTrafficControl.isolated")
            XCTAssertEqual(LittleArcFrameMemory.defaultsKey, "ReArcLittleDarniFrame.isolated")
        }
    }

    func testThePersonsOwnLaunchKeepsItsNames() {
        // A test process's own data root is never the person's (QD-01), so the launch is described here.
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false, dataElsewhere: false)
        XCTAssertEqual(SettingsWindowController.frameName, "ReArcSettings")
#if REARC_CHROMIUM
        XCTAssertEqual(TaskManagerWindow.frameName, "ReArcTaskManager")
#endif
        XCTAssertEqual(AirTrafficControlWindow.autosaveName, "ReArcAirTrafficControl")
        XCTAssertEqual(LittleArcFrameMemory.defaultsKey, "ReArcLittleDarniFrame")
    }

    /// A launch on a data folder that is not the person's, whatever made it so (`REARC_DATA_DIR`,
    /// an engine folder of its own, a test process), saves no frame under the person's names.
    func testALaunchOnAnotherDataFolderSavesNoFrameUnderThePersonsNames() {
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false, dataElsewhere: true)
        XCTAssertEqual(SettingsWindowController.frameName, "ReArcSettings.isolated")
        XCTAssertEqual(LittleArcFrameMemory.defaultsKey, "ReArcLittleDarniFrame.isolated")
        // This test process is such a launch by itself.
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false)
        XCTAssertEqual(SettingsWindowController.frameName, "ReArcSettings.isolated")
    }

    func testAppKitsOwnFramesArePutBackAsTheRunFoundThem() throws {
        let suite = "WindowFrameIsolationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("1 2 3 4 0 0 1728 1117 ", forKey: "NSWindow Frame NSSpellCheckerSubstitutionsPanel2")
        defaults.set("5 6 7 8 0 0 1728 1117 ", forKey: "NSWindow Frame Kept")
        defaults.set("other", forKey: "SomethingElse")
        let frames = AppKitWindowFrames(defaults: defaults)
        defaults.set("9 9 9 9 0 0 1728 1117 ", forKey: "NSWindow Frame NSSpellCheckerSubstitutionsPanel2")
        defaults.set("1 1 1 1 0 0 1728 1117 ", forKey: "NSWindow Frame NewPanel")
        defaults.removeObject(forKey: "NSWindow Frame Kept")
        defaults.set("changed", forKey: "SomethingElse")
        XCTAssertEqual(frames.restore(), ["NSWindow Frame Kept", "NSWindow Frame NSSpellCheckerSubstitutionsPanel2", "NSWindow Frame NewPanel"])
        XCTAssertEqual(defaults.string(forKey: "NSWindow Frame NSSpellCheckerSubstitutionsPanel2"), "1 2 3 4 0 0 1728 1117 ")
        XCTAssertEqual(defaults.string(forKey: "NSWindow Frame Kept"), "5 6 7 8 0 0 1728 1117 ")
        XCTAssertNil(defaults.object(forKey: "NSWindow Frame NewPanel"))
        XCTAssertEqual(defaults.string(forKey: "SomethingElse"), "changed", "only window frames are touched")
        XCTAssertEqual(frames.restore(), [], "nothing left to put back")
    }
}
