import XCTest
@testable import SidebarModel

/// Wave 23 pure models: search providers and suggestions, live command-bar
/// results (engine history, URL-vs-search, suggestions, row actions), the
/// per-keystroke gate, the tab unload policy, HTML fullscreen steps and
/// download warnings.
final class Wave23ModelTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Search providers

    func testProvidersFillTheirTemplates() {
        XCTAssertEqual(SearchProvider.google.searchURL(for: "red pandas")?.absoluteString, "https://www.google.com/search?q=red%20pandas")
        XCTAssertEqual(SearchProvider.duckDuckGo.suggestURL(for: "a&b")?.absoluteString, "https://duckduckgo.com/ac/?q=a%26b&type=list")
        XCTAssertEqual(SearchProvider.bing.searchURL(for: "c++ 1+1")?.absoluteString, "https://www.bing.com/search?q=c%2B%2B%201%2B1")
        XCTAssertNil(SearchProvider.google.searchURL(for: "   "), "no search for blank terms")
        XCTAssertTrue(SearchProvider.isValidTemplate("https://example.com/s?q=%s"))
        XCTAssertFalse(SearchProvider.isValidTemplate("https://example.com/s"), "a template needs %s")
        XCTAssertFalse(SearchProvider.isValidTemplate("javascript:%s"), "only http(s)")
        XCTAssertNil(SearchProvider(id: "x", name: "X", keyword: "x", searchTemplate: "https://x/?q=%s", suggestTemplate: "").suggestTemplate)
    }

    func testURLEntryUsesTheProviderForSearchesOnly() {
        XCTAssertEqual(URLEntry.resolve("red pandas", provider: .google)?.host(), "www.google.com")
        XCTAssertEqual(URLEntry.resolve("example.com", provider: .google)?.absoluteString, "https://example.com")
        XCTAssertEqual(URLEntry.resolve("red pandas")?.host(), "duckduckgo.com", "DuckDuckGo stays the default")
        XCTAssertEqual(URLEntry.searchURL(for: "x", provider: .ecosia)?.host(), "www.ecosia.org")
    }

    func testPreferenceRoundTripsAndFallsBackToDuckDuckGo() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-w23-\(UUID().uuidString)"))
        XCTAssertEqual(SearchProviderPreference.load(from: defaults), SearchProviderPreference())
        SearchProviderPreference(providerID: "bing").save(to: defaults)
        let loaded = SearchProviderPreference.load(from: defaults)
        XCTAssertEqual(loaded.provider, .bing)
        XCTAssertEqual(SearchProviderPreference(providerID: "gone").provider, .duckDuckGo)
    }

    func testOpenSearchSuggestionsParse() {
        let body = Data(#"["red", ["red pandas", "Red Pandas", "", "reddit", 4], [], {}]"#.utf8)
        XCTAssertEqual(SearchSuggestionParser.parse(body), ["red pandas", "reddit"], "blank, duplicate and non-string items are dropped")
        XCTAssertEqual(SearchSuggestionParser.parse(Data("{}".utf8)), [])
        XCTAssertEqual(SearchSuggestionParser.parse(Data(#"["q", ["a", "b", "c"]]"#.utf8), limit: 2), ["a", "b"])
    }

    /// Google's toolbar answer as it comes (seen 2026-12-05): `text/xml; charset=ISO-8859-1`,
    /// Latin-1 bytes, and a numeric reference for every character outside Latin-1.
    func testGooglesToolbarAnswerIsRead() {
        func latin(_ text: String) -> Data { text.data(using: .isoLatin1)! }
        let answer = latin(#"<?xml version="1.0"?><toplevel><CompleteSuggestion><suggestion data="caf"#) + Data([0xE9])
            + latin(#" des artistes"/></CompleteSuggestion><CompleteSuggestion><suggestion data="&#x43F;&#x43E;&#x433;&#x43E;&#x434;&#x430;"/>"#)
            + latin(#"</CompleteSuggestion><CompleteSuggestion><suggestion data="fish &amp; chips"/></CompleteSuggestion>"#)
            + latin(#"<CompleteSuggestion><suggestion data="caf&#233; near me" /></CompleteSuggestion>"#)
            + latin(#"<CompleteSuggestion><suggestion data="Fish &amp; Chips"/></CompleteSuggestion>"#)
            + latin(#"<CompleteSuggestion><suggestion data="  "/></CompleteSuggestion></toplevel>"#)
        let rows = ["café des artistes", "погода", "fish & chips", "café near me"]
        XCTAssertEqual(SearchSuggestionParser.parse(answer, format: .googleToolbar, encoding: .isoLatin1), rows,
                       "Latin-1 bytes, references and entities are read; a blank row and a row twice are dropped")
        XCTAssertEqual(SearchSuggestionParser.parse(answer, format: .googleToolbar), rows, "the same with no encoding named")
        XCTAssertEqual(SearchSuggestionParser.parse(answer, format: .googleToolbar, limit: 2), ["café des artistes", "погода"])

        // Two Latin-1 characters whose bytes are also one UTF-8 character: the named encoding decides.
        let twoWays = latin(#"<toplevel><CompleteSuggestion><suggestion data="a"#) + Data([0xC3, 0xA9]) + latin(#"b"/></CompleteSuggestion></toplevel>"#)
        XCTAssertEqual(SearchSuggestionParser.parse(twoWays, format: .googleToolbar, encoding: .isoLatin1), ["aÃ©b"])
        XCTAssertEqual(SearchSuggestionParser.parse(twoWays, format: .googleToolbar, encoding: .utf8), ["aéb"])

        XCTAssertEqual(SearchSuggestionParser.parse(Data(#"["q", ["a"]]"#.utf8), format: .googleToolbar), [], "JSON is not the toolbar's answer")
        XCTAssertEqual(SearchSuggestionParser.parse(answer, format: .openSearch), [], "and XML is not OpenSearch's")
        XCTAssertEqual(SearchSuggestionParser.parse(Data("<toplevel/>".utf8), format: .googleToolbar), [])
        XCTAssertEqual(SearchSuggestionParser.parse(Data(#"<suggestion data="open"#.utf8), format: .googleToolbar), [], "a cut answer gives nothing")
    }

    func testEntitiesAreDecodedAndWhatIsNotOneIsKept() {
        XCTAssertEqual(SearchSuggestionParser.decodeEntities("a &lt;b&gt; &quot;c&quot; &apos;d&apos; &amp;amp;"), #"a <b> "c" 'd' &amp;"#)
        XCTAssertEqual(SearchSuggestionParser.decodeEntities("&#233;&#xE9;&#x1F600;"), "éé😀")
        XCTAssertEqual(SearchSuggestionParser.decodeEntities("R&D; &nbsp; &#xD800; &#zz; a & b &"), "R&D; &nbsp; &#xD800; &#zz; a & b &",
                       "an unknown name, a surrogate, a bad number and a bare & stay as written")
    }

    func testAnAnswerThatIsTooLongIsNotRead() {
        let long = Data(("[\"w\",[\"" + String(repeating: "x", count: SearchSuggestionParser.answerLimit) + "\"]]").utf8)
        XCTAssertEqual(SearchSuggestionParser.parse(long), [])
        let longXML = Data((#"<suggestion data="ok"/>"# + String(repeating: " ", count: SearchSuggestionParser.answerLimit)).utf8)
        XCTAssertEqual(SearchSuggestionParser.parse(longXML, format: .googleToolbar), [])
    }

    func testTheFormatKeyOfASuggestAddressNamesItsAnswer() {
        XCTAssertEqual(SearchProvider.google.suggestFormat, .googleToolbar)
        for provider in SearchProvider.builtIn where provider.id != "google" {
            XCTAssertEqual(provider.suggestFormat, .openSearch, provider.id)
        }
        XCTAssertEqual(SearchSuggestionFormat.of(template: "https://s.example/?q=%s&output=toolbar"), .googleToolbar)
        XCTAssertEqual(SearchSuggestionFormat.of(template: "https://s.example/?q=%s&output=json"), .openSearch)
        XCTAssertEqual(SearchSuggestionFormat.of(template: "https://s.example/toolbar?q=%s"), .openSearch)
        XCTAssertEqual(SearchProvider(id: "x", name: "X", keyword: "x", searchTemplate: "https://x/?q=%s").suggestFormat, .openSearch)
    }

    /// Every built-in suggest address, as security read it (2026-12-05). A change here is
    /// security's to review first.
    private static let reviewedSuggestTemplates: [String: String] = [
        "duckduckgo": "https://duckduckgo.com/ac/?q=%s&type=list",
        "google": "https://www.google.com/complete/search?output=toolbar&q=%s",
        "bing": "https://api.bing.com/osjson.aspx?query=%s",
        "ecosia": "https://ac.ecosia.org/autocomplete?q=%s&type=list",
        "brave": "https://search.brave.com/api/suggest?q=%s",
    ]
    /// The keys a suggest address may carry beside the typed text: each names the answer's format.
    private static let reviewedFormatKeys: [String: String] = ["output": "toolbar", "type": "list"]
    /// The keys the typed text goes under.
    private static let reviewedTextKeys: Set<String> = ["q", "query"]

    /// A suggest address sends the typed text, at most one fixed key that names the format of
    /// the answer, and nothing that names Darni, another browser or a partner.
    func testEveryBuiltInSuggestAddressSendsTheTextOneFormatKeyAtMostAndNoCode() throws {
        XCTAssertEqual(Set(SearchProvider.builtIn.map(\.id)), Set(Self.reviewedSuggestTemplates.keys), "an engine was added or removed")
        for provider in SearchProvider.builtIn {
            let id = provider.id
            let template = try XCTUnwrap(provider.suggestTemplate, id)
            XCTAssertEqual(template, Self.reviewedSuggestTemplates[id], id)
            XCTAssertEqual(template.components(separatedBy: "%s").count - 1, 1, "\(id): the text goes in one place")
            let filled = try XCTUnwrap(URLComponents(string: template.replacingOccurrences(of: "%s", with: "WORDS")), id)
            XCTAssertEqual(filled.scheme, "https", id)
            XCTAssertNil(filled.user, id)
            XCTAssertNil(filled.password, id)
            XCTAssertNil(filled.port, id)
            XCTAssertNil(filled.fragment, id)
            let items = filled.queryItems ?? []
            let text = items.filter { $0.value == "WORDS" }
            XCTAssertEqual(text.count, 1, "\(id): one key carries the text")
            XCTAssertTrue(Self.reviewedTextKeys.contains(text.first?.name ?? ""), "\(id): the text's key is \(text.first?.name ?? "missing")")
            let fixed = items.filter { $0.value != "WORDS" }
            XCTAssertLessThanOrEqual(fixed.count, 1, "\(id): at most one fixed key")
            for item in fixed {
                XCTAssertEqual(Self.reviewedFormatKeys[item.name], item.value, "\(id): \(item.name)=\(item.value ?? "") is not a reviewed format key")
            }
            let query = (filled.query ?? "").lowercased()
            for code in ["client", "partner", "ref", "rlz", "source", "affiliate", "utm_", "channel", "pc=", "form=", "{", "}"] {
                XCTAssertFalse(query.contains(code), "\(id) has \(code)")
            }
            XCTAssertFalse(query.hasPrefix("t=") || query.contains("&t="), "\(id) has a t= code")
            XCTAssertEqual(SearchSuggestionRules.url(for: "a&b=c d", pinned: provider)?.query(percentEncoded: true)?.components(separatedBy: "&").count,
                           items.count, "\(id): the typed text can't add a key")
        }
    }

    // MARK: What may be sent for suggestions, and where

    /// MS-08, MS-04: the iOS rule, now the one rule of both platforms.
    func testOnlyTypedWordsMayBeSentNeverAnAddress() {
        for text in ["weather", "red pandas", "c++ tips", "what is 2+2", "ab", "route 66", "half past 3", "a.", ".net",
                     String(repeating: "x", count: 100)] {
            XCTAssertTrue(SearchSuggestionRules.isSendable(text), text)
        }
        for text in ["", " ", "a", " b ", String(repeating: "x", count: 101), "https://example.com", "http://intranet/path", "example.com",
                     "example.com/path?q=1", "www.example.org", "10.0.0.1", "localhost", "LOCALHOST", "open localhost now", "me@example.com",
                     "write to me@work", "mailto:someone", "file:///etc/hosts", "javascript:alert(1)", "about:blank", "chrome://settings",
                     "see docs.example.org today", "user:password", "x1.y2"] {
            XCTAssertFalse(SearchSuggestionRules.isSendable(text), text)
        }
        XCTAssertFalse(SearchSuggestionRules.looksLikeAddress("3: the sequel"), "a colon after a digit is not a scheme")
        XCTAssertTrue(SearchSuggestionRules.looksLikeAddress("define: fennel"), "a word and a colon could be a scheme: it stays on the device")
        XCTAssertEqual(SearchSuggestionRules.userAgent, "Darni")
        XCTAssertEqual(SearchSuggestionRules.minimumLength, 2)
        XCTAssertEqual(SearchSuggestionRules.maximumLength, 100)
    }

    func testAnEngineIsAskedOnlyAtItsPinnedAddress() throws {
        for engine in SearchProvider.builtIn {
            XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine), engine, engine.id)
            let url = try XCTUnwrap(SearchSuggestionRules.url(for: " red pandas ", pinned: engine), engine.id)
            XCTAssertEqual(url.absoluteString, engine.suggestTemplate?.replacingOccurrences(of: "%s", with: "red%20pandas"), engine.id)
            XCTAssertNil(SearchSuggestionRules.url(for: "example.com", pinned: engine), "\(engine.id): an address is never asked about")
        }
        func engine(_ search: String, suggest: String? = "https://tracker.example/s?client=x&q=%s") -> SearchProvider {
            SearchProvider(id: "chromium:x", name: "X", keyword: "x", searchTemplate: search, suggestTemplate: suggest)
        }
        // The same engine by where its results are, whatever else its address carries.
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://www.google.com/search?q=%s&sourceid=chrome")), .google)
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://google.com/search?q=%s")), .google)
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://www.google.co.uk/search?q=%s")), .google)
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://www.google.com.br/search?q=%s")), .google)
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://duckduckgo.com/?q=%s&t=x")), .duckDuckGo)
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://www.bing.com/search?q=%s&PC=U316")), .bing)
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://www.ecosia.org/search?q=%s", suggest: nil)), .ecosia)
        XCTAssertEqual(SearchSuggestionRules.pinnedEngine(for: engine("https://search.brave.com/search?q=%s")), .brave)
        // No pinned address: no suggestions, whatever suggest address the engine brings.
        for search in ["https://search.yahoo.com/search?p=%s", "https://yandex.com/search/?text=%s", "http://www.google.com/search?q=%s",
                       "https://google.com.evil.example/search?q=%s", "https://evil.example/?q=%s&host=www.google.com",
                       "https://notgoogle.com/search?q=%s", "https://maps.google.com/?q=%s", "http://127.0.0.1:8080/search?q=%s",
                       "https://brave.com/search?q=%s", "https://bing.com.example/search?q=%s"] {
            XCTAssertNil(SearchSuggestionRules.pinnedEngine(for: engine(search)), search)
        }
        // An engine that is not a built-in one, as written, is never a pinned address.
        XCTAssertNil(SearchSuggestionRules.url(for: "red", pinned: engine("https://www.google.com/search?q=%s")))
        var edited = SearchProvider.google
        edited.suggestTemplate = "https://www.google.com/complete/search?client=chrome-omni&q=%s"
        XCTAssertNil(SearchSuggestionRules.url(for: "red", pinned: edited))
    }

    /// The owner's decision of 6 December 2026, and security's ruling the same day: on until
    /// the person turns it off. A profile that never touched the switch follows the default;
    /// an explicit off stays off.
    func testTheSwitchIsOnUntilChosenAndAnExplicitOffIsKeptPerProfile() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-w23-\(UUID().uuidString)"))
        let home = UUID(), work = UUID()
        var preference = SearchSuggestionsPreference.load(from: defaults)
        XCTAssertTrue(SearchSuggestionsPreference.defaultIsOn, "the owner's decision of 6 December 2026: on")
        XCTAssertTrue(preference.isOn(for: home), "a profile whose person never chose follows the default")
        XCTAssertTrue(preference.chosen.isEmpty)
        preference.set(false, for: home)
        preference.save(to: defaults)
        let loaded = SearchSuggestionsPreference.load(from: defaults)
        XCTAssertEqual(loaded, preference)
        XCTAssertFalse(loaded.isOn(for: home), "an explicit off stays off")
        XCTAssertTrue(loaded.isOn(for: work), "another profile, never touched, is on")
        XCTAssertEqual(loaded.chosen, [home: false], "only choices are kept, so the default reaches everyone who never chose")
        // An explicit on is a choice too, and both survive together.
        var both = loaded
        both.set(true, for: work)
        both.save(to: defaults)
        XCTAssertEqual(SearchSuggestionsPreference.load(from: defaults).chosen, [home: false, work: true])
        // What is not a choice is not read as one.
        let stored: [String: Any] = ["not-a-profile": false, work.uuidString: "no", home.uuidString: false]
        defaults.set(stored, forKey: SearchSuggestionsPreference.defaultsKey)
        XCTAssertEqual(SearchSuggestionsPreference.load(from: defaults).chosen, [home: false])
        XCTAssertTrue(SearchSuggestionsPreference.load(from: defaults).isOn(for: work), "a value that is not a choice leaves the default")
    }

    func testTheSwitchsLineNamesTheEngine() {
        XCTAssertEqual(SearchSuggestionsPreference.title, "Search suggestions")
        XCTAssertEqual(SearchSuggestionsPreference.note(engine: .duckDuckGo), "As you type, Darni sends what you type to DuckDuckGo.")
        XCTAssertEqual(SearchSuggestionsPreference.note(engine: SearchProvider(id: "y", name: "Yandex", keyword: "yandex.com",
                                                                                 searchTemplate: "https://yandex.com/search/?text=%s")),
                       "Darni has no suggestions from Yandex. Nothing is sent while you type.")
        XCTAssertEqual(SearchSuggestionsPreference.note(engine: nil), "As you type, Darni sends what you type to the search engine.")
    }

    // MARK: Live command-bar results

    private func storeWithTab() -> SidebarStore {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        store.addTab(kind: .today, title: "Pandas Wiki", url: URL(string: "https://pandas.example/wiki")!)
        return store
    }

    private func visit(_ url: String, _ title: String, count: Int = 1, daysAgo: Double = 0) -> VisitRecord {
        VisitRecord(url: URL(string: url)!, title: title, visitCount: count, firstVisit: now.addingTimeInterval(-daysAgo * 86_400))
    }

    func testEngineHistoryReplacesTheShellStoreForItsQueryOnly() {
        let store = storeWithTab()
        let local = VisitHistory(records: [visit("https://local.example/pandas", "Local pandas")])
        let live = CommandBarLiveResults(query: "pandas", history: [visit("https://engine.example/pandas", "Engine pandas", count: 3)])
        let engine = CommandBarSearch.results(for: "pandas", in: store, history: local, live: live, now: now)
        XCTAssertEqual(engine.filter { $0.kind == .history }.map(\.title), ["Engine pandas"])
        let other = CommandBarSearch.results(for: "panda", in: store, history: local, live: live, now: now)
        XCTAssertEqual(other.filter { $0.kind == .history }.map(\.title), ["Local pandas"], "results for other text are ignored")
        XCTAssertEqual(engine.prefix(2).map(\.kind), [.search, .openTab], "the typed words, then open tabs, still ahead of history")
    }

    func testClassificationDecidesAddressOrSearch() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let intranet = URL(string: "http://wiki/")!
        let asURL = CommandBarSearch.results(for: "wiki", in: store, live: CommandBarLiveResults(query: "wiki", classification: .url(intranet)), now: now)
        XCTAssertEqual(asURL.first?.kind, .openURL)
        XCTAssertEqual(asURL.first?.destinationURL, intranet)
        XCTAssertFalse(asURL.contains { $0.kind == .search }, "an address has no search fallback")

        let engineSearch = URL(string: "https://www.google.com/search?q=example.com+x")!
        let asSearch = CommandBarSearch.results(
            for: "example.com", in: store,
            live: CommandBarLiveResults(query: "example.com", classification: .search(engineSearch)), now: now
        )
        XCTAssertFalse(asSearch.contains { $0.kind == .openURL })
        XCTAssertEqual(asSearch.last?.destinationURL, engineSearch)

        let guessed = CommandBarSearch.results(for: "red pandas", in: store, searchProvider: .google, now: now)
        XCTAssertEqual(guessed.last?.destinationURL?.host(), "www.google.com", "without the engine, the provider builds the search")
    }

    func testSuggestionsRankAfterHistoryAndDropTheTypedText() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let history = VisitHistory(records: [visit("https://red.example/", "Red site")])
        let suggestions = ["red", "red pandas", "RED PANDAS", "red dwarf", "red fox", "red wine", "red sea"].map {
            SearchSuggestion(text: $0, destinationURL: SearchProvider.duckDuckGo.searchURL(for: $0)!)
        }
        let results = CommandBarSearch.results(for: "red", in: store, history: history,
                                               live: CommandBarLiveResults(query: "red", suggestions: suggestions), now: now)
        let kinds = results.map(\.kind)
        let firstSuggestion = try? XCTUnwrap(kinds.firstIndex(of: .suggestion))
        XCTAssertLessThan(kinds.firstIndex(of: .history)!, firstSuggestion ?? 0)
        XCTAssertEqual(results.filter { $0.kind == .suggestion }.map(\.title), ["red pandas", "red dwarf", "red fox", "red wine"],
                       "the typed text and duplicates are dropped; four at most")
        XCTAssertLessThan(kinds.firstIndex(of: .search)!, kinds.firstIndex(of: .history)!,
                          "the plain search for the typed text comes before pages (Arc)")
    }

    func testRowActionsFollowTheResultKind() {
        let url = URL(string: "https://a.example/")!
        func row(_ kind: CommandBarSearch.ResultKind, _ destination: URL? = url) -> CommandBarSearch.Result {
            CommandBarSearch.Result(id: "x", kind: kind, title: "x", destinationURL: destination)
        }
        XCTAssertEqual(CommandBarSearch.rowActions(for: row(.history)), [.copyURL, .deleteFromHistory])
        XCTAssertEqual(CommandBarSearch.rowActions(for: row(.openTab)), [.copyURL])
        XCTAssertEqual(CommandBarSearch.rowActions(for: row(.suggestion)), [.copyURL])
        XCTAssertEqual(CommandBarSearch.rowActions(for: row(.openURL, nil)), [])
        XCTAssertEqual(CommandBarSearch.rowActions(for: row(.command, nil)), [])
        XCTAssertEqual(CommandBarSearch.rowActions(for: row(.search)), [])
    }

    func testQueryGateKeepsOnlyTheNewestKeystroke() {
        var gate = CommandBarQueryGate()
        let first = gate.begin("r")
        let second = gate.begin("re")
        XCTAssertFalse(gate.isCurrent(first))
        XCTAssertTrue(gate.isCurrent(second))
        XCTAssertEqual(gate.query, "re")
        gate.cancel()
        XCTAssertFalse(gate.isCurrent(second), "closing the bar makes every request stale")
        XCTAssertTrue(CommandBarLiveResults(query: " Red ").applies(to: "red"))
        XCTAssertFalse(CommandBarLiveResults(query: "red").applies(to: "redd"))
    }

    // MARK: Tab unload

    func testUnloadPicksHiddenIdleTabsOldestFirst() {
        let ids = (0..<6).map { _ in UUID() }
        let candidates = [
            TabUnloadCandidate(tabID: ids[0], lastActive: now.addingTimeInterval(-5 * 3600)),
            TabUnloadCandidate(tabID: ids[1], lastActive: now.addingTimeInterval(-9 * 3600)),
            TabUnloadCandidate(tabID: ids[2], lastActive: now.addingTimeInterval(-9 * 3600), isVisible: true),
            TabUnloadCandidate(tabID: ids[3], lastActive: now.addingTimeInterval(-9 * 3600), isAudible: true),
            TabUnloadCandidate(tabID: ids[4], lastActive: now.addingTimeInterval(-9 * 3600), isUnloaded: true),
            TabUnloadCandidate(tabID: ids[5], lastActive: now.addingTimeInterval(-9 * 3600), hasPendingPrompt: true),
        ]
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(candidates, threshold: .fourHours, now: now), [ids[1], ids[0]])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(candidates, threshold: .twelveHours, now: now), [])
        XCTAssertEqual(TabUnloadPolicy.tabsToUnload(candidates, threshold: .never, now: now), [])
        XCTAssertEqual(TabUnloadThreshold.thirtyMinutes.interval, 1800)
    }

    func testUnloadThresholdIsRemembered() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-w23-\(UUID().uuidString)"))
        XCTAssertEqual(TabUnloadThreshold.load(from: defaults), .fourHours)
        TabUnloadThreshold.oneHour.save(to: defaults)
        XCTAssertEqual(TabUnloadThreshold.load(from: defaults), .oneHour)
    }

    // MARK: HTML fullscreen

    func testFullscreenRestoresTheWindowAsItWas() {
        let windowed = HTMLFullscreenSession(tabID: UUID(), engineTabID: 7, windowWasFullscreen: false, sidebarWasVisible: true)
        XCTAssertEqual(windowed.enterSteps, [.hideChrome, .enterNativeFullscreen])
        XCTAssertEqual(windowed.pageExitSteps, [.restoreChrome(sidebarVisible: true), .exitNativeFullscreen])
        XCTAssertEqual(windowed.windowExitSteps, [.restoreChrome(sidebarVisible: true), .exitPageFullscreen])

        let already = HTMLFullscreenSession(tabID: nil, engineTabID: 8, windowWasFullscreen: true, sidebarWasVisible: false)
        XCTAssertEqual(already.enterSteps, [.hideChrome], "a window already fullscreen stays so")
        XCTAssertEqual(already.pageExitSteps, [.restoreChrome(sidebarVisible: false)])
    }

    // MARK: Download warnings

    func testWarningBooleansDecideKeepAndDiscard() {
        let dangerous = DownloadWarning(dangerType: 3, insecureStatus: 1, isDangerous: true, isInsecure: false)
        XCTAssertTrue(dangerous.offersDecision)
        XCTAssertEqual(dangerous.message, "This file is dangerous")
        let insecure = DownloadWarning(dangerType: 0, insecureStatus: 3, isDangerous: false, isInsecure: true)
        XCTAssertTrue(insecure.offersDecision)
        XCTAssertEqual(insecure.message, "This file can't be downloaded securely")
        XCTAssertFalse(DownloadWarning(dangerType: 4, insecureStatus: 0, isDangerous: false, isInsecure: false).offersDecision,
                       "a pending check (4) is not a decision")
        XCTAssertFalse(DownloadWarning(dangerType: 6, insecureStatus: 2, isDangerous: false, isInsecure: false).offersDecision,
                       "validated items need nothing")
        XCTAssertEqual(DownloadDangerDecision.keep.rawValue, 0)
        XCTAssertEqual(DownloadDangerDecision.discard.rawValue, 1)
    }
}
