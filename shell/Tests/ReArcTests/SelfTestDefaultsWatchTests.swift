import XCTest
@testable import ReArc
import SidebarModel

/// The self-test's watch on the person's defaults domain (security, 2026-12-01): a key changed at
/// any moment of the run fails it, even when put back; scratch domains are counted, not judged.
final class SelfTestDefaultsWatchTests: XCTestCase {
    private var person: UserDefaults!
    private var personDomain: String!
    private var scratchDomain: String!

    override func setUp() {
        personDomain = "darni-test-person-\(UUID().uuidString)"
        scratchDomain = "darni-test-scratch-\(UUID().uuidString)"
        person = UserDefaults(suiteName: personDomain)!
        person.set(true, forKey: "AutomaticPictureInPicture")
        person.set(Data("[1]".utf8), forKey: "Rules")
    }

    override func tearDown() {
        ScratchDefaults.remove(named: personDomain, from: person)
        ScratchDefaults.remove(named: scratchDomain)
    }

    private func watch() -> SelfTestDefaultsWatch { SelfTestDefaultsWatch(watched: person, domain: personDomain) }

    func testWritesOnlyToAScratchDomainPass() {
        let watch = watch()
        let scratch = UserDefaults(suiteName: scratchDomain)!
        scratch.set(false, forKey: "AutomaticPictureInPicture")
        scratch.set(true, forKey: "AutomaticPictureInPicture")
        XCTAssertNil(watch.finish())
        XCTAssertGreaterThanOrEqual(watch.otherWrites, 2)
        XCTAssertEqual(watch.watchedWrites, 0)
        XCTAssertTrue(watch.summary.contains("no key changed"), watch.summary)
    }

    /// The case that motivated it: a step sets a value and puts it back in a defer.
    // Security's narrow exception (MERGE-f413122d..301e28d4-selftest-settings, option 1): only an
    // AppKit panel frame ("NSWindow Frame NS…") put back to its exact start value is excused.
    private let panel = "NSWindow Frame NSSpellCheckerSubstitutionsPanel2"

    func testAnAppKitPanelFramePutBackToItsStartValuePasses() {
        person.set("1 2 3 4 0 0 1728 1117 ", forKey: panel)
        let watch = watch()
        let frames = AppKitWindowFrames(defaults: person)
        person.set("9 9 9 9 0 0 1512 982 ", forKey: panel)
        let putBack = frames.restore()
        XCTAssertEqual(putBack, [panel])
        XCTAssertNil(watch.finish(excusing: putBack))
        XCTAssertEqual(watch.excusedKeys, [panel])
        XCTAssertTrue(watch.summary.contains(panel), watch.summary)
    }

    func testAnAppKitPanelFrameAddedAndRemovedAgainPasses() {
        let watch = watch()
        let frames = AppKitWindowFrames(defaults: person)
        person.set("9 9 9 9 0 0 1512 982 ", forKey: panel)
        XCTAssertNil(watch.finish(excusing: frames.restore()))
        XCTAssertNil(person.object(forKey: panel), "absent at the start, absent at the end")
    }

    func testAnAppKitPanelFrameNotPutBackFails() throws {
        person.set("1 2 3 4 0 0 1728 1117 ", forKey: panel)
        let watch = watch()
        person.set("9 9 9 9 0 0 1512 982 ", forKey: panel)
        // Named as put back, but still at another value: not excused.
        let problem = try XCTUnwrap(watch.finish(excusing: [panel]))
        XCTAssertTrue(problem.contains(panel), problem)
        XCTAssertEqual(watch.excusedKeys, [])
    }

    func testADarniWindowFrameFailsEvenWhenPutBack() throws {
        let darni = "NSWindow Frame ReArcSettings"
        person.set("1 2 3 4 0 0 1728 1117 ", forKey: darni)
        let watch = watch()
        let frames = AppKitWindowFrames(defaults: person)
        person.set("9 9 9 9 0 0 1512 982 ", forKey: darni)
        let putBack = frames.restore()
        XCTAssertEqual(putBack, [darni], "put back for the person all the same")
        XCTAssertEqual(person.string(forKey: darni), "1 2 3 4 0 0 1728 1117 ")
        let problem = try XCTUnwrap(watch.finish(excusing: putBack))
        XCTAssertTrue(problem.contains(darni), problem)
        XCTAssertEqual(watch.excusedKeys, [])
    }

