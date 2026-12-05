import Foundation

/// Arc's sidebar media strips (MINI-PLAYER.md §3.2, `MediaControlsData`):
/// one entry per source tab with a media session. A tab gets an entry when it
/// starts playing; the entry stays while the session lives, paused included.
/// Ending the session, closing the tab or the strip's close button removes it.
/// The tab on screen has its strip like any other. Arc shows a strip only
/// once its tab is off screen (MINI-PLAYER.md §3.2), and Darni did until
/// 2103: the owner, looking at the one tab that played, read the players
/// below as the list of what plays and found that tab missing from it.
/// A tab that sounds with no session at all gets one after `soundOnlyAfter`.
///
/// Every entry has a strip: none is dropped for a count. Up to Darni 2103
/// the list was cut to the three most recently started, so a tab still
/// playing lost its strip to three newer ones that were paused.
public struct MediaControlsModel: Equatable, Sendable {
    /// Sound from a page with no media session (Web Audio, a stream's far
    /// end: nothing the engine can pause) gets a strip too, to mute it and
    /// find its tab. It must last this long first, so a notification's ping
    /// makes none.
    public static let soundOnlyAfter: TimeInterval = 2
    /// Such a strip stays this long after the sound stops, so sound that
    /// comes and goes (a game's effects) does not make it come and go.
    public static let soundOnlyLinger: TimeInterval = 5

    public struct Entry: Equatable, Sendable {
        public var tabID: UUID
        /// `userRequestedClose`: hidden until the tab starts playing again or
        /// moves to another item (Arc keys it on the media content: the next
        /// video of a playlist brings the strip back).
        public var isDismissed = false
        /// Made for sound alone: its tab has had no media session playing.
        public var isSoundOnly = false
    }

    /// Most recently started first. A tie (two tabs first seen playing in the
    /// same snapshot) goes by tab id, never by site or title.
    public private(set) var entries: [Entry] = []
    private var playing: Set<UUID> = []
    private var titles: [UUID: String] = [:]
    /// Tabs that sound with nothing playing, since when.
    private var heardSince: [UUID: Date] = [:]
    /// Sound-only entries whose sound has stopped, since when.
    private var quietSince: [UUID: Date] = [:]

    public init() {}

    /// Follows the engines' media snapshots. A tab missing from `media` was
    /// closed or released, so its entry goes. Returns when to call again
    /// with the same snapshot, if only time will change the answer (sound
    /// with no session: `soundOnlyAfter`, `soundOnlyLinger`).
    @discardableResult
    public mutating func update(media: [UUID: WebMediaState], now: Date = Date()) -> Date? {
        let startedNow = Set(media.filter { $0.value.isPlaying }.map(\.key))
        for id in startedNow.subtracting(playing).sorted(by: { $0.uuidString < $1.uuidString }) {
            entries.removeAll { $0.tabID == id }
            entries.insert(Entry(tabID: id), at: 0)
        }
        playing = startedNow

        let sounding = Set(media.filter { $0.value.isAudible && !$0.value.isPlaying }.map(\.key))
        heardSince = heardSince.filter { sounding.contains($0.key) }
        for id in sounding where heardSince[id] == nil { heardSince[id] = now }
        for id in sounding.sorted(by: { $0.uuidString < $1.uuidString }) where !contains(id) {
            if let since = heardSince[id], now.timeIntervalSince(since) >= Self.soundOnlyAfter {
                entries.insert(Entry(tabID: id, isSoundOnly: true), at: 0)
            }
        }

        // A session that ended takes its entry at once. Sound alone lingers, while its tab is open.
        let quiet = Set(entries.filter { $0.isSoundOnly && media[$0.tabID] != nil && media[$0.tabID]?.hasSession != true }.map(\.tabID))
        quietSince = quietSince.filter { quiet.contains($0.key) }
        for id in quiet where quietSince[id] == nil { quietSince[id] = now }
        entries.removeAll { entry in
            guard media[entry.tabID]?.hasSession != true else { return false }
            guard let since = quietSince[entry.tabID] else { return true }
            return now.timeIntervalSince(since) >= Self.soundOnlyLinger
        }
        quietSince = quietSince.filter { contains($0.key) }

        for index in entries.indices where entries[index].isDismissed {
            let id = entries[index].tabID
            if let title = media[id]?.title, let before = titles[id], title != before { entries[index].isDismissed = false }
        }
        titles = media.compactMapValues(\.title)

        let waiting = heardSince.filter { !contains($0.key) }.values.map { $0.addingTimeInterval(Self.soundOnlyAfter) }
        let lingering = quietSince.values.map { $0.addingTimeInterval(Self.soundOnlyLinger) }
        return (waiting + lingering).min()
    }

