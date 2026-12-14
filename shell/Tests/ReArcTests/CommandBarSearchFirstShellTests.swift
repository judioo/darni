import AppKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Stands in for the network a suggest request would use: it records the
/// address asked for and answers nothing.
private final class RecordingSuggestFetcher: SuggestFetching {
    private final class Fetch: SuggestFetch { func cancel() {} }
    var urls: [URL] = []
    func fetch(_ url: URL, completion: @escaping (SuggestAnswer?) -> Void) -> SuggestFetch {
        urls.append(url)
        return Fetch()
    }
}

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
    /// With `fetcher`, the profile's "Search suggestions" switch is on and suggest requests go to it.
    private func make(suggestionsTo fetcher: RecordingSuggestFetcher? = nil) -> Made {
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
        let defaults = UserDefaults(suiteName: "darni-search-first-\(UUID())")!
        model.externalLinkDefaults = defaults
        if let fetcher {
            // As shipped: the shell's own address rules, and suggestions asked of the stand-in.
            model.engineHost.navigationSchemesForTesting = NavigationURLPolicy.EngineSchemes.chromium.union([.dailyWebUI, .creditsWebUI])
            model.commandBarServices = WebKitCommandBarServices(defaults: defaults, fetcher: fetcher, debounce: 0)
            model.searchSuggestionsPreference = SearchSuggestionsPreference()
            model.setAsksForSearchSuggestions(true, in: store.activeProfileID)
        } else {
            model.commandBarServices = WebKitCommandBarServices(defaults: defaults)
            // Nobody is asked for suggestions: nothing typed here leaves the process.
            model.searchSuggestionsHeld = true
        }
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

    // MARK: An address Darni does not open (security CB-01)

    /// Addresses with a scheme Darni refuses. They can carry a local path, a
    /// user name or a page's content, so they are never searched for unless
    /// the person picks the search.
    ///
    /// And every row of the one table the Mac refuses (`SchemeRuleParity`,
    /// security's ruling on CB-02): the contact and app links
    /// (`facetime:`, `skype:12345`, `magnet:`), an app's own scheme
    /// (`someapp:x`), and known schemes typed with a space in them.
    private let refused = [
        "chrome://flags",
        "javascript:alert(document.cookie)",
        "view-source:javascript:alert(1)",
        "about:config",
        "mailto:someone@example.com",
        "ftp://files.example/Users/someone/Documents/contract.pdf",
        "smb://nas/Users/someone/Documents",
    ] + SchemeRuleParity.refused(\.mac)

    func testTheTablesRefusedRowsAreAmongTheRefused() {
        XCTAssertGreaterThanOrEqual(SchemeRuleParity.refused(\.mac).count, 20)
        for typed in ["facetime:+15550100", "skype:12345", "tel:5551234", "someapp:x", "magnet:?xt=urn:btih:c12fe1c06bba254a9dc9f519b335aa7c1367a88a",
                      "mailto:someone@example.com?subject=Contract draft", "javascript:alert(document.cookie) // test",
                      "java\tscript:alert(1)", "mailto:a@b.c\n?subject=x", "user:secret@host"] {
            XCTAssertTrue(refused.contains(typed), typed)
        }
    }

    /// The table's other rows, on the shell: an address is opened by
    /// Return, once, and words are searched for, once. An address is never
    /// sent for suggestions; nor is anything else the rule calls a scheme.
    func testTheTablesOtherRowsOpenOrSearchOnce() throws {
        for row in SchemeRuleParity.cases {
            let fetcher = RecordingSuggestFetcher()
            let made = make(suggestionsTo: fetcher)
            let model = made.model
            model.newTab()
            model.commandBarText = row.typed
            model.commandBarAfterCommit.flush()
            let first = model.commandBarResults.first
            let trimmed = row.typed.trimmingCharacters(in: .whitespacesAndNewlines)
            switch row.mac {
            case .address(let address):
                XCTAssertEqual(first?.kind, .openURL, row.typed)
                XCTAssertTrue(fetcher.urls.isEmpty, "\(row.typed): an address was sent for suggestions: \(fetcher.urls)")
                model.submitCommandBar()
                XCTAssertEqual(loads(made).map(\.absoluteString), made.loadedAtStart.map(\.absoluteString) + [address], "\(row.typed): its address, once")
            case .search:
                let search = try XCTUnwrap(model.searchProvider.searchURL(for: trimmed))
                XCTAssertEqual(first?.kind, .search, row.typed)
                XCTAssertEqual(first?.destinationURL, search, row.typed)
                model.submitCommandBar()
                XCTAssertEqual(loads(made), made.loadedAtStart + [search], "\(row.typed): its search, once")
            case .refused:
                XCTAssertEqual(first?.kind, .refused, row.typed)
                XCTAssertTrue(fetcher.urls.isEmpty, "\(row.typed): a refused address was sent for suggestions: \(fetcher.urls)")
            case .nothing:
                XCTAssertNil(first.flatMap { [.openURL, .search, .refused].contains($0.kind) ? $0 : nil }, row.typed)
                XCTAssertTrue(fetcher.urls.isEmpty, row.typed)
            }
            if row.scheme != nil { XCTAssertTrue(fetcher.urls.isEmpty, "\(row.typed) has a scheme and was sent: \(fetcher.urls)") }
        }
    }

    func testReturnOnARefusedAddressOpensNothingAndAsksNobody() throws {
        let fetcher = RecordingSuggestFetcher()
        let made = make(suggestionsTo: fetcher)
        let model = made.model
        let tabs = model.store.displayTabs().map(\.id)

        // The stand-in does record a request: typed words are asked for suggestions.
        model.newTab()
        model.commandBarText = "red pandas"
        model.commandBarAfterCommit.flush()
        XCTAssertEqual(fetcher.urls.map(\.absoluteString), ["https://duckduckgo.com/ac/?q=red%20pandas&type=list"])
        model.dismissCommandBar()
        fetcher.urls = []

        for typed in refused {
            for route in CommandBarRoute.allCases {
                model.newTab()
                model.commandBarText = typed
                model.commandBarAfterCommit.flush()
                XCTAssertEqual(model.commandBarHighlightedIndex, 0)
                let first = try XCTUnwrap(model.commandBarResults.first, typed)
                XCTAssertEqual(first.kind, .refused, "\(typed): the selected row is not a search")
                XCTAssertNil(first.destinationURL, typed)

                model.submitCommandBar(route: route)

                XCTAssertEqual(loads(made), made.loadedAtStart, "\(typed) \(route): no page was asked for")
                XCTAssertEqual(model.store.displayTabs().map(\.id), tabs, "\(typed) \(route): no tab was opened")
                XCTAssertEqual(model.store.selectedTabID, made.shown.id, typed)
                XCTAssertTrue(model.store.littleArcWindows.isEmpty, "\(typed) \(route): no Little Darni window")
                XCTAssertNil(model.peekSession, typed)
                XCTAssertTrue(fetcher.urls.isEmpty, "\(typed) \(route): the text was sent for suggestions: \(fetcher.urls)")
                XCTAssertTrue(model.isCommandBarPresented, "\(typed): the bar stays, for the text to be changed")
                XCTAssertEqual(model.commandBarText, typed)
                model.dismissCommandBar()
            }
        }
    }

    func testPickingTheSearchUnderARefusedAddressDoesSearch() throws {
        for typed in refused {
            let made = make(suggestionsTo: RecordingSuggestFetcher())
            let model = made.model
            model.newTab()
            model.commandBarText = typed
            let rows = model.commandBarResults
            XCTAssertEqual(rows.prefix(2).map(\.kind), [.refused, .search], typed)
            let search = try XCTUnwrap(model.searchProvider.searchURL(for: typed))
            XCTAssertEqual(rows[1].destinationURL, search)
            XCTAssertEqual(rows[1].title, "Search \(model.searchProvider.name) for “\(typed)”")

            // ↓ is the person's choice; Return then searches.
            model.moveCommandBarHighlight(by: 1)
            XCTAssertEqual(model.commandBarHighlightedIndex, 1)
            model.submitCommandBar()
            XCTAssertFalse(model.isCommandBarPresented)
            XCTAssertEqual(loads(made), made.loadedAtStart + [search], "\(typed): the search, because it was picked")
            XCTAssertEqual(model.store.selectedTab?.url, search)
        }
    }

    /// The same schemes where Darni does open the address: Return opens it
    /// in the tab, as it always did, and it is not sent anywhere else. So is
    /// a path on this Mac.
    func testAnAddressDarniOpensIsOpenedAndNeverSearchedFor() throws {
        let cases = [
            ("file:///Users/someone/Documents/contract.pdf", "file:///Users/someone/Documents/contract.pdf"),
            ("/Users/someone/Documents/contract.pdf", "file:///Users/someone/Documents/contract.pdf"),
            ("data:text/html,private-note", "data:text/html,private-note"),
            ("view-source:https://bank.example/account?id=42", "view-source:https://bank.example/account?id=42"),
            ("chrome://settings/privacy", "chrome://settings/privacy"),
        ]
        for (typed, opens) in cases {
            let fetcher = RecordingSuggestFetcher()
            let made = make(suggestionsTo: fetcher)
            let model = made.model
            model.newTab()
            model.commandBarText = typed
            model.commandBarAfterCommit.flush()
            let rows = model.commandBarResults
            XCTAssertEqual(rows.first?.kind, .openURL, typed)
            XCTAssertFalse(rows.contains { $0.kind == .search || $0.kind == .refused }, "\(typed): no search is offered")
            model.submitCommandBar()
            XCTAssertEqual(loads(made).map(\.absoluteString), made.loadedAtStart.map(\.absoluteString) + [opens], "\(typed): its own address, once")
            XCTAssertTrue(fetcher.urls.isEmpty, "\(typed): nothing was sent for suggestions: \(fetcher.urls)")
        }
    }

    func testAPrivateWindowAndLittleDarniKeepTheirRefusal() throws {
        for typed in refused {
            let engine = Engine(url: URL(string: "about:blank")!)
            let window = PrivateWindowModel(session: UUID(), parentProfileID: UUID(), engine: engine)
            window.addressText = typed
            window.submitAddress(schemes: NavigationURLPolicy.EngineSchemes.chromium.union(.dailyWebUI), provider: .google)
            XCTAssertNotNil(window.addressError, "\(typed): the field says so")
            XCTAssertEqual(engine.loads, [], "\(typed): nothing is loaded and nothing is searched")
        }
        let made = make(suggestionsTo: RecordingSuggestFetcher())
        let record = made.model.openBlankLittleArc()
        for typed in refused {
            XCTAssertFalse(made.model.navigateLittleArc(record.id, to: typed), typed)
            XCTAssertEqual(made.model.store.littleArcWindow(withID: record.id)?.url.absoluteString, "about:blank", typed)
        }
        XCTAssertEqual(loads(made), made.loadedAtStart, "nothing was loaded and nothing was searched")
    }

    // MARK: Return with no rows

    /// The bar has no rows for a ">" command nothing matches. Return then
    /// asks the same rule the first row asks (`commandBarTypedDestination`),
    /// so a refused address is refused there too.
    func testReturnWithNoRowsAsksTheSameRuleAsTheFirstRow() throws {
        let made = make(suggestionsTo: RecordingSuggestFetcher())
        let model = made.model
        model.newTab()

        model.commandBarText = "inst"
        XCTAssertEqual(model.commandBarTypedDestination, .search(try XCTUnwrap(model.searchProvider.searchURL(for: "inst"))))
        XCTAssertEqual(model.commandBarTypedDestination.destinationURL, model.commandBarResults.first?.destinationURL, "the row's own answer")
        model.commandBarLive = CommandBarLiveResults(query: "inst", classification: .url(URL(string: "https://www.instagram.com/")!))
        XCTAssertEqual(model.commandBarTypedDestination.destinationURL, model.searchProvider.searchURL(for: "inst"), "the engine's completion is not taken")
        model.commandBarText = "instagram.com"
        XCTAssertEqual(model.commandBarTypedDestination, .address(URL(string: "https://instagram.com")!))
        model.commandBarText = ""
        XCTAssertEqual(model.commandBarTypedDestination, .nothing)
        for typed in refused {
            model.commandBarText = typed
            XCTAssertEqual(model.commandBarTypedDestination.refusedScheme, URLEntry.scheme(of: typed), "\(typed) is refused, never a search")
            XCTAssertNil(model.commandBarTypedDestination.destinationURL, typed)
            // An engine that called it a search changes nothing.
            model.commandBarLive = CommandBarLiveResults(query: typed, classification: model.searchProvider.searchURL(for: typed).map(InputClassification.search))
            XCTAssertNil(model.commandBarTypedDestination.destinationURL, typed)
        }

        // A command nothing matches: no rows, and Return searches for the text, as before.
        model.commandBarText = ">zzqqxx no such command"
        XCTAssertTrue(model.commandBarResults.isEmpty)
        let search = try XCTUnwrap(model.searchProvider.searchURL(for: ">zzqqxx no such command"))
        model.submitCommandBar()
        XCTAssertEqual(loads(made), made.loadedAtStart + [search])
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
