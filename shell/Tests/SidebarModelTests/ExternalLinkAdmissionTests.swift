import XCTest
@testable import SidebarModel

/// The one rule for which links from other apps may open (`ExternalLinkRouting.admits`): the
/// Mac admits web pages and local files, iOS web pages only. Both through `NavigationURLPolicy`.
final class ExternalLinkAdmissionTests: XCTestCase {
    private func url(_ text: String) -> URL { URL(string: text)! }

    func testTheMacAdmitsWebPagesAndFiles() {
        for text in ["https://example.com/", "http://example.com/a", "HTTPS://EXAMPLE.COM/", "file:///Users/me/page.html"] {
            XCTAssertTrue(ExternalLinkRouting.admits(url(text), allowsFiles: true), text)
        }
    }

    func testIOSAdmitsWebPagesOnly() {
        for text in ["https://example.com/", "http://example.com/a"] {
            XCTAssertTrue(ExternalLinkRouting.admits(url(text), allowsFiles: false), text)
        }
        XCTAssertFalse(ExternalLinkRouting.admits(url("file:///Users/me/page.html"), allowsFiles: false))
        XCTAssertFalse(ExternalLinkRouting.admits(url("https:///nohost"), allowsFiles: false), "a web page has a host")
    }

    func testNeitherAdmitsOtherSchemes() {
        for text in ["javascript:alert(1)", "data:text/html,hi", "about:blank", "mailto:a@example.com", "tel:1",
                     "chrome://settings", "view-source:https://example.com/", "darni://open", "ftp://example.com/"] {
            XCTAssertFalse(ExternalLinkRouting.admits(url(text), allowsFiles: true), text)
            XCTAssertFalse(ExternalLinkRouting.admits(url(text), allowsFiles: false), text)
            XCTAssertFalse(ExternalLinkRouting.admits(url(text), engine: [.viewSource], allowsFiles: true), text)
        }
    }

    func testTheMacsRouteRejectsWhatTheRuleRejects() {
        let store = SidebarStore()
        XCTAssertEqual(ExternalLinkRouting.route(url("javascript:1"), destination: .activeSpace, in: store), .rejected)
        XCTAssertEqual(ExternalLinkRouting.route(url("data:text/html,hi"), destination: .activeSpace, in: store), .rejected)
        if case .rejected = ExternalLinkRouting.route(url("https://example.com/"), destination: .activeSpace, in: store) {
            XCTFail("a web page is routed")
        }
    }
}
