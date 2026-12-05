import XCTest
@testable import SidebarModel

/// Security NA-01 follow-up (2026-12-05): Chromium's AI pages are refused wherever they would be
/// opened. With ApiContextualTasksPrivate off, the 159 engine sends chrome://contextual-tasks to
/// Google's AI Mode (https://www.google.com/search?udm=50…), seen on 159.0.8154.59.
final class RefusedAIPagesTests: XCTestCase {
    private let everything = NavigationURLPolicy.EngineSchemes.chromium.union([.dailyWebUI, .creditsWebUI])

    /// The list, from 159.0.8154.59's webui_url_constants.h. A change here is a security change.
    func testTheListOfRefusedHosts() {
        XCTAssertEqual(NavigationURLPolicy.refusedAIWebUIHosts, [
            "contextual-tasks", "contextual-cueing-internals",
            "glic", "glic-fre", "glic-experimental-opt-in",
            "skills",
            "actor-overlay", "actor-internals",
            "compose", "ai-overlay-dialog",
            "lens", "lens-overlay",
            "on-device-internals", "private-ai-internals",
        ])
        XCTAssertEqual(NavigationURLPolicy.refusedAISettingsPaths, ["/ai", "/enhancedAutofill"])
        XCTAssertTrue(NavigationURLPolicy.refusedAIWebUIHosts.isDisjoint(with: NavigationURLPolicy.webUIHosts(for: everything)),
                      "no admitted host is an AI page")
    }

    func testEveryHostIsRefusedUnderBothSchemesWhateverTheEngineAdmits() {
        for host in NavigationURLPolicy.refusedAIWebUIHosts {
            for url in ["chrome://\(host)", "chrome://\(host)/", "chrome://\(host)/toolbar.html?task=1",
                        "chrome-untrusted://\(host)/", "CHROME://\(host.uppercased())/"] {
                let parsed = URL(string: url)!
                XCTAssertTrue(NavigationURLPolicy.isRefusedAIPage(parsed), url)
                XCTAssertFalse(NavigationURLPolicy.allows(parsed, engine: everything), url)
                XCTAssertFalse(NavigationURLPolicy.allowsShellRoute(parsed, engine: everything), url)
            }
        }
    }

    func testAISettingsPagesAreRefusedAndTheRestOfSettingsIsNot() {
        for url in ["chrome://settings/ai", "chrome://settings/ai/", "chrome://settings/ai/gemini", "chrome://settings/ai/gemini/login",
                    "chrome://settings/ai/helpMeWrite", "chrome://settings/ai/aiModeSearch", "chrome://settings/AI",
                    "chrome://settings/enhancedAutofill", "chrome://settings/enhancedAutofill?x=1"] {
            XCTAssertTrue(NavigationURLPolicy.isRefusedAIPage(URL(string: url)!), url)
            XCTAssertFalse(NavigationURLPolicy.allows(URL(string: url)!, engine: everything), url)
        }
        for url in ["chrome://settings", "chrome://settings/privacy", "chrome://settings/aim", "chrome://settings/autofill",
                    "chrome://settings/content/notifications", "chrome://version", "chrome://history/"] {
            XCTAssertFalse(NavigationURLPolicy.isRefusedAIPage(URL(string: url)!), url)
            XCTAssertTrue(NavigationURLPolicy.allows(URL(string: url)!, engine: everything), url)
        }
        // A web page with one of the names is a web page.
        for url in ["https://glic.example/", "https://example.com/contextual-tasks", "https://www.google.com/search?udm=50"] {
            XCTAssertFalse(NavigationURLPolicy.isRefusedAIPage(URL(string: url)!), url)
        }
        for page in BrowserInternalPage.allCases {
            XCTAssertFalse(NavigationURLPolicy.isRefusedAIPage(page.url), "\(page): Darni's own routes are no AI page")
        }
    }

    // MARK: Entry points

