import Foundation

/// What Settings drives: the toggle, "Sync now" and the status it shows.
@MainActor
public protocol SyncControlling: AnyObject {
    var details: SyncStatusDetails { get }
    var isUserEnabled: Bool { get }
    var onDetailsChange: ((SyncStatusDetails) -> Void)? { get set }
    func attach(host: SidebarSyncHost)
    /// Off, or on when iCloud holds no sidebar (`detectCloudSidebar` said so).
    func setUserEnabled(_ enabled: Bool)
    /// Profiles the person put in iCloud: they go up at the next join
    /// (`SidebarSyncCoordinator.putInICloud`).
    func putInICloud(_ profiles: Set<Profile.ID>)
    func syncNow()
    /// A read-only look at iCloud (Settings, and before turning sync on).
    func detectCloudSidebar(progress: @escaping @MainActor (CloudLookProgress) -> Void) async -> CloudSidebarDetection
    /// Uses, replaces or merges with what `detectCloudSidebar` found; sync is on afterwards.
    func apply(_ choice: CloudSidebarChoice, from found: CloudSidebarFound)
    /// Deletes ReArc's sidebar from iCloud; sync is off afterwards.
    func deleteCloudSidebar() async throws
    /// Deletes one profile from iCloud (`SidebarSyncCoordinator.deleteCloudProfile`).
    func deleteCloudProfile(_ confirmed: CloudProfileDeletion, in found: CloudSidebarFound,
                            backup: ([SyncWireRecord]) throws -> URL, deleteLocally: (() -> Void)?) async -> CloudProfileDeletionResult
    /// Reads everything in iCloud for a copy kept on this Mac, changing nothing
    /// (`SidebarSyncCoordinator.readCloudSidebarCopy`).
    func readCloudSidebarCopy(progress: @escaping @MainActor (CloudLookProgress) -> Void) async -> CloudSidebarCopyRead
    /// Sync off, on both platforms: this device's open tabs deleted with a last cycle, then off
    /// (`SidebarSyncCoordinator.finalPushThenOff`), after any cycle in flight. True when the
    /// deletion reached iCloud; false: say `SyncCloudText.openTabsStay`.
    func finalPushThenOff(timeout: TimeInterval) async -> Bool
}

/// Runs `SidebarSyncCoordinator` cycles: soon after local edits (debounced),
/// on a poll interval, on demand, and again with backoff after transient
/// failures. One cycle at a time; a request during a cycle runs once after it.
public final class SidebarSyncScheduler: SyncEngine, SyncControlling, @unchecked Sendable {
    public static let editDebounce: TimeInterval = 3
    public static let pollInterval: TimeInterval = 300
    public static let maxBackoff: TimeInterval = 900

    public let coordinator: SidebarSyncCoordinator
    public private(set) var status: SyncEngineStatus
    public var onStatusChange: (@Sendable (SyncEngineStatus) -> Void)?
    public var onDetailsChange: ((SyncStatusDetails) -> Void)?

