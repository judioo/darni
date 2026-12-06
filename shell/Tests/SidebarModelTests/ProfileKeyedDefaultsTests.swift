import XCTest
@testable import SidebarModel

final class ProfileKeyedDefaultsTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "ProfileKeyedDefaultsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func strings() -> ProfileKeyedDefaults<String> {
        .dictionary(key: "strings", defaults: defaults, decode: { ($0 as? String).flatMap { $0 == "refused" ? nil : $0 } }, encode: { $0 })
    }

    func testADictionaryIsStoredAsProfileIDToValueAndReadBack() {
        let one = UUID()
        let two = UUID()
        var store = strings()
        store.set("a", for: one)
        store.set("b", for: two)
        XCTAssertEqual(defaults.dictionary(forKey: "strings") as? [String: String], [one.uuidString: "a", two.uuidString: "b"])
        store.set(nil, for: two)
        XCTAssertEqual(defaults.dictionary(forKey: "strings") as? [String: String], [one.uuidString: "a"])
        let again = strings()
        XCTAssertEqual(again.values, [one: "a"])
        XCTAssertEqual(again[one], "a")
        XCTAssertNil(again[two])
    }

    func testWhatIsNotAProfileOrAnAcceptedValueIsLeftOut() {
        let one = UUID()
        let refused = UUID()
        defaults.set([one.uuidString: "kept", "not-an-id": "x", refused.uuidString: "refused", UUID().uuidString: 3], forKey: "strings")
        XCTAssertEqual(strings().values, [one: "kept"])
    }

    func testIDsAreASortedListOfTheTrueProfiles() {
        let one = UUID()
        let two = UUID()
        var store = ProfileKeyedDefaults<Bool>.ids(key: "ids", defaults: defaults)
        store.set(true, for: two)
        store.set(true, for: one)
        XCTAssertEqual(defaults.stringArray(forKey: "ids"), [one.uuidString, two.uuidString].sorted())
        store.set(false, for: two)
        XCTAssertEqual(defaults.stringArray(forKey: "ids"), [one.uuidString])
        defaults.set([one.uuidString, "garbage"], forKey: "ids")
        XCTAssertEqual(ProfileKeyedDefaults<Bool>.ids(key: "ids", defaults: defaults).trueProfiles, [one])
    }

    func testNothingIsWrittenForAnUnchangedValueOrWithNoDefaults() {
        let one = UUID()
        var store = strings()
        store.set("a", for: one)
        defaults.removeObject(forKey: "strings")
        store.set("a", for: one)
        XCTAssertNil(defaults.object(forKey: "strings"), "an unchanged value writes nothing")
        var memory = ProfileKeyedDefaults<String>.dictionary(key: "strings", defaults: nil, decode: { $0 as? String }, encode: { $0 })
        memory.set("m", for: one)
        XCTAssertEqual(memory[one], "m")
        XCTAssertNil(defaults.object(forKey: "strings"))
    }

    /// The generic setter with a false on a list of ids must not write the id: it would read
    /// back as true (consistency's review of the branch).
    func testAFalseOrNilOnAListOfIDsIsAbsentAlsoAfterAReload() {
        let one = UUID()
        let two = UUID()
        var store = ProfileKeyedDefaults<Bool>.ids(key: "ids", defaults: defaults)
        store.set(Optional(false), for: one)
        XCTAssertNil(store[one])
        XCTAssertEqual(store.trueProfiles, [])
        XCTAssertNil(defaults.object(forKey: "ids"), "nothing changed, nothing written")
        store.set(Optional(true), for: one)
        store.set(Optional(true), for: two)
        store.set(Optional(false), for: one)
        XCTAssertNil(store[one])
        XCTAssertEqual(defaults.stringArray(forKey: "ids"), [two.uuidString])
        store.set(Bool?.none, for: two)
        XCTAssertEqual(defaults.stringArray(forKey: "ids"), [])
        store.set(Optional(true), for: two)
        store.set(Optional(false), for: two)
        let reloaded = ProfileKeyedDefaults<Bool>.ids(key: "ids", defaults: defaults)
        XCTAssertEqual(reloaded.trueProfiles, [], "false or absent after a reload")
        XCTAssertNil(reloaded[one])
        XCTAssertNil(reloaded[two])
    }
}
