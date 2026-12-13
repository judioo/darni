import Foundation

/// Pure command-bar result ranking and filtering (no UI imports).
public enum CommandBarSearch {

    public enum Mode: Equatable {
        case blended
        case commandsOnly
    }

    public enum ResultKind: Equatable {
        case openTab
        case openURL
        /// A page from visit history (the shell's `VisitHistory`, or the engine's on Chromium).
        case history
        /// A search provider's autocomplete suggestion.
        case suggestion
        case search
        case command
        /// The typed text is an address Darni does not open (`javascript:…`,
        /// `chrome://flags`). The row says so and does nothing: Return on it
        /// opens nothing and sends nothing (security CB-01).
        case refused
    }

    public struct Result: Equatable, Identifiable {
        public var id: String
        public var kind: ResultKind
        public var title: String
        public var subtitle: String?
        public var tabID: Tab.ID?
        public var spaceID: Space.ID?
        public var destinationURL: URL?
        public var commandAction: AppCommandAction?
        public var commandID: String?
        public var menuCommandID: String?
        public var keyEquivalent: String?
        /// The Settings › Shortcuts binding that runs this command
        /// (`CommandBarShortcuts`): with no keys, the row says the person can set some.
        public var shortcutID: String?
        /// The site search (`SiteSearchEngine.id`) whose template made `destinationURL`.
        public var siteSearchID: String?

        public init(
            id: String,
            kind: ResultKind,
            title: String,
            subtitle: String? = nil,
            tabID: Tab.ID? = nil,
            spaceID: Space.ID? = nil,
            destinationURL: URL? = nil,
            commandAction: AppCommandAction? = nil,
            commandID: String? = nil,
            menuCommandID: String? = nil,
            keyEquivalent: String? = nil,
            shortcutID: String? = nil,
            siteSearchID: String? = nil
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.subtitle = subtitle
            self.tabID = tabID
            self.spaceID = spaceID
            self.destinationURL = destinationURL
            self.commandAction = commandAction
            self.commandID = commandID
            self.menuCommandID = menuCommandID
            self.keyEquivalent = keyEquivalent
            self.shortcutID = shortcutID
            self.siteSearchID = siteSearchID
        }
    }

