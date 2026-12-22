import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security's should (c4401b62d). `ReArcTabSetScripts` refuses a whole plan
/// (invalid_argument) for one scope with subdomains that is not a registrable
/// domain, and doesn't say which. The shell used to mark the refused plan
/// applied and never send it again: one bad saved scope early in a launch,
/// before the engine's site names answer, left the tab with no boost and no
/// Automatic Peek script. Now it tries again without the scopes the engine
/// hasn't confirmed, then with Automatic Peek's entry alone, at most three
/// sends; and every tab's plan is rebuilt when the site names arrive.
final class BoostPlanRetryTests: XCTestCase {
    private typealias Entry = ChromiumBoostPlan.Entry

    private func entry(_ id: String, _ host: String, subdomains: Bool) -> Entry {
        Entry(id: id, scopes: [.init(host: host, pathPrefix: "", includeSubdomains: subdomains, schemeMask: 3)],
              runAt: 1, source: "", css: "body{}")
    }

    private let good = "good", bad = "bad", exact = "exact"
    private var peek: Entry {
        Entry(id: AutomaticPeekScript.worldID, scopes: [.init(host: "front.test", pathPrefix: "/", includeSubdomains: false, schemeMask: 3)],
              runAt: 0, source: "peek", css: "")
    }

    /// The engine's own check: a scope with subdomains must be a registrable domain it knows.
    private final class Engine {
        var registrable: Set<String>
        var sends: [[String]] = []
        init(registrable: Set<String>) { self.registrable = registrable }
        func send(_ plan: [ChromiumBoostPlan.Entry]) -> ChromiumBoostPlan.SendResult {
            sends.append(plan.map(\.id))
            let ok = plan.allSatisfy { $0.scopes.allSatisfy { !$0.includeSubdomains || registrable.contains($0.host) } }
            return ok ? .accepted : .refused
        }
    }

    private var keep: Set<String> { [AutomaticPeekScript.worldID] }

    func testOneBadScopeEarlyKeepsPeekAndTheOtherBoostsRunOnceTheNamesArrive() throws {
        let engine = Engine(registrable: ["example.com"])
        let desired = [entry(good, "example.com", subdomains: true), entry(bad, "appspot.com", subdomains: true),
                       entry(exact, "news.test", subdomains: false), peek]
        // Early in a launch: no site names, so nothing with subdomains is confirmed.
        var settled = ChromiumBoostPlan.Settled()
        let early = ChromiumBoostPlan.send(ChromiumBoostPlan.tries(for: desired, keep: keep, confirmed: { _ in false }), engine.send)
        let taken = try XCTUnwrap(early.plan, "a smaller plan gets in")
        XCTAssertEqual(taken.map(\.id), [exact, AutomaticPeekScript.worldID], "Automatic Peek and the exact boost run")
        XCTAssertEqual(early.sent, 2)
        settled.settle(desired)
        XCTAssertFalse(settled.needsSubmit(desired), "not sent again on every sync")

        // The names arrive: the plan is tried again, and only the bad scope stays out.
        settled.forget()
        XCTAssertTrue(settled.needsSubmit(desired))
        let names = ChromiumBoostPlan.send(ChromiumBoostPlan.tries(for: desired, keep: keep, confirmed: { $0 == "example.com" }), engine.send)
        XCTAssertEqual(names.plan?.map(\.id), [good, exact, AutomaticPeekScript.worldID], "the other boosts run, without the bad scope")
    }

    func testAPlanTheEngineAlwaysRefusesStopsRetrying() {
        let engine = Engine(registrable: [])
        // Even Automatic Peek's entry is refused (a bad engine): three sends at most, then stop.
        engine.registrable = []
        var broken = peek
        broken.scopes[0].includeSubdomains = true
        let desired = [entry(good, "example.com", subdomains: true), entry(bad, "appspot.com", subdomains: true), broken]
        let result = ChromiumBoostPlan.send(ChromiumBoostPlan.tries(for: desired, keep: keep, confirmed: { _ in false }), engine.send)
        XCTAssertNil(result.plan)
        XCTAssertLessThanOrEqual(result.sent, 3)
        XCTAssertEqual(Set(engine.sends.map { $0.joined(separator: ",") }).count, engine.sends.count, "no plan sent twice")
        var settled = ChromiumBoostPlan.Settled()
        settled.settle(desired)
        XCTAssertFalse(settled.needsSubmit(desired), "given up until the plan changes or the names arrive")
        XCTAssertTrue(settled.needsSubmit(Array(desired.dropFirst())))
    }

    func testAFailureThatIsNotTheContentIsNotRetriedWithSmallerPlans() {
        var sends = 0
        let desired = [entry(good, "example.com", subdomains: true), peek]
        let result = ChromiumBoostPlan.send(ChromiumBoostPlan.tries(for: desired, keep: keep, confirmed: { _ in false })) { _ in
            sends += 1
            return .failed
        }
        XCTAssertNil(result.plan)
        XCTAssertEqual(sends, 1)
    }

    /// Consistency (5f26d079f): the engine's "one site" answer is read one way
    /// everywhere (`BoostScopeMatcher.engineNamesOneSite`), whatever the case
    /// of the host it is asked about.
    func testTheEnginesAnswerIsReadWhateverTheCase() {
        let names = SiteNames { host in
            switch host {
            case "example.com": return #"{"host":"example.com","registrable":true,"suffix":false}"#
            case "appspot.com": return #"{"host":"appspot.com","registrable":false,"suffix":true}"#
            default: return nil
            }
        }
        XCTAssertTrue(ChromiumBoostPlan.confirmedByEngine("example.com", names: names))
        XCTAssertTrue(ChromiumBoostPlan.confirmedByEngine("Example.COM", names: names), "an upper-case host is the same host")
        XCTAssertFalse(ChromiumBoostPlan.confirmedByEngine("appspot.com", names: names))
        XCTAssertFalse(ChromiumBoostPlan.confirmedByEngine("unknown.test", names: names), "no answer is no confirmation")
        XCTAssertFalse(ChromiumBoostPlan.confirmedByEngine("example.com", names: nil))
    }

    // MARK: The model tells every tab's engine

    @MainActor
    func testTheSiteNamesArrivingRebuildsEveryTabsPlan() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darni-plan-retry-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let tab = store.addTab(kind: .today, title: "a", url: URL(string: "https://a.test/")!)
        let engine = PlanEngine(url: tab.url)
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        engine.calls = []
        model.siteNamesArrived()
        XCTAssertEqual(engine.calls, ["namesArrived", "install"], "told first, then the plan rebuilt with the names")
    }
}

/// A tab engine that records the boost calls.
final class PlanEngine: WebEngine {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = false
    var loadProgress = 1.0
    var isCrashed = false
    var canGoBack = false
    var canGoForward = false
    var securityState = WebSecurityState.secure
    var faviconData: Data?
    var pageColor: PageColor?
    var mediaState = WebMediaState.silent
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
    var linkPeekHandler: ((URL) -> Void)?
    var automaticPeekSourceURL: URL?
    var zoomFactor = 1.0
    let pagePrompts = PagePromptCenter()
    var calls: [String] = []

    init(url: URL) { currentURL = url }

    func load(_ url: URL) { currentURL = url }
    func reload(ignoringCache: Bool) {}
    func stopLoading() {}
    func goBack() {}
    func goForward() {}
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) {}
    func setZoomFactor(_ factor: Double) {}
    func makeView() -> AnyView { AnyView(EmptyView()) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) { calls.append("install") }
    func refreshBoostsOnPage() {}
    func boostSiteNamesArrived() { calls.append("namesArrived") }
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}
