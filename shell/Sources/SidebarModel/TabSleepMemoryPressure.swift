import Dispatch
import Foundation

/// How low macOS says memory is: the levels of its memory pressure source
/// (`DispatchSource.makeMemoryPressureSource`). Tab sleep goes further at
/// each level (`TabUnloadPolicy.pressureLimits`).
public enum MemoryPressureLevel: Int, Comparable, CaseIterable, Sendable {
    case normal, warning, critical

    /// The worst level an event names.
    public init(_ event: DispatchSource.MemoryPressureEvent) {
        if event.contains(.critical) {
            self = .critical
        } else if event.contains(.warning) {
            self = .warning
        } else {
            self = .normal
        }
    }

    public static func < (lhs: MemoryPressureLevel, rhs: MemoryPressureLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    /// As tab sleep's file log says it.
    public var title: String {
        switch self {
        case .normal: return "normal"
        case .warning: return "warning"
        case .critical: return "critical"
        }
    }
}

/// How far one memory pressure pass goes at a level.
public struct MemoryPressureLimits: Equatable, Sendable {
    /// Unloads in one pass, all steps together. The pass ends there; the
    /// five-minute check starts another while memory stays low.
    public var unloadsPerPass: Int
    /// Unloads at each step (`TabUnloadPolicy.pressureStepInterval` apart),
    /// so a pass stops soon after macOS says pressure eased.
    public var unloadsPerStep: Int
    /// A tab hidden for less than this is left alone, even past the ten.
    public var minimumUnseen: TimeInterval

    public init(unloadsPerPass: Int, unloadsPerStep: Int, minimumUnseen: TimeInterval) {
        self.unloadsPerPass = unloadsPerPass
        self.unloadsPerStep = unloadsPerStep
        self.minimumUnseen = minimumUnseen
    }
}

/// One step of a memory pressure pass: the tabs to ask to freeze and the
/// tabs to unload, least recently shown first.
public struct TabPressurePlan: Equatable, Sendable {
    public var freeze: [Tab.ID]
    public var unload: [Tab.ID]

    public init(freeze: [Tab.ID] = [], unload: [Tab.ID] = []) {
        self.freeze = freeze
        self.unload = unload
    }

    public var isEmpty: Bool { freeze.isEmpty && unload.isEmpty }
}

/// Why a memory pressure pass ended, as the log says it.
public enum MemoryPressurePassEnd: Equatable, Sendable {
    /// macOS said memory is normal again.
    case eased
    /// The level's `unloadsPerPass`.
    case limitReached
    /// No tab is left that a pass may freeze or unload.
    case nothingLeft

    var phrase: String {
        switch self {
        case .eased: return "pressure eased"
        case .limitReached: return "its limit reached"
        case .nothingLeft: return "nothing left to put to sleep"
        }
    }
}

extension TabUnloadPolicy {
    /// The tabs shown last that a memory pressure pass always leaves loaded
    /// (on-screen tabs count among them): the ones the person is working
    /// between. Ten is the rival design's number, and about what a Mac with
    /// 8 GB holds without strain (a busy page takes 100 to 300 MB).
    public static let pressureKeepRecent = 10

    /// Seconds between a pass's steps: long enough for the engine to give a
    /// discarded page's memory back and macOS to say whether pressure eased.
    public static let pressureStepInterval: TimeInterval = 2

    /// How far a pass goes at `level`; nil at normal.
    ///
    /// Warning: two tabs per step, six per pass, none hidden under five
    /// minutes (Chromium's own wait before it freezes a page it has shown).
    /// Macs often sit at a warning for a while because of another app; six
    /// tabs give back about 0.5 to 2 GB and leave the rest to the next
    /// five-minute check. Critical goes further: five per step, twenty per
    /// pass, any tab hidden for a minute.
    public static func pressureLimits(_ level: MemoryPressureLevel) -> MemoryPressureLimits? {
        switch level {
        case .normal: return nil
        case .warning: return MemoryPressureLimits(unloadsPerPass: 6, unloadsPerStep: 2, minimumUnseen: 5 * 60)
        case .critical: return MemoryPressureLimits(unloadsPerPass: 20, unloadsPerStep: 5, minimumUnseen: 60)
        }
    }

