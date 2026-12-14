import Foundation
import XCTest
@testable import SidebarModel

/// What the person typed is the first row, the one Return takes (owner's
/// report, 2026-12-13). They typed "inst": the field filled in
/// "instagram.com", the first row was a tab in another space, the search for
/// "inst" was seventh, and nothing they could press searched for "inst".
///
/// The rows and the one URL-or-search rule (`URLEntry.classify`). The shell's
/// side (the field, Return, ⌘L, a private window) is `CommandBarSearchFirstShellTests`.
final class CommandBarSearchFirstTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func url(_ string: String) -> URL { URL(string: string)! }

    /// The owner's bar: the space on screen, and "Imara" with a tab whose
    /// page is on Instagram; Instagram and other "inst" pages in history.
    private func ownerStore() -> (store: SidebarStore, elsewhere: Tab, history: VisitHistory) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let imara = store.addSpace(name: "Imara", profileID: store.activeProfileID)
        let elsewhere = store.addTab(kind: .pinned, title: "SANNE Official", url: url("https://www.instagram.com/sanne.official/"), in: imara.id)
        store.addTab(kind: .today, title: "Install guide", url: url("https://docs.example/install"), in: imara.id)
        let shown = store.addTab(kind: .today, title: "Notes", url: url("https://notes.example/"))
        store.selectTab(shown.id)
        var history = VisitHistory()
        history.recordVisit(url: url("https://www.instagram.com/"), title: "(9+) Instagram", at: now)
        history.recordVisit(url: url("https://instructables.example/"), title: "Instructables", at: now)
        return (store, elsewhere, history)
    }

    // MARK: The first row

    func testTypedWordsSearchFirstAndThatRowIsTheOneReturnTakes() {
        let (store, elsewhere, history) = ownerStore()
        let results = CommandBarSearch.results(for: "inst", in: store, history: history, searchProvider: .google,
                                               completion: "instagram.com", now: now)
        let first = results.first
        XCTAssertEqual(first?.kind, .search, "row 0 searches")
        XCTAssertEqual(first?.title, "Search Google for “inst”")
        XCTAssertEqual(first?.destinationURL, SearchProvider.google.searchURL(for: "inst"), "for exactly the typed text")
        XCTAssertEqual(results.filter { $0.kind == .search }.count, 1, "listed once")
        // The rest is still there, under it.
        XCTAssertGreaterThan(results.firstIndex { $0.tabID == elsewhere.id } ?? 0, 0, "the tab in Imara is one of the rows below")
        XCTAssertTrue(results.contains { $0.kind == .history && $0.destinationURL?.host() == "instructables.example" })
    }

    func testTheSearchNamesTheDefaultEngineOfTheProfile() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        XCTAssertEqual(CommandBarSearch.results(for: "red pandas", in: store, now: now).first?.title, "Search DuckDuckGo for “red pandas”")
        XCTAssertEqual(CommandBarSearch.results(for: "  red pandas ", in: store, searchProvider: .google, now: now).first?.title,
                       "Search Google for “red pandas”", "the text without the spaces round it")
        // The engine's own keyword search goes somewhere else: no engine is named, and the row says where.
        let elsewhere = CommandBarLiveResults(query: "yt cats", classification: .search(url("https://www.youtube.com/results?search_query=cats")))
        let keyword = CommandBarSearch.results(for: "yt cats", in: store, live: elsewhere, searchProvider: .google, now: now).first
        XCTAssertEqual(keyword?.title, "Search for “yt cats”")
        XCTAssertEqual(keyword?.subtitle, "www.youtube.com")
    }

    func testATypedAddressOpensFirst() {
        let (store, _, history) = ownerStore()
        let cases: [(typed: String, opens: String)] = [
            ("instagram.com", "https://instagram.com"),
            ("www.instagram.com/sanne.official/", "https://www.instagram.com/sanne.official/"),
            ("https://example.com/a?b=1", "https://example.com/a?b=1"),
            ("localhost:3000", "http://localhost:3000"),
            ("localhost", "http://localhost"),
            ("192.168.1.10", "http://192.168.1.10"),
            ("192.168.1.10:8080/admin", "http://192.168.1.10:8080/admin"),
            ("nas:5000", "http://nas:5000"),
            ("[::1]:9000", "http://[::1]:9000"),
            ("about:blank", "about:blank"),
        ]
        for (typed, opens) in cases {
            let results = CommandBarSearch.results(for: typed, in: store, history: history, now: now)
            XCTAssertEqual(results.first?.kind, .openURL, typed)
            XCTAssertEqual(results.first?.destinationURL?.absoluteString, opens, typed)
            XCTAssertFalse(results.contains { $0.kind == .search }, "\(typed): an address, not a search")
        }
        XCTAssertEqual(CommandBarSearch.results(for: "instagram.com", in: store, now: now).first?.title, "Open instagram.com")
    }

    func testATabInAnotherSpaceIsNeverTheFirstRow() {
        let (store, elsewhere, history) = ownerStore()
        // Words, the start of its site, its title, its own address and a part of it.
        for typed in ["inst", "insta", "instagram", "sanne", "SANNE Official", "official", "instagram.com",
                      "https://www.instagram.com/sanne.official/", "www.instagram.com/sanne", "install", "i"] {
            for completion in [nil, "instagram.com"] {
                let results = CommandBarSearch.results(for: typed, in: store, history: history, completion: completion, now: now)
                XCTAssertNotEqual(results.first?.kind, .openTab, "'\(typed)': no tab leads")
                XCTAssertNil(results.first?.tabID, "'\(typed)'")
                XCTAssertTrue([.search, .openURL].contains(results.first?.kind), "'\(typed)': the typed text leads")
            }
        }
        // Its own address typed in full: the address opens, and the tab is the next row.
        let exact = CommandBarSearch.results(for: "https://www.instagram.com/sanne.official/", in: store, now: now)
        XCTAssertEqual(exact.first?.kind, .openURL)
        XCTAssertEqual(exact.dropFirst().first?.tabID, elsewhere.id, "Switch to Tab is one ↓ away")
    }

    func testTheRowsBelowKeepTheirOrder() {
        let (store, elsewhere, history) = ownerStore()
        let results = CommandBarSearch.results(for: "inst", in: store, history: history, now: now)
        // As before: strong tab matches, then history, then weaker tabs. Only the search moved, to the top.
        XCTAssertEqual(results.map(\.kind).first, .search)
        let tab = results.firstIndex { $0.tabID == elsewhere.id }!
        let install = results.firstIndex { $0.title == "Install guide" }!
        let page = results.firstIndex { $0.kind == .history }!
        XCTAssertLessThan(tab, page, "open tabs before history")
        XCTAssertLessThan(install, page)
        XCTAssertEqual(results.dropFirst().filter { $0.kind == .search }.count, 0)
    }

    // MARK: Nothing stands in for the typed text

    func testACompletionNeverChangesTheFirstRow() {
        let (store, _, history) = ownerStore()
        let plain = CommandBarSearch.results(for: "inst", in: store, history: history, now: now)
        let completed = CommandBarSearch.results(for: "inst", in: store, history: history, completion: "instagram.com", now: now)
        XCTAssertEqual(completed.first, plain.first, "the same row 0 with or without a site the text begins")
        XCTAssertEqual(completed.first?.destinationURL, SearchProvider.duckDuckGo.searchURL(for: "inst"))
        XCTAssertFalse(completed.prefix(1).contains { $0.destinationURL?.host()?.contains("instagram") == true })

        // With no tab on that site, the site is a row of its own, under the first.
        let bare = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let rows = CommandBarSearch.results(for: "inst", in: bare, completion: "instagram.com", now: now)
        XCTAssertEqual(rows[0].kind, .search)
        XCTAssertEqual(rows[1].id, CommandBarSearch.completionID("instagram.com"))
        XCTAssertEqual(rows[1].destinationURL, url("https://instagram.com/"))
    }

    func testTheEnginesAnswerIsTakenOnlyForTheAddressTyped() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        func first(_ typed: String, _ classification: InputClassification) -> CommandBarSearch.Result? {
            CommandBarSearch.results(for: typed, in: store, live: CommandBarLiveResults(query: typed, classification: classification),
                                     now: now).first
        }
        // An engine that answered "inst" with the site it completes to would be a completion: not taken.
        let completed = first("inst", .url(url("https://www.instagram.com/")))
        XCTAssertEqual(completed?.kind, .search)
        XCTAssertEqual(completed?.destinationURL, SearchProvider.duckDuckGo.searchURL(for: "inst"))
        // A host of that very name is the address typed (an intranet name the engine knows).
        XCTAssertEqual(first("wiki", .url(url("http://wiki/")))?.destinationURL, url("http://wiki/"))
        XCTAssertEqual(first("localhost", .url(url("http://localhost/")))?.kind, .openURL)
        // Longer text is the engine's to read, both ways.
        XCTAssertEqual(first("instagram.com", .url(url("https://instagram.com/")))?.destinationURL, url("https://instagram.com/"))
        XCTAssertEqual(first("localhost:3000", .url(url("http://localhost:3000/")))?.destinationURL, url("http://localhost:3000/"))
        XCTAssertEqual(first("node.js", .search(url("https://duckduckgo.com/?q=node.js")))?.kind, .search)
        XCTAssertEqual(first("inst", .search(url("https://duckduckgo.com/?q=inst")))?.kind, .search)
        // An answer for other text is no answer.
        let stale = CommandBarSearch.results(for: "inst", in: store,
                                             live: CommandBarLiveResults(query: "instagram.com", classification: .url(url("https://instagram.com/"))),
                                             now: now).first
        XCTAssertEqual(stale?.kind, .search)

        XCTAssertTrue(URLEntry.isTyped(url("https://www.wiki/"), as: "WIKI/"))
        XCTAssertFalse(URLEntry.isTyped(url("https://wikipedia.org/"), as: "wiki"))
        XCTAssertFalse(URLEntry.isTyped(url("about:blank"), as: "about"))
    }

    // MARK: An address Darni does not open (security CB-01)

    /// Text with a scheme is an address. One Darni refuses is never a search
    /// by default: it can carry a local path, a user name or a page's
    /// content. Its first row says so and has nowhere to go; the search is
    /// the row under it, for the person to choose.
    func testARefusedAddressLeadsWithARowThatGoesNowhere() {
        let (store, _, history) = ownerStore()
        let refused: [(typed: String, engine: NavigationURLPolicy.EngineSchemes, says: String)] = [
            ("chrome://flags", .chromium, "Darni doesn't open this chrome address"),
            ("chrome://glic", .chromium, "Darni doesn't open this chrome address"),
            ("chrome://settings", [], "Darni doesn't open this chrome address"),
            ("javascript:alert(document.cookie)", .chromium, "Darni doesn't open javascript addresses"),
            ("JavaScript:void(0)", [], "Darni doesn't open javascript addresses"),
            ("view-source:https://bank.example/account?id=42", [], "Darni doesn't open this view-source address"),
            ("view-source:javascript:alert(1)", .chromium, "Darni doesn't open this view-source address"),
            ("about:config", .chromium, "Darni doesn't open this about address"),
            ("mailto:someone@example.com", .chromium, "Darni doesn't open mailto addresses"),
            ("tel:+971501234567", .chromium, "Darni doesn't open tel addresses"),
            ("ftp://files.example/Users/someone/contract.pdf", .chromium, "Darni doesn't open ftp addresses"),
            ("chrome-untrusted://glic/", .chromium, "Darni doesn't open chrome-untrusted addresses"),
            ("smb://nas/Users/someone/Documents", .chromium, "Darni doesn't open smb addresses"),
        ]
        for (typed, engine, says) in refused {
            XCTAssertNil(URLEntry.resolve(typed, engine: engine), "\(typed) opens nothing")
            let search = SearchProvider.duckDuckGo.searchURL(for: typed)
            // Whatever the engine says of it, a search or an address the shell refuses.
            let lives: [CommandBarLiveResults?] = [nil, CommandBarLiveResults(query: typed, classification: search.map(InputClassification.search)),
                                                   CommandBarLiveResults(query: typed, classification: URL(string: typed).map(InputClassification.url))]
            for live in lives {
                let results = CommandBarSearch.results(for: typed, in: store, navigationSchemes: engine, history: history, live: live, now: now)
                let first = results.first
                XCTAssertEqual(first?.kind, .refused, "\(typed): the first row is not a search")
                XCTAssertEqual(first?.title, says, typed)
                XCTAssertNil(first?.destinationURL, "\(typed): Return on it has nowhere to go")
                XCTAssertNil(first?.tabID)
                XCTAssertNil(first?.commandAction)
                XCTAssertEqual(CommandBarSearch.rowActions(for: first!), [], "and nothing to copy")
                XCTAssertEqual(results.dropFirst().first?.kind, .search, "\(typed): the search is the row below")
                XCTAssertEqual(results.dropFirst().first?.destinationURL, search, "for the person to choose")
                XCTAssertEqual(results.filter { $0.kind == .search || $0.kind == .refused }.count, 2)
                XCTAssertFalse(results.contains { $0.destinationURL.map { !NavigationURLPolicy.allows($0, engine: engine) } == true },
                               "\(typed): no row opens a refused address")
            }
        }
    }

    func testAnAddressWithASchemeDarniOpensIsNeverASearch() {
        let (store, _, history) = ownerStore()
        for typed in ["file:///Users/someone/Documents/contract.pdf", "file:/Users/someone/Documents/contract.pdf",
                      "data:text/html,private-note", "https:/intranet.example/payroll?id=7", "about:blank",
                      "view-source:https://bank.example/account?id=42", "chrome://settings/privacy"] {
            // The engine calling it a search changes nothing: text with a scheme is the shell's to open or refuse.
            let search = SearchProvider.duckDuckGo.searchURL(for: typed)
            for live in [nil, CommandBarLiveResults(query: typed, classification: search.map(InputClassification.search))] {
                let results = CommandBarSearch.results(for: typed, in: store, navigationSchemes: .chromium, history: history, live: live, now: now)
                XCTAssertEqual(results.first?.kind, .openURL, typed)
                XCTAssertEqual(results.first?.destinationURL?.scheme, URLEntry.scheme(of: typed), typed)
                XCTAssertFalse(results.contains { $0.kind == .search || $0.kind == .refused }, "\(typed): no search is offered for an address")
            }
        }
    }

    func testAPathOnThisMacIsItsFileAddressAndNeverASearch() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let cases: [(typed: String, opens: String)] = [
            ("/Users/someone/Documents/contract.pdf", "file:///Users/someone/Documents/contract.pdf"),
            ("/Users/someone/Documents/", "file:///Users/someone/Documents/"),
            ("/Users/someone/My Notes/plan 2027.txt", "file:///Users/someone/My%20Notes/plan%202027.txt"),
            ("/etc/hosts", "file:///etc/hosts"),
        ]
        for (typed, opens) in cases {
            XCTAssertEqual(URLEntry.resolve(typed)?.absoluteString, opens, typed)
            let results = CommandBarSearch.results(for: typed, in: store, now: now)
            XCTAssertEqual(results.first?.kind, .openURL, typed)
            XCTAssertEqual(results.first?.destinationURL?.absoluteString, opens, typed)
            XCTAssertFalse(results.contains { $0.kind == .search }, "\(typed): a path is not words for a search engine")
        }
        XCTAssertEqual(CommandBarSearch.results(for: "/etc/hosts", in: store, now: now).first?.title, "Open /etc/hosts")
        let home = URLEntry.resolve("~/Documents/contract.pdf")
        XCTAssertEqual(home?.scheme, "file")
        XCTAssertEqual(home?.path, NSHomeDirectory() + "/Documents/contract.pdf")
        XCTAssertEqual(URLEntry.resolve("~")?.path, NSHomeDirectory())
        // And it is not sent for suggestions as it is typed, dotted or not.
        for typed in ["/Users/someone/Documents", "/Users/someone/Documents/contract.pdf", "~/Desktop/plans", "/Us"] {
            XCTAssertFalse(SearchSuggestionRules.isSendable(typed), typed)
        }
        XCTAssertTrue(SearchSuggestionRules.isSendable("users and documents"))
        // A tilde or a slash inside words is still words.
        XCTAssertEqual(URLEntry.resolve("~approx 5")?.host(), "duckduckgo.com")
        XCTAssertEqual(URLEntry.resolve("either/or")?.host(), "duckduckgo.com")
    }

    func testWhatCountsAsAScheme() {
        for (typed, scheme) in [("https://example.com", "https"), ("HTTPS:/example.com", "https"), ("  file:///a  ", "file"),
                                ("javascript:1", "javascript"), ("x-custom://thing", "x-custom"), ("tel:5551234", "tel")] {
            XCTAssertEqual(URLEntry.scheme(of: typed), scheme, typed)
        }
        for typed in ["localhost:3000", "nas:8080/files", "note: buy milk", "site:example.com swift", "define:serendipity",
                      "example.com", ":colon", "3:30 pm", "inst", ""] {
            XCTAssertNil(URLEntry.scheme(of: typed), typed)
        }
        // Any other name:rest with no whitespace is a scheme (security's ruling on CB-02; `SchemeRuleParityTests`).
        XCTAssertEqual(URLEntry.scheme(of: "C:\\Users\\x"), "c")
    }

    // MARK: ⌘L's own address

    func testAnUntouchedAddressKeepsTheTabOnScreenFirstAndNeverAnotherTab() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let other = store.addSpace(name: "Other", profileID: store.activeProfileID)
        // A pinned tab on a deeper page of the site, and the same page open in another space: both rank ahead of a Today tab.
        store.addTab(kind: .pinned, title: "GitHub repo", url: url("https://github.com/judioo/darni"))
        store.addTab(kind: .pinned, title: "GitHub", url: url("https://github.com/"), in: other.id)
        let shown = store.addTab(kind: .today, title: "GitHub", url: url("https://github.com/"))
        store.selectTab(shown.id)

        let untouched = CommandBarSearch.results(for: "https://github.com/", in: store, typedAddressFirst: false, now: now)
        XCTAssertEqual(untouched.first?.tabID, shown.id, "Return stays on the tab on screen: nothing reloads, no other tab is chosen")
        XCTAssertFalse(untouched.contains { $0.kind == .openURL && $0.destinationURL == shown.url }, "the page is the tab")
        // Any edit: the typed text leads again.
        let edited = CommandBarSearch.results(for: "https://github.com/", in: store, now: now)
        XCTAssertEqual(edited.first?.kind, .openURL)
        XCTAssertEqual(edited.first?.destinationURL, url("https://github.com/"))
        // An address the tab on screen does not show has no tab to stay on: it opens.
        XCTAssertEqual(CommandBarSearch.results(for: "https://example.org/", in: store, typedAddressFirst: false, now: now).first?.kind, .openURL)
    }

    // MARK: Unchanged

    func testAnEmptyFieldAndCommandModeAreUnchanged() {
        let (store, elsewhere, history) = ownerStore()
        XCTAssertEqual(CommandBarSearch.results(for: "", in: store, history: history, now: now), [], "no rows of the ranking for no text")
        XCTAssertEqual(CommandBarSearch.results(for: "   ", in: store, history: history, completion: "instagram.com", now: now), [])
        // The empty ⌘T bar's own list: recent tabs, not the one on screen, as Switch to Tab rows.
        let recent = CommandBarSearch.recentTabResults(in: store)
        XCTAssertFalse(recent.isEmpty)
        XCTAssertTrue(recent.allSatisfy { $0.kind == .openTab })
        XCTAssertTrue(recent.contains { $0.tabID == elsewhere.id })
        XCTAssertFalse(recent.contains { $0.tabID == store.selectedTabID })
        // ">" lists commands only: no search row, no open row.
        let commands = CommandBarSearch.results(for: ">tab", in: store, history: history, now: now)
        XCTAssertFalse(commands.isEmpty)
        XCTAssertTrue(commands.allSatisfy { $0.kind == .command })
    }

    func testACommandsOwnTitleStillComesUpUnderTheSearchAndTheTabs() {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        var history = VisitHistory()
        history.recordVisit(url: url("https://peek.example/"), title: "Peek example", at: now)
        let results = CommandBarSearch.results(for: "peek", in: store, history: history, now: now)
        XCTAssertEqual(results.first?.kind, .search)
        XCTAssertEqual(results[1].kind, .command, "Peek at URL… straight after the search, ahead of history")
        XCTAssertLessThan(1, results.firstIndex { $0.kind == .history } ?? 0)
    }

    // MARK: The one rule

    func testTheRuleForAddressesAndSearches() {
        func kind(_ typed: String, engine: NavigationURLPolicy.EngineSchemes = []) -> String {
            switch URLEntry.classify(typed, engine: engine) {
            case .url(let url): return "open \(url.absoluteString)"
            case .search: return "search"
            case nil: return "nothing"
            }
        }
        // Words.
        for typed in ["inst", "instagram", "red pandas", "example.com/a b", "what is 3.5", "3.5", "v1.2", "e.g.", "someone@example.com",
                      "note: buy milk", "site:example.com swift", "define:serendipity", "C++", "wiki/Main_Page", "a.b", "-x.com"] {
            XCTAssertEqual(kind(typed), "search", typed)
        }
        // Addresses.
        XCTAssertEqual(kind("instagram.com"), "open https://instagram.com")
        XCTAssertEqual(kind("  Sub.Example.co.uk/Path?q=1#top  "), "open https://Sub.Example.co.uk/Path?q=1#top")
        XCTAssertEqual(kind("example.com."), "open https://example.com.")
        XCTAssertEqual(kind("example.com:8443"), "open http://example.com:8443")
        XCTAssertEqual(kind("localhost"), "open http://localhost")
        XCTAssertEqual(kind("LOCALHOST:3000/api"), "open http://LOCALHOST:3000/api")
        XCTAssertEqual(kind("app.localhost"), "open http://app.localhost")
        XCTAssertEqual(kind("10.0.0.1"), "open http://10.0.0.1")
        XCTAssertEqual(kind("[::1]"), "open http://[::1]")
        XCTAssertEqual(kind("https://example.com/a b"), "open https://example.com/a%20b", "a scheme makes it an address, spaces and all")
        XCTAssertEqual(kind("data:text/html,hi"), "open data:text/html,hi")
        XCTAssertEqual(kind("chrome://settings", engine: .chromium), "open chrome://settings")
        // Not a port, not an address. A name, a colon and more with no whitespace is a scheme,
        // and one Darni does not open (security's ruling on CB-02): nothing, never a search.
        XCTAssertEqual(kind("localhost:99999"), "nothing")
        XCTAssertEqual(kind("nas:port"), "nothing")
        XCTAssertEqual(kind("256.1.1.1"), "search")
        // Addresses the shell refuses are nothing here, never a search (the command bar's first row says so).
        XCTAssertEqual(kind("chrome://settings"), "nothing")
        XCTAssertEqual(kind("chrome://flags", engine: .chromium), "nothing")
        XCTAssertEqual(kind("javascript:alert(1)"), "nothing")
        XCTAssertEqual(kind("tel:5551234"), "nothing")
        XCTAssertEqual(kind("ftp://files.example/a"), "nothing")
        // A known scheme written without its slashes is still that scheme, and a path is a file.
        XCTAssertEqual(kind("https:/example.com/a"), "open https:/example.com/a")
        XCTAssertEqual(kind("/etc/hosts"), "open file:///etc/hosts")
        XCTAssertEqual(kind(""), "nothing")
        XCTAssertEqual(kind("   "), "nothing")
        // `resolve` is the same rule's address.
        XCTAssertEqual(URLEntry.resolve("localhost:3000")?.absoluteString, "http://localhost:3000")
        XCTAssertEqual(URLEntry.resolve("inst", provider: .google), SearchProvider.google.searchURL(for: "inst"))
    }
}