    private var running = false
    private var rerun = false
    private var started = false
    private var scheduled: Task<Void, Never>?
    private var poll: Task<Void, Never>?
    private var failures = 0
    /// Test hook: replaces sleeping (delays are recorded, cycles run at once).
    var sleeper: (TimeInterval) async -> Void = { seconds in
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    @MainActor
    public init(coordinator: SidebarSyncCoordinator) {
        self.coordinator = coordinator
        self.status = coordinator.details.engineStatus
        coordinator.onDetailsChange = { [weak self] details in
            self?.publish(details)
        }
    }

    @MainActor public var details: SyncStatusDetails { coordinator.details }
    @MainActor public var isUserEnabled: Bool { coordinator.isEnabled }

    @MainActor
    public func attach(host: SidebarSyncHost) {
        coordinator.host = host
    }

    @MainActor
    public func setUserEnabled(_ enabled: Bool) {
        coordinator.setEnabled(enabled)
        resumeOrPause()
    }

    @MainActor
    public func putInICloud(_ profiles: Set<Profile.ID>) {
        coordinator.putInICloud(profiles)
    }

    @MainActor
    public func detectCloudSidebar(progress: @escaping @MainActor (CloudLookProgress) -> Void) async -> CloudSidebarDetection {
        await coordinator.detectCloudSidebar(progress: progress)
    }

    @MainActor
    public func apply(_ choice: CloudSidebarChoice, from found: CloudSidebarFound) {
        coordinator.apply(choice, from: found)
        resumeOrPause()
    }

    @MainActor
    public func deleteCloudSidebar() async throws {
        try await coordinator.deleteCloudSidebar()
        resumeOrPause()
    }

    /// With sync on its cycles run here, never beside another cycle.
    @MainActor
    public func deleteCloudProfile(_ confirmed: CloudProfileDeletion, in found: CloudSidebarFound,
                                   backup: ([SyncWireRecord]) throws -> URL, deleteLocally: (() -> Void)?) async -> CloudProfileDeletionResult {
        await betweenCycles { await coordinator.deleteCloudProfile(confirmed, in: found, backup: backup, deleteLocally: deleteLocally) }
    }

    /// Between cycles, so the copy is never of a zone this Mac is half way through writing.
    @MainActor
    public func readCloudSidebarCopy(progress: @escaping @MainActor (CloudLookProgress) -> Void) async -> CloudSidebarCopyRead {
        await betweenCycles { await coordinator.readCloudSidebarCopy(progress: progress) }
    }

    /// Runs `work` once the cycle under way has ended, and holds the next one until it is
    /// done: a cycle asked for meanwhile runs right after.
    @MainActor
    private func betweenCycles<Result>(_ work: () async -> Result) async -> Result {
        while running { try? await Task.sleep(nanoseconds: 50_000_000) }
        running = true
        defer {
            running = false
            if rerun { schedule(after: 0) }
        }
        return await work()
    }

    /// Sync off: waits for a cycle in flight, as `deleteCloudProfile` does, then runs the
    /// coordinator's final push in its place, so its last cycle never runs beside another. The
    /// whole of it, the wait included, takes at most about `timeout`: a cycle in flight that
    /// outlasts it isn't joined, and sync turns off with this device's deletions left queued.
    @MainActor
    @discardableResult
    public func finalPushThenOff(timeout: TimeInterval = SidebarSyncCoordinator.finalPushTimeout) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while running, Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        if running {
            // The cycle in flight is still going: no last cycle beside it.
            coordinator.publishDeviceTabs([])
            coordinator.setEnabled(false)
            resumeOrPause()
            return false
        }
        running = true
        defer {
            running = false
            rerun = false
            resumeOrPause()
        }
        return await coordinator.finalPushThenOff(timeout: max(0, deadline.timeIntervalSinceNow))
    }

    @MainActor
    private func resumeOrPause() {
        if coordinator.isEnabled, started {
            startPolling()
            schedule(after: 0)
        } else {
            scheduled?.cancel()
            poll?.cancel()
        }
    }

    @MainActor
    public func syncNow() {
        coordinator.retrySchemaRejectedKinds() // An explicit retry after a schema deployment.
        schedule(after: 0)
    }

    // MARK: SyncEngine

    public func start() {
        MainActor.assumeIsolated {
            started = true
            publish(coordinator.details)
            guard coordinator.isEnabled else { return }
            startPolling()
            schedule(after: 1)
        }
    }

    public func stop() {
        MainActor.assumeIsolated {
            started = false
            scheduled?.cancel()
            poll?.cancel()
        }
    }

