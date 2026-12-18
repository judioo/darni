import Foundation

/// What sync reads from and writes to: the sidebar store on the main thread.
@MainActor
public protocol SidebarSyncHost: AnyObject {
    func syncSnapshot() -> SidebarSnapshot
    /// Replaces the sidebar with `snapshot` without journaling it as local edits.
    func applySyncedSnapshot(_ snapshot: SidebarSnapshot)
}

extension SidebarStore: SidebarSyncHost {
    public func syncSnapshot() -> SidebarSnapshot {
        makeSnapshot()
    }

    public func applySyncedSnapshot(_ snapshot: SidebarSnapshot) {
        applySnapshot(snapshot)
        onDidMutate?()
    }
}

/// Settings and the bottom-bar dot read this.
public struct SyncStatusDetails: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case off
        case unavailable(String)
        case signedOut(String)
        case syncing
        case upToDate
        /// Changes are queued; sync retries on its own.
        case waiting(String)
        case failed(String)
    }

    public var phase: Phase
    public var lastSyncedAt: Date?
    public var pendingCount: Int
    public var account: SyncAccountStatus?
    public var technicalError: String?

    public init(phase: Phase, lastSyncedAt: Date? = nil, pendingCount: Int = 0, account: SyncAccountStatus? = nil) {
        self.phase = phase
        self.lastSyncedAt = lastSyncedAt
        self.pendingCount = pendingCount
        self.account = account
    }

    public var engineStatus: SyncEngineStatus {
        switch phase {
        case .off: return .local
        case .unavailable(let reason), .signedOut(let reason): return .unavailable(reason: reason)
        case .syncing: return .syncing
        case .upToDate: return .idleSynced
        case .waiting(let message), .failed(let message): return .error(message)
        }
    }

    /// The Mac's words.
    public var accountDescription: String { accountText(for: .mac) }

    public func accountText(for device: SyncDevice) -> String {
        switch account {
        case .available?: return "Signed in to iCloud"
        case .noAccount?: return "No iCloud account on \(device.this)"
        case .restricted?: return "iCloud is restricted on \(device.this)"
        case .temporarilyUnavailable?: return "iCloud is temporarily unavailable"
        case .couldNotDetermine?: return "iCloud account status unknown"
        case nil: return "Not checked yet"
        }
    }
}

/// One sync cycle's result (tests assert on it).
public struct SyncCycleOutcome: Equatable, Sendable {
    public var pushed = 0
    public var pulled = 0
    public var appliedRemote = false
    public var error: SyncTransportError?
    public var skipped = false
}

/// The sidebar sync pipeline (SYNC-DESIGN §6.1), transport-agnostic.
///
/// A cycle: check the account, make sure the zone exists, stamp local edits
/// (diffing the sidebar against the last merged records), fetch and merge
/// remote changes, rebuild the sidebar from the merged records, then upload
/// what the server lacks, merging and retrying on conflicts. Records with
/// unconfirmed writes stay `pending` in the persisted state, which is the
/// offline queue: nothing is lost across a quit, and a restart resumes.
@MainActor
public final class SidebarSyncCoordinator {
    public static let batchSize = 200
    /// Tombstones live this long before they are deleted from the server (§5.4).
    public static let tombstoneLifetime: TimeInterval = 30 * 24 * 3600
    /// A record type the server's schema rejected is offered again after
    /// this long (or on Sync Now); every other type keeps syncing meanwhile.
    public static let schemaRetryInterval: TimeInterval = 900
    /// At most this many records are kept; a pull past it sets the rest
    /// aside (RC-0.1.0-602 T-10). CloudKit caps each record at 1 MB.
    public static let maxRecords = 50_000
    /// `maxRecords`, lower in tests.
    var recordLimit = SidebarSyncCoordinator.maxRecords

    public let transport: SidebarSyncTransport
    public weak var host: SidebarSyncHost?
    public private(set) var state: SidebarSyncState
    public private(set) var details: SyncStatusDetails
    public var onDetailsChange: ((SyncStatusDetails) -> Void)?
    public var now: () -> Date
    /// Whose words the coordinator's messages use: the Mac's, unless the phone says otherwise.
    public var device: SyncDevice = .mac

    private let stateStore: SidebarSyncStateStoring
    private var clock: HybridLogicalClock
    /// Kinds whose upload the schema rejected: until when they wait, and why.
    private var schemaRejections: [SyncRecordKind: (until: Date, error: SyncTransportError)] = [:]
    /// A tab group's tab keeps its last captured address until a new one has
    /// held this long (RC-2026.1117.849 AE-01): sign-in redirects, which carry
    /// most one-time codes, last well under a second.
    public static let groupAddressSettle: TimeInterval = 2
    /// New addresses of group tabs not yet held for `groupAddressSettle`, by record name.
    private var settlingAddresses: [String: (url: SyncValue, since: Date)] = [:]

    public init(
        transport: SidebarSyncTransport,
        stateStore: SidebarSyncStateStoring,
        deviceID: String,
        now: @escaping () -> Date = { Date() },
        initialState: SidebarSyncState? = nil
    ) {
        self.transport = transport
        self.stateStore = stateStore
        self.now = now
        var state = initialState ?? stateStore.load()
        state.normalize()
        Self.quarantineImplausible(&state, now: now())
        self.state = state
        self.clock = HybridLogicalClock(device: deviceID, last: state.clock)
        self.details = SyncStatusDetails(
            phase: state.isActive ? .waiting("Waiting to sync") : .off,
            lastSyncedAt: state.lastSyncedAt,
            pendingCount: state.pendingCount
        )
        // A launch after sync-off was cut short (the app was quit or crashed in its wait).
        if self.state.turningOff == true { finishTurningOff() }
    }

    /// The end of sync-off, from a launch: this device's open tabs deleted, the deletions left
    /// queued for the next time sync is on, and sync off. No cycle runs.
    private func finishTurningOff() {
        let at = now()
        for (name, record) in state.records where record.payload.kind == .deviceTabs && record.payload.isAlive
            && record.payload.values["device"]?.stringValue == deviceID {
            state.records[name] = deletedDeviceTabs(record, at: at)
        }
        state.clock = clock.last
        state.turningOff = nil
        state.enabled = false
        state.decision = .user
        state.putInICloud = nil
        persist()
        details.phase = .off
        details.pendingCount = state.pendingCount
    }

    /// On, and chosen (or a new install's default): cycles run.
    public var isEnabled: Bool { state.isActive }

    /// Records whose stamps no device could have written, set aside this
    /// launch instead of merged (RC-0.1.0-602 T-03).
    public private(set) var quarantinedRecordNames: Set<String> = []

