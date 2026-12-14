import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The WebKit engine end to end, with no window: real `WKEngine`s load pages
/// from a loopback server and the shell-facing behaviour is checked. This is
/// the WebKit pass `scripts/check-webkit.sh` runs for every release; each test
/// names its row in docs/ENGINE-PARITY.md (`parity:` in its comment).
@MainActor
final class WebKitEngineSmokeTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private var profiles: [UUID] = []
    private var scratch: URL!

    override func setUp() async throws {
        // The WebKit pass is on the stores the app uses: a profile's is on disk.
        // Each is removed in `tearDown`, which gives the network process back
        // what it took for it (`WebKitProfileStores`).
        WebKitProfileStores.keepsProfilesOnDisk = true
        server = try WebKitFixtureServer()
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("rearc-webkit-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
        // The stores are on disk under the test runner's own WebKit folder. Removed
        // without a wait that has no limit: see `WebKitTestStores` for the stalls that caused.
        await WebKitTestStores.remove(profiles)
        profiles = []
        try? FileManager.default.removeItem(at: scratch)
        WebKitProfileStores.keepsProfilesOnDisk = false
    }

    /// A persistent profile's engine; its data store is removed in `tearDown`.
    private func engine(profile: UUID? = nil) -> WKEngine {
        let id = profile ?? UUID()
        if !profiles.contains(id) { profiles.append(id) }
        return WKEngine(context: EngineProfileContext(profileID: id))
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

    /// Loads `path` and waits for the page itself (the web view's title), so a test
    /// fails for its own row only: what the shell sees of the title is `tabs.title`'s.
    private func load(_ engine: WKEngine, _ path: String, title: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        engine.load(server.url(path))
        do {
            try await wait("\(path) to load with the title \(title)", file: file, line: line) {
                engine.webView.title == title && !engine.isLoading && !engine.webView.isLoading
            }
        } catch {
            XCTFail("state: webView.title=\(String(describing: engine.webView.title)) isLoading=\(engine.isLoading)/\(engine.webView.isLoading) "
                + "url=\(String(describing: engine.webView.url)) requests=\(server.requests.map(\.path))", file: file, line: line)
            throw error
        }
    }

    // parity: navigation.load
    func testAPageLoadsAndTheShellSeesItsURLAndSecurity() async throws {
        server.route("/a", .page(title: "page A"))
        let engine = engine()
        try await load(engine, "/a", title: "page A")
        XCTAssertEqual(engine.currentURL, server.url("/a"))
        XCTAssertEqual(engine.securityState, .insecure, "plain http is not secure")
        XCTAssertFalse(engine.isLoading)
        XCTAssertFalse(engine.isCrashed)
        XCTAssertFalse(engine.canGoBack)
    }

    // parity: tabs.title
    func testTheShellSeesTheTitleOfAPageThatHasLoaded() async throws {
        server.route("/a", .page(title: "page A"))
        let engine = engine()
        try await load(engine, "/a", title: "page A")
        try await wait("the shell to see the title") { engine.pageTitle == "page A" }
    }

    // parity: tabs.title
    func testTheTitleFollowsThePageAfterItHasLoaded() async throws {
        server.route("/a", .page(title: "Inbox"))
        let engine = engine()
        try await load(engine, "/a", title: "Inbox")
        try await wait("the shell to see the first title") { engine.pageTitle == "Inbox" }
        _ = try await TestWait.answer("the page to take its new title") {
            try await engine.webView.evaluateJavaScript("document.title = 'Inbox (3)'; true")
        }
        try await wait("the changed title") { engine.pageTitle == "Inbox (3)" }
    }

    // parity: tabs.title
    func testAPageWithoutATitleDoesNotKeepTheLastPagesTitle() async throws {
        server.route("/a", .page(title: "page A"))
        server.route("/bare", .html("<!doctype html><html><head></head><body>no title</body></html>"))
        let engine = engine()
        try await load(engine, "/a", title: "page A")
        try await wait("the shell to see the first title") { engine.pageTitle == "page A" }
        engine.load(server.url("/bare"))
        try await wait("the untitled page") { engine.currentURL == self.server.url("/bare") && !engine.isLoading && engine.pageTitle != "page A" }
        XCTAssertEqual(engine.pageTitle ?? "", "")
    }

    // parity: navigation.history
    func testBackAndForwardFollowThePagesVisited() async throws {
        server.route("/a", .page(title: "page A"))
        server.route("/b", .page(title: "page B"))
        let engine = engine()
        try await load(engine, "/a", title: "page A")
        try await load(engine, "/b", title: "page B")
        try await wait("back to be offered") { engine.canGoBack }
        engine.goBack()
        try await wait("page A after Back") { engine.webView.title == "page A" && engine.canGoForward }
        engine.goForward()
        try await wait("page B after Forward") { engine.webView.title == "page B" && !engine.canGoForward }
    }

    // parity: profiles.storage
    func testEachProfileKeepsItsOwnCookies() async throws {
        server.route("/set") { _ in .page(title: "set", headers: ["Set-Cookie": "who=work; Max-Age=600; Path=/"]) }
        server.route("/read") { request in .page(title: "cookie:\(request.cookies["who"] ?? "none")") }
        let work = UUID(), personal = UUID()

        let first = engine(profile: work)
        try await load(first, "/set", title: "set")
        // Another tab of the same profile is signed in too.
        try await load(engine(profile: work), "/read", title: "cookie:work")
        // Another profile's tab never sees the cookie.
        try await load(engine(profile: personal), "/read", title: "cookie:none")
    }

    // parity: profiles.private
    func testAPrivateEngineSharesNothingWithItsProfile() async throws {
        server.route("/set") { _ in .page(title: "set", headers: ["Set-Cookie": "who=private; Max-Age=600; Path=/"]) }
        server.route("/read") { request in .page(title: "cookie:\(request.cookies["who"] ?? "none")") }
        let profile = UUID()
        profiles.append(profile)
        let privateEngine = WKEngine(context: EngineProfileContext(profileID: profile, isEphemeral: true))
        try await load(privateEngine, "/set", title: "set")
        try await load(privateEngine, "/read", title: "cookie:private")
        try await load(engine(profile: profile), "/read", title: "cookie:none")
    }

    // parity: boosts.inject
    func testABoostStylesThePageAndRunsItsScriptInItsOwnWorld() async throws {
        server.route("/boost", .html("""
        <!doctype html><html><head><title>boost-pending</title><script>
        function check(n) {
          var css = getComputedStyle(document.body).backgroundColor;
          var js = document.documentElement.dataset.rearcBoost;
          var world = typeof rearcBoostSecret === 'undefined' ? 'isolated' : 'leaked';
          if (js === 'js' && css === 'rgb(1, 2, 3)') { document.title = 'boost-ok:' + world; return; }
          if (n > 200) { document.title = 'boost-fail:' + js + ':' + css + ':' + world; return; }
          setTimeout(function () { check(n + 1); }, 25);
        }
        window.addEventListener('load', function () { check(0); });
        </script></head><body><h1>boost</h1></body></html>
        """))
        let boost = BoostRuntimeEntry(
            packageID: UUID(),
            order: 0,
            hostScope: [BoostHostRule(host: "127.0.0.1", hostMatch: .exact, pathPrefix: "/boost", schemes: ["http"])],
            css: "body { background: rgb(1, 2, 3) !important; }",
            cssRules: [BoostCSSRule(id: "bg", css: "body { background: rgb(1, 2, 3) !important; }")],
            js: "globalThis.rearcBoostSecret = 'isolated'; document.documentElement.dataset.rearcBoost = 'js';",
            scriptUserEnabled: true
        )
        let engine = engine()
        engine.installBoosts([boost])
        engine.load(server.url("/boost"))
        try await wait("the boost's verdict") { engine.webView.title?.hasPrefix("boost-pending") == false && engine.webView.title?.isEmpty == false }
        XCTAssertEqual(engine.webView.title, "boost-ok:isolated")
    }

    // parity: prompts.dialogs
    func testAnAlertWaitsForTheShellsAnswer() async throws {
        server.route("/alert", .page(title: "before", body: "<script>alert('hello from the page'); document.title = 'after';</script>"))
        let engine = engine()
        engine.load(server.url("/alert"))
        try await wait("the alert to reach the page prompts") { engine.pagePrompts.dialog != nil }
        XCTAssertEqual(engine.pagePrompts.dialog?.request.message, "hello from the page")
        XCTAssertEqual(engine.pagePrompts.dialog?.request.kind, .alert)
        XCTAssertNotEqual(engine.webView.title, "after", "the page waits while the alert is up")
        engine.pagePrompts.answerDialog(accept: true)
        try await wait("the page to go on after the alert") { engine.webView.title == "after" }
    }

    // parity: find.count
    func testFindCountsMatchesAndSteps() async throws {
        server.route("/find", .page(title: "find", body: "<p>needle one</p><p>Needle two</p><p>needle three</p>"))
        let engine = engine()
        try await load(engine, "/find", title: "find")
        var events: [FindInPageEvent] = []
        engine.onFindEvent = { events.append($0) }
        let session = try XCTUnwrap(engine.startFind("needle", matchCase: false, forward: true))
        try await wait("the first find result") { events.contains { $0.sessionID == session && $0.reason == .result } }
        XCTAssertEqual(events.last?.matchCount, 3)
        XCTAssertEqual(events.last?.activeOrdinal, 1)
        XCTAssertTrue(engine.findNext(forward: true))
        try await wait("the second match") { events.last?.activeOrdinal == 2 }
        engine.stopFind(.clearSelection)
        XCTAssertEqual(events.last?.reason, .stopped)
    }

    // parity: downloads.attachment
    func testAnAttachmentIsSavedToTheDownloadsFolder() async throws {
        server.route("/file") { _ in
            WebKitFixtureServer.Response(type: "application/octet-stream",
                                         headers: ["Content-Disposition": "attachment; filename=\"report.bin\""],
                                         body: Data(repeating: 7, count: 4096))
        }
        server.route("/a", .page(title: "page A", body: "<a id='dl' href='/file'>file</a>"))
        let downloads = DownloadsController(fileURL: nil)
        let folder = scratch.appendingPathComponent("Downloads", isDirectory: true)
        downloads.setDirectory(folder)
        let engine = engine()
        engine.downloadCenter = downloads.webKit
        try await load(engine, "/a", title: "page A")
        engine.load(server.url("/file"))
        // Any end, so that a download WebKit could not save fails here with its reason, not as a wait.
        try await wait("the download to end") { downloads.records.first.map { $0.state != .inProgress } ?? false }
        let record = try XCTUnwrap(downloads.records.first)
        XCTAssertEqual(record.state, .complete, "the download did not finish: interrupt reason \(record.interruptReason) "
            + "(\(DownloadFormat.interruptReason(record.interruptReason))). When WebKit's network process cannot create the file, "
            + "see `WebKitProfileStores`: too many on-disk data stores were made in this process and not removed")
        XCTAssertEqual(URL(fileURLWithPath: record.targetPath).lastPathComponent, "report.bin")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: record.targetPath)).count, 4096)
        XCTAssertEqual(engine.webView.title, "page A", "the page that started the download stays")
    }

    /// Owner report 2026-12-08: no save panel came up for a download. Darni
    /// saves to the folder without asking, as Arc does, until Settings ›
    /// Profiles › Download location is Ask every time; then every download
    /// asks first, and the Library button's cue waits for Save.
    func testASavePanelIsShownOnlyWhenDownloadLocationIsAskEveryTime() async throws {
        final class Panels: FilePanelPresenting {
            var requests: [FileChooserRequest] = []
            var completions: [([URL]?) -> Void] = []
            func present(_ request: FileChooserRequest, in window: NSWindow?, completion: @escaping ([URL]?) -> Void) -> FilePanelHandle? {
                requests.append(request)
                completions.append(completion)
                return nil
            }
        }
        server.route("/file") { _ in
            WebKitFixtureServer.Response(type: "application/octet-stream",
                                         headers: ["Content-Disposition": "attachment; filename=\"plan.bin\""],
                                         body: Data(repeating: 7, count: 2048))
        }
        server.route("/a", .page(title: "page A"))
        let downloads = DownloadsController(fileURL: nil)
        let folder = scratch.appendingPathComponent("Downloads", isDirectory: true)
        downloads.setDirectory(folder)
        let panels = Panels()
        downloads.webKit.filePanels = panels
        let engine = engine()
        engine.downloadCenter = downloads.webKit
        try await load(engine, "/a", title: "page A")

        // The folder: saved at once, no panel, and the cue fires.
        engine.load(server.url("/file"))
        try await wait("the first download to end") { downloads.records.first.map { $0.state != .inProgress } ?? false }
        XCTAssertTrue(panels.requests.isEmpty, "a save panel came up though the download location is the folder")
        XCTAssertEqual(downloads.records.first?.state, .complete)
        XCTAssertEqual(downloads.startCue?.serial, 1)
        XCTAssertEqual(downloads.startCue?.fileName, "plan.bin")

        // Ask every time: the panel comes up on the folder with the file's name, and nothing is shown or saved until Save.
        downloads.chooseLocation(.askEveryTime)
        engine.load(server.url("/file"))
        try await wait("the save panel") { panels.requests.count == 1 }
        XCTAssertEqual(panels.requests.first?.mode, .save)
        XCTAssertEqual(panels.requests.first?.defaultPath, folder.appendingPathComponent("plan.bin").path)
        XCTAssertEqual(downloads.startCue?.serial, 1, "no file icon drops into the Library button while the panel is open")
        let chosen = scratch.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        let target = chosen.appendingPathComponent("my plan.bin")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        panels.completions[0]([target])
        try await wait("the asked download to end") { downloads.records.first { $0.targetPath == target.path }.map { $0.state != .inProgress } ?? false }
        XCTAssertEqual(try Data(contentsOf: target).count, 2048, "saved where the panel said")
        XCTAssertEqual(downloads.startCue?.serial, 2, "the cue came after Save")
        XCTAssertEqual(downloads.startCue?.fileName, "my plan.bin")

        // Cancel in the panel: no download, no row and no cue.
        let rows = downloads.records.count
        engine.load(server.url("/file"))
        try await wait("the second save panel") { panels.requests.count == 2 }
        panels.completions[1](nil)
        try await wait("the cancelled download's row to go") { downloads.records.count == rows }
        XCTAssertEqual(downloads.startCue?.serial, 2, "a cancelled panel dropped a file icon into the Library button")
        XCTAssertEqual(engine.webView.title, "page A", "the page that started the downloads stays")
    }

    /// Security PD-01: a real download from a private session's page is that
    /// session's alone. It is in no list, count or cue a browser window
    /// reads, another private session has none of it, and the session's end
    /// forgets it. The file itself stays where it was saved.
    func testAPrivateSessionsDownloadIsThatSessionsAlone() async throws {
        server.route("/file") { _ in
            WebKitFixtureServer.Response(type: "application/octet-stream",
                                         headers: ["Content-Disposition": "attachment; filename=\"secret.bin\""],
                                         body: Data(repeating: 7, count: 2048))
        }
        server.route("/a", .page(title: "page A"))
        let downloads = DownloadsController(fileURL: scratch.appendingPathComponent("Downloads.json"))
        let folder = scratch.appendingPathComponent("Downloads", isDirectory: true)
        downloads.setDirectory(folder)
        let session = UUID()
        let stranger = UUID()
        let engine = WKEngine(context: EngineProfileContext(profileID: UUID(), isEphemeral: true), privateSession: session)
        defer { WebKitProfileStores.endPrivateSession(session) }
        engine.downloadCenter = downloads.webKit
        // The page's store says which private session it is; a profile's store says none.
        let store = engine.webView.configuration.websiteDataStore
        XCTAssertEqual(WebKitProfileStores.privateSession(of: store), session)
        XCTAssertNil(WebKitProfileStores.privateSession(of: self.engine().webView.configuration.websiteDataStore))
        XCTAssertNil(WebKitProfileStores.privateSession(of: .nonPersistent()), "a private page of no session (a Peek's)")
        XCTAssertEqual(WebKitDownloadCenter.origin(of: engine.webView).privateSession, session)

        try await load(engine, "/a", title: "page A")
        engine.load(server.url("/file"))
        try await wait("the private download to end") {
            downloads.privateDownloads.list(in: session).records.first.map { $0.state != .inProgress } ?? false
        }
        let record = try XCTUnwrap(downloads.privateDownloads.list(in: session).records.first)
        XCTAssertEqual(record.state, .complete)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: record.targetPath)).count, 2048, "the file is saved as any download's")
        XCTAssertEqual(downloads.privateDownloads.startCues[session]?.fileName, "secret.bin", "its own window gets the cue")
        // Nothing of it where a browser window, or another private window, looks.
        XCTAssertTrue(downloads.records.isEmpty, "the private download is a row of the shared list")
        XCTAssertTrue(downloads.recent.isEmpty)
        XCTAssertNil(downloads.startCue)
        XCTAssertEqual(downloads.startCount, 0)
        XCTAssertEqual(downloads.activeCount, 0)
        XCTAssertTrue(downloads.privateDownloads.list(in: stranger).records.isEmpty)
        // Nor on disk.
        downloads.save()
        let saved = try String(contentsOf: scratch.appendingPathComponent("Downloads.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("secret.bin"), "the private download's name is in Downloads.json")
        XCTAssertTrue(DownloadsController(fileURL: scratch.appendingPathComponent("Downloads.json")).records.isEmpty,
                      "a relaunch finds the private download in Downloads.json")
        // The session ends: its row is forgotten, the file stays.
        downloads.endPrivateSession(session)
        XCTAssertTrue(downloads.privateDownloads.list(in: session).records.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.targetPath))
        XCTAssertTrue(downloads.records.isEmpty)
    }

    // parity: zoom.page
    func testPageZoomAppliesToTheView() async throws {
        server.route("/a", .page(title: "page A"))
        let engine = engine()
        try await load(engine, "/a", title: "page A")
        engine.setZoomFactor(1.5)
        XCTAssertEqual(engine.zoomFactor, 1.5)
        XCTAssertEqual(engine.webView.pageZoom, 1.5)
    }

    // parity: peek.shift-click
    func testAShiftClickedLinkGoesToPeekAndThePageStays() async throws {
        server.route("/a", .page(title: "page A", body: "<a id='link' href='/b'>to B</a>"))
        server.route("/b", .page(title: "page B"))
        let engine = engine()
        var peeked: [URL] = []
        engine.linkPeekHandler = { peeked.append($0) }
        try await load(engine, "/a", title: "page A")
        _ = try await TestWait.answer("the page to take the Shift-click") {
            try await engine.webView.evaluateJavaScript("""
            document.getElementById('link').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, shiftKey: true })); true
            """)
        }
        try await wait("the link to reach Peek") { !peeked.isEmpty }
        XCTAssertEqual(peeked, [server.url("/b")])
        XCTAssertEqual(engine.webView.title, "page A")
    }

    // parity: media.state
    func testThePageProbeReportsAPlayingVideosTitle() async throws {
        server.route("/a", .page(title: "page A", body: """
        <video id='v' muted></video><script>
        navigator.mediaSession.metadata = new MediaMetadata({ title: 'Song', artist: 'Band' });
        </script>
        """))
        let engine = engine()
        var states: [WebMediaState] = []
        let subscription = engine.mediaStatePublisher.sink { states.append($0) }
        defer { subscription.cancel() }
        try await load(engine, "/a", title: "page A")
        try await wait("a media report with the track") { states.last?.title == "Song" }
        XCTAssertEqual(states.last?.artist, "Band")
        XCTAssertEqual(states.last?.isPlaying, false)
    }
}
