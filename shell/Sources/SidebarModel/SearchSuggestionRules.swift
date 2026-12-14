import Foundation

/// What may be sent to a search engine for suggestions while a person types, and where it
/// goes. One set of rules for the Mac's command bar and the iOS apps (security's 7g PRE and
/// the Mac findings MS-01 to MS-10 of 2026-12-05):
/// - only to the one pinned address of the engine the profile searches with
///   (`SearchProvider.builtIn`), with the typed text and at most one format key in it. Never
///   to an address the browser engine or a page supplied;
/// - only text that is not an address: no scheme, no dotted host, no e-mail address, not
///   "localhost", and 2 to 100 characters;
/// - with a user agent that is "Darni" and nothing more.
///
/// The session that sends it is the platform's (`URLSessionSuggestFetcher` on the Mac,
/// `EngineSuggestions.session` on iOS): ephemeral, with no cookies, cache or credentials, and
/// no redirect followed.
public enum SearchSuggestionRules {
    /// The user agent of a suggest request: the name alone, with no version, so the request
    /// says nothing about the build or the system.
    public static let userAgent = "Darni"
    /// Less than this is never sent.
    public static let minimumLength = 2
    /// More than this is never sent: it is a paste, not typing.
    public static let maximumLength = 100

    // MARK: - What may be sent

    /// Whether `text` may go to the engine: at least `minimumLength` characters, not more
    /// than `maximumLength`, and not an address.
    public static func isSendable(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumLength, trimmed.count <= maximumLength else { return false }
        return !looksLikeAddress(trimmed)
    }

    /// Whether any part of `text` could be an address: a scheme ("https:", "mailto:"), a
    /// dotted host ("example.com", "10.0.0.1") anywhere in it, an e-mail address,
    /// "localhost", or a path on this Mac ("/Users/…", "~/…": `URLEntry` opens it as a
    /// file, and it names folders and people). Wider than what the address field opens as
    /// an address, on purpose: what is not sure to be a plain search stays on the device.
    ///
    /// Text the address rule reads as having a scheme (`URLEntry.scheme(of:)`: `name://`, a
    /// known scheme, or `name:rest` with no whitespace) is always one of these. That rule
    /// reads the text without the tabs and line breaks a browser drops from an address, and
    /// so does the check of its shape here. So what the first row refuses is never sent
    /// (security CB-02).
    public static func looksLikeAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = URLEntry.withoutTabsAndLineBreaks(trimmed)
        if URLEntry.scheme(of: trimmed) != nil { return true }
        if trimmed.contains("://") || trimmed.hasPrefix("/") || trimmed.hasPrefix("~") { return true }
        // Anything shaped like a scheme, a search operator and a name still being typed too
        // ("define: fennel", "someapp:"): a letter, then letters, digits, + - or ., then a colon.
        for text in [trimmed, compact] {
            guard let colon = text.firstIndex(of: ":") else { continue }
            let scheme = text[..<colon]
            if let first = scheme.first, first.isLetter,
               scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) { return true }
        }
        for token in trimmed.split(whereSeparator: \.isWhitespace) {
            if token.contains("@") || token.lowercased() == "localhost" { return true }
            let characters = Array(token)
            for index in characters.indices where characters[index] == "." && index > 0 && index < characters.count - 1 {
                let before = characters[index - 1], after = characters[index + 1]
                if (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber) { return true }
            }
        }
        return false
    }

    // MARK: - Where it goes

    /// The built-in engine whose pinned suggest address answers for `provider`, the engine a
    /// profile searches with: the one whose search results are on the same site. Google's
    /// country sites (google.co.uk) are Google. Nil for an engine Darni has no pinned address
    /// for, which then gets no suggestions.
    ///
    /// The Chromium engine's own engines carry a suggest address too (`suggestTemplate`, with
    /// the engine's client codes in it). It is never asked: only a built-in address is.
    public static func pinnedEngine(for provider: SearchProvider) -> SearchProvider? {
        guard let host = searchHost(of: provider) else { return nil }
        return SearchProvider.builtIn.first { engine in
            guard engine.suggestTemplate != nil, let own = searchHost(of: engine) else { return false }
            if SearchProvider.isGoogleSearchHost(own) { return SearchProvider.isGoogleSearchHost(host) }
            return own == host
        }
    }

    /// The host an engine's search results are on, without a leading "www.".
    private static func searchHost(of provider: SearchProvider) -> String? {
        guard let url = URL(string: provider.searchTemplate.replacingOccurrences(of: "%s", with: "q")),
              url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The pinned address of a built-in engine with `text` in it, and nothing else. Nil for
    /// text that may not be sent (`isSendable`) and for any engine that is not one of
    /// `SearchProvider.builtIn` as written there.
    public static func url(for text: String, pinned engine: SearchProvider) -> URL? {
        guard isSendable(text), SearchProvider.builtIn.contains(engine), let template = engine.suggestTemplate,
              SearchProvider.isValidTemplate(template) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only the unreserved characters stay as they are, so the text can't add a key.
        var unreserved = CharacterSet.alphanumerics
        unreserved.insert(charactersIn: "-._~")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: unreserved),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: encoded)),
              url.scheme?.lowercased() == "https" else { return nil }
        return url
    }
}

