import XCTest
@testable import SidebarModel

/// Preparing a downloaded update before restart (UpdatePrewarm.swift): which
/// launch is a prewarm run, and which staged copy of Sparkle's is the one to
/// run. docs/releases/next/update-prewarm.md has the measurements.
final class UpdatePrewarmTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UpdatePrewarmTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: The prewarm run

    func testAPrewarmRunIsTheExecutableAndTheFlagAndNothingElse() {
        XCTAssertTrue(UpdatePrewarm.isPrewarmRun(["/A/Darni.app/Contents/MacOS/ReArc", "--darni-update-prewarm"]))
        XCTAssertFalse(UpdatePrewarm.isPrewarmRun(["/A/Darni.app/Contents/MacOS/ReArc"]), "an ordinary launch")
        XCTAssertFalse(UpdatePrewarm.isPrewarmRun(["--darni-update-prewarm"]), "the flag must be an argument, not the program")
        XCTAssertFalse(UpdatePrewarm.isPrewarmRun(["exe", "--darni-update-prewarm", "https://example.com"]), "never with a link or other arguments")
        XCTAssertFalse(UpdatePrewarm.isPrewarmRun(["exe", "-psn_0_1234", "--darni-update-prewarm"]))
        XCTAssertFalse(UpdatePrewarm.isPrewarmRun(["exe", "--darni-update-prewarm=1"]))
        XCTAssertFalse(UpdatePrewarm.isPrewarmRun([]))
    }

    func testThePrewarmCommandIsTheFlagAndAShippedBuildsRefusal() {
        XCTAssertEqual(UpdatePrewarm.arguments, ["--darni-update-prewarm"])
        // A staged build older than this feature has no flag: a shipped build given a data
        // folder refuses at main's first check (ShippedBuild.launchRefusal, exit 64).
        XCTAssertEqual(UpdatePrewarm.environment, [ShellDataLocation.environmentKey: "/var/empty"])
        XCTAssertNotNil(ShippedBuild.launchRefusal(arguments: ["exe"], environment: UpdatePrewarm.environment, shipped: true))
    }

    // MARK: Sparkle's staging folder

    func testTheInstallationFolderIsSparkles() {
        let caches = URL(fileURLWithPath: "/Users/someone/Library/Caches", isDirectory: true)
        XCTAssertEqual(UpdatePrewarm.installationRoot(cachesDirectory: caches, bundleIdentifier: "com.rearc.browser").path,
                       "/Users/someone/Library/Caches/com.rearc.browser/org.sparkle-project.Sparkle/Installation")
    }

    func testTheStagedCopyOfThatBuildIsFound() throws {
        let app = try stage("AAAAAAAAA/BBBBBBBBB/Darni.app", version: "2856")
        try stage("CCCCCCCCC/DDDDDDDDD/Darni.app", version: "2855")
        let found = try XCTUnwrap(staged(version: "2856"))
        XCTAssertEqual(found.bundle.standardizedFileURL, app.standardizedFileURL)
        XCTAssertEqual(found.executable.standardizedFileURL, app.appendingPathComponent("Contents/MacOS/ReArc").standardizedFileURL)
    }

    func testNothingIsFoundWithoutThatBuild() throws {
        try stage("AAAAAAAAA/BBBBBBBBB/Darni.app", version: "2855")
        XCTAssertNil(staged(version: "2856"))
        XCTAssertNil(UpdatePrewarm.stagedBundle(installationRoot: root.appendingPathComponent("missing"),
                                                 bundleIdentifier: "com.rearc.browser", version: "2856"))
    }

    func testOnlyAShippedBuildOfThisAppIsFound() throws {
        try stage("A/B/Other.app", version: "2856", identifier: "com.example.other")
        try stage("C/D/Darni.app", version: "2856", release: false)
        try stage("E/F/Darni.app", version: "2856", verification: true)
        XCTAssertNil(staged(version: "2856"), "another app, a development build and a release still being verified are never run")
    }

    func testOnlySparklesDepthIsSearched() throws {
        try stage("Darni.app", version: "2856")
        try stage("A/Darni.app", version: "2856")
        try stage("A/B/C/Darni.app", version: "2856")
        try stage("A/B/Darni.app/Contents/Resources/Inner.app", version: "2856")
        XCTAssertNil(staged(version: "2856"), "Installation/<folder>/<folder>/<name>.app only")
    }

    func testLinksAreNeverFollowed() throws {
        let real = root.appendingPathComponent("../outside-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        defer { try? FileManager.default.removeItem(at: real) }
        try stageApp(at: real.appendingPathComponent("B/Darni.app"), version: "2856")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("A"), withDestinationURL: real)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("C/D"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("C/D/Darni.app"),
                                                   withDestinationURL: real.appendingPathComponent("B/Darni.app"))
        XCTAssertNil(staged(version: "2856"), "a linked folder or a linked app is not Sparkle's copy")
    }

    func testAnExecutableNameThatLeavesTheBundleIsRefused() throws {
        for name in ["../../../../bin/sh", "Sub/ReArc", "", ".", ".."] {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("A"))
            try stage("A/B/Darni.app", version: "2856", executable: name)
            XCTAssertNil(staged(version: "2856"), "CFBundleExecutable \(name)")
        }
    }

    func testTheNewestOfTwoStagedCopiesIsChosen() throws {
        let old = try stage("A/B/Darni.app", version: "2856")
        let new = try stage("C/D/Darni.app", version: "2856")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: new.path)
        XCTAssertEqual(staged(version: "2856")?.bundle.standardizedFileURL, new.standardizedFileURL)
    }

    // MARK: Helpers

    private func staged(version: String) -> UpdatePrewarm.StagedBundle? {
        UpdatePrewarm.stagedBundle(installationRoot: root, bundleIdentifier: "com.rearc.browser", version: version)
    }

    @discardableResult
    private func stage(_ path: String, version: String, identifier: String = "com.rearc.browser", release: Bool = true,
                       verification: Bool = false, executable: String = "ReArc") throws -> URL {
        let app = root.appendingPathComponent(path, isDirectory: true)
        try stageApp(at: app, version: version, identifier: identifier, release: release, verification: verification, executable: executable)
        return app
    }

    private func stageApp(at app: URL, version: String, identifier: String = "com.rearc.browser", release: Bool = true,
                          verification: Bool = false, executable: String = "ReArc") throws {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleVersion": version, "CFBundleExecutable": executable]
        if release { info[ShippedBuild.releaseKey] = true }
        if verification { info[ShippedBuild.verificationKey] = true }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        FileManager.default.createFile(atPath: contents.appendingPathComponent("MacOS/ReArc").path, contents: Data("#!".utf8))
    }
}
