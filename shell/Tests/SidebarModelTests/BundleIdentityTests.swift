import XCTest
@testable import SidebarModel

/// A verify copy (`com.rearc.browser.verify`) is told from the product by its exact bundle
/// identifier, keeps its files under its own name and never opens the person's data folder
/// (security/PRE-verify-bundle-identifier.md, 2 and 7).
final class BundleIdentityTests: XCTestCase {
    func testTheIdentifiersAreTheOnesTheReleaseScriptsUse() {
        // scripts/release/verify-bundle.sh and check-rename.sh name the same two.
        XCTAssertEqual(BundleIdentity.productIdentifier, "com.rearc.browser")
        XCTAssertEqual(BundleIdentity.verifyIdentifier, "com.rearc.browser.verify")
        XCTAssertEqual(BundleIdentity.ownerDefaultsDomain, "com.rearc.browser")
    }

    func testOnlyTheExactIdentifierIsAVerifyCopy() {
        XCTAssertTrue(BundleIdentity.isVerifyCopy(bundleIdentifier: "com.rearc.browser.verify"))
        for other in ["com.rearc.browser", "com.rearc.browser.verify2", "com.rearc.browser.verify.helper", "com.rearc.browser.Verify",
                      "com.rearc.browser.helper", "com.rearc.browser.framework", "x.com.rearc.browser.verify", "", nil] as [String?] {
            XCTAssertFalse(BundleIdentity.isVerifyCopy(bundleIdentifier: other), "\(other ?? "nil")")
        }
    }

    func testATestProcessIsNoVerifyCopy() {
        XCTAssertFalse(BundleIdentity.isVerifyCopy)
    }

    func testACopyKeepsItsFilesUnderItsOwnIdentifier() {
        XCTAssertEqual(BundleIdentity.folderName(bundleIdentifier: "com.rearc.browser"), "com.rearc.browser")
        XCTAssertEqual(BundleIdentity.folderName(bundleIdentifier: "com.rearc.browser.verify"), "com.rearc.browser.verify")
        // No bundle (a command line build): the product's, as before.
        XCTAssertEqual(BundleIdentity.folderName(bundleIdentifier: nil), "com.rearc.browser")
        XCTAssertEqual(BundleIdentity.folderName(bundleIdentifier: ""), "com.rearc.browser")
    }

    /// A verify copy runs on the mock keychain: it never opens the person's profile, whose
    /// cookies and passwords are under the real key.
    func testAVerifyCopyHasADataFolderOfItsOwn() {
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
        XCTAssertEqual(ShellDataLocation.defaultRoot(bundleIdentifier: "com.rearc.browser", applicationSupport: support).path,
                       "/Users/someone/Library/Application Support/ReArc")
        XCTAssertEqual(ShellDataLocation.defaultRoot(bundleIdentifier: nil, applicationSupport: support).lastPathComponent, "ReArc")
        XCTAssertEqual(ShellDataLocation.defaultRoot(bundleIdentifier: "com.rearc.browser.verify", applicationSupport: support).path,
                       "/Users/someone/Library/Application Support/com.rearc.browser.verify")
        XCTAssertEqual(ShellDataLocation.personRoot.lastPathComponent, "ReArc")
        XCTAssertEqual(ShellDataLocation.defaultRoot, ShellDataLocation.personRoot, "a test process is no verify copy")
    }

    func testAVerifyCopyRefusesThePersonsDataFolder() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-verify-data-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let person = temp.appendingPathComponent("Application Support/ReArc", isDirectory: true)
        let throwaway = temp.appendingPathComponent("throwaway", isDirectory: true)
        try FileManager.default.createDirectory(at: person.appendingPathComponent("Chromium"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: throwaway, withIntermediateDirectories: true)
        let link = temp.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: person)
        func refusal(_ arguments: [String] = ["ReArc"], _ environment: [String: String] = [:], verify: Bool = true) -> String? {
            VerifyCopyData.launchRefusal(arguments: arguments, environment: environment, isVerifyCopy: verify, personRoot: person)
        }
        XCTAssertNil(refusal(), "no folder named: its own default one")
        XCTAssertNil(refusal(["ReArc", "--user-data-dir=\(throwaway.path)/profile"], ["REARC_DATA_DIR": throwaway.path]))
        XCTAssertNil(refusal(["ReArc"], ["REARC_DATA_DIR": ""]))
        for environment in [["REARC_DATA_DIR": person.path], ["REARC_DATA_DIR": person.path + "/"], ["REARC_DATA_DIR": link.path],
                            ["REARC_DATA_DIR": person.appendingPathComponent("Chromium").path], ["REARC_DATA_DIR": temp.path]] {
            XCTAssertNotNil(refusal(["ReArc"], environment), "\(environment)")
        }
        for arguments in [["ReArc", "--user-data-dir=\(person.path)/Chromium"], ["ReArc", "--user-data-dir", person.path],
                          ["ReArc", "--rearc-selftest", "--user-data-dir=\(link.path)/Chromium"]] {
            XCTAssertNotNil(refusal(arguments), "\(arguments)")
        }
        XCTAssertTrue(try XCTUnwrap(refusal(["ReArc"], ["REARC_DATA_DIR": person.path])).contains("mock keychain"))
        // The product's identifier opens its own folder, as always.
        XCTAssertNil(refusal(["ReArc", "--user-data-dir=\(person.path)/Chromium"], ["REARC_DATA_DIR": person.path], verify: false))
        XCTAssertNil(VerifyCopyData.launchRefusal(arguments: ["ReArc"], environment: ["REARC_DATA_DIR": ShellDataLocation.personRoot.path]),
                     "a test process is no verify copy")
    }
}
