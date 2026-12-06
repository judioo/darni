import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Security QD-03, at the place it happened: Settings › Profiles (and › Account) in a run
/// that is not the person's own. A transport that records every call stands where
/// CloudKit's would. In a test copy it is never made and nothing is asked, with both panes
/// drawn and every one of the model's ways to iCloud tried; in the person's own run the same
/// pane's look is recorded, so the recorder would have seen the 2026-12-06 read.
@MainActor
final class SettingsTestCopyCloudTests: XCTestCase {
    /// Everything asked of iCloud, in order, and how many transports were made.
    private final class RecordingCloud: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        private var transports = 0

        var calls: [String] { locked { asked } }
        var made: Int { locked { transports } }
        func note(_ call: String) { locked { asked.append(call) } }
        func noteMade() { locked { transports += 1 } }

        private func locked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }

    /// The person's iCloud, as far as a test may have one: a stand-in server behind a
    /// transport that says it is not one (`isStandIn` false, as CloudKit's).
    private final class RecordingTransport: SidebarSyncTransport, SidebarCloudEditing, @unchecked Sendable {
        let cloud: RecordingCloud
        let inner: InMemorySyncTransport

        init(cloud: RecordingCloud, inner: InMemorySyncTransport) {
            self.cloud = cloud
            self.inner = inner
            cloud.noteMade()
        }

        func accountStatus() async -> SyncAccountStatus {
            cloud.note("accountStatus")
            return await inner.accountStatus()
        }

        func prepareZone() async throws {
            cloud.note("prepareZone")
            try await inner.prepareZone()
        }

        func fetchChanges(since token: Data?) async throws -> SyncFetchResult {
            cloud.note("fetchChanges")
            return try await inner.fetchChanges(since: token)
        }

        func modify(saving records: [SyncWireRecord], deleting names: [String]) async throws -> SyncModifyResult {
            cloud.note("modify")
            return try await inner.modify(saving: records, deleting: names)
        }

        func readAllRecords(progress: @escaping @Sendable (Int) -> Void) async throws -> [SyncWireRecord]? {
            cloud.note("readAllRecords")
            return try await inner.readAllRecords(progress: progress)
        }

        func deleteZone() async throws {
            cloud.note("deleteZone")
            try await inner.deleteZone()
        }

        func saveExisting(_ records: [SyncWireRecord]) async throws -> SyncModifyResult {
            cloud.note("saveExisting")
            return try await inner.saveExisting(records)
        }
    }

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qd-03-settings-\(UUID().uuidString)", isDirectory: true)
    private var windows: [NSWindow] = []
    private var models: [BrowserViewModel] = []
    private var schedulers: [SidebarSyncScheduler] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        schedulers.forEach { $0.stop() }
        models.forEach { $0.persistence.stop() }
        AccessibilityTree.setAssistiveClient(false)
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    /// A bundle signed for iCloud, as a QA copy is.
    private static let entitled: (String) -> Any? = { key in
        switch key {
        case "com.apple.developer.icloud-container-identifiers": return [CloudKitSyncAvailability.defaultContainerIdentifier]
        case "com.apple.developer.icloud-services": return ["CloudKit"]
        default: return nil
        }
    }

    /// The model as the app makes it, with its engine from the app's own factory: only whose
    /// run it is differs between the two tests.
    private func makeModel(personsOwnRun: Bool) -> (BrowserViewModel, RecordingCloud) {
        let cloud = RecordingCloud()
        let server = InMemorySyncServer()
        let engine = CloudKitSyncAvailability.makeEngine(
            stateFileURL: folder.appendingPathComponent(personsOwnRun ? "own-sync-state.json" : "sync-state.json"),
            availability: CloudKitSyncAvailability.check(configuredContainer: CloudKitSyncAvailability.defaultContainerIdentifier,
                                                         personsOwnRun: personsOwnRun, entitlement: Self.entitled),
            makeTransport: { _ in RecordingTransport(cloud: cloud, inner: server.transport(account: "the-person")) })
        if let scheduler = engine as? SidebarSyncScheduler {
            // Only the poll loop waits (until stopped), as in ProfilesICloudSyncTests.
            scheduler.sleeper = { delay in
                if delay >= SidebarSyncScheduler.pollInterval { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
            }
            schedulers.append(scheduler)
        }
        let model = BrowserViewModel(persistence: SidebarFilePersistence(fileURL: folder.appendingPathComponent("sidebar.json")),
                                     syncEngine: engine, faviconStore: FaviconStore(directory: nil))
        model.externalLinkDefaults = UserDefaults(suiteName: "qd-03-settings-\(UUID().uuidString)")!
        model.finishFirstRunOnboarding()
        models.append(model)
        return (model, cloud)
    }

    /// Draws a pane in a window off every screen, and lets its `onAppear` run.
    @discardableResult
    private func show<Pane: View>(_ pane: Pane) -> NSWindow {
        _ = NSApplication.shared
        AccessibilityTree.setAssistiveClient(true)
        let size = SettingsMetrics.windowSize
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: pane.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView?.addSubview(host)
        host.layoutSubtreeIfNeeded()
        windows.append(window)
        TestWait.forMainQueue(turns: 3)
        return window
    }

    /// Every word the window offers accessibility: what a person reads in it.
    private func words(in window: NSWindow) -> [String] {
        var found: [String] = []
        // By selector: SwiftUI's accessibility nodes answer these without declaring the protocol.
        func string(_ node: AnyObject, _ name: String) -> String? {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue() as? String
        }
        func walk(_ node: AnyObject, _ depth: Int) {
            guard depth < 40, found.count < 5000 else { return }
            for name in ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"] {
                if let text = string(node, name), !text.isEmpty { found.append(text) }
            }
            for child in (node.accessibilityChildren?() as [Any]?) ?? [] { walk(child as AnyObject, depth + 1) }
        }
        if let root = window.contentView { walk(root, 0) }
        return found
    }

    private func says(_ window: NSWindow, _ text: String) -> Bool {
        words(in: window).contains { $0.contains(text) }
    }

    /// A folder with nothing of Arc's: drawing the Account pane never reads the person's Arc.
    private var noArc: URL { folder.appendingPathComponent("no-arc", isDirectory: true) }

    // MARK: A test copy

    func testTheProfilesAndAccountPanesAskICloudNothingInATestCopy() {
        let before = CloudKitActivity.count
        let (model, cloud) = makeModel(personsOwnRun: false)
        XCTAssertTrue(model.syncEngine is UnavailableSyncEngine)
        XCTAssertNil(model.syncControl)
        XCTAssertEqual(model.syncUnavailableText?.headline, CloudKitSyncAvailability.testCopyMessage)

        let profiles = show(ProfilesSettingsPane(model: model))
        XCTAssertTrue(TestWait.until("the Profiles pane says it is a test copy", timeout: 10) {
            self.says(profiles, CloudKitSyncAvailability.testCopyMessage)
        })
        let account = show(AccountSettingsPane(model: model, arcApplicationSupport: noArc))
        XCTAssertTrue(TestWait.until("the Account pane says it is a test copy", timeout: 10) {
            self.says(account, CloudKitSyncAvailability.testCopyMessage)
        })
        // Long enough for the look each pane started on appearing before the fix.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        for (name, window) in [("Profiles", profiles), ("Account", account)] {
            for text in [ProfileCloudText.cloudOnlySection, "Looking at iCloud", "Sidebar in iCloud", "Look at iCloud again"] {
                XCTAssertFalse(says(window, text), "the \(name) pane shows '\(text)' in a test copy")
            }
            XCTAssertFalse(says(window, CloudKitSyncAvailability.unavailableMessage), "the \(name) pane blames the build")
        }

        // Every way the model has to iCloud, as the panes' controls call them.
        model.setSyncEnabled(true)
        model.putInICloud(model.store.activeProfileID)
        model.checkCloudSidebar()
        model.chooseCloudSidebarAfterLooking(.useCloud)
        model.chooseCloudSidebarAfterLooking(.replaceCloud)
        model.deleteCloudSidebar()
        model.saveCloudCopy()
        model.syncNow()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        XCTAssertEqual(cloud.made, 0, "no transport was made: nothing holds a container")
        XCTAssertEqual(cloud.calls, [], "nothing was asked of iCloud")
        XCTAssertEqual(CloudKitActivity.count, before, "nothing reached CloudKit")
        XCTAssertEqual(model.cloudLook, .idle)
        XCTAssertNil(model.cloudDetection)
        XCTAssertFalse(model.syncSwitchIsOn)
        XCTAssertFalse(model.isSyncEnabled)
        XCTAssertEqual(model.cloudPresence(of: model.store.activeProfileID), .unknown(CloudKitSyncAvailability.testCopyMessage))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sync-state.json").path), "no sync state was written")
    }

    // MARK: The control

    /// The same pane in the person's own run looks at iCloud as it appears: the account, then
    /// the zone. That is the read a QA copy made on 2026-12-06, and the recorder sees it.
    func testTheSamePaneLooksAtICloudInThePersonsOwnRun() {
        let (model, cloud) = makeModel(personsOwnRun: true)
        XCTAssertNotNil(model.syncControl)
        XCTAssertNil(model.syncUnavailableText)
        XCTAssertEqual(cloud.made, 1)
        XCTAssertEqual(cloud.calls, [], "nothing is asked before a pane opens: sync is off")

        let profiles = show(ProfilesSettingsPane(model: model))
        XCTAssertTrue(TestWait.until("the pane's look read the zone", timeout: 15) {
            cloud.calls.contains("readAllRecords") && !model.isCheckingCloud
        })
        XCTAssertEqual(Array(cloud.calls.prefix(2)), ["accountStatus", "readAllRecords"])
        XCTAssertNotNil(model.cloudDetection)
        XCTAssertFalse(says(profiles, CloudKitSyncAvailability.testCopyMessage))
        XCTAssertTrue(says(profiles, ProfileCloudText.cloudOnlySection), "the list's iCloud section is drawn")
    }
}
