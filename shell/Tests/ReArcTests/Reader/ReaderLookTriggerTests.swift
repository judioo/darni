import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// The place the look hung on until 2501, kept here as the control: the address field's
/// button as it was (`ReaderAddressButton`, ReaderViews.swift before the fix), a `Group`
/// whose only child is the button, with the look's task on the `Group`. With nothing
/// known of the page the `Group` is empty, and an empty `Group` in a row runs no task:
/// a modifier on a `Group` goes to each of its children, and it has none.
private struct LookOnTheButtonsGroup: View {
    let model: BrowserViewModel
    let pageID: UUID?
    let engine: (any WebEngine)?

    private struct PageKey: Equatable {
        var pageID: UUID?
        var url: URL?
        var isLoading: Bool
    }

    var body: some View {
        let state = model.readerButtonState(forPage: pageID, engine: engine)
        Group {
            if state != .hidden {
                Button("Reader") {}
            }
        }
        .task(id: PageKey(pageID: pageID, url: engine?.currentURL, isLoading: engine?.isLoading ?? true)) {
            guard let pageID, let engine else { return }
            await model.keepLookingForReaderArticle(forPage: pageID, engine: engine)
        }
    }
}

/// A row as the address field's is (`CardToolbarView`, `SidebarToolbarView`): the address,
/// then the button. The button's place matters: alone as a window's whole content, an empty
/// `Group` is one view and its task does run (seen 2026-12-12), which is not where it ships.
private struct AddressRow<Button: View>: View {
    let button: Button

    var body: some View {
        HStack(spacing: 2) {
            Text("address")
            button
        }
    }
}

/// Who asks a page whether it is an article (docs/releases/next/reader-detect-fix.md).
///
/// Until 2501 nobody did: the look hung on a view that was not there until the reader
/// had been opened once by hand, so the Reader button, the one-time hint and "Always
/// use Reader" never started by themselves. The tests of the look called
/// `keepLookingForReaderArticle` themselves, and so did the self-test: all passed.
///
/// No test here calls a look. Each one puts the app's real views in a window nobody
/// sees (never ordered in, off every screen) around a real page (WebKit, from a
/// loopback fixture server), and waits for the page to be asked by its own view.
/// `ReaderCenter.asks` counts the asks.
@MainActor
final class ReaderLookTriggerTests: XCTestCase {
    private var server: WebKitFixtureServer!
    private static let nextArticle = SelfTestReaderFixture.articlePath + "?next=1"
    private static let probePath = "/reader/look-probe"

    /// The fixture's article with the page's own traps in front of it: a script that ran in
    /// the page's world would call them (the page's `JSON.stringify`, its
    /// `querySelectorAll`, its own `isProbablyReaderable`). Each trap notes what it was
    /// asked for, so the look's calls can be told from any other script's.
    private static var probeHTML: String {
        let traps = """
        <script>
        window.lookSeen = [];
        (function () {
          var stringify = JSON.stringify;
          JSON.stringify = function (value) {
            window.lookSeen.push("stringify(" + (value && typeof value === "object" ? Object.keys(value).join(",") : typeof value) + ")");
            return stringify.apply(this, arguments);
          };
          var all = Document.prototype.querySelectorAll;
          Document.prototype.querySelectorAll = function (selector) { window.lookSeen.push("all(" + selector + ")"); return all.apply(this, arguments); };
          window.isProbablyReaderable = function () { window.lookSeen.push("isProbablyReaderable()"); return false; };
        })();
        </script>
        """
        return SelfTestReaderFixture.articleHTML.replacingOccurrences(of: "</head>", with: traps + "</head>")
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        server = try WebKitFixtureServer()
        for path in [SelfTestReaderFixture.articlePath, SelfTestReaderFixture.plainPath, SelfTestReaderFixture.picturePath] {
            server.route(path) { request in
                let found = SelfTestReaderFixture.response(forPathAndQuery: request.path)!
                return .init(type: found.type, body: found.body)
            }
        }
        server.route(Self.probePath, .html(Self.probeHTML))
        XCTAssertTrue(Self.probeHTML.contains("window.lookSeen"), "the fixture's article has no </head> to put the traps before")
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
    }

    // MARK: Fixtures