    /// A state file a crafted record already reached (build 602 adopted any
    /// stamp): its impossible records go, and a clock pushed past what
    /// remains restarts from the newest stamp left.
    static func quarantineImplausible(_ state: inout SidebarSyncState, now: Date) {
        state.records = state.records.filter { $0.value.payload.isPlausible(now: now) }
        if let clock = state.clock, !clock.isPlausible(now: now) {
            state.clock = state.records.values.compactMap(\.payload.latestStamp).max()
        }
    }

    /// The switch in Settings. On starts syncing: when iCloud already holds
    /// a sidebar the app asks first (`detectCloudSidebar`, then
    /// `apply(_:from:)`), and calls this only when it is empty.
    public func setEnabled(_ enabled: Bool) {
        guard state.enabled != enabled || state.decision != .user else { return }
        state.enabled = enabled
        state.decision = .user
        if !enabled { state.putInICloud = nil }
        persist()
        update(state.isActive ? .waiting("Waiting to sync") : .off)
    }

    /// Put in iCloud…: these profiles go up whole at the next join, even
    /// where iCloud holds them deleted (one deleted from iCloud while this
    /// Mac kept its copy, which is told apart from iCloud's own only by the
    /// person). Joined already, a cycle uploads them anyway: nothing to keep.
    public func putInICloud(_ profiles: Set<Profile.ID>) {
        guard !state.joined, !profiles.isEmpty else { return }
        state.putInICloud = (state.putInICloud ?? []).union(profiles)
        persist()
    }

    // MARK: - iCloud's sidebar

    /// What the last `detectCloudSidebar` found, held aside: none of it is
    /// in the sidebar until `apply(_:from:)`.
    public private(set) var stagedCloudSidebar: CloudSidebarFound?
    /// A look that brings nothing new for this long is reported stalled; it
    /// carries on, and its result counts whenever it comes. No limit on a
    /// look that is still reading.
    public var stallTimeout: TimeInterval = 30
    public nonisolated static let stalledMessage = "iCloud hasn't sent anything for a while. Darni is still waiting; check your connection."

    /// Looks at iCloud without changing anything there or here. `progress`
    /// hears how far it got (never after this returns).
    public func detectCloudSidebar(progress: @escaping @MainActor (CloudLookProgress) -> Void = { _ in }) async -> CloudSidebarDetection {
        guard let reader = transport as? SidebarCloudReading else {
            return .unavailable("This build can't look at iCloud.")
        }
        let detection: CloudSidebarDetection
        switch await readZone(reader, progress: progress) {
        case .read(let accountID, let wires): detection = .of(accountID: accountID, records: sanitized(wires ?? []))
        case .not(let why): detection = why
        }
        stagedCloudSidebar = detection.found
        return detection
    }

    /// What a look's read gave.
    private enum ZoneRead {
        /// Signed in; every record of the zone as the transport returned it, nil when
        /// there is no zone.
        case read(accountID: String, wires: [SyncWireRecord]?)
        /// Signed out, or out of reach, in the look's words.
        case not(CloudSidebarDetection)
    }

    /// The look's read: who is signed in, then every record of the zone. Nothing in iCloud
    /// changes, and nothing here. A look and a copy (`readCloudSidebarCopy`) both read this
    /// way. `progress` is never called after this returns.
    private func readZone(_ reader: SidebarCloudReading, progress: @escaping @MainActor (CloudLookProgress) -> Void) async -> ZoneRead {
        let finished = LookFinished()
        let report: @Sendable (CloudLookProgress) -> Void = { step in
            Task { @MainActor in if !finished.value { progress(step) } }
        }
        let stalledMessage = Self.stalledMessage
        let watch = LookWatch(timeout: stallTimeout) { report(.stalled(stalledMessage)) }
        defer {
            finished.value = true
            watch.stop()
        }
        progress(.account)
        let account = await reader.accountStatus()
        watch.touch()
        switch account {
        case .available(let userID):
            do {
                let wires = try await reader.readAllRecords { count in
                    watch.touch()
                    report(.records(count))
                }
                return .read(accountID: userID, wires: wires)
            } catch let error as SyncTransportError {
                return .not(error == .notAuthenticated ? .signedOut(error.message(for: device)) : .unreachable(Self.unreachableMessage(error, device: device)))
            } catch {
                return .not(.unreachable(Self.unreachableMessage(.other(error.localizedDescription), device: device)))
            }
        case .noAccount:
            return .not(.signedOut(device == .mac ? "Sign in to iCloud in System Settings to sync your sidebar."
                                                  : "Sign in to iCloud in the Settings app to sync your sidebar."))
        case .restricted:
            return .not(.signedOut("iCloud is restricted on \(device.this)."))
        case .temporarilyUnavailable, .couldNotDetermine:
            return .not(.unreachable("iCloud is unavailable right now. Try again in a moment."))
        }
    }

    /// A run that is not the person's own (`ShellDataLocation.isOverridden`: a test, QA)
    /// copies only from a stand-in for iCloud. Set in tests.
    var isPersonsOwnRun = PersonalResource.iCloudSync.isPersons

    /// Reads everything in the sidebar zone, for a copy kept on this Mac ("Save a Copy of
    /// What's in iCloud", security/PRE-mac-icloud-save-a-copy.md). It reads the way a look
    /// does and changes nothing: no save, no delete, no zone, no subscription, and none of
    /// this Mac's sync state or sidebar. Every record comes back as the transport returned
    /// it: unlike a look's, none is left out for what it holds, since a copy is of what is
    /// there. Only while Sync Sidebar is on and iCloud is signed in, and never the person's
    /// iCloud in a run that is not theirs.
    public func readCloudSidebarCopy(progress: @escaping @MainActor (CloudLookProgress) -> Void = { _ in }) async -> CloudSidebarCopyRead {
        guard let reader = transport as? SidebarCloudReading else { return .refused(.unavailable) }
        if let refusal = CloudSidebarCopyRefusal.beforeReading(personsOwnRun: isPersonsOwnRun, standIn: reader.isStandIn, syncOn: state.isActive) {
            return .refused(refusal)
        }
        switch await readZone(reader, progress: progress) {
        case .not(.signedOut(let message)): return .refused(.signedOut(message))
        case .not(.unreachable(let message)), .not(.unavailable(let message)): return .refused(.unreachable(message))
        case .not(.empty), .not(.found): return .refused(.nothingInICloud)
        case .read(let accountID, let wires):
            guard let wires, !wires.isEmpty else { return .refused(.nothingInICloud) }
            // A read stops past the limit, so more than it may be a part of the zone.
            guard wires.count <= recordLimit else { return .refused(.tooMany) }
            return .read(CloudSidebarCopy(savedAt: now(), accountID: accountID, records: wires))
        }
    }

