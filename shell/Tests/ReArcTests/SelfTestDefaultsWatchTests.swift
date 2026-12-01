import XCTest
@testable import ReArc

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
        person.removePersistentDomain(forName: personDomain)
        UserDefaults(suiteName: scratchDomain)?.removePersistentDomain(forName: scratchDomain)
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
}