    public static func parseMode(_ rawQuery: String) -> (mode: Mode, needle: String) {
        if rawQuery.hasPrefix(">") {
            let rest = String(rawQuery.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return (.commandsOnly, rest.lowercased())
        }
        let needle = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (.blended, needle)
    }

    /// Most history rows shown for one query.
    public static let historyLimit = 5

    /// Builds ranked results. What the person typed is the first row, the
    /// one Return takes: "Open …" for an address, "Search … for “…”" for
    /// anything else (owner's report, 2026-12-13: "inst" led with a tab in
    /// another space, and its search was seventh). Nothing is put ahead of
    /// it: not an open tab, even one showing that same page (owner's report,
    /// 2026-11-20), and not a site the text could be completed to.
    ///
    /// Text with a scheme that Darni does not open (`javascript:…`,
    /// `chrome://flags`) is not searched for by Return: it can carry a local
    /// path, a user name or a page's content, meant as an address (security
    /// CB-01). Its first row says Darni does not open it and does nothing
    /// (`ResultKind.refused`); the search for the text is the row under it,
    /// for the person to choose.
    ///
    /// Below the typed text's row,
    /// in the order they had before: tabs showing exactly the typed page,
    /// the best open tabs, the best command when the typed words start its
    /// title (`isTitlePrefixMatch`), visit history (pages not already open),
    /// weaker tab matches, the provider's suggestions, commands.
    ///
    /// `completion` is a site the text is the start of ("instagram.com" for
    /// "inst"): a row of its own under the first, after any open tab on that
    /// site. The field never shows it; Tab takes it into the field.
    ///
    /// `typedAddressFirst` false is ⌘L's own address, untouched: the tab on
    /// screen leads, so Return reloads nothing. Any edit puts the typed row
    /// back on top.
    ///
    /// What the text is comes from `URLEntry.classify`, or from `live`'s
    /// answer for this exact text (Chromium; `typedDestination`). `live`
    /// also replaces the shell's history and adds suggestions; for other
    /// text it is ignored. The prepared indexes (`tabIndex`, `commandIndex`,
    /// `menuIndex`) and `liveHistory` (`live`'s history as a store) are
    /// built here when not given; the shell keeps them across keystrokes.
    public static func results(
        for query: String,
        in store: SidebarStore,
        isSidebarVisible: Bool = true,
        peekURL: URL? = nil,
        focusedLittleArcID: LittleArcWindow.ID? = nil,
        mediaByTab: [Tab.ID: WebMediaState] = [:],
        tabMuteModel: TabMediaMuteModel = TabMediaMuteModel(),
        navigationSchemes: NavigationURLPolicy.EngineSchemes = [],
        history: VisitHistory = VisitHistory(),
        historyIndex: VisitHistorySearchIndex? = nil,
        liveHistory: VisitHistory? = nil,
        commandCatalog: [AppCommand]? = nil,
        menuCommands: [MenuCommand] = [],
        tabIndex: TabIndex? = nil,
        commandIndex: CommandIndex? = nil,
        menuIndex: MenuCommandSearch.Index? = nil,
        externalLinkDestination: ExternalLinkDestination = .littleArc,
        live: CommandBarLiveResults? = nil,
        searchProvider: SearchProvider = .duckDuckGo,
        completion: String? = nil,
        typedAddressFirst: Bool = true,
        shortcuts: ShortcutOverrides = ShortcutOverrides(),
        now: Date = Date()
    ) -> [Result] {
        let (mode, needle) = parseMode(query)
        let commands = commandIndex ?? CommandIndex(catalog: commandCatalog ?? AppCommandRegistry.all(in: CommandBarContext(
            store: store,
            isSidebarVisible: isSidebarVisible,
            closedTabStack: store.closedTabStack,
            peekURL: peekURL,
            focusedLittleArcID: focusedLittleArcID,
            mediaByTab: mediaByTab,
            tabMuteModel: tabMuteModel,
            navigationSchemes: navigationSchemes,
            externalLinkDestination: externalLinkDestination
        )))
        let menuIndex = menuIndex ?? MenuCommandSearch.Index(menuCommands, registered: commands.catalog)
        let menuMatches = menuIndex.matches(query: needle)
        let menus = menuMatches.map {
            Result(id: "menu-\($0.id)", kind: .command, title: $0.title, subtitle: $0.path,
                   menuCommandID: $0.id, keyEquivalent: $0.keyEquivalent)
        }
        switch mode {
        case .commandsOnly:
            return commandResults(matching: needle, index: commands, store: store, allowEmpty: true,
                                  keys: menuIndex.registeredKeys, shortcuts: shortcuts) + menus
        case .blended:
            guard !needle.isEmpty else { return [] }
            let index = tabIndex ?? TabIndex(store: store)
            let ranked = index.ranked(needle, activeSpaceID: store.activeSpaceID)
            var output: [Result] = []
            // Rows already listed, by page and by title on a host (Arc
            // `dedupByTitleAndHostList`, for every host here).
            var shown: Set<String> = []
            var titles: Set<String> = []
            func isNew(_ url: URL?, title: String) -> Bool {
                let key = url.flatMap(VisitHistory.key(for:))
                if let key, shown.contains(key) { return false }
                let named = Self.titleKey(title, url)
                if let named, titles.contains(named) { return false }
                if let key { shown.insert(key) }
                if let named { titles.insert(named) }
                return true
            }
            /// The first `tabLimit` of `entries` not listed yet, as Switch to Tab rows.
            func appendTabs(_ entries: [TabIndex.Entry]) {
                for entry in entries.prefix(tabLimit) where isNew(entry.tab.url, title: entry.tab.displayTitle) {
                    output.append(TabIndex.row(entry))
                }
            }
            // What the typed text is: an address to open, or words to search.
            let current = live.flatMap { $0.applies(to: query) ? $0 : nil }
            let typed = typedDestination(query, classification: current?.classification, engine: navigationSchemes,
                                         provider: searchProvider)
            // A refused address has its search as the row below, never as what Return takes.
            let offered = typed.refusedScheme == nil ? nil
                : URLEntry.searchURL(for: query.trimmingCharacters(in: .whitespacesAndNewlines), provider: searchProvider)
            let resolved = typed.destinationURL ?? offered
            let direct = typed.address
            let all = ranked.first + ranked.later
            // ⌘L's own address, untouched: the tab on screen is what Return takes.
            let own = typedAddressFirst ? nil : all.first { $0.tab.id == store.selectedTabID }
            if let own {
                appendTabs([own])
            } else {
                output.append(contentsOf: typedRows(typed, offered: offered, query: query, provider: searchProvider))
            }
            // A tab already showing the typed address is only the next row:
            // another account's page (Gmail's u/0 and u/3) or path is a
            // different page, never "the tab you typed".
            if let typedKey = direct.flatMap(VisitHistory.key(for:)) {
                appendTabs(all.filter { $0.historyKey == typedKey })
            }
            // The site the text is the start of: its open tabs, else a row for it, then the other tabs.
            let completed = completion.flatMap { URL(string: "https://\($0)/") }
            let completedHost = completed.flatMap { Self.plainHost($0) }
            let onSite = ranked.first.filter { completedHost == nil || Self.plainHost($0.tab.url) == completedHost }
            appendTabs(onSite)
            if let completed, let completion, completedHost != direct.flatMap(Self.plainHost), onSite.isEmpty,
               isNew(completed, title: completion) {
                output.append(Result(
                    id: Self.completionID(completion),
                    kind: .openURL,
                    title: completion,
                    subtitle: completed.absoluteString,
                    destinationURL: completed
                ))
            }
            appendTabs(ranked.first.filter { completedHost != nil && Self.plainHost($0.tab.url) != completedHost })
            // Now the typed page counts as listed, for history and suggestions.
            if let direct { _ = isNew(direct, title: direct.host() ?? direct.absoluteString) }
            if own != nil, direct == nil {
                output.append(contentsOf: typedRows(typed, offered: offered, query: query, provider: searchProvider))
            }
            let hasSearchRow = direct == nil && resolved != nil
            var commandRows = commandResults(matching: needle, index: commands, store: store, allowEmpty: false,
                                             keys: menuIndex.registeredKeys, shortcuts: shortcuts) + menus
            // The best command, when its title starts with the typed words
            // ("peek" → Peek at URL…), comes after the search and the open
            // tabs, ahead of history and the provider's suggestions (owner,
            // 2026-11-27).
            if hasSearchRow, let first = commandRows.first, Self.isTitlePrefixMatch(needle, title: first.title) {
                output.append(commandRows.removeFirst())
            }
            // Pages already open as tabs (or typed exactly) are not repeated as history.
            let historyExcluded = shown.union(all.compactMap(\.historyKey))
            let historySource = current?.history.map { liveHistory ?? VisitHistory(records: $0) } ?? history
            let historyRows = historyResults(for: needle, in: historySource,
                                             index: current?.history == nil ? historyIndex : nil, now: now,
                                             excluding: historyExcluded, limit: historyLimit + 3)
            var historyShown = 0
            for row in historyRows where historyShown < historyLimit && isNew(row.destinationURL, title: row.title) {
                output.append(row)
                historyShown += 1
            }
            // Weaker tab matches (an address that merely contains the text,
            // a bookmark-import space) only after history, and few.
            var later = 0
            for entry in ranked.first.dropFirst(tabLimit) + ranked.later where later < laterTabLimit {
                guard isNew(entry.tab.url, title: entry.tab.displayTitle) else { continue }
                output.append(TabIndex.row(entry))
                later += 1
            }
            output.append(contentsOf: suggestionResults(current?.suggestions ?? [], query: query, excluding: shown, fallback: resolved))
            output.append(contentsOf: commandRows)
            return output
        }
    }

    /// Shortest typed text that moves a command up (`isTitlePrefixMatch`):
    /// three letters ("new", "pin") are as often the start of a site's name.
    public static let commandPromotionMinLength = 4

    /// The typed text is the start of the command's title, whole words or the
    /// last one cut short ("peek", "peek at u" for Peek at URL…; not "dark"
    /// for Appearance: Dark, nor "eek").
    static func isTitlePrefixMatch(_ needle: String, title: String) -> Bool {
        let typed = needle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard typed.count >= commandPromotionMinLength else { return false }
        let words = title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.hasPrefix(typed)
    }

    /// Most open tabs listed first; the rest of the strong matches wait until after history.
    public static let tabLimit = 3
    /// Most weaker tab matches listed.
    public static let laterTabLimit = 2

    /// A row's title on its host: two rows with both equal are one page to the reader.
    static func titleKey(_ title: String, _ url: URL?) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, let host = url.flatMap(plainHost) else { return nil }
        return trimmed + "\n" + host
    }

