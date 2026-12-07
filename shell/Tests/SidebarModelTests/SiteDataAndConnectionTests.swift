import XCTest
@testable import SidebarModel

/// The site controls' Clear Cache and Clear Cookies (what each says it
/// cleared, and what an engine's answer means) and what the Secure button
/// shows of the connection. The owner's report of 2026-12-07.
final class SiteDataAndConnectionTests: XCTestCase {
    // MARK: Clear Cache, Clear Cookies

    func testTheTwoKindsHaveTheEnginesNumbers() {
        XCTAssertEqual(SiteDataKind.allCases, [.cache, .cookies])
        XCTAssertEqual(SiteDataKind.cache.engineValue, 1)
        XCTAssertEqual(SiteDataKind.cookies.engineValue, 2)
        XCTAssertEqual(SiteDataKind(engineValue: 1), .cache)
        XCTAssertEqual(SiteDataKind(engineValue: 2), .cookies)
        XCTAssertNil(SiteDataKind(engineValue: 0))
        XCTAssertNil(SiteDataKind(engineValue: 3), "a kind this build does not know is not one of its two")
    }

    func testTheToastSaysWhatWasClearedAndForWhichSite() {
        func toast(_ kind: SiteDataKind, _ outcome: SiteDataClearOutcome) -> String {
            SiteControlCenter.siteDataToast(kind, outcome: outcome, host: "www.shop.example").message
        }
        XCTAssertEqual(toast(.cache, .cleared(site: "shop.example", removed: nil)), "Cleared cached images and files for shop.example")
        XCTAssertEqual(toast(.cookies, .cleared(site: "shop.example", removed: 12)), "Cleared 12 cookies for shop.example. You may need to sign in again.")
        XCTAssertEqual(toast(.cookies, .cleared(site: "shop.example", removed: 1)), "Cleared 1 cookie for shop.example. You may need to sign in again.")
        XCTAssertEqual(toast(.cookies, .cleared(site: "shop.example", removed: 0)), "shop.example had no cookies to clear")
        XCTAssertEqual(toast(.cookies, .cleared(site: "shop.example", removed: nil)), "Cleared cookies for shop.example. You may need to sign in again.")
        // The two never say the same thing, and neither says the other's word.
        XCTAssertFalse(toast(.cache, .cleared(site: "shop.example", removed: nil)).localizedCaseInsensitiveContains("cookie"))
        XCTAssertFalse(toast(.cookies, .cleared(site: "shop.example", removed: 3)).localizedCaseInsensitiveContains("cache"))
    }

    func testTheToastSaysWhenNothingWasCleared() {
        func toast(_ kind: SiteDataKind, _ outcome: SiteDataClearOutcome) -> (message: String, symbol: String) {
            SiteControlCenter.siteDataToast(kind, outcome: outcome, host: "www.shop.example")
        }
        XCTAssertEqual(toast(.cache, .pageChanged).message, "The page changed before its cache was cleared. Nothing was cleared.")
        XCTAssertEqual(toast(.cookies, .pageChanged).message, "The page changed before its cookies were cleared. Nothing was cleared.")
        XCTAssertEqual(toast(.cache, .failed).message, "Could not clear the cache for www.shop.example")
        XCTAssertEqual(toast(.cookies, .failed).message, "Could not clear cookies for www.shop.example")
        for kind in SiteDataKind.allCases {
            XCTAssertEqual(toast(kind, .pageChanged).symbol, "exclamationmark.triangle")
            XCTAssertEqual(toast(kind, .failed).symbol, "exclamationmark.triangle")
            XCTAssertNotEqual(toast(kind, .cleared(site: "a.example", removed: nil)).symbol, "exclamationmark.triangle")
        }
    }

    func testThePageIsReloadedOnlyAfterSomethingWasCleared() {
        XCTAssertTrue(SiteControlCenter.reloadsAfterClearing(.cleared(site: "a.example", removed: nil)))
        XCTAssertTrue(SiteControlCenter.reloadsAfterClearing(.cleared(site: "a.example", removed: 0)))
        XCTAssertFalse(SiteControlCenter.reloadsAfterClearing(.pageChanged))
        XCTAssertFalse(SiteControlCenter.reloadsAfterClearing(.failed))
    }

