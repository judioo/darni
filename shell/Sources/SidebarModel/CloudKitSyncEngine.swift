import Foundation
import Security

/// Decides whether this run may touch CloudKit. `CKContainer` traps when the
/// process lacks the iCloud entitlement, so nothing CloudKit is created
/// unless the running code signature carries it for the container the bundle
/// names (docs/ICLOUD-SETUP.md). SwiftPM, `swift test` and ad-hoc bundles never do.
///
/// A run that is not the person's own (`PersonalResource.iCloudSync`, the one rule: QA on
/// `REARC_DATA_DIR`, the self-test, a launch probe, the bench, a test) never does
/// either, whatever its signature says (security QD-03). A QA copy carries the
/// shipped bundle's identifier and entitlement, and the Mac it runs on is signed in
/// to the person's iCloud: on 2026-12-06 such a copy's Settings › Profiles read the
/// person's sidebar zone. The rule is asked first, before the signature is read, and
/// `CloudKitSyncTransport` holds it again for itself.
public enum CloudKitSyncAvailability {
    #if DARNI_NO_CLOUDKIT
    /// An iOS build with sync compiled out names no container at all, so its binary doesn't
    /// carry the name (ios/scripts/build-helpers.sh, sync_build_settings).
    public static let defaultContainerIdentifier = ""
    #else
    public static let defaultContainerIdentifier = "iCloud.com.rearc.browser"
    #endif
    /// Info.plist key the bundle scripts write when REARC_ICLOUD_CONTAINER is set.
    public static let infoPlistKey = "ReArcICloudContainer"
    public static let unavailableMessage = "iCloud sync unavailable in this build"
    /// What Settings says in a run that is not the person's own.
    public static let testCopyMessage = "iCloud sync is not available in this test copy"
    /// The reason such a run's engine gives.
    public static let testCopyReason = "\(testCopyMessage)."

    public enum Availability: Equatable, Sendable {
        case available(containerIdentifier: String)
        case unavailable(reason: String)
    }

    /// Pure check: whose run this is, then the bundle's configured container, then
    /// the entitlements that make CloudKit usable for it. `personsOwnRun` has no
    /// default: a caller says whose run it is.
    public static func check(configuredContainer: String?, personsOwnRun: Bool, entitlement: (String) -> Any?) -> Availability {
        guard personsOwnRun else { return .unavailable(reason: testCopyReason) }
        guard let container = configuredContainer, !container.isEmpty else {
            return .unavailable(reason: "\(unavailableMessage) (no iCloud container configured).")
        }
        let containers = entitlement("com.apple.developer.icloud-container-identifiers") as? [String] ?? []
        guard containers.contains(container) else {
            return .unavailable(reason: "\(unavailableMessage) (not signed with the \(container) entitlement).")
        }
        let services = entitlement("com.apple.developer.icloud-services") as? [String] ?? []
        guard services.contains("CloudKit") else {
            return .unavailable(reason: "\(unavailableMessage) (CloudKit service not entitled).")
        }
        return .available(containerIdentifier: container)
    }

    public static var current: Availability {
        let configured = Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String
        return check(configuredContainer: configured, personsOwnRun: PersonalResource.iCloudSync.isPersons, entitlement: signedEntitlement)
    }

    public static var hasCloudKitEntitlement: Bool {
        if case .available = current { return true }
        return false
    }

    public static func unavailableReasonIfNeeded() -> String? {
        if case .unavailable(let reason) = current { return reason }
        return nil
    }

    /// An entitlement of the running process's code signature.
    ///
    /// iOS has no API that reads the app's own entitlements, so there this answers nothing and
    /// sync stays unavailable. The iOS app gets its own answer when it turns sync on
    /// (docs/IOS-APPS.md, milestone 5).
    public static func signedEntitlement(_ key: String) -> Any? {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(kCFAllocatorDefault) else { return nil }
        return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        #else
        return nil
        #endif
    }

    /// The app's sync engine: inert `UnavailableSyncEngine` unless this is the person's
    /// own run of an entitled build. `availability` and `makeTransport` are the tests'
    /// way in: the transport is made only for `.available`, with the container's name.
    @MainActor
    public static func makeEngine(stateFileURL: URL? = nil, deviceID: UUID = SyncDeviceIdentity.persistedDeviceID, initialState: SidebarSyncState? = nil,
                                  availability: Availability = current, makeTransport: ((String) -> SidebarSyncTransport)? = nil) -> SyncEngine {
        switch availability {
        case .unavailable(let reason):
            return UnavailableSyncEngine(reason: reason)
        case .available(let container):
            let transport: SidebarSyncTransport
            if let makeTransport {
                transport = makeTransport(container)
            } else {
                #if canImport(CloudKit) && !DARNI_NO_CLOUDKIT
                transport = CloudKitSyncTransport(containerIdentifier: container)
                #else
                return UnavailableSyncEngine(reason: "\(unavailableMessage) (CloudKit missing).")
                #endif
            }
            let fileURL = stateFileURL ?? SidebarFilePersistence.defaultFileURL
                .deletingLastPathComponent().appendingPathComponent(SidebarSyncStateFile.fileName)
            let coordinator = SidebarSyncCoordinator(
                transport: transport,
                stateStore: SidebarSyncStateFile(fileURL: fileURL),
                deviceID: deviceID.uuidString.lowercased(),
                initialState: initialState
            )
            return SidebarSyncScheduler(coordinator: coordinator)
        }
    }
}

/// What Settings says where sync cannot run. The Account pane's Sync Sidebar box and
/// the Profiles pane's iCloud row say the same words, so they are written once.
public struct SyncUnavailableText: Equatable, Sendable {
    /// The line beside the struck-out cloud.
    public let headline: String
    /// The technical reason, when it says more than the headline.
    public let detail: String?
    /// Where sidebar changes stay, in a few words (the Profiles row's second line).
    public let place: String
    /// The paragraph under the Account pane's hairline.
    public let note: String

    public init(reason: String) {
        if reason == CloudKitSyncAvailability.testCopyReason {
            headline = CloudKitSyncAvailability.testCopyMessage
            detail = nil
            place = "Sidebar changes stay in this copy."
            note = "A test copy of Darni never reads or changes what is in iCloud. Sidebar changes stay in this copy's own folder."
        } else {
            headline = CloudKitSyncAvailability.unavailableMessage
            detail = reason == CloudKitSyncAvailability.unavailableMessage ? nil : reason
            place = "Sidebar changes stay on this Mac."
            note = "Sidebar changes stay on this Mac. Signing Darni with an iCloud container is described in docs/ICLOUD-SETUP.md."
        }
    }
}

/// How often this process reached for CloudKit: a container made, and every call on
/// one. `CloudKitSyncTransport` is the only code that touches CloudKit and counts
/// here before it does. The self-test reads it: a run that is not the person's own
/// ends with 0 (security QD-03).
public enum CloudKitActivity {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counted = 0

    public static var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return counted
    }

    static func note() {
        lock.lock()
        defer { lock.unlock() }
        counted += 1
    }
}