    static func plainHost(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Up to `limit` recent tabs of the active profile for an empty ⌘T bar
    /// (Arc lists about five, "Switch to Tab"), not the one on screen.
    public static func recentTabResults(in store: SidebarStore, limit: Int = 5) -> [Result] {
        let selected = store.selectedTabID
        return store.recentTabSwitcherItems(limit: limit + 1)
            .filter { $0.id != selected }
            .prefix(limit)
            .map { item in
                Result(id: "tab-\(item.id.uuidString)", kind: .openTab, title: item.title, subtitle: item.spaceName,
                       tabID: item.id, spaceID: store.spaceContaining(tabID: item.id), destinationURL: item.url)
            }
    }

    // MARK: - History

    private static func historyResults(
        for needle: String,
        in history: VisitHistory,
        index: VisitHistorySearchIndex?,
        now: Date,
        excluding shown: Set<String>,
        limit: Int = historyLimit
    ) -> [Result] {
        let matches = (index ?? history.searchIndex).matches(for: needle, now: now, limit: limit, excluding: shown)
        return matches.map { match in
            let record = match.record
            return Result(
                id: "history-\(record.url.absoluteString)",
                kind: .history,
                title: record.displayTitle,
                subtitle: VisitHistory.strippedAddress(record.url),
                destinationURL: record.url
            )
        }
    }

    // MARK: - Suggestions

    /// Provider suggestions, minus the typed text itself (the search row
    /// covers it) and pages already listed.
    private static func suggestionResults(
        _ suggestions: [SearchSuggestion],
        query: String,
        excluding shown: Set<String>,
        fallback: URL?
    ) -> [Result] {
        let typed = CommandBarLiveResults.normalized(query)
        var seen: Set<String> = [typed]
        var rows: [Result] = []
        for suggestion in suggestions {
            let text = CommandBarLiveResults.normalized(suggestion.text)
            guard !text.isEmpty, seen.insert(text).inserted, suggestion.destinationURL != fallback else { continue }
            if let key = VisitHistory.key(for: suggestion.destinationURL), shown.contains(key) { continue }
            rows.append(Result(
                id: "suggest-\(suggestion.destinationURL.absoluteString)",
                kind: .suggestion,
                title: suggestion.text,
                subtitle: suggestion.destinationURL.host(),
                destinationURL: suggestion.destinationURL
            ))
            if rows.count == suggestionLimit { break }
        }
        return rows
    }

    // MARK: - Commands

    private struct RankedCommand {
        var command: AppCommand
        var score: Int
        var titleLength: Int
    }

    private static func commandResults(
        matching needle: String,
        index: CommandIndex,
        store: SidebarStore,
        allowEmpty: Bool,
        keys: [String: String] = [:],
        shortcuts: ShortcutOverrides = ShortcutOverrides()
    ) -> [Result] {
        var ranked: [RankedCommand] = []
        let prepared = TypeTravelFuzzyMatch.Needle(needle)
        let needleLength = needle.count

        for entry in index.entries {
            let command = entry.command
            if needle.isEmpty {
                guard allowEmpty else { continue }
                let bump = store.commandBarUsageBumps[command.id, default: 0]
                ranked.append(RankedCommand(command: command, score: bump * 100, titleLength: command.title.count))
                continue
            }
            guard needleLength >= command.minQueryLength else { continue }
            guard let match = TypeTravelFuzzyMatch.bestScore(prepared, title: entry.title, keywords: entry.keywords) else { continue }
            let bump = store.commandBarUsageBumps[command.id, default: 0]
            let score = match.score + bump * 25
            ranked.append(RankedCommand(command: command, score: score, titleLength: match.haystackLength))
        }

        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.titleLength < rhs.titleLength
        }

        // ⌃1…⌃9 follow the active profile's spaces, as the Spaces menu does.
        var spaceIndex: [Space.ID: Int]?
        func place(of spaceID: Space.ID) -> Int? {
            if spaceIndex == nil {
                spaceIndex = Dictionary(store.spacesInActiveProfile.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            }
            return spaceIndex?[spaceID]
        }
        return ranked.map { item in
            let binding = CommandBarShortcuts.bindingID(for: item.command, spaceIndex: place(of:))
            return Result(
                id: "cmd-\(item.command.id)",
                kind: .command,
                title: item.command.title,
                subtitle: "Command",
                commandAction: item.command.action,
                commandID: item.command.id,
                keyEquivalent: CommandBarShortcuts.keys(for: binding, title: item.command.title, overrides: shortcuts,
                                                        menuKeys: keys),
                shortcutID: binding
            )
        }
    }

    static func tabs(in entry: SidebarEntry) -> [Tab] {
        switch entry {
        case .tab(let tab): return [tab]
        case .split(let split): return split.tabs
        case .easel: return []
        case .folder(let folder): return SidebarTree.tabs(folder.children)
        case .tabGroup(let reference): return reference.group.tabs
        }
    }

    // MARK: - The typed row

    /// What the typed text is, and so what Return on its row does.
    public enum TypedText: Equatable, Sendable {
        case address(URL)
        case search(URL)
        /// An address with this scheme, which Darni does not open. Nothing happens.
        case refused(scheme: String)
        /// Nothing to open or search (no search engine answers).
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

    /// What Return on `query` does: the engine's answer for this text when it
    /// has one the shell takes, else `URLEntry.classify`. The engine's
    /// address is taken only when the shell may open it and it is the
    /// address typed (`URLEntry.isTyped`), so a completion never stands in
    /// for the text.
    ///
    /// Text with a scheme is an address or nothing, whatever the engine
    /// says of it: the shell opens it, or refuses it (security CB-01). It is
    /// never a search here.
    ///
    /// The rows ask here, and so does the shell for Return with no rows
    /// (`BrowserViewModel.commandBarTypedDestination`): one answer for both.
    public static func typedDestination(_ query: String, classification: InputClassification?,
                                 engine: NavigationURLPolicy.EngineSchemes, provider: SearchProvider) -> TypedText {
        let scheme = URLEntry.scheme(of: query)
        switch classification {
        case .url(let url) where NavigationURLPolicy.allows(url, engine: engine) && URLEntry.isTyped(url, as: query):
            return .address(url)
        case .search(let url) where scheme == nil:
            return .search(url)
        default:
            switch URLEntry.classify(query, engine: engine, provider: provider) {
            case .url(let url): return .address(url)
            // `classify` searches only text with no scheme.
            case .search(let url): return .search(url)
            case nil: return scheme.map { .refused(scheme: $0) } ?? .nothing
            }
        }
    }

    /// The typed text's rows: "Open instagram.com", or "Search Google for
    /// “inst”"; for a refused address, the row that says so and then the
    /// search for the text (`offered`).
    static func typedRows(_ typed: TypedText, offered: URL?, query: String, provider: SearchProvider) -> [Result] {
        switch typed {
        case .address(let url):
            return [Result(
                id: "url-\(url.absoluteString)",
                kind: .openURL,
                title: "Open \(openTitle(url))",
                subtitle: url.absoluteString,
                destinationURL: url
            )]
        case .search(let url):
            return [searchRow(url, query: query, provider: provider)]
        case .refused(let scheme):
            return [Result(id: "refused-\(scheme)", kind: .refused, title: refusalTitle(scheme: scheme))]
                + (offered.map { [searchRow($0, query: query, provider: provider)] } ?? [])
        case .nothing:
            return []
        }
    }

    /// What an Open row names: the host, a file's path, else the whole address.
    public static func openTitle(_ url: URL) -> String {
        if let host = url.host(), !host.isEmpty { return host }
        return url.isFileURL ? url.path : url.absoluteString
    }

    /// Schemes of which Darni opens some addresses and not others
    /// (`NavigationURLPolicy.allows`): the row speaks of this address.
    private static let partlyOpenedSchemes: Set<String> = ["about", "chrome", "view-source", "http", "https", "file", "data"]

    /// "Darni doesn't open javascript addresses", or of a scheme it opens in part "Darni doesn't open this chrome address".
    static func refusalTitle(scheme: String) -> String {
        partlyOpenedSchemes.contains(scheme) ? "Darni doesn't open this \(scheme) address" : "Darni doesn't open \(scheme) addresses"
    }

    /// A search for the typed text. One that goes somewhere other than the
    /// default engine (the engine's own keyword search) names no engine and
    /// shows its host.
    static func searchRow(_ url: URL, query: String, provider: SearchProvider) -> Result {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDefault = provider.searchURL(for: text).flatMap(plainHost) == plainHost(url)
        return Result(
            id: "search-\(url.absoluteString)",
            kind: .search,
            title: isDefault ? "Search \(provider.name) for “\(text)”" : "Search for “\(text)”",
            subtitle: isDefault ? nil : url.host(),
            destinationURL: url
        )
    }

    /// The row of the site the typed text is the start of (`completion`).
    public static func completionID(_ completion: String) -> String { "completion-\(completion)" }
}
