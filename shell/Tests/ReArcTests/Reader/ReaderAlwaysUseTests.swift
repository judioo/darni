import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// A page with a zoom, for the address field's row of buttons.
private final class StillEngine: WebEngine {
    var currentURL: URL?
    var pageTitle: String?
    var isLoading = false
    var loadProgress = 1.0
    var isCrashed = false
    var canGoBack = false
    var canGoForward = false
    var securityState = WebSecurityState.secure
    var faviconData: Data?
    var pageColor: PageColor?
    var mediaState = WebMediaState.silent
    var mediaStatePublisher: AnyPublisher<WebMediaState, Never> { Empty().eraseToAnyPublisher() }
    var linkPeekHandler: ((URL) -> Void)?
    var automaticPeekSourceURL: URL?
    var zoomFactor = 1.0
    let pagePrompts = PagePromptCenter()

    init(url: URL, zoom: Double) {
        currentURL = url
        zoomFactor = zoom
    }

    func load(_ url: URL) { currentURL = url }
    func reload(ignoringCache: Bool) {}
    func stopLoading() {}
    func goBack() {}
    func goForward() {}
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) {}
    func setZoomFactor(_ factor: Double) { zoomFactor = factor }
    func makeView() -> AnyView { AnyView(Color.white) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}

/// Orchestrator's decision for the owner's Reader request (2026-12-07):
/// "Always use Reader on <site>" from Reader's quick menu, with the reader's
/// look kept per site, listed and removable in Settings; and a Reader button
/// that is easier to find (its size, its tooltip, a one-time hint).
@MainActor
final class ReaderAlwaysUseTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private let sepia = ReaderAppearance(font: .sans, size: 5, width: .wide, theme: .sepia)
    /// Another article of the same site: the fixture's article at another address (the server answers by path).
    private static let nextArticle = SelfTestReaderFixture.articlePath + "?next=1"

    override func setUp() async throws {
        server = try WebKitFixtureServer()
        for path in [SelfTestReaderFixture.articlePath, SelfTestReaderFixture.plainPath] {
            server.route(path) { request in
                let found = SelfTestReaderFixture.response(forPathAndQuery: request.path)!
                return .init(type: found.type, body: found.body)
            }
        }
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
    }

    /// A model whose reader keeps its settings in a scratch domain.
    private func makeModel() -> BrowserViewModel {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-reader-always-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        let domain = "darni-reader-always-\(UUID().uuidString)"
        model.reader = ReaderCenter(defaults: UserDefaults(suiteName: domain)!)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: domain) }
        return model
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
    private func tab(in model: BrowserViewModel, showing path: String) async throws -> (tab: Tab, engine: any WebEngine) {
        let url = server.url(path)
        let tab = model.store.addTab(kind: .today, title: "Reader", url: url)
        model.store.selectTab(tab.id)
        let engine = model.engineHost.engine(for: tab, profileID: model.profileID(for: tab))
        engine.load(url)
        try await load(path, in: engine)
        return (tab, engine)
    }

    private func load(_ path: String, in engine: any WebEngine) async throws {
        let url = server.url(path)
        if engine.currentURL != url { engine.load(url) }
        // Not while the load is only asked for: the address is the new one at once, and the
        // page before is still the document (a look then asks nothing, `pageIsOnItsWay`).
        try await wait("\(path) to load") {
            !engine.isLoading && !engine.hasPendingLoad && engine.currentURL == url && engine.pageTitle?.isEmpty == false
        }
    }

    /// The look at a shown page, as its view's task runs it (`ReaderLook`). That the view
    /// starts it by itself is `ReaderLookTriggerTests`.
    private func look(_ model: BrowserViewModel, _ tab: Tab, _ engine: any WebEngine) async {
        await model.keepLookingForReaderArticle(forPage: tab.id, engine: engine, pauses: [])
    }

    /// The page view's task looks again each time the page's loading flag or address changes.
    /// The fixture's next article has the first one's title, so "loaded" can be seen before
    /// its navigation starts: look, as the task does, until `done` or the time is up.
    private func lookUntil(_ what: String, _ model: BrowserViewModel, _ tab: Tab, _ engine: any WebEngine,
                           timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
                           _ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            if !engine.isLoading { await look(model, tab, engine) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func article(at url: String) -> ReaderArticle {
        ReaderArticle(sourceURL: URL(string: url)!, title: "A story", siteName: "News", body: [])
    }

    // MARK: Always use Reader

    func testASitesArticlesOpenInReaderByThemselvesOnceTheRuleIsOn() async throws {
        let model = makeModel()
        model.reader.buttonHint.markShown() // the one-time hint has its own test
        let (tab, engine) = try await tab(in: model, showing: SelfTestReaderFixture.articlePath)
        await look(model, tab, engine)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .available)
        XCTAssertFalse(model.reader.isShowing(tab.id), "with no rule the page stays as it is")

        // Reader, then its quick menu's switch.
        model.toggleReader(tabID: tab.id)
        try await wait("the reader") { model.reader.isShowing(tab.id) }
        XCTAssertTrue(model.canSetAlwaysUseReader(forPage: tab.id))
        XCTAssertEqual(model.readerSiteName(forPage: tab.id), "127.0.0.1")
        model.setAlwaysUseReader(true, forPage: tab.id)
        XCTAssertTrue(model.alwaysUsesReader(forPage: tab.id))
        XCTAssertEqual(model.reader.siteRules.sites, ["127.0.0.1"])

        // Another article of the site: straight into Reader, with no click and no notice.
        model.closeReader(tabID: tab.id)
        try await load(Self.nextArticle, in: engine)
        try await lookUntil("the reader opened by itself", model, tab, engine) { model.reader.isShowing(tab.id) }
        XCTAssertEqual(model.reader.session(for: tab.id)?.article.sourceURL, server.url(Self.nextArticle))
        XCTAssertNil(model.toast, "it says nothing")
    }

    func testAReaderThePersonLeftStaysClosedUntilThePageGoesElsewhere() async throws {
        let model = makeModel()
        let (tab, engine) = try await tab(in: model, showing: SelfTestReaderFixture.articlePath)
        model.reader.show(article(at: server.url(SelfTestReaderFixture.articlePath).absoluteString), tabID: tab.id) { _, _ in }
        model.setAlwaysUseReader(true, forPage: tab.id)
        await look(model, tab, engine)

        // The person leaves Reader: the same page's look does not open it again.
        model.closeReader(tabID: tab.id)
        await look(model, tab, engine)
        XCTAssertFalse(model.openReaderByItselfIfAlways(forPage: tab.id, engine: engine))
        XCTAssertFalse(model.reader.isShowing(tab.id), "the person's choice stands on this page")
        XCTAssertFalse(model.reader.opening.contains(tab.id))

        // The page goes to another article of the site: the rule applies again.
        try await load(Self.nextArticle, in: engine)
        try await lookUntil("the next article opens in Reader", model, tab, engine) { model.reader.isShowing(tab.id) }
    }

    func testAPageThatIsNoArticleStaysAsItIsOnASiteWithTheRule() async throws {
        let model = makeModel()
        let (tab, engine) = try await tab(in: model, showing: SelfTestReaderFixture.plainPath)
        model.reader.show(article(at: server.url(SelfTestReaderFixture.articlePath).absoluteString), tabID: tab.id) { _, _ in }
        model.setAlwaysUseReader(true, forPage: tab.id)
        model.reader.close(tabID: tab.id)
        await look(model, tab, engine)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(model.reader.isShowing(tab.id))
        XCTAssertFalse(model.reader.opening.contains(tab.id))
        XCTAssertNil(model.toast, "no \"No article\" notice for an opening nobody asked for")
    }

    func testTheSitesLookIsItsOwnAndTheAppsLookIsLeftAlone() {
        let model = makeModel()
        let ruled = UUID(), other = UUID()
        model.reader.show(article(at: "https://news.example/one"), tabID: ruled) { _, _ in }
        model.reader.show(article(at: "https://elsewhere.example/two"), tabID: other) { _, _ in }
        let appLook = model.reader.appearance

        // On, the site starts from the look its reader shows.
        model.setAlwaysUseReader(true, forPage: ruled)
        XCTAssertEqual(model.reader.siteRules.look(for: URL(string: "https://news.example/")), appLook)

        // A change in the ruled reader's menu is the site's.
        model.reader.setLook(sepia, forReaderOf: ruled)
        XCTAssertEqual(model.reader.look(forReaderOf: ruled), sepia)
        XCTAssertEqual(model.reader.appearance, appLook, "the app's look is unchanged")
        XCTAssertEqual(model.reader.look(forReaderOf: other), appLook, "another site's reader keeps the app's look")

        // A change in the other reader's menu is the app's, and leaves the site's look.
        let wide = ReaderAppearance(font: .serif, size: 2, width: .narrow, theme: .dark)
        model.reader.setLook(wide, forReaderOf: other)
        XCTAssertEqual(model.reader.appearance, wide)
        XCTAssertEqual(model.reader.look(forReaderOf: ruled), sepia)

        // The toolbar over the ruled reader takes the site's colour.
        XCTAssertEqual(model.reader.toolbarTint(forPage: ruled, pageColor: nil, isDark: false), sepia.backgroundColor(isDark: false))

        // Off: the site's readers take the app's look again.
        model.setAlwaysUseReader(false, forPage: ruled)
        XCTAssertEqual(model.reader.look(forReaderOf: ruled), wide)
        XCTAssertTrue(model.reader.siteRules.isEmpty)
    }

    func testTheRulesAreKeptPerMacAndReadAgainAtTheNextStart() {
        let domain = "darni-reader-always-keep-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: domain) }
        let first = ReaderCenter(defaults: UserDefaults(suiteName: domain)!)
        let tab = UUID()
        first.show(article(at: "https://www.news.example/one"), tabID: tab) { _, _ in }
        first.setAlwaysUseReader(true, forReaderOf: tab)
        first.setLook(sepia, forReaderOf: tab)
        let next = ReaderCenter(defaults: UserDefaults(suiteName: domain)!)
        XCTAssertEqual(next.siteRules.sites, ["news.example"])
        XCTAssertEqual(next.look(forPageAt: URL(string: "https://news.example/two")), sepia)
        XCTAssertTrue(next.opensByItself(tabID: UUID(), url: URL(string: "https://news.example/two")))
    }

    func testAPrivateWindowNeverAddsASite() {
        let model = makeModel()
        let window = model.openPrivateWindow()
        let page = window.selectedTabID
        model.reader.show(article(at: "https://private.example/story"), tabID: page) { _, _ in }
        XCTAssertFalse(model.canSetAlwaysUseReader(forPage: page))
        model.setAlwaysUseReader(true, forPage: page)
        XCTAssertTrue(model.reader.siteRules.isEmpty, "nothing about a private window's pages is kept")
    }

    // MARK: The quick menu and Settings (off screen)

    private func mount<V: View>(_ view: V, size: NSSize = NSSize(width: 360, height: 360)) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size)
        AccessibilityTree.setAssistiveClient(true)
        addTeardownBlock { @MainActor in
            AccessibilityTree.setAssistiveClient(false)
            window.close()
        }
        settle(host)
        return host
    }

    private func settle(_ host: NSView, passes: Int = 2) {
        for _ in 0 ..< passes {
            host.layoutSubtreeIfNeeded()
            _ = host.accessibilityChildren()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
    }

    private func element(_ label: String, in host: NSView) -> AnyObject? {
        AccessibilityTree.element(labelled: label, in: host, maxDepth: 28)
    }

    func testTheQuickMenuHasTheSwitchForTheSiteAndItWorks() throws {
        let model = makeModel()
        let tab = UUID()
        model.reader.show(article(at: "https://news.example/one"), tabID: tab) { _, _ in }
        let host = mount(ReaderSettingsView(model: model, pageID: tab))
        let title = ReaderAlwaysRow.title("news.example")
        XCTAssertEqual(title, "Always use Reader on news.example")
        let toggle = try XCTUnwrap(element(title, in: host), "the switch, named for the site")
        XCTAssertEqual(toggle.accessibilityPerformPress?(), true)
        XCTAssertTrue(TestWait.until("the rule is on", timeout: 5) { model.reader.alwaysUsesReader(for: URL(string: "https://news.example/two")) })
        // The menu's look controls now change the site's look.
        let larger = try XCTUnwrap(element("Larger text", in: host))
        let before = model.reader.appearance
        XCTAssertEqual(larger.accessibilityPerformPress?(), true)
        XCTAssertEqual(model.reader.look(forReaderOf: tab).size, before.size + 1)
        XCTAssertEqual(model.reader.appearance, before, "the app's look is unchanged")
        // And off again from the same switch.
        settle(host)
        XCTAssertEqual(try XCTUnwrap(element(title, in: host)).accessibilityPerformPress?(), true)
        XCTAssertTrue(TestWait.until("the rule is off", timeout: 5) { model.reader.siteRules.isEmpty })
    }

    func testAPrivateWindowsQuickMenuHasNoSwitch() {
        let model = makeModel()
        let window = model.openPrivateWindow()
        model.reader.show(article(at: "https://private.example/story"), tabID: window.selectedTabID) { _, _ in }
        let host = mount(ReaderSettingsView(model: model, pageID: window.selectedTabID))
        XCTAssertNotNil(element("Larger text", in: host), "the look controls are there")
        XCTAssertNil(element(ReaderAlwaysRow.title("private.example"), in: host))
    }

    func testSettingsListsTheSitesAndRemovesOne() throws {
        let model = makeModel()
        for (index, url) in ["https://news.example/a", "https://www.another.example/b"].enumerated() {
            let tab = UUID()
            model.reader.show(article(at: url), tabID: tab) { _, _ in }
            model.setAlwaysUseReader(true, forPage: tab)
            XCTAssertEqual(model.reader.siteRules.sites.count, index + 1)
        }
        let host = mount(ReaderSitesSettingsGroup(model: model).frame(width: 520), size: NSSize(width: 560, height: 300))
        XCTAssertNotNil(element("Remove another.example", in: host))
        let remove = try XCTUnwrap(element("Remove news.example", in: host))
        XCTAssertEqual(remove.accessibilityPerformPress?(), true)
        XCTAssertEqual(model.reader.siteRules.sites, ["another.example"])
        XCTAssertTrue(TestWait.until("the list follows", timeout: 5) { self.settle(host, passes: 1); return self.element("Remove news.example", in: host) == nil })
        XCTAssertFalse(model.reader.opensByItself(tabID: UUID(), url: URL(string: "https://news.example/c")))
        XCTAssertFalse(ReaderSitesSettingsGroup.detail(isEmpty: true).contains("—"), "Darni copy")
    }

    // MARK: Finding the button

    func testTheFirstReadablePageShowsTheHintOnceAndNeverAgain() async throws {
        let model = makeModel()
        XCTAssertFalse(model.reader.buttonHint.wasShown)
        let (tab, engine) = try await tab(in: model, showing: SelfTestReaderFixture.plainPath)
        await look(model, tab, engine)
        XCTAssertNil(model.toast, "a page that is no article shows no hint")
        XCTAssertFalse(model.reader.buttonHint.wasShown)

        try await load(SelfTestReaderFixture.articlePath, in: engine)
        await look(model, tab, engine)
        XCTAssertEqual(model.toast?.message, BrowserViewModel.readerHintMessage)
        XCTAssertEqual(model.toast?.keycaps, ["⌥⌘R"])
        XCTAssertTrue(model.reader.buttonHint.wasShown)
        XCTAssertFalse(BrowserViewModel.readerHintMessage.contains("—") || BrowserViewModel.readerHintMessage.contains(";"), "Darni copy")

        model.toast = nil
        try await load(Self.nextArticle, in: engine)
        try await lookUntil("the next article is judged", model, tab, engine) {
            !engine.isLoading && model.reader.availability(for: tab.id, url: engine.currentURL) == .article
        }
        await look(model, tab, engine)
        XCTAssertNil(model.toast, "never again")
    }

    func testTheButtonSaysItsKeyAndMatchesTheZoomButtonsSize() throws {
        XCTAssertTrue(ReaderAddressButton.help(showing: false).contains("⌥⌘R"))
        XCTAssertTrue(ReaderAddressButton.help(showing: true).contains("⌥⌘R"))
        XCTAssertTrue(ReaderAddressButton.help(showing: false).hasPrefix("Show Reader"))
        XCTAssertGreaterThanOrEqual(AddressBarGlyph.field, 12, "no smaller than the field's text needs")

        // In the sidebar's field, the reader button and the zoom badge are one size.
        let model = makeModel()
        let url = URL(string: "https://news.example/one")!
        let tab = model.store.addTab(kind: .today, title: "Story", url: url)
        model.store.selectTab(tab.id)
        let engine = StillEngine(url: url, zoom: 1.25)
        model.reader.show(article(at: url.absoluteString), tabID: tab.id) { _, _ in }
        let host = mount(SidebarURLField(model: model, engine: engine, tab: tab).frame(width: 260), size: NSSize(width: 300, height: 80))
        let reader = try XCTUnwrap(element("Hide Reader", in: host))
        let zoom = try XCTUnwrap(element("Page zoom 125%", in: host))
        let readerFrame = try XCTUnwrap(reader.accessibilityFrame?() as NSRect?)
        let zoomFrame = try XCTUnwrap(zoom.accessibilityFrame?() as NSRect?)
        XCTAssertEqual(readerFrame.height, zoomFrame.height, accuracy: 0.5, "\(readerFrame) \(zoomFrame)")
        XCTAssertEqual(readerFrame.width, zoomFrame.width, accuracy: 0.5, "\(readerFrame) \(zoomFrame)")
        XCTAssertEqual(readerFrame.midY, zoomFrame.midY, accuracy: 1, "on one line")
    }
}
