import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// The reader opens straight to its article. Seen on build 1549: its first
/// frame was its bare background (near white in the light theme), because a
/// web view draws nothing until its web process has loaded and laid out the
/// document. Now the reader is put in the tab's card unseen, and shown once
/// its page has drawn (`ReaderCenter.staged`, `ReaderPage.whenDrawn`).
@MainActor
final class ReaderOpeningTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private var window: NSWindow?

    override func setUp() async throws {
        server = try WebKitFixtureServer()
        for path in [SelfTestReaderFixture.articlePath, SelfTestReaderFixture.plainPath, SelfTestReaderFixture.picturePath] {
            server.route(path) { request in
                let found = SelfTestReaderFixture.response(forPathAndQuery: request.path)!
                return .init(type: found.type, body: found.body)
            }
        }
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window?.close()
        window = nil
        server.stop()
        server = nil
    }

    // MARK: Helpers

    /// Holds a reader's page as "not drawn yet" until the test says it has drawn.
    private final class Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private(set) var isOpen = false
        private(set) var waiting = 0

        @MainActor
        func wait() async {
            if isOpen { return }
            waiting += 1
            await withCheckedContinuation { waiters.append($0) }
        }

        @MainActor
        func open() {
            isOpen = true
            let all = waiters
            waiters = []
            for waiter in all { waiter.resume() }
        }
    }

    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-reader-opening-\(UUID().uuidString)")
        return BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
    }

    private func wait(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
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

    /// A selected tab showing `path`, loaded.
    private func tab(in model: BrowserViewModel, showing path: String) async throws -> (tab: SidebarModel.Tab, engine: any WebEngine) {
        let url = server.url(path)
        let tab = model.store.addTab(kind: .today, title: "Reader", url: url)
        model.store.selectTab(tab.id)
        let engine = model.engineHost.engine(for: tab, profileID: model.profileID(for: tab))
        engine.load(url)
        try await wait("\(path) to load") { !engine.isLoading && engine.currentURL == url && engine.pageTitle?.isEmpty == false }
        return (tab, engine)
    }

    /// A model whose reader holds every page as not drawn until `gate` opens, and a tab on the article.
    private func stagedReader() async throws -> (model: BrowserViewModel, tab: SidebarModel.Tab, engine: any WebEngine, gate: Gate) {
        let model = makeModel()
        let gate = Gate()
        model.reader.pageDrawn = { _ in await gate.wait() }
        let (tab, engine) = try await tab(in: model, showing: SelfTestReaderFixture.articlePath)
        model.toggleReader(tabID: tab.id)
        try await wait("the reader's page to be put in the card") { model.reader.mounted(for: tab.id) != nil }
        return (model, tab, engine, gate)
    }

    private func sampleArticle() -> ReaderArticle {
        ReaderArticle(sourceURL: URL(string: "https://news.example/story")!, title: "The Keeper", siteName: "The Coastal Review",
                      body: [.element(ReaderElement(.p, children: [.text("For thirty-one winters the lamp on Skerry rock was lit by hand.")]))])
    }

    // MARK: Shown once drawn

    func testTheReaderIsNotShownUntilItsPageHasDrawnTheArticle() async throws {
        let (model, tab, engine, gate) = try await stagedReader()
        let staged = try XCTUnwrap(model.reader.mounted(for: tab.id))
        // In the card, unseen: to everything else the reader is still opening.
        XCTAssertFalse(model.reader.isShowing(tab.id))
        XCTAssertNil(model.reader.session(for: tab.id))
        XCTAssertTrue(model.reader.opening.contains(tab.id))
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .opening)
        XCTAssertEqual(model.readerMenuTitle(in: model.store.keyWindowID), "Show Reader")
        let pageColour = PageColor(red: 0.2, green: 0.4, blue: 0.6)
        XCTAssertEqual(model.reader.toolbarTint(forPage: tab.id, pageColor: pageColour, isDark: false), pageColour,
                       "the toolbar keeps the page's colour while the page is what is seen")
        XCTAssertEqual(staged.article.title, SelfTestReaderFixture.articleTitle)

        // A second press meanwhile changes nothing: one reader, still waiting.
        model.toggleReader(tabID: tab.id)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(model.reader.mounted(for: tab.id)?.id, staged.id)
        XCTAssertFalse(model.reader.isShowing(tab.id))
        XCTAssertEqual(gate.waiting, 1)

        gate.open()
        try await wait("the reader to be shown") { model.reader.isShowing(tab.id) }
        // The same reader, the same page: it was not made again to be shown.
        XCTAssertEqual(model.reader.session(for: tab.id)?.id, staged.id)
        XCTAssertTrue(model.reader.session(for: tab.id)?.page === staged.page)
        XCTAssertTrue(model.reader.staged.isEmpty)
        XCTAssertFalse(model.reader.opening.contains(tab.id))
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .showing)
        XCTAssertNotEqual(model.reader.toolbarTint(forPage: tab.id, pageColor: pageColour, isDark: false), pageColour)
    }

    func testATabThatGoesToAnotherPageWhileItsReadersPageDrawsGetsNoReader() async throws {
        let (model, tab, engine, gate) = try await stagedReader()
        let elsewhere = server.url(SelfTestReaderFixture.plainPath)
        engine.load(elsewhere)
        try await wait("the other page") { !engine.isLoading && engine.currentURL == elsewhere }
        gate.open()
        try await wait("the opening to end") { !model.reader.opening.contains(tab.id) }
        XCTAssertFalse(model.reader.isShowing(tab.id))
        XCTAssertNil(model.reader.mounted(for: tab.id), "the reader made for the page that has gone is not left in the card")
        XCTAssertNil(model.toast, "nothing to tell anyone")
    }

    func testAClosedTabsReaderThatWasStillDrawingGoesWithIt() async throws {
        let (model, tab, _, gate) = try await stagedReader()
        model.reader.forget(tabID: tab.id)
        XCTAssertNil(model.reader.mounted(for: tab.id))
        gate.open()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(model.reader.isShowing(tab.id))
        XCTAssertTrue(model.reader.staged.isEmpty)
        XCTAssertNil(model.toast)
    }

    /// A new setting while the reader's page draws reaches that page too.
    func testAStagedReaderTakesAChangedSetting() async throws {
        let (model, tab, _, gate) = try await stagedReader()
        let staged = try XCTUnwrap(model.reader.mounted(for: tab.id))
        try await wait("the staged page's document") { !staged.page.webView.isLoading }
        model.reader.appearance.theme = .sepia
        var theme: String?
        for _ in 0..<200 where theme != "sepia" {
            theme = await withCheckedContinuation { continuation in
                staged.page.readAppearanceAttributes { continuation.resume(returning: $0["data-theme"]) }
            }
            if theme != "sepia" { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(theme, "sepia")
        gate.open()
        try await wait("the reader to be shown") { model.reader.isShowing(tab.id) }
        model.reader.appearance.theme = .auto
    }

    // MARK: When a page counts as drawn

    /// In no window there is nothing to draw on: the page counts as drawn as soon as its article is laid out, not before.
    func testAPageInNoWindowCountsAsDrawnOnceItsArticleIsLaidOut() async throws {
        let page = ReaderPage()
        var hadContent = false
        page.onContent = { hadContent = true }
        page.show(sampleArticle(), appearance: ReaderAppearance())
        XCTAssertNil(page.drawn, "not drawn before its document is there")
        XCTAssertFalse(page.hasContent)
        await page.whenDrawn()
        XCTAssertEqual(page.drawn, .notInView)
        XCTAssertTrue(hadContent, "it counted as drawn before its article was laid out")
        XCTAssertTrue(page.hasContent)
        // Asked again, it answers at once.
        await page.whenDrawn()
    }

    /// A page whose document never comes is never drawn: at its limit the wait ends, and the page says so.
    func testAPageWhoseDocumentNeverComesIsNeverDrawn() async throws {
        let page = ReaderPage()
        page.drawnLimit = 0.15
        // The page never hears that its document came or loaded.
        page.webView.navigationDelegate = nil
        let started = Date()
        page.show(sampleArticle(), appearance: ReaderAppearance())
        await page.whenDrawn()
        XCTAssertEqual(page.drawn, .never)
        XCTAssertFalse(page.hasContent)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.14)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// No clock makes a page count as drawn while its document is on its way (1615 clips,
    /// point 3: a one-second limit showed the reader empty for 1.3 s). The limit is long, and a
    /// page that has its content before the limit is not turned into "never" by it afterwards.
    func testTheLimitIsLongAndDoesNotUndoContent() async throws {
        XCTAssertGreaterThanOrEqual(ReaderPage().drawnLimit, 5, "a web process started on a busy Mac needs seconds")
        let page = ReaderPage()
        page.drawnLimit = 0.4
        page.show(sampleArticle(), appearance: ReaderAppearance())
        await page.whenDrawn()
        XCTAssertEqual(page.drawn, .notInView)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(page.drawn, .notInView)
    }

    /// A photo story (modelled on a Medium story with many large photographs): its text is
    /// there long before its last picture, and the reader does not wait for the pictures.
    /// A document finishes loading only with its last picture, so the page asks for its
    /// content when the document is committed.
    func testAPhotoStorysTextCountsBeforeItsSlowPicturesHaveLoaded() async throws {
        let pictureDelay: TimeInterval = 2.5
        server.route("/slow-photo.png") { _ in
            Thread.sleep(forTimeInterval: pictureDelay)
            return .init(type: "image/png", body: SelfTestReaderFixture.response(forPathAndQuery: SelfTestReaderFixture.picturePath)!.body)
        }
        var photo = ReaderElement(.img)
        photo.src = server.url("/slow-photo.png").absoluteString
        photo.alt = "Two cranes"
        photo.width = 1400
        photo.height = 933
        var body: [ReaderNode] = [.element(ReaderElement(.figure, children: [.element(photo)]))]
        for index in 0 ..< 12 {
            body.append(.element(ReaderElement(.p, children: [.text("Paragraph \(index): the cranes cross the valley each spring, and the refuge counts them at dawn.")])))
        }
        let story = ReaderArticle(sourceURL: URL(string: "https://stories.example/flight")!, title: "A Flight Over the Valley",
                                  siteName: "Field Notes", body: body)
        let page = ReaderPage()
        var loadedAt: Date?
        page.onLoad = { loadedAt = Date() }
        let started = Date()
        page.show(story, appearance: ReaderAppearance())
        await page.whenDrawn()
        let drawnAfter = Date().timeIntervalSince(started)
        XCTAssertEqual(page.drawn, .notInView)
        XCTAssertTrue(page.hasContent)
        XCTAssertNil(loadedAt, "the page waited for its document to finish loading, which waits for the slow picture")
        XCTAssertLessThan(drawnAfter, pictureDelay - 0.5, "the text was held back by the picture")
        let text = try await ReaderWebKitEvaluation.evaluate("document.querySelector('main').innerText", in: page.webView)
        XCTAssertTrue(text.contains("A Flight Over the Valley") && text.contains("Paragraph 11"), "counted as drawn without its text: \(text.prefix(120))")
        try await wait("the slow picture") { loadedAt != nil }
        XCTAssertEqual(page.drawn, .notInView, "the finished load changed nothing")
    }

    /// A document with nothing in it is not content: the page waits for the document to
    /// finish loading before it gives up asking, and an article's page always has its header.
    func testAnEmptyColumnIsNotContent() async throws {
        let page = ReaderPage()
        var contentAt: Date?, loadedAt: Date?
        page.onContent = { contentAt = Date() }
        page.onLoad = { loadedAt = Date() }
        page.loadDocument("<!doctype html><html><body><main></main></body></html>")
        await page.whenDrawn()
        let content = try XCTUnwrap(contentAt), loaded = try XCTUnwrap(loadedAt)
        XCTAssertGreaterThanOrEqual(content, loaded, "an empty column counted as content before the document had finished")
    }

    /// The page's web process ended: no article will be drawn.
    func testAPageWhoseWebProcessEndedIsNeverDrawn() async throws {
        let page = ReaderPage()
        page.show(sampleArticle(), appearance: ReaderAppearance())
        page.webViewWebContentProcessDidTerminate(page.webView)
        await page.whenDrawn()
        XCTAssertEqual(page.drawn, .never)
    }

    // MARK: Never shown empty

    /// A reader whose page never gets the article is not shown: the tab's page stays, the
    /// opening ends, and the person is told.
    func testAReaderWhosePageNeverGetsTheArticleIsNotShown() async throws {
        let model = makeModel()
        var made: ReaderPage?
        model.reader.pageDrawn = { page in
            made = page
            page.webViewWebContentProcessDidTerminate(page.webView)
            await page.whenDrawn()
        }
        let (tab, engine) = try await tab(in: model, showing: SelfTestReaderFixture.articlePath)
        model.toggleReader(tabID: tab.id)
        try await wait("the opening to end") { made != nil && !model.reader.opening.contains(tab.id) }
        XCTAssertEqual(made?.drawn, .never)
        XCTAssertFalse(model.reader.isShowing(tab.id), "an empty reader was shown")
        XCTAssertNil(model.reader.mounted(for: tab.id), "the empty reader was left in the card")
        XCTAssertTrue(model.reader.staged.isEmpty)
        XCTAssertEqual(model.toast?.message, "The reader could not open this page")
        // The page is still an article: the button is back, and a second try can work.
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
        model.reader.pageDrawn = { await $0.whenDrawn() }
        model.toggleReader(tabID: tab.id)
        try await wait("the reader to be shown on the second try") { model.reader.isShowing(tab.id) }
        XCTAssertEqual(model.reader.session(for: tab.id)?.page.hasContent, true)
    }

    /// Whenever a reader is shown through the model, its page has the article laid out.
    func testAShownReaderAlwaysHasItsArticleLaidOut() async throws {
        let model = makeModel()
        let (tab, _) = try await tab(in: model, showing: SelfTestReaderFixture.articlePath)
        model.toggleReader(tabID: tab.id)
        try await wait("the reader to be shown") { model.reader.isShowing(tab.id) }
        let page = try XCTUnwrap(model.reader.session(for: tab.id)?.page)
        XCTAssertTrue(page.hasContent)
        XCTAssertNotEqual(page.drawn, .never)
        XCTAssertNotNil(page.drawn)
    }

    /// A page shown again (a test's second document) waits for that document, not the first.
    func testANewDocumentIsWaitedForAfresh() async throws {
        let page = ReaderPage()
        page.show(sampleArticle(), appearance: ReaderAppearance())
        await page.whenDrawn()
        page.show(sampleArticle(), appearance: ReaderAppearance())
        XCTAssertNil(page.drawn)
        await page.whenDrawn()
        XCTAssertEqual(page.drawn, .notInView)
    }

    /// A window far off every screen (as the other window tests put theirs) is one nobody sees,
    /// and WebKit draws no frame in it: the page does not wait for one. Checked 2026-11-30: with
    /// this rule left out, the page waited the whole of `drawnGrace` there and no frame came.
    func testAPageInAWindowNobodySeesDoesNotWaitForAFrame() async throws {
        _ = NSApplication.shared
        let page = ReaderPage()
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 500),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        self.window = window
        page.webView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView = page.webView
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(page.canDraw, "a window off every screen counts as seen: the wait for a frame would be tested on the owner's screen")
        var contentAt: Date?
        page.onContent = { contentAt = Date() }
        page.show(sampleArticle(), appearance: ReaderAppearance())
        XCTAssertNil(page.drawn)
        await page.whenDrawn()
        let content = try XCTUnwrap(contentAt, "it counted as drawn before its article was laid out")
        XCTAssertEqual(page.drawn, .notInView)
        XCTAssertLessThan(Date().timeIntervalSince(content), ReaderPage.drawnGrace)
    }

    /// A page in a hidden view is not drawn either.
    func testAPageInAHiddenViewCannotDraw() {
        let page = ReaderPage()
        XCTAssertFalse(page.canDraw, "in no window")
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        holder.addSubview(page.webView)
        holder.isHidden = true
        XCTAssertFalse(page.canDraw)
    }

    // MARK: What is seen meanwhile

    /// The card as drawn (offscreen, the window never ordered in): the level of grey at its middle.
    private func middle(of model: BrowserViewModel, tab: SidebarModel.Tab, engine: any WebEngine, dark: Bool) throws -> (red: Double, green: Double, blue: Double) {
        let size = NSSize(width: 600, height: 400)
        // The tab's page, as a plain red card under the reader.
        let view = Color(.sRGB, red: 1, green: 0, blue: 0).readerOverlay(model, tabID: tab.id, engine: engine)
            .frame(width: size.width, height: size.height)
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        for _ in 0 ..< 2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        // Left of the article's column, where the reader draws only its background.
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let color = try XCTUnwrap(rep.colorAt(x: Int(20 * scale), y: Int(size.height / 2 * scale)))
        return (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }

    /// While the reader's page draws, the tab's page is what is seen: no reader, no blank card.
    /// Once shown, the reader is on its own background, dark in dark appearance: never white.
    func testTheTabsPageStaysInViewUntilTheReaderIsShownOnItsOwnBackground() async throws {
        let (model, tab, engine, gate) = try await stagedReader()
        for dark in [false, true] {
            let seen = try middle(of: model, tab: tab, engine: engine, dark: dark)
            XCTAssertGreaterThan(seen.red, 0.8, "the tab's page is not what is seen while the reader's page draws: \(seen)")
            XCTAssertLessThan(seen.green, 0.3, "\(seen)")
            XCTAssertLessThan(seen.blue, 0.3, "\(seen)")
        }
        gate.open()
        try await wait("the reader to be shown") { model.reader.isShowing(tab.id) }

        let light = try middle(of: model, tab: tab, engine: engine, dark: false)
        let lightBackground = ReaderAppearance().backgroundColor(isDark: false)
        XCTAssertEqual(light.red, lightBackground.red, accuracy: 0.04, "\(light)")
        XCTAssertEqual(light.green, lightBackground.green, accuracy: 0.04, "\(light)")
        XCTAssertEqual(light.blue, lightBackground.blue, accuracy: 0.04, "\(light)")

        let dark = try middle(of: model, tab: tab, engine: engine, dark: true)
        let darkBackground = ReaderAppearance().backgroundColor(isDark: true)
        XCTAssertEqual(dark.red, darkBackground.red, accuracy: 0.06, "\(dark)")
        XCTAssertEqual(dark.green, darkBackground.green, accuracy: 0.06, "\(dark)")
        XCTAssertEqual(dark.blue, darkBackground.blue, accuracy: 0.06, "\(dark)")
        XCTAssertLessThan(dark.red + dark.green + dark.blue, 0.6, "the reader's card is light in dark appearance: \(dark)")
    }
}
