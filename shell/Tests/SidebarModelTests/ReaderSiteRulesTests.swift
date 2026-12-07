import Foundation
import XCTest
@testable import SidebarModel

/// "Always use Reader on <site>" (orchestrator, 2026-12-07): the person's own
/// list of sites, each with its reader look, per Mac, and the one-time hint.
final class ReaderSiteRulesTests: XCTestCase {
    private func scratchDefaults() -> UserDefaults {
        let name = "darni-reader-rules-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    private let sepia = ReaderAppearance(font: .sans, size: 5, width: .wide, theme: .sepia)

    func testASiteIsItsHostWithoutWWWOrPortAndOnlyForWebPages() {
        XCTAssertEqual(ReaderSiteRules.siteKey(for: URL(string: "https://www.Example.com:8443/a/b?c")), "example.com")
        XCTAssertEqual(ReaderSiteRules.siteKey(for: URL(string: "http://news.example/a")), "news.example")
        XCTAssertEqual(ReaderSiteRules.siteKey(for: URL(string: "http://127.0.0.1:5000/reader/article")), "127.0.0.1")
        XCTAssertNil(ReaderSiteRules.siteKey(for: URL(string: "file:///Users/someone/a.html")))
        XCTAssertNil(ReaderSiteRules.siteKey(for: URL(string: "about:blank")))
        XCTAssertNil(ReaderSiteRules.siteKey(for: URL(string: "chrome://settings")))
        XCTAssertNil(ReaderSiteRules.siteKey(for: nil))
    }

    func testTheRuleCoversItsSiteAndWWWButNotOtherSubdomains() {
        var rules = ReaderSiteRules()
        XCTAssertFalse(rules.isOn(for: URL(string: "https://example.com/a")))
        XCTAssertTrue(rules.turnOn(for: URL(string: "https://www.example.com/story"), look: sepia))
        XCTAssertTrue(rules.isOn(for: URL(string: "https://example.com/other")))
        XCTAssertTrue(rules.isOn(for: URL(string: "http://www.example.com/x")))
        XCTAssertFalse(rules.isOn(for: URL(string: "https://blog.example.com/x")), "a subdomain is a site of its own")
        XCTAssertFalse(rules.isOn(for: URL(string: "https://example.org/x")))
        XCTAssertEqual(rules.look(for: URL(string: "https://example.com/a")), sepia)
        XCTAssertEqual(rules.sites, ["example.com"])
        XCTAssertFalse(rules.turnOn(for: URL(string: "about:blank"), look: sepia), "no site, no rule")
    }

    func testALookChangesOnlyForASiteWithTheRule() {
        var rules = ReaderSiteRules()
        rules.turnOn(for: URL(string: "https://example.com/a"), look: ReaderAppearance())
        rules.setLook(sepia, for: URL(string: "https://example.com/b"))
        XCTAssertEqual(rules.look(for: URL(string: "https://example.com/")), sepia)
        rules.setLook(sepia, for: URL(string: "https://other.example/b"))
        XCTAssertFalse(rules.isOn(for: URL(string: "https://other.example/")), "a look never adds a site")
    }

    func testTheRuleComesOffBySiteNameOrByPage() {
        var rules = ReaderSiteRules()
        rules.turnOn(for: URL(string: "https://example.com/a"), look: sepia)
        rules.turnOn(for: URL(string: "https://news.example/a"), look: sepia)
        XCTAssertEqual(rules.sites, ["example.com", "news.example"], "in order")
        rules.turnOff(site: "Example.com")
        XCTAssertEqual(rules.sites, ["news.example"])
        rules.turnOff(for: URL(string: "https://www.news.example/z"))
        XCTAssertTrue(rules.isEmpty)
    }

    func testTheRulesAreKeptInTheAppsDefaultsAndReadBack() {
        let defaults = scratchDefaults()
        let store = ReaderSiteRuleStore(defaults: defaults)
        XCTAssertTrue(store.load().isEmpty)
        var rules = ReaderSiteRules()
        rules.turnOn(for: URL(string: "https://example.com/a"), look: sepia)
        rules.turnOn(for: URL(string: "https://news.example/a"), look: ReaderAppearance())
        store.save(rules)
        XCTAssertEqual(ReaderSiteRuleStore(defaults: defaults).load(), rules)
        // Removing the last one leaves nothing behind.
        rules.turnOff(site: "example.com")
        rules.turnOff(site: "news.example")
        store.save(rules)
        XCTAssertNil(defaults.object(forKey: ReaderSiteRuleStore.key))
    }

    func testAValueThisBuildDoesNotKnowReadsAsTheDefaultAndANonSiteIsDropped() {
        let defaults = scratchDefaults()
        defaults.set([
            "example.com": ["font": "comic", "size": 99, "width": "wide", "theme": "sepia"],
            "bad site/with path": ["font": "sans"],
            "news.example": "not a look",
        ], forKey: ReaderSiteRuleStore.key)
        let rules = ReaderSiteRuleStore(defaults: defaults).load()
        XCTAssertEqual(rules.sites, ["example.com"])
        let look = rules.look(for: URL(string: "https://example.com/"))
        XCTAssertEqual(look, ReaderAppearance(font: .serif, size: ReaderAppearance.defaultSize, width: .wide, theme: .sepia))
    }

    func testTheHintIsShownOnceAndRemembered() {
        let defaults = scratchDefaults()
        let hint = ReaderButtonHintStore(defaults: defaults)
        XCTAssertFalse(hint.wasShown)
        hint.markShown()
        XCTAssertTrue(ReaderButtonHintStore(defaults: defaults).wasShown)
    }
}
