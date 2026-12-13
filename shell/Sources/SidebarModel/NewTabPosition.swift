import Foundation

/// Settings › General › New tabs open: where a new tab's row goes in the sidebar (owner,
/// 2026-12-13). Kept per Mac, for every profile, and not synced: each device reads its own.
///
/// It is asked for every tab that opens as a new tab: ⌘T and "+ New Tab" (the command bar's new
/// tab), a link opened in a new tab (⌘-click, middle click, the page menu), a tab a page opens
/// by itself (`window.open`, `target=_blank`), a link from another app.
public enum NewTabPosition: String, CaseIterable, Sendable {
    /// The top of Today, under "+ New Tab": Arc's place, and Darni's before the setting.
    case top
    /// The row under the current tab, in Today or (the person's own new tab only) the tab group
    /// that tab is in. From a tab of the Pinned section (a pinned tab, a folder's) the top of
    /// Today: nothing is pinned by itself.
    case belowCurrent
    /// The row over the current tab, as `belowCurrent`.
    case aboveCurrent
    /// After the space's last unpinned tab, so the oldest tab is the top one, as in a tab strip.
    case bottom

    public static let defaultsKey = "rearc.newTabPosition"
    public static let settingLabel = "New tabs open"
    public static let settingDetail = "Next to a tab in a tab group, a tab you open with ⌘T joins the group and a link’s tab goes beside it. "
        + "From a pinned tab or a folder, new tabs open at the top. "
        + "At the bottom, “+ New Tab” moves under the last tab."

    public var title: String {
        switch self {
        case .top: return "At the top"
        case .belowCurrent: return "Below the current tab"
        case .aboveCurrent: return "Above the current tab"
        case .bottom: return "At the bottom"
        }
    }

    /// The sidebar's "+ New Tab" row sits under the last Today row, so a new tab appears right
    /// above it; otherwise it heads Today, as in Arc.
    public var showsNewTabRowLast: Bool { self == .bottom }

    /// A choice that is not one of these (a newer build's, a hand-edited value) reads as the default.
    public static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .top
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    /// Where a new tab goes in a list with no sections that keeps "New Tab" under its last row
    /// (a private window's tabs): its index among `count` rows, `current` being the index of the
    /// tab on show. That list's end is where its new tabs went before the setting, so `top`,
    /// the default, leaves them there; with no current tab, `belowCurrent` and `aboveCurrent` do too.
    public func index(inFlatListOf count: Int, current: Int?) -> Int {
        let current = current.flatMap { (0 ..< count).contains($0) ? $0 : nil }
        switch self {
        case .top, .bottom: return count
        case .belowCurrent: return current.map { $0 + 1 } ?? count
        case .aboveCurrent: return current ?? count
        }
    }
}
