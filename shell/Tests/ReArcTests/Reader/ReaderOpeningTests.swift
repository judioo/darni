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

    /// In no window there is nothing to draw on: the page counts as drawn as soon as its document has loaded, not before.
    func testAPageInNoWindowCountsAsDrawnOnceItsDocumentHasLoaded() async throws {
        let page = ReaderPage()
        var loaded = false
        page.onLoad = { loaded = true }
        page.show(sampleArticle(), appearance: ReaderAppearance())
        XCTAssertNil(page.drawn, "not drawn before its document has loaded")
        await page.whenDrawn()
        XCTAssertEqual(page.drawn, .notInView)
        XCTAssertTrue(loaded, "it counted as drawn before its document had loaded")
        // Asked again, it answers at once.
        await page.whenDrawn()
    }

    /// The wait cannot hold a reader back for good: a page whose document never loads counts as drawn at its limit.
    func testAPageWhoseDocumentNeverLoadsStopsWaitingAtItsLimit() async throws {
        let page = ReaderPage()
        page.drawnLimit = 0.15
        // The page never hears that its document loaded.
        page.webView.navigationDelegate = nil
        let started = Date()
        page.show(sampleArticle(), appearance: ReaderAppearance())
        await page.whenDrawn()
        XCTAssertEqual(page.drawn, .limit)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.14)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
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
        var loadedAt: Date?
        page.onLoad = { loadedAt = Date() }
        page.show(sampleArticle(), appearance: ReaderAppearance())
        XCTAssertNil(page.drawn)
        await page.whenDrawn()
        let loaded = try XCTUnwrap(loadedAt, "it counted as drawn before its document had loaded")
        XCTAssertEqual(page.drawn, .notInView)
        XCTAssertLessThan(Date().timeIntervalSince(loaded), ReaderPage.drawnGrace)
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
