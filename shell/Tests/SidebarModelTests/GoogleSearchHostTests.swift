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

    /// The image search URL's host is fixed, Google's own Lens host, and never taken from the
    /// provider's template (nor from the image): for Google, a country Google domain, and Chromium's
    /// own Google entry it is exactly `https://lens.google.com/uploadbyurl`; a look-alike provider
    /// gets no image search at all (security, f63f290fb review).
    func testTheImageSearchHostIsGooglesOwnAndNeverTheProviders() throws {
        let images = ["https://c.tenor.com/HR3YZjYlr_UAAAAC/tenor.gif?a=1&b=2",
                      "https://evil.example@pictures.example/a.png#frag",
                      "https://pictures.example/a.png?next=https://evil.example/"].map { URL(string: $0)! }
        let google: [SearchProvider] = [
            .google,
            SearchProvider(id: "br", name: "Google", keyword: "google.com.br", searchTemplate: "https://www.google.com.br/search?q=%s"),
            SearchProvider(id: "jp", name: "Google", keyword: "google.co.jp", searchTemplate: "https://google.co.jp/search?q=%s&hl=ja"),
            SearchProvider(id: "7", name: "Google", keyword: "google.de", searchTemplate: "https://www.google.de/search?q=%s&ie=UTF-8"),
        ]
        for provider in google {
            XCTAssertTrue(provider.searchesByImage, provider.searchTemplate)
            for image in images {
                let url = try XCTUnwrap(provider.imageSearchURL(for: image), provider.searchTemplate)
                XCTAssertEqual(url.scheme, "https", provider.searchTemplate)
                XCTAssertEqual(url.host(), "lens.google.com", "exactly Google's Lens host, not \(provider.searchTemplate)'s")
                XCTAssertNil(url.port)
                XCTAssertNil(url.user())
                XCTAssertEqual(url.path(), "/uploadbyurl")
                let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(items.map(\.name), ["url"], "the image travels in the query only")
                XCTAssertEqual(items.first?.value, image.absoluteString)
            }
        }
        let lookalikes = [
            "https://google.evil.test/?q=%s", "https://www.google.com.evil.example/search?q=%s", "https://evil.google.com/search?q=%s",
            "https://lens.google.com.evil.example/?q=%s", "https://notgoogle.com/search?q=%s", "https://google.evil.com/search?q=%s",
        ]
        for template in lookalikes {
            let provider = SearchProvider(id: "x", name: "Google", keyword: "x", searchTemplate: template)
            XCTAssertFalse(provider.searchesByImage, template)
            for image in images { XCTAssertNil(provider.imageSearchURL(for: image), "\(template): no image search, so never its host") }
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