    private static func unreachableMessage(_ error: SyncTransportError, device: SyncDevice) -> String {
        switch error {
        case .networkUnavailable: return "Darni can't reach iCloud. Check your connection and try again."
        case .permissionFailure: return error.message(for: device)
        default: return "iCloud is unavailable right now. Try again in a moment."
        }
    }

    /// The records a merge would accept (RC-0.1.0-602 T-03), one per name,
    /// at most `recordLimit`.
    private func sanitized(_ wires: [SyncWireRecord]) -> [String: SyncWireRecord] {
        var kept: [String: SyncWireRecord] = [:]
        for wire in wires {
            guard wire.payload.isPlausible(now: now()),
                  SyncRecordKind.parse(recordName: wire.recordName).map({ $0.kind == wire.payload.kind }) ?? false else { continue }
            guard kept[wire.recordName] != nil || kept.count < recordLimit else { continue }
            kept[wire.recordName] = wire
        }
        return kept
    }

    /// The person's answer to "iCloud already has a ReArc sidebar", for
    /// the sidebar `detectCloudSidebar` found; sync is on afterwards.
    /// Nothing is fetched or sent here: the next cycle does that.
    ///
    /// - `useCloud`: the sidebar becomes iCloud's (synced parts; Today
    ///   tabs of spaces that go are archived). The caller backs it up first.
    /// - `replaceCloud`: this Mac's sidebar wins every field, and what
    ///   only iCloud has is deleted there, so other Macs get this one's.
    /// - `merge`: a first join (iCloud's copy of rows it already has is
    ///   kept), matching spaces imported from the same Arc space.
    public func apply(_ choice: CloudSidebarChoice, from found: CloudSidebarFound) {
        guard let host else { return }
        state.resetServerState()
        transport.reset()
        state.enabled = true
        state.decision = .user
        switch choice {
        case .merge:
            break
        case .useCloud, .replaceCloud:
            state.accountID = found.accountID
            for wire in found.records { merge(wire) }
            for name in state.records.keys { state.records[name]?.pending = false }
            state.clock = clock.last
            // The zone is there (it was just read), and every record is known.
            state.zoneReady = true
            state.joined = true
            state.putInICloud = nil
            if choice == .useCloud {
                var outcome = SyncCycleOutcome()
                applyToHost(&outcome)
                tidyArcCopies()
            } else {
                capture(host.syncSnapshot())
            }
        }
        stagedCloudSidebar = nil
        persist()
        update(.waiting("Waiting to sync"))
    }

    /// Deletes ReArc's sidebar from iCloud and turns sync off on this Mac;
    /// this Mac's sidebar stays. Another Mac still syncing uploads its own again.
    public func deleteCloudSidebar() async throws {
        guard let reader = transport as? SidebarCloudReading else { throw SyncTransportError.permissionFailure }
        try await reader.deleteZone()
        state.resetServerState()
        transport.reset()
        state.enabled = false
        state.decision = .user
        stagedCloudSidebar = nil
        persist()
        update(.off)
    }

    // MARK: - One profile in iCloud

    nonisolated static let profileBackupFailedMessage = "Darni couldn't save a copy of what would be deleted, so nothing was deleted."

    /// Deletes one profile from iCloud (`CloudProfileDeletion`): the person
    /// confirmed `confirmed`, and the caller has just looked again (`found`).
    /// The plan is worked out again from what iCloud holds now; when it
    /// differs from `confirmed`, nothing happens and the new plan comes back
    /// to be confirmed. `backup` gets the records as read before anything is
    /// written, and if it throws nothing is.
    ///
    /// Sync off: targeted writes of at most `batchSize` records
    /// (`SidebarCloudEditing`), each all or none and only while its records
    /// are as read; rows first, the profile last. No zone is created, nothing
    /// of this Mac's is uploaded and the sync state is not touched.
    /// `deleteLocally` runs once iCloud's part is done. Sync on: a cycle
    /// first, then `deleteLocally`, then the changes go in as this Mac's
    /// edits and a cycle uploads them, so the sidebar, the queue and iCloud
    /// agree.
    public func deleteCloudProfile(
        _ confirmed: CloudProfileDeletion,
        in found: CloudSidebarFound,
        backup: ([SyncWireRecord]) throws -> URL,
        deleteLocally: (() -> Void)? = nil
    ) async -> CloudProfileDeletionResult {
        if state.isActive { return await deleteCloudProfileThroughSync(confirmed, found: found, backup: backup, deleteLocally: deleteLocally) }
        guard let editor = transport as? SidebarCloudEditing else { return .failed("This build can't change iCloud.") }
        var records = Dictionary(found.records.map { ($0.recordName, $0) }) { _, last in last }
        guard let plan = CloudProfileDeletion(profileID: confirmed.profileID, in: records) else {
            return .gone(.of(accountID: found.accountID, records: records))
        }
        guard plan.changes == confirmed.changes else { return .changed(plan) }
        let saved: URL
        do {
            saved = try backup(plan.fetched.values.sorted { $0.recordName < $1.recordName })
        } catch {
            return .failed(Self.profileBackupFailedMessage)
        }
        // Newer than every stamp read, so each change wins; nothing is persisted.
        var stamps = HybridLogicalClock(device: clock.device, last: clock.last)
        for wire in found.records { if let latest = wire.payload.latestStamp { stamps.observe(latest) } }
        let writes = plan.writes(clock: &stamps, now: now())
        var written = 0
        for start in stride(from: 0, to: writes.count, by: Self.batchSize) {
            let batch = Array(writes[start ..< min(start + Self.batchSize, writes.count)])
            let result: SyncModifyResult
            do {
                result = try await editor.saveExisting(batch)
            } catch let error as SyncTransportError {
                result = SyncModifyResult(failures: [batch[0].recordName: error])
            } catch {
                result = SyncModifyResult(failures: [batch[0].recordName: .other(error.localizedDescription)])
            }
            if !result.failures.isEmpty {
                let zoneGone = result.failures.values.contains { $0 == .zoneNotFound || $0 == .userDeletedZone }
                if zoneGone, written == 0 { return .gone(.empty(accountID: found.accountID)) }
                let changed = zoneGone || result.failures.values.contains {
                    if case .serverRecordChanged = $0 { return true } else { return $0 == .unknownItem }
                }
                return .failed(Self.cutShort(written, of: writes.count, changed: changed))
            }
            for wire in result.saved { records[wire.recordName] = wire }
            written += result.saved.count
        }
        deleteLocally?()
        let detection = CloudSidebarDetection.of(accountID: found.accountID, records: records)
        stagedCloudSidebar = detection.found
        return .deleted(backup: saved, detection: detection, queued: false)
    }

