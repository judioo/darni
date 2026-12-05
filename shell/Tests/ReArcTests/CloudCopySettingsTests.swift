import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Settings › Account's "Save a Copy of What's in iCloud" (security/PRE-mac-icloud-save-a-copy.md):
/// what the button does through the model, and what its rows show. Everything runs against
/// `InMemorySyncServer`, and every file is in a folder of the test's own.
@MainActor
final class CloudCopySettingsTests: XCTestCase {
    private var folder: URL!
    private var server: InMemorySyncServer!
    private var sidebarFile: URL { folder.appendingPathComponent("sidebar.json") }

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-copy-settings-\(UUID().uuidString)", isDirectory: true)
        server = InMemorySyncServer()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Up to 10 s: the whole suite in parallel can hold the main actor for seconds.
    private func settle(_ until: () -> Bool) async {
        for _ in 0 ..< 2000 where !until() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    private func model(on: Bool, account: String? = "fixture") -> (BrowserViewModel, SidebarSyncScheduler) {
        var state = SidebarSyncState()
        state.enabled = on
        state.decision = on ? .user : nil
        let coordinator = SidebarSyncCoordinator(transport: server.transport(account: account), stateStore: InMemorySyncStateStore(state), deviceID: "A")
        let scheduler = SidebarSyncScheduler(coordinator: coordinator)
        // Edits and "Sync now" run at once; only the poll loop waits (until stopped).
        scheduler.sleeper = { delay in
            if delay >= SidebarSyncScheduler.pollInterval { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
        }
        let model = BrowserViewModel(persistence: SidebarFilePersistence(fileURL: sidebarFile), syncEngine: scheduler,
                                     faviconStore: FaviconStore(directory: nil))
        model.finishFirstRunOnboarding()
        addTeardownBlock { @MainActor in
            scheduler.stop()
            model.persistence.stop()
        }
        return (model, scheduler)
    }

    /// A syncing Mac whose sidebar is in iCloud: a pinned tab with a title and an address
    /// nothing may show.
    private func syncingModel() async -> (BrowserViewModel, SidebarSyncScheduler) {
        let (model, scheduler) = model(on: true)
        _ = model.store.addTab(kind: .pinned, title: "Secret Docs", url: URL(string: "https://docs.secret.test/plan")!, in: model.store.spaces[0].id)
        for _ in 0 ..< 20 {
            scheduler.coordinator.captureLocalChanges()
            await scheduler.runCycle()
            if scheduler.coordinator.state.pendingCount == 0, !server.records(account: "fixture").isEmpty { break }
        }
        XCTAssertEqual(scheduler.coordinator.state.pendingCount, 0)
        XCTAssertTrue(server.records(account: "fixture").values.contains { $0.payload.values["title"] == .string("Secret Docs") })
        return (model, scheduler)
    }

    private func save(_ model: BrowserViewModel) async {
        model.saveCloudCopy()
        await settle { !model.cloudCopy.isSaving }
    }

    // MARK: - The model

    func testSavingKeepsOneFileSaysACountAndWritesNothingToICloud() async throws {
        let (model, _) = await syncingModel()
        let before = server.records(account: "fixture")
        let writes = (server.modifyCount, server.existingSaveCount, server.zoneCreations, server.zoneDeletions)
        let sidebar = model.store.makeSnapshot()
        XCTAssertTrue(model.canSaveCloudCopy)
        XCTAssertEqual(model.cloudCopies, [])

        model.saveCloudCopy()
        XCTAssertTrue(model.cloudCopy.isSaving)
        XCTAssertFalse(model.canSaveCloudCopy, "one at a time")
        await settle { !model.cloudCopy.isSaving }

        XCTAssertEqual(model.cloudCopy, .saved(before.count))
        XCTAssertEqual(CloudSidebarCopy.savedText(before.count), "Saved a copy of \(before.count) items from iCloud.")
        let copies = model.cloudCopies
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(copies[0].url.deletingLastPathComponent().standardizedFileURL, SidebarBackup.folder(besides: sidebarFile).standardizedFileURL)
        XCTAssertEqual(try SidebarBackup.readCloudCopy(at: copies[0].url).records, before.values.sorted { $0.recordName < $1.recordName })
        XCTAssertEqual(server.records(account: "fixture"), before, "iCloud is as it was")
        XCTAssertTrue(writes == (server.modifyCount, server.existingSaveCount, server.zoneCreations, server.zoneDeletions))
        XCTAssertEqual(model.store.makeSnapshot(), sidebar, "and so is the sidebar")
        XCTAssertNil(model.syncCloudChoice, "it asks nothing")
        XCTAssertTrue(model.isSyncEnabled)
    }

    func testWithSyncOffNothingIsReadAndNoFileIsMade() async throws {
        let (other, _) = await syncingModel()
        _ = other
        let (model, _) = model(on: false)
        let reads = server.readCount
        XCTAssertFalse(model.canSaveCloudCopy, "the button is off")

        await save(model)
        XCTAssertEqual(model.cloudCopy, .failed(CloudSidebarCopy.syncOffNote))
        XCTAssertEqual(server.readCount, reads, "iCloud was not read")
        XCTAssertEqual(model.cloudCopies, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: SidebarBackup.folder(besides: sidebarFile).path))
    }

    func testSignedOutSaysSoAndNoFileIsMade() async throws {
        let (model, _) = model(on: true, account: nil)
        await save(model)
        guard case .failed(let message) = model.cloudCopy else { return XCTFail("\(model.cloudCopy)") }
        XCTAssertEqual(message, "Sign in to iCloud in System Settings to sync your sidebar.")
        XCTAssertEqual(model.cloudCopies, [])
    }

    func testThreeAreKeptAndDeleteRemovesOne() async throws {
        let (model, scheduler) = await syncingModel()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        scheduler.coordinator.now = { clock }
        var names: [String] = []
        for _ in 0 ..< 4 {
            clock += 60
            await save(model)
            names.append(try XCTUnwrap(model.cloudCopies.first).id)
        }
        XCTAssertEqual(model.cloudCopies.map(\.id), names.suffix(3).reversed(), "the newest three, newest first")

        model.deleteCloudCopy(model.cloudCopies[1])
        XCTAssertEqual(model.cloudCopies.map(\.id), [names[3], names[1]])
        XCTAssertEqual(server.records(account: "fixture").isEmpty, false, "deleting a copy is this Mac's alone")
    }

    // MARK: - The rows

    /// Every text VoiceOver would read under `root`: labels and values.
    private func texts(in root: Any, depth: Int = 0) -> [String] {
        guard depth < 30 else { return [] }
        let node = root as AnyObject
        var found = [node.accessibilityLabel?() as String?, DarniMenuTesting.value(of: node)].compactMap { $0 }.filter { !$0.isEmpty }
        for child in (node.accessibilityChildren?() as [Any]?) ?? [] { found += texts(in: child, depth: depth + 1) }
        return found
    }

    private func mount(_ model: BrowserViewModel, delete: @escaping (SidebarBackup.CloudCopyFile) -> Void = { _ in }) -> NSView {
        DarniMenuTesting.mount(CloudCopyRows(model: model, delete: delete).padding(16), size: NSSize(width: 339, height: 400), test: self)
    }

    func testTheRowsShowWhenAndHowManyAndNeverWhat() async throws {
        let (model, _) = await syncingModel()
        await save(model)
        let file = try XCTUnwrap(model.cloudCopies.first)
        var asked: [SidebarBackup.CloudCopyFile] = []
        let host = mount(model) { asked.append($0) }

        let button = try XCTUnwrap(AccessibilityTree.element(labelled: CloudSidebarCopy.button, in: host, maxDepth: 30))
        XCTAssertEqual(CloudSidebarCopy.button, "Save a Copy of What's in iCloud")
        XCTAssertEqual(button.isAccessibilityEnabled?(), true)
        let shown = texts(in: host)
        guard case .saved(let count) = model.cloudCopy else { return XCTFail("\(model.cloudCopy)") }
        XCTAssertTrue(shown.contains(CloudSidebarCopy.savedText(count)), "\(shown)")
        XCTAssertTrue(shown.contains(CloudCopyRows.savedText(file)), "the copy's row says when it was saved: \(shown)")
        XCTAssertTrue(shown.contains(CloudSidebarCopy.keptText(backupFolder: model.sidebarBackupFolderName)))
        for text in shown {
            XCTAssertFalse(text.localizedCaseInsensitiveContains("secret"), "a title or an address is shown: \(text)")
        }

        // Delete asks first: the row hands its copy to the pane's question and removes nothing.
        let delete = try XCTUnwrap(AccessibilityTree.element(labelled: CloudSidebarCopy.deleteLabel(saved: CloudCopyRows.savedText(file)), in: host, maxDepth: 30))
        XCTAssertEqual(delete.accessibilityPerformPress?(), true)
        DarniMenuTesting.settle(host)
        XCTAssertEqual(asked, [file])
        XCTAssertEqual(model.cloudCopies, [file])
        let question = CloudAction.deleteCopy(file)
        XCTAssertEqual(question.title, "Delete this copy?")
        XCTAssertEqual(question.button, "Delete Copy")
        XCTAssertEqual(question.message(found: nil, backupFolder: ""),
                       "The copy saved \(CloudCopyRows.savedText(file)) is deleted from this Mac. Nothing changes in iCloud.")
    }

    func testWithSyncOffTheButtonIsOffAndTheCopiesCanStillBeDeleted() async throws {
        let (syncing, _) = await syncingModel()
        await save(syncing)
        let kept = try XCTUnwrap(syncing.cloudCopies.first)
        syncing.setSyncEnabled(false)
        XCTAssertFalse(syncing.isSyncEnabled)
        syncing.cloudCopy = .idle
        let host = mount(syncing)

        let button = try XCTUnwrap(AccessibilityTree.element(labelled: CloudSidebarCopy.button, in: host, maxDepth: 30))
        XCTAssertEqual(button.isAccessibilityEnabled?(), false)
        XCTAssertTrue(texts(in: host).contains(CloudSidebarCopy.syncOffNote))
        XCTAssertNotNil(AccessibilityTree.element(labelled: CloudSidebarCopy.deleteLabel(saved: CloudCopyRows.savedText(kept)), in: host, maxDepth: 30),
                        "a copy made earlier is still listed, with its Delete")
    }
}
