import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// Where a profile's WebKit pages keep their data (`WebKitProfileStores`):
/// on disk in the app, in memory in a test process, so that the shell's tests
/// leave no data store behind and do not use up what WebKit's network process
/// can take.
@MainActor
final class WebKitProfileStoresTests: XCTestCase {
    private var onDisk: [UUID] = []

    override func tearDown() async throws {
        WebKitProfileStores.keepsProfilesOnDisk = false
        for id in onDisk { try? await WKWebsiteDataStore.remove(forIdentifier: id) }
        onDisk = []
    }

    func testATestProcessKeepsAProfilesStoreInMemory() {
        XCTAssertTrue(ShellFileLog.isTestProcess)
        XCTAssertFalse(WebKitProfileStores.keepsProfilesOnDisk, "a test that turned the on-disk stores on did not turn them off again")
        let store = WebKitProfileStores.store(for: EngineProfileContext(profileID: UUID()))
        XCTAssertFalse(store.isPersistent, "nothing is written under the person's ~/Library/WebKit")
    }

    func testAShippedBuildKeepsProfilesOnDiskEvenIfItLooksLikeATestProcess() {
        XCTAssertTrue(WebKitProfileStores.keepsProfilesOnDisk(shipped: true, testProcess: true))
        XCTAssertTrue(WebKitProfileStores.keepsProfilesOnDisk(shipped: true, testProcess: false))
        XCTAssertTrue(WebKitProfileStores.keepsProfilesOnDisk(shipped: false, testProcess: false))
        XCTAssertFalse(WebKitProfileStores.keepsProfilesOnDisk(shipped: false, testProcess: true))
    }

    func testAProfilesPagesShareOneStoreAndAnotherProfilesHaveTheirOwn() {
        let work = EngineProfileContext(profileID: UUID()), personal = EngineProfileContext(profileID: UUID())
        let first = WebKitProfileStores.store(for: work)
        XCTAssertTrue(WebKitProfileStores.store(for: work) === first, "one profile, one store: its pages share cookies")
        XCTAssertFalse(WebKitProfileStores.store(for: personal) === first)
    }

    func testAPrivatePageHasAStoreOfItsOwn() {
        let profile = UUID()
        let own = WebKitProfileStores.store(for: EngineProfileContext(profileID: profile))
        let privateContext = EngineProfileContext(profileID: profile, isEphemeral: true)
        let first = WebKitProfileStores.store(for: privateContext), second = WebKitProfileStores.store(for: privateContext)
        XCTAssertFalse(first.isPersistent)
        XCTAssertFalse(first === own, "a private page shares nothing with its profile")
        XCTAssertFalse(first === second)
    }

    func testTheAppsStoreIsOnDiskUnderTheProfilesIdentifier() {
        WebKitProfileStores.keepsProfilesOnDisk = true
        let profile = UUID()
        onDisk.append(profile)
        let store = WebKitProfileStores.store(for: EngineProfileContext(profileID: profile))
        XCTAssertTrue(store.isPersistent)
        XCTAssertEqual(store.identifier, profile)
        XCTAssertFalse(WebKitProfileStores.store(for: EngineProfileContext(profileID: profile, isEphemeral: true)).isPersistent,
                       "a private page is never on disk")
    }

    func testOnlyAStoreThatIsNoProfilesIsPrivate() {
        let profile = UUID()
        let inMemory = WebKitProfileStores.store(for: EngineProfileContext(profileID: profile))
        XCTAssertFalse(WebKitProfileStores.isPrivate(inMemory), "a profile's in-memory store is still the profile's")
        XCTAssertTrue(WebKitProfileStores.isPrivate(WebKitProfileStores.store(for: EngineProfileContext(profileID: profile, isEphemeral: true))))
        XCTAssertTrue(WebKitProfileStores.isPrivate(.nonPersistent()))
        WebKitProfileStores.keepsProfilesOnDisk = true
        let other = UUID()
        onDisk.append(other)
        XCTAssertFalse(WebKitProfileStores.isPrivate(WebKitProfileStores.store(for: EngineProfileContext(profileID: other))))
    }

    func testAnEnginesPageIsInItsProfilesStore() {
        let profile = UUID()
        let first = WKEngine(context: EngineProfileContext(profileID: profile))
        let second = WKEngine(context: EngineProfileContext(profileID: profile))
        let privatePage = WKEngine(context: EngineProfileContext(profileID: profile, isEphemeral: true))
        let store = first.webView.configuration.websiteDataStore
        XCTAssertFalse(store.isPersistent)
        XCTAssertTrue(second.webView.configuration.websiteDataStore === store)
        XCTAssertFalse(privatePage.webView.configuration.websiteDataStore === store)
        // Tidy Downloads names a download after its page, never a private window's.
        XCTAssertFalse(WebKitDownloadCenter.origin(of: first.webView).isPrivate)
        XCTAssertTrue(WebKitDownloadCenter.origin(of: privatePage.webView).isPrivate)
    }
}