    func testAChangePutBackLaterStillFails() throws {
        let watch = watch()
        person.set(false, forKey: "AutomaticPictureInPicture")
        person.set(true, forKey: "AutomaticPictureInPicture")
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("AutomaticPictureInPicture"), problem)
        XCTAssertTrue(problem.contains(personDomain), problem)
        XCTAssertFalse(problem.contains("true") || problem.contains("false"), "no values in the message: \(problem)")
    }

    func testTheSameValueWrittenAgainIsNoChange() {
        let watch = watch()
        person.set(true, forKey: "AutomaticPictureInPicture")
        person.set(Data("[1]".utf8), forKey: "Rules")
        XCTAssertNil(watch.finish())
        XCTAssertGreaterThanOrEqual(watch.watchedWrites, 2)
    }

    /// A re-encoded value (the Air Traffic Control rules of 159 run 6) counts as a change.
    func testAReencodedValueAKeyAddedAndAKeyRemovedFail() throws {
        let watch = watch()
        person.set(Data("[ 1 ]".utf8), forKey: "Rules")
        person.set(1, forKey: "NewKey")
        person.removeObject(forKey: "AutomaticPictureInPicture")
        let problem = try XCTUnwrap(watch.finish())
        for key in ["Rules", "NewKey", "AutomaticPictureInPicture"] { XCTAssertTrue(problem.contains(key), problem) }
    }

    /// A change no notification reported is still found by the last look.
    func testFinishLooksOnceMore() throws {
        let watch = SelfTestDefaultsWatch(watched: person, domain: personDomain, center: NotificationCenter())
        person.set(false, forKey: "AutomaticPictureInPicture")
        XCTAssertEqual(watch.watchedWrites, 0)
        XCTAssertTrue(try XCTUnwrap(watch.finish()).contains("AutomaticPictureInPicture"))
    }

    /// security/PRE-verify-bundle-identifier.md, 8: the watch names the person's domain outright.
    /// "The bundle's own identifier" is another domain in a verify copy.
    func testThePersonsDomainIsWatchedInEveryCopy() {
        XCTAssertEqual(SelfTestDefaultsWatch.personDomain, "com.rearc.browser")
        for identifier in ["com.rearc.browser", "com.rearc.browser.verify", "com.example.other", "", nil] as [String?] {
            XCTAssertEqual(SelfTestDefaultsWatch.personTarget(bundleIdentifier: identifier).domain, "com.rearc.browser", identifier ?? "nil")
        }
        // The product's identifier: the standard store is that domain. Any other copy: a store
        // opened on the person's domain, never its own standard one.
        XCTAssertTrue(SelfTestDefaultsWatch.personTarget(bundleIdentifier: "com.rearc.browser").store === UserDefaults.standard)
        XCTAssertFalse(SelfTestDefaultsWatch.personTarget(bundleIdentifier: "com.rearc.browser.verify").store === UserDefaults.standard)
    }

    func testAVerifyCopysOwnDomainIsNamedAndNotJudged() {
        XCTAssertNil(SelfTestDefaultsWatch.ownDomain(bundleIdentifier: "com.rearc.browser"))
        XCTAssertNil(SelfTestDefaultsWatch.ownDomain(bundleIdentifier: nil))
        XCTAssertEqual(SelfTestDefaultsWatch.ownDomain(bundleIdentifier: "com.rearc.browser.verify"), "com.rearc.browser.verify")
        // A verify copy: its own store is written (AppKit, Sparkle); the person's is not.
        let own = UserDefaults(suiteName: scratchDomain)!
        let watch = SelfTestDefaultsWatch(watched: person, domain: personDomain, ownDomain: "com.rearc.browser.verify")
        own.set("1 2 3 4", forKey: "NSWindow Frame main")
        XCTAssertNil(watch.finish(), "a write to the copy's own domain is not a write to the person's")
        XCTAssertEqual(watch.watchedWrites, 0)
        XCTAssertTrue(watch.summary.hasPrefix("\(personDomain!): 0 write(s) seen, no key changed"), watch.summary)
        XCTAssertTrue(watch.summary.contains("this copy's own domain com.rearc.browser.verify, which is not judged"), watch.summary)
        // And the person's domain is still judged in such a copy.
        let judged = SelfTestDefaultsWatch(watched: person, domain: personDomain, ownDomain: "com.rearc.browser.verify")
        person.set(false, forKey: "AutomaticPictureInPicture")
        XCTAssertNotNil(judged.finish())
    }

    // Security QD-06 (12-19 RC, qa1219a): WebKit writes its content rule list's cache version into
    // the app's own domain when the first WKWebView loads. It is WebKit's, not a setting Darni or
    // a step writes, and no scratch domain can take it. Excused by its exact name only.
    private let webKitRuleListVersion = "com.apple.WebPrivacy.DefaultContentRuleListVersion"

    func testWebKitsContentRuleListVersionIsExcusedByName() {
        let watch = watch()
        person.set(Data(base64Encoded: "qrsAAAGhoX68gMF3DI0="), forKey: webKitRuleListVersion)
        XCTAssertNil(watch.finish())
        XCTAssertTrue(watch.summary.contains(webKitRuleListVersion), watch.summary)
    }

    func testAChangedContentRuleListVersionIsExcusedToo() {
        person.set(Data([1, 2]), forKey: webKitRuleListVersion)
        let watch = watch()
        person.set(Data([3, 4]), forKey: webKitRuleListVersion)
        XCTAssertNil(watch.finish())
    }

    func testOnlyThatOneWebKitKeyIsExcused() throws {
        let watch = watch()
        person.set(Data([1]), forKey: webKitRuleListVersion)
        person.set(Data([1]), forKey: "com.apple.WebPrivacy.ResourceMonitorURLsVersion")
        person.set(true, forKey: "com.apple.WebPrivacy.DefaultContentRuleListVersionX")
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("com.apple.WebPrivacy.ResourceMonitorURLsVersion"), problem)
        XCTAssertTrue(problem.contains("DefaultContentRuleListVersionX"), problem)
        XCTAssertFalse(problem.contains(webKitRuleListVersion + ","), problem)
    }
}