    private func deleteCloudProfileThroughSync(
        _ confirmed: CloudProfileDeletion,
        found: CloudSidebarFound,
        backup: ([SyncWireRecord]) throws -> URL,
        deleteLocally: (() -> Void)?
    ) async -> CloudProfileDeletionResult {
        let first = await sync()
        if let error = first.error, !error.isSchemaError { return .failed(error.message(for: device)) }
        guard let host else { return .failed("Sync isn't ready yet. Try again in a moment.") }
        let account = state.accountID ?? found.accountID
        guard let plan = CloudProfileDeletion(profileID: confirmed.profileID, in: syncedWires()) else {
            return .gone(.of(accountID: account, records: syncedWires()))
        }
        guard plan.changes == confirmed.changes else { return .changed(plan) }
        let saved: URL
        do {
            saved = try backup(plan.fetched.values.sorted { $0.recordName < $1.recordName })
        } catch {
            return .failed(Self.profileBackupFailedMessage)
        }
        deleteLocally?()
        // The local delete is stamped first; the plan's changes come after it.
        capture(host.syncSnapshot())
        let at = now()
        for (name, change) in plan.changes {
            guard var record = state.records[name], change != .delete || record.payload.isAlive else { continue }
            record.payload = CloudProfileDeletion.applying(change, to: record.payload) { clock.tick(now: at) }
            record.pending = true
            state.records[name] = record
        }
        state.clock = clock.last
        var outcome = SyncCycleOutcome()
        applyToHost(&outcome)
        update(.waiting("Waiting to sync"))
        let upload = await sync()
        return .deleted(backup: saved, detection: .of(accountID: account, records: syncedWires()), queued: upload.error != nil || state.pendingCount > 0)
    }

    /// This Mac's merged records, as the server last confirmed them.
    private func syncedWires() -> [String: SyncWireRecord] {
        Dictionary(uniqueKeysWithValues: state.records.map { ($0.key, SyncWireRecord(recordName: $0.key, payload: $0.value.payload, serverTag: $0.value.serverTag)) })
    }

    /// `changed`: iCloud's copy was no longer the one read; otherwise iCloud failed.
    private nonisolated static func cutShort(_ written: Int, of total: Int, changed: Bool) -> String {
        let why = changed ? "iCloud changed while Darni was deleting" : "Darni lost touch with iCloud while deleting"
        guard written > 0 else { return why + ", so nothing was deleted. Look at iCloud again and try again." }
        return why + ": \(written.formatted()) of \(total.formatted()) changes were made. Look at iCloud again to see what is left."
    }

    /// Sync Now: offer schema-rejected kinds again (after a schema deployment).
    public func retrySchemaRejectedKinds() {
        schemaRejections = [:]
    }

    // MARK: - Cycle

    @discardableResult
    public func sync() async -> SyncCycleOutcome {
        var outcome = SyncCycleOutcome()
        guard state.isActive, host != nil else {
            outcome.skipped = true
            return outcome
        }
        details.technicalError = nil
        update(.syncing)
        let account = await transport.accountStatus()
        details.account = account
        guard case .available(let userID) = account else {
            update(.signedOut(SyncStatusDetails(phase: .off, account: account).accountText(for: device)))
            outcome.error = .notAuthenticated
            return outcome
        }
        if let known = state.accountID, known != userID {
            // Another Apple Account: its zone is a different sidebar. Keep this
            // Mac's sidebar and join the new account as a fresh device.
            state.resetServerState()
            transport.reset()
        }
        state.accountID = userID

        do {
            try await runCycle(&outcome)
        } catch let error as SyncTransportError {
            if error == .zoneNotFound {
                resetZone()
                do {
                    try await runCycle(&outcome)
                } catch let retry as SyncTransportError {
                    fail(retry, &outcome)
                } catch {
                    fail(.other(error.localizedDescription), &outcome)
                }
            } else {
                fail(error, &outcome)
            }
        } catch {
            fail(.other(error.localizedDescription), &outcome)
        }
        return outcome
    }

    private func runCycle(_ outcome: inout SyncCycleOutcome) async throws {
        guard let host else { return }
        if !state.zoneReady {
            try await transport.prepareZone()
            state.zoneReady = true
            persist()
        }
        var remoteChanged: Bool
        let joining = !state.joined
        if joining {
            // First sync: look at the server before stamping local rows, so a
            // fresh install adopts the iCloud sidebar instead of duplicating it.
            remoteChanged = try await pullAll(&outcome)
            let hasRemoteSidebar = state.records.values.contains { $0.payload.kind == .space && $0.payload.isAlive }
            let adopt = hasRemoteSidebar && SidebarSyncProjection.isPristine(host.syncSnapshot())
            // Rows only the server has are new to this Mac, not deleted here;
            // rows it already has, alive or deleted, keep the server's copy.
            if !adopt {
                // A space imported from an Arc space iCloud already has becomes that space.
                let snapshot = host.syncSnapshot()
                let matched = ArcTwinSpaces.matchingServer(snapshot, records: state.records.mapValues(\.payload))
                if matched != snapshot {
                    host.applySyncedSnapshot(matched)
                    remoteChanged = true
                }
                // iCloud holding no live space has no sidebar to keep: the
                // switch said this Mac's goes up, so what iCloud deleted of
                // it doesn't take it from this Mac. Otherwise only profiles
                // put in iCloud win over iCloud's deletes.
                let profiles = hasRemoteSidebar ? state.putInICloud ?? [] : Set(matched.profiles.map(\.id))
                capture(matched, joining: true, overDeleted: Self.records(of: profiles, in: matched))
            }
            if adopt { remoteChanged = true }
            state.joined = true
            state.putInICloud = nil
        } else {
            capture(host.syncSnapshot())
            remoteChanged = try await pullAll(&outcome)
        }
        if remoteChanged { applyToHost(&outcome) }
        if joining { tidyArcCopies() }

        for _ in 0 ..< 3 {
            let mergedConflicts = try await pushPending(&outcome)
            guard mergedConflicts else { break }
            applyToHost(&outcome)
        }
        state.lastSyncedAt = now()
        state.lastError = nil
        persist()
        if !quarantinedRecordNames.isEmpty {
            details.technicalError = "Ignored \(quarantinedRecordNames.count) record(s) with impossible timestamps or kinds, or past \(recordLimit) records: \(quarantinedRecordNames.sorted().prefix(3).joined(separator: ", "))"
        }
        // The rest synced; still report a type the schema keeps out.
        if let rejected = activeSchemaRejection() { throw rejected }
        update(state.pendingCount == 0 ? .upToDate : .waiting("\(state.pendingCount) changes waiting to upload"))
    }

    /// iCloud's sidebar just came in (Use, or a first join): copies of one Arc
    /// space that 608 and earlier left in it are merged as on load
    /// (`ArcTwinSpaces.repair`, which loses no row), and the merge syncs as an edit.
    private func tidyArcCopies() {
        guard let host else { return }
        let (tidied, report) = ArcTwinSpaces.repair(host.syncSnapshot())
        guard report.changed else { return }
        host.applySyncedSnapshot(tidied)
        capture(host.syncSnapshot())
    }