    /// The strip's close button (Arc "Close Mini Player").
    public mutating func dismiss(_ tabID: UUID) {
        guard let index = entries.firstIndex(where: { $0.tabID == tabID }) else { return }
        entries[index].isDismissed = true
    }

    /// The strips to show, front first: every entry not closed by its
    /// button, minus `suppressed` (a tab in a call has its call card; a
    /// source whose video a Picture in Picture window really shows). All of
    /// them, the tab on screen included: how many a view draws at once is
    /// the view's (`MediaStripPile`).
    public func strips(suppressed: Set<UUID> = []) -> [UUID] {
        entries
            .filter { !$0.isDismissed && !suppressed.contains($0.tabID) }
            .map(\.tabID)
    }

    /// The tabs with an entry, most recently started first (the media keys' order).
    public var order: [UUID] { entries.map(\.tabID) }

    public func contains(_ tabID: UUID) -> Bool {
        entries.contains { $0.tabID == tabID }
    }

    /// The sources whose video a Picture in Picture window really shows now,
    /// so their strips stay hidden (Arc swaps the two). The shell's floating
    /// panel counts only while it is on a screen with that tab's video
    /// (`panelTabID`); a `.panel` placement alone is not a player. An engine's
    /// own PiP window (WebKit's, Chromium's without `pip_embedded`) counts
    /// while the page is in PiP with no shell placement; with `pip_embedded`
    /// the engine opens none, so such a session has no player until the
    /// panel shows it. A sidebar card carries its strip row and a minimized
    /// panel is the strip, so neither hides one.
    public static func playersOnScreen(media: [UUID: WebMediaState], placements: [UUID: LiveVideoPlacement],
                                       panelTabID: UUID?, engineHasOwnPiPWindow: Bool) -> Set<UUID> {
        var shown: Set<UUID> = []
        if let panelTabID, placements[panelTabID]?.suppressesStrip == true { shown.insert(panelTabID) }
        guard engineHasOwnPiPWindow else { return shown }
        for (id, state) in media where state.isPictureInPicture && placements[id] == nil {
            shown.insert(id)
        }
        return shown
    }
}

/// How the full sidebar draws several strips (MINI-PLAYER.md §3.4). Closed,
/// they are a pile: the front card whole and at most two edges behind it.
/// That is a drawing, not a limit: the pointer over the pile opens every
/// strip as a list. A list longer than `unscrolledCount` cards keeps that
/// height and scrolls, with half of the next card showing so that it reads
/// as a list that goes on, and the tab rows above keep their room.
public enum MediaStripPile {
    /// Cards behind the front one in the closed pile (Arc's "at most two peeking").
    public static let peeking = 2
    /// The open list grows to this many cards before it scrolls.
    public static let unscrolledCount = 4
    /// A strip's controls row: Arc's 33 pt row (MINI-PLAYER.md §2.1). `MediaStripMetrics.height`.
    public static let controlsRowHeight: Double = 33
    /// The open card's title row, with Darni's location line under the title [RA]; Arc's has the
    /// title alone in 33 pt. `MediaStripMetrics.titleRowHeight`.
    public static let titleRowHeight: Double = 42
    /// An open card: the title row over the controls row.
    public static let openCardHeight: Double = titleRowHeight + controlsRowHeight
    public static let openGap: Double = 6

    /// The cards the closed pile draws, front first.
    public static func drawnClosed(of count: Int) -> Int { min(max(0, count), peeking + 1) }

    public static func scrolls(_ count: Int) -> Bool { count > unscrolledCount }

    /// The open list's height: every card, or `unscrolledCount` and a half when it scrolls.
    public static func openHeight(of count: Int) -> Double {
        guard count > 0 else { return 0 }
        guard scrolls(count) else { return Double(count) * openCardHeight + Double(count - 1) * openGap }
        return Double(unscrolledCount) * (openCardHeight + openGap) + openCardHeight / 2
    }
}

/// Asks the sidebar list to scroll a row into view (a strip's go to tab).
/// `serial` makes a repeat a new request, though the selection did not move.
public struct SidebarReveal: Equatable, Sendable {
    public let id: UUID
    public let serial: Int

    public init(id: UUID, serial: Int) {
        self.id = id
        self.serial = serial
    }
}

