import Foundation

/// Which URLs trusted shell UI (command bar, menus) may hand to an engine.
/// The base set is what every engine loads; Chromium (ABI 1.5,
/// `navigation_extended`) additionally admits audited WebUI and view-source,
/// and ABI 1.14 (`webui_daily_pages`) four daily-use WebUI hosts, mirroring
/// `ReArcTabNavigate` admission in engine/docs/C-ABI.md.
public enum NavigationURLPolicy {
    /// Engine-specific additions to the base set.
    public struct EngineSchemes: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        /// `chrome://settings` and `chrome://version` only.
        public static let trustedWebUI = EngineSchemes(rawValue: 1)
        /// One `view-source:` wrapper around an http(s) or file URL.
        public static let viewSource = EngineSchemes(rawValue: 2)
        /// `chrome://history`, `downloads`, `password-manager` and `extensions`
        /// (ABI 1.14); only meaningful together with `trustedWebUI`.
        public static let dailyWebUI = EngineSchemes(rawValue: 4)
        /// Static Chromium licence page (`webui_credits`, ABI 1.52).
        public static let creditsWebUI = EngineSchemes(rawValue: 8)
        /// The ABI 1.5 set; engines with `webui_daily_pages` add `dailyWebUI`.
        public static let chromium: EngineSchemes = [.trustedWebUI, .viewSource]
    }

    /// The WebUI hosts the engine audited for browser-less tabs in ABI 1.5.
    public static let trustedWebUIHosts: Set<String> = ["settings", "version"]
    /// The daily-use hosts added by `webui_daily_pages`. `chrome://flags`,
    /// bookmarks and every other host stay rejected.
    public static let dailyWebUIHosts: Set<String> = ["history", "downloads", "password-manager", "extensions"]

    /// Exact WebUI hosts admitted for `engine` (no prefix or wildcard match).
    public static func webUIHosts(for engine: EngineSchemes) -> Set<String> {
        guard engine.contains(.trustedWebUI) else { return [] }
        var hosts = trustedWebUIHosts
        if engine.contains(.dailyWebUI) { hosts.formUnion(dailyWebUIHosts) }
        if engine.contains(.creditsWebUI) { hosts.insert("credits") }
        return hosts
    }

    private static let baseSchemes: Set<String> = ["http", "https", "data", "file"]
    private static let viewSourceTargets: Set<String> = ["http", "https", "file"]
    private static let viewSourcePrefix = "view-source:"

    /// Chromium's AI pages (security NA-01, 2026-12-05), as named in 159.0.8154.59's
    /// `chrome/common/webui_url_constants.h` (and `private_ai_internals/webui/url_constants.h`).
    /// Darni ships no AI: the shell never opens one, under `chrome://` or `chrome-untrusted://`,
    /// whoever asks (address bar, command bar, a page's new tab, an extension, a restored or
    /// synced tab), even if an admitted host set grows to include one. With
    /// ApiContextualTasksPrivate off, the engine sends chrome://contextual-tasks to Google's
    /// AI Mode (`ShouldRedirectIneligibleRequest`, ContextualTasksSidePanel); the others are
    /// Gemini in Chrome (glic), Skills, the actor (agent) pages, Help me write (compose), the
    /// AI overlay, Lens (its overlay and side panel carry AI Mode) and the on-device and
    /// private AI internals. `NavigationURLPolicyTests` lists each one.
    public static let refusedAIWebUIHosts: Set<String> = [
        "contextual-tasks", "contextual-cueing-internals",
        "glic", "glic-fre", "glic-experimental-opt-in",
        "skills",
        "actor-overlay", "actor-internals",
        "compose", "ai-overlay-dialog",
        "lens", "lens-overlay",
        "on-device-internals", "private-ai-internals",
    ]

    /// Stock settings pages about AI under the admitted `settings` host: "AI in Chrome"
    /// (`/ai`: Gemini, Help me write, AI Mode search, and the rest under it) and
    /// "Suggestions from Gemini" (`/enhancedAutofill`). A path and everything below it.
    public static let refusedAISettingsPaths: [String] = ["/ai", "/enhancedAutofill"]

    /// Whether `url` is one of Chromium's AI pages, which the shell refuses everywhere.
    public static func isRefusedAIPage(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "chrome" || scheme == "chrome-untrusted",
              let host = url.host()?.lowercased() else { return false }
        if refusedAIWebUIHosts.contains(host) { return true }
        guard scheme == "chrome", host == BrowserInternalPage.stockSettingsHost else { return false }
        let path = url.path.lowercased()
        return refusedAISettingsPaths.contains { prefix in
            let refused = prefix.lowercased()
            return path == refused || path.hasPrefix(refused + "/")
        }
    }

    /// The same for an address as the engine reports it (or nil).
    public static func isRefusedAIPage(_ string: String?) -> Bool {
        string.flatMap(URL.init(string:)).map(isRefusedAIPage) ?? false
    }

    public static func allows(_ url: URL, engine: EngineSchemes = []) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        if isRefusedAIPage(url) { return false }
        if baseSchemes.contains(scheme) { return true }
        switch scheme {
        case "about":
            return url.absoluteString.lowercased() == "about:blank"
        case "chrome":
            guard let host = url.host()?.lowercased() else { return false }
            return webUIHosts(for: engine).contains(host)
        case "view-source":
            guard engine.contains(.viewSource) else { return false }
            let inner = String(url.absoluteString.dropFirst(viewSourcePrefix.count))
            guard let target = URL(string: inner), let targetScheme = target.scheme?.lowercased() else { return false }
            return viewSourceTargets.contains(targetScheme)
        default:
            return false
        }
    }

    /// A page the shell opens of its own accord (a menu item, a Settings row,
    /// a prompt's link, the engine's "Manage…" address), as opposed to an
    /// address the person entered: what `allows` admits, except the stock
    /// settings pages Darni has replaced with its own UI
    /// (`BrowserInternalPage.isReplacedStockSettings`).
    public static func allowsShellRoute(_ url: URL, engine: EngineSchemes) -> Bool {
        allows(url, engine: engine) && !BrowserInternalPage.isReplacedStockSettings(url)
    }

    /// A web page from outside ReArc's own UI: an import (Arc, browsers,
    /// bookmark files) or a synced tab (RC-0.1.0-602 T-07). http or https
    /// with a host and no user name or password; never `data:`, `file:`,
    /// `chrome:` or `javascript:`, which the trusted UI alone may open.
    public static func isImportableWebPage(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    /// `view-source:` URL for a page, when the engine can show its source.
    public static func viewSourceURL(for url: URL, engine: EngineSchemes) -> URL? {
        guard engine.contains(.viewSource),
              let scheme = url.scheme?.lowercased(),
              viewSourceTargets.contains(scheme),
              let wrapped = URL(string: viewSourcePrefix + url.absoluteString) else { return nil }
        return wrapped
    }
}

