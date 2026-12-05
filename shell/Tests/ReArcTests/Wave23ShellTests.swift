import AppKit
import CryptoKit
import XCTest
@testable import ReArc
@testable import SidebarModel

private final class FakeFetch: SuggestFetch {
    var cancelled = false
    func cancel() { cancelled = true }
}

private final class FakeSuggestFetcher: SuggestFetching {
    var urls: [URL] = []
    var fetches: [FakeFetch] = []
    var completions: [(SuggestAnswer?) -> Void] = []

    func fetch(_ url: URL, completion: @escaping (SuggestAnswer?) -> Void) -> SuggestFetch {
        urls.append(url)
        let fetch = FakeFetch()
        fetches.append(fetch)
        completions.append(completion)
        return fetch
    }
}

/// Records the model's lookups and lets the test answer them in any order.
private final class FakeCommandBarServices: CommandBarServices {
    var provider = SearchProvider.google
    var queries: [(text: String, deliver: (CommandBarLiveResults) -> Void)] = []
    var cancels = 0
    var deleted: [URL] = []
    var deleteCompletions: [(Bool) -> Void] = []
    var onSearchProviderChange: (() -> Void)?

    func searchProvider(for profileID: Profile.ID) -> SearchProvider { provider }
    var opens = 0
    func commandBarWillOpen(profileID: Profile.ID) { opens += 1 }

    /// The engine each query was told to ask for suggestions (nil: nobody).
    var suggestionEngines: [SearchProvider?] = []

    func query(_ text: String, profileID: Profile.ID, isPrivate: Bool, suggestionsFrom engine: SearchProvider?,
               deliver: @escaping (CommandBarLiveResults) -> Void) {
        queries.append((text, deliver))
        suggestionEngines.append(engine)
    }

    func cancel() { cancels += 1 }

    func deleteFromHistory(_ url: URL, profileID: Profile.ID, completion: @escaping (Bool) -> Void) -> Bool {
        deleted.append(url)
        deleteCompletions.append(completion)
        return true
    }
}

private final class DangerBackend: DownloadBackend {
    var decisions: [(DownloadDangerDecision, String)] = []
    var removes: [String] = []

    func perform(_ action: DownloadAction, id: String) -> Bool {
        if action == .remove { removes.append(id) }
        return true
    }

    func directoryChanged(_ directory: URL) {}

    func resolveDanger(_ decision: DownloadDangerDecision, id: String) -> Bool {
        decisions.append((decision, id))
        return true
    }
}

/// Wave 23: ABI 1.23–1.27 gating, the command bar's engine history,
/// suggestions and row actions, the WebKit suggest fetcher, tab unload,
/// HTML fullscreen on the window and native Keep / Discard downloads.
final class Wave23ShellTests: XCTestCase {

