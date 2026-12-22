import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security (1561011a9), at both engines: one rule
/// (`BoostScopeMatcher.savedScopeRuns`) decides which saved scopes run. The
/// Chromium plan leaves out a scope the engine would refuse the whole plan
/// for, and WebKit's matcher gets the same scopes, so appspot.com no longer
/// matches bob.appspot.com there and "1.5" runs on neither.
final class BoostSavedScopesShellTests: XCTestCase {
    private let good = UUID(), suffix = UUID(), address = UUID()

    override func setUp() {
        super.setUp()
        // The engine's answers: appspot.com is a suffix, example.com one site; "1.5" no answer.
        SiteNames.shared = SiteNames { host in
            switch host {
            case "appspot.com": return #"{"host":"appspot.com","registrable":false,"suffix":true}"#
            case "example.com": return #"{"host":"example.com","registrable":true,"suffix":false}"#
            default: return nil
            }
        }
    }

    override func tearDown() {
        SiteNames.shared = nil
        super.tearDown()
    }

    private func entry(_ id: UUID, _ host: String, order: Int) -> BoostRuntimeEntry {
        BoostRuntimeEntry(packageID: id, order: order, hostScope: [BoostHostRule(host: host, hostMatch: .registrable, schemes: ["http", "https"])],
                          css: "body{color:red}", cssRules: [BoostCSSRule(id: "r\(order)", css: "body{color:red}")],
                          js: "1", scriptUserEnabled: true)
    }

    private var entries: [BoostRuntimeEntry] {
        [entry(good, "example.com", order: 0), entry(suffix, "appspot.com", order: 1), entry(address, "1.5", order: 2)]
    }

    func testTheChromiumPlanLeavesTheBadScopesOutAndKeepsTheOthers() {
        let plan = ChromiumBoostPlan.entries(from: entries)
        XCTAssertEqual(plan.map(\.id), [good.uuidString.lowercased()], "the engine would refuse the whole plan for either")
        XCTAssertEqual(plan.first?.scopes.map(\.host), ["example.com"])
    }

    func testWebKitsMatcherGetsTheSameScopes() {
        let payload = BoostInjectionScriptBuilder.livePlanPayloadJSON(entries: entries)
        XCTAssertTrue(payload.contains(#""host":"example.com""#))
        XCTAssertFalse(payload.contains(#""host":"appspot.com""#), "appspot.com no longer matches bob.appspot.com in WebKit")
        XCTAssertFalse(payload.contains(#""host":"1.5""#))
        let script = BoostInjectionScriptBuilder.scriptSource(js: "1", packageID: suffix, hostScope: entries[1].hostScope)
        XCTAssertTrue(script.contains("var HOST_RULES = [];"), "its script matches no page")
    }
}
