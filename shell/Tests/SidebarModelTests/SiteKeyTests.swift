import Foundation
import XCTest
@testable import SidebarModel

/// One meaning of "this site" on the Mac (consistency's review, 2026-12-07), as iOS 7i
/// has it: the exact host without `www.`. "Always use Reader" and dark mode on a site
/// both key by it; dark mode's older files are read into it.
final class SiteKeyTests: XCTestCase {
    private let profile = UUID(uuidString: "8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E")!

    // MARK: The rule

    func testASiteIsTheExactHostWithoutWWW() {
        func key(_ text: String) -> String? { SiteKey.of(URL(string: text)) }
        XCTAssertEqual(key("https://www.Example.com:8443/a?b#c"), "example.com")
        XCTAssertEqual(key("http://example.com/"), "example.com")
        XCTAssertEqual(key("https://blog.example.com/"), "blog.example.com", "a subdomain is a site of its own")
        XCTAssertEqual(key("https://www.blog.example.com/"), "blog.example.com")
        XCTAssertEqual(key("http://127.0.0.1:5000/reader"), "127.0.0.1")
        XCTAssertEqual(key("http://localhost:8080/"), "localhost")
        XCTAssertEqual(key("http://[::1]:8080/"), "[::1]", "an IPv6 literal keeps its brackets")
        for page in ["about:blank", "file:///Users/someone/a.html", "chrome://settings", "chrome-extension://abc/page.html", "not a url"] {
            XCTAssertNil(key(page), page)
        }
        XCTAssertNil(SiteKey.of(nil))
    }

    func testAStoredHostIsReadByTheSameRule() {
        XCTAssertEqual(SiteKey.of(host: "WWW.Example.com"), "example.com")
        XCTAssertEqual(SiteKey.of(host: "news.example"), "news.example")
        XCTAssertEqual(SiteKey.of(host: "[::1]"), "[::1]")
        XCTAssertNil(SiteKey.of(host: "bad site/with path"))
        XCTAssertNil(SiteKey.of(host: ""))
        XCTAssertEqual(SiteKey.of(host: "www"), "www", "a host that is only www keeps it")
    }

    func testTheSharedRuleIsIOSs() {
        // iOS 7i: `ContentBlockingHost.pageHost(url).flatMap(ContentBlockingHost.normalized)`.
        for text in ["https://www.shop.example/a", "http://Shop.Example:81/", "https://m.shop.example/", "http://10.0.0.1/"] {
            let url = URL(string: text)
            XCTAssertEqual(SiteKey.of(url), ContentBlockingHost.pageHost(url).flatMap(ContentBlockingHost.normalized), text)
        }
    }

    func testTheEngineIsGivenEachSitesWWWFormButNotAnAddresss() {
        XCTAssertEqual(SiteKey.pageHosts(of: "example.com"), ["example.com", "www.example.com"])
        XCTAssertEqual(SiteKey.pageHosts(of: "localhost"), ["localhost", "www.localhost"])
        XCTAssertEqual(SiteKey.pageHosts(of: "127.0.0.1"), ["127.0.0.1"])
        XCTAssertEqual(SiteKey.pageHosts(of: "[::1]"), ["[::1]"])
    }

    // MARK: Reader and dark mode agree

    func testAlwaysUseReaderAndDarkModeMeanTheSameSite() {
        var reader = ReaderSiteRules()
        var dark = WebsiteDarkModeSites()
        let page = URL(string: "https://www.news.example/story")!
        reader.turnOn(for: page, look: ReaderAppearance())
        dark.set(.on, forHost: WebsiteDarkModeSites.host(for: page)!, profile: profile)
        XCTAssertEqual(reader.sites, Array(dark.choices(for: profile).keys))
        for other in ["https://news.example/", "http://www.news.example/x"] {
            let url = URL(string: other)!
            XCTAssertTrue(reader.isOn(for: url), other)
            XCTAssertEqual(dark.choice(forHost: WebsiteDarkModeSites.host(for: url)!, profile: profile), .on, other)
        }
        let sub = URL(string: "https://blog.news.example/")!
        XCTAssertFalse(reader.isOn(for: sub))
        XCTAssertNil(dark.choice(forHost: WebsiteDarkModeSites.host(for: sub)!, profile: profile))
    }

    // MARK: Dark mode's files from before (version 1, whole hosts)

    private func load(_ json: String) throws -> WebsiteDarkModeSites {
        try JSONDecoder().decode(WebsiteDarkModeSites.self, from: Data(json.utf8))
    }