    /// Local edits: the coordinator diffs the whole sidebar, so entries only
    /// mean "something changed". Called on the coalescer's queue.
    public func push(_ entries: [SidebarJournalEntry]) {
        guard !entries.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, self.started, self.coordinator.isEnabled else { return }
            self.coordinator.captureLocalChanges()
            self.schedule(after: Self.editDebounce)
        }
    }

    public func pull(since sequence: UInt64) async throws -> SyncPullResult {
        await runCycle()
        return SyncPullResult()
    }

    // MARK: Scheduling

    @MainActor
    private func schedule(after delay: TimeInterval) {
        guard started, coordinator.isEnabled else { return }
        scheduled?.cancel()
        scheduled = Task { @MainActor [weak self] in
            guard let self else { return }
            if delay > 0 { await self.sleeper(delay) }
            guard !Task.isCancelled else { return }
            await self.runCycle()
        }
    }

    @MainActor
    private func startPolling() {
        poll?.cancel()
        poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.sleeper(Self.pollInterval)
                guard !Task.isCancelled else { return }
                await self.runCycle()
            }
        }
    }

    @MainActor
    func runCycle() async {
        guard started, coordinator.isEnabled else { return }
        if running {
            rerun = true
            return
        }
        running = true
        defer { running = false }
        repeat {
            rerun = false
            let outcome = await coordinator.sync()
            // A schema rejection holds back only its own record type (the
            // coordinator's cooldown), so the rest keeps its usual cadence.
            if let error = outcome.error, error.isTransient || error == .quotaExceeded {
                failures += 1
                let base = min(Self.maxBackoff, 5 * pow(2, Double(failures - 1)))
                let delay = max(error.retryAfter ?? 0, base * Double.random(in: 0.8 ... 1.2))
                schedule(after: error == .quotaExceeded ? Self.maxBackoff : delay)
            } else if outcome.error == nil || outcome.error?.isSchemaError == true {
                failures = 0
            }
        } while rerun
    }

    @MainActor
    private func publish(_ details: SyncStatusDetails) {
        status = details.engineStatus
        onStatusChange?(status)
        onDetailsChange?(details)
    }
}

/// Settings > iCloud Sync text, kept out of the view so tests can read it.
public struct SyncSettingsPresentation: Equatable, Sendable {
    public var statusText: String
    public var accountText: String
    public var lastSyncedText: String
    public var pendingText: String?
    public var errorText: String?
    public var technicalError: String?
    public var canSyncNow: Bool

    public init(details: SyncStatusDetails, enabled: Bool, now: Date = Date(), device: SyncDevice = .mac) {
        switch details.phase {
        case .off: statusText = "Off"
        case .unavailable(let reason): statusText = reason
        case .signedOut: statusText = "Not signed in to iCloud"
        case .syncing: statusText = "Syncing…"
        case .upToDate: statusText = "Up to date"
        case .waiting: statusText = "Waiting to sync"
        case .failed: statusText = "Sync failed"
        }
        accountText = details.accountText(for: device)
        if let last = details.lastSyncedAt {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            lastSyncedText = formatter.localizedString(for: last, relativeTo: now)
        } else {
            lastSyncedText = "Never"
        }
        pendingText = details.pendingCount > 0 ? "\(details.pendingCount) change\(details.pendingCount == 1 ? "" : "s") waiting to upload" : nil
        switch details.phase {
        case .waiting(let message), .failed(let message), .signedOut(let message): errorText = message
        default: errorText = nil
        }
        technicalError = details.technicalError
        canSyncNow = enabled && details.phase != .syncing
    }
}

/// What Settings says when Sync Sidebar is switched on and iCloud already
/// holds a sidebar, and in its iCloud box; kept out of the views so tests
/// can read them.
public enum SyncCloudText {
    public static let sheetTitle = "iCloud already has a Darni sidebar"

    /// "It has 14 spaces, 210 pinned tabs and 12 favorites, last updated 3 days ago."
    public static func holds(_ summary: CloudSidebarSummary, now: Date = Date()) -> String {
        "It has " + summary.counts + (summary.updatedText(now: now).map { ", " + $0 } ?? "") + "."
    }

