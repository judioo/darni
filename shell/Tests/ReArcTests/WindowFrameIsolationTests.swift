import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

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
            XCTAssertEqual(TaskManagerWindowController.frameName, "ReArcTaskManager.isolated")
#endif
            XCTAssertEqual(AirTrafficControlWindow.autosaveName, "ReArcAirTrafficControl.isolated")
            XCTAssertEqual(LittleArcFrameMemory.defaultsKey, "ReArcLittleDarniFrame.isolated")
        }
    }

    func testThePersonsOwnLaunchKeepsItsNames() {
        // A test process's own data root is never the person's (QD-01), so the launch is described here.
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false, notPersons: false)
        XCTAssertEqual(SettingsWindowController.frameName, "ReArcSettings")
#if REARC_CHROMIUM
        XCTAssertEqual(TaskManagerWindowController.frameName, "ReArcTaskManager")
#endif
        XCTAssertEqual(AirTrafficControlWindow.autosaveName, "ReArcAirTrafficControl")
        XCTAssertEqual(LittleArcFrameMemory.defaultsKey, "ReArcLittleDarniFrame")
    }

    /// A launch on a data folder that is not the person's, whatever made it so (`REARC_DATA_DIR`,
    /// an engine folder of its own, a test process), saves no frame under the person's names.
    func testALaunchOnAnotherDataFolderSavesNoFrameUnderThePersonsNames() {
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false, notPersons: true)
        XCTAssertEqual(SettingsWindowController.frameName, "ReArcSettings.isolated")
        XCTAssertEqual(LittleArcFrameMemory.defaultsKey, "ReArcLittleDarniFrame.isolated")
        // This test process is such a launch by itself.
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false)
        XCTAssertEqual(SettingsWindowController.frameName, "ReArcSettings.isolated")
    }

    func testAppKitsOwnFramesArePutBackAsTheRunFoundThem() throws {
        let suite = "WindowFrameIsolationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { ScratchDefaults.remove(named: suite, from: defaults) }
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

/// Security QD-06 (12-19 RC): a run that isn't the person's still saved its ".isolated" frames
/// through AppKit's autosave, which writes the app's own defaults domain: `com.rearc.browser` for a
/// real-ID self-test copy, so the run wrote the person's settings. Such a run keeps its frames in
/// a scratch domain, `darni-isolated-window-frames`, and never in the app's own.
@MainActor
final class IsolatedWindowFramesStayOutOfTheAppsDomainTests: XCTestCase {
    private let scratchDomain = "darni-isolated-window-frames"

    override func tearDown() {
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false)
        super.tearDown()
    }

    private func makeModel() -> BrowserViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-frames-\(UUID().uuidString)")
        let model = BrowserViewModel(store: SidebarStore(spaces: [Space(name: "Main", sortRank: "a")]),
                                     persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-frames-links-\(UUID().uuidString)")!
        return model
    }

    /// Opens the window, moves it, closes it; returns what each store then holds under its key.
    private func run(_ key: String, _ open: () -> NSWindow) throws -> (app: Any?, scratch: String?) {
        let scratch = try XCTUnwrap(UserDefaults(suiteName: scratchDomain))
        UserDefaults.standard.removeObject(forKey: key)
        scratch.removeObject(forKey: key)
        defer {
            UserDefaults.standard.removeObject(forKey: key)
            scratch.removeObject(forKey: key)
        }
        let window = open()
        window.setFrame(NSRect(x: -30000, y: -30000, width: 900, height: 560), display: false)
        window.setFrameOrigin(NSPoint(x: -29000, y: -29000))
        window.close()
        return (UserDefaults.standard.object(forKey: key), scratch.string(forKey: key))
    }

    func testAnIsolatedRunKeepsItsWindowFramesInAScratchDomain() throws {
        WindowFrameIsolation.decide(selfTest: true, launchProbe: false, bench: false)
        let model = makeModel()
        let windows: [(String, () -> NSWindow)] = [
            ("NSWindow Frame ReArcSettings.isolated", { SettingsWindowController(model: model) { SettingsCapabilities() }.window! }),
            ("NSWindow Frame ReArcAirTrafficControl.isolated", { AirTrafficControlWindow.make(model: model) }),
        ]
        for (key, open) in windows {
            let (app, scratch) = try run(key, open)
            XCTAssertNil(app, "\(key) written to the app's own domain")
            XCTAssertNotNil(scratch, "\(key) kept in \(scratchDomain)")
        }
    }

    func testThePersonsLaunchKeepsAppKitsOwnAutosave() {
        WindowFrameIsolation.decide(selfTest: false, launchProbe: false, bench: false, notPersons: false)
        XCTAssertTrue(WindowFrameIsolation.frameDefaults === UserDefaults.standard)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 300, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: true)
        let base = "WindowFrameIsolationTests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: WindowFrameIsolation.frameKey(base)) }
        WindowFrameIsolation.autosaveFrame(of: window, base: base)
        XCTAssertEqual(window.frameAutosaveName, base)
        WindowFrameIsolation.decide(selfTest: true, launchProbe: false, bench: false)
        XCTAssertTrue(WindowFrameIsolation.frameDefaults === WindowFrameIsolation.scratchDefaults)
        XCTAssertEqual(LittleArcFrameMemory.defaultsKey, "ReArcLittleDarniFrame.isolated")
    }

    func testAnIsolatedFrameComesBackFromTheScratchDomain() {
        WindowFrameIsolation.decide(selfTest: true, launchProbe: false, bench: false)
        let base = "WindowFrameIsolationTests-\(UUID().uuidString)"
        let key = WindowFrameIsolation.frameKey(base + ".isolated")
        defer { WindowFrameIsolation.scratchDefaults.removeObject(forKey: key) }
        let first = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 300, height: 200), styleMask: [.titled, .resizable],
                             backing: .buffered, defer: true)
        XCTAssertFalse(WindowFrameIsolation.restoreFrame(of: first, base: base), "nothing saved yet")
        WindowFrameIsolation.autosaveFrame(of: first, base: base)
        first.setFrame(NSRect(x: -29000, y: -29000, width: 420, height: 260), display: false)
        XCTAssertEqual(first.frameAutosaveName, "", "AppKit's autosave is not used")
        let second = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: true)
        XCTAssertTrue(WindowFrameIsolation.restoreFrame(of: second, base: base))
        XCTAssertEqual(second.frame.size, NSSize(width: 420, height: 260))
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
    }

    /// The Task Manager and import windows (and any new one) save frames the same way: no file in
    /// Sources but WindowFrameIsolation.swift calls AppKit's frame autosave by name.
    func testOnlyWindowFrameIsolationUsesAppKitsFrameAutosave() throws {
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = shell.appendingPathComponent("Sources")
        var found: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "WindowFrameIsolation.swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("setFrameAutosaveName(") || line.contains("setFrameUsingName(") {
                found.append("\(file.lastPathComponent):\(index + 1)")
            }
        }
        XCTAssertEqual(found, [], "use WindowFrameIsolation.restoreFrame(of:base:) and autosaveFrame(of:base:)")
    }
}
