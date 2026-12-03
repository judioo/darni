import XCTest
@testable import ReArc

/// The self-test's look at the person's Applications folder around the steps that remove the
/// blocker extension (security WA-01, engine patch tab/121): anything new fails, only the listing
/// is read, nothing is deleted, and the check applies only to an engine that has the patch.
final class SelfTestApplicationsWatchTests: XCTestCase {
    private var home: URL!
    private var applications: URL!
    private let manager = FileManager.default

    override func setUpWithError() throws {
        home = manager.temporaryDirectory.appendingPathComponent("darni-test-applications-\(UUID().uuidString)", isDirectory: true)
        applications = home.appendingPathComponent("Applications", isDirectory: true)
        try manager.createDirectory(at: applications, withIntermediateDirectories: true)
        try manager.createDirectory(at: applications.appendingPathComponent("Other.app/Contents"), withIntermediateDirectories: true)
        try Data().write(to: applications.appendingPathComponent(".localized"))
    }

    override func tearDown() {
        try? manager.removeItem(at: home)
    }

    private func snapshot() -> SelfTestApplicationsWatch.Snapshot { SelfTestApplicationsWatch.snapshot(of: applications) }
    private func problem(_ before: SelfTestApplicationsWatch.Snapshot) -> String? {
        SelfTestApplicationsWatch.problem(before: before, after: snapshot(), step: "the step ran")
    }
    /// What an engine without tab/121 makes: the folder, its strings file and its icon file.
    private func makeEngineFolder() throws {
        let folder = applications.appendingPathComponent(SelfTestApplicationsWatch.engineFolderName)
        try manager.createDirectory(at: folder.appendingPathComponent(".localized"), withIntermediateDirectories: true)
        try Data("\"Chromium Apps\" = \"Chromium Apps\";".utf8).write(to: folder.appendingPathComponent(".localized/en_GB.strings"))
        try Data().write(to: folder.appendingPathComponent("Icon\r"))
    }
    /// Later than any time already on disk.
    private func tick() { usleep(20_000) }

    func testAFolderLeftAloneHasNothingNew() {
        let before = snapshot()
        XCTAssertEqual(before.entries?.map(\.name), [".localized", "Other.app"], "hidden entries are listed too")
        XCTAssertNil(problem(before))
        XCTAssertEqual(SelfTestApplicationsWatch.summary(snapshot()), "2 entries before and after, nothing new")
    }

    func testTheEnginesFolderMadeDuringTheStepFailsAndIsLeftThere() throws {
        let before = snapshot()
        try makeEngineFolder()
        let why = try XCTUnwrap(problem(before))
        XCTAssertTrue(why.contains("new: \"Chromium Apps.localized\" (born 20"), why)
        XCTAssertTrue(why.contains("while the step ran"), why)
        XCTAssertFalse(why.contains("Other.app"), "an entry that was there is not named: \(why)")
        XCTAssertTrue(manager.fileExists(atPath: applications.appendingPathComponent("Chromium Apps.localized/Icon\r").path),
                      "the check deletes nothing")
    }

    func testAnyOtherNewEntryFailsToo() throws {
        let before = snapshot()
        try manager.createDirectory(at: applications.appendingPathComponent("Something Else"), withIntermediateDirectories: false)
        XCTAssertTrue(try XCTUnwrap(problem(before)).contains("new: \"Something Else\""))
    }

    func testAnApplicationsFolderMadeDuringTheStepFails() throws {
        try manager.removeItem(at: applications)
        let before = snapshot()
        XCTAssertNil(before.entries, "no folder is not the same as an empty one")
        XCTAssertNil(problem(before))
        XCTAssertEqual(SelfTestApplicationsWatch.summary(before), "there is no Applications folder in the home folder, before or after")
        // The engine's GetWritableApplicationsDirectory: the folder and a ".localized" file in it.
        try manager.createDirectory(at: applications, withIntermediateDirectories: true)
        let empty = try XCTUnwrap(problem(before))
        XCTAssertTrue(empty.contains("the Applications folder itself was made"), empty)
        try Data().write(to: applications.appendingPathComponent(".localized"))
        let why = try XCTUnwrap(problem(before))
        XCTAssertTrue(why.contains("the Applications folder itself was made") && why.contains("new: \".localized\""), why)
    }

    func testAnEntryRemovedAndMadeAgainIsNew() throws {
        let before = snapshot()
        let other = applications.appendingPathComponent("Other.app")
        try manager.removeItem(at: other)
        tick()
        try manager.createDirectory(at: other, withIntermediateDirectories: false)
        XCTAssertTrue(try XCTUnwrap(problem(before)).contains("new: \"Other.app\""), "the same name with another birth time")
    }

    func testAnEntryThatWentIsNotAFailure() throws {
        let before = snapshot()
        try manager.removeItem(at: applications.appendingPathComponent("Other.app"))
        XCTAssertNil(problem(before), "the check is for what a step makes")
    }

