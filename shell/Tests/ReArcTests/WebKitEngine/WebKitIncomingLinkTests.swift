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

        // WebKit draws no error page: the shell draws the failure's sentence over the empty page,
        // with the host, and it is the engine's state only (security, MERGE-5f7a44b76..6c061d7f5).
        let failure = try XCTUnwrap(engine.loadFailure)
        XCTAssertEqual(failure.url, link)
        XCTAssertEqual(failure.kind, .cannotReach, "the server closed the connection")
        XCTAssertEqual(failure.pageID, tab.id, "the failure names the tab it is drawn in")
        XCTAssertEqual(failure.host, "127.0.0.1")
        let texts = Build1164TestSupport.accessibilityTexts(of: engine.makeView(), size: NSSize(width: 600, height: 400))
        XCTAssertTrue(texts.contains { $0.contains("Darni can't reach this site.") && $0.contains("127.0.0.1") },
                      "the sentence is drawn in the tab: \(texts)")
        browser.model.persistence.flush()
        let disk = (try? String(contentsOf: browser.file, encoding: .utf8)) ?? ""
        XCTAssertFalse(disk.contains("can't reach"), "never saved as the tab's address or title")
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.url, IncomingLinkCommit.noPageYet)

        // A load that works takes the line away.
        server.route("/works", .page(title: "works"))
        engine.load(server.url("/works"))
        try await wait("the next page to commit") { engine.webView.title == "works" && !engine.isLoading }
        XCTAssertNil(engine.loadFailure)
    }

    /// A load that fails in a tab that shows a page goes back to that page, with no line.
    func testAFailedLoadOverAPageDrawsNoLine() async throws {
        let browser = try makeBrowser(destination: .activeSpace)
        server.route("/a", .page(title: "page A"))
        let tab = browser.store.addTab(kind: .today, title: "A", url: server.url("/a"))
        browser.store.selectTab(tab.id)
        browser.model.loadSelectedIfNeeded()
        let engine = try engine(of: tab.id, in: browser)
        try await wait("page A") { engine.webView.title == "page A" && !engine.isLoading }
        server.drop("/gone")
        engine.load(server.url("/gone"))
        try await wait("the load to fail") { !engine.hasPendingLoad && !engine.webView.isLoading }
        XCTAssertNil(engine.loadFailure)
        XCTAssertEqual(engine.currentURL, server.url("/a"))
    }

    /// The engine's own reading of WebKit's errors (`LoadFailure.kind(for:)`), delivered to its
    /// delegate method as WebKit would: a video handed to the media player (204), a download or
    /// Darni's own cancel (102) and a stop say nothing; a refused connection says why, for the
    /// address in either of the error's URL keys. Before the move a video link on the Mac drew
    /// "couldn't be opened".
    func testTheEngineSaysNothingForAVideoAStopOrADownload() throws {
        let store = SidebarStore(spaces: [Space(name: "Engage", sortRank: "a")])
        for profile in store.profiles { dataStores.insert(profile.id) }
        let engine = WKEngine(context: EngineProfileContext(profileID: store.activeProfileID, isEphemeral: false))
        let shell = UUID()
        engine.shellID = shell
        let video = "https://media.example/clip.mp4"
        func fail(_ domain: String, _ code: Int, info: [String: Any] = [NSURLErrorFailingURLStringErrorKey: video]) {
            engine.webView(engine.webView, didFailProvisionalNavigation: nil, withError: NSError(domain: domain, code: code, userInfo: info))
        }
        fail(LoadFailure.webKitErrorDomain, 204)
        XCTAssertNil(engine.loadFailure, "a video link handed to the media player is not a failure")
        fail(LoadFailure.webKitErrorDomain, 102)
        XCTAssertNil(engine.loadFailure, "a download or Darni's own cancel is not a failure")
        fail(NSURLErrorDomain, NSURLErrorCancelled)
        XCTAssertNil(engine.loadFailure, "a stop is not a failure")

        fail(NSURLErrorDomain, NSURLErrorCannotConnectToHost)
        XCTAssertEqual(engine.loadFailure, LoadFailure(pageID: shell, url: URL(string: video)!, kind: .cannotReach),
                       "the string key names the address")
        let other = URL(string: "https://www.other.example/x")!
        fail(NSURLErrorDomain, NSURLErrorTimedOut, info: [NSURLErrorFailingURLErrorKey: other])
        XCTAssertEqual(engine.loadFailure?.url, other, "the URL key names the address")
        XCTAssertEqual(engine.loadFailure?.kind, .tookTooLong)
        XCTAssertEqual(engine.loadFailure?.host, "other.example")
    }

    // MARK: - A file from another app

    /// A file another app hands over is given read access to itself only; a file the person drops
    /// keeps its folder (its pictures). Security, MERGE-5f7a44b76..6c061d7f5: a crafted page in
    /// Downloads must not be granted the folder.
    ///
    /// What WebKit does with the grant is its own: in this test runner, which is not app-sandboxed
    /// (nor is Darni), the page still loaded the picture beside it with the file-only grant
    /// (2026-12-05). So the grant is checked here, and the real engine is checked to still open
    /// the incoming file and save its committed address.
    func testAFileFromAnotherAppIsGrantedOnlyItself() async throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = package.appendingPathComponent(".build/darni-incoming-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("page.html")
        try Data("<!doctype html><html><head><title>incoming file</title></head><body>file</body></html>".utf8).write(to: page)

        XCTAssertEqual(WKEngine.readAccess(for: page, readsItsFolder: false), page, "another app's file: itself only")
        XCTAssertEqual(WKEngine.readAccess(for: page, readsItsFolder: true).standardizedFileURL, folder.standardizedFileURL,
                       "the person's own drop: its folder")

        let browser = try makeBrowser(destination: .activeSpace)
        browser.model.openExternalURL(page)
        let tab = try XCTUnwrap(browser.store.selectedTab)
        let engine = try engine(of: tab.id, in: browser)
        try await wait("the incoming file to commit") {
            engine.webView.title == "incoming file" && browser.store.tab(withID: tab.id)?.url.isFileURL == true
        }
        XCTAssertEqual(browser.store.tab(withID: tab.id)?.url.standardizedFileURL, page.standardizedFileURL, "its committed address")
        XCTAssertNil(engine.loadFailure)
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