/// Where a tab's live video (Chromium `pip_embedded`) is shown.
public enum LiveVideoPlacement: String, Equatable, Codable, Sendable {
    /// In the sidebar above the strip, at the sidebar's width [RA].
    case sidebar
    /// A floating Picture in Picture panel (Arc's PiP window).
    case panel
    /// The panel minimized into the strip; "Open Picture in Picture" brings it back.
    case minimized

    /// The placement a new live video starts in: the one asked for this
    /// video (the strip's Pop Out or Show in Sidebar, a covered window's
    /// panel), else the setting's. Controls only starts no video by itself,
    /// so one started by hand there gets the floating panel.
    public static func initial(mode: VideoLeaveMode, requested: LiveVideoPlacement? = nil) -> LiveVideoPlacement {
        requested ?? (mode == .sidebar ? .sidebar : .panel)
    }

    /// Where the video actually goes: a sidebar video needs a sidebar on screen.
    public func effective(sidebarVisible: Bool) -> LiveVideoPlacement {
        self == .sidebar && !sidebarVisible ? .panel : self
    }

    /// The strip hides while the panel shows the video (Arc swaps them).
    public var suppressesStrip: Bool { self == .panel }
}

/// The live video card's size (MINI-PLAYER.md §5.2): the sidebar's width
/// less the 8 pt insets, its height from the video's aspect ratio (16:9 when
/// unknown), clamped to 90…160 pt.
public enum LiveVideoLayout {
    public static let inset: Double = 8
    public static let stripHeight: Double = 33

    public static func videoHeight(sidebarWidth: Double, naturalSize: (width: Double, height: Double)?) -> Double {
        let width = max(0, sidebarWidth - 2 * inset)
        var aspect = 16.0 / 9.0
        if let size = naturalSize, size.width > 0, size.height > 0 { aspect = size.width / size.height }
        return min(160, max(90, (width / aspect).rounded()))
    }
}

/// Whether a live video's view shows a picture: read back from its view a few
/// times while it plays (MINI-PLAYER.md §5.5). Nothing read back, or nothing
/// but black, is a blank player: the strip stays and the card shows a still.
/// A still non-black picture (a song's artwork) is a picture.
public enum LiveVideoDrawing {
    /// Each channel at most this: the overlay's own black, or a surface that never arrived.
    public static let blackLevel: UInt32 = 0x18

    public static func isBlank(_ samples: [UInt32?]) -> Bool {
        let read = samples.compactMap { $0 }
        return read.allSatisfy(isBlack)
    }

    /// 0xRRGGBBAA.
    public static func isBlack(_ rgba: UInt32) -> Bool {
        (rgba >> 24) & 0xFF <= blackLevel && (rgba >> 16) & 0xFF <= blackLevel && (rgba >> 8) & 0xFF <= blackLevel
    }
}

/// Where a video shown outside its page comes from: the line Darni writes
/// beside the picture, in the floating panel and in the sidebar card
/// (security PRE-video-leave-modes-tab-118.md §3, §4). It is made from the
/// page's committed address and the tab's own place, never from anything the
/// page says about itself (its title, its media session).
public struct VideoSourceLabel: Equatable, Sendable {
    /// The session the tab belongs to, when it is not simply the profile's own.
    public enum Context: Equatable, Sendable {
        case privateWindow
        /// A container, by its space's name, as its tabs' menus name it.
        case container(String)
    }

    /// The page's host ("youtube.com", "http://old.example", "localhost:8080"), or what the page is when it has none.
    public let site: String
    public let context: Context?

    public init(url: URL?, context: Context? = nil) {
        site = Self.site(of: url)
        self.context = context
    }

    /// One line: the session first, when there is one to name.
    public var text: String {
        switch context {
        case nil: site
        case .privateWindow?: "Private · \(site)"
        case .container(let name)?: "\(name) · \(site)"
        }
    }

    /// The origin of `url` as engines serialize it, for "is this still the
    /// same site": scheme, host and port for a web page, the scheme alone for
    /// the rest (a file, about:blank, a data: page have no site to keep).
    public static func origin(of url: URL?) -> String {
        guard let url, let scheme = url.scheme?.lowercased() else { return "" }
        // A web page's origin as everything else in Darni writes it (`PageOrigin.of`).
        return PageOrigin.of(url) ?? scheme + ":"
    }

    static func site(of url: URL?) -> String {
        guard let url, let scheme = url.scheme?.lowercased() else { return "No address" }
        switch scheme {
        case "http", "https":
            guard let host = PageOrigin.promptHost(origin(of: url)) else { return "No address" }
            return PageOrigin.shortenedHost(host)
        case "file": return "A file on this Mac"
        default: return "A page without a site"
        }
    }
}
