import Foundation

/// Where links opened from other apps go (Arc
/// `openExternalLinksInLittleBrowserEnabled`, PEEK-LITTLE-BROWSER §2.1).
public enum ExternalLinkDestination: String, CaseIterable, Codable, Sendable {
    /// A disposable Little Arc window, so the sidebar stays tidy (Arc's default).
    case littleArc
    /// A new Today tab in the space of the window last in front.
    case activeSpace

    public var title: String {
        switch self {
        case .littleArc: return "Open External Links in Little Darni"
        case .activeSpace: return "Open External Links in the Current Space"
        }
    }

    /// The External Links menu's wording.
    public var menuTitle: String {
        switch self {
        case .littleArc: return "Open in Little Darni"
        case .activeSpace: return "Open in the Current Space"
        }
    }

    static let defaultsKey = "ReArcExternalLinkDestination"

    public static func load(from defaults: UserDefaults) -> ExternalLinkDestination {
        defaults.string(forKey: defaultsKey).flatMap(ExternalLinkDestination.init(rawValue:)) ?? .littleArc
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// Decides what a link from another app does. Only web pages (and local
/// files) are admitted, through the same URL policy as the command bar. As
/// in Arc, a link meant for Little ReArc always gets a Little ReArc: the one
/// still showing that page, else a new one, never a tab in a space (a Little
/// ReArc moved into a space is a tab from then on). Links for a space focus
/// a page already open there instead of opening it twice.
public enum ExternalLinkRouting {

    public enum Route: Equatable, Sendable {
        case littleArc(URL, profileID: Profile.ID)
        /// A Little ReArc window still showing the page.
        case focusLittleArc(LittleArcWindow.ID)
        case newTab(URL, spaceID: Space.ID)
        case focusTab(Tab.ID)
        case rejected
    }

    /// Air Traffic Control rules come first: the first enabled rule whose
    /// space or profile exists decides (a page already open in that space, or
    /// in a Little ReArc of that profile, is focused). Otherwise `destination`:
    /// Little ReArc as above, or the current space, which focuses a page
    /// already open in the active profile. `waitingLinks`: the tabs and Little
    /// ReArc windows still waiting for a link's page, by id, with the link's
    /// address (`IncomingLinkCommit`): the same link again focuses its window
    /// or tab instead of opening a second one.
    public static func route(
        _ url: URL,
        destination: ExternalLinkDestination,
        in store: SidebarStore,
        engine: NavigationURLPolicy.EngineSchemes = [],
        rules: LinkRoutingState = LinkRoutingState(),
        allowsFiles: Bool = true,
        waitingLinks: [UUID: URL] = [:]
    ) -> Route {
        guard admits(url, engine: engine, allowsFiles: allowsFiles) else { return .rejected }
        if let rule = rules.firstMatch(for: url, in: store) {
            switch rule.destination {
            case .space(let spaceID):
                let open = store.displayTabs(in: spaceID).first { shows(url, $0.id, $0.url, waitingLinks) }
                return open.map { .focusTab($0.id) } ?? .newTab(url, spaceID: spaceID)
            case .littleArc(let profileID):
                return littleArc(url, profileID: profileID, in: store, waitingLinks: waitingLinks)
            }
        }
        switch destination {
        case .littleArc:
            return littleArc(url, profileID: store.activeProfileID, in: store, waitingLinks: waitingLinks)
        case .activeSpace:
            if let open = openTab(matching: url, in: store, waitingLinks: waitingLinks) { return .focusTab(open) }
            return .newTab(url, spaceID: store.activeSpaceID)
        }
    }

    /// What Darni says, in a notice of its own, about a link from another app it will not open,
    /// instead of saying nothing (security, 2026-12-05).
    public static let refusedNotice = "Darni only opens web links"

    /// Whether a link from another app may open at all: an http or https address with a host,
    /// or (`allowsFiles`: the Mac, for the file types it already opens) a local file, that the
    /// navigation policy loads. The Mac and iOS ask the same question.
    public static func admits(_ url: URL, engine: NavigationURLPolicy.EngineSchemes = [], allowsFiles: Bool) -> Bool {
        switch url.scheme?.lowercased() ?? "" {
        case "http", "https":
            guard let host = url.host(), !host.isEmpty else { return false }
        case "file":
            guard allowsFiles else { return false }
        default:
            return false
        }
        return NavigationURLPolicy.allows(url, engine: engine)
    }

    /// The live Little ReArc of `profileID` showing `url` (the most recently
    /// used), else a new one.
    static func littleArc(_ url: URL, profileID: Profile.ID, in store: SidebarStore, waitingLinks: [UUID: URL] = [:]) -> Route {
        let open = store.littleArcLiveWindows
            .filter { $0.profileID == profileID && shows(url, $0.id, $0.url, waitingLinks) }
            .max { $0.lastActiveAt < $1.lastActiveAt }
        return open.map { .focusLittleArc($0.id) } ?? .littleArc(url, profileID: profileID)
    }

    /// A tab of the active profile (favorites included) already showing `url`.
    static func openTab(matching url: URL, in store: SidebarStore, waitingLinks: [UUID: URL] = [:]) -> Tab.ID? {
        let favorites = store.favorites(in: store.activeProfileID)
        let spaceTabs = store.spaces(in: store.activeProfileID).flatMap { store.displayTabs(in: $0.id) }
        return (favorites + spaceTabs).first { shows(url, $0.id, $0.url, waitingLinks) }?.id
    }

    /// Whether the tab or window `id`, saved at `saved`, shows `url` or waits for it.
    private static func shows(_ url: URL, _ id: UUID, _ saved: URL, _ waitingLinks: [UUID: URL]) -> Bool {
        let target = url.absoluteString
        return saved.absoluteString == target || waitingLinks[id]?.absoluteString == target
    }
}

/// The flood guard on links from other apps (security, 2026-12-05; the same numbers on iOS).
/// Another app can hand Darni a burst of links at once (`open` with many arguments, a script):
/// the first `limit` in `window` seconds open, and the rest wait while Darni asks on a card of
/// its own ("Open N more links?", with Don't Open always shown). At most `mostHeld` wait; later
/// ones are dropped. Pure: the model gives the clock.
public struct ExternalLinkFlood: Equatable, Sendable {
    /// How many links open in `window` seconds before Darni asks.
    public static let limit = 5
    public static let window: TimeInterval = 10
    /// How many links wait at most behind the question.
    public static let mostHeld = 50

    /// What `admit` decides for a link.
    public enum Admission: Equatable, Sendable {
        /// It opens now.
        case open
        /// It waits behind the question.
        case held
        /// Too many wait already. It is dropped.
        case dropped
    }

    /// The links that wait behind the question, and the question's id.
    public struct Held: Equatable, Sendable {
        public let id: UUID
        public internal(set) var urls: [URL]
        /// Links of the same burst past `mostHeld`, dropped while the question waited.
        public internal(set) var dropped = 0

        /// Every link of the burst that has not opened: the held and the dropped.
        public var notOpened: Int { urls.count + dropped }

        /// The question's title.
        public var title: String {
            urls.count == 1 ? "Open 1 more link?" : "Open \(urls.count) more links?"
        }

        /// What the question says under its title.
        public static let message = "Another app is sending a lot of links. Darni held these back."
        public static let openTitle = "Open"
        public static let dontOpenTitle = "Don't Open"

        /// The notice when held links are dropped without the person seeing the question (a burst
        /// with no browser window open, withdrawn when one opens): the count only, never the links.
        public static func notOpenedNotice(_ count: Int) -> String {
            count == 1 ? "1 link wasn't opened" : "\(count) links weren't opened"
        }
    }

    /// The links that opened lately.
    private var opened = SlidingWindowCount(limit: limit, window: window)
    /// The links held behind the question, while it waits for an answer.
    public private(set) var held: Held?

    public init() {}

    /// Counts a link that arrived at `now`. The first `limit` in `window` seconds open. The next
    /// is held, with the question, and so is every link that arrives while it waits.
    public mutating func admit(_ url: URL, at now: Date) -> Admission {
        if var waiting = held {
            guard waiting.urls.count < Self.mostHeld else {
                waiting.dropped += 1
                held = waiting
                return .dropped
            }
            waiting.urls.append(url)
            held = waiting
            return .held
        }
        guard !opened.isFull(at: now) else {
            held = Held(id: UUID(), urls: [url])
            return .held
        }
        opened.record(at: now)
        return .open
    }

    /// The person answered the question: the links to open now (none for Don't Open). Open
    /// starts the count again; Don't Open does not, so the next link of the same burst asks again.
    public mutating func takeHeld(open: Bool) -> [URL] {
        guard let waiting = held else { return [] }
        held = nil
        guard open else { return [] }
        opened.reset()
        return waiting.urls
    }
}

/// A link from another app is not the person's choice and has not been seen to answer, so its
/// address is shown and saved only once its page commits (security, 2026-12-05; Chrome's
/// pending-entry rule for a page-started load, iOS milestone 9a). Its tab, or Little Darni
/// window, is made with no page of its own (`noPageYet`) and a neutral title; the link's
/// address waits beside it until a commit decides. Pure, so iOS can share it.
public enum IncomingLinkCommit {
    /// What a link's tab has until its page arrives: no page, nothing that names a site.
    public static let noPageYet = URL(string: "about:blank")!
    /// The tab's title meanwhile.
    public static let tabTitle = "New Tab"

    public enum Decision: Equatable, Sendable {
        /// The tab is not waiting for a link's page (none, or the tab took another address
        /// since, one the person typed or picked): commits go their usual way.
        case notWaiting
        /// Not the link's page: an empty document, an error page, a load that ended with no page.
        /// Nothing is saved, and the tab keeps waiting.
        case keepWaiting
        /// The link's page, or a later one, committed: its address is the tab's from now.
        case takeAddress
    }

    /// `link`: the address the tab waits for, if any. `saved`: the tab's saved address now.
    /// `committed`: what the engine reports as committed. `isErrorPage`: the engine shows an
    /// error page for it (Chromium commits one at the failed address).
    public static func decide(link: URL?, saved: URL, committed: URL?, isErrorPage: Bool) -> Decision {
        guard link != nil, saved.absoluteString == noPageYet.absoluteString else { return .notWaiting }
        guard let committed, committed.absoluteString != noPageYet.absoluteString, !isErrorPage else { return .keepWaiting }
        return .takeAddress
    }
}