    func testACookieIsOfTheSiteOrOfAHostUnderItAndOfNoOther() {
        XCTAssertTrue(SiteControlCenter.cookieDomain("shop.example", isOfSite: "shop.example"))
        XCTAssertTrue(SiteControlCenter.cookieDomain(".shop.example", isOfSite: "shop.example"), "a domain cookie's leading dot")
        XCTAssertTrue(SiteControlCenter.cookieDomain("Pay.Shop.Example", isOfSite: "shop.example"))
        XCTAssertTrue(SiteControlCenter.cookieDomain("127.0.0.1", isOfSite: "127.0.0.1"))
        XCTAssertFalse(SiteControlCenter.cookieDomain("notshop.example", isOfSite: "shop.example"))
        XCTAssertFalse(SiteControlCenter.cookieDomain("shop.example.evil.test", isOfSite: "shop.example"))
        XCTAssertFalse(SiteControlCenter.cookieDomain("example", isOfSite: "shop.example"), "a parent is not the site")
        XCTAssertFalse(SiteControlCenter.cookieDomain("", isOfSite: "shop.example"))
        XCTAssertFalse(SiteControlCenter.cookieDomain("shop.example", isOfSite: ""))
    }

    func testTheSiteNamedInTheToastIsTheEnginesOnlyWhenThePageIsOfIt() {
        func cleared(_ reported: String, _ origin: String) -> SiteDataClearOutcome {
            .cleared(reportedSite: reported, origin: origin, removed: 2)
        }
        XCTAssertEqual(cleared("shop.example", "https://www.shop.example"), .cleared(site: "shop.example", removed: 2))
        XCTAssertEqual(cleared("Shop.Example", "https://shop.example:8443"), .cleared(site: "shop.example", removed: 2))
        // A name the page is not of, no name, or text that is no host: the page's own host is named.
        XCTAssertEqual(cleared("other.example", "https://www.shop.example"), .cleared(site: "www.shop.example", removed: 2))
        XCTAssertEqual(cleared("", "https://www.shop.example"), .cleared(site: "www.shop.example", removed: 2))
        XCTAssertEqual(cleared("pay.www.shop.example", "https://www.shop.example"), .cleared(site: "www.shop.example", removed: 2),
                       "a name under the page's host is not the page's site")
        XCTAssertEqual(cleared("shop.example and more", "https://www.shop.example"), .cleared(site: "www.shop.example", removed: 2))
        XCTAssertEqual(cleared("example\n.evil", "https://www.shop.example"), .cleared(site: "www.shop.example", removed: 2))
    }

    func testTheEnginesAnswerIsReadByItsStatus() {
        func answer(_ status: Int32, kind: UInt32 = 2, removed: UInt32 = 4) -> SiteDataClearOutcome {
            .engineAnswer(status: status, kind: kind, site: "shop.example", removed: removed, origin: "https://www.shop.example")
        }
        XCTAssertEqual(answer(0), .cleared(site: "shop.example", removed: 4))
        XCTAssertEqual(answer(0, kind: 1, removed: 9), .cleared(site: "shop.example", removed: nil), "the cache is not counted")
        XCTAssertEqual(answer(0, kind: 5), .failed, "a kind this build did not ask for")
        XCTAssertEqual(answer(7), .pageChanged, "invalid_state: the tab was on another site by then")
        for status: Int32 in [1, 3, 6, 8, 10, 11, 99, -1] {
            XCTAssertEqual(answer(status), .failed, "status \(status)")
        }
    }

    // MARK: The connection, from the engine

    private let leaf = Data([0x30, 0x03, 0x02, 0x01, 0x01])
    private let issuer = Data([0x30, 0x03, 0x02, 0x01, 0x02])

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    func testTheEnginesConnectionIsReadWithItsChainInOrder() throws {
        let details = try XCTUnwrap(SiteConnectionDetails(json: json([
            "origin": "https://secure.example",
            "certificates": [leaf.base64EncodedString(), issuer.base64EncodedString()],
            "protocol": "TLS 1.3",
            "certificate_error": false,
            "something_newer": ["ignored": true],
        ])))
        XCTAssertEqual(details, SiteConnectionDetails(origin: "https://secure.example", certificates: [leaf, issuer], protocolName: "TLS 1.3"))

        let plain = try XCTUnwrap(SiteConnectionDetails(json: json(["origin": "http://plain.example"])))
        XCTAssertEqual(plain, SiteConnectionDetails(origin: "http://plain.example"), "a page over http has no chain")
        XCTAssertEqual(SiteConnectionDetails(json: json(["origin": "https://bad.example", "certificate_error": true]))?.hasCertificateError, true)
    }