    /// A model whose reader keeps its settings in a scratch domain of its own.
    private func makeModel() -> (model: BrowserViewModel, domain: String) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-reader-trigger-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-reader-trigger-unload-\(UUID().uuidString)")!
        model.externalLinkDefaults = UserDefaults(suiteName: "darni-reader-trigger-links-\(UUID().uuidString)")!
        model.shortcutOverrides = ShortcutOverrides()
        let domain = "darni-reader-trigger-\(UUID().uuidString)"
        model.reader = ReaderCenter(defaults: UserDefaults(suiteName: domain)!)
        addTeardownBlock { @MainActor in
            // A browser window's app-wide key monitor goes with the test (TabSwitcherRecoveryTests).
            model.tabSwitcherMonitor = nil
            UserDefaults().removePersistentDomain(forName: domain)
        }
        return (model, domain)
    }

    private func wait(_ what: String, timeout: TimeInterval = 30, state: () -> String = { "" },
                      file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what) \(state())", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func loaded(_ engine: any WebEngine, _ url: URL) -> Bool {
        !engine.isLoading && !engine.hasPendingLoad && engine.currentURL == url && engine.pageTitle?.isEmpty == false
    }

    /// A selected tab showing `path`, loaded. No view shows it yet.
    private func loadedTab(in model: BrowserViewModel, showing path: String) async throws -> (tab: Tab, engine: any WebEngine) {
        let url = server.url(path)
        let tab = model.store.addTab(kind: .today, title: "Reader", url: url)
        model.selectTab(tab.id)
        let engine = model.engineHost.engine(for: tab, profileID: model.profileID(for: tab))
        if engine.currentURL != url { engine.load(url) }
        try await wait("\(path) to load") { self.loaded(engine, url) }
        return (tab, engine)
    }

    /// The page goes to `path`. A tab goes there as the shell takes it: its saved address
    /// first, then the shell's own load of the tab it shows (`loadStoredPageIfNeeded`, one
    /// load). A load the saved tab does not know of is loaded over by the saved page.
    /// A private window's page has no saved tab: its engine is asked.
    private func show(_ path: String, in engine: any WebEngine, tab: Tab? = nil, model: BrowserViewModel? = nil) async throws {
        let url = server.url(path)
        if let tab, let model {
            model.store.updateTab(tab.id, url: url)
            model.loadSelectedIfNeeded()
        } else {
            engine.load(url)
        }
        try await wait("\(path) to load", state: { "(shows \(engine.currentURL?.absoluteString ?? "nil"), loading \(engine.isLoading), pending \(engine.hasPendingLoad))" }) {
            self.loaded(engine, url)
        }
    }

    /// What is known of a page, for a failure's message.
    private func known(_ model: BrowserViewModel, _ page: UUID, _ engine: any WebEngine) -> String {
        "(shows \(engine.currentURL?.absoluteString ?? "nil"), loading \(engine.isLoading), asked \(asks(model, page)) times, "
            + "known as \(model.reader.availability(for: page, url: engine.currentURL)), button \(model.readerButtonState(forPage: page, engine: engine)))"
    }

    /// `view` in a window nobody sees: off every screen and never ordered in. It is laid out,
    /// so its tasks run as they do in a window on screen. Closed with the test, or by `window.close()`.
    @discardableResult
    private func mount<V: View>(_ view: V, size: NSSize = NSSize(width: 1100, height: 700)) -> NSWindow {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = OffscreenWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size)
        addTeardownBlock { @MainActor in window.close() }
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func asks(_ model: BrowserViewModel, _ page: UUID) -> Int { model.reader.asks[page] ?? 0 }

    /// The page was asked and answered "article": the button shows, and no look is owed.
    private func judgedArticle(_ model: BrowserViewModel, _ page: UUID, _ engine: any WebEngine) -> Bool {
        model.readerButtonState(forPage: page, engine: engine) == .available && !model.reader.wantsLook(for: page, url: engine.currentURL)
    }

    private func article(at url: URL) -> ReaderArticle {
        ReaderArticle(sourceURL: url, title: "A story", siteName: "News", body: [])
    }

    /// What the reader's settings domain holds on disk.
    private func kept(in domain: String) -> NSDictionary {
        UserDefaults(suiteName: domain)?.synchronize()
        return (UserDefaults().persistentDomain(forName: domain) ?? [:]) as NSDictionary
    }

    private func pageWorld(_ engine: any WebEngine, _ script: String) async throws -> String {
        let webView = try XCTUnwrap((engine as? WKEngine)?.webView)
        return try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: .page) { result in
                switch result {
                case .success(let value): continuation.resume(returning: value as? String ?? "not text")
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: The browser window (condition f, the real view path)

    /// A tab's page in the real browser window is asked by itself, on every load: the first,
    /// a link to a page that is no article, a link to another article, and a reload.
    /// With no window showing the page, nothing asks it.
    func testAShownTabsPageIsAskedByItsOwnViewOnEveryLoad() async throws {
        let (model, _) = makeModel()
        let (tab, engine) = try await loadedTab(in: model, showing: SelfTestReaderFixture.articlePath)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(asks(model, tab.id), 0, "a page no view shows is not asked")
        XCTAssertEqual(model.reader.availability(for: tab.id, url: engine.currentURL), .unknown)

        mount(BrowserView(model: model))
        try await wait("the page to be asked by its own view, and the button to show") { self.judgedArticle(model, tab.id, engine) }
        XCTAssertGreaterThanOrEqual(asks(model, tab.id), 1)
        // What hangs on the look started with it: the one-time hint.
        try await wait("the one-time hint") { model.toast?.message == BrowserViewModel.readerHintMessage }
        XCTAssertTrue(model.reader.buttonHint.wasShown)

        // A link to a page that is no article: asked, and no button.
        let plain = server.url(SelfTestReaderFixture.plainPath)
        try await show(SelfTestReaderFixture.plainPath, in: engine, tab: tab, model: model)
        try await wait("the page that is no article to be judged", state: { self.known(model, tab.id, engine) }) {
            model.reader.availability(for: tab.id, url: plain) == .notArticle
        }
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .hidden)

        // A link to another article: the button again.
        try await show(Self.nextArticle, in: engine, tab: tab, model: model)
        try await wait("the next article to be judged", state: { self.known(model, tab.id, engine) }) { self.judgedArticle(model, tab.id, engine) }

        // A reload: asked afresh.
        let before = asks(model, tab.id)
        engine.reload()
        try await wait("the reloaded article to be asked again", state: { self.known(model, tab.id, engine) }) {
            self.asks(model, tab.id) > before && self.judgedArticle(model, tab.id, engine)
        }
    }

    /// "Always use Reader": the site's next article opens in Reader with no click and no call
    /// (2501's known issue: it never did).
    func testAlwaysUseReaderOpensTheSitesNextArticleByItself() async throws {
        let (model, _) = makeModel()
        model.reader.buttonHint.markShown()
        let (tab, engine) = try await loadedTab(in: model, showing: SelfTestReaderFixture.articlePath)
        mount(BrowserView(model: model))
        try await wait("the button, by itself") { self.judgedArticle(model, tab.id, engine) }
        XCTAssertFalse(model.reader.isShowing(tab.id), "with no rule the page stays as it is")

        model.toggleReader(tabID: tab.id)
        try await wait("the reader") { model.reader.isShowing(tab.id) }
        model.setAlwaysUseReader(true, forPage: tab.id)
        XCTAssertEqual(model.reader.siteRules.sites, ["127.0.0.1"])
        model.closeReader(tabID: tab.id)

        try await show(Self.nextArticle, in: engine, tab: tab, model: model)
        try await wait("the next article to open in Reader by itself", state: { self.known(model, tab.id, engine) }) { model.reader.isShowing(tab.id) }
        XCTAssertEqual(model.reader.session(for: tab.id)?.article.sourceURL, server.url(Self.nextArticle))
        XCTAssertNil(model.toast, "it says nothing")
    }

    /// Each pane of a split is a shown page: both are asked.
    func testEachPaneOfASplitIsAskedByItsOwnView() async throws {
        let (model, _) = makeModel()
        model.reader.buttonHint.markShown()
        let (left, leftEngine) = try await loadedTab(in: model, showing: SelfTestReaderFixture.articlePath)
        let (right, rightEngine) = try await loadedTab(in: model, showing: SelfTestReaderFixture.plainPath)
        XCTAssertNotNil(model.store.createSplit(tabIDs: [left.id, right.id], orientation: .horizontal))
        mount(BrowserView(model: model))
        try await wait("the article's pane to be judged") { self.judgedArticle(model, left.id, leftEngine) }
        try await wait("the other pane to be judged") {
            model.reader.availability(for: right.id, url: rightEngine.currentURL) == .notArticle
        }
    }

    // MARK: The negative control (condition f)

    /// The same page, the same model, the same window nobody sees, three places for the look:
    ///
    /// 1. The place it had until 2501 (`LookOnTheButtonsGroup`): the page is never asked.
    ///    That place does run once its `Group` has a child (a reader open), which is why
    ///    ⌥⌘R "fixed" a page: the control is the shipped shape, not a view that cannot run.
    /// 2. The address field's button as it is now: it asks nothing (one place asks).
    /// 3. The page's own view (`readerOverlay`): the page is asked.
    ///
    /// On the code before the fix part 3 fails: nothing in the page's view asked.
    func testTheOldPlaceNeverAskedAndThePagesOwnViewDoes() async throws {
        let (model, _) = makeModel()
        model.reader.buttonHint.markShown()
        let (tab, engine) = try await loadedTab(in: model, showing: SelfTestReaderFixture.articlePath)

        // 1. The old place.
        let old = mount(AddressRow(button: LookOnTheButtonsGroup(model: model, pageID: tab.id, engine: engine)), size: NSSize(width: 300, height: 40))
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(asks(model, tab.id), 0, "the old place asked the page: the control does not show the bug")
        XCTAssertEqual(model.reader.availability(for: tab.id, url: engine.currentURL), .unknown)
        XCTAssertEqual(model.readerButtonState(for: tab, engine: engine), .hidden)
        old.close()

        // The old place does run when the button is there: with a reader open on another page,
        // its Group has a child and that page is asked.
        let (other, otherEngine) = try await loadedTab(in: model, showing: Self.nextArticle)
        model.reader.show(article(at: server.url(Self.nextArticle)), tabID: other.id) { _, _ in }
        let oldWithButton = mount(AddressRow(button: LookOnTheButtonsGroup(model: model, pageID: other.id, engine: otherEngine)),
                                  size: NSSize(width: 300, height: 40))
        try await wait("the old place to ask once its button is there") { self.asks(model, other.id) >= 1 }
        oldWithButton.close()
        model.reader.close(tabID: other.id)

        // 2. The button as it is now.
        let button = mount(AddressRow(button: ReaderAddressButton(model: model, pageID: tab.id, engine: engine)), size: NSSize(width: 300, height: 40))
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(asks(model, tab.id), 0, "the address field's button asked the page: there are two places that ask")
        button.close()

        // 3. The page's own view.
        mount(engine.makeView().readerOverlay(model, tabID: tab.id, engine: engine), size: NSSize(width: 600, height: 400))
        try await wait("the page's own view to ask it", state: { self.known(model, tab.id, engine) }) { self.judgedArticle(model, tab.id, engine) }
        XCTAssertGreaterThanOrEqual(asks(model, tab.id), 1)
    }

    // MARK: A private window (conditions d and e)

    /// A private window's page is asked by its own view too, and its button shows. Nothing is
    /// kept because of it: no hint (its "shown once" mark is a setting on disk), no site added
    /// to "Always use Reader", nothing in the reader's settings at all. The control is an
    /// ordinary tab in the same model: its first article does write the hint's mark.
    func testAPrivateWindowsLookKeepsNothingAndAddsNoSite() async throws {
        let (model, domain) = makeModel()
        XCTAssertEqual(kept(in: domain), [:], "the scratch settings did not start empty")
        let url = server.url(SelfTestReaderFixture.articlePath)
        let window = model.openPrivateWindow(url: url)
        let page = window.selectedTabID
        let engine = window.engine
        XCTAssertNotNil(engine.pagePrompts.privateSession, "the fixture's window is not a private one")
        try await wait("the article in the private window") { self.loaded(engine, url) }

        let privateWindow = mount(PrivateBrowserWindowView(model: model, window: window))
        try await wait("the private page to be asked by its own view") { self.judgedArticle(model, page, engine) }
        XCTAssertGreaterThanOrEqual(asks(model, page), 1)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(model.toast, "a private page showed the one-time hint")
        XCTAssertFalse(model.reader.buttonHint.wasShown, "a private page used up the one-time hint")
        XCTAssertTrue(model.reader.siteRules.isEmpty)
        XCTAssertEqual(kept(in: domain), [:], "the reader's settings hold something after a private page's look")

        // The reader in the private window, opened and left: still no site, and no switch to add one.
        model.toggleReader(pageID: page)
        try await wait("the reader in the private window") { model.reader.isShowing(page) }
        XCTAssertFalse(model.canSetAlwaysUseReader(forPage: page))
        model.setAlwaysUseReader(true, forPage: page)
        model.closeReader(pageID: page)
        XCTAssertTrue(model.reader.siteRules.isEmpty, "a private window added a site")
        XCTAssertEqual(kept(in: domain), [:])

        // The site gets the rule from an ordinary reader. The private window's next article of
        // that site is looked at by itself, the rule is read, and the list is what it was.
        let ordinary = UUID()
        model.reader.show(article(at: url), tabID: ordinary) { _, _ in }
        model.reader.setAlwaysUseReader(true, forReaderOf: ordinary)
        model.reader.close(tabID: ordinary)
        let withRule = kept(in: domain)
        XCTAssertEqual(model.reader.siteRules.sites, ["127.0.0.1"])
        XCTAssertNotEqual(withRule, [:], "the rule was not written: the comparison below would show nothing")
        try await show(Self.nextArticle, in: engine)
        try await wait("the private page's next article to be looked at by itself") { model.reader.isShowing(page) || self.judgedArticle(model, page, engine) }
        try await Task.sleep(for: .milliseconds(500))
        model.closeReader(pageID: page)
        XCTAssertEqual(model.reader.siteRules.sites, ["127.0.0.1"])
        XCTAssertEqual(kept(in: domain), withRule, "a private page's look changed the reader's settings")
        XCTAssertFalse(model.reader.buttonHint.wasShown)
        privateWindow.close()

        // The control: an ordinary tab's first article is written down (the hint, shown once).
        let (tab, tabEngine) = try await loadedTab(in: model, showing: SelfTestReaderFixture.plainPath)
        mount(BrowserView(model: model))
        model.reader.removeAlwaysUseReader(site: "127.0.0.1")
        try await show(SelfTestReaderFixture.articlePath, in: tabEngine, tab: tab, model: model)
        try await wait("the ordinary tab's article to be judged") { self.judgedArticle(model, tab.id, tabEngine) }
        try await wait("the hint for the ordinary tab") { model.reader.buttonHint.wasShown }
        XCTAssertEqual(kept(in: domain)[ReaderButtonHintStore.key] as? Bool, true, "the settings on disk do not show a write: the checks above prove nothing")
    }

    /// A private page's popup window (one page, no sidebar) is a shown page too.
    func testAPrivatePopupsPageIsAskedByItsOwnViewAndKeepsNothing() async throws {
        let (model, domain) = makeModel()
        let url = server.url(SelfTestReaderFixture.articlePath)
        let window = model.openPrivateWindow(url: url, opening: .popup)
        let page = window.selectedTabID
        try await wait("the article in the popup") { self.loaded(window.engine, url) }
        mount(PrivateWindowView(model: model, window: window), size: NSSize(width: 700, height: 500))
        try await wait("the popup's page to be asked by its own view") { self.judgedArticle(model, page, window.engine) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(model.toast)
        XCTAssertEqual(kept(in: domain), [:])
    }

    // MARK: What the look is to the page (conditions a, b and c)

    /// The look as the page's own view starts it, on a page that has set traps in its own
    /// world: it runs in the reader's world (no trap is sprung, though the script calls
    /// `JSON.stringify` and `querySelectorAll`), it leaves the page no new name or handler
    /// to reach, and the fixture server gets no request because of it.
    func testTheLookRunsInItsOwnWorldLeavesThePageNothingAndAsksTheNetworkForNothing() async throws {
        let (model, _) = makeModel()
        model.reader.buttonHint.markShown()
        let (tab, engine) = try await loadedTab(in: model, showing: Self.probePath)
        // The page's own globals and requests, before anybody looked (no view shows it yet).
        let names = "Object.getOwnPropertyNames(window).sort().join(' ') + ' | webkit: ' + typeof window.webkit + ' ' + "
            + "(window.webkit && window.webkit.messageHandlers ? Object.getOwnPropertyNames(window.webkit.messageHandlers).sort().join(' ') : 'none')"
        try await Task.sleep(for: .milliseconds(800))
        let namesBefore = try await pageWorld(engine, names)
        let requestsBefore = server.requests.map { $0.path + "?" + $0.query }
        XCTAssertEqual(asks(model, tab.id), 0)
        let seenBefore = try await pageWorld(engine, "window.lookSeen.join(' | ')")
        print("ReaderLookTriggerTests: the page's traps saw, before any look: [\(seenBefore)]")
        XCTAssertTrue(namesBefore.contains("lookSeen"), "the page's traps are not set: \(namesBefore.prefix(200))")

        mount(engine.makeView().readerOverlay(model, tabID: tab.id, engine: engine), size: NSSize(width: 600, height: 400))
        try await wait("the page to be asked by its own view") { self.judgedArticle(model, tab.id, engine) }
        try await Task.sleep(for: .seconds(1))

        // (a) Its own world: the page's functions were not the ones the script called. The look
        // asks the document for "p, pre, article" and answers with `{article: …}`
        // (Readability's `isProbablyReaderable`, `ReaderPageScripts.detectionSource`).
        // Darni's other page scripts may call the page's functions; what they ask for is not this.
        let lookCalls = ["all(p, pre, article)", "stringify(article)", "isProbablyReaderable()"]
        let seen = try await pageWorld(engine, "window.lookSeen.join(' | ')")
        for call in lookCalls {
            XCTAssertFalse(seen.contains(call), "the look called the page's own \(call): it ran in the page's world (\(seen))")
        }
        XCTAssertFalse(seen.contains("stringify("), "something answered through the page's own JSON.stringify: \(seen)")
        let control = try await pageWorld(engine, "window.lookSeen = []; document.querySelectorAll('p, pre, article'); "
            + "JSON.stringify({article: true}); window.isProbablyReaderable(); window.lookSeen.join(' | ')")
        XCTAssertEqual(control, lookCalls.joined(separator: " | "), "the traps do not spring in the page's world: the check above proves nothing")
        print("ReaderLookTriggerTests: the page's traps saw, from other scripts than the look: [\(seen)]")
        XCTAssertNotEqual(ReaderWebKitEvaluation.world, WKContentWorld.page)
        XCTAssertNotEqual(ReaderWebKitEvaluation.world, WKContentWorld.defaultClient)
        // (b) Nothing for the page to reach: no new name on its window, no message handler.
        let namesAfter = try await pageWorld(engine, names)
        XCTAssertEqual(namesAfter, namesBefore, "the look left the page a name or a handler")
        // (c) No request: the server saw what the page itself asked for, and nothing since.
        XCTAssertEqual(server.requests.map { $0.path + "?" + $0.query }, requestsBefore, "the look asked the network for something")
    }

    /// The look's script itself: no way to the network, no store, no handler and no name on
    /// a page object in its text (Readability's `isProbablyReaderable`, pinned by hash, and
    /// the few lines around it). It reads the document and answers with text.
    func testTheLooksScriptHasNoNetworkNoStoreAndNoHandler() throws {
        let script = try ReaderScripts.detection()
        XCTAssertTrue(script.contains("isProbablyReaderable(document)"))
        let never = [
            // The network.
            "fetch(", "XMLHttpRequest", "sendBeacon", "WebSocket", "EventSource", "import(", "importScripts", "new Image",
            "createElement", ".src", ".href =", "location.assign", "location.replace", "window.open", "navigator.",
            // A store.
            "localStorage", "sessionStorage", "indexedDB", "document.cookie", "caches.",
            // A handler or a name the page could reach.
            "messageHandlers", "postMessage", "addEventListener", "dispatchEvent", "window.", "globalThis", "self.", "top.", "parent.",
            "eval(", "new Function", "setTimeout", "setInterval",
        ]
        for word in never {
            XCTAssertFalse(script.contains(word), "the look's script has \"\(word)\"")
        }
    }
}
