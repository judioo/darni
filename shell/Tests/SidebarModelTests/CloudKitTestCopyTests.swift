import XCTest
@testable import SidebarModel
#if canImport(CloudKit)
import CloudKit
#endif

/// Security QD-03: a run that is not the person's own makes no CloudKit call at all. On
/// 2026-12-06 a QA copy (the shipped bundle's identifier and entitlement, on `REARC_DATA_DIR`)
/// read the person's sidebar zone when its Settings › Profiles opened: an account status and
/// 14 batches. The rule is `ShellDataLocation.isOverridden`, asked in two places: the gate
/// (`CloudKitSyncAvailability`), so no transport is made, and the transport itself, so one
/// made anyway has no container.
@MainActor
final class CloudKitTestCopyTests: XCTestCase {
    private let container = CloudKitSyncAvailability.defaultContainerIdentifier

    /// A bundle signed for iCloud, as a QA copy is.
    private var entitled: (String) -> Any? {
        let container = container
        return { key in
            switch key {
            case "com.apple.developer.icloud-container-identifiers": return [container]
            case "com.apple.developer.icloud-services": return ["CloudKit"]
            default: return nil
            }
        }
    }

    private func scratchFile(_ name: String = "sync-state.json") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("qd-03-\(UUID().uuidString)", isDirectory: true).appendingPathComponent(name)
    }

    // MARK: The gate

    func testATestProcessIsNotThePersonsOwnRun() {
        XCTAssertTrue(ShellDataLocation.isOverridden)
        XCTAssertEqual(CloudKitSyncAvailability.current, .unavailable(reason: CloudKitSyncAvailability.testCopyReason))
        XCTAssertFalse(CloudKitSyncAvailability.hasCloudKitEntitlement)
        XCTAssertEqual(CloudKitSyncAvailability.unavailableReasonIfNeeded(), CloudKitSyncAvailability.testCopyReason)
    }

    func testAnEntitledBundleIsUnavailableInARunThatIsNotThePersonsOwn() {
        XCTAssertEqual(CloudKitSyncAvailability.check(configuredContainer: container, personsOwnRun: false, entitlement: entitled),
                       .unavailable(reason: CloudKitSyncAvailability.testCopyReason))
        XCTAssertEqual(CloudKitSyncAvailability.check(configuredContainer: container, personsOwnRun: true, entitlement: entitled),
                       .available(containerIdentifier: container), "the same bundle in the person's own run")
    }

    /// Whose run it is comes first: the signature is not even read.
    func testTheRunIsAskedBeforeTheSignature() {
        var asked: [String] = []
        let availability = CloudKitSyncAvailability.check(configuredContainer: container, personsOwnRun: false) { key in
            asked.append(key)
            return nil
        }
        XCTAssertEqual(availability, .unavailable(reason: CloudKitSyncAvailability.testCopyReason))
        XCTAssertEqual(asked, [])
    }

    /// Every launch `ShellDataLocation` gives a folder that is not the person's: QA on
    /// `REARC_DATA_DIR`, the self-test, a launch probe, the bench, another engine folder, a test.
    func testEveryKindOfRunThatIsNotThePersonsOwnIsRefused() {
        let runs: [(name: String, arguments: [String], environment: [String: String], test: Bool)] = [
            ("QA on REARC_DATA_DIR", [], [ShellDataLocation.environmentKey: "/tmp/qd-03-qa"], false),
            ("the self-test", [ShellDataLocation.selfTestFlag], [:], false),
            ("a self-test cold launch", ["--rearc-selftest-cold=1"], [:], false),
            ("a launch probe", [ShellDataLocation.launchProbeFlagPrefix + "/tmp/r"], [:], false),
            ("the bench", [ShellDataLocation.benchFlag], [:], false),
            ("another engine folder", ["--user-data-dir=/tmp/qd-03-profile"], [:], false),
            ("a test process", [], [:], true),
        ]
        for run in runs {
            let place = ShellDataLocation.place(arguments: ["Darni"] + run.arguments, environment: run.environment, honoursOverride: true, testProcess: run.test)
            XCTAssertNotEqual(place, .person, run.name)
            XCTAssertEqual(CloudKitSyncAvailability.check(configuredContainer: container, personsOwnRun: place == .person, entitlement: entitled),
                           .unavailable(reason: CloudKitSyncAvailability.testCopyReason), run.name)
        }
        // The person's own launch, and a shipped bundle whatever it is given, are theirs.
        let own = ShellDataLocation.place(arguments: ["Darni"], environment: [:], honoursOverride: true, testProcess: false)
        let shipped = ShellDataLocation.place(arguments: ["Darni", ShellDataLocation.selfTestFlag],
                                              environment: [ShellDataLocation.environmentKey: "/tmp/x"], honoursOverride: false, testProcess: false)
        for place in [own, shipped] {
            XCTAssertEqual(place, .person)
            XCTAssertEqual(CloudKitSyncAvailability.check(configuredContainer: container, personsOwnRun: place == .person, entitlement: entitled),
                           .available(containerIdentifier: container))
        }
    }

    // MARK: No transport is made

    /// The engine of a run that is not the person's own is the inert one: the transport is
    /// never asked for, so no container exists, and no sync state file is made.
    func testNoTransportIsMadeForARunThatIsNotThePersonsOwn() {
        let server = InMemorySyncServer()
        var made: [String] = []
        let file = scratchFile()
        let engine = CloudKitSyncAvailability.makeEngine(
            stateFileURL: file,
            availability: CloudKitSyncAvailability.check(configuredContainer: container, personsOwnRun: false, entitlement: entitled),
            makeTransport: { container in
                made.append(container)
                return server.transport(account: "the-person")
            })
        XCTAssertTrue(engine is UnavailableSyncEngine)
        XCTAssertEqual(engine.status, .unavailable(reason: CloudKitSyncAvailability.testCopyReason))
        XCTAssertNil(engine as? SyncControlling, "nothing to switch on, look with or sync")
        XCTAssertEqual(made, [], "no transport, so no container")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// The control: the same call in the person's own run makes the transport, once, for the
    /// container the bundle names. So the recorder above would have seen one.
    func testThePersonsOwnRunMakesTheTransportOnce() {
        let server = InMemorySyncServer()
        var made: [String] = []
        let engine = CloudKitSyncAvailability.makeEngine(
            stateFileURL: scratchFile(),
            availability: CloudKitSyncAvailability.check(configuredContainer: container, personsOwnRun: true, entitlement: entitled),
            makeTransport: { container in
                made.append(container)
                return server.transport(account: "the-person")
            })
        XCTAssertTrue(engine is SidebarSyncScheduler)
        XCTAssertEqual(made, [container])
        (engine as? SidebarSyncScheduler)?.stop()
    }

    /// The app's own engine, made as `BrowserViewModel` makes it, in this test process.
    func testTheAppsEngineIsInertHere() {
        let before = CloudKitActivity.count
        let engine = CloudKitSyncAvailability.makeEngine(stateFileURL: scratchFile())
        XCTAssertEqual(engine.status, .unavailable(reason: CloudKitSyncAvailability.testCopyReason))
        XCTAssertEqual(CloudKitActivity.count, before)
    }

    // MARK: The transport itself

    #if canImport(CloudKit)
    /// `CloudKitSyncTransport` is the only code that imports CloudKit. Made in a run that is
    /// not the person's own, by a caller that never asked the gate, it has no container
    /// (`CKContainer` would trap this unentitled test process) and every call is refused with
    /// nothing asked of CloudKit: nothing counted, nothing logged.
    func testACloudKitTransportMadeAnywayReachesNothing() async {
        let before = CloudKitActivity.count
        let transport = CloudKitSyncTransport(containerIdentifier: container)
        XCTAssertFalse(transport.reachesCloudKit)
        let log = Lines()
        transport.accessLog = { log.add($0) }

        let account = await transport.accountStatus()
        XCTAssertEqual(account, .couldNotDetermine)
        let wire = SyncWireRecord(recordName: "space-1", payload: SyncRecordPayload(kind: .space, fields: [:]), serverTag: Data([1]))
        await assertRefused("prepareZone") { try await transport.prepareZone() }
        await assertRefused("fetchChanges") { _ = try await transport.fetchChanges(since: nil) }
        await assertRefused("modify") { _ = try await transport.modify(saving: [wire], deleting: ["gone"]) }
        await assertRefused("readAllRecords") { _ = try await transport.readAllRecords { _ in } }
        await assertRefused("deleteZone") { try await transport.deleteZone() }
        await assertRefused("saveExisting") { _ = try await transport.saveExisting([wire]) }
        transport.reset()

        XCTAssertEqual(log.all, [], "a line is logged only for a call that reaches iCloud")
        XCTAssertEqual(CloudKitActivity.count, before, "nothing reached CloudKit")
    }

    /// What Settings' look, a sync and Delete iCloud Content make of such a transport: nothing
    /// read, nothing changed, and words for the person rather than a crash.
    func testALookASyncAndADeleteThroughSuchATransportReadNothing() async {
        let before = CloudKitActivity.count
        let transport = CloudKitSyncTransport(containerIdentifier: container)
        var state = SidebarSyncState()
        state.enabled = true
        state.decision = .user
        let coordinator = SidebarSyncCoordinator(transport: transport, stateStore: InMemorySyncStateStore(state), deviceID: "qd-03")
        let store = SidebarStore()
        coordinator.host = store
        let detection = await coordinator.detectCloudSidebar { _ in }
        guard case .unreachable = detection else { return XCTFail("a look found \(detection)") }
        _ = await coordinator.sync()
        do {
            try await coordinator.deleteCloudSidebar()
            XCTFail("Delete iCloud Content went through")
        } catch {}
        XCTAssertEqual(CloudKitActivity.count, before)
    }

    /// A transport the person's own run would make is told so by the same default the gate
    /// reads, and the sync coordinator asks the same: the one rule for whose run this is
    /// (`PersonalResource.iCloudSync`, pinned in PersonalResourceTests). They cannot part.
    func testTheTransportAndTheGateReadTheSameRule() throws {
        let source = try String(contentsOf: Self.sources.appendingPathComponent("Sync/CloudKitSyncTransport.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("personsOwnRun: Bool = PersonalResource.iCloudSync.isPersons"))
        let gate = try String(contentsOf: Self.sources.appendingPathComponent("CloudKitSyncEngine.swift"), encoding: .utf8)
        XCTAssertTrue(gate.contains("personsOwnRun: PersonalResource.iCloudSync.isPersons"))
        let coordinator = try String(contentsOf: Self.sources.appendingPathComponent("Sync/SidebarSyncCoordinator.swift"), encoding: .utf8)
        XCTAssertTrue(coordinator.contains("var isPersonsOwnRun = PersonalResource.iCloudSync.isPersons"))
        for text in [source, gate, coordinator] {
            XCTAssertFalse(text.contains("personsOwnRun: Bool = !ShellDataLocation.isOverridden"), "the old rule is gone")
        }
    }

    private func assertRefused(_ name: String, _ call: () async throws -> Void) async {
        do {
            try await call()
            XCTFail("\(name) was not refused")
        } catch {
            XCTAssertEqual(error as? SyncTransportError, CloudKitSyncTransport.refusedError, name)
        }
    }
    #endif

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) {
            lock.lock()
            lines.append(line)
            lock.unlock()
        }
        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return lines
        }
    }

    // MARK: CloudKit stays in one file

    private static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/SidebarModel", isDirectory: true)

    /// The rule holds for the whole app because one file can reach CloudKit, and everything
    /// in it that does goes through `cloud`, which a run that is not the person's own lacks.
    func testOnlyTheTransportImportsCloudKitAndItHoldsNoOtherContainer() throws {
        let shell = Self.sources.deletingLastPathComponent()
        var importers: [String] = [], read = 0
        for case let file as URL in FileManager.default.enumerator(at: shell, includingPropertiesForKeys: nil)! where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            read += 1
            if text.range(of: #"(?m)^\s*(@preconcurrency\s+)?import\s+(\w+\s+)?CloudKit\b"#, options: .regularExpression) != nil {
                importers.append(file.lastPathComponent)
            }
        }
        XCTAssertGreaterThan(read, 300, "the shell's sources were read")
        XCTAssertEqual(importers, ["CloudKitSyncTransport.swift"])
        let transport = try String(contentsOf: Self.sources.appendingPathComponent("Sync/CloudKitSyncTransport.swift"), encoding: .utf8)
        XCTAssertEqual(transport.components(separatedBy: "CKContainer(").count - 1, 1, "one container, made in init behind the rule")
        XCTAssertEqual(transport.components(separatedBy: "CKSyncEngine(").count - 1, 1, "one sync engine, made from the database `reach` gave")
        XCTAssertFalse(transport.contains("CKContainer.default()"))
    }

    // MARK: What Settings says

    func testATestCopySaysSoInItsOwnWords() {
        let text = SyncUnavailableText(reason: CloudKitSyncAvailability.testCopyReason)
        XCTAssertEqual(text.headline, "iCloud sync is not available in this test copy")
        XCTAssertNil(text.detail)
        XCTAssertTrue(text.note.contains("never reads or changes what is in iCloud"))
        XCTAssertFalse(text.note.contains("ICLOUD-SETUP"), "signing would not make a test copy sync")
        XCTAssertEqual(text.place, "Sidebar changes stay in this copy.")
    }

    func testAnUnentitledBuildKeepsItsWords() {
        let reason = "\(CloudKitSyncAvailability.unavailableMessage) (no iCloud container configured)."
        let text = SyncUnavailableText(reason: reason)
        XCTAssertEqual(text.headline, CloudKitSyncAvailability.unavailableMessage)
        XCTAssertEqual(text.detail, reason)
        XCTAssertTrue(text.note.contains("docs/ICLOUD-SETUP.md"))
        XCTAssertNil(SyncUnavailableText(reason: CloudKitSyncAvailability.unavailableMessage).detail)
    }
}