    /// Rebuilds the sidebar from the merged records, then stamps whatever the
    /// rebuild repaired (rescued orphans, re-ranked ties) as local writes.
    private func applyToHost(_ outcome: inout SyncCycleOutcome) {
        guard let host else { return }
        let merged = SidebarSyncProjection.apply(state.records.mapValues(\.payload), onto: host.syncSnapshot(), now: now())
        host.applySyncedSnapshot(merged)
        outcome.appliedRemote = true
        capture(host.syncSnapshot())
    }

    // MARK: - Local edits

    /// Stamps local edits now, without the network, so a write's stamp is the
    /// time it was made even when it uploads hours later (offline). The
    /// scheduler calls this for every coalesced batch of sidebar edits.
    public func captureLocalChanges() {
        guard state.isActive, state.joined, let host else { return }
        capture(host.syncSnapshot())
        details.pendingCount = state.pendingCount
    }

    /// Stamps every field that differs from the last merged record; rows gone
    /// from the sidebar get a tombstone.
    ///
    /// `joining`: the first sync of a Mac that already has a sidebar. Its
    /// rows carry no edit times, so a value differing from the server's is
    /// as likely stale (the same Arc import, months older) as new. Stamping
    /// it now would beat another Mac's later edit and bring back what it
    /// deleted (RC-0.1.0-602 T-02), so only rows the server lacks are
    /// stamped; nothing is tombstoned. `overDeleted`: rows whose deleted
    /// copy on the server this Mac's copy replaces (put in iCloud).
    func capture(_ snapshot: SidebarSnapshot, joining: Bool = false, overDeleted: Set<String> = []) {
        let bodies = SidebarSyncProjection.extract(snapshot)
        let at = now()
        settlingAddresses = settlingAddresses.filter { bodies[$0.key] != nil }
        for (name, body) in bodies {
            let known = state.records[name]
            if joining, let known, known.payload.isAlive || !overDeleted.contains(name) { continue }
            var body = body
            if !joining { holdUnsettledAddress(name, &body, known: known, at: at) }
            var record = known ?? SyncShadowRecord(payload: SyncRecordPayload(kind: body.kind))
            let alive = known != nil && record.payload.isAlive
            var changed = false
            for (key, value) in body.values where !alive || record.payload.fields[key]?.value != value {
                record.payload.fields[key] = SyncField(value: value, stamp: clock.tick(now: at))
                changed = true
            }
            if alive {
                for (key, field) in record.payload.fields where body.values[key] == nil && field.value != .null {
                    record.payload.fields[key] = SyncField(value: .null, stamp: clock.tick(now: at))
                    changed = true
                }
            }
            if changed {
                record.pending = true
                state.records[name] = record
            }
        }
        for (name, record) in state.records where !joining && record.payload.isAlive && bodies[name] == nil
            && SidebarSyncProjection.canMaterialize(name, record.payload) {
            // A tab group's split that is not shown here is tombstoned only once its group
            // is deleted or every pane is accounted for: one that arrived before its panes
            // waits (security S-3).
            if record.payload.kind == .tabGroupSplit,
               !SidebarSyncProjection.isSpentTabGroupSplit(record.payload, records: { state.records[$0]?.payload }) { continue }
            var deleted = record
            deleted.payload.tombstone = clock.tick(now: at)
            deleted.pending = true
            state.records[name] = deleted
        }
        state.clock = clock.last
        persist()
    }

    /// A group tab whose address changed keeps its captured address and title
    /// until the new address has been seen for `groupAddressSettle`. A tab
    /// new to the group goes up with its first address: there is no older
    /// one to keep. An edit runs a capture, and its cycle runs another
    /// `SidebarSyncScheduler.editDebounce` later. That is longer than the
    /// settle time, so a settled address goes up with the edit's own cycle.
    private func holdUnsettledAddress(_ name: String, _ body: inout SyncRecordBody, known: SyncShadowRecord?, at: Date) {
        guard body.kind == .item,
              case .group? = body.values["parent"]?.stringValue.flatMap(SidebarSyncProjection.Parent.init(key:)),
              let url = body.values["url"],
              let known, known.payload.isAlive,
              let captured = known.payload.fields["url"]?.value, captured != url else {
            settlingAddresses[name] = nil
            return
        }
        if let seen = settlingAddresses[name], seen.url == url {
            if at.timeIntervalSince(seen.since) >= Self.groupAddressSettle {
                settlingAddresses[name] = nil
                return
            }
        } else {
            settlingAddresses[name] = (url, at)
        }
        body.values["url"] = captured
        if let title = known.payload.fields["title"]?.value { body.values["title"] = title }
    }

    /// The record names of `profiles` in `snapshot`: each profile, its
    /// favorites, Boosts, tab groups and blocking settings, its spaces with their styles and pinned rows.
    static func records(of profiles: Set<Profile.ID>, in snapshot: SidebarSnapshot) -> Set<String> {
        guard !profiles.isEmpty else { return [] }
        let spaces = Set(snapshot.spaces.filter { profiles.contains($0.profileID) }.map { $0.id.uuidString.lowercased() })
        func owned(_ value: SyncValue?) -> Bool {
            value?.stringValue.flatMap(UUID.init(uuidString:)).map(profiles.contains) == true
        }
        let groups = Set(snapshot.tabGroups.groups.filter { profiles.contains($0.profileID) }.map(\.id))
        return Set(SidebarSyncProjection.extract(snapshot).compactMap { name, body -> String? in
            guard let (kind, id) = SyncRecordKind.parse(recordName: name) else { return nil }
            switch kind {
            case .profile, .contentBlocking: return profiles.contains(id) ? name : nil
            case .space: return owned(body.values["profileID"]) ? name : nil
            case .spaceStyle, .spaceArchive, .spaceIcon: return spaces.contains(id.uuidString.lowercased()) ? name : nil
            case .boost, .tabGroup: return owned(body.values["profileID"]) ? name : nil
            case .tabGroupSplit:
                return body.values["group"]?.stringValue.flatMap(UUID.init(uuidString:)).map(groups.contains) == true ? name : nil
            case .deviceTabs:
                return nil
            case .item:
                if let space = body.values["space"]?.stringValue, spaces.contains(space.lowercased()) { return name }
                switch body.values["parent"]?.stringValue.flatMap(SidebarSyncProjection.Parent.init(key:)) {
                case .favorites(let profile)?: return profiles.contains(profile) ? name : nil
                case .group(let group)?: return groups.contains(group) ? name : nil
                default: return nil
                }
            }
        })
    }