    /// One step of a memory pressure pass. The loaded tabs of the sidebar
    /// past the `keepRecent` shown last (by the person: an extension's use
    /// never makes a tab one of them), hidden and unused for the level's
    /// minimum (`idleSince`: an extension's attach restarts it), not
    /// in use (every hold of the clock's checks applies, Chromium's reasons
    /// not to freeze among them): up to `unloadsLeft` of them, least recently
    /// shown first, are unloaded, unless they have an `unloadHold`; the
    /// others are asked to freeze, unless they already were. The person's
    /// Never stops each: Unload Never, no unload; Freeze Never, no freeze.
    public static func pressurePlan(_ candidates: [TabUnloadCandidate], level: MemoryPressureLevel,
                                    freeze: TabFreezeThreshold, unload: TabUnloadThreshold, now: Date,
                                    unloadsLeft: Int, keepRecent: Int = pressureKeepRecent) -> TabPressurePlan {
        guard let limits = pressureLimits(level) else { return TabPressurePlan() }
        let loaded = candidates.filter { !$0.isUnloaded && !$0.isTransient }
        let recent = Set(loaded.sorted { $0.isShownLater(than: $1) }.prefix(max(0, keepRecent)).map(\.tabID))
        let eligible = loaded
            .filter { !recent.contains($0.tabID) && !$0.isInUse && now.timeIntervalSince($0.idleSince) >= limits.minimumUnseen }
            .sorted { $0.lastActive < $1.lastActive }
        var plan = TabPressurePlan()
        if unload.interval != nil, unloadsLeft > 0 {
            plan.unload = Array(eligible.filter { $0.unloadHold == nil }.prefix(unloadsLeft).map(\.tabID))
        }
        if freeze.interval != nil {
            let unloading = Set(plan.unload)
            plan.freeze = eligible.filter { !$0.isFrozen && !unloading.contains($0.tabID) }.map(\.tabID)
        }
        return plan
    }
}

extension TabUnloadPolicy {
    /// The notifications hold on one tab per notifying site: the loaded tab
    /// of the sidebar shown last (a tab on screen counts as shown now; ties
    /// go to the same tab every time). Every other tab of the site loses it
    /// and sleeps as usual, with no state of its own. A tab with no
    /// `notificationSite` is left as it is. The same tabs, in the same order.
    public static func keepingNotificationsOnTheLastShown(_ candidates: [TabUnloadCandidate]) -> [TabUnloadCandidate] {
        var keeper: [String: TabUnloadCandidate] = [:]
        for candidate in candidates where candidate.allowsNotifications && !candidate.isUnloaded && !candidate.isTransient {
            guard let site = candidate.notificationSite else { continue }
            if let best = keeper[site], !candidate.isShownLater(than: best) { continue }
            keeper[site] = candidate
        }
        return candidates.map { candidate in
            guard candidate.allowsNotifications, let site = candidate.notificationSite else { return candidate }
            var resolved = candidate
            resolved.allowsNotifications = keeper[site]?.tabID == candidate.tabID
            return resolved
        }
    }
}

extension TabUnloadCandidate {
    /// Tab sleep's one "shown last" order, for the ten a pressure pass keeps
    /// (`TabUnloadPolicy.pressurePlan`) and a notifying site's kept tab
    /// (`keepingNotificationsOnTheLastShown`): a tab on screen counts as shown
    /// now, then the later `lastActive`, and at equal times the smaller tab
    /// id, so the same tabs win whatever order they come in. A strict order:
    /// of two different tabs exactly one is shown later.
    public func isShownLater(than other: TabUnloadCandidate) -> Bool {
        if isVisible != other.isVisible { return isVisible }
        if lastActive != other.lastActive { return lastActive > other.lastActive }
        return tabID.uuidString < other.tabID.uuidString
    }
}

extension SiteAccess {
    /// The site whose notifications hold `TabUnloadPolicy.keepingNotificationsOnTheLastShown`
    /// shares among its tabs: the profile and the origin, as Chromium keeps a
    /// site's permission (per profile). nil when the site may not notify.
    public func notificationSite(profile: String) -> String? {
        allowsNotifications ? "\(profile)|\(origin)" : nil
    }

    /// The `in_use` names of the devices Chromium won't freeze a page for.
    public static let deviceNames: Set<String> = ["usb", "hid", "serial", "bluetooth"]

    /// The page uses a USB, HID, serial or Bluetooth device now: one of
    /// Chromium's reasons not to freeze it (ABI 1.71). A device granted but
    /// not in use is not.
    public var usesDevice: Bool { !inUse.isDisjoint(with: Self.deviceNames) }

    /// The site may show notifications (its "notifications" content setting
    /// is allow): one of Chromium's reasons not to freeze a page.
    public var allowsNotifications: Bool {
        permissions.contains { $0.type == "notifications" && $0.setting == .allow }
    }
}
