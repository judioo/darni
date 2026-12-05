import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security NA-01 follow-up (2026-12-05): the shell's own entry points refuse Chromium's AI pages
/// the way they refuse chrome://flags. `RefusedAIPagesTests` has the list and the model rules.
@MainActor
final class RefusedAIPagesShellTests: XCTestCase {
    private typealias Engine = LoadStoredPageTests.PendingEngine
    private let refused = ["chrome://contextual-tasks/", "chrome://glic/", "chrome-untrusted://glic/", "chrome://skills/",
                           "chrome://settings/ai/gemini"]

    private func makeModel() -> (BrowserViewModel, SidebarModel.Tab, Engine) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-refused-ai-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.engineHost.navigationSchemesForTesting = NavigationURLPolicy.EngineSchemes.chromium.union([.dailyWebUI, .creditsWebUI])
        let tab = store.addTab(kind: .today, title: "A", url: URL(string: "https://a.test/")!)
        let engine = Engine(url: tab.url)
        model.engineHost.adopt(engine, for: tab, profileID: model.profileID(for: tab))
        model.selectTab(tab.id)
        return (model, tab, engine)
    }

    func testTheCommandBarRefusesThemAsItRefusesOtherInternalPages() {
        let (model, tab, engine) = makeModel()
        for (index, url) in (refused + ["chrome://flags"]).enumerated() {
            model.commandBarError = nil
            model.routeCommandBar(to: URL(string: url)!, index.isMultiple(of: 2) ? .current : .newTab)
            XCTAssertEqual(model.commandBarError, "That URL scheme is not allowed", url)
            model.commandBarError = nil
            model.navigateCommandBar(to: URL(string: url)!)
            XCTAssertEqual(model.commandBarError, "That URL scheme is not allowed", url)
        }
        XCTAssertEqual(engine.loads, [], "nothing reached the engine")
        XCTAssertEqual(model.store.displayTabs().map(\.id), [tab.id], "no tab was opened")
    }

    func testShellRoutesAndExtensionsManagePagesOpenNothing() {
        let (model, tab, engine) = makeModel()
        for url in refused {
            model.openPageInNewTab(URL(string: url)!, title: "AI")
        }
        XCTAssertEqual(model.store.displayTabs().map(\.id), [tab.id])
        XCTAssertEqual(engine.loads, [])
    }

    func testTheAddressFieldOfAPrivateWindowRefusesThem() {
        let engine = Engine(url: URL(string: "about:blank")!)
        let window = PrivateWindowModel(session: UUID(), parentProfileID: UUID(), engine: engine)
        for url in refused {
            window.addressText = url
            window.submitAddress(schemes: NavigationURLPolicy.EngineSchemes.chromium.union(.dailyWebUI))
            XCTAssertNotNil(window.addressError, url)
        }
        XCTAssertEqual(engine.loads, [])
    }

    func testARestoredTabOnAnAIPageOpensBlank() {
        let (model, _, _) = makeModel()
        for url in refused {
            let saved = model.store.addTab(kind: .today, title: "Kept", url: URL(string: url)!)
            let engine = Engine(url: URL(string: "about:blank")!)
            engine.commit()
            model.engineHost.adopt(engine, for: saved, profileID: model.profileID(for: saved))
            model.loadStoredPageIfNeeded(engine, for: model.store.tab(withID: saved.id)!)
            XCTAssertEqual(engine.loads, [], "\(url): the engine already shows the blank page; nothing else is loaded")
            XCTAssertEqual(model.store.tab(withID: saved.id)?.url.absoluteString, "about:blank", url)
            XCTAssertEqual(model.store.tab(withID: saved.id)?.title, "New Tab", url)
        }
        // Shown by an engine on another page, it loads the blank page, never the AI one.
        let saved = model.store.addTab(kind: .today, title: "Kept", url: URL(string: "chrome://contextual-tasks/")!)
        let engine = Engine(url: URL(string: "https://elsewhere.test/")!)
        engine.commit()
        model.engineHost.adopt(engine, for: saved, profileID: model.profileID(for: saved))
        model.loadStoredPageIfNeeded(engine, for: saved)
        XCTAssertEqual(engine.loads.map(\.absoluteString), ["about:blank"])
    }

    func testAPrivateSessionsExtensionRequestIsDeclined() {
        for kind in [ExtensionTabRequestKind.createTab, .activate] {
            let request = ExtensionTabRequest(id: 1, profileID: 1, tabID: 2, kind: kind, url: "chrome://contextual-tasks/", extensionID: "x")
            guard case .decline = PrivateTabRequestRule.answer(for: request) else { return XCTFail("\(kind) was not declined") }
        }
        let ordinary = ExtensionTabRequest(id: 1, profileID: 1, kind: .createTab, url: "https://example.com/", extensionID: "x")
        XCTAssertEqual(PrivateTabRequestRule.answer(for: ordinary), .openPrivateTab)
    }
}
