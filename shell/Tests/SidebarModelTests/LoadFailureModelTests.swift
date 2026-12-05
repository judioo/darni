import XCTest
@testable import SidebarModel

/// What Darni says for a page that did not load on a WebKit engine, shared by the Mac and iOS
/// (`LoadFailure`): one plain sentence per kind, the site's shortened name, when it says nothing
/// (a stop, Darni's own cancel or a download, a video for the media player: WebKit's 204), and the
/// failing address from either of the error's URL keys.
final class LoadFailureModelTests: XCTestCase {
    private func urlError(_ code: Int) -> NSError { NSError(domain: NSURLErrorDomain, code: code) }

    func testEveryURLErrorHasItsKind() {
        let expected: [(Int, LoadFailure.Kind)] = [
            (NSURLErrorNotConnectedToInternet, .offline), (NSURLErrorDataNotAllowed, .offline),
            (NSURLErrorInternationalRoamingOff, .offline), (NSURLErrorCallIsActive, .offline),
            (NSURLErrorCannotFindHost, .siteNotFound), (NSURLErrorDNSLookupFailed, .siteNotFound),
            (NSURLErrorTimedOut, .tookTooLong),
            (NSURLErrorSecureConnectionFailed, .notSecure), (NSURLErrorServerCertificateHasBadDate, .notSecure),
            (NSURLErrorServerCertificateUntrusted, .notSecure), (NSURLErrorServerCertificateHasUnknownRoot, .notSecure),
            (NSURLErrorServerCertificateNotYetValid, .notSecure), (NSURLErrorClientCertificateRejected, .notSecure),
            (NSURLErrorClientCertificateRequired, .notSecure),
            (NSURLErrorAppTransportSecurityRequiresSecureConnection, .needsSecureConnection),
            (NSURLErrorHTTPTooManyRedirects, .tooManyRedirects), (NSURLErrorRedirectToNonExistentLocation, .tooManyRedirects),
            (NSURLErrorCannotConnectToHost, .cannotReach), (NSURLErrorNetworkConnectionLost, .cannotReach),
            (NSURLErrorBadServerResponse, .cannotReach),
        ]
        for (code, kind) in expected { XCTAssertEqual(LoadFailure.kind(for: urlError(code)), kind, "code \(code)") }
        // Every kind an error can give is covered above; the last is the web process stopping (iOS).
        let fromErrors = Set(expected.map(\.1))
        XCTAssertEqual(Set(LoadFailure.Kind.allCases).subtracting(fromErrors), [.pageStopped])
        XCTAssertEqual(LoadFailure.kind(for: NSError(domain: "SomeOtherDomain", code: 7)), .cannotReach)
        XCTAssertEqual(LoadFailure.kind(for: NSError(domain: LoadFailure.webKitErrorDomain, code: 101)), .cannotReach)
    }

    func testAStopACancelADownloadAndAVideoSayNothing() {
        XCTAssertNil(LoadFailure.kind(for: urlError(NSURLErrorCancelled)), "the person, or a newer load, stopped it")
        XCTAssertNil(LoadFailure.kind(for: NSError(domain: LoadFailure.webKitErrorDomain, code: 102)),
                     "frame load interrupted: Darni's own rules, or a download")
        XCTAssertNil(LoadFailure.kind(for: NSError(domain: LoadFailure.webKitErrorDomain, code: 204)),
                     "the media player took the load (a video link)")
        XCTAssertEqual(LoadFailure.quietWebKitCodes, [102, 204])
        XCTAssertEqual(LoadFailure.webKitErrorDomain, "WebKitErrorDomain")
    }

    func testEachKindHasItsOwnPlainSentence() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/a?b=c"))
        let expected: [LoadFailure.Kind: String] = [
            .offline: "You're not connected to the internet.",
            .siteNotFound: "Darni can't find this site.",
            .cannotReach: "Darni can't reach this site.",
            .tookTooLong: "This site took too long to answer.",
            .notSecure: "Darni can't make a secure connection to this site.",
            .needsSecureConnection: "This site has no secure connection.",
            .tooManyRedirects: "This site redirected too many times.",
            .pageStopped: "This page stopped working.",
        ]
        XCTAssertEqual(Set(expected.keys), Set(LoadFailure.Kind.allCases))
        for kind in LoadFailure.Kind.allCases {
            let message = LoadFailure(pageID: UUID(), url: url, kind: kind).message
            XCTAssertEqual(message, expected[kind])
            for mark in ["—", "–", ";", "!"] { XCTAssertFalse(message.contains(mark), message) }
            XCTAssertFalse(message.contains("example.com"), "the site's name is shown apart from the sentence")
        }
    }

    func testTheSitesNameIsTheShortenedHost() throws {
        func host(_ text: String) throws -> String {
            LoadFailure(pageID: UUID(), url: try XCTUnwrap(URL(string: text)), kind: .cannotReach).host
        }
        XCTAssertEqual(try host("https://example.com/a?b=c"), "example.com", "the host, not the whole address")
        XCTAssertEqual(try host("https://www.example.com/"), "example.com")
        XCTAssertEqual(try host("http://127.0.0.1:8080/x"), "127.0.0.1")
        let long = "secure-login.account-verify.example.co.uk"
        let shortened = try host("https://login.\(long)/")
        XCTAssertEqual(shortened, PageOrigin.shortenedHost("login.\(long)"))
        XCTAssertTrue(shortened.hasSuffix("example.co.uk"), "a long host keeps its registrable domain (N-06): \(shortened)")
        XCTAssertLessThanOrEqual(shortened.count, 37)
        XCTAssertEqual(LoadFailure(pageID: UUID(), url: URL(fileURLWithPath: "/tmp/folder/page.html"), kind: .cannotReach).host,
                       "page.html", "a local file on the Mac: its name")
        XCTAssertEqual(try host("about:blank"), "")
    }

    /// `pageID` names the page (a Mac Little Darni window too); iOS's `tabID` names stay for its call sites.
    func testThePageIDAndTheIOSTabIDAreOne() throws {
        let id = UUID()
        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        let failure = LoadFailure(tabID: id, url: url, kind: .offline)
        XCTAssertEqual(failure.pageID, id)
        XCTAssertEqual(failure.tabID, id)
        XCTAssertEqual(failure, LoadFailure(pageID: id, url: url, kind: .offline))
    }

    func testTheFailingAddressIsReadFromEitherKey() throws {
        let asURL = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                            userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://example.com/slow")!])
        XCTAssertEqual(LoadFailure.failingURL(of: asURL), URL(string: "https://example.com/slow"))
        let asText = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                             userInfo: [NSURLErrorFailingURLStringErrorKey: "https://example.com/text"])
        XCTAssertEqual(LoadFailure.failingURL(of: asText), URL(string: "https://example.com/text"))
        let both = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                           userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://example.com/url")!,
                                      NSURLErrorFailingURLStringErrorKey: "https://example.com/string"])
        XCTAssertEqual(LoadFailure.failingURL(of: both), URL(string: "https://example.com/url"), "the URL key first")
        XCTAssertNil(LoadFailure.failingURL(of: urlError(NSURLErrorTimedOut)))
    }
}