/// One tab's watch for Chromium's AI pages reached without the shell (security NA-01): an
/// extension's `tabs.update`, a WebUI page's link, history. The shell never asks for one
/// (`NavigationURLPolicy.allows`), but the engine still navigates there for others. When the
/// engine reports one (its address, a commit or a failure), the tab stops and goes blank. With
/// ApiContextualTasksPrivate off, the engine cancels chrome://contextual-tasks and loads
/// Google's AI Mode page in its place (`GetContextualTasksAiPageUrl`, `udm=50`) a moment later:
/// that follow-on load, within `redirectWindow`, is stopped too. AI Mode opened any other way is
/// an ordinary web page and is left alone.
public struct AIPageGuard: Sendable {
    public enum Action: Equatable, Sendable {
        case none
        /// Stop the tab and load about:blank.
        case stopAndBlank
    }

    /// How long after a refused AI page its redirect to AI Mode is still stopped.
    public static let redirectWindow: TimeInterval = 5

    private var refusedAt: Date?

    public init() {}

    public mutating func engineReported(_ url: URL?, at now: Date = Date()) -> Action {
        guard let url else { return .none }
        if NavigationURLPolicy.isRefusedAIPage(url) {
            refusedAt = now
            return .stopAndBlank
        }
        if let refusedAt, now.timeIntervalSince(refusedAt) < Self.redirectWindow, Self.isAIModePage(url) {
            self.refusedAt = nil
            return .stopAndBlank
        }
        return .none
    }

    /// Google's AI Mode results page: a google.<tld> search with `udm=50`.
    public static func isAIModePage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
              host == "google.com" || host.hasPrefix("www.google.") || host.hasPrefix("google."),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        return items.contains { $0.name == "udm" && $0.value == "50" }
    }
}
