import JavaScriptCore
import XCTest
@testable import ReArc

/// The self-test's pages for what a closed tab leaves running
/// (`SelfTestClosedTabFixture`): what the loopback fixture server answers for
/// them, and what their scripts do, run here with no browser. The step itself
/// (`ChromiumSelfTest.closedTabChecks`) needs the screen and the engine.
final class SelfTestClosedTabFixtureTests: XCTestCase {
    private typealias Fixture = SelfTestClosedTabFixture

    func testTheServerAnswersThePagesAndTheWorkersScript() throws {
        let plain = try XCTUnwrap(Fixture.response(forPath: Fixture.plainPath))
        XCTAssertEqual(plain.type, "text/html; charset=utf-8")
        XCTAssertTrue(String(decoding: plain.body, as: UTF8.self).contains("<title>\(Fixture.plainTitle)</title>"))
        XCTAssertFalse(String(decoding: plain.body, as: UTF8.self).contains("serviceWorker"), "the plain page has no worker")

        let worker = try XCTUnwrap(Fixture.response(forPath: Fixture.workerPath))
        XCTAssertEqual(worker.type, "text/html; charset=utf-8")
        let page = String(decoding: worker.body, as: UTF8.self)
        XCTAssertTrue(page.contains("<title>\(Fixture.workerPendingTitle)</title>"), "not ready until the worker has answered")
        XCTAssertTrue(page.contains("register('\(Fixture.workerScriptPath)')"))

        // A browser refuses a worker's script that is not served as JavaScript.
        let script = try XCTUnwrap(Fixture.response(forPath: Fixture.workerScriptPath))
        XCTAssertTrue(script.type.hasPrefix("text/javascript"))
        XCTAssertEqual(String(decoding: script.body, as: UTF8.self), Fixture.workerScript)

        XCTAssertNil(Fixture.response(forPath: "/closed-tab"))
        XCTAssertNil(Fixture.response(forPath: "/search"), "other paths are the server's own")
    }

    /// The worker's scope is its script's folder: the worker page is in it, and a page of the
    /// host at another path (the step's second tab of the site) is not.
    func testTheWorkersScopeHoldsItsPageOnly() {
        let scope = (Fixture.workerScriptPath as NSString).deletingLastPathComponent + "/"
        XCTAssertEqual(scope, "/closed-tab/")
        XCTAssertTrue(Fixture.workerPath.hasPrefix(scope))
        XCTAssertFalse("/search".hasPrefix(scope))
    }

    func testEachPageHasAHostOfItsOwnOnTheFixtureServersPort() throws {
        let base = "http://127.0.0.1:49152"
        XCTAssertEqual(Fixture.url(base: base, host: Fixture.plainHost, path: Fixture.plainPath)?.absoluteString,
                       "http://closed-tab-plain.localhost:49152/closed-tab/plain")
        XCTAssertEqual(Fixture.url(base: base, host: Fixture.workerHost, path: Fixture.workerPath)?.absoluteString,
                       "http://closed-tab-worker.localhost:49152/closed-tab/worker")
        XCTAssertEqual(Fixture.url(base: base, host: Fixture.workerHost, path: "/search")?.absoluteString,
                       "http://closed-tab-worker.localhost:49152/search")
        XCTAssertNil(Fixture.url(base: "", host: Fixture.plainHost, path: Fixture.plainPath))
        // Names under .localhost: the engine answers them with the loopback address and asks no resolver.
        for host in [Fixture.plainHost, Fixture.workerHost] {
            XCTAssertTrue(host.hasSuffix(".localhost"), host)
            XCTAssertEqual(host.split(separator: ".").count, 2, "\(host) is a site of its own, one label under localhost")
        }
        XCTAssertNotEqual(Fixture.plainHost, Fixture.workerHost)
    }

