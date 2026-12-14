import Foundation

/// What typed text is: an address to open, or words to search. The one rule
/// of both apps for it (`classify`, `typed`): on the Mac the command bar's
/// first row, Return in the command bar, a private window's address field,
/// Little Darni's field and the URL prompts all ask here, and so does the
/// address field of the iPhone and iPad apps (`AddressText`).
///
/// An address is one of:
/// - text with a scheme (`scheme(of:)`: `https://…`, `about:blank`,
///   `data:…`, `chrome://…`, `mailto:…`, `someapp:x`), when Darni may open
///   it (`NavigationURLPolicy`). One it refuses is nothing: `classify` gives
///   nil, and `typed` says which scheme was refused. It is never a search:
///   such text can carry a local path, a person's number or address, a user
///   name or a page's content, meant as an address (security CB-01, CB-02).
///   The fields say so, and the first row does
///   (`CommandBarSearch.ResultKind.refused`);
/// - a path on this Mac (`/Users/…`, `~/Documents/…`), as its `file:` address;
/// - a host with a port (`localhost:3000`, `nas:8080/files`, `[::1]:9000`);
/// - `localhost`, an IPv4 address or a bracketed IPv6 address;
/// - a dotted name whose last label reads as a top-level domain
///   (`instagram.com`, `sub.example.co.uk/path`): two or more letters, or a
///   punycode label. "3.5", "v1.2" and "e.g." are words.
///
/// Anything else is a search with `provider` (the engine's default search on
/// Chromium, the shell preference on WebKit): words with a space, one word
/// ("inst"), an email address, "note: buy milk", "define:fennel".
///
/// `SearchSuggestionRules.looksLikeAddress` is wider on purpose and is not
/// this rule: anything that might be an address stays on the device. It asks
/// `scheme(of:)` too, so text with a scheme is never sent for suggestions.
///
/// On Chromium the engine's own answer for the same text replaces this one
/// when it arrives (`CommandBarLiveResults.classification`); `isTyped` is
/// the shell's hold on that answer.
public enum URLEntry {
    public static func classify(
        _ input: String,
        engine: NavigationURLPolicy.EngineSchemes = [],
        provider: SearchProvider = .duckDuckGo
    ) -> InputClassification? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if scheme(of: trimmed) != nil {
            // The address is the text as a browser reads it: without the tabs and line breaks in it.
            guard let url = URL(string: withoutTabsAndLineBreaks(trimmed)), NavigationURLPolicy.allows(url, engine: engine) else { return nil }
            return .url(url)
        }
        if let url = localPath(trimmed) ?? bareAddress(trimmed) { return .url(url) }
        return searchURL(for: trimmed, provider: provider).map(InputClassification.search)
    }

    /// Where Return on `input` goes: its address, or its search. nil for
    /// nothing typed and for an address the shell refuses.
    public static func resolve(
        _ input: String,
        engine: NavigationURLPolicy.EngineSchemes = [],
        provider: SearchProvider = .duckDuckGo
    ) -> URL? {
        classify(input, engine: engine, provider: provider)?.destinationURL
    }

    /// What typed text is, and so what Return or Go on it does and what the
    /// first row under the field says.
    public enum Typed: Equatable, Sendable {
        case address(URL)
        case search(URL)
        /// An address with this scheme, which Darni does not open. Nothing
        /// happens: no page, no search. The search is offered, not chosen.
        case refused(scheme: String)
        /// Nothing to open or search (nothing typed, or no search engine answers).
        case nothing

        public var address: URL? {
            if case .address(let url) = self { return url }
            return nil
        }

        /// Where Return goes; nil when it goes nowhere.
        public var destinationURL: URL? {
            switch self {
            case .address(let url), .search(let url): return url
            case .refused, .nothing: return nil
            }
        }

        public var refusedScheme: String? {
            if case .refused(let scheme) = self { return scheme }
            return nil
        }
    }

    /// What `input` is, by this rule alone: `classify`, with an address
    /// Darni refuses named by its scheme. The Mac's command bar puts the
    /// engine's live answer in front (`CommandBarSearch.typedDestination`);
    /// iOS puts its own `NavigationPolicy` behind (`AddressText.typed`).
    public static func typed(
        _ input: String,
        engine: NavigationURLPolicy.EngineSchemes = [],
        provider: SearchProvider = .duckDuckGo
    ) -> Typed {
        switch classify(input, engine: engine, provider: provider) {
        case .url(let url): return .address(url)
        // `classify` searches only text with no scheme.
        case .search(let url): return .search(url)
        case nil: return scheme(of: input).map { .refused(scheme: $0) } ?? .nothing
        }
    }

    /// The web search for `text` (command bar fallback, "Search for …" in the page menu).
    public static func searchURL(for text: String, provider: SearchProvider = .duckDuckGo) -> URL? {
        provider.searchURL(for: text)
    }

    /// Whether the engine's address for `text` is the address typed, not one
    /// the text was completed to. One typed word ("inst") is an address only
    /// as a host of that very name (`http://inst/`, an intranet name the
    /// engine knows): never `instagram.com`. Longer text is the engine's to
    /// read: it knows ports, numeric addresses and international names.
    public static func isTyped(_ url: URL, as text: String) -> Bool {
        var word = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if word.hasPrefix("www.") { word.removeFirst(4) }
        while word.hasSuffix("/") { word.removeLast() }
        guard !word.isEmpty, !word.contains(where: { ".:/?#@[".contains($0) || $0.isWhitespace }) else { return true }
        guard var host = url.host()?.lowercased() else { return false }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host == word
    }

    // MARK: - The rule's parts

    /// Names that are schemes with or without `//` after the colon, and with
    /// or without a space in the text ("https:/host/path" mistyped,
    /// `javascript:…`, "tel: 555 1234", "mailto:a@b.c?subject=Contract draft").
    /// The second line is the contact and app links: they can carry a
    /// person's number, address or place, so they are never a search
    /// (security CB-02).
    static let knownSchemes: Set<String> = [
        "http", "https", "file", "data", "about", "blob", "view-source", "javascript", "mailto", "tel", "sms", "ftp",
        "ws", "wss", "chrome", "chrome-untrusted", "chrome-extension", "devtools",
        "facetime", "facetime-audio", "callto", "skype", "webcal", "magnet", "geo", "maps", "itms-apps", "itms-services",
        "x-apple.systempreferences",
    ]

    /// What search engines read before a colon ("define:fennel",
    /// "site:example.com swift", "filetype:pdf tax"). None is a real scheme:
    /// text that starts with one is words, with or without a space.
    static let searchOperators: Set<String> = [
        "site", "define", "intitle", "allintitle", "inurl", "allinurl", "intext", "filetype", "ext", "related", "cache",
        "before", "after", "inanchor", "source", "weather", "stocks", "movie",
    ]

    /// The scheme `text` starts with, in lower case; nil for text with none.
    /// One rule for the Mac and iOS (security's ruling on CB-02,
    /// 2026-12-14), in this order:
    /// 1. `name://…` is a scheme, whatever the name;
    /// 2. a name in `knownSchemes` and a colon is a scheme, with or without
    ///    whitespace in the text;
    /// 3. a name in `searchOperators` and a colon is words;
    /// 4. a name, a colon and a port (digits, 1 to 65535), then the end or
    ///    one of `/?#`, is a host with a port: "localhost:3000",
    ///    "nas:8080/files". Step 2 comes first, so "skype:12345" and
    ///    "tel:5551234" are schemes;
    /// 5. any other name, a colon and something after it is a scheme when
    ///    the whole text has no whitespace ("someapp:x", "zoommtg:join",
    ///    "user:secret@host"), and words when it has ("note: buy milk",
    ///    "todo:call mum tomorrow"). A name and two colons is words too:
    ///    "std::vector" is code, not an address.
    ///
    /// A name is a letter, then letters, digits, `+`, `-` or `.`, all ASCII.
    ///
    /// The text is read without the tabs and line breaks in it
    /// (`withoutTabsAndLineBreaks`), on both apps: "java<tab>script:alert(1)"
    /// is `javascript:`, and a `mailto:` pasted over two lines is `mailto:`.
    /// Neither is a search (security CB-01).
    public static func scheme(of text: String) -> String? {
        let trimmed = withoutTabsAndLineBreaks(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let colon = trimmed.firstIndex(of: ":"), colon != trimmed.startIndex else { return nil }
        let name = trimmed[..<colon].lowercased()
        guard name.first?.isLetter == true, name.unicodeScalars.allSatisfy({
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "+-.".unicodeScalars.contains($0))
        }) else { return nil }
        let rest = trimmed[trimmed.index(after: colon)...]
        if rest.hasPrefix("//") || knownSchemes.contains(name) { return name }
        if searchOperators.contains(name) { return nil }
        let digits = rest.prefix(while: \.isASCIIDigit)
        if isPort(digits), rest.dropFirst(digits.count).first.map({ "/?#".contains($0) }) ?? true { return nil }
        return rest.isEmpty || rest.hasPrefix(":") || trimmed.contains(where: \.isWhitespace) ? nil : name
    }

    /// `text` without the tabs and line breaks in it. A browser drops them
    /// inside an address, so "java<tab>script:…" is `javascript:` to one.
    /// `scheme(of:)` reads the text this way, `classify` makes the address
    /// of it, and the suggestion rules look at it too
    /// (`SearchSuggestionRules.looksLikeAddress`).
    static func withoutTabsAndLineBreaks(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !"\t\n\r".unicodeScalars.contains($0) }))
    }

    /// A path on this Mac typed as one ("/Users/…", "~/Documents/a b.pdf"),
    /// as its `file:` address. It is an address, as the engine reads it too,
    /// and never words for a search engine: a path names folders and people.
    /// The disk is not looked at.
    static func localPath(_ text: String) -> URL? {
        guard text.hasPrefix("/") || text == "~" || text.hasPrefix("~/") else { return nil }
        let path = text.hasPrefix("~") ? NSHomeDirectory() + String(text.dropFirst()) : text
        return URL(fileURLWithPath: path, isDirectory: path.hasSuffix("/"))
    }

    /// A host typed without a scheme, as the address it opens: https for a
    /// name, http for `localhost`, a numeric address and any host with a port
    /// (a server on someone's own machine or network).
    static func bareAddress(_ text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace) else { return nil }
        let authority = text.prefix { !"/?#".contains($0) }
        // "someone@example.com" is a person, and a user name before a host
        // is how one site is dressed as another.
        guard !authority.isEmpty, !authority.contains("@") else { return nil }

        var host = String(authority)
        var hasPort = false
        if host.hasPrefix("[") {
            // [::1] and [::1]:9000
            guard let close = host.firstIndex(of: "]") else { return nil }
            let after = host[host.index(after: close)...]
            guard after.isEmpty || (after.hasPrefix(":") && isPort(after.dropFirst())) else { return nil }
            let literal = host[host.index(after: host.startIndex)..<close]
            guard literal.contains(":"), literal.allSatisfy({ $0.isHexDigit || ":.".contains($0) }) else { return nil }
            return URL(string: "http://\(text)")
        }
        if let colon = host.lastIndex(of: ":") {
            guard isPort(host[host.index(after: colon)...]) else { return nil }
            host = String(host[..<colon])
            hasPort = true
        }
        while host.hasSuffix(".") { host.removeLast() }
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty, labels.allSatisfy(isLabel) else { return nil }

        let isNumeric = labels.count == 4 && labels.allSatisfy { $0.count <= 3 && $0.allSatisfy(\.isASCIIDigit) && Int($0)! <= 255 }
        let isLocal = labels.last == "localhost"
        let isName = labels.count >= 2 && isTopLevel(labels[labels.count - 1])
        guard isNumeric || isLocal || isName || hasPort else { return nil }
        return URL(string: "\(isNumeric || isLocal || hasPort ? "http" : "https")://\(text)")
    }

    /// A port: digits that say 1 to 65535.
    private static func isPort(_ text: Substring) -> Bool {
        (1...5).contains(text.count) && text.allSatisfy(\.isASCIIDigit) && (1...65535).contains(Int(text)!)
    }

    /// One label of a host: letters (of any script), digits, hyphens inside, underscores.
    private static func isLabel(_ label: Substring) -> Bool {
        (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
            && label.allSatisfy { $0.isLetter || $0.isASCIIDigit || $0 == "-" || $0 == "_" }
    }

    /// The last label of a name reads as a top-level domain: letters only
    /// and two or more of them (`com`, `uk`, `рф`), or a punycode label.
    private static func isTopLevel(_ label: Substring) -> Bool {
        label.hasPrefix("xn--") ? label.count > 4 : label.count >= 2 && label.allSatisfy(\.isLetter)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
