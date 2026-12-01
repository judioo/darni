import Foundation

/// What Darni does with a playing video when its tab leaves the screen
/// (Settings › Advanced, "When you leave a playing video"), and where one
/// video shows now (the media strip's menu moves it between the same places).
/// The setting decides only what happens on leaving the tab.
public enum VideoLeaveMode: String, CaseIterable, Codable, Sendable {
    /// A floating Picture in Picture window.
    case pictureInPicture
    /// The video plays in the sidebar above its media strip.
    case sidebar
    /// No video: the sidebar's media strip with play, pause, skip and mute.
    case controlsOnly

    public static let defaultsKey = "ReArcVideoLeaveMode"
    /// The two switches this choice replaced; read once, to migrate, and never written again.
    public static let legacyAutomaticPictureInPictureKey = "ReArcAutomaticPictureInPicture"
    public static let legacySidebarVideoKey = "ReArcSidebarVideo"
    public static let defaultValue: VideoLeaveMode = .pictureInPicture
    public static let settingLabel = "When you leave a playing video"

    public var title: String {
        switch self {
        case .pictureInPicture: "Picture in Picture"
        case .sidebar: "In the sidebar"
        case .controlsOnly: "Controls only"
        }
    }

    /// The media strip's command that moves one video here.
    public var moveTitle: String {
        switch self {
        case .pictureInPicture: "Pop Out"
        case .sidebar: "Show in Sidebar"
        case .controlsOnly: "Hide Video"
        }
    }

    /// Leaving the tab puts its video somewhere (a window or the sidebar).
    public var showsVideo: Bool { self != .controlsOnly }

    /// The mode in effect: a sidebar video needs an engine that can show it
    /// there, and uses Picture in Picture until one does. The stored choice
    /// stays, so the sidebar takes over once it can.
    public func effective(sidebarVideoAvailable: Bool) -> VideoLeaveMode {
        self == .sidebar && !sidebarVideoAvailable ? .pictureInPicture : self
    }

    // MARK: Settings

    public struct Option: Equatable, Sendable {
        public let mode: VideoLeaveMode
        public let title: String
        public let isEnabled: Bool
    }

    /// The pop-up's choices. Without sidebar video that one stays in the list, off, and says why.
    public static func options(sidebarVideoAvailable: Bool) -> [Option] {
        allCases.map { mode in
            let off = mode == .sidebar && !sidebarVideoAvailable
            return Option(mode: mode, title: off ? "\(mode.title) (not available yet)" : mode.title, isEnabled: !off)
        }
    }

    /// The note under the setting's label: what the mode in effect does, and
    /// why it is not the stored one when the sidebar cannot show video.
    public func settingDetail(sidebarVideoAvailable: Bool) -> String {
        switch effective(sidebarVideoAvailable: sidebarVideoAvailable) {
        case .pictureInPicture where self == .sidebar:
            "Darni can’t show video in the sidebar yet, so the video moves to a floating window."
        case .pictureInPicture:
            "The video moves to a floating window."
        case .sidebar:
            "The video plays in the sidebar, above its controls."
        case .controlsOnly:
            "No video. Play, pause, skip and mute stay in the sidebar."
        }
    }

    // MARK: Stored choice and migration

    /// The stored choice. A stored value this build cannot read (another
    /// build's choice, a number, anything broken) is the default: never a
    /// crash, and never the old switches again. While nothing at all is
    /// stored, what the old switches say. Writes nothing: `migrate` stores
    /// the choice once the engine's abilities are known.
    public static func load(from defaults: UserDefaults) -> VideoLeaveMode {
        guard isStored(in: defaults) else { return legacy(in: defaults, sidebarVideoAvailable: false) }
        return stored(in: defaults) ?? defaultValue
    }

    /// The stored choice when it is one this build knows.
    public static func stored(in defaults: UserDefaults) -> VideoLeaveMode? {
        (defaults.object(forKey: defaultsKey) as? String).flatMap(VideoLeaveMode.init(rawValue:))
    }

    /// Something is stored under the key, readable or not: the migration's
    /// marker. The old switches are never consulted again once it is there.
    public static func isStored(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) != nil
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    /// One time, from the two old switches: stores the choice they stood for
    /// and returns it; nil when anything is stored under the key already, so
    /// a choice made since (or one only a newer build can read) is never
    /// written over. The old keys stay as they were (an older build still
    /// reads them).
    @discardableResult
    public static func migrate(in defaults: UserDefaults, sidebarVideoAvailable: Bool) -> VideoLeaveMode? {
        guard !isStored(in: defaults) else { return nil }
        let mode = legacy(in: defaults, sidebarVideoAvailable: sidebarVideoAvailable)
        mode.save(to: defaults)
        return mode
    }

    static func legacy(in defaults: UserDefaults, sidebarVideoAvailable: Bool) -> VideoLeaveMode {
        migrated(automaticPictureInPicture: defaults.object(forKey: legacyAutomaticPictureInPictureKey) as? Bool,
                 embedsVideoInSidebar: defaults.object(forKey: legacySidebarVideoKey) as? Bool,
                 sidebarVideoAvailable: sidebarVideoAvailable)
    }

    /// "Play video in the sidebar" on, with an engine that shows it: the
    /// sidebar. Otherwise the Picture in Picture switch decides: on (its
    /// default) is Picture in Picture, off is the controls alone.
    public static func migrated(automaticPictureInPicture: Bool?, embedsVideoInSidebar: Bool?,
                                sidebarVideoAvailable: Bool) -> VideoLeaveMode {
        if embedsVideoInSidebar == true, sidebarVideoAvailable { return .sidebar }
        return automaticPictureInPicture ?? true ? .pictureInPicture : .controlsOnly
    }

    // MARK: One video

    /// Where a tab's video shows now: its live placement, else the engine's
    /// own Picture in Picture window, else nowhere (the strip alone).
    public static func current(isPictureInPicture: Bool, placement: LiveVideoPlacement?) -> VideoLeaveMode {
        switch placement {
        case .sidebar?: .sidebar
        case .panel?: .pictureInPicture
        case .minimized?: .controlsOnly
        case nil: isPictureInPicture ? .pictureInPicture : .controlsOnly
        }
    }

    /// The places the strip offers to move a video to: each other place it
    /// can go. A tab with no video Picture in Picture can take (sound alone)
    /// gets none.
    public static func moves(from current: VideoLeaveMode, canShowVideo: Bool, sidebarVideoAvailable: Bool) -> [VideoLeaveMode] {
        allCases.filter { place in
            guard place != current else { return false }
            switch place {
            case .pictureInPicture: return canShowVideo
            case .sidebar: return canShowVideo && sidebarVideoAvailable
            case .controlsOnly: return true
            }
        }
    }
}
