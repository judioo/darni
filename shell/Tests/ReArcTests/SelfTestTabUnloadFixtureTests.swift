import JavaScriptCore
import XCTest
@testable import ReArc

/// The self-test's page for the automatic unload of a page the engine will
/// not discard (`SelfTestTabUnloadFixture`): what the fixture server answers
/// for it and what its script does, run here with no browser. The step
/// itself (`ChromiumSelfTest.autoUnloadChecks`) needs the screen and the engine.
final class SelfTestTabUnloadFixtureTests: XCTestCase {
    private typealias Fixture = SelfTestTabUnloadFixture

    func testTheServerAnswersThePage() throws {
        let page = try XCTUnwrap(Fixture.response(forPath: Fixture.appPath))
        XCTAssertEqual(page.type, "text/html; charset=utf-8")
        let html = String(decoding: page.body, as: UTF8.self)
        XCTAssertTrue(html.contains("<title>\(Fixture.startingTitle)</title>"), "not ready until its memory is written")
        XCTAssertTrue(html.contains(Fixture.appScript))
        XCTAssertNil(Fixture.response(forPath: "/tab-unload"))
        XCTAssertNil(Fixture.response(forPath: SelfTestClosedTabFixture.plainPath), "the closed-tab step's page is its own fixture's")
        XCTAssertNil(SelfTestClosedTabFixture.response(forPath: Fixture.appPath))
    }

    /// A site of its own (its renderer ends with it), under a name the self-test already answers from loopback.
    func testThePageIsOnTheClosedTabStepsPlainHost() throws {
        XCTAssertEqual(Fixture.url(base: "http://127.0.0.1:49152")?.absoluteString, "http://closed-tab-plain.localhost:49152/tab-unload/app")
        XCTAssertNil(Fixture.url(base: ""))
        let arguments = ChromiumLaunchArguments.selfTestArguments(["ReArc", "--user-data-dir=/tmp/x"])
        let rules = try XCTUnwrap(arguments.first { $0.hasPrefix("--host-resolver-rules=") })
        XCTAssertTrue(rules.contains("MAP \(Fixture.host) 127.0.0.1"))
    }

    /// The script against a stand-in for the browser: a handler for leaving the page (what
    /// makes the engine refuse the discard), nothing that asks "Leave site?", and the
    /// memory it says it holds, written through.
    func testThePageHasAHandlerForLeavingAndHoldsItsMemory() throws {
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail("the page's script threw: \(String(describing: error))") }
        context.evaluateScript("""
        var window = this, listened = [];
        var document = { title: '\(Fixture.startingTitle)' };
        window.addEventListener = (name, handler) => { listened.push(name + ':' + typeof handler); };
        """)
        context.evaluateScript(Fixture.appScript)
        XCTAssertEqual(context.evaluateScript("listened.join()")?.toString(), "pagehide:function")
        XCTAssertEqual(context.evaluateScript("document.title")?.toString(), Fixture.readyTitle)
        XCTAssertEqual(context.evaluateScript("held.length")?.toInt32(), Int32(Fixture.blockCount))
        XCTAssertEqual(context.evaluateScript("held.reduce((sum, block) => sum + block.length, 0)")?.toDouble(), Double(Fixture.heldBytes))
        XCTAssertEqual(Fixture.heldBytes, 96 * 1024 * 1024)
        // Written through: a byte of every kilobyte, and the blocks differ.
        XCTAssertEqual(context.evaluateScript("held[1][1024 * 7]")?.toInt32(), 38)
        XCTAssertEqual(context.evaluateScript("held[2][1024 * 7]")?.toInt32(), 69)
        XCTAssertFalse(Fixture.appScript.contains("beforeunload"), "nothing unsaved: the page agrees to close")
    }
}
