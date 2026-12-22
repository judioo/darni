import XCTest
@testable import SidebarModel

/// Security (1561011a9): a saved `.registrable` scope from the shell's old
/// guess is left out of what runs when the engine says it isn't one site
/// (`appspot.com`), when it is a shared-hosting domain this build lists, or
/// when it isn't a registrable name at all ("1.5", from an address). The
/// engine refuses a whole plan that holds such a scope with subdomains
/// (`ReArcTabSetScripts`: INVALID_ARGUMENT for the call), so on a page it
/// matched (appspot.com, before the engine's answer) it took that tab's other
/// boosts down with it. Now it is left out; the others run. It is never
/// widened or deleted: it stays saved, runs nowhere, and its row says so.
final class BoostSavedScopesTests: XCTestCase {
    private let names = SiteNames.standIn(suffixes: ["appspot.com"], sites: ["example.com"], addresses: true)

    /// A library with a boost for example.com, one saved as appspot.com and one saved as "1.5".
    private func library() -> (ProfileBoostLibrary, good: UUID, suffix: UUID, address: UUID) {
        var library = ProfileBoostLibrary(profileID: UUID())
        func add(_ name: String, _ host: String, order: Int) -> UUID {
            let install = BoostInstallation(packageID: UUID(), enabled: true, order: order)
            let package = BoostPackage(
                manifest: BoostManifest(id: install.packageID, name: name,
                                        hostScope: [BoostHostRule(host: host, hostMatch: .registrable, schemes: ["http", "https"])],
                                        payloadKinds: [.style]),
                styleBoost: BoostStylePayload(css: "body{color:red}"))
            library.upsertPackage(package, installation: install)
            _ = BoostLibraryOps.approveStyle(packageID: install.packageID, library: &library)
            return install.packageID
        }
        let good = add("Good", "example.com", order: 0)
        let suffix = add("Shared", "appspot.com", order: 1)
        let address = add("Router", "1.5", order: 2)
        return (library, good, suffix, address)
    }

    private func context(_ library: ProfileBoostLibrary, _ page: String) -> BoostTabContext {
        BoostTabContext(profileID: library.profileID, spaceID: UUID(), url: URL(string: page)!)
    }

    /// A tab's plan holds the boosts whose scopes match its page
    /// (`effectiveEnabled`): the good one on its site, the bad ones nowhere.
    func testTheBadScopesAreLeftOutAndTheOthersRun() {
        let (library, good, _, _) = library()
        for (page, expected) in [("https://www.example.com/", [good]), ("https://bob.appspot.com/", []), ("http://192.168.1.5/", [])] {
            let ids = BoostActivation.activeEntries(library: library, context: context(library, page), names: names).map(\.packageID)
            XCTAssertEqual(ids, expected, page)
        }
    }

    /// With no answer from the engine "1.5" still runs nowhere (it is no
    /// registrable name). appspot.com can't be told from example.com without
    /// the engine's answer or a list, so it runs on appspot.com pages as
    /// before there (the recorded limit).
    func testWithNoAnswerTheAddressScopeIsLeftOut() {
        let (library, good, suffix, _) = library()
        func ids(_ page: String) -> [UUID] {
            BoostActivation.activeEntries(library: library, context: context(library, page), names: nil).map(\.packageID)
        }
        XCTAssertEqual(ids("https://www.example.com/"), [good])
        XCTAssertEqual(ids("https://bob.appspot.com/"), [suffix], "the recorded limit")
        XCTAssertEqual(ids("http://192.168.1.5/"), [])
    }

    func testNothingIsDeletedOrWidened() {
        let (library, _, suffix, address) = library()
        _ = BoostActivation.activeEntries(library: library, context: context(library, "https://bob.appspot.com/"), names: names)
        let rows = BoostLibraryListing.rows(library, names: names)
        XCTAssertEqual(rows.count, 3, "every boost is still saved")
        XCTAssertTrue(rows.allSatisfy(\.enabled), "and still switched on")
        XCTAssertEqual(library.package(id: suffix)?.manifest.hostScope.first?.host, "appspot.com")
        XCTAssertEqual(library.package(id: address)?.manifest.hostScope.first?.host, "1.5")
        XCTAssertEqual(library.package(id: address)?.manifest.hostScope.first?.hostMatch, .registrable)
    }

    func testItsRowSaysItDoesNotRunAndWhatToDo() {
        let (library, good, suffix, address) = library()
        let rows = Dictionary(uniqueKeysWithValues: BoostLibraryListing.rows(library, names: names).map { ($0.id, $0) })
        XCTAssertNil(rows[good]?.scopeNote)
        XCTAssertEqual(rows[suffix]?.scopeNote,
                       "Not running: appspot.com is shared by many unrelated sites. Make this boost again on the one site it is for.")
        XCTAssertEqual(rows[address]?.scopeNote,
                       "Not running: 1.5 is not a site a boost can be for. Make this boost again on the site it is for.")
        // With no answer the address still says so.
        XCTAssertEqual(BoostLibraryListing.scopeNote([BoostHostRule(host: "1.5", hostMatch: .registrable)], names: nil),
                       "Not running: 1.5 is not a site a boost can be for. Make this boost again on the site it is for.")
    }

    func testTheOneRule() {
        func runs(_ host: String, _ names: SiteNames?) -> Bool {
            BoostScopeMatcher.savedScopeRuns(BoostHostRule(host: host, hostMatch: .registrable), names: names)
        }
        XCTAssertTrue(runs("example.com", names))
        XCTAssertFalse(runs("appspot.com", names), "the engine: a suffix")
        XCTAssertFalse(runs("github.io", nil), "listed shared hosting")
        for address in ["1.5", "10.0.1.5", "192.168.1.5", "foo.5"] {
            XCTAssertFalse(runs(address, nil), address)
            XCTAssertFalse(runs(address, names), address)
        }
        XCTAssertTrue(runs("example.com", nil), "no answer: the guess, as before")
        XCTAssertTrue(BoostScopeMatcher.savedScopeRuns(BoostHostRule(host: "192.168.1.5", hostMatch: .exact), names: nil),
                      "an exact address is one host and runs")
    }

    /// Consistency (5f26d079f): one reading of the engine's "one site" answer.
    func testTheEnginesOneSiteAnswerIsReadOneWay() {
        XCTAssertEqual(BoostScopeMatcher.engineNamesOneSite("example.com", names: names), true)
        XCTAssertEqual(BoostScopeMatcher.engineNamesOneSite("EXAMPLE.com", names: names), true, "case does not matter")
        XCTAssertEqual(BoostScopeMatcher.engineNamesOneSite("www.example.com", names: names), false, "a host of a site is not the site")
        XCTAssertEqual(BoostScopeMatcher.engineNamesOneSite("www.example.com", as: "Example.com", names: names), true, "its site is example.com")
        XCTAssertEqual(BoostScopeMatcher.engineNamesOneSite("appspot.com", names: names), false, "a suffix")
        XCTAssertNil(BoostScopeMatcher.engineNamesOneSite("unknown.test", names: names), "no answer")
        XCTAssertNil(BoostScopeMatcher.engineNamesOneSite("example.com", names: nil))
    }
}