    /// The self-test fails every name but the loopback ones ("EXCLUDE localhost" is that one name
    /// only), so each of the two hosts has a rule of its own, before the rule for every other
    /// name: Chromium takes the first that matches. The product never gets these switches.
    func testTheSelfTestAnswersTheTwoHostsFromLoopback() throws {
        XCTAssertEqual(Fixture.resolverRules, "MAP closed-tab-plain.localhost 127.0.0.1, MAP closed-tab-worker.localhost 127.0.0.1")
        let arguments = ChromiumLaunchArguments.selfTestArguments(["ReArc", "--user-data-dir=/tmp/x"])
        let rules = try XCTUnwrap(arguments.first { $0.hasPrefix("--host-resolver-rules=") })
        let entries = rules.dropFirst("--host-resolver-rules=".count).components(separatedBy: ", ")
        let everyOtherName = try XCTUnwrap(entries.firstIndex(of: "MAP * ~NOTFOUND"))
        for host in [Fixture.plainHost, Fixture.workerHost] {
            let own = try XCTUnwrap(entries.firstIndex(of: "MAP \(host) 127.0.0.1"), "no rule for \(host)")
            XCTAssertLessThan(own, everyOtherName, "\(host) would not resolve")
        }
        XCTAssertFalse(ChromiumLaunchArguments.selfTestNoOutsideNetworkSwitches.contains { $0.contains("EXCLUDE *") },
                       "no rule lets a name through to a resolver")
    }

    /// The worker answers "ping" with "pong" to the page that sent it, takes over at once, and has no fetch handler.
    func testTheWorkerAnswersAPing() throws {
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail("the worker's script threw: \(String(describing: error))") }
        context.evaluateScript("""
        var handlers = {}, sent = [], skipped = 0;
        var self = {
          addEventListener: (name, handler) => { handlers[name] = handler; },
          skipWaiting: () => { skipped += 1; },
          clients: { claim: () => 'claimed' },
        };
        """)
        context.evaluateScript(Fixture.workerScript)
        XCTAssertEqual(context.evaluateScript("Object.keys(handlers).sort().join()")?.toString(), "activate,install,message")
        context.evaluateScript("handlers.install({})")
        XCTAssertEqual(context.evaluateScript("skipped")?.toInt32(), 1)
        XCTAssertEqual(context.evaluateScript("var waited; handlers.activate({ waitUntil: value => { waited = value; } }); waited")?.toString(), "claimed")
        context.evaluateScript("""
        handlers.message({ data: 'ping', source: { postMessage: message => sent.push(message) } });
        handlers.message({ data: 'other', source: { postMessage: message => sent.push(message) } });
        """)
        XCTAssertEqual(context.evaluateScript("sent.join()")?.toString(), "pong")
    }

    /// The page's own script against a stand-in for the browser: ready only once the worker has
    /// answered, and a failure is in the title, where the self-test reads it.
    func testThePageIsReadyOnceTheWorkerHasAnswered() throws {
        let page = Fixture.workerHTML
        let start = try XCTUnwrap(page.range(of: "<script>")), end = try XCTUnwrap(page.range(of: "</script>"))
        let script = String(page[start.upperBound ..< end.lowerBound])

        func title(register: String, answers: Bool) throws -> String {
            let context = try XCTUnwrap(JSContext())
            context.exceptionHandler = { _, error in XCTFail("the page's script threw: \(String(describing: error))") }
            context.evaluateScript("""
            var document = { title: '\(Fixture.workerPendingTitle)' }, listeners = [], registered = [], timers = [];
            var setTimeout = (work, delay) => { timers.push(work); };
            var navigator = { serviceWorker: {
              register: path => { registered.push(path); return \(register); },
              ready: Promise.resolve({ active: { postMessage: message => {
                if (\(answers) && message === 'ping') listeners.forEach(listener => listener({ data: 'pong' }));
              } } }),
              addEventListener: (name, listener) => { if (name === 'message') listeners.push(listener); },
            } };
            """)
            context.evaluateScript(script)
            XCTAssertEqual(context.evaluateScript("registered.join()")?.toString(), Fixture.workerScriptPath)
            if !answers {
                XCTAssertEqual(context.evaluateScript("document.title")?.toString(), Fixture.workerPendingTitle, "still waiting for the answer")
                context.evaluateScript("timers.forEach(work => work())")
            }
            return try XCTUnwrap(context.evaluateScript("document.title")?.toString())
        }

        XCTAssertEqual(try title(register: "Promise.resolve({})", answers: true), Fixture.workerTitle)
        XCTAssertTrue(try title(register: "Promise.reject(new Error('refused'))", answers: true).hasPrefix("\(Fixture.workerFailedPrefix): "))
        XCTAssertEqual(try title(register: "Promise.resolve({})", answers: false), "\(Fixture.workerFailedPrefix): Error: the worker did not answer")
    }
}
