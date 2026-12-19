import Foundation
import XCTest
@testable import SidebarModel

/// Security QD-06: `ScratchDefaults.remove(named:)` is the one way to remove a whole defaults
/// domain. It refuses the person's own Darni settings and the app's own domain, and sweeps the
/// emptied files of the scratch domains it removed.
final class ScratchDefaultsTests: XCTestCase {
    func testThePersonsDomainAndTheAppsOwnAreRefused() {
        for name in ["com.rearc.browser", "com.rearc.browser.verify", "com.rearc.browser.preview", "com.rearc.browserx",
                     "", " ", "darni-x/../com.rearc.browser", "rearc-..", "darni- x", "NSGlobalDomain", "com.apple.Safari",
                     "com.rearc.qa.noai", "Work", "mini-tip-1", "lowercaseTests", "My.Tests", "FooTest", "Foo_Tests"] {
            XCTAssertNotNil(ScratchDefaults.refusal(name, bundleID: "com.apple.dt.xctest.tool"), name)
        }
        XCTAssertNotNil(ScratchDefaults.refusal("darni-shipped", bundleID: "darni-shipped"), "the running app's own domain")
        XCTAssertTrue(ScratchDefaults.refusal("com.rearc.browser", bundleID: nil)?.contains("person's own") == true)
    }

    func testScratchNamesPass() {
        for name in ["darni-selftest-sleep-\(UUID().uuidString)", "rearc-bench-suggestions-123", "rearc.tests.shortcut.\(UUID())",
                     "rearc.n05.\(UUID())", "SidebarPlacementTests", "PageToolbarColorTests", "WindowFrameIsolationTests.\(UUID())",
                     "FeatureRolloutTests-\(UUID())", "ChromiumABI147Tests.x"] {
            XCTAssertNil(ScratchDefaults.refusal(name, bundleID: "com.rearc.browser"), name)
        }
    }

    func testRemovingAScratchDomainEmptiesItAndNotesIt() throws {
        let name = "darni-scratch-defaults-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(42, forKey: "answer")
        ScratchDefaults.remove(named: name, from: defaults)
        XCTAssertNil(defaults.object(forKey: "answer"))
        XCTAssertNil(UserDefaults(suiteName: name)?.object(forKey: "answer"))
        let note = ScratchDefaults.leftovers.ledger.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path), "noted for a later sweep")
    }

    // MARK: The sweep, on folders of the test's own

    private var root: URL!
    private var leftovers: ScratchDefaults.Leftovers!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("darni-scratch-defaults-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Preferences"), withIntermediateDirectories: true)
        leftovers = .init(preferences: root.appendingPathComponent("Preferences"), ledger: root.appendingPathComponent("ledger"),
                          minimumAge: 0)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func plist(_ name: String, _ contents: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0)
        try data.write(to: leftovers.preferencesFile(name))
    }

    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: leftovers.preferencesFile(name).path) }

    func testTheSweepRemovesOnlyNotedFilesThatAreStillEmpty() throws {
        try plist("darni-a", [:])
        try plist("darni-b", ["k": 1])
        try plist("darni-unnoted", [:])
        leftovers.removed("darni-a")
        leftovers.removed("darni-b")
        XCTAssertFalse(exists("darni-a"), "an already empty file goes at once")
        try plist("darni-a", [:])   // cfprefsd writes the emptied file again
        XCTAssertEqual(leftovers.sweep(), ["darni-a"])
        XCTAssertFalse(exists("darni-a"))
        XCTAssertTrue(exists("darni-b"), "a domain holding keys again is kept")
        XCTAssertTrue(exists("darni-unnoted"), "a file this helper never removed is never touched")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: leftovers.ledger.path), [], "both notes done")
    }

    func testTheSweepNeverTouchesThePersonsFileEvenWithANote() throws {
        try plist("com.rearc.browser", [:])
        try FileManager.default.createDirectory(at: leftovers.ledger, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: leftovers.ledger.appendingPathComponent("com.rearc.browser").path, contents: nil)
        leftovers.removed("com.rearc.browser")
        XCTAssertEqual(leftovers.sweep(), [])
        XCTAssertTrue(exists("com.rearc.browser"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: leftovers.ledger.path), [], "the stray note is dropped")
    }

    func testAYoungFileWaitsForALaterSweep() throws {
        let patient = ScratchDefaults.Leftovers(preferences: leftovers.preferences, ledger: leftovers.ledger, minimumAge: 30)
        patient.removed("darni-young")
        try plist("darni-young", [:])
        XCTAssertEqual(patient.sweep(), [])
        XCTAssertTrue(exists("darni-young"))
        XCTAssertEqual(patient.sweep(now: Date().addingTimeInterval(60)), ["darni-young"])
        XCTAssertFalse(exists("darni-young"))
    }
}
