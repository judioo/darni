import Foundation

/// The command bar's default web search (Chromium `TemplateURL`). On
/// Chromium it comes from the profile's TemplateURLService through
/// `ReArcSearchGetDefaultProvider` (ABI 1.26; Settings › Profiles
/// changes it); on WebKit it is the shell preference (`SearchProviderPreference`).
public struct SearchProvider: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var keyword: String
    /// Search URL with `%s` where the terms go.
    public var searchTemplate: String
    /// OpenSearch suggestions URL with `%s`; nil when the engine has none.
    public var suggestTemplate: String?

    public init(id: String, name: String, keyword: String, searchTemplate: String, suggestTemplate: String? = nil) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.searchTemplate = searchTemplate
        self.suggestTemplate = suggestTemplate.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A usable template: http(s) with `%s`.
    public static func isValidTemplate(_ template: String) -> Bool {
        guard template.contains("%s"),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: "q")),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host() != nil else { return false }
        return true
    }

    public func searchURL(for terms: String) -> URL? {
        Self.fill(searchTemplate, with: terms)
    }

    public func suggestURL(for terms: String) -> URL? {
        guard let template = suggestTemplate, let url = Self.fill(template, with: terms),
              url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    /// Whether the engine searches by an image's address (Google Lens, Bing Visual Search).
    public var searchesByImage: Bool { imageSearchTemplate != nil }

    /// The engine's search by image for a page's http(s) image; nil for engines without one.
    public func imageSearchURL(for image: URL) -> URL? {
        guard let template = imageSearchTemplate, let scheme = image.scheme?.lowercased(),
              scheme == "http" || scheme == "https", image.host() != nil else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/;:%")
        guard let encoded = image.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }

    /// Known by the search template's host: Chromium's engines carry their own ids.
    private var imageSearchTemplate: String? {
        guard let host = URL(string: searchTemplate.replacingOccurrences(of: "%s", with: "q"))?.host()?.lowercased() else { return nil }
        if Self.isGoogleSearchHost(host) {
            return "https://lens.google.com/uploadbyurl?url=%s"
        }
        if host == "www.bing.com" || host == "bing.com" {
            return "https://www.bing.com/images/search?view=detailv2&iss=sbi&q=imgurl:%s"
        }
        return nil
    }

    /// Google's own search host: `google.<tld>`, `google.co.<cc>` or `google.com.<cc>`, with or
    /// without `www.` (google.com, www.google.co.uk, google.com.br, google.cat). One rule for the
    /// image search template and the AI Mode guard (`AIPageGuard.isAIModePage`; consistency,
    /// could 4). It errs towards Google: every Google country domain is one, so the guard never
    /// lets AI Mode through on one it missed; `google.evil.com`, `notgoogle.com` and
    /// `evil.google.com` are not.
    public static func isGoogleSearchHost(_ host: String) -> Bool {
        var labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.first == "google" else { return false }
        let suffix = Array(labels.dropFirst())
        func isTLD(_ label: String) -> Bool { (2 ... 3).contains(label.count) && label.allSatisfy(\.isLetter) }
        switch suffix.count {
        case 1: return isTLD(suffix[0])
        case 2: return ["co", "com"].contains(suffix[0]) && suffix[1].count == 2 && isTLD(suffix[1])
        default: return false
        }
    }

    /// Replaces `%s` with the percent-encoded terms.
    static func fill(_ template: String, with terms: String) -> URL? {
        let trimmed = terms.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isValidTemplate(template) else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/;%")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }

    public static let duckDuckGo = SearchProvider(
        id: "duckduckgo", name: "DuckDuckGo", keyword: "duckduckgo.com",
        searchTemplate: "https://duckduckgo.com/?q=%s",
        suggestTemplate: "https://duckduckgo.com/ac/?q=%s&type=list"
    )
    public static let google = SearchProvider(
        id: "google", name: "Google", keyword: "google.com",
        searchTemplate: "https://www.google.com/search?q=%s",
        suggestTemplate: "https://www.google.com/complete/search?client=firefox&q=%s"
    )
    public static let bing = SearchProvider(
        id: "bing", name: "Bing", keyword: "bing.com",
        searchTemplate: "https://www.bing.com/search?q=%s",
        suggestTemplate: "https://api.bing.com/osjson.aspx?query=%s"
    )
    public static let ecosia = SearchProvider(
        id: "ecosia", name: "Ecosia", keyword: "ecosia.org",
        searchTemplate: "https://www.ecosia.org/search?q=%s",
        suggestTemplate: "https://ac.ecosia.org/autocomplete?q=%s&type=list"
    )
    public static let brave = SearchProvider(
        id: "brave", name: "Brave Search", keyword: "search.brave.com",
        searchTemplate: "https://search.brave.com/search?q=%s",
        suggestTemplate: "https://search.brave.com/api/suggest?q=%s"
    )

    /// The WebKit path's choices; DuckDuckGo stays the default, as before wave 23.
    public static let builtIn: [SearchProvider] = [.duckDuckGo, .google, .bing, .ecosia, .brave]
}

/// WebKit's search settings, remembered in user defaults. Chromium keeps
/// its own in each profile (Settings › Profiles' search engine pop-up).
public struct SearchProviderPreference: Equatable, Sendable {
    public static let providerKey = "ReArcSearchProvider"
    public static let suggestionsKey = "ReArcSearchSuggestions"

    public var providerID: String
    /// Ask the provider's suggest endpoint as you type (never in private windows).
    public var suggestionsEnabled: Bool

    public init(providerID: String = SearchProvider.duckDuckGo.id, suggestionsEnabled: Bool = true) {
        self.providerID = providerID
        self.suggestionsEnabled = suggestionsEnabled
    }

    public var provider: SearchProvider {
        SearchProvider.builtIn.first { $0.id == providerID } ?? .duckDuckGo
    }

    public static func load(from defaults: UserDefaults) -> SearchProviderPreference {
        SearchProviderPreference(
            providerID: defaults.string(forKey: providerKey) ?? SearchProvider.duckDuckGo.id,
            suggestionsEnabled: defaults.object(forKey: suggestionsKey) as? Bool ?? true
        )
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(providerID, forKey: Self.providerKey)
        defaults.set(suggestionsEnabled, forKey: Self.suggestionsKey)
    }
}

/// Parses an OpenSearch suggestions response, `["terms", ["s1", "s2", …], …]`,
/// which every built-in provider's suggest endpoint returns.
public enum SearchSuggestionParser {
    public static let limit = 6

    public static func parse(_ data: Data, limit: Int = limit) -> [String] {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any], array.count >= 2,
              let items = array[1] as? [Any] else { return [] }
        var seen: Set<String> = []
        var output: [String] = []
        for case let text as String in items {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            output.append(trimmed)
            if output.count == limit { break }
        }
        return output
    }
}