    /// The Mac's words.
    public static var sheetWarning: String { warning(for: .mac) }

    public static func warning(for device: SyncDevice) -> String {
        switch device {
        case .mac:
            return "Using it can replace or change what is on this Mac, including what you just imported. Sites may ask you to sign in again on this Mac."
        case .phone:
            return "Using it replaces the spaces, pinned tabs and favorites on this device. Your Today tabs stay here. "
                + "Nothing is sent to iCloud before you choose."
        }
    }

    /// The choices' names: the Mac's buttons in title case, the phone's in Darni's iOS sentence
    /// case. The phone's Use is the words security's ruling names.
    public static func title(_ choice: CloudSidebarChoice, for device: SyncDevice = .mac) -> String {
        switch (choice, device) {
        case (.useCloud, .mac): return "Use the iCloud Sidebar on This Mac"
        case (.useCloud, .phone): return "Use the sidebar from iCloud"
        case (.replaceCloud, .mac): return "Replace What's in iCloud with This Mac's Sidebar"
        case (.replaceCloud, .phone): return "Replace what's in iCloud with this device's sidebar"
        case (.merge, .mac): return "Merge Both"
        case (.merge, .phone): return "Merge both"
        }
    }

    /// One line: what the choice does. The phone keeps no copy of its sidebar (milestone 7a).
    public static func consequence(_ choice: CloudSidebarChoice, backupFolder: String, for device: SyncDevice = .mac) -> String {
        switch choice {
        case .useCloud:
            return device == .mac
                ? "This Mac's sidebar is replaced. A copy of it is saved first in \(backupFolder)."
                : "This device's spaces, pinned tabs and favorites are replaced. Your Today tabs stay here."
        case .replaceCloud:
            return "iCloud's sidebar is replaced with this one, and your \(device.others) get \(device.this)'s sidebar."
        case .merge:
            return "Both come together. Each Arc space appears once; where both have an item, iCloud's version is kept."
        }
    }

    public static let cancel = "Cancel"
    /// The Mac's words.
    public static var cancelConsequence: String { cancelLine(for: .mac) }

    public static func cancelLine(for device: SyncDevice) -> String {
        device == .mac ? "Nothing changes here or in iCloud, and Sync Sidebar stays off."
            : "Nothing changes here or in iCloud, and sync stays off."
    }

    /// After sync was turned off while this device couldn't reach iCloud
    /// (`SidebarSyncCoordinator.finalPushThenOff` false): security's words, fixed as given.
    public static func openTabsStay(for device: SyncDevice) -> String {
        device == .phone ? "This device's open tabs stay in iCloud until it's back online, or for up to 30 days."
            : "This Mac's open tabs stay in iCloud until it's back online, or for up to 30 days."
    }

    /// The line under the sync switch: what syncs. The phone's is the owner's Settings design,
    /// word for word.
    public static func whatSyncs(for device: SyncDevice) -> String {
        switch device {
        case .mac:
            return "Spaces, pinned tabs, favorites, folders, tab groups, Boosts and blocking settings sync with your "
                + "other Macs and devices. Today tabs, private tabs, website data and this Mac's settings stay here."
        case .phone:
            return "Uses your iCloud. Spaces, pinned tabs, folders and Favourites match your Mac. Off until you turn it on."
        }
    }

    /// The iCloud box in Settings › Account.
    public static func status(_ detection: CloudSidebarDetection?, now: Date = Date()) -> String {
        switch detection {
        case nil: return "Checking iCloud…"
        case .found(let found)?: return "iCloud has " + found.summary.counts + (found.summary.updatedText(now: now).map { ", " + $0 } ?? "") + "."
        case .empty?: return "iCloud has no Darni sidebar."
        case .signedOut(let message)?, .unreachable(let message)?, .unavailable(let message)?: return message
        }
    }
}
