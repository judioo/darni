import Foundation
import SidebarModel

/// The engine's side of the command bar: its default search, live history
/// and the URL-vs-search decision for the typed text, and history deletion.
/// WebKit uses the shell's search preference and its own visit store
/// (`WebKitCommandBarServices`); Chromium uses the profile's HistoryService,
/// TemplateURLService and AutocompleteClassifier (`ChromiumCommandBarServices`,
/// ABI 1.23 and 1.26).
///
/// Suggestions from the search engine are never the browser engine's: on both
/// paths the shell asks for them itself (`ShellSearchSuggestions`), through one
/// session that carries no cookie (security MS-01, MS-02, MS-06, 2026-12-05).
protocol CommandBarServices: AnyObject {
    /// The default search for a profile's command bar.
    func searchProvider(for profileID: Profile.ID) -> SearchProvider
    /// The search engine a profile is known to search with: the one that may be asked for
    /// suggestions. Nil while it is not known for sure, so that typed text never goes to
    /// another engine than the profile's own (Chromium answers `searchProvider` with a
    /// stand-in until it has read the profile's default search).
    func suggestionEngine(for profileID: Profile.ID) -> SearchProvider?
    /// The command bar is opening: re-read anything that may have changed elsewhere.
    func commandBarWillOpen(profileID: Profile.ID)
    /// Starts the live lookups for `text`, superseding the previous query.
    /// `engine` is the search engine to ask for suggestions: the profile's, or
    /// nil while its "Search suggestions" switch is off. `deliver` runs on the
    /// main thread, possibly several times as sources answer; each call
    /// carries everything known so far for `text`.
    func query(_ text: String, profileID: Profile.ID, isPrivate: Bool, suggestionsFrom engine: SearchProvider?,
               deliver: @escaping (CommandBarLiveResults) -> Void)
    /// The command bar closed or left web input: stop outstanding lookups.
    func cancel()
    /// Deletes `url` from the engine's history. False when the engine keeps
    /// none the shell can reach (the shell's visit store is the history then).
    func deleteFromHistory(_ url: URL, profileID: Profile.ID, completion: @escaping (Bool) -> Void) -> Bool
    /// Runs when a profile's default search changes (menus and rows re-read it).
    var onSearchProviderChange: (() -> Void)? { get set }
    /// Pages of the profile's engine history at `host`, for a site search's
    /// earlier queries. None when the engine keeps none the shell can reach;
    /// never asks an off-the-record profile and never the network.
    func siteSearchHistory(host: String, profileID: Profile.ID, completion: @escaping ([VisitRecord]) -> Void)
}

extension CommandBarServices {
    func siteSearchHistory(host: String, profileID: Profile.ID, completion: @escaping ([VisitRecord]) -> Void) {}
    func suggestionEngine(for profileID: Profile.ID) -> SearchProvider? { searchProvider(for: profileID) }
}

/// One in-flight suggest request.
protocol SuggestFetch: AnyObject {
    func cancel()
}

/// A provider's answer to a suggest request.
struct SuggestAnswer {
    var data: Data
    /// The text encoding the response named (`charset`); nil when it named none.
    var encoding: String.Encoding?

    init(_ data: Data, encoding: String.Encoding? = nil) {
        self.data = data
        self.encoding = encoding
    }
}

/// Fetches a provider's suggestions (injected in tests).
protocol SuggestFetching {
    func fetch(_ url: URL, completion: @escaping (SuggestAnswer?) -> Void) -> SuggestFetch
}

extension URLSessionDataTask: SuggestFetch {}

/// Suggestions carry what the person is typing: the pinned address answers, or
/// nothing does. No redirect is followed (security MS-10).
final class SuggestNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class RejectedSuggestFetch: SuggestFetch {
    func cancel() {}
}

/// The one session a suggest request goes through, for both browser engines. As
/// the iOS apps' (`EngineSuggestions.sessionConfiguration`): ephemeral, with no
/// cookie store, no cache, no credential store and no identifier. Its user agent
/// is "Darni" and nothing more (security MS-09). Only https URLs are fetched,
/// and no redirect is followed. It is not the browser engine's network stack, so
/// nothing of a profile (cookies, client codes, a session token) can ride along.
struct URLSessionSuggestFetcher: SuggestFetching {
    /// How long the engine has to answer.
    static let timeout: TimeInterval = 4

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = ["User-Agent": SearchSuggestionRules.userAgent]
        return configuration
    }

    static let session = URLSession(configuration: sessionConfiguration(), delegate: SuggestNoRedirects(), delegateQueue: nil)

    /// A GET of `url` that keeps no cookie and reads no cache.
    static func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        return request
    }

    /// The encoding a response's `charset` names; nil when it names none or one not known.
    static func encoding(of response: URLResponse?) -> String.Encoding? {
        guard let name = response?.textEncodingName else { return nil }
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }

    func fetch(_ url: URL, completion: @escaping (SuggestAnswer?) -> Void) -> SuggestFetch {
        // Never from a test process: the switch is on by default, and a test that types in a
        // command bar must not reach a real search engine (security MS-15). A test stands in
        // its own fetcher, or asks `session` for a loopback address itself.
        guard url.scheme?.lowercased() == "https", !ShellFileLog.isTestProcess else {
            DispatchQueue.main.async { completion(nil) }
            return RejectedSuggestFetch()
        }
        let task = Self.session.dataTask(with: Self.request(for: url)) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let answer = ok ? data.map { SuggestAnswer($0, encoding: Self.encoding(of: response)) } : nil
            DispatchQueue.main.async { completion(answer) }
        }
        task.resume()
        return task
    }
}

