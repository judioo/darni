import XCTest
@testable import SidebarModel

/// The one rule for "is this the person's own run" (orchestrator 12-19, consistency Should 1,
/// security Should 1): the clipboard, window frames and iCloud sync read it. This pins the table.
final class PersonalResourceTests: XCTestCase {
    private func persons(_ resource: PersonalResource, _ place: ShellDataLocation.Place = .person, id: String? = "com.rearc.browser",
                         env: [String: String] = [:], test: Bool = false) -> Bool {
        PersonalResource.isPersons(resource, place: place, bundleID: id, environment: env, testProcess: test)
    }

    func testOnlyThePersonsOwnRunOnTheirOwnDataIsTheirs() {
        for resource in PersonalResource.allCases {
            XCTAssertTrue(persons(resource), "\(resource): the person's Darni on their own data")
            XCTAssertFalse(persons(resource, .given("/tmp/qa")), "\(resource): REARC_DATA_DIR is not the person's run")
            for why in [ShellDataLocation.Throwaway.selfTest, .launchProbe, .bench, .engineFolder, .testProcess] {
                XCTAssertFalse(persons(resource, .throwaway(why)), "\(resource): \(why)")
            }
            XCTAssertFalse(persons(resource, test: true), "\(resource): a test process, whatever its place")
            XCTAssertFalse(persons(resource, id: "com.rearc.browser.verify"), "\(resource): a verify copy")
            XCTAssertFalse(persons(resource, id: "com.rearc.qa.noai"), "\(resource): a QA copy")
            XCTAssertFalse(persons(resource, id: "com.rearc.qa.other"), "\(resource): any com.rearc.qa.* copy")
            XCTAssertFalse(persons(resource, env: ["DARNI_QA_COPY": "1"]), "\(resource): the explicit QA marker on a real-ID copy")
            XCTAssertFalse(persons(resource, env: ["CFFIXED_USER_HOME": "/tmp/home"]), "\(resource): a made-up home")
            XCTAssertTrue(persons(resource, env: ["DARNI_QA_COPY": "0"]), "\(resource): only 1 marks a QA copy")
        }
    }

    /// Darni Preview is the one named exception: the clipboard only, on any data folder, and never
    /// when a QA marker or a made-up home says it is a QA run.
    func testDarniPreviewKeepsOnlyTheClipboardAndIsTheOneException() {
        let preview = "com.rearc.browser.preview"
        XCTAssertEqual(PersonalResource.exceptions.map(\.resource), [.clipboard])
        XCTAssertEqual(PersonalResource.exceptions.map(\.bundleID), [preview])
        XCTAssertFalse(PersonalResource.exceptions[0].why.isEmpty)
        XCTAssertTrue(persons(.clipboard, .given("/tmp/preview"), id: preview))
        XCTAssertTrue(persons(.clipboard, id: preview))
        XCTAssertFalse(persons(.windowFrames, .given("/tmp/preview"), id: preview))
        XCTAssertFalse(persons(.iCloudSync, .given("/tmp/preview"), id: preview))
        XCTAssertFalse(persons(.clipboard, id: preview, env: ["DARNI_QA_COPY": "1"]))
        XCTAssertFalse(persons(.clipboard, id: preview, env: ["CFFIXED_USER_HOME": "/tmp/home"]))
        XCTAssertFalse(persons(.clipboard, id: preview, test: true))
    }

    func testThisTestProcessIsNotThePersons() {
        for resource in PersonalResource.allCases { XCTAssertFalse(resource.isPersons, "\(resource)") }
    }
}