    func testAVersion1FilesHostsAreReadAsSitesSoEveryPageTheyMatchedStillDoes() throws {
        let old = #"{"scopes":{"8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E":{"www.news.example":"on","bank.example":"off","www.Shop.example":"off"}},"version":1}"#
        let sites = try load(old)
        XCTAssertEqual(sites.version, WebsiteDarkModeSites.currentVersion)
        XCTAssertEqual(sites.choices(for: profile), ["news.example": .on, "bank.example": .off, "shop.example": .off])
        // Every page the old hosts matched has the same choice now.
        for (page, choice) in [("https://www.news.example/a", WebsiteDarkModeSiteChoice.on), ("https://bank.example/", .off),
                               ("https://www.shop.example/", .off)] {
            XCTAssertEqual(sites.choice(forHost: WebsiteDarkModeSites.host(for: URL(string: page))!, profile: profile), choice, page)
        }
        // And the engine still hears every host it heard before.
        let state = WebsiteDarkMode.engineState(setting: .off, appIsDark: false, sites: sites.choices(for: profile))
        XCTAssertTrue(state.darkHosts.contains("www.news.example"))
        XCTAssertTrue(state.lightHosts.contains("bank.example") && state.lightHosts.contains("www.shop.example"))
        // Written back, it is version 2 and keeps sites.
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sites)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 2)
        XCTAssertEqual(json["scopes"] as? [String: [String: String]],
                       [profile.uuidString: ["news.example": "on", "bank.example": "off", "shop.example": "off"]])
    }

    func testWhereAProfileHadBothNamesTheOneWithoutWWWWins() throws {
        let old = #"{"scopes":{"8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E":{"www.example.org":"off","example.org":"on","www.other.example":"on"}},"version":1}"#
        let sites = try load(old)
        XCTAssertEqual(sites.choices(for: profile), ["example.org": .on, "other.example": .on])
        // The same whatever order the file lists them in.
        let reordered = #"{"version":1,"scopes":{"8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E":{"example.org":"on","www.example.org":"off"}}}"#
        XCTAssertEqual(try load(reordered).choices(for: profile), ["example.org": .on])
    }

    func testAVersion2FileReadsAsItIsAndALaterVersionsNumberIsKept() throws {
        let current = #"{"scopes":{"8D3A5C0E-1B2F-4A6D-9E7C-0F1A2B3C4D5E":{"news.example":"on"}},"version":2}"#
        XCTAssertEqual(try load(current).choices(for: profile), ["news.example": .on])
        XCTAssertEqual(try load(current.replacingOccurrences(of: #""version":2"#, with: #""version":3"#)).version, 3)
    }

    func testTheEnginesListsNeverPassItsLimit() {
        XCTAssertEqual(WebsiteDarkModeSites.maxHostsPerChoice * 2, WebsiteDarkModeSites.maxEngineHostsPerChoice)
        // A file from before the cap was halved may hold more sites than now fit.
        var many: [String: WebsiteDarkModeSiteChoice] = [:]
        for index in 0 ..< (WebsiteDarkModeSites.maxHostsPerChoice + 100) { many["s\(index).example"] = .on }
        let state = WebsiteDarkMode.engineState(setting: .off, appIsDark: false, sites: many)
        XCTAssertEqual(state.darkHosts.count, WebsiteDarkModeSites.maxEngineHostsPerChoice)
        XCTAssertTrue(state.lightHosts.isEmpty)
    }

    // MARK: A Reader look's one stored form

    func testAReaderLookIsStoredAndReadInOnePlace() {
        let look = ReaderAppearance(font: .sans, size: 6, width: .narrow, theme: .dark)
        XCTAssertEqual(ReaderAppearance(stored: look.stored), look)
        XCTAssertEqual(Set(look.stored.keys), Set(ReaderAppearance.StoredField.allCases.map(\.rawValue)))
        XCTAssertEqual(ReaderAppearance(stored: [:]), ReaderAppearance(), "nothing stored: the standard look")
        XCTAssertEqual(ReaderAppearance(stored: ["font": "comic", "size": 0, "width": 3, "theme": "sepia"]),
                       ReaderAppearance(font: .serif, size: ReaderAppearance.defaultSize, width: .medium, theme: .sepia),
                       "a value this build does not know reads as that setting's default")
        XCTAssertEqual(look.storedFieldsChanged(from: look), [])
        XCTAssertEqual(look.storedFieldsChanged(from: look.resized(by: -1)), [.size])
    }

    func testTheAppsLookAndASitesLookAreKeptAlike() throws {
        let name = "darni-reader-stored-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { ScratchDefaults.remove(named: name, from: defaults) }
        let look = ReaderAppearance(font: .sans, size: 2, width: .wide, theme: .light)
        let appStore = ReaderAppearanceStore(defaults: defaults)
        appStore.save(look, replacing: ReaderAppearance())
        XCTAssertEqual(appStore.load(), look)
        // Only what changed is written: a font this build cannot read stays until the font is changed.
        defaults.set("future-font", forKey: ReaderAppearanceStore.fontKey)
        appStore.save(look.resized(by: 1), replacing: look)
        XCTAssertEqual(defaults.string(forKey: ReaderAppearanceStore.fontKey), "future-font")
        XCTAssertEqual(defaults.integer(forKey: ReaderAppearanceStore.sizeKey), 3)

        var rules = ReaderSiteRules()
        rules.turnOn(for: URL(string: "https://news.example/")!, look: look)
        ReaderSiteRuleStore(defaults: defaults).save(rules)
        let stored = try XCTUnwrap(defaults.dictionary(forKey: ReaderSiteRuleStore.key)?["news.example"] as? [String: Any])
        XCTAssertEqual(ReaderAppearance(stored: stored), look, "a site's look is the same stored form")
    }
}