/// The command bar's suggestions from the search engine, asked by the shell
/// for both browser engines. The Chromium engine's own suggest is never used:
/// it sends the profile's cookies and Chrome's client codes with every
/// keystroke (security MS-01, MS-02, MS-06).
///
/// A request is made only:
/// - with an engine to ask, which the model gives only while the profile's
///   "Search suggestions" switch is on (`SearchSuggestionsPreference`, on
///   until the person turns it off);
/// - never for a private window, whatever the switch says;
/// - for text that is not an address, 2 to 100 characters
///   (`SearchSuggestionRules.isSendable`), after a pause in typing;
/// - to the pinned address of that engine (`SearchSuggestionRules.pinnedEngine`).
///   An engine without one gets no suggestions.
final class ShellSearchSuggestions {
    /// The address to ask for `text` typed by someone who searches with an engine, and the
    /// format of its answer. Nil when nothing may be asked.
    typealias Request = (_ text: String, _ engine: SearchProvider) -> (url: URL, format: SearchSuggestionFormat)?

    /// The app's rule: the engine's pinned address, for text that may be sent.
    static let pinnedRequest: Request = { text, engine in
        guard let pinned = SearchSuggestionRules.pinnedEngine(for: engine),
              let url = SearchSuggestionRules.url(for: text, pinned: pinned) else { return nil }
        return (url, pinned.suggestFormat)
    }

    /// The app never sets these two. A test stands in a fetcher; the bench, whose search
    /// engine is a loopback one, stands in both, so that it measures without any network.
    var fetcher: SuggestFetching
    var request: Request = ShellSearchSuggestions.pinnedRequest

    private let debounce: TimeInterval
    private var pendingWork: DispatchWorkItem?
    private var inFlight: SuggestFetch?
    /// Bumped by every ask and cancel: a cancelled request's late answer is dropped.
    private var token = 0
    /// Suggest requests started (tests and logs).
    private(set) var requestCount = 0

    init(fetcher: SuggestFetching = URLSessionSuggestFetcher(), debounce: TimeInterval = 0.12) {
        self.fetcher = fetcher
        self.debounce = debounce
    }

    /// Asks `engine` about `text`, superseding the ask before it. `deliver` runs once, on the
    /// main thread, with the rows; it does not run when nothing is asked.
    func ask(_ text: String, searchingWith engine: SearchProvider?, isPrivate: Bool, deliver: @escaping ([SearchSuggestion]) -> Void) {
        cancel()
        guard !isPrivate, let engine, let (url, format) = request(text, engine) else { return }
        let token = self.token
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.token == token else { return }
            self.pendingWork = nil
            self.requestCount += 1
            self.inFlight = self.fetcher.fetch(url) { [weak self] answer in
                guard let self, self.token == token else { return }
                self.inFlight = nil
                let phrases = answer.map { SearchSuggestionParser.parse($0.data, format: format, encoding: $0.encoding) } ?? []
                // A row searches with the profile's own engine, as the search row does.
                deliver(phrases.compactMap { phrase in
                    engine.searchURL(for: phrase).map { SearchSuggestion(text: phrase, destinationURL: $0) }
                })
            }
        }
        pendingWork = work
        if debounce > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
        } else {
            work.perform()
        }
    }

    func cancel() {
        token += 1
        pendingWork?.cancel()
        pendingWork = nil
        inFlight?.cancel()
        inFlight = nil
    }
}

/// WebKit: the search preference in user defaults. Its suggestions are the
/// shell's (`ShellSearchSuggestions`), which the Chromium services use too.
final class WebKitCommandBarServices: CommandBarServices {
    private let defaults: UserDefaults
    let suggestions: ShellSearchSuggestions
    var onSearchProviderChange: (() -> Void)?

    var preference: SearchProviderPreference {
        didSet {
            guard preference != oldValue else { return }
            preference.save(to: defaults)
            onSearchProviderChange?()
        }
    }

    init(defaults: UserDefaults = .standard, fetcher: SuggestFetching = URLSessionSuggestFetcher(), debounce: TimeInterval = 0.12) {
        self.defaults = defaults
        suggestions = ShellSearchSuggestions(fetcher: fetcher, debounce: debounce)
        preference = SearchProviderPreference.load(from: defaults)
    }

    /// Suggest requests started (tests and logs).
    var requestCount: Int { suggestions.requestCount }

    func searchProvider(for profileID: Profile.ID) -> SearchProvider {
        preference.provider
    }

    func commandBarWillOpen(profileID: Profile.ID) {}

    func query(_ text: String, profileID: Profile.ID, isPrivate: Bool, suggestionsFrom engine: SearchProvider?,
               deliver: @escaping (CommandBarLiveResults) -> Void) {
        suggestions.ask(text, searchingWith: engine, isPrivate: isPrivate) { rows in
            deliver(CommandBarLiveResults(query: text, suggestions: rows))
        }
    }

    func cancel() {
        suggestions.cancel()
    }

    func deleteFromHistory(_ url: URL, profileID: Profile.ID, completion: @escaping (Bool) -> Void) -> Bool {
        false
    }
}
