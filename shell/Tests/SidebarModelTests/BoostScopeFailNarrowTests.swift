import XCTest
@testable import SidebarModel

/// Security (5b77aa3ff): when the engine has no public-suffix answer for a
/// page (WebKit, an engine not ready yet early in a launch, a name it gives
/// no answer for), a new boost is scoped to the page's exact host. The
/// shell's guess (`registrableDomain`, the last two labels) can't tell a
/// site from a shared suffix it doesn't list (appspot.com, firebaseapp.com,
/// onrender.com) or an address (192.168.1.5 and 10.0.1.5 both gave "1.5").
/// With an answer nothing changes (BoostScopeSiteNamesTests).
final class BoostScopeFailNarrowTests: XCTestCase {
    private func scope(_ page: String) -> BoostHostRule? {
        BoostScopeMatcher.defaultRule(forPage: URL(string: page)!, names: nil)
    }

    private func matches(_ rule: BoostHostRule?, _ page: String) -> Bool {
        rule.map { BoostScopeMatcher.matches(rule: $0, url: URL(string: page)!, names: nil) } ?? false
    }

    func testATenantOfASharedSuffixTheBuildDoesNotListGetsItsOwnHost() {
        for (page, other) in [("https://alice.appspot.com/x", "https://bob.appspot.com/"),
                              ("https://alice.firebaseapp.com/x", "https://bob.firebaseapp.com/"),
                              ("https://alice.onrender.com/x", "https://bob.onrender.com/")] {
            let made = scope(page)
            XCTAssertEqual(made?.hostMatch, .exact, page)
            XCTAssertEqual(made?.host, URL(string: page)!.host(), page)
            XCTAssertTrue(made.map { BoostScopeMatcher.validateRule($0, names: nil) } ?? false, page)
            XCTAssertTrue(matches(made, page), "\(page): its own page")
            XCTAssertFalse(matches(made, other), "\(page): never another tenant, \(other)")
        }
    }

    func testAGitHubPagesTenantStaysExact() {
        let made = scope("https://alice.github.io/docs")
        XCTAssertEqual(made, BoostHostRule(host: "alice.github.io", hostMatch: .exact))
        XCTAssertFalse(matches(made, "https://bob.github.io/"))
    }

    func testAnAddressGetsItsOwnAddressAndAppliesThere() {
        let made = scope("http://192.168.1.5/admin")
        XCTAssertEqual(made, BoostHostRule(host: "192.168.1.5", hostMatch: .exact, schemes: ["http"]))
        XCTAssertTrue(matches(made, "http://192.168.1.5/other"), "it applies on its own page (with the guess it applied nowhere)")
        XCTAssertFalse(matches(made, "http://10.0.1.5/"))
    }

    /// What the person loses, and why www. and the bare host are not joined:
    /// with no answer the shell can't tell example.com from a shared suffix,
    /// and under a suffix www. is a tenant of its own.
    func testAnOrdinarySiteGetsTheExactHostOnly() {
        let made = scope("https://www.example.com/a")
        XCTAssertEqual(made, BoostHostRule(host: "www.example.com", hostMatch: .exact))
        XCTAssertTrue(matches(made, "https://www.example.com/b"))
        XCTAssertFalse(matches(made, "https://example.com/"), "the bare host is not covered without an answer")
        XCTAssertFalse(matches(made, "https://shop.example.com/"))
    }

    func testANameWithOneLabelStillGetsNoBoost() {
        XCTAssertNil(scope("http://localhost/"))
    }

    /// Saved boosts keep their scopes. One saved as "1.5" (the guess on an
    /// address) applies nowhere, as before; one saved as "appspot.com"
    /// matches nothing once the engine answers (it is a suffix) and, with no
    /// answer, still matches every appspot.com page, as before.
    func testSavedScopesAreReadAsBefore() {
        let address = BoostHostRule(host: "1.5", hostMatch: .registrable, schemes: ["http"])
        XCTAssertFalse(matches(address, "http://192.168.1.5/"))
        XCTAssertFalse(matches(address, "http://10.0.1.5/"))
        let wide = BoostHostRule(host: "appspot.com", hostMatch: .registrable)
        XCTAssertTrue(matches(wide, "https://bob.appspot.com/"), "no answer: the saved scope as it was")
        let names = SiteNames.standIn(suffixes: ["appspot.com"], sites: ["bob.appspot.com"], unsuffixed: [], addresses: true)
        XCTAssertFalse(BoostScopeMatcher.matches(rule: wide, url: URL(string: "https://bob.appspot.com/")!, names: names),
                       "with the engine's answer a suffix matches nothing")
    }
}