    func testWhatIsNotAConnectionIsNotRead() {
        XCTAssertNil(SiteConnectionDetails(json: ""))
        XCTAssertNil(SiteConnectionDetails(json: "[]"))
        XCTAssertNil(SiteConnectionDetails(json: json(["certificates": [leaf.base64EncodedString()]])), "no origin")
        XCTAssertNil(SiteConnectionDetails(json: json(["origin": ""])), "a page that is not a website")
        // Half a chain is not shown: one bad certificate drops the answer.
        XCTAssertNil(SiteConnectionDetails(json: json(["origin": "https://a.example", "certificates": [leaf.base64EncodedString(), "not base64!"]])))
        XCTAssertNil(SiteConnectionDetails(json: json(["origin": "https://a.example", "certificates": [""]])))
        let many = Array(repeating: leaf.base64EncodedString(), count: SiteConnectionDetails.maxCertificates + 1)
        XCTAssertNil(SiteConnectionDetails(json: json(["origin": "https://a.example", "certificates": many])))
        XCTAssertNotNil(SiteConnectionDetails(json: json(["origin": "https://a.example", "certificates": Array(many.dropLast())])))
        let long = Data(count: SiteConnectionDetails.maxCertificateBytes + 1).base64EncodedString()
        XCTAssertNil(SiteConnectionDetails(json: json(["origin": "https://a.example", "certificates": [long]])))
    }

    func testAProtocolNameIsShownOnlyIfItCanBeOne() {
        func name(_ text: Any) -> String? {
            SiteConnectionDetails(json: json(["origin": "https://a.example", "protocol": text]))?.protocolName
        }
        XCTAssertEqual(name("TLS 1.3"), "TLS 1.3")
        XCTAssertEqual(name("QUIC"), "QUIC")
        XCTAssertNil(name(""))
        XCTAssertNil(name("TLS 1.3 <b>and markup</b>"))
        XCTAssertNil(name("a name that is far too long to be one"))
        XCTAssertNil(name("TLS\n1.3"))
        XCTAssertNil(name(13))
    }

    // MARK: What the Secure button shows

    private let posix = Locale(identifier: "en_US_POSIX")
    private let utc = TimeZone(identifier: "UTC")!
    private let now = Date(timeIntervalSince1970: 1_796_601_600) // 2026-12-07 00:00 UTC

    private func info(_ connection: SiteControlCenter.Connection, certificate: SiteCertificateSummary? = nil, protocolName: String? = nil,
                      certificateError: Bool = false) -> SiteControlCenter.ConnectionInfo {
        SiteControlCenter.connectionInfo(connection, host: "secure.example", certificate: certificate, protocolName: protocolName,
                                         hasCertificateError: certificateError, now: now, locale: posix, timeZone: utc)
    }

    func testEachConnectionHasItsOwnWordsAndNamesTheSite() {
        let secure = info(.secure)
        XCTAssertEqual(secure.title, "Connection is secure")
        XCTAssertEqual(secure.detail, "What you send to secure.example and what it sends you is encrypted. Nobody between you and the site can read or change it.")
        XCTAssertEqual(secure.symbol, "lock.fill")
        XCTAssertFalse(secure.isWarning)
        XCTAssertEqual(secure.lines, [])
        XCTAssertFalse(secure.hasCertificate)

        let insecure = info(.insecure)
        XCTAssertEqual(insecure.title, "Connection is not secure")
        XCTAssertTrue(insecure.detail.contains("secure.example"))
        XCTAssertTrue(insecure.detail.contains("Do not enter passwords or card numbers"))
        XCTAssertTrue(insecure.isWarning)

        let dangerous = info(.dangerous)
        XCTAssertEqual(dangerous.title, "This site is not safe")
        XCTAssertTrue(dangerous.detail.contains("reported as harmful"))
        XCTAssertTrue(dangerous.isWarning)
        XCTAssertTrue(info(.dangerous, certificateError: true).detail.contains("its certificate was not accepted"))

        let unknown = info(.unknown)
        XCTAssertEqual(unknown.title, "No connection details")
        XCTAssertFalse(unknown.isWarning)

        let titles = [secure, insecure, dangerous, unknown].map(\.title)
        XCTAssertEqual(Set(titles).count, 4)
        // The same glyph and warning as the button that opens it.
        for connection in [SiteControlCenter.Connection.secure, .insecure, .dangerous, .unknown] {
            XCTAssertEqual(info(connection).symbol, SiteControlCenter.footer(connection).symbol)
            XCTAssertEqual(info(connection).isWarning, SiteControlCenter.footer(connection).isWarning)
        }
    }

