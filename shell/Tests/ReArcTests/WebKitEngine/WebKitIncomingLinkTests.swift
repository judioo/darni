import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A link from another app on the real WebKit engine, with a loopback server and no window
/// (security ruling 2026-12-05): its tab or Little Darni window shows and saves the link's address
/// only once its page commits. Until then the bar shows nothing and the saved tab (and
/// sidebar.json, in a throwaway data folder) has the empty page; a load that never answers or
/// fails saves no address; a redirect saves only the page it ends on.
///
/// Each test first shows that WebKit's own URL already names the link (the hazard is there), then
/// that the shell has not taken it. Each step's addresses are printed as `incoming-link:` lines.
/// The Chromium side runs in the self-test (`incomingLinkAddressChecks`), on screen.
@MainActor
final class WebKitIncomingLinkTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private var dataStores: Set<UUID> = []
    private var browsers: [BrowserViewModel] = []
    private var scratch: URL!

    override func setUp() async throws {
        WebKitProfileStores.keepsProfilesOnDisk = true
        server = try WebKitFixtureServer()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darni-webkit-incoming-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
        for model in browsers {
            for profile in model.store.profiles { model.engineHost.evictEngines(forProfileID: profile.id) }
        }
        browsers = []
        await WebKitTestStores.remove(dataStores)
        dataStores = []
        try? FileManager.default.removeItem(at: scratch)
        WebKitProfileStores.keepsProfilesOnDisk = false
    }

    private struct Browser {
        let model: BrowserViewModel
        let file: URL
        var store: SidebarStore { model.store }
    }

    /// What the shell shows and keeps for a tab or Little Darni window at one moment.
    private struct Addresses {
        var bar: URL?
        var saved: URL?
        var onDisk: String
        var webKit: URL?
        var title: String?
    }

    private func makeBrowser(destination: ExternalLinkDestination) throws -> Browser {
        let store = SidebarStore(spaces: [Space(name: "Engage", sortRank: "a")])
        let file = scratch.appendingPathComponent("sidebar-\(UUID().uuidString).json")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: file), syncEngine: LocalSyncEngine(),
                                     faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-webkit-incoming-\(UUID().uuidString)"))
        model.externalLinkDefaults = try XCTUnwrap(UserDefaults(suiteName: "darni-webkit-incoming-links-\(UUID().uuidString)"))
        model.externalLinkDestination = destination
        browsers.append(model)
        let window = SidebarWindowID()
        store.registerWindow(window, spaceID: store.activeSpaceID)
        store.windowBecameKey(window)
        for profile in store.profiles { dataStores.insert(profile.id) }
        return Browser(model: model, file: file)
    }

    private func engine(of id: UUID, in browser: Browser, file: StaticString = #filePath, line: UInt = #line) throws -> WKEngine {
        if let tab = browser.store.tab(withID: id) {
            return try XCTUnwrap(browser.model.engineHost.engine(forTabID: id, profileID: browser.model.profileID(for: tab)) as? WKEngine,
                                 "a WebKit build makes WebKit pages", file: file, line: line)
        }
        let window = try XCTUnwrap(browser.store.littleArcWindow(withID: id), file: file, line: line)
        return try XCTUnwrap(browser.model.engineHost.existingLittleArcEngine(id, profileID: window.profileID) as? WKEngine,
                             file: file, line: line)
    }

    private func addresses(of id: UUID, in browser: Browser, engine: WKEngine, step: String, test: String = #function) -> Addresses {
        let saved = browser.store.tab(withID: id)?.url ?? browser.store.littleArcWindow(withID: id)?.url
        let title = browser.store.tab(withID: id)?.title ?? browser.store.littleArcWindow(withID: id)?.title
        browser.model.persistence.flush()
        let disk = (try? String(contentsOf: browser.file, encoding: .utf8)) ?? ""
        let now = Addresses(bar: engine.currentURL ?? saved, saved: saved, onDisk: disk, webKit: engine.webView.url, title: title)
        func text(_ url: URL?) -> String { url.map { "\($0.host() ?? "-")\($0.path)" } ?? "nil" }
        print("incoming-link: \(test) | \(step) | WebKit's URL \(text(now.webKit)) | bar \(text(now.bar)) | saved \(text(now.saved))"
            + " | title \(title ?? "nil")")
        return now
    }

    private func wait(_ what: String, timeout: TimeInterval = TestWait.limit, file: StaticString = #filePath, line: UInt = #line,
                      until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The link's request is at the server, which holds it, and WebKit's URL has had time to
    /// reach the shell (KVO is answered a main-queue turn later).
    private func waitForHeldRequest(_ path: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the request for \(path) to reach the server", file: file, line: line) { self.server.waiting(on: path) > 0 }
        try await Task.sleep(nanoseconds: 300_000_000)
    }

    /// What the bar, the saved address and sidebar.json show while the link has not answered.
    private func checkNothingShown(_ now: Addresses, link: URL, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(now.webKit, link, "WebKit's own URL already names the link: the hazard is there", file: file, line: line)
        XCTAssertNotEqual(now.bar, link, "the bar does not show the link", file: file, line: line)
        XCTAssertEqual(now.bar.map(SidebarURLField.displayHost) ?? nil, nil, "the bar shows nothing", file: file, line: line)
        XCTAssertEqual(now.saved, IncomingLinkCommit.noPageYet, "the saved address is the empty page", file: file, line: line)
        XCTAssertFalse(now.onDisk.contains("/never") || now.onDisk.contains("/hop") || now.onDisk.contains("/fails"),
                       "sidebar.json names no part of the link", file: file, line: line)
    }

    // MARK: - A tab

    // parity: navigation.pending-address
    func testANeverAnsweringLinkLeavesNoSavedAddress() async throws {
        let browser = try makeBrowser(destination: .activeSpace)
        server.hold("/never")
        let link = server.url("/never")
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let engine = try engine(of: tab.id, in: browser)
        try await waitForHeldRequest("/never")
        let pending = addresses(of: tab.id, in: browser, engine: engine, step: "1 the link's host has not answered")
        checkNothingShown(pending, link: link)
        XCTAssertEqual(pending.title, "New Tab")
        // Still nothing a while later: the host never answers.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        checkNothingShown(addresses(of: tab.id, in: browser, engine: engine, step: "2 a second later, still no answer"), link: link)
    }

    // parity: navigation.pending-address
    func testALinkThatFailsLeavesNoSavedAddress() async throws {
        let browser = try makeBrowser(destination: .activeSpace)
        server.hold("/fails")
        let link = server.url("/fails")
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let engine = try engine(of: tab.id, in: browser)
        try await waitForHeldRequest("/fails")
        server.drop("/fails")
        try await wait("the load to fail") { !engine.hasPendingLoad && !engine.webView.isLoading }
        let failed = addresses(of: tab.id, in: browser, engine: engine, step: "the link's host closed the connection")
        XCTAssertNotEqual(failed.bar, link, "the bar does not show the link")
        XCTAssertEqual(failed.saved, IncomingLinkCommit.noPageYet, "no address saved")
        XCTAssertFalse(failed.onDisk.contains("/fails"), "sidebar.json names no part of the link")
        XCTAssertEqual(failed.title, "New Tab")
    }

    // parity: navigation.pending-address
    func testARedirectShowsOnlyTheFinalCommittedAddress() async throws {
        let browser = try makeBrowser(destination: .activeSpace)
        server.route("/hop", WebKitFixtureServer.Response(status: 302, headers: ["Location": "/final"]))
        server.route("/final", .page(title: "final page"))
        server.hold("/hop")
        let link = server.url("/hop")
        let final = server.url("/final")
        browser.model.openExternalURL(link)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let engine = try engine(of: tab.id, in: browser)
        try await waitForHeldRequest("/hop")
        checkNothingShown(addresses(of: tab.id, in: browser, engine: engine, step: "1 the link has not answered"), link: link)

        // Every bar and saved address seen from here to the commit.
        var seen: [URL?] = []
        server.release("/hop")
        try await wait("the final page to commit") {
            let saved = browser.store.tab(withID: tab.id)?.url
            seen.append(engine.currentURL ?? saved)
            seen.append(saved)
            return browser.store.tab(withID: tab.id)?.title == "final page" && !engine.isLoading
        }
        let after = addresses(of: tab.id, in: browser, engine: engine, step: "2 redirected, the final page committed")
        XCTAssertEqual(after.bar, final)
        XCTAssertEqual(after.saved, final)
        XCTAssertTrue(after.onDisk.contains("/final"))
        XCTAssertFalse(after.onDisk.contains("/hop"), "the address it was redirected from is never saved")
        XCTAssertFalse(seen.contains(link), "the link's own address was never shown or saved")
    }

    // MARK: - Little Darni

    // parity: navigation.pending-address
    func testANeverAnsweringLinkInLittleDarniLeavesNoSavedAddressAndCommitsLater() async throws {
        let browser = try makeBrowser(destination: .littleArc)
        server.route("/never", .page(title: "late page"))
        server.hold("/never")
        let link = server.url("/never")
        browser.model.openExternalURL(link)
        let window = try XCTUnwrap(browser.store.littleArcLiveWindows.last)
        let engine = try engine(of: window.id, in: browser)
        try await waitForHeldRequest("/never")
        let pending = addresses(of: window.id, in: browser, engine: engine, step: "1 the link's host has not answered")
        checkNothingShown(pending, link: link)
        XCTAssertEqual(LittleArcChrome.addressText(for: pending.bar), "", "the window's address shows nothing")
        XCTAssertEqual(pending.title, "Little Darni")

        server.release("/never")
        try await wait("the page to commit") { browser.store.littleArcWindow(withID: window.id)?.url == link }
        let after = addresses(of: window.id, in: browser, engine: engine, step: "2 the host answered: committed")
        XCTAssertEqual(after.bar, link)
        XCTAssertTrue(after.onDisk.contains("/never"))
    }
}