    // MARK: - Open tabs on other devices (DeviceTabs)

    /// The same open tabs are published again, with a new `updatedAt`, once this old, so a
    /// device in use never looks stale (`DeviceTabs.staleAfter`) to the others.
    public static let deviceTabsRefresh: TimeInterval = 24 * 3600

    /// This device's sync id: the device every `DeviceTabs` it publishes names.
    public var deviceID: String { clock.device }

    /// Replaces this device's open tabs in iCloud with `tabs`, one record per space, at most 500
    /// tabs in all (`DeviceTabs.cappedPerDevice`): every tab ranked in keep order, each space's
    /// Today tabs in space order, then each space's pinned tabs in space order, and the first 500
    /// kept, so the last space's pinned tabs are cut first. Each of
    /// this device's records not in `tabs` is deleted: a space it no longer has, everything when
    /// the person turns "Show this device's open tabs on other devices" off (pass none), and any
    /// that went stale. Only this device's own records are touched, ever. Stamped now, uploaded
    /// by the next cycle. Records naming another device are refused.
    public func publishDeviceTabs(_ tabs: [DeviceTabs]) {
        guard state.isActive, DeviceTabs.isSyncDeviceID(deviceID) else { return }
        let at = now()
        let own = DeviceTabs.cappedPerDevice(tabs.filter { $0.device == deviceID }).filter { !$0.tabs.isEmpty }
        let wanted = Dictionary(own.map { ($0.recordName, $0) }) { _, last in last }
        for (name, tabs) in wanted {
            var record = state.records[name] ?? SyncShadowRecord(payload: SyncRecordPayload(kind: .deviceTabs))
            let alive = state.records[name]?.payload.isAlive ?? false
            var changed = false
            let values = tabs.values
            let sameTabs = alive && values.allSatisfy { $0.key == "updatedAt" || record.payload.fields[$0.key]?.value == $0.value }
            if sameTabs, case .number(let seconds)? = record.payload.fields["updatedAt"]?.value,
               at.timeIntervalSince1970 - seconds < Self.deviceTabsRefresh {
                // The same tabs, published again soon: nothing to upload.
                continue
            }
            for (key, value) in values where !alive || record.payload.fields[key]?.value != value {
                record.payload.fields[key] = SyncField(value: value, stamp: clock.tick(now: at))
                changed = true
            }
            if changed {
                record.pending = true
                state.records[name] = record
            }
        }
        for (name, record) in state.records where record.payload.kind == .deviceTabs && record.payload.isAlive && wanted[name] == nil {
            guard record.payload.values["device"]?.stringValue == deviceID else { continue }
            state.records[name] = deletedDeviceTabs(record, at: at)
        }
        state.clock = clock.last
        persist()
        details.pendingCount = state.pendingCount
    }

    /// A device tabs record deleted: its tabs are blanked first, then the tombstone, so a
    /// deleted record carries no address or title, in iCloud or in any sync-state.json.
    private func deletedDeviceTabs(_ record: SyncShadowRecord, at: Date) -> SyncShadowRecord {
        var deleted = record
        deleted.payload.fields["tabs"] = SyncField(value: .array([]), stamp: clock.tick(now: at))
        deleted.payload.tombstone = clock.tick(now: at)
        deleted.pending = true
        return deleted
    }

    /// How long `finalPushThenOff` waits for its last cycle.
    public static let finalPushTimeout: TimeInterval = 10

