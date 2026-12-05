import XCTest
@testable import SidebarModel

/// One rule for Google's search host (consistency, could 4 of the next-nightly review), used by
/// the AI Mode guard and the image search template; and one blank tab (could 3).
final class GoogleSearchHostTests: XCTestCase {
    func testGooglesOwnSearchHosts() {
        for host in ["google.com", "www.google.com", "WWW.Google.COM", "google.de", "www.google.co.uk", "google.co.jp",
                     "www.google.com.br", "google.com.au", "google.cat", "www.google.co.in"] {
            XCTAssertTrue(SearchProvider.isGoogleSearchHost(host), host)
        }
    }

    func testHostsThatOnlyLookLikeGoogle() {
        for host in ["google.evil.com", "notgoogle.com", "evil.google.com", "www.evil.google.com", "google", "www.google",
                     "google.com.evil", "google.co.evil.example", "lens.google.com", "google.c0m", "google.museum", "google..com", ""] {
            XCTAssertFalse(SearchProvider.isGoogleSearchHost(host), host)
        }
    }

    /// The AI Mode guard reads the same rule: every Google country domain, nothing that only looks like one.
    func testTheAIModeGuardUsesTheRule() throws {
        for text in ["https://www.google.com.br/search?q=x&udm=50", "https://google.cat/search?udm=50", "https://www.google.co.jp/search?udm=50"] {
            XCTAssertTrue(AIPageGuard.isAIModePage(try XCTUnwrap(URL(string: text))), text)
        }
        for text in ["https://google.evil.com/search?udm=50", "https://evil.google.com/search?udm=50"] {
            XCTAssertFalse(AIPageGuard.isAIModePage(try XCTUnwrap(URL(string: text))), text)
        }
    }

    func testOneBlankTab() {
        XCTAssertEqual(BlankTab.url.absoluteString, "about:blank")
        XCTAssertEqual(BlankTab.title, "New Tab")
        XCTAssertEqual(IncomingLinkCommit.noPageYet, BlankTab.url)
        XCTAssertEqual(IncomingLinkCommit.tabTitle, BlankTab.title)
        XCTAssertTrue(BlankTab.isBlank(URL(string: "about:blank")))
        XCTAssertFalse(BlankTab.isBlank(URL(string: "https://example.com")))
        XCTAssertFalse(BlankTab.isBlank(nil))
    }
}