    func testTheCertificatesLinesSayWhoWhomAndUntilWhen() {
        let expires = Date(timeIntervalSince1970: 2_111_986_827) // 2036-12-04 07:00:27 UTC
        let certificate = SiteCertificateSummary(subject: "secure.example", issuer: "Darni Test Authority", expires: expires)
        let shown = info(.secure, certificate: certificate, protocolName: "TLS 1.3")
        XCTAssertTrue(shown.hasCertificate)
        XCTAssertEqual(shown.lines.map(\.label), ["Issued to", "Issued by", "Expires", "Protocol"])
        XCTAssertEqual(shown.lines.map(\.value), ["secure.example", "Darni Test Authority", "Dec 4, 2036", "TLS 1.3"])
        XCTAssertTrue(shown.lines.allSatisfy { !$0.isWarning })

        // A certificate past its date says so, in the warning colour.
        let old = SiteCertificateSummary(subject: "secure.example", issuer: nil, expires: now.addingTimeInterval(-86_400 * 3))
        let expired = info(.dangerous, certificate: old, certificateError: true)
        XCTAssertEqual(expired.lines.map(\.label), ["Issued to", "Expired"])
        XCTAssertEqual(expired.lines.last?.isWarning, true)

        // Without a certificate the protocol alone is a line, and there is nothing to show.
        let bare = info(.secure, protocolName: "TLS 1.3")
        XCTAssertEqual(bare.lines.map(\.label), ["Protocol"])
        XCTAssertFalse(bare.hasCertificate)
        XCTAssertEqual(info(.secure, certificate: SiteCertificateSummary(subject: "a.example", issuer: "")).lines.map(\.label), ["Issued to"])
    }

    /// Security C2: Chromium's verdict first. A page whose certificate the engine found fault
    /// with (the person went past the warning) is never called secure, whatever the security
    /// state says, and the panel says why above Show Certificate…, whose viewer is macOS's check.
    func testACertificateTheEngineRejectedIsNeverSecureAndIsSaidAboveShowCertificate() {
        for verdict in [SiteControlCenter.Connection.secure, .insecure, .dangerous, .unknown] {
            XCTAssertEqual(SiteControlCenter.connection(verdict, certificateError: true), .dangerous)
            XCTAssertEqual(SiteControlCenter.connection(verdict, certificateError: false), verdict)
        }
        let rejected = info(.secure, certificate: SiteCertificateSummary(subject: "secure.example", issuer: "Some CA"),
                            protocolName: "TLS 1.3", certificateError: true)
        XCTAssertEqual(rejected.title, "This site is not safe")
        XCTAssertTrue(rejected.detail.contains("its certificate was not accepted"))
        XCTAssertTrue(rejected.isWarning)
        XCTAssertEqual(rejected.symbol, "exclamationmark.octagon.fill")
        XCTAssertEqual(rejected.certificateWarning, SiteControlCenter.certificateErrorWarning)
        XCTAssertTrue(rejected.hasCertificate, "the chain can still be looked at")
        for words in [rejected.title, rejected.detail, rejected.certificateWarning ?? ""] {
            XCTAssertFalse(words.lowercased().contains("is secure"), words)
            XCTAssertFalse(words.contains("Secure"), words)
        }
        XCTAssertTrue(SiteControlCenter.certificateErrorWarning.contains("Darni did not accept"))
        XCTAssertNil(info(.secure).certificateWarning, "no warning without an error")
    }
}