    /// Sync off, on either platform: the switch's only way off while this device may have open
    /// tabs in iCloud (security's 5b PRE, C2 item 4). Push only: one save of this device's
    /// deleted open tabs, with no fetch, nothing applied from iCloud and no other kind sent. At
    /// `timeout` the save is cancelled, and whatever it returns afterwards is dropped, so nothing
    /// changes in the sync state after the time. Call it through the scheduler
    /// (`SidebarSyncScheduler.finalPushThenOff`), which waits for a cycle in flight, so the last
    /// cycle never runs beside another. Sync is off afterwards whatever happened.
    /// True when the deletion reached iCloud. False (offline, signed out, too slow): the person
    /// is told `SyncCloudText.openTabsStay`, the tombstones wait in the queue for the next time
    /// sync is on, and the records go stale after 30 days. The Mac's sync-off must call this too.
    @discardableResult
    public func finalPushThenOff(timeout: TimeInterval = SidebarSyncCoordinator.finalPushTimeout) async -> Bool {
        guard state.isActive else { return true }
        // Recorded before the wait: a launch that finds it finishes turning off.
        state.turningOff = true
        persist()
        publishDeviceTabs([])
        // Push only, and only this device's deleted open tabs: no fetch, no other kind, no
        // capture. The save works on a copy, and its result is applied only if it comes back
        // within the time.
        let names = state.records.filter { _, record in
            record.pending && record.payload.kind == .deviceTabs && !record.payload.isAlive
                && record.payload.values["device"]?.stringValue == deviceID
        }.keys.sorted()
        var reached = names.isEmpty
        if !reached {
            let wires = names.compactMap { name in
                state.records[name].map { SyncWireRecord(recordName: name, payload: $0.payload, serverTag: $0.serverTag) }
            }
            let transport = self.transport
            let push = Task { () -> SyncModifyResult? in try? await transport.modify(saving: wires, deleting: []) }
            // Whichever comes first: the save's answer, or the time. At the time the save is
            // cancelled, and anything it returns later is dropped: it is never applied.
            let first = FirstAnswer()
            let answer: SyncModifyResult? = await withCheckedContinuation { (resume: CheckedContinuation<SyncModifyResult?, Never>) in
                Task {
                    let value = await push.value
                    if first.claim() { resume.resume(returning: value) }
                }
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                    if first.claim() {
                        push.cancel()
                        resume.resume(returning: nil)
                    }
                }
            }
            if let answer {
                let sent = Dictionary(uniqueKeysWithValues: wires.map { ($0.recordName, $0.payload) })
                for saved in answer.saved where sent[saved.recordName] != nil {
                    guard var record = state.records[saved.recordName] else { continue }
                    record.serverTag = saved.serverTag
                    if record.payload == sent[saved.recordName] { record.pending = false }
                    state.records[saved.recordName] = record
                }
                reached = names.allSatisfy { state.records[$0]?.pending == false }
            }
        }
        state.turningOff = nil
        setEnabled(false)
        return reached
    }

    /// "Remove" in Settings, started by the person, for a device they no longer use: deletes
    /// that device's open tabs, and only if every one of its records is stale (older than
    /// `DeviceTabs.staleAfter`). The one time a device writes another device's records. False,
    /// and nothing changes, for this device itself, a device with any fresh record, or a device
    /// with no records.
    @discardableResult
    public func removeStaleDevice(_ device: String) -> Bool {
        guard state.isActive, device != deviceID else { return false }
        let at = now()
        let records = liveDeviceTabsRecords(of: device)
        guard Self.staleness(of: records, at: at) != nil else { return false }
        for (name, record) in records {
            state.records[name] = deletedDeviceTabs(record, at: at)
        }
        state.clock = clock.last
        persist()
        details.pendingCount = state.pendingCount
        return true
    }

    /// A device whose every open tabs record is stale: what Settings offers to Remove
    /// (`removeStaleDevice`). Named by its kind and when it last wrote, never by a name.
    public struct StaleDevice: Equatable, Sendable, Identifiable {
        /// The device's random sync id, as `removeStaleDevice` takes it.
        public let device: String
        public let kind: SyncDevice
        /// When its newest record was written.
        public let lastUpdated: Date
        public var id: String { device }
    }

    /// The other devices that `removeStaleDevice` would remove now, the most recently seen
    /// first: every one of their live open tabs records reads and is stale. Never this device,
    /// and never a device with a fresh record or a record that doesn't read.
    public func staleDevices() -> [StaleDevice] {
        guard state.isActive else { return [] }
        let at = now()
        var devices: Set<String> = []
        for (_, record) in state.records where record.payload.kind == .deviceTabs && record.payload.isAlive {
            if let device = record.payload.values["device"]?.stringValue, device != deviceID { devices.insert(device) }
        }
        return devices.compactMap { device -> StaleDevice? in
            guard let newest = Self.staleness(of: liveDeviceTabsRecords(of: device), at: at) else { return nil }
            return StaleDevice(device: device, kind: newest.deviceKind, lastUpdated: newest.updatedAt)
        }.sorted { ($0.lastUpdated, $0.device) > ($1.lastUpdated, $1.device) }
    }

    /// The device's live open tabs records, by name.
    private func liveDeviceTabsRecords(of device: String) -> [String: SyncShadowRecord] {
        state.records.filter { _, record in
            record.payload.kind == .deviceTabs && record.payload.isAlive && record.payload.values["device"]?.stringValue == device
        }
    }

    /// The one staleness rule for a device, for `removeStaleDevice` and `staleDevices`: it has
    /// live open tabs records, every one reads, and every one is stale. Its newest record then,
    /// else nil. A record that doesn't read can't show its age, so its device is never stale.
    private static func staleness(of records: [String: SyncShadowRecord], at: Date) -> DeviceTabs? {
        guard !records.isEmpty else { return nil }
        var read: [DeviceTabs] = []
        for (name, record) in records {
            guard let tabs = DeviceTabs(recordName: name, payload: record.payload), tabs.isStale(now: at) else { return nil }
            read.append(tabs)
        }
        return read.max(by: { $0.updatedAt < $1.updatedAt })
    }

    /// The open tabs other devices published, newest first: never this device's own, never a
    /// stale one, never one of a version this build doesn't know.
    public func otherDevicesTabs() -> [DeviceTabs] {
        let at = now()
        return state.records.compactMap { name, record -> DeviceTabs? in
            guard record.payload.kind == .deviceTabs, let tabs = DeviceTabs(recordName: name, payload: record.payload),
                  tabs.device != deviceID, !tabs.isStale(now: at) else { return nil }
            return tabs
        }.sorted { ($0.updatedAt, $0.recordName) > ($1.updatedAt, $1.recordName) }
    }

    /// Blanks the tabs of a deleted device tabs record, keeping their stamp. True when it did.
    @discardableResult
    static func dropDeletedDeviceTabs(_ payload: inout SyncRecordPayload) -> Bool {
        guard payload.kind == .deviceTabs, !payload.isAlive, let tabs = payload.fields["tabs"], tabs.value != .array([]) else { return false }
        payload.fields["tabs"] = SyncField(value: .array([]), stamp: tabs.stamp)
        return true
    }

    // MARK: - Fetch

    private func pullAll(_ outcome: inout SyncCycleOutcome) async throws -> Bool {
        var changed = false
        var restarts = 0
        while true {
            let result: SyncFetchResult
            do {
                result = try await transport.fetchChanges(since: state.transportToken)
            } catch SyncTransportError.changeTokenExpired where restarts < 2 {
                // Merging is idempotent, so fetching everything again is safe.
                restarts += 1
                state.transportToken = nil
                persist()
                continue
            }
            for wire in result.changed where merge(wire) {
                changed = true
                outcome.pulled += 1
            }
            for name in result.deleted {
                guard var record = state.records[name] else { continue }
                if record.pending {
                    record.serverTag = nil
                    state.records[name] = record
                } else {
                    state.records[name] = nil
                    changed = true
                }
            }
            state.transportToken = result.token
            state.clock = clock.last
            persist()
            if !result.moreComing { break }
        }
        return changed
    }

    /// Merges a server copy into the local one. True when the local copy changed.
    @discardableResult
    private func merge(_ wire: SyncWireRecord) -> Bool {
        guard wire.payload.isPlausible(now: now()),
              SyncRecordKind.parse(recordName: wire.recordName).map({ $0.kind == wire.payload.kind }) ?? true else {
            // Never merged, never observed: one crafted record must not stop sync on every Mac.
            quarantinedRecordNames.insert(wire.recordName)
            return false
        }
        if state.records[wire.recordName] == nil, state.records.count >= recordLimit {
            quarantinedRecordNames.insert(wire.recordName)
            return false
        }
        if let latest = wire.payload.latestStamp { clock.observe(latest) }
        guard var record = state.records[wire.recordName] else {
            var payload = wire.payload
            Self.dropDeletedDeviceTabs(&payload)
            state.records[wire.recordName] = SyncShadowRecord(payload: payload, serverTag: wire.serverTag)
            return true
        }
        var merged = SyncRecordPayload.merge(record.payload, wire.payload)
        // A deleted device tabs record keeps no address or title here, from the moment its
        // tombstone is read. Kept locally only: it never makes the record pending, so a reader
        // never writes another device's record.
        let dropped = Self.dropDeletedDeviceTabs(&merged)
        let changed = merged != record.payload
        record.payload = merged
        record.serverTag = wire.serverTag
        record.pending = dropped ? record.pending && merged != wire.payload && record.payload.values["device"]?.stringValue == deviceID
            : merged != wire.payload
        state.records[wire.recordName] = record
        return changed
    }

    // MARK: - Upload

    /// Uploads pending records. True when a conflict merged remote writes in.
    private func pushPending(_ outcome: inout SyncCycleOutcome) async throws -> Bool {
        var mergedRemote = false
        var skipped = Set<String>()
        for _ in 0 ..< 4 {
            let pending = state.records.filter { $0.value.pending && !skipped.contains($0.key) && !isSchemaRejected($0.value.payload.kind) }
                .sorted { $0.key < $1.key }
            let expired = expiredTombstones()
            guard !pending.isEmpty || !expired.isEmpty else { break }
            var conflicts = false
            // A rejected type must not hold every later type behind it.
            var batches = SyncRecordKind.allCases.flatMap { kind in
                let sameKind = pending.filter { $0.value.payload.kind == kind }
                return stride(from: 0, to: sameKind.count, by: Self.batchSize).map {
                    Array(sameKind[$0 ..< min($0 + Self.batchSize, sameKind.count)])
                }
            }
            if batches.isEmpty { batches = [[]] }
            var deletesSent = false
            for batch in batches {
                // A later batch of a kind rejected earlier in this pass waits too.
                if let kind = batch.first?.value.payload.kind, isSchemaRejected(kind) {
                    skipped.formUnion(batch.map(\.key))
                    continue
                }
                let wires = batch.map { SyncWireRecord(recordName: $0.key, payload: $0.value.payload, serverTag: $0.value.serverTag) }
                let deletes = deletesSent ? [] : expired
                let result: SyncModifyResult
                do {
                    result = try await transport.modify(saving: wires, deleting: deletes)
                } catch let error as SyncTransportError where error.isSchemaError {
                    if let kind = batch.first?.value.payload.kind { rejectSchema(of: kind, error) }
                    skipped.formUnion(batch.map(\.key))
                    continue
                }
                deletesSent = true
                let sent = Dictionary(uniqueKeysWithValues: wires.map { ($0.recordName, $0.payload) })
                for saved in result.saved {
                    guard var record = state.records[saved.recordName] else { continue }
                    record.serverTag = saved.serverTag
                    if record.payload == sent[saved.recordName] { record.pending = false }
                    state.records[saved.recordName] = record
                    outcome.pushed += 1
                }
                for name in result.deleted { state.records[name] = nil }
                for (name, error) in result.failures.sorted(by: { $0.key < $1.key }) {
                    switch error {
                    case .serverRecordChanged(let server):
                        if merge(server) { mergedRemote = true }
                        conflicts = true
                    case .unknownItem:
                        if deletes.contains(name) {
                            state.records[name] = nil
                        } else if var record = state.records[name] {
                            record.serverTag = nil
                            state.records[name] = record
                            conflicts = true
                        }
                    case .schemaNotDeployed:
                        if let kind = state.records[name]?.payload.kind { rejectSchema(of: kind, error) }
                        skipped.insert(name)
                    case .zoneNotFound, .userDeletedZone, .notAuthenticated, .quotaExceeded:
                        persist()
                        throw error
                    default:
                        if error.isTransient {
                            persist()
                            throw error
                        }
                        skipped.insert(name)
                        state.lastError = error.message(for: device)
                    }
                }
                state.clock = clock.last
                persist()
            }
            if !conflicts { break }
        }
        return mergedRemote
    }

    private func isSchemaRejected(_ kind: SyncRecordKind) -> Bool {
        guard let rejection = schemaRejections[kind] else { return false }
        return rejection.until > now()
    }

    private func rejectSchema(of kind: SyncRecordKind, _ error: SyncTransportError) {
        schemaRejections[kind] = (now().addingTimeInterval(Self.schemaRetryInterval), error)
    }

    /// A schema rejection still keeping queued records of its kind back.
    private func activeSchemaRejection() -> SyncTransportError? {
        let waiting = Set(state.records.values.filter(\.pending).map(\.payload.kind))
        return schemaRejections.filter { waiting.contains($0.key) && isSchemaRejected($0.key) }
            .min { $0.key.rawValue < $1.key.rawValue }?.value.error
    }

    private func expiredTombstones() -> [String] {
        let cutoff = Int64((now().timeIntervalSince1970 - Self.tombstoneLifetime) * 1000)
        return state.records.filter { _, record in
            guard !record.pending, !record.payload.isAlive, let tombstone = record.payload.tombstone else { return false }
            // Another device's open tabs are never written here, not even to remove an old
            // tombstone: their own device does that.
            if record.payload.kind == .deviceTabs, record.payload.values["device"]?.stringValue != deviceID { return false }
            return tombstone.millis < cutoff
        }.map(\.key).sorted()
    }

    // MARK: - Errors

    /// The zone vanished (reset by another Mac, or a new environment): create
    /// it again and upload every record, tombstones included.
    private func resetZone() {
        state.zoneReady = false
        state.transportToken = nil
        for name in state.records.keys {
            state.records[name]?.serverTag = nil
            state.records[name]?.pending = true
        }
        transport.reset()
        persist()
    }

    private func fail(_ error: SyncTransportError, _ outcome: inout SyncCycleOutcome) {
        outcome.error = error
        details.technicalError = error.technicalDetail
        state.lastError = error.message(for: device)
        switch error {
        case .userDeletedZone:
            // The user removed the data on purpose: never re-upload on our own.
            state.resetServerState()
            state.enabled = false
            persist()
            update(.failed(error.message(for: device)))
        case .notAuthenticated:
            persist()
            update(.signedOut(error.message(for: device)))
        default:
            persist()
            update(error.isTransient || error == .quotaExceeded ? .waiting(error.message(for: device)) : .failed(error.message(for: device)))
        }
    }

    private func update(_ phase: SyncStatusDetails.Phase) {
        details.phase = phase
        details.lastSyncedAt = state.lastSyncedAt
        details.pendingCount = state.pendingCount
        onDetailsChange?(details)
    }

    private func persist() {
        stateStore.save(state)
    }
}

/// The first of two answers wins; the other is dropped.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var answered = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if answered { return false }
        answered = true
        return true
    }
}

/// Set on the main actor once a look returned: its late progress is dropped.
@MainActor
private final class LookFinished: @unchecked Sendable {
    var value = false
}

/// Calls `stalled` once each time nothing new arrives for `timeout` seconds.
private final class LookWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    private var reported = false
    private var task: Task<Void, Never>?

    init(timeout: TimeInterval, stalled: @escaping @Sendable () -> Void) {
        task = Task.detached { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let (since, alreadyReported) = self.state()
                let wait = alreadyReported ? timeout : max(0.01, timeout - Date().timeIntervalSince(since))
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled else { return }
                if self.markStalledIfQuiet(timeout) { stalled() }
            }
        }
    }

    func touch() {
        lock.lock(); defer { lock.unlock() }
        last = Date()
        reported = false
    }

    func stop() { task?.cancel() }

    private func state() -> (Date, Bool) {
        lock.lock(); defer { lock.unlock() }
        return (last, reported)
    }

    private func markStalledIfQuiet(_ timeout: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !reported, Date().timeIntervalSince(last) >= timeout else { return false }
        reported = true
        return true
    }
}
