import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Return acts on exactly what was typed (owner's report, 2026-12-13): the
/// shell's side of `CommandBarSearchFirstTests`. The field holds the typed
/// text and nothing else, the first row is the highlighted one, and Return
/// opens it; a row below is taken only when the person moves to it. No
/// window is shown and no page is loaded: every engine here is a stand-in
/// that records what it was asked to load.
@MainActor
final class CommandBarSearchFirstShellTests: XCTestCase {
    private typealias Engine = LoadStoredPageTests.PendingEngine

    private struct Made {
        var model: BrowserViewModel
        var shown: SidebarModel.Tab
        var elsewhere: SidebarModel.Tab
        var imara: Space.ID
        /// Every engine the model made, in the order it made them.
        var engines: () -> [Engine]
        /// What they had been asked to load before the test began (the tab on screen's own page).
        var loadedAtStart: [URL]
    }

    /// The owner's sidebar: a tab on screen, a tab on Instagram in another
    /// space ("Imara"), and Instagram visited often.
    private func make() -> Made {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-search-first-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        var engines: [Engine] = []
        model.engineHost.makeEngineForTesting = { _, _, _, _ in
            let engine = Engine(url: URL(string: "about:blank")!)
            engines.append(engine)
            return engine
        }
        let services = WebKitCommandBarServices(defaults: UserDefaults(suiteName: "darni-search-first-\(UUID())")!)
        model.commandBarServices = services
        // Nobody is asked for suggestions: nothing typed here leaves the process.
        model.searchSuggestionsHeld = true
        // The tabs come after the stand-in engines are in place: none of them gets a real one.
        let imara = store.addSpace(name: "Imara", profileID: store.activeProfileID)
        let elsewhere = store.addTab(kind: .pinned, title: "SANNE Official", url: URL(string: "https://www.instagram.com/sanne.official/")!, in: imara.id)
        let shown = store.addTab(kind: .today, title: "Notes", url: URL(string: "https://notes.example/page")!)
        model.selectTab(shown.id)
        for _ in 0 ..< 5 {
            model.visitHistory.recordVisit(url: URL(string: "https://www.instagram.com/")!, title: "(9+) Instagram",
                                           at: Date().addingTimeInterval(-3600), profileID: store.activeProfileID)
        }
        model.loadSelectedIfNeeded()
        return Made(model: model, shown: shown, elsewhere: elsewhere, imara: imara.id, engines: { engines },
                    loadedAtStart: engines.flatMap(\.loads))
    }

    /// Every page asked for, engine by engine in the order the engines were made.
    private func loads(_ made: Made) -> [URL] { made.engines().flatMap(\.loads) }

    // MARK: ⌘T

    func testTypedWordsAreSearchedOnReturn() throws {
        let made = make()
        let model = made.model
        model.newTab()
        model.commandBarText = "inst"

        XCTAssertEqual(model.commandBarCompletion, "instagram.com", "the text is the start of a visited site")
        XCTAssertEqual(model.commandBarText, "inst", "and the field still holds only what was typed")
        XCTAssertEqual(model.commandBarHighlightedIndex, 0)
        let rows = model.commandBarResults
        let first = try XCTUnwrap(rows.first)
        XCTAssertEqual(first.kind, .search, "the selected row is the search")
        XCTAssertEqual(first.title, "Search \(model.searchProvider.name) for “inst”")
        XCTAssertGreaterThan(try XCTUnwrap(rows.firstIndex { $0.tabID == made.elsewhere.id }), 0, "the tab in Imara is below it")

        model.submitCommandBar()
        XCTAssertFalse(model.isCommandBarPresented)
        let search = try XCTUnwrap(model.searchProvider.searchURL(for: "inst"))
        XCTAssertEqual(model.store.selectedTab?.url, search, "Return searched for \"inst\"")
        XCTAssertEqual(loads(made), made.loadedAtStart + [search], "one page asked for: the search. Not instagram.com")
        XCTAssertEqual(model.store.activeSpaceID, model.store.spaces.first { $0.name == "Main" }?.id, "and no jump to the other space")
        XCTAssertNotEqual(model.store.selectedTabID, made.elsewhere.id)
    }

    func testATypedAddressIsOpenedOnReturn() throws {
        for (typed, opens) in [("instagram.com", "https://instagram.com"), ("localhost:3000", "http://localhost:3000"),
                               ("192.168.1.10:8080/admin", "http://192.168.1.10:8080/admin"),
                               ("https://www.instagram.com/sanne.official/", "https://www.instagram.com/sanne.official/")] {
            let made = make()
            let model = made.model
            model.newTab()
            model.commandBarText = typed
            XCTAssertEqual(model.commandBarResults.first?.kind, .openURL, typed)
            XCTAssertEqual(model.commandBarResults.first?.destinationURL?.absoluteString, opens, typed)
            model.submitCommandBar()
            XCTAssertEqual(model.store.selectedTab?.url.absoluteString, opens, "\(typed): Return opened it")
            XCTAssertEqual(loads(made).map(\.absoluteString), made.loadedAtStart.map(\.absoluteString) + [opens], typed)
            XCTAssertNotEqual(model.store.selectedTabID, made.elsewhere.id, "\(typed): a new tab, not the one already on that page")
        }
    }

    func testARowBelowIsTakenOnlyWhenThePersonMovesToIt() throws {
        let made = make()
        let model = made.model
        model.newTab()
        model.commandBarText = "inst"
        let index = try XCTUnwrap(model.commandBarResults.firstIndex { $0.tabID == made.elsewhere.id })
        model.moveCommandBarHighlight(by: index)
        XCTAssertEqual(model.commandBarHighlightedIndex, index)
        model.submitCommandBar()
        XCTAssertEqual(model.store.selectedTabID, made.elsewhere.id, "Switch to Tab, as before")
        XCTAssertEqual(model.store.activeSpaceID, made.imara)
        XCTAssertFalse(loads(made).contains { $0.host() == model.searchProvider.searchURL(for: "inst")?.host() }, "no search was made")
    }

    func testTheSiteTheTextBeginsIsARowAndTabPutsItInTheField() throws {
        let made = make()
        let model = made.model
        // No tab on the site: it gets a row of its own.
        model.deleteTab(made.elsewhere.id)
        model.newTab()
        model.commandBarText = "inst"
        let rows = model.commandBarResults
        XCTAssertEqual(rows.first?.kind, .search)
        XCTAssertEqual(rows.dropFirst().first?.id, CommandBarSearch.completionID("instagram.com"), "instagram.com is one ↓ away")
        XCTAssertEqual(model.commandBarTabCompletionRowID, rows.dropFirst().first?.id, "its row has the Tab keycap")

        XCTAssertTrue(model.performCommandBarKey(.tab))
        XCTAssertEqual(model.commandBarText, "instagram.com", "Tab put it in the field, as if typed")
        XCTAssertEqual(model.commandBarResults.first?.kind, .openURL)
        XCTAssertNil(model.commandBarTabCompletionRowID)
        model.submitCommandBar()
        XCTAssertEqual(model.store.selectedTab?.url.absoluteString, "https://instagram.com")
    }

    func testAnEmptyBarStillListsRecentTabsAndReturnPicksTheFirst() throws {
        let made = make()
        let model = made.model
        model.newTab()
        let rows = model.commandBarResults
        XCTAssertEqual(rows, CommandBarSearch.recentTabResults(in: model.store), "nothing typed: the recent tabs, as before")
        XCTAssertEqual(rows.map(\.kind), [.openTab])
        XCTAssertEqual(rows.first?.tabID, made.elsewhere.id)
        XCTAssertNil(model.commandBarCompletion)
        XCTAssertNil(model.commandBarTabCompletionRowID)
    }

    // MARK: ⌘L

    func testAnUntouchedAddressReloadsNothingAndTypedTextLeads() throws {
        let made = make()
        let model = made.model
        let before = loads(made)
        XCTAssertEqual(before, [made.shown.url], "the tab's own page, once")
        model.focusLocation()
        XCTAssertEqual(model.commandBarText, made.shown.url.absoluteString)
        XCTAssertEqual(model.commandBarResults.first?.tabID, made.shown.id, "untouched: the tab on screen")
        model.submitCommandBar()
        XCTAssertEqual(model.store.selectedTabID, made.shown.id)
        XCTAssertEqual(loads(made), before, "nothing was loaded again")

        // Typed over: the words are searched for, in that tab.
        model.focusLocation()
        model.commandBarText = "inst"
        XCTAssertEqual(model.commandBarResults.first?.kind, .search)
        XCTAssertEqual(model.commandBarText, "inst")
        model.submitCommandBar()
        let search = try XCTUnwrap(model.searchProvider.searchURL(for: "inst"))
        XCTAssertEqual(model.store.selectedTabID, made.shown.id, "⌘L's search opens in the tab")
        XCTAssertEqual(model.store.selectedTab?.url, search)
        XCTAssertEqual(loads(made), before + [search], "one more page asked for: the search")
    }

    // MARK: The engine's answer

    func testAnEngineAnswerThatCompletesTheTextIsNotTaken() throws {
        let made = make()
        let model = made.model
        model.newTab()
        model.commandBarText = "inst"
        // An engine that answered with the site "inst" begins: the row and Return stay the search.
        model.commandBarLive = CommandBarLiveResults(query: "inst", classification: .url(URL(string: "https://www.instagram.com/")!))
        XCTAssertEqual(model.commandBarResults.first?.kind, .search)
        model.submitCommandBar()
        XCTAssertEqual(model.store.selectedTab?.url, model.searchProvider.searchURL(for: "inst"))
    }

    // MARK: A private window

    func testAPrivateWindowsAddressFieldFollowsTheSameRule() throws {
        let provider = SearchProvider.google
        for (typed, opens) in [("inst", provider.searchURL(for: "inst")!.absoluteString), ("instagram.com", "https://instagram.com"),
                               ("localhost:3000", "http://localhost:3000"), ("red pandas", provider.searchURL(for: "red pandas")!.absoluteString)] {
            let engine = Engine(url: URL(string: "about:blank")!)
            let window = PrivateWindowModel(session: UUID(), parentProfileID: UUID(), engine: engine)
            window.addressText = typed
            window.submitAddress(schemes: .chromium, provider: provider)
            XCTAssertNil(window.addressError, typed)
            XCTAssertEqual(engine.loads.map(\.absoluteString), [opens], "\(typed): exactly what was typed")
            XCTAssertEqual(window.addressText, typed, "the field holds what was typed")
        }
    }

    /// A private window has one address field and no rows: nothing typed
    /// there meets the profile's tabs or history, and nothing completes it.
    func testAPrivateWindowShowsNoRowsFromTheProfileAndCompletesNothing() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ReArc/Private")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in ["DomainCompletion", "CommandBarSearch", "commandBarResults", "visitHistory("] {
                XCTAssertFalse(text.contains(name), "\(file.lastPathComponent) uses \(name)")
            }
        }
    }
}