    private func makeModel(_ configure: (SidebarStore) -> Void = { _ in }) -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        configure(store)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-w23-\(UUID().uuidString)")
        let model = BrowserViewModel(
            store: store,
            persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
            syncEngine: LocalSyncEngine(),
            faviconStore: FaviconStore(directory: nil)
        )
        model.tabUnloadDefaults = UserDefaults(suiteName: "rearc-w23-\(UUID().uuidString)")!
        return model
    }

    // MARK: Capabilities

    func testWave23FeaturesNeedTheirMinorAndFlag() {
        let all: (String) -> Bool = { _ in true }
        for (minor, feature) in [(23, "history_query"), (24, "dangerous_downloads"), (25, "tab_discard"),
                                 (26, "search_autocomplete"), (27, "html_fullscreen")] {
            XCTAssertTrue(ChromiumCapabilities(abiMinorVersion: UInt32(minor - 1), hasFeature: all).summary.contains("\(feature)=0"),
                          "\(feature) waits for 1.\(minor)")
            XCTAssertTrue(ChromiumCapabilities(abiMinorVersion: UInt32(minor), hasFeature: all).summary.contains("\(feature)=1"))
            XCTAssertTrue(ChromiumCapabilities(abiMinorVersion: 99) { $0 != feature }.summary.contains("\(feature)=0"),
                          "\(feature) needs its feature string")
        }
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 27) { $0 != "downloads" }.dangerousDownloads,
                       "Keep and Discard need the download events too")
        XCTAssertFalse(ChromiumCapabilities(abiMinorVersion: 27, hasFeature: all).canInspect, "no DevTools frontend before ABI 1.40")
    }

    func testOnlyTheSelfTestBlocklistsItsInertDownload() {
        let product = ChromiumLaunchArguments.browserArguments(["ReArc"], defaultUserDataDir: { "/tmp/p" }, keychain: .system)
        XCTAssertFalse(product.contains { $0.hasPrefix("--safebrowsing-manual-download-blacklist") })
        XCTAssertTrue(ChromiumLaunchArguments.selfTestArguments(product).contains(ChromiumLaunchArguments.selfTestDangerSwitch))
        let bytes = Data(repeating: UInt8(ascii: "a"), count: ChromiumLaunchArguments.selfTestDangerousDownloadSize)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, ChromiumLaunchArguments.selfTestDangerousDownloadSHA256)
    }

    // MARK: Chromium mapping

    func testHistoryRowsBecomeVisitRecords() throws {
        let row = ChromiumHistoryRow(title: "A", url: "https://a.example/x", visitTimeUS: 1_700_000_000_000_000, visitCount: 3)
        let record = try XCTUnwrap(row.record)
        XCTAssertEqual(record.visitCount, 3)
        XCTAssertEqual(record.lastVisit.timeIntervalSince1970, 1_700_000_000, accuracy: 0.001)
        XCTAssertNil(ChromiumHistoryRow(title: "", url: "chrome://history", visitTimeUS: 0, visitCount: 1).record, "WebUI is never suggested")
        XCTAssertEqual(ChromiumHistoryRow(title: "", url: "https://b.example", visitTimeUS: 0, visitCount: 0).record?.visitCount, 1)
    }

    func testSearchProviderAndClassificationMap() throws {
        let provider = try XCTUnwrap(ChromiumSearchMapping.provider(
            name: "Google", keyword: "google.com",
            searchURL: "https://www.google.com/search?q=%s", suggestURL: "https://www.google.com/complete/search?q=%s"
        ))
        XCTAssertEqual(provider.searchURL(for: "x")?.absoluteString, "https://www.google.com/search?q=x")
        XCTAssertNotNil(provider.suggestTemplate)
        XCTAssertNil(ChromiumSearchMapping.provider(name: "Bad", keyword: "b", searchURL: "https://b/", suggestURL: ""))
        XCTAssertNil(ChromiumSearchMapping.provider(name: "S", keyword: "s", searchURL: "https://s/?q=%s", suggestURL: "")?.suggestTemplate)

        XCTAssertEqual(ChromiumSearchMapping.classification(kind: 1, destination: "http://wiki/"), .url(URL(string: "http://wiki/")!))
        XCTAssertEqual(ChromiumSearchMapping.classification(kind: 2, destination: "https://s/?q=a"), .search(URL(string: "https://s/?q=a")!))
        XCTAssertNil(ChromiumSearchMapping.classification(kind: 0, destination: "https://s/"))
    }

    // MARK: The shell's suggestions (both engines)

    private func suggestServices() throws -> (WebKitCommandBarServices, FakeSuggestFetcher, UserDefaults) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rearc-w23-\(UUID().uuidString)"))
        let fetcher = FakeSuggestFetcher()
        return (WebKitCommandBarServices(defaults: defaults, fetcher: fetcher, debounce: 0), fetcher, defaults)
    }

    func testSuggestionsAreCancelledPerKeystrokeNeverPrivateAndNeverWithNoEngineToAsk() throws {
        let (services, fetcher, defaults) = try suggestServices()
        var delivered: [CommandBarLiveResults] = []
        services.query("re", profileID: UUID(), isPrivate: false, suggestionsFrom: .duckDuckGo) { delivered.append($0) }
        services.query("red", profileID: UUID(), isPrivate: false, suggestionsFrom: .duckDuckGo) { delivered.append($0) }
        XCTAssertEqual(fetcher.urls.map(\.absoluteString), ["https://duckduckgo.com/ac/?q=re&type=list", "https://duckduckgo.com/ac/?q=red&type=list"])
        XCTAssertTrue(fetcher.fetches[0].cancelled, "the next keystroke cancels the request in flight")
        fetcher.completions[0](SuggestAnswer(Data(#"["re", ["react"]]"#.utf8)))
        XCTAssertTrue(delivered.isEmpty, "a cancelled request's late answer is dropped")
        fetcher.completions[1](SuggestAnswer(Data(#"["red", ["red pandas"]]"#.utf8)))
        XCTAssertEqual(delivered.map(\.query), ["red"])
        XCTAssertEqual(delivered.first?.suggestions.first?.destinationURL.absoluteString, "https://duckduckgo.com/?q=red%20pandas")

        services.query("secret", profileID: UUID(), isPrivate: true, suggestionsFrom: .duckDuckGo) { _ in XCTFail("private text was sent") }
        services.query("anything", profileID: UUID(), isPrivate: false, suggestionsFrom: nil) { _ in XCTFail("the switch is off") }
        XCTAssertEqual(fetcher.urls.count, 2, "a private window and a profile with the switch off ask nobody")
        XCTAssertEqual(services.requestCount, 2)
        services.preference = SearchProviderPreference(providerID: "bing")
        XCTAssertEqual(SearchProviderPreference.load(from: defaults).provider, .bing, "the preference is remembered")
    }

    /// Google is asked at its toolbar address, with no client code, and its XML answer makes the rows.
    func testGooglesSuggestionsAreAskedWithNoClientCodeAndItsXMLIsRead() throws {
        let (services, fetcher, _) = try suggestServices()
        var delivered: [CommandBarLiveResults] = []
        services.query("caf", profileID: UUID(), isPrivate: false, suggestionsFrom: .google) { delivered.append($0) }
        XCTAssertEqual(fetcher.urls.map(\.absoluteString), ["https://www.google.com/complete/search?output=toolbar&q=caf"])
        let answer = #"<?xml version="1.0"?><toplevel><CompleteSuggestion><suggestion data="caf"#.data(using: .isoLatin1)! + Data([0xE9])
            + #" near me"/></CompleteSuggestion><CompleteSuggestion><suggestion data="fish &amp; chips"/></CompleteSuggestion></toplevel>"#.data(using: .isoLatin1)!
        fetcher.completions[0](SuggestAnswer(answer, encoding: .isoLatin1))
        XCTAssertEqual(delivered.first?.suggestions.map(\.text), ["café near me", "fish & chips"])
        XCTAssertEqual(delivered.first?.suggestions.map(\.destinationURL.absoluteString),
                       ["https://www.google.com/search?q=caf%C3%A9%20near%20me", "https://www.google.com/search?q=fish%20%26%20chips"])

        services.query("secret", profileID: UUID(), isPrivate: true, suggestionsFrom: .google) { _ in XCTFail("private text was sent") }
        XCTAssertEqual(fetcher.urls.count, 1)
    }

    /// MS-08, MS-04: what could be an address stays on the Mac, and so does text too short
    /// or too long to be typed words. The text that goes can't add a key to the address.
    func testAnAddressShortTextAndAPasteAreNeverSent() throws {
        let (services, fetcher, _) = try suggestServices()
        for text in ["https://example.com/a?b=c", "example.com", "example.com/path", "write to me@example.com", "localhost", "mailto:x",
                     "10.0.0.1", "see docs.example.org today", "a", " b ", String(repeating: "x", count: 101)] {
            services.query(text, profileID: UUID(), isPrivate: false, suggestionsFrom: .duckDuckGo) { _ in XCTFail("\(text) was sent") }
        }
        XCTAssertTrue(fetcher.urls.isEmpty, "sent: \(fetcher.urls)")
        services.query("c++ tips & tricks=1", profileID: UUID(), isPrivate: false, suggestionsFrom: .duckDuckGo) { _ in }
        XCTAssertEqual(fetcher.urls.map(\.absoluteString), ["https://duckduckgo.com/ac/?q=c%2B%2B%20tips%20%26%20tricks%3D1&type=list"])
    }

    /// MS-01, MS-02: a Chromium profile's engine comes from the bridge with the engine's own
    /// suggest address, Chrome's client codes and a session token in it. The shell never asks
    /// that address: it asks the pinned one of the same engine, and a row searches with the
    /// profile's own search address. An engine with no pinned address is asked nothing.
    func testAChromiumProfilesEngineIsAskedAtThePinnedAddressNeverAtTheEnginesOwn() throws {
        let (services, fetcher, _) = try suggestServices()
        let google = try XCTUnwrap(ChromiumSearchMapping.provider(
            name: "Google", keyword: "google.com", searchURL: "https://www.google.com/search?q=%s&sourceid=chrome&ie=UTF-8",
            suggestURL: "https://www.google.com/complete/search?client=chrome-omni&gs_ri=chrome-ext-ansg&xssi=t&q=%s&oit=1&pgcl=4&gs_rn=42&psi=TOKEN&sugkey=KEY"))
        var delivered: [CommandBarLiveResults] = []
        services.query("red", profileID: UUID(), isPrivate: false, suggestionsFrom: google) { delivered.append($0) }
        XCTAssertEqual(fetcher.urls.map(\.absoluteString), ["https://www.google.com/complete/search?output=toolbar&q=red"])
        fetcher.completions[0](SuggestAnswer(Data(#"<toplevel><CompleteSuggestion><suggestion data="red pandas"/></CompleteSuggestion></toplevel>"#.utf8)))
        XCTAssertEqual(delivered.first?.suggestions.first?.destinationURL.absoluteString,
                       "https://www.google.com/search?q=red%20pandas&sourceid=chrome&ie=UTF-8", "a row searches as the profile's engine does")

        let britain = try XCTUnwrap(ChromiumSearchMapping.provider(name: "Google", keyword: "google.co.uk",
            searchURL: "https://www.google.co.uk/search?q=%s", suggestURL: "https://www.google.co.uk/complete/search?client=chrome-omni&q=%s"))
        let bing = try XCTUnwrap(ChromiumSearchMapping.provider(name: "Microsoft Bing", keyword: "bing.com",
            searchURL: "https://www.bing.com/search?q=%s&PC=U316&FORM=CHROMN", suggestURL: "https://www.bing.com/osjson.aspx?query=%s&language=en-GB"))
        services.query("red", profileID: UUID(), isPrivate: false, suggestionsFrom: britain) { _ in }
        services.query("red", profileID: UUID(), isPrivate: false, suggestionsFrom: bing) { _ in }
        XCTAssertEqual(fetcher.urls.dropFirst().map(\.absoluteString),
                       ["https://www.google.com/complete/search?output=toolbar&q=red", "https://api.bing.com/osjson.aspx?query=red"])

        let yahoo = try XCTUnwrap(ChromiumSearchMapping.provider(name: "Yahoo!", keyword: "yahoo.com",
            searchURL: "https://search.yahoo.com/search?p=%s", suggestURL: "https://search.yahoo.com/sugg/chrome?output=fxjson&command=%s"))
        let loopback = SearchProvider(id: "selftest", name: "Loopback", keyword: "search.selftest.invalid",
                                      searchTemplate: "http://127.0.0.1:9/search?q=%s", suggestTemplate: "http://127.0.0.1:9/suggest?q=%s")
        let lookalike = SearchProvider(id: "x", name: "Not Google", keyword: "google.com",
                                       searchTemplate: "https://google.com.evil.example/search?q=%s", suggestTemplate: "https://evil.example/s?q=%s")
        for engine in [yahoo, loopback, lookalike] {
            services.query("red", profileID: UUID(), isPrivate: false, suggestionsFrom: engine) { _ in XCTFail("\(engine.name) was asked") }
        }
        XCTAssertEqual(fetcher.urls.count, 3, "an engine with no pinned address is asked nothing: \(fetcher.urls)")
        for url in fetcher.urls {
            let query = (url.query() ?? "").lowercased()
            for code in ["client", "gs_ri", "psi", "sugkey", "pgcl", "oit", "language", "pc=", "form="] {
                XCTAssertFalse(query.contains(code), "\(url) carries \(code)")
            }
        }
    }

    // MARK: The profile's switch

    private func switchModel() -> (BrowserViewModel, FakeCommandBarServices, UserDefaults) {
        let model = makeModel()
        let defaults = UserDefaults(suiteName: "rearc-w23-switch-\(UUID().uuidString)")!
        model.externalLinkDefaults = defaults
        // A model reads its choices from the process's own defaults when it is made, and another
        // test's choice may be there (seen 2026-12-06 in the whole suite): these tests start with none.
        model.searchSuggestionsPreference = SearchSuggestionsPreference()
        let services = FakeCommandBarServices()
        model.commandBarServices = services
        return (model, services, defaults)
    }

    /// MS-03, MS-07: a switch per profile, on until the person turns it off (the owner's
    /// decision of 6 December 2026). An explicit off is kept, and stays off.
    func testTheBarAsksTheProfilesEngineUntilItsSwitchIsTurnedOff() {
        XCTAssertTrue(SearchSuggestionsPreference.defaultIsOn, "the owner's default: on")
        let (model, services, defaults) = switchModel()
        let profile = model.store.activeProfileID
        XCTAssertTrue(model.asksForSearchSuggestions(in: profile), "a profile that never touched the switch follows the default")
        XCTAssertEqual(model.commandBarSuggestionEngine, .google)
        model.newTab()
        model.commandBarText = "pan"
        model.commandBarAfterCommit.flush()
        XCTAssertEqual(services.queries.map(\.text), ["pan"])
        XCTAssertEqual(services.suggestionEngines, [.google], "the bar names the profile's engine to ask")
        XCTAssertTrue(SearchSuggestionsPreference.load(from: defaults).chosen.isEmpty, "following the default stores no choice")

        model.setAsksForSearchSuggestions(false, in: profile)
        model.commandBarAfterCommit.flush()
        XCTAssertEqual(services.suggestionEngines.count, 2, "an open bar follows the switch at once")
        XCTAssertNil(services.suggestionEngines.last ?? nil, "with the switch off the bar names no engine to ask")
        XCTAssertNil(model.commandBarSuggestionEngine)
        XCTAssertEqual(SearchSuggestionsPreference.load(from: defaults).chosen, [profile: false], "the explicit off is kept")

        let other = model.store.addProfile(name: "Work")
        XCTAssertTrue(model.asksForSearchSuggestions(in: other.id), "another profile has its own switch, still on")
        XCTAssertFalse(model.asksForSearchSuggestions(in: profile), "and the off stays off")
        // A later launch reads the same choices.
        let relaunched = makeModel()
        // Its own defaults first: an assignment saves, and must not reach the process's own.
        relaunched.externalLinkDefaults = defaults
        relaunched.searchSuggestionsPreference = .load(from: defaults)
        XCTAssertFalse(relaunched.searchSuggestionsPreference.isOn(for: profile))
        XCTAssertTrue(relaunched.searchSuggestionsPreference.isOn(for: other.id))

        model.setAsksForSearchSuggestions(true, in: profile)
        XCTAssertEqual(model.commandBarSuggestionEngine, .google)
        XCTAssertEqual(SearchSuggestionsPreference.load(from: defaults).chosen, [profile: true], "only what the person chose is kept")
    }

    /// A private window never asks, whatever the switch says: with the default on and an
    /// engine named, a private ask starts no request. (A private window has no command bar
    /// either: `PrivateWindowKeyRoutingTests`.)
    func testAPrivateWindowNeverAsksWhateverTheSwitchSays() throws {
        XCTAssertTrue(SearchSuggestionsPreference.defaultIsOn)
        let fetcher = FakeSuggestFetcher()
        let suggestions = ShellSearchSuggestions(fetcher: fetcher, debounce: 0)
        for engine in SearchProvider.builtIn {
            suggestions.ask("red pandas", searchingWith: engine, isPrivate: true) { _ in XCTFail("\(engine.id) was asked for a private window") }
        }
        XCTAssertTrue(fetcher.urls.isEmpty, "a private window asked: \(fetcher.urls)")
        XCTAssertEqual(suggestions.requestCount, 0)
        // The same words outside a private window are asked: the refusal is the private flag's.
        suggestions.ask("red pandas", searchingWith: .google, isPrivate: false) { _ in }
        XCTAssertEqual(fetcher.urls.map(\.absoluteString), ["https://www.google.com/complete/search?output=toolbar&q=red%20pandas"])
        // And through the services of both paths' shared fetcher.
        let (services, servicesFetcher, _) = try suggestServices()
        services.query("red pandas", profileID: UUID(), isPrivate: true, suggestionsFrom: .google) { _ in XCTFail("private text was sent") }
        XCTAssertTrue(servicesFetcher.urls.isEmpty)
    }

    /// MS-13: nobody is asked while the profile's engine is not known for sure. The Chromium
    /// shell holds the model until its own services are in place, and those name an engine
    /// only once the engine has reported the profile's default search.
    func testNobodyIsAskedWhileTheProfilesEngineIsNotKnown() {
        final class Unread: CommandBarServices {
            var known: SearchProvider?
            var onSearchProviderChange: (() -> Void)?
            func searchProvider(for profileID: Profile.ID) -> SearchProvider { .duckDuckGo }
            func suggestionEngine(for profileID: Profile.ID) -> SearchProvider? { known }
            func commandBarWillOpen(profileID: Profile.ID) {}
            func query(_ text: String, profileID: Profile.ID, isPrivate: Bool, suggestionsFrom engine: SearchProvider?,
                       deliver: @escaping (CommandBarLiveResults) -> Void) {}
            func cancel() {}
            func deleteFromHistory(_ url: URL, profileID: Profile.ID, completion: @escaping (Bool) -> Void) -> Bool { false }
        }
        let (model, _, _) = switchModel()
        model.setAsksForSearchSuggestions(true, in: model.store.activeProfileID)
        XCTAssertEqual(model.commandBarSuggestionEngine, .google)
        model.searchSuggestionsHeld = true
        XCTAssertNil(model.commandBarSuggestionEngine, "the Chromium shell's services are not in place yet")
        model.searchSuggestionsHeld = false
        let services = Unread()
        model.commandBarServices = services
        XCTAssertEqual(model.searchProvider, .duckDuckGo, "the stand-in still searches")
        XCTAssertNil(model.commandBarSuggestionEngine, "but it is not asked for suggestions")
        services.known = .google
        XCTAssertEqual(model.commandBarSuggestionEngine, .google)
    }

    /// MS-08 end to end: ⌘L puts the page's address in the bar and asks at once. With the
    /// switch on, the address still goes nowhere.
    func testThePagesAddressOnCommandLIsNeverSentEvenWithTheSwitchOn() throws {
        let model = makeModel { store in
            store.selectTab(store.addTab(kind: .today, title: "Account", url: URL(string: "https://bank.example/account?id=42")!).id)
        }
        model.externalLinkDefaults = UserDefaults(suiteName: "rearc-w23-switch-\(UUID().uuidString)")!
        model.searchSuggestionsPreference = SearchSuggestionsPreference()
        let fetcher = FakeSuggestFetcher()
        let services = WebKitCommandBarServices(defaults: UserDefaults(suiteName: "rearc-w23-\(UUID().uuidString)")!, fetcher: fetcher, debounce: 0)
        model.commandBarServices = services
        model.setAsksForSearchSuggestions(true, in: model.store.activeProfileID)
        model.focusLocation()
        model.commandBarAfterCommit.flush()
        XCTAssertTrue(model.isCommandBarPresented)
        XCTAssertTrue(model.commandBarText.contains("bank.example/account"), "the bar opens on the page's address: \(model.commandBarText)")
        XCTAssertTrue(fetcher.urls.isEmpty, "the page's address was sent: \(fetcher.urls)")
        model.commandBarText = "bank holidays"
        model.commandBarAfterCommit.flush()
        XCTAssertEqual(fetcher.urls.map(\.absoluteString), ["https://duckduckgo.com/ac/?q=bank%20holidays&type=list"], "typed words are asked")
    }

    /// Settings › Profiles' row: on until turned off, with the engine named; an engine with
    /// no pinned address says nothing is sent.
    func testTheSettingsRowNamesTheEngineAndStartsOn() {
        let (model, _, _) = switchModel()
        let profile = model.store.activeProfileID
        final class Engines: SearchEngineSettings {
            var provider: SearchProvider? = .google
            func engines(for profileID: Profile.ID) -> [SearchEngineChoice] { [] }
            func defaultEngine(for profileID: Profile.ID) -> SearchEngineChoice.ID? { nil }
            func setDefaultEngine(_ id: SearchEngineChoice.ID, for profileID: Profile.ID) {}
            func defaultProvider(for profileID: Profile.ID) -> SearchProvider? { provider }
        }
        let engines = Engines()
        model.searchEngineSettings = engines
        var row = ProfileSearchSuggestionsRow(model: model, profileID: profile)
        XCTAssertTrue(row.isOn, "on until the person turns it off")
        XCTAssertTrue(row.hasSuggestions)
        XCTAssertEqual(row.note, "As you type, Darni sends what you type to Google.", "the line says what an on switch does")
        model.setAsksForSearchSuggestions(false, in: profile)
        XCTAssertFalse(ProfileSearchSuggestionsRow(model: model, profileID: profile).isOn)

        engines.provider = SearchProvider(id: "yahoo", name: "Yahoo!", keyword: "yahoo.com", searchTemplate: "https://search.yahoo.com/search?p=%s")
        row = ProfileSearchSuggestionsRow(model: model, profileID: profile)
        XCTAssertFalse(row.hasSuggestions)
        XCTAssertEqual(row.note, "Darni has no suggestions from Yahoo!. Nothing is sent while you type.")
        engines.provider = nil
        XCTAssertEqual(ProfileSearchSuggestionsRow(model: model, profileID: profile).note,
                       "As you type, Darni sends what you type to the search engine.", "while the list loads")
    }

    // MARK: Command bar

    func testTypingStartsLookupsAndOnlyTheNewestAnswerShows() {
        let model = makeModel()
        let services = FakeCommandBarServices()
        model.commandBarServices = services
        model.newTab()
        XCTAssertEqual(services.opens, 1, "opening the bar re-reads the default search")
        model.commandBarText = "pa"
        model.commandBarText = "pan"
        XCTAssertTrue(services.queries.isEmpty, "a keystroke's lookups wait for its frame to be committed")
        model.commandBarAfterCommit.flush()
        XCTAssertEqual(services.queries.map(\.text), ["pan"], "keys typed within one frame ask once, for the newest text")
        model.commandBarText = "panda"
        model.commandBarAfterCommit.flush()
        XCTAssertEqual(services.queries.map(\.text), ["pan", "panda"])
        services.queries[0].deliver(CommandBarLiveResults(query: "pan", suggestions: [
            SearchSuggestion(text: "pancakes", destinationURL: URL(string: "https://www.google.com/search?q=pancakes")!),
        ]))
        XCTAssertNil(model.commandBarLive, "an older keystroke's answer is ignored")
        services.queries[1].deliver(CommandBarLiveResults(query: "panda", suggestions: [
            SearchSuggestion(text: "panda facts", destinationURL: URL(string: "https://www.google.com/search?q=panda%20facts")!),
        ]))
        XCTAssertEqual(model.commandBarResults.filter { $0.kind == .suggestion }.map(\.title), ["panda facts"])
        XCTAssertEqual(model.commandBarResults.first { $0.kind == .search }?.destinationURL?.host(), "www.google.com",
                       "the engine's provider searches")

        model.commandBarText = ">rel"
        XCTAssertEqual(services.queries.count, 2, "command mode asks nothing")
        XCTAssertNil(model.commandBarLive)
        let cancels = services.cancels
        model.dismissCommandBar()
        XCTAssertGreaterThan(services.cancels, cancels, "closing the bar cancels lookups")
    }

    func testRemoveFromHistoryReachesTheShellStoreAndTheEngine() throws {
        let model = makeModel()
        let services = FakeCommandBarServices()
        model.commandBarServices = services
        let url = URL(string: "https://pandas.example/facts")!
        model.visitHistory.recordVisit(url: url, title: "Panda facts", at: Date())
        model.newTab()
        model.commandBarText = "panda"
        model.commandBarAfterCommit.flush()
        services.queries[0].deliver(CommandBarLiveResults(query: "panda", history: [
            VisitRecord(url: url, title: "Panda facts", firstVisit: Date()),
        ]))
        let index = try XCTUnwrap(model.commandBarResults.firstIndex { $0.kind == .history })
        model.commandBarHighlightedIndex = index
        XCTAssertTrue(model.deleteHighlightedCommandBarHistoryRow())
        XCTAssertNil(model.visitHistory.record(for: url), "gone from History.json")
        XCTAssertEqual(services.deleted, [url], "and from the engine's history")
        XCTAssertFalse(model.commandBarResults.contains { $0.kind == .history }, "the row goes at once")
        services.deleteCompletions[0](true)
        model.commandBarAfterCommit.flush()
        XCTAssertEqual(services.queries.last?.text, "panda", "the bar asks again after the deletion")

        model.commandBarHighlightedIndex = 0
        XCTAssertFalse(model.deleteHighlightedCommandBarHistoryRow(), "Shift+Delete on a non-history row does nothing")
    }

    // MARK: Tab unload

    func testUnloadTabDropsAWebKitEngineAndShowingItReloads() throws {
        var a: Tab!
        var b: Tab!
        let model = makeModel { store in
            a = store.addTab(kind: .today, title: "A", url: URL(string: "https://a.test")!)
            b = store.addTab(kind: .today, title: "B", url: URL(string: "https://b.test")!)
            store.selectTab(b.id)
        }
        model.loadSelectedIfNeeded()
        model.selectTab(a.id)
        XCTAssertTrue(model.canUnloadTab(b.id))
        model.unloadTab(b.id)
        XCTAssertNil(model.engineHost.engine(forTabID: b.id, profileID: model.profileID(for: b)), "WebKit unload drops the engine")
        XCTAssertTrue(model.isTabUnloaded(b.id), "the row dims")
        XCTAssertFalse(model.canUnloadTab(b.id))
        model.selectTab(b.id)
        XCTAssertFalse(model.isTabUnloaded(b.id), "showing the tab loads it again")
        XCTAssertEqual(model.engineHost.engine(forTabID: b.id, profileID: model.profileID(for: b))?.currentURL, URL(string: "https://b.test"))

        // Unloading the tab on screen leaves the window blank: tab A is not selected or loaded
        // in its place (`UnloadToBlankTests`).
        model.unloadTab(b.id)
        XCTAssertNil(model.store.selectedItemID)
        XCTAssertTrue(model.isTabUnloaded(b.id))
        XCTAssertNotNil(model.store.tab(withID: b.id))
    }

    func testAutomaticUnloadSkipsTheVisibleTabAndHonoursTheThreshold() {
        var a: Tab!
        var b: Tab!
        let model = makeModel { store in
            a = store.addTab(kind: .pinned, title: "A", url: URL(string: "https://a.test")!)
            b = store.addTab(kind: .today, title: "B", url: URL(string: "https://b.test")!)
            store.selectTab(b.id)
        }
        model.loadSelectedIfNeeded()
        model.selectTab(a.id)
        let now = Date()
        model.tabLastShown[b.id] = now.addingTimeInterval(-5 * 3600)
        model.tabUnloadThreshold = .twelveHours
        XCTAssertEqual(model.runAutoUnload(now: now), [])
        model.tabUnloadThreshold = .fourHours
        XCTAssertEqual(model.runAutoUnload(now: now), [b.id])
        XCTAssertTrue(model.isTabUnloaded(b.id))
        XCTAssertFalse(model.isTabUnloaded(a.id), "the selected tab stays loaded")
        XCTAssertEqual(TabUnloadThreshold.load(from: model.tabUnloadDefaults), .fourHours)
    }

    func testCmdWOnAPinnedTabMarksItUnloaded() {
        var pinned: Tab!
        let model = makeModel { store in
            pinned = store.addTab(kind: .pinned, title: "Mail", url: URL(string: "https://mail.test/inbox")!)
            store.addTab(kind: .today, title: "T", url: URL(string: "https://t.test")!)
            store.selectTab(pinned.id)
        }
        model.loadSelectedIfNeeded()
        model.closeSelectedTab()
        XCTAssertTrue(model.isTabUnloaded(pinned.id))
    }

    // MARK: HTML fullscreen

    func testPageFullscreenHidesTheChromeOfItsWindowOnly() {
        var a: Tab!
        var b: Tab!
        let model = makeModel { store in
            a = store.addTab(kind: .today, title: "A", url: URL(string: "https://a.test")!)
            b = store.addTab(kind: .today, title: "B", url: URL(string: "https://b.test")!)
            store.selectTab(a.id)
        }
        XCTAssertEqual(model.pageEnteredFullscreen(tabID: a.id, engineTabID: 5, windowIsFullscreen: false),
                       [.hideChrome, .enterNativeFullscreen])
        XCTAssertTrue(model.isHTMLFullscreen(in: nil))
        XCTAssertEqual(model.pageEnteredFullscreen(tabID: a.id, engineTabID: 5, windowIsFullscreen: true), [], "a repeat enter is ignored")
        XCTAssertEqual(model.pageExitedFullscreen(engineTabID: 6), [], "another tab's exit is ignored")
        model.store.selectTab(b.id)
        XCTAssertFalse(model.isHTMLFullscreen(in: nil), "a window showing another tab keeps its chrome")
        model.store.selectTab(a.id)
        XCTAssertEqual(model.pageExitedFullscreen(engineTabID: 5), [.restoreChrome(sidebarVisible: true), .exitNativeFullscreen])
        XCTAssertFalse(model.isHTMLFullscreen(in: nil))

        _ = model.pageEnteredFullscreen(tabID: a.id, engineTabID: 5, windowIsFullscreen: false)
        XCTAssertEqual(model.windowExitedFullscreen(), [.restoreChrome(sidebarVisible: true), .exitPageFullscreen],
                       "leaving native fullscreen ends the page's")
        XCTAssertNil(model.htmlFullscreen)
    }

    // MARK: Dangerous downloads

    func testKeepAndDiscardUseTheEngineWarning() {
        let controller = DownloadsController(fileURL: nil)
        let backend = DangerBackend()
        controller.chromium = backend
        controller.apply(DownloadEvent(kind: .created, guid: "d", url: "https://f.test/x.sh", targetPath: "/tmp/x.sh",
                                       receivedBytes: 10, totalBytes: 100, state: .inProgress, dangerType: 3), source: .chromium)
        let record = controller.records[0]
        XCTAssertTrue(controller.needsDecision(record), "the danger code warns before the engine's answer")
        XCTAssertFalse(controller.canKeep(record), "Keep needs the engine's warning")
        XCTAssertFalse(controller.keep("d"))

        controller.updateWarning(DownloadWarning(dangerType: 3, insecureStatus: 1, isDangerous: true, isInsecure: false), for: "d")
        XCTAssertTrue(controller.canKeep(record))
        XCTAssertEqual(controller.warningText(for: record), "This file is dangerous")
        XCTAssertTrue(controller.hasDangerous)
        XCTAssertTrue(controller.keep("d"))
        XCTAssertEqual(backend.decisions.last?.0, .keep)

        controller.discard("d")
        XCTAssertEqual(backend.decisions.last?.0, .discard, "Discard removes it through the engine")
        XCTAssertTrue(backend.removes.isEmpty)

        controller.apply(DownloadEvent(kind: .completed, guid: "d", url: "https://f.test/x.sh", targetPath: "/tmp/x.sh",
                                       receivedBytes: 100, totalBytes: 100, state: .complete, dangerType: 6), source: .chromium)
        XCTAssertFalse(controller.needsDecision(controller.records[0]))
        XCTAssertNil(controller.warnings["d"], "finished items drop their warning")
    }
}

/// The one session a suggest request goes through, against a local server (security MS-02,
/// MS-09, MS-10; `docs/releases/next/mac-suggestions-audit.md`): what a request carries.
final class SuggestSessionTests: XCTestCase {
    private func get(_ url: URL) -> (Data?, URLResponse?) {
        let done = expectation(description: url.path)
        var result: (Data?, URLResponse?) = (nil, nil)
        URLSessionSuggestFetcher.session.dataTask(with: URLSessionSuggestFetcher.request(for: url)) { data, response, _ in
            result = (data, response)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return result
    }

    func testTheSessionKeepsNoCookiesNoCacheAndNoCredentialsAndSaysDarni() {
        for configuration in [URLSessionSuggestFetcher.sessionConfiguration(), URLSessionSuggestFetcher.session.configuration] {
            XCTAssertNil(configuration.identifier, "not a background session")
            XCTAssertNil(configuration.httpCookieStorage)
            XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
            XCTAssertFalse(configuration.httpShouldSetCookies)
            XCTAssertNil(configuration.urlCache)
            XCTAssertNil(configuration.urlCredentialStorage)
            XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
            XCTAssertEqual(configuration.httpAdditionalHeaders as? [String: String], ["User-Agent": "Darni"])
        }
        XCTAssertTrue(URLSessionSuggestFetcher.session.delegate is SuggestNoRedirects)
        let request = URLSessionSuggestFetcher.request(for: URL(string: "https://suggest.test/?q=a")!)
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.allHTTPHeaderFields?["Cookie"])
    }

    /// The real session and the real request: a cookie the provider sets is never sent back,
    /// a cookie the app holds for the provider is not sent, the user agent is "Darni" and no
    /// more, nothing says where the request came from, and a redirect is not followed.
    /// `fetch` itself refuses plain http, so the session is asked directly.
    func testOnRealRequestsNoCookieGoesToTheProviderAndARedirectIsNotFollowed() throws {
        let server = try WebKitFixtureServer()
        defer { server.stop() }
        let body = Data(#"["we",["weather"]]"#.utf8)
        server.route("/first", .init(type: "application/json", headers: ["Set-Cookie": "tracked=yes; Path=/"], body: body))
        server.route("/second", .init(type: "application/json", body: body))
        server.route("/moved", .init(status: 302, headers: ["Location": "/elsewhere"]))
        server.route("/elsewhere", .init(type: "application/json", body: body))
        // A cookie in the process's own store for the provider's host, as a default session would send.
        let held = try XCTUnwrap(HTTPCookie(properties: [.name: "held", .value: "yes", .domain: "127.0.0.1", .path: "/"]))
        HTTPCookieStorage.shared.setCookie(held)
        defer { HTTPCookieStorage.shared.deleteCookie(held) }

        XCTAssertEqual((get(server.url("/first")).1 as? HTTPURLResponse)?.statusCode, 200)
        let (data, response) = get(server.url("/second?q=we"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data.map { SearchSuggestionParser.parse($0) }, ["weather"])
        for path in ["/first", "/second"] {
            let request = try XCTUnwrap(server.requests(for: path).first, path)
            XCTAssertNil(request.headers["cookie"], "\(path): a cookie went to the provider")
            XCTAssertNil(request.headers["referer"], path)
            XCTAssertNil(request.headers["authorization"], path)
            XCTAssertEqual(request.headers["user-agent"], "Darni", "\(path): the user agent names more than Darni")
            // What the system adds by itself. `Cache-Control: no-cache` comes with the request's
            // cache policy (nothing is read from a cache); the iOS apps' request has it too.
            let known: Set<String> = ["host", "accept", "accept-language", "accept-encoding", "user-agent", "connection", "cache-control"]
            XCTAssertTrue(Set(request.headers.keys).isSubset(of: known), "\(path): a header that was not reviewed: \(request.headers)")
            XCTAssertEqual(request.headers["accept"], "*/*", "\(path): Darni adds no Accept of its own")
            XCTAssertEqual(request.headers["cache-control"] ?? "no-cache", "no-cache", path)
            print("[suggest-audit] \(path) headers: \(request.headers.sorted { $0.key < $1.key })")
        }
        XCTAssertEqual(server.requests(for: "/second").first?.query, "q=we")

        XCTAssertEqual((get(server.url("/moved")).1 as? HTTPURLResponse)?.statusCode, 302, "the redirect comes back unfollowed")
        XCTAssertTrue(server.requests(for: "/elsewhere").isEmpty, "the redirect was followed")
    }

    func testTheAnswersCharsetIsRead() throws {
        func response(_ type: String?) -> URLResponse? {
            HTTPURLResponse(url: URL(string: "https://suggest.test/")!, statusCode: 200, httpVersion: nil,
                            headerFields: type.map { ["Content-Type": $0] })
        }
        XCTAssertEqual(URLSessionSuggestFetcher.encoding(of: response("text/xml; charset=ISO-8859-1")), .isoLatin1)
        XCTAssertEqual(URLSessionSuggestFetcher.encoding(of: response("application/json; charset=utf-8")), .utf8)
        XCTAssertNil(URLSessionSuggestFetcher.encoding(of: response("text/xml")))
        XCTAssertNil(URLSessionSuggestFetcher.encoding(of: response("text/xml; charset=no-such-charset")))
        XCTAssertNil(URLSessionSuggestFetcher.encoding(of: nil))
    }

    /// MS-15: with the switch on by default, a test that types in a command bar must not reach
    /// a real search engine. The real fetcher starts no request in a test process.
    func testTheRealFetcherStartsNoRequestInATestProcess() {
        XCTAssertTrue(ShellFileLog.isTestProcess)
        let done = expectation(description: "refused")
        let fetch = URLSessionSuggestFetcher().fetch(URL(string: "https://duckduckgo.com/ac/?q=test&type=list")!) { answer in
            XCTAssertNil(answer)
            done.fulfill()
        }
        XCTAssertFalse(fetch is URLSessionDataTask, "a request was started")
        wait(for: [done], timeout: 1)
    }

    func testPlainHTTPIsRefusedBeforeARequestStarts() {
        let done = expectation(description: "rejected")
        let fetch = URLSessionSuggestFetcher().fetch(URL(string: "http://127.0.0.1:9/?q=secret")!) { answer in
            XCTAssertNil(answer)
            done.fulfill()
        }
        wait(for: [done], timeout: 1)
        fetch.cancel()
    }

    /// MS-10: no redirect is followed, to https or to anything else.
    func testEveryRedirectIsRefused() {
        let delegate = SuggestNoRedirects()
        let source = URL(string: "https://suggest.test/?q=secret")!
        let response = HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: source)
        defer { session.invalidateAndCancel() }
        for target in ["http://suggest.test/?q=secret", "https://suggest.test/?q=secret", "https://elsewhere.test/?q=secret"] {
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: response,
                                newRequest: URLRequest(url: URL(string: target)!)) {
                XCTAssertNil($0, target)
            }
        }
    }
}

/// Source rules of the shell's suggestions (security's conditions of 2026-12-05). The
/// Chromium files are not compiled by `swift test`, so these read the sources themselves.
final class ShellSuggestionSourceTests: XCTestCase {
    private func sources() throws -> [(name: String, code: String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        var found: [(String, String)] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            // Code only: a comment may name what the code must not call.
            let code = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
                line.range(of: "//").map { line[..<$0.lowerBound] } ?? line
            }.joined(separator: "\n")
            found.append((String(file.path.dropFirst(root.path.count + 1)), code))
        }
        XCTAssertGreaterThan(found.count, 300, "the shell's sources were not found at \(root.path)")
        return found
    }

    /// MS-01, MS-02, MS-06: nothing in the shell starts the engine's autocomplete, whose
    /// SearchProvider asks the search engine with the profile's cookies and Chrome's codes.
    func testNothingInTheShellCallsTheEnginesAutocomplete() throws {
        for (name, code) in try sources() {
            for call in ["ReArcAutocompleteStart", "ReArcAutocompleteStop", "startAutocomplete(", "stopAutocomplete("] {
                XCTAssertFalse(code.contains(call), "\(name) calls \(call): the engine's own suggest must stay unused")
            }
        }
    }

    /// One file makes the suggest request, through one session, and no shell code builds a
    /// request from an engine's own suggest address (`suggestURL`).
    func testOneFileAsksForSuggestionsThroughOneSessionAtPinnedAddressesOnly() throws {
        let all = try sources()
        let home = "ReArc/CommandBar/CommandBarServices.swift"
        XCTAssertEqual(all.filter { $0.code.contains("SearchSuggestionParser") && $0.name.hasPrefix("ReArc/") }.map(\.name), [home])
        XCTAssertEqual(all.filter { $0.code.contains("SearchSuggestionRules.url(") }.map(\.name), [home], "one place builds a suggest request")
        for (name, code) in all where name.hasPrefix("ReArc/") {
            XCTAssertFalse(code.contains("suggestURL("), "\(name) builds a request from an engine's own suggest address")
        }
        let file = try XCTUnwrap(all.first { $0.name == home }).code
        XCTAssertEqual(file.components(separatedBy: "URLSession(configuration:").count - 1, 1, "one session")
        XCTAssertEqual(file.components(separatedBy: ".dataTask(").count - 1, 1, "one place sends")
        for line in ["let configuration = URLSessionConfiguration.ephemeral", "configuration.httpCookieStorage = nil",
                     "configuration.httpCookieAcceptPolicy = .never", "configuration.httpShouldSetCookies = false",
                     "configuration.urlCache = nil", "configuration.urlCredentialStorage = nil",
                     "request.httpShouldHandleCookies = false", "guard !isPrivate, let engine, let (url, format) = request(text, engine)"] {
            XCTAssertTrue(file.contains(line), "the suggest session has \"\(line)\"")
        }
        // Only the bench stands in its own fetcher and request, and only the model names the engine to ask.
        XCTAssertEqual(all.filter { $0.code.contains("suggestions.request = ") || $0.code.contains("suggestions.fetcher = ") }.map(\.name),
                       ["ReArc/Chromium/ChromiumBench.swift"])
        XCTAssertEqual(all.filter { $0.code.contains("suggestionsFrom: commandBarSuggestionEngine") }.map(\.name), ["ReArc/BrowserViewModel.swift"])
    }
}
