import Foundation

/// How long a loaded tab may sit unseen before the shell unloads it
/// (Chromium: a preserving `ReArcTabDiscard`, ABI 1.25; WebKit: its engine is
/// dropped). The tab stays in the sidebar and reloads when it is shown.
public enum TabUnloadThreshold: String, CaseIterable, Codable, Sendable {
    case never
    case thirtyMinutes
    case oneHour
    case fourHours
    case twelveHours

    public static let defaultsKey = "ReArcTabUnloadThreshold"
    public static let `default`: TabUnloadThreshold = .fourHours

    public var interval: TimeInterval? {
        switch self {
        case .never: return nil
        case .thirtyMinutes: return 30 * 60
        case .oneHour: return 60 * 60
        case .fourHours: return 4 * 60 * 60
        case .twelveHours: return 12 * 60 * 60
        }
    }

    public var title: String {
        switch self {
        case .never: return "Never"
        case .thirtyMinutes: return "After 30 Minutes"
        case .oneHour: return "After 1 Hour"
        case .fourHours: return "After 4 Hours"
        case .twelveHours: return "After 12 Hours"
        }
    }

    public static func load(from defaults: UserDefaults) -> TabUnloadThreshold {
        defaults.string(forKey: defaultsKey).flatMap(TabUnloadThreshold.init(rawValue:)) ?? .default
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// How long a loaded tab may sit unseen before its page is frozen: the step
/// before the unload. A frozen page stays in memory and runs nothing (no
/// timers, no scripts), and goes on at once when the tab is shown, with no
/// reload (Chromium `ReArcTabFreeze`, ABI 1.71). An engine that cannot freeze
/// (WebKit, an older Chromium) leaves the page running until the unload.
public enum TabFreezeThreshold: String, CaseIterable, Codable, Sendable {
    case never
    case fifteenMinutes
    case thirtyMinutes
    case oneHour

    public static let defaultsKey = "ReArcTabFreezeThreshold"
    public static let `default`: TabFreezeThreshold = .thirtyMinutes

    public var interval: TimeInterval? {
        switch self {
        case .never: return nil
        case .fifteenMinutes: return 15 * 60
        case .thirtyMinutes: return 30 * 60
        case .oneHour: return 60 * 60
        }
    }

    public var title: String {
        switch self {
        case .never: return "Never"
        case .fifteenMinutes: return "After 15 Minutes"
        case .thirtyMinutes: return "After 30 Minutes"
        case .oneHour: return "After 1 Hour"
        }
    }

    public static func load(from defaults: UserDefaults) -> TabFreezeThreshold {
        defaults.string(forKey: defaultsKey).flatMap(TabFreezeThreshold.init(rawValue:)) ?? .default
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// One tab with a live engine, as the freeze and unload checks see it.
public struct TabUnloadCandidate: Equatable, Sendable {
    public var tabID: Tab.ID
    /// Last time the tab was shown (selected, or a pane of the shown split).
    public var lastActive: Date
    /// On screen in some window now.
    public var isVisible: Bool
    /// Playing sound, or capturing: unloading would cut it off.
    public var isAudible: Bool
    /// Already unloaded (discarded) or loading.
    public var isUnloaded: Bool
    /// A dialog or prompt is waiting on the page: a question of the page's, a
    /// permission, a passkey or security key request, a sharing sheet.
    public var hasPendingPrompt: Bool
    /// The page uses the camera or the microphone, is in a call, or shares a
    /// tab, a window or the screen.
    public var isCapturing: Bool
    /// Another page shares this tab: its picture must keep moving.
    public var isShared: Bool
    /// A download the page started is still running.
    public var hasDownload: Bool
    /// The page is in Peek or a Little Darni window, not a tab of the sidebar.
    public var isTransient: Bool
    /// The engine already holds a request to freeze the page.
    public var isFrozen: Bool
    /// The page answered the automatic unload with "Leave site?": it has
    /// something unsaved. It may sleep; it is not unloaded until it has been
    /// shown again.
    public var askedToStay: Bool
    /// When the window that showed the tab last closed, if it did and no
    /// window has shown the tab since: the unload then waits
    /// `TabUnloadPolicy.closedWindowWait` from the close and not the whole
    /// threshold from when the tab was last shown.
    public var windowClosedAt: Date?
    /// The person keeps this tab (Keep from Auto-Archive,
    /// `SidebarStore.isKeptFromAutoArchive`): it may sleep, and it is never
    /// unloaded by itself, at the threshold or for a closed window
    /// (`windowClosedAt` is not read for it). Their own Unload still applies.
    public var isKeptFromAutoArchive: Bool
    /// The page uses a USB, HID, serial or Bluetooth device now (the engine's
    /// site permissions, `SiteAccess.usesDevice`). Chromium never freezes such
    /// a page, and an unload would cut the device off: it is kept awake.
    public var isUsingDevice: Bool
    /// The page's site may show notifications (`SiteAccess.allowsNotifications`)
    /// and this is that site's tab shown last: Chromium never freezes such a
    /// page, and an unloaded page can't notify, so it is kept awake, by the
    /// clock and under memory pressure. The shell sets it for every tab of
    /// the site, and `TabUnloadPolicy.keepingNotificationsOnTheLastShown`
    /// keeps it on one (orchestrator's decision of 2026-12-21: one tab per
    /// site, so six Gmail tabs don't all stay in memory).
    public var allowsNotifications: Bool
    /// The notifying site, as the site permissions key it (profile and
    /// origin, `SiteAccess.notificationSite(profile:)`); nil when the site
    /// may not notify or the engine doesn't say.
    public var notificationSite: String?
    /// When an installed extension last attached chrome.debugger to the tab
    /// (`BrowserViewModel.tabExtensionUse`); nil when none has this session.
    /// Read only by the idle checks (`idleSince`): never `lastActive`, the
    /// "shown last" order, auto-archive, or the ten a pressure pass keeps.
    public var lastExtensionUse: Date?

    public init(tabID: Tab.ID, lastActive: Date, isVisible: Bool = false, isAudible: Bool = false,
                isUnloaded: Bool = false, hasPendingPrompt: Bool = false, isCapturing: Bool = false,
                isShared: Bool = false, hasDownload: Bool = false, isTransient: Bool = false, isFrozen: Bool = false,
                askedToStay: Bool = false, windowClosedAt: Date? = nil, isKeptFromAutoArchive: Bool = false,
                isUsingDevice: Bool = false, allowsNotifications: Bool = false, notificationSite: String? = nil,
                lastExtensionUse: Date? = nil) {
        self.lastExtensionUse = lastExtensionUse
        self.tabID = tabID
        self.lastActive = lastActive
        self.isVisible = isVisible
        self.isAudible = isAudible
        self.isUnloaded = isUnloaded
        self.hasPendingPrompt = hasPendingPrompt
        self.isCapturing = isCapturing
        self.isShared = isShared
        self.hasDownload = hasDownload
        self.isTransient = isTransient
        self.isFrozen = isFrozen
        self.askedToStay = askedToStay
        self.windowClosedAt = windowClosedAt
        self.isKeptFromAutoArchive = isKeptFromAutoArchive
        self.isUsingDevice = isUsingDevice
        self.allowsNotifications = allowsNotifications
        self.notificationSite = notificationSite
    }

    /// Where the idle checks count from: the later of when the tab was last
    /// shown and when an extension last used it.
    public var idleSince: Date { idleSince(from: lastActive) }

    /// The later of `start` and when an extension last used the tab: the one
    /// reader of `lastExtensionUse`.
    public func idleSince(from start: Date) -> Date {
        guard let used = lastExtensionUse, used > start else { return start }
        return used
    }

    /// An extension used the tab after the person last looked at it.
    public var isUsedByExtensionSinceShown: Bool { idleSince > lastActive }

    /// In use: neither frozen nor unloaded, however long ago it was shown.
    public var isInUse: Bool {
        hold != nil
    }

    /// Why the checks leave this tab alone, however long ago it was shown;
    /// nil when they don't. `isInUse` is this not being nil. Sleep Tab's and
    /// the selection menu's refusals read it, each in its own words.
    public var hold: TabSleepHold? {
        if isVisible { return .onScreen }
        if let reason = keptAwakeReason { return .keptAwake(reason) }
        if isTransient { return .transient }
        return nil
    }

    /// Why the automatic unload leaves this tab loaded though it may sleep;
    /// nil when it doesn't. Not a hold on freezing: the page may still be
    /// frozen, and the person's own Unload still applies. The Task Manager's
    /// State column and the inspector tell it (`TaskManagerTabSleep.unloadHold`).
    public var unloadHold: TabUnloadHold? {
        if askedToStay { return .unsavedChanges }
        if isKeptFromAutoArchive { return .keptFromAutoArchive }
        return nil
    }

    /// Why a hidden tab of the sidebar is never frozen or unloaded, as the
    /// Task Manager's State column tells it: the first that holds. A device
    /// in use and a site allowed to notify are Chromium's own reasons not to
    /// freeze a page (ABI 1.71's list); since 2026-12-21 the unload keeps
    /// them too, by the clock and under memory pressure. A call with camera
    /// and microphone off is `isCapturing` while the page reports either
    /// (`MediaCaptureState.isInCall`).
    public var keptAwakeReason: TabKeptAwakeReason? {
        if isAudible { return .playingSound }
        if isCapturing { return .capturing }
        if isShared { return .shared }
        if isUsingDevice { return .usingDevice }
        if hasDownload { return .downloading }
        if hasPendingPrompt { return .waitingForAnswer }
        if allowsNotifications { return .notifications }
        return nil
    }
}

/// Why tab sleep leaves a tab alone (`TabUnloadCandidate.hold`).
public enum TabSleepHold: Equatable, Sendable {
    case onScreen
    case keptAwake(TabKeptAwakeReason)
    /// A Peek's or a Little Darni window's page, not a tab of the sidebar.
    case transient
}

/// Why the automatic unload leaves a tab in memory that may still sleep
/// (`TabUnloadCandidate.unloadHold`), the first that holds.
public enum TabUnloadHold: Equatable, Sendable {
    /// The page answered the automatic unload with "Leave site?": it has
    /// something unsaved. It unloads after it has been shown again.
    case unsavedChanges
    /// The person keeps the tab (Keep from Auto-Archive).
    case keptFromAutoArchive

    /// After the state in the Task Manager's State column ("Sleeping: unsaved changes").
    public var title: String {
        switch self {
        case .unsavedChanges: return "unsaved changes"
        case .keptFromAutoArchive: return "kept"
        }
    }

    /// Why the tab is still in memory, after the state's own tooltip.
    public var explanation: String {
        switch self {
        case .unsavedChanges:
            return "Kept in memory: the page has something unsaved. It unloads after you've shown it again."
        case .keptFromAutoArchive:
            return "Kept in memory: you chose Keep from Auto-Archive for this tab, so it isn't unloaded by itself."
        }
    }
}

/// What keeps a hidden tab awake (`TabUnloadCandidate.keptAwakeReason`).
public enum TabKeptAwakeReason: Equatable, Sendable {
    case playingSound, capturing, shared, usingDevice, downloading, waitingForAnswer, notifications
}

public enum TabUnloadPolicy {
    /// How long after its window closed a tab is unloaded, when no other
    /// window shows it (`TabUnloadCandidate.windowClosedAt`).
    public static let closedWindowWait: TimeInterval = 10 * 60

    /// Tabs to unload now, least recently shown first: loaded, not in use,
    /// and unseen for the threshold, or left by a window that closed
    /// `closedWindowWait` ago. Whether the page froze, is still falling
    /// asleep (asked to freeze, and running) or was never asked makes no
    /// difference: only the unload gives its memory back. Never unloads
    /// nothing, a closed window's tabs neither. A tab with an `unloadHold` (a
    /// page that asked to stay, a tab the person keeps) is left, whatever its
    /// `windowClosedAt`.
    public static func tabsToUnload(_ candidates: [TabUnloadCandidate], threshold: TabUnloadThreshold, now: Date,
                                    closedWindowWait: TimeInterval = TabUnloadPolicy.closedWindowWait) -> [Tab.ID] {
        guard let interval = threshold.interval else { return [] }
        return candidates
            .filter { !$0.isUnloaded && !$0.isInUse && $0.unloadHold == nil }
            .filter { candidate in
                if now.timeIntervalSince(candidate.idleSince) >= interval { return true }
                guard let closed = candidate.windowClosedAt else { return false }
                // An extension's use since the close restarts this wait too.
                return now.timeIntervalSince(candidate.idleSince(from: closed)) >= closedWindowWait
            }
            .sorted { $0.lastActive < $1.lastActive }
            .map(\.tabID)
    }

    /// Tabs to freeze now, least recently shown first: loaded, not in use,
    /// not frozen already, and unseen for the threshold.
    public static func tabsToFreeze(_ candidates: [TabUnloadCandidate], threshold: TabFreezeThreshold, now: Date) -> [Tab.ID] {
        due(candidates.filter { !$0.isUnloaded && !$0.isFrozen }, after: threshold.interval, now: now)
    }

    /// Frozen tabs that must run again now: in use, or no longer due (the
    /// threshold was raised or turned off). A tab the engine thawed itself
    /// (shown, shared, playing) is not frozen and is not listed.
    public static func tabsToThaw(_ candidates: [TabUnloadCandidate], threshold: TabFreezeThreshold, now: Date) -> [Tab.ID] {
        candidates
            .filter(\.isFrozen)
            .filter { candidate in
                guard let interval = threshold.interval, !candidate.isInUse else { return true }
                return now.timeIntervalSince(candidate.idleSince) < interval
            }
            .sorted { $0.lastActive < $1.lastActive }
            .map(\.tabID)
    }

    private static func due(_ candidates: [TabUnloadCandidate], after interval: TimeInterval?, now: Date) -> [Tab.ID] {
        guard let interval else { return [] }
        return candidates
            .filter { !$0.isInUse && now.timeIntervalSince($0.idleSince) >= interval }
            .sorted { $0.lastActive < $1.lastActive }
            .map(\.tabID)
    }
}