/// "Search suggestions", a switch each profile has (Settings › Profiles): whether the command
/// bar asks the profile's search engine for suggestions as the person types. Kept on this Mac,
/// in user defaults. Private windows never ask, whatever it says.
public struct SearchSuggestionsPreference: Equatable, Sendable {
    /// What a profile does until its person chooses, and the one place that says so: on
    /// (owner, 6 December 2026; security the same day). Every Mac profile had suggestions on
    /// before the switch existed, through the browser engine and with its cookies, so a
    /// profile that never touched the switch stays on, now without them. No notice and no
    /// offer on the Mac. A profile whose person turned the switch off stays off.
    public static let defaultIsOn = true
    public static let defaultsKey = "ReArcSearchSuggestionsByProfile"

    /// Only the choices people made, so the default reaches every profile whose person
    /// never chose.
    public private(set) var chosen: [Profile.ID: Bool]

    public init(chosen: [Profile.ID: Bool] = [:]) {
        self.chosen = chosen
    }

    public func isOn(for profileID: Profile.ID) -> Bool {
        chosen[profileID] ?? Self.defaultIsOn
    }

    public mutating func set(_ isOn: Bool, for profileID: Profile.ID) {
        chosen[profileID] = isOn
    }

    public static func load(from defaults: UserDefaults) -> SearchSuggestionsPreference {
        let stored = defaults.dictionary(forKey: defaultsKey) ?? [:]
        var chosen: [Profile.ID: Bool] = [:]
        for (key, value) in stored {
            if let id = UUID(uuidString: key), let isOn = value as? Bool { chosen[id] = isOn }
        }
        return SearchSuggestionsPreference(chosen: chosen)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(Dictionary(uniqueKeysWithValues: chosen.map { ($0.key.uuidString, $0.value) }), forKey: Self.defaultsKey)
    }

    // MARK: - Its words

    public static let title = "Search suggestions"

    /// The line under the switch: what it sends and where, with the engine named. For an
    /// engine Darni has no suggest address for, that nothing is asked.
    public static func note(engine: SearchProvider?) -> String {
        guard let engine else { return "As you type, Darni sends what you type to the search engine." }
        guard SearchSuggestionRules.pinnedEngine(for: engine) != nil else {
            return "Darni has no suggestions from \(engine.name). Nothing is sent while you type."
        }
        return note(engineName: engine.name)
    }

    /// The same sentence for an engine named by a caller that has only its name (iOS), so both
    /// apps say it one way.
    public static func note(engineName: String) -> String {
        "As you type, Darni sends what you type to \(engineName)."
    }
}
