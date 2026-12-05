#if REARC_CHROMIUM
import Foundation
import ReArcEngine
import SidebarModel

// Command-bar data from the engine (C-ABI.md "Profile history query and
// deletion (1.23)" and the search_autocomplete section of the header, 1.26):
// history, the default search and the URL-vs-search decision. The engine's
// autocomplete (`ReArcAutocompleteStart`) is never called: its SearchProvider
// asks the search engine with the profile's cookies and Chrome's client codes
// (security MS-01, MS-02, MS-06, 2026-12-05). Suggestions are the shell's own
// (`ShellSearchSuggestions`). `ShellSuggestionSourceTests` fails if a call comes back.
// Every call is gated on its minor and feature, takes a persistent profile
// (the engine rejects off-the-record IDs) and completes once on a deferred
// UI task; a synchronous rejection runs no callback, so its context is
// released here. Strings and rows are borrowed for the callback and copied.

private func string(_ pointer: UnsafePointer<CChar>?) -> String {
    pointer.map { String(cString: $0) } ?? ""
}

/// Retained (+1) context of one accepted call, released by its single callback.
private final class CallBox<Value> {
    static var live: Int { CallBoxCount.live }
    let body: (ReArcStatus, Value) -> Void
    init(_ body: @escaping (ReArcStatus, Value) -> Void) {
        self.body = body
        CallBoxCount.live += 1
    }
    deinit { CallBoxCount.live -= 1 }
}

enum CallBoxCount {
    /// Command-bar call contexts not yet released (self-test drains it to zero).
    static var live = 0
}

private let historyCallback: ReArcHistoryCallback = { context, status, _, entries, count in
    guard let context else { return }
    var rows: [ChromiumHistoryRow] = []
    if let entries {
        for index in 0..<count {
            let e = entries[index]
            rows.append(ChromiumHistoryRow(title: string(e.title), url: string(e.url), visitTimeUS: e.visit_time_us, visitCount: e.visit_count))
        }
    }
    let box = Unmanaged<CallBox<[ChromiumHistoryRow]>>.fromOpaque(context).takeRetainedValue()
    MainActor.assumeIsolated { box.body(status, rows) }
}

private let providerCallback: ReArcSearchProviderCallback = { context, status, _, provider in
    guard let context else { return }
    let copied = provider.flatMap { p -> SearchProvider? in
        let e = p.pointee
        return ChromiumSearchMapping.provider(name: string(e.name), keyword: string(e.keyword),
                                              searchURL: string(e.search_url), suggestURL: string(e.suggest_url))
    }
    let box = Unmanaged<CallBox<SearchProvider?>>.fromOpaque(context).takeRetainedValue()
    MainActor.assumeIsolated { box.body(status, copied) }
}

private let classifyCallback: ReArcClassifyCallback = { context, status, _, result in
    guard let context else { return }
    let copied = result.flatMap { ChromiumSearchMapping.classification(kind: $0.pointee.kind, destination: string($0.pointee.destination_url)) }
    let box = Unmanaged<CallBox<InputClassification?>>.fromOpaque(context).takeRetainedValue()
    MainActor.assumeIsolated { box.body(status, copied) }
}

extension ChromiumRuntime {
    private var serviceReady: Bool { isReady && !isStopping }

    private func start<Value>(
        _ name: String,
        _ body: @escaping (ReArcStatus, Value) -> Void,
        _ call: (UnsafeMutableRawPointer) -> ReArcStatus
    ) -> ReArcStatus {
        let context = Unmanaged.passRetained(CallBox(body)).toOpaque()
        let status = call(context)
        if status != .rearcOK {
            Unmanaged<CallBox<Value>>.fromOpaque(context).release()
            ChromiumLog.trace("\(name) rejected: \(status.rearcName)")
        }
        return status
    }

    /// `ReArcHistoryQuery`: empty text lists recent pages, newest first.
    @discardableResult
    func queryHistory(profile: UInt64, text: String, limit: UInt32,
                      completion: @escaping (ReArcStatus, [ChromiumHistoryRow]) -> Void) -> ReArcStatus {
        guard capabilities.historyQuery, serviceReady else { return ReArcStatus(REARC_UNSUPPORTED) }
        let interval = PerfSignposts.beginEngineCall("HistoryQuery")
        return start("history query", { status, rows in interval.end(); completion(status, rows) }) { context in
            text.withCString { ReArcHistoryQuery(profile, $0, limit, historyCallback, context) }
        }
    }

