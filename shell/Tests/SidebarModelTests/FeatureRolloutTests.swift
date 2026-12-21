import XCTest
@testable import SidebarModel

final class FeatureRolloutTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "FeatureRolloutTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        ScratchDefaults.remove(named: suite, from: defaults)
        super.tearDown()
    }

    func testTheInstallIsDecidedOnce() {
        var rollout = FeatureRollout()
        XCTAssertFalse(rollout.isDecided)
        XCTAssertTrue(rollout.decide(isNewInstall: false))
        XCTAssertEqual(rollout.install, .existing)
        XCTAssertTrue(rollout.isOfferDue)
        XCTAssertFalse(rollout.decide(isNewInstall: true), "later launches change nothing")
        XCTAssertEqual(rollout.install, .existing)
        var new = FeatureRollout()
        new.decide(isNewInstall: true)
        XCTAssertFalse(new.isOfferDue, "a new install is never offered")
    }

    func testAnOfferMarkedShownIsNeverDueAgainAfterARelaunch() {
        var rollout = FeatureRollout()
        rollout.decide(isNewInstall: false)
        rollout.save(to: defaults, key: "k")
        // Marked before it shows; the app then ends with no answer.
        rollout.markOfferShown()
        rollout.save(to: defaults, key: "k")
        let relaunched = FeatureRollout.load(from: defaults, key: "k")
        XCTAssertEqual(relaunched, FeatureRollout(install: .existing, offerShown: true))
        XCTAssertFalse(relaunched?.isOfferDue ?? true)
    }

    func testWhatCantBeReadIsAnExistingInstallWhoseOfferWasShown() throws {
        XCTAssertNil(FeatureRollout.load(from: defaults, key: "missing"))
        defaults.set("not data", forKey: "odd")
        XCTAssertEqual(FeatureRollout.load(from: defaults, key: "odd"), FeatureRollout(install: .existing, offerShown: true))
        defaults.set(Data(#"{"install":"someday"}"#.utf8), forKey: "newer")
        XCTAssertEqual(FeatureRollout.load(from: defaults, key: "newer"), FeatureRollout(install: .existing, offerShown: true))
        let empty = try JSONDecoder().decode(FeatureRollout.self, from: Data("{}".utf8))
        XCTAssertFalse(empty.isDecided)
    }

    func testTheSuggestionsNoteIsOneSentenceForBothApps() {
        XCTAssertEqual(SearchSuggestionsPreference.note(engineName: "Google"), "As you type, Darni sends what you type to Google.")
    }
}