    /// The owner's Mac on 2026-12-03: the folder was there since November, and each run only wrote
    /// its strings file and icon again. A listing of names and birth times alone would pass that.
    func testAnEarlierBuildsFolderWrittenAgainFails() throws {
        try makeEngineFolder()
        tick()
        let before = snapshot()
        XCTAssertNotNil(before.engineFolderChanged)
        XCTAssertNil(problem(before))
        XCTAssertEqual(SelfTestApplicationsWatch.summary(snapshot()),
                       "3 entries before and after, nothing new; an earlier build's \"Chromium Apps.localized\" is there and was not written to")
        let folder = applications.appendingPathComponent(SelfTestApplicationsWatch.engineFolderName)
        tick()
        try Data("\"Chromium Apps\" = \"Chromium Apps\";".utf8).write(to: folder.appendingPathComponent(".localized/en_GB.strings"))
        let strings = try XCTUnwrap(problem(before))
        XCTAssertTrue(strings.contains("\"Chromium Apps.localized\", which was there before, was written to at 20"), strings)
        XCTAssertFalse(strings.contains("new:"), strings)

        let again = snapshot()
        tick()
        let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("Icon\r"))
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        XCTAssertNotNil(problem(again), "the icon file written in place")
    }

    func testWhatAnotherEntryHoldsIsNotLookedAt() throws {
        try makeEngineFolder()
        let before = snapshot()
        tick()
        // An app of the person's own changes inside, and a real Chromium adds a shim to its folder's apps.
        try Data("x".utf8).write(to: applications.appendingPathComponent("Other.app/Contents/Info.plist"))
        try manager.createDirectory(at: applications.appendingPathComponent("Chromium Apps.localized/Mail.app/Contents"),
                                    withIntermediateDirectories: true)
        try Data("y".utf8).write(to: applications.appendingPathComponent("Chromium Apps.localized/Mail.app/Contents/Info.plist"))
        let after = snapshot()
        XCTAssertEqual(SelfTestApplicationsWatch.new(before: before, after: after), [])
        XCTAssertEqual(before.entries, after.entries)
        XCTAssertNil(problem(before), "neither is a write of the engine's own files")
    }

    // MARK: Which engines

    private let engine1807 = "3b0df620873abf15463f348ec981ec8fada71416"
    private func gate(_ version: String, _ revision: String? = nil, _ environment: [String: String] = [:]) -> SelfTestApplicationsWatch.Gate {
        SelfTestApplicationsWatch.gate(engineVersion: version, engineRevision: revision, environment: environment)
    }
    private func skips(_ gate: SelfTestApplicationsWatch.Gate) -> String? {
        if case .skip(let why) = gate { return why }
        return nil
    }

    func testEnginesBuiltBeforeThePatchAreSkipped() throws {
        XCTAssertTrue(try XCTUnwrap(skips(gate("159.0.8154.56", "e9cf87aa836b80561521eaae38cea605e1ce3308"))).contains("older than 159.0.8154.59"))
        XCTAssertNotNil(skips(gate("159.0.8154.34")))
        XCTAssertNotNil(skips(gate("156.0.8078.129")))
        XCTAssertTrue(try XCTUnwrap(skips(gate("159.0.8154.59", engine1807))).contains("overlay 3b0df62087 was built without tab/121"),
                      "the engine of Darni 1807, the one build at the patch's pin without it")
    }

    func testTheFirstEngineWithThePatchAndEveryLaterOneIsChecked() {
        XCTAssertEqual(gate("159.0.8154.59", "71de974a1b4c93707d4eb194576d46da117e693f"), .check, "the same pin at another overlay")
        XCTAssertEqual(gate("159.0.8154.59"), .check, "a bundle without the revision (a development bundle) is checked")
        XCTAssertEqual(gate("159.0.8154.60", engine1807), .check)
        XCTAssertEqual(gate("160.0.8200.1"), .check)
        XCTAssertEqual(gate("159.1.0.0"), .check)
    }

    func testAnEngineNothingIsKnownAboutIsChecked() {
        XCTAssertEqual(gate(""), .check)
        XCTAssertEqual(gate("159.0.8154"), .check)
        XCTAssertEqual(gate("159.0.8154.x"), .check)
    }

    func testTheEnvironmentDecidesEitherWay() throws {
        let key = SelfTestApplicationsWatch.environmentKey
        XCTAssertEqual(key, "REARC_SELFTEST_APPLICATIONS_CHECK")
        XCTAssertEqual(gate("159.0.8154.59", engine1807, [key: "1"]), .check)
        XCTAssertEqual(gate("156.0.8078.129", nil, [key: "1"]), .check)
        XCTAssertTrue(try XCTUnwrap(skips(gate("160.0.8200.1", nil, [key: "0"]))).contains("\(key)=0"))
        XCTAssertNotNil(skips(gate("159.0.8154.59", engine1807, [key: "yes"])), "any other value leaves the rule as it is")
    }
}
