import Foundation
import XCTest
@testable import SidebarModel

/// The Mac's side of the one table (`SchemeRuleParity`, security's ruling on CB-02): what
/// `URLEntry` says of each row, what the command bar's rows are for it, and that nothing the
/// rule calls a scheme is sent for suggestions. iOS runs the same table in
/// `SchemeRuleParityMobileTests`; the shell's side (Return on every route, the suggest request)
/// is `CommandBarSearchFirstShellTests`.
final class SchemeRuleParityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let provider = SearchProvider.duckDuckGo

    private func store() -> SidebarStore { SidebarStore(spaces: [Space(name: "Main", sortRank: "a")]) }

    /// The table's answer as `URLEntry.Typed`.
    private func expected(_ row: SchemeRuleParity.Case) -> URLEntry.Typed {
        switch row.mac {
        case .address(let address): return .address(URL(string: address)!)
        case .search: return .search(provider.searchURL(for: row.typed.trimmingCharacters(in: .whitespacesAndNewlines))!)
        case .refused(let scheme): return .refused(scheme: scheme)
        case .nothing: return .nothing
        }
    }

    // MARK: The rule

    func testEveryRowHasTheRuledScheme() {
        for row in SchemeRuleParity.cases {
            XCTAssertEqual(URLEntry.scheme(of: row.typed), row.scheme, "rule \(row.rule): \(row.typed)")
        }
    }

    func testEveryRowIsWhatTheTableSays() {
        for row in SchemeRuleParity.cases {
            XCTAssertEqual(URLEntry.typed(row.typed, provider: provider), expected(row), "rule \(row.rule): \(row.typed)")
            // `classify` and `resolve` are the same rule: a refused address is nothing there.
            XCTAssertEqual(URLEntry.resolve(row.typed, provider: provider), expected(row).destinationURL, row.typed)
        }
    }

    func testTheRuledNamesAreTheRulesNames() {
        XCTAssertEqual(URLEntry.knownSchemes, Set(SchemeRuleParity.knownSchemes))
        XCTAssertEqual(URLEntry.searchOperators, Set(SchemeRuleParity.searchOperators))
        XCTAssertEqual(SchemeRuleParity.knownSchemes.count, 29)
        XCTAssertEqual(SchemeRuleParity.searchOperators.count, 18)
        XCTAssertTrue(URLEntry.knownSchemes.isDisjoint(with: URLEntry.searchOperators))
    }

    /// Step 2: every known name is a scheme with nothing after it, with text after it, and
    /// with whitespace in the text.
    func testAKnownSchemeIsASchemeWithOrWithoutWhitespace() {
        for name in SchemeRuleParity.knownSchemes {
            for typed in ["\(name):", "\(name):x", "\(name):12345", "\(name): two words", "\(name):two words", name.uppercased() + ":x"] {
                XCTAssertEqual(URLEntry.scheme(of: typed), name, typed)
                if case .search = URLEntry.classify(typed, provider: provider) { XCTFail("\(typed) is never a search") }
            }
        }
    }

    /// Step 3: every operator is words, with or without a space; with `//` it is step 1's.
    func testASearchOperatorIsWordsWithOrWithoutASpace() {
        for name in SchemeRuleParity.searchOperators {
            for typed in ["\(name):fennel", "\(name): fennel", "\(name):fennel seeds", "\(name):example.com", name.uppercased() + ":fennel"] {
                XCTAssertNil(URLEntry.scheme(of: typed), typed)
                XCTAssertEqual(URLEntry.typed(typed, provider: provider), .search(provider.searchURL(for: typed)!), typed)
            }
            XCTAssertEqual(URLEntry.scheme(of: "\(name)://x"), name)
        }
    }

    /// Steps 4 and 5 at their edges.
    func testAPortIsAPortAndAnyOtherNameNeedsTheWholeTextWithoutWhitespace() {
        // A port: 1 to 65535, then the end or the rest of an address.
        for typed in ["nas:1", "nas:65535", "nas:8080/", "nas:8080/a b", "nas:8080?x", "nas:8080#top", "my-nas.local:8080"] {
            XCTAssertNil(URLEntry.scheme(of: typed), typed)
        }
        // Not a port: the name is a scheme when nothing in the text is whitespace.
        for typed in ["nas:0", "nas:65536", "nas:99999", "localhost:99999", "nas:8080x", "nas:port", "someapp:8080:1",
                      "user:secret@example.com", "C:\\Users\\someone"] {
            XCTAssertNotNil(URLEntry.scheme(of: typed), typed)
            XCTAssertNil(URLEntry.resolve(typed, provider: provider), "\(typed) opens nothing and is no search")
        }
        // Whitespace anywhere: words.
        for typed in ["note: buy milk", "note:buy milk", "todo:call mum tomorrow", "nas:8080 files", "re:\tthe plan"] {
            XCTAssertNil(URLEntry.scheme(of: typed), typed)
            XCTAssertEqual(URLEntry.typed(typed, provider: provider), .search(provider.searchURL(for: typed)!), typed)
        }
        // A name and two colons is code: words, with the search first.
        for typed in ["std::vector", "std::vector<int>", "Foo::bar()", "ns::", "a::b::c"] {
            XCTAssertNil(URLEntry.scheme(of: typed), typed)
            XCTAssertEqual(URLEntry.typed(typed, provider: provider), .search(provider.searchURL(for: typed)!), typed)
        }
        // Only for a name that is no scheme by an earlier step: a known scheme stays one.
        XCTAssertEqual(URLEntry.scheme(of: "mailto::x"), "mailto")
        // A name and a colon with nothing after it is still being typed: words, unless the name is known.
        XCTAssertNil(URLEntry.scheme(of: "localhost:"))
        XCTAssertNil(URLEntry.scheme(of: "someapp:"))
        XCTAssertEqual(URLEntry.scheme(of: "mailto:"), "mailto")
        // No name: no scheme.
        for typed in [":x", "3d:x", "a b:c", "naïve:x", "[::1]:9000", "::1"] {
            XCTAssertNil(URLEntry.scheme(of: typed), typed)
        }
    }

    /// The text is read without the tabs and line breaks in it, as a browser reads an
    /// address: a scheme they hide is still a scheme, never a search, and an address Darni
    /// opens is the address without them.
    func testTabsAndLineBreaksHideNoScheme() {
        let refused = [("java\tscript:alert(1)", "javascript"), ("\tjava\nscript:alert(1)\r\n", "javascript"),
                       ("mailto:a@b.c\n?subject=x", "mailto"), ("mail\r\nto:a@b.c", "mailto"), ("some\tapp:x", "someapp"),
                       ("some\napp://open", "someapp"), ("face\ttime:+15550100", "facetime"), ("chrome:\n//flags", "chrome")]
        for (typed, scheme) in refused {
            XCTAssertEqual(URLEntry.scheme(of: typed), scheme, typed.debugDescription)
            XCTAssertEqual(URLEntry.typed(typed, provider: provider), .refused(scheme: scheme), typed.debugDescription)
            XCTAssertNil(URLEntry.classify(typed, provider: provider), "\(typed.debugDescription) is nothing, never a search")
            XCTAssertNil(URLEntry.resolve(typed, provider: provider), typed.debugDescription)
            // Whatever the engine says of it.
            let asSearch = provider.searchURL(for: typed).map(InputClassification.search)
            XCTAssertEqual(CommandBarSearch.typedDestination(typed, classification: asSearch, engine: [], provider: provider),
                           .refused(scheme: scheme), typed.debugDescription)
            XCTAssertFalse(SearchSuggestionRules.isSendable(typed), typed.debugDescription)
        }
        // An address Darni opens is the text without them.
        XCTAssertEqual(URLEntry.typed("https://exam\tple.com/a\nb", provider: provider), .address(URL(string: "https://example.com/ab")!))
        XCTAssertEqual(URLEntry.typed("about:\tblank", provider: provider), .address(URL(string: "about:blank")!))
        // With a space as well, an unknown name is still words (step 5): the search is for the text as typed.
        for typed in ["note:\tbuy milk", "todo:\ncall mum"] where typed.contains(" ") {
            XCTAssertNil(URLEntry.scheme(of: typed), typed.debugDescription)
            XCTAssertEqual(URLEntry.typed(typed, provider: provider), .search(provider.searchURL(for: typed)!), typed.debugDescription)
        }
        // Text with no scheme is searched as typed: the tabs and line breaks stay in the search.
        // They are dropped only to read the scheme.
        for (typed, query) in [("fennel\tseeds\nand dill", "fennel%09seeds%0Aand%20dill"), ("note:\tbuy milk", "note:%09buy%20milk")] {
            let search = URLEntry.typed(typed, provider: provider).destinationURL
            XCTAssertEqual(search, provider.searchURL(for: typed), typed.debugDescription)
            XCTAssertEqual(search?.query(percentEncoded: true)?.contains(query), true, "\(typed.debugDescription): \(String(describing: search))")
            XCTAssertNotEqual(search, provider.searchURL(for: URLEntry.withoutTabsAndLineBreaks(typed)), typed.debugDescription)
        }
        // Without a scheme nothing changes: a host with a tab in it is words, as before.
        XCTAssertEqual(URLEntry.typed("exam\tple.com", provider: provider), .search(provider.searchURL(for: "exam\tple.com")!))
        XCTAssertEqual(URLEntry.typed("localhost:\t3000", provider: provider), .search(provider.searchURL(for: "localhost:\t3000")!))
    }

    // MARK: The command bar's rows

    /// The first row is the table's answer. A refused scheme leads with the row that goes
    /// nowhere, in the shared words, and its search is the row below.
    func testTheFirstRowIsTheTablesAnswer() {
        let store = store()
        for row in SchemeRuleParity.cases {
            let results = CommandBarSearch.results(for: row.typed, in: store, searchProvider: provider, now: now)
            let typedRows = results.filter { [.openURL, .search, .refused].contains($0.kind) }
            switch expected(row) {
            case .address(let url):
                XCTAssertEqual(results.first?.kind, .openURL, row.typed)
                XCTAssertEqual(results.first?.destinationURL, url, row.typed)
                XCTAssertEqual(typedRows.count, 1, "\(row.typed): no search is offered for an address")
            case .search(let url):
                XCTAssertEqual(results.first?.kind, .search, row.typed)
                XCTAssertEqual(results.first?.destinationURL, url, row.typed)
                XCTAssertEqual(typedRows.count, 1, row.typed)
            case .refused(let scheme):
                XCTAssertEqual(results.first?.kind, .refused, row.typed)
                XCTAssertEqual(results.first?.title, CommandBarSearch.refusalTitle(scheme: scheme), row.typed)
                XCTAssertNil(results.first?.destinationURL, "\(row.typed): Return on it has nowhere to go")
                XCTAssertEqual(CommandBarSearch.rowActions(for: results[0]), [], row.typed)
                XCTAssertEqual(results.dropFirst().first?.kind, .search, "\(row.typed): the search is the row below")
                XCTAssertEqual(results.dropFirst().first?.destinationURL,
                               provider.searchURL(for: row.typed.trimmingCharacters(in: .whitespacesAndNewlines)), row.typed)
                XCTAssertEqual(typedRows.count, 2, row.typed)
            case .nothing:
                XCTAssertTrue(typedRows.isEmpty, row.typed)
            }
        }
    }

    /// Text with a scheme is the shell's to open or refuse, whatever the engine says of it: a
    /// search, the text as an address, or the text as a host and a port ("skype:12345").
    func testAnEnginesAnswerNeverMakesASchemeASearchOrAnotherAddress() {
        let store = store()
        for row in SchemeRuleParity.cases where row.scheme != nil {
            let trimmed = row.typed.trimmingCharacters(in: .whitespacesAndNewlines)
            var answers: [InputClassification?] = [
                provider.searchURL(for: trimmed).map(InputClassification.search),
                URL(string: trimmed).map(InputClassification.url),
                URL(string: "http://\(trimmed)").map(InputClassification.url),
            ]
            // For a scheme the shell refuses, any web address at all.
            if expected(row).refusedScheme != nil { answers.append(.url(URL(string: "https://example.com/")!)) }
            for answer in answers {
                let typed = CommandBarSearch.typedDestination(row.typed, classification: answer, engine: [], provider: provider)
                XCTAssertEqual(typed, expected(row), "\(row.typed), engine says \(String(describing: answer))")
                let first = CommandBarSearch.results(for: row.typed, in: store,
                                                     live: CommandBarLiveResults(query: row.typed, classification: answer),
                                                     searchProvider: provider, now: now).first
                XCTAssertEqual(first?.kind, expected(row).refusedScheme == nil ? .openURL : .refused, row.typed)
            }
        }
        // Without a scheme the engine's address for the text is still taken.
        XCTAssertEqual(CommandBarSearch.typedDestination("nas:8080/files", classification: .url(URL(string: "http://nas:8080/files")!),
                                                         engine: [], provider: provider),
                       .address(URL(string: "http://nas:8080/files")!))
        // A scheme the shell opens keeps the engine's tidier address when the scheme is the same.
        XCTAssertEqual(CommandBarSearch.typedDestination("https:/example.com/a", classification: .url(URL(string: "https://example.com/a")!),
                                                         engine: [], provider: provider),
                       .address(URL(string: "https://example.com/a")!))
    }

    // MARK: The words

    func testTheRefusalWordsAreSharedAndPlain() {
        XCTAssertEqual(CommandBarSearch.refusalTitle(scheme: "facetime"), "Darni doesn't open facetime addresses")
        XCTAssertEqual(CommandBarSearch.refusalTitle(scheme: "mailto"), "Darni doesn't open mailto addresses")
        XCTAssertEqual(CommandBarSearch.refusalTitle(scheme: "x-apple.systempreferences"), "Darni doesn't open x-apple.systempreferences addresses")
        // A scheme of which Darni opens some addresses: this one.
        XCTAssertEqual(CommandBarSearch.refusalTitle(scheme: "file"), "Darni doesn't open this file address")
        XCTAssertEqual(CommandBarSearch.refusalTitle(scheme: "chrome"), "Darni doesn't open this chrome address")
    }

    // MARK: Suggestions

    /// Nothing the rule calls a scheme (steps 1, 2 and 5) is sent for suggestions, whether
    /// Darni opens it or refuses it, and no request address is made for it.
    func testNothingWithASchemeIsSentForSuggestions() throws {
        let pinned = try XCTUnwrap(SearchSuggestionRules.pinnedEngine(for: provider))
        XCTAssertNotNil(SearchSuggestionRules.url(for: "fennel seeds", pinned: pinned), "words are asked about")
        for row in SchemeRuleParity.cases where row.scheme != nil {
            XCTAssertTrue(SearchSuggestionRules.looksLikeAddress(row.typed), row.typed)
            XCTAssertFalse(SearchSuggestionRules.isSendable(row.typed), row.typed)
            XCTAssertNil(SearchSuggestionRules.url(for: row.typed, pinned: pinned), row.typed)
            // As it is typed, letter by letter, from the colon on.
            let colon = try XCTUnwrap(row.typed.firstIndex(of: ":"))
            for end in row.typed.indices[colon...] {
                let typed = String(row.typed[...end])
                XCTAssertNil(SearchSuggestionRules.url(for: typed, pinned: pinned), "\(typed), on the way to \(row.typed)")
            }
        }
        for name in SchemeRuleParity.knownSchemes {
            XCTAssertFalse(SearchSuggestionRules.isSendable("\(name): two words"), name)
        }
        // A tab or a line break does not hide a scheme from the rule (a browser drops them).
        for typed in ["java\tscript:alert(1)", "mail\nto:someone@example.com", "some\tapp:x", "face\r\ntime:+15550100"] {
            XCTAssertFalse(SearchSuggestionRules.isSendable(typed), typed.debugDescription)
            // And on the way there, from the colon on: a name still being typed is not sent either.
            let colon = try XCTUnwrap(typed.firstIndex(of: ":"))
            for end in typed.indices[colon...] {
                XCTAssertFalse(SearchSuggestionRules.isSendable(String(typed[...end])), String(typed[...end]).debugDescription)
            }
        }
        XCTAssertEqual(URLEntry.withoutTabsAndLineBreaks("java\tscript:\nalert(1)\r"), "javascript:alert(1)")
        // An operator or a note is words to the address rule. It still stays on the device as
        // it is typed, as before: a word and a colon could be the start of a scheme.
        XCTAssertFalse(SearchSuggestionRules.isSendable("define:fennel"))
        XCTAssertFalse(SearchSuggestionRules.isSendable("note: buy milk"))
    }
}