    @discardableResult
    func deleteHistoryURL(profile: UInt64, url: String, completion: @escaping (ReArcStatus) -> Void) -> ReArcStatus {
        guard capabilities.historyQuery, serviceReady else { return ReArcStatus(REARC_UNSUPPORTED) }
        return callAsync({ status, _ in completion(status) }) { context, trampoline in
            url.withCString { ReArcHistoryDeleteURL(profile, $0, trampoline, context) }
        }
    }

    @discardableResult
    func defaultSearchProvider(profile: UInt64, completion: @escaping (ReArcStatus, SearchProvider?) -> Void) -> ReArcStatus {
        guard capabilities.searchAutocomplete, serviceReady else { return ReArcStatus(REARC_UNSUPPORTED) }
        return start("default search provider", completion) { context in
            ReArcSearchGetDefaultProvider(profile, providerCallback, context)
        }
    }

    /// `ReArcSearchSetDefaultProvider` (persistent profiles; a policy-managed default is invalid_state).
    @discardableResult
    func setDefaultSearchProvider(profile: UInt64, _ provider: SearchProvider, completion: @escaping (ReArcStatus) -> Void) -> ReArcStatus {
        guard capabilities.searchAutocomplete, serviceReady else { return ReArcStatus(REARC_UNSUPPORTED) }
        return provider.name.withCString { name in
            provider.keyword.withCString { keyword in
                provider.searchTemplate.withCString { search in
                    (provider.suggestTemplate ?? "").withCString { suggest in
                        var value = ReArcSearchProvider(name: name, keyword: keyword, search_url: search, suggest_url: suggest,
                                                        is_managed: false, is_prepopulated: false)
                        return callAsync({ status, _ in completion(status) }) { context, trampoline in
                            ReArcSearchSetDefaultProvider(profile, &value, trampoline, context)
                        }
                    }
                }
            }
        }
    }

    /// `ReArcSearchClassifyInput`: Chromium's URL-vs-search decision (synchronous providers, no network).
    @discardableResult
    func classifyInput(profile: UInt64, text: String, completion: @escaping (ReArcStatus, InputClassification?) -> Void) -> ReArcStatus {
        guard capabilities.searchAutocomplete, serviceReady else { return ReArcStatus(REARC_UNSUPPORTED) }
        return start("classify input", completion) { context in
            text.withCString { ReArcSearchClassifyInput(profile, $0, classifyCallback, context) }
        }
    }

    /// Command-bar call contexts still waiting for their callback.
    var liveCommandBarContexts: Int { CallBoxCount.live }
}

/// The command bar on Chromium: history from the profile's HistoryService
/// (`history_query`), the default search and Chromium's URL-vs-search
/// classification (`search_autocomplete`). Without a feature, that part falls
/// back to the WebKit services (the shell's search preference and visit
/// store). Suggestions are the shell's on every engine (`fallback.suggestions`).
final class ChromiumCommandBarServices: CommandBarServices {
    static let historyLimit: UInt32 = 50

    private unowned let runtime: ChromiumRuntime
    let fallback: WebKitCommandBarServices
    private var providers: [Profile.ID: SearchProvider] = [:]
    private var providerRequests: Set<Profile.ID> = []
    /// Profiles whose default search could not be read; asked again when the bar opens.
    private var providerUnavailable: Set<Profile.ID> = []
    /// Bumped by every query and cancel; older callbacks are dropped.
    private var token = 0
    /// Results delivered, by source (logs and the self-test).
    private(set) var deliveries: [String: Int] = [:]
    var onSearchProviderChange: (() -> Void)?

    init(runtime: ChromiumRuntime, fallback: WebKitCommandBarServices = WebKitCommandBarServices()) {
        self.runtime = runtime
        self.fallback = fallback
        fallback.onSearchProviderChange = { [weak self] in self?.onSearchProviderChange?() }
    }

    private var capabilities: ChromiumCapabilities { runtime.capabilities }

    func searchProvider(for profileID: Profile.ID) -> SearchProvider {
        guard capabilities.searchAutocomplete else { return fallback.searchProvider(for: profileID) }
        if let provider = providers[profileID] { return provider }
        if !providerUnavailable.contains(profileID) { refreshSearchProvider(for: profileID) }
        return fallback.searchProvider(for: profileID)
    }

    /// Only the default search the engine has reported for the profile. Until then
    /// `searchProvider` answers with the WebKit preference's engine, which must not get
    /// what a person types into a profile that searches with another.
    func suggestionEngine(for profileID: Profile.ID) -> SearchProvider? {
        guard capabilities.searchAutocomplete else { return fallback.searchProvider(for: profileID) }
        return providers[profileID]
    }

