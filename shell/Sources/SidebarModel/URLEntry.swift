import Foundation

/// What typed text is: an address to open, or words to search. The one rule
/// of the shell for it (`classify`): the command bar's first row, Return in
/// the command bar, a private window's address field, Little Darni's field
/// and the URL prompts all ask here.
///
/// An address is one of:
/// - text with a scheme (`https://…`, `about:blank`, `data:…`, `chrome://…`),
///   when the shell may open it (`NavigationURLPolicy`). One it refuses is
///   nothing: `classify` gives nil, and the command bar offers a search;
/// - a host with a port (`localhost:3000`, `nas:8080/files`, `[::1]:9000`);
/// - `localhost`, an IPv4 address or a bracketed IPv6 address;
/// - a dotted name whose last label reads as a top-level domain
///   (`instagram.com`, `sub.example.co.uk/path`): two or more letters, or a
///   punycode label. "3.5", "v1.2" and "e.g." are words.
///
/// Anything else is a search with `provider` (the engine's default search on
/// Chromium, the shell preference on WebKit): words with a space, one word
/// ("inst"), an email address, "note: buy milk".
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

        if hasScheme(trimmed) {
            guard let url = URL(string: trimmed), NavigationURLPolicy.allows(url, engine: engine) else { return nil }
            return .url(url)
        }
        if let url = bareAddress(trimmed) { return .url(url) }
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

    /// Schemes written without `//` that are still schemes.
    private static let plainSchemes: Set<String> = ["about", "data", "view-source", "javascript", "file", "blob", "mailto"]

    /// `text` starts with a scheme: `name://`, or one of `plainSchemes` and a
    /// colon. "localhost:3000" has a port, and "note: buy milk" has a word.
    static func hasScheme(_ text: String) -> Bool {
        guard let colon = text.firstIndex(of: ":"), colon != text.startIndex else { return false }
        let name = text[..<colon].lowercased()
        guard name.first?.isLetter == true, name.unicodeScalars.allSatisfy({
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "+-.".unicodeScalars.contains($0))
        }) else { return false }
        return text[text.index(after: colon)...].hasPrefix("//") || plainSchemes.contains(name)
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

    private static func isPort(_ text: Substring) -> Bool {
        (1...5).contains(text.count) && text.allSatisfy(\.isASCIIDigit) && Int(text)! <= 65535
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