    func testTypedInTheAddressOrCommandBar() {
        for typed in ["chrome://contextual-tasks", "chrome://glic", "chrome-untrusted://glic/", "chrome://skills/",
                      "chrome://settings/ai/gemini"] {
            XCTAssertNil(URLEntry.resolve(typed, engine: everything), typed)
            let rows = CommandBarSearch.results(for: typed, in: SidebarStore.sample(), navigationSchemes: everything)
            XCTAssertFalse(rows.contains { $0.destinationURL.map(NavigationURLPolicy.isRefusedAIPage) == true }, "\(typed): \(rows)")
        }
        XCTAssertNil(CommandBarCopiedLink.link(from: "chrome://contextual-tasks/", engine: everything), "nor a copied link")
    }

    func testLinksFromOtherAppsAndDrops() {
        let store = SidebarStore.sample()
        let url = URL(string: "chrome://contextual-tasks/")!
        XCTAssertEqual(ExternalLinkRouting.route(url, destination: .activeSpace, in: store, engine: everything), .rejected)
        XCTAssertEqual(SidebarURLDrop.tabURLs(from: [url, URL(string: "chrome-untrusted://glic/")!], engine: everything), [])
    }

    func testAnExtensionsRequestIsDeclinedWhateverItsKind() {
        let space = UUID()
        for kind in [ExtensionTabRequestKind.createTab, .createWindow, .optionsPage, .activate] {
            for url in ["chrome://contextual-tasks/", "chrome://glic/", "chrome://settings/ai"] {
                let request = ExtensionTabRequest(id: 1, profileID: 1, tabID: 3, kind: kind, url: url, extensionID: "x")
                XCTAssertNotNil(request.refusedPageReason, url)
                for quiet in [false, true] {
                    let placement = ExtensionTabPlacement.resolve(request, currentSpace: space, windowSpace: nil, spaces: [space],
                                                                  quiet: quiet) { _ in true }
                    guard case .decline = placement else { return XCTFail("\(kind) \(url) quiet \(quiet): \(placement)") }
                }
            }
        }
        let ordinary = ExtensionTabRequest(id: 1, profileID: 1, kind: .createTab, url: "https://example.com/", extensionID: "x")
        XCTAssertNil(ordinary.refusedPageReason)
        XCTAssertEqual(ExtensionTabPlacement.resolve(ordinary, currentSpace: space, windowSpace: nil, spaces: [space]) { _ in true },
                       .newTab(space: space))
    }

    // MARK: The engine's own navigations

    func testTheGuardStopsAnAIPageAndItsRedirectToAIMode() {
        var guardian = AIPageGuard()
        let start = Date()
        let aiMode = URL(string: "https://www.google.com/search?udm=50&sourceid=chrome&ccb=1")!
        XCTAssertEqual(guardian.engineReported(URL(string: "https://example.com/"), at: start), .none)
        XCTAssertEqual(guardian.engineReported(aiMode, at: start), .none, "AI Mode opened on its own is a web page")
        XCTAssertEqual(guardian.engineReported(URL(string: "chrome://contextual-tasks/"), at: start), .stopAndBlank)
        XCTAssertEqual(guardian.engineReported(URL(string: "about:blank"), at: start.addingTimeInterval(0.1)), .none)
        XCTAssertEqual(guardian.engineReported(aiMode, at: start.addingTimeInterval(1)), .stopAndBlank, "the engine's redirect")
        XCTAssertEqual(guardian.engineReported(aiMode, at: start.addingTimeInterval(2)), .none, "once")
        XCTAssertEqual(guardian.engineReported(URL(string: "chrome-untrusted://glic/"), at: start.addingTimeInterval(10)), .stopAndBlank)
        XCTAssertEqual(guardian.engineReported(aiMode, at: start.addingTimeInterval(10 + AIPageGuard.redirectWindow)), .none,
                       "too late to be the redirect")
        XCTAssertEqual(guardian.engineReported(nil), .none)
    }

    func testAIModePages() {
        for url in ["https://www.google.com/search?udm=50", "https://www.google.co.uk/search?q=x&udm=50", "https://google.com/search?udm=50"] {
            XCTAssertTrue(AIPageGuard.isAIModePage(URL(string: url)!), url)
        }
        for url in ["https://www.google.com/search?q=x", "http://www.google.com/search?udm=50", "https://evil.example/?udm=50",
                    "https://www.google.com/search?udm=500", "https://notgoogle.com/search?udm=50"] {
            XCTAssertFalse(AIPageGuard.isAIModePage(URL(string: url)!), url)
        }
    }
}