    /// Settings › Profiles may have changed the default since the last read.
    func commandBarWillOpen(profileID: Profile.ID) {
        providerUnavailable.remove(profileID)
        refreshSearchProvider(for: profileID)
    }

    /// Re-reads the profile's default search (it changes in Settings › Profiles).
    func refreshSearchProvider(for profileID: Profile.ID, completion: (() -> Void)? = nil) {
        guard capabilities.searchAutocomplete, providerRequests.insert(profileID).inserted else { return }
        runtime.withEngineProfile(.persistent(profileID)) { [weak self] engineID in
            guard let self else { return }
            guard let engineID else {
                self.providerRequests.remove(profileID)
                self.providerUnavailable.insert(profileID)
                return
            }
            let status = self.runtime.defaultSearchProvider(profile: engineID) { [weak self] status, provider in
                guard let self else { return }
                self.providerRequests.remove(profileID)
                if let provider, self.providers[profileID] != provider {
                    self.providers[profileID] = provider
                    ChromiumLog.info("default search for profile \(profileID): \(provider.name) \(provider.searchTemplate)")
                    self.onSearchProviderChange?()
                } else if provider == nil {
                    self.providerUnavailable.insert(profileID)
                    ChromiumLog.info("default search for profile \(profileID) unavailable: \(status.rearcName)")
                }
                completion?()
            }
            if status != .rearcOK {
                self.providerRequests.remove(profileID)
                self.providerUnavailable.insert(profileID)
            }
        }
    }

    func query(_ text: String, profileID: Profile.ID, isPrivate: Bool, suggestionsFrom engine: SearchProvider?,
               deliver: @escaping (CommandBarLiveResults) -> Void) {
        cancel()
        let token = self.token
        let accumulated = Accumulator(query: text)
        let send: (String) -> Void = { [weak self] source in
            guard let self, self.token == token else { return }
            guard accumulated.lastDelivered != accumulated.value.results else { return }
            accumulated.lastDelivered = accumulated.value.results
            self.deliveries[source, default: 0] += 1
            deliver(accumulated.value.results)
        }
        // The search engine's suggestions: the shell's own request, never the engine's.
        fallback.suggestions.ask(text, searchingWith: engine, isPrivate: isPrivate) { rows in
            accumulated.value.merge(.suggestions(rows))
            send("suggest")
        }
        // Off-the-record profiles have no reachable history.
        guard !isPrivate, capabilities.historyQuery || capabilities.searchAutocomplete else { return }
        runtime.withEngineProfile(.persistent(profileID)) { [weak self] engineID in
            guard let self, self.token == token, let engineID else { return }
            if self.capabilities.historyQuery {
                self.runtime.queryHistory(profile: engineID, text: text, limit: Self.historyLimit) { status, rows in
                    guard status == .rearcOK else { return }
                    accumulated.value.merge(.history(rows.compactMap(\.record)))
                    send("history")
                }
            }
            guard self.capabilities.searchAutocomplete else { return }
            self.runtime.classifyInput(profile: engineID, text: text) { status, classification in
                guard status == .rearcOK else { return }
                accumulated.value.merge(.classification(classification))
                send("classify")
            }
        }
    }

    func cancel() {
        token += 1
        fallback.cancel()
    }

    /// HistoryService's text query on the host (`ReArcHistoryQuery`, persistent profiles only).
    func siteSearchHistory(host: String, profileID: Profile.ID, completion: @escaping ([VisitRecord]) -> Void) {
        guard capabilities.historyQuery else { return }
        runtime.withEngineProfile(.persistent(profileID)) { [weak self] engineID in
            guard let self, let engineID else { return }
            self.runtime.queryHistory(profile: engineID, text: host, limit: Self.siteSearchHistoryLimit) { status, rows in
                guard status == .rearcOK else { return }
                completion(rows.compactMap(\.record))
            }
        }
    }

    static let siteSearchHistoryLimit: UInt32 = 200

    func deleteFromHistory(_ url: URL, profileID: Profile.ID, completion: @escaping (Bool) -> Void) -> Bool {
        guard capabilities.historyQuery, let engineID = runtime.engineProfileID(for: .persistent(profileID)) else { return false }
        let status = runtime.deleteHistoryURL(profile: engineID, url: url.absoluteString) { status in
            ChromiumLog.info("history delete \(url.absoluteString): \(status.rearcName)")
            completion(status == .rearcOK)
        }
        return status == .rearcOK
    }

    private final class Accumulator {
        var value: CommandBarLiveAccumulator
        var lastDelivered: CommandBarLiveResults?
        init(query: String) { value = CommandBarLiveAccumulator(query: query) }
    }
}
#endif
