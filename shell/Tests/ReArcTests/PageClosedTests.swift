import AppKit
import Combine
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// SwiftUI has a `Tab` of its own.
private typealias Tab = SidebarModel.Tab

/// The engine side as the shell sees it: tabs made on request, navigations
/// handed over, and `tab.closed` events with their reason. What it reports
/// reaches the model a turn later (`turn`), as `ChromiumHost` passes a close
/// on after the engine's callback has unwound.
private final class FakeRuntime {
    private final class Weak {
        weak var engine: RuntimeEngine?
        init(_ engine: RuntimeEngine) { self.engine = engine }
    }

    /// Every tab the shell asked the engine to make.
    private(set) var created: [UInt64] = []
    private(set) var navigations: [URL] = []
    /// Tabs force-closed because their shell engine went away.
    private(set) var released: [UInt64] = []
    /// A page that closes itself (`window.close()`, reason 1) as soon as it is asked to load.
    var closesItselfOnLoad = false
    /// The shell asked the engine to close tabs itself: a quit, or the profile's close.
    var shellIsClosingTabs = false
    /// The model's side of `ChromiumHost`'s `onEngineClosedTab`.
    var onClosed: ((RuntimeEngine, PageClose) -> Void)?
    private var engines: [UInt64: Weak] = [:]
    private var queued: [() -> Void] = []

    var liveTabs: [UInt64] { engines.keys.sorted() }

    func createTab(for engine: RuntimeEngine) -> UInt64 {
        let id = UInt64(created.count + 1)
        created.append(id)
        engines[id] = Weak(engine)
        return id
    }

    func navigate(_ tab: UInt64, to url: URL) {
        navigations.append(url)
        if closesItselfOnLoad { close(tab, reason: 1) }
    }

    func release(_ tab: UInt64) {
        guard tab != 0, engines.removeValue(forKey: tab) != nil else { return }
        released.append(tab)
    }

    /// `tab.closed`: the engine object hears first, then, a turn later, the model.
    func close(_ tab: UInt64, reason: UInt32) {
        guard let engine = engines.removeValue(forKey: tab)?.engine else { return }
        engine.tabClosed(reason: reason, shellIsClosingTabs: shellIsClosingTabs)
        guard let close = engine.closedPage, close.isTheModelsToSettle else { return }
        queued.append { [weak self, weak engine] in
            if let engine { self?.onClosed?(engine, close) }
        }
    }

    /// The main queue's next turn.
    func turn() {
        let ready = queued
        queued = []
        ready.forEach { $0() }
    }
}

/// An engine wired as `ChromiumEngine` is: its tab comes from the runtime
/// through `EngineTabLifetime`, and a view's reconcile, a load and a command
/// each need the tab (`ensureTab`).
private final class RuntimeEngine: WebEngine, PageCloseReporting, PageClosing {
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

    private let runtime: FakeRuntime
    private var lifetime = EngineTabLifetime()
    private(set) var tabID: UInt64 = 0
    private var pageCloseRequested = false
    var closedPage: PageClose? { lifetime.closedPage }

    init(runtime: FakeRuntime) {
        self.runtime = runtime
        ensureTab()
    }

    deinit { runtime.release(tabID) }

    @discardableResult
    func ensureTab() -> Bool {
        if tabID != 0 { return true }
        guard lifetime.shouldCreate() else { return false }
        tabID = runtime.createTab(for: self)
        lifetime.created(true)
        return true
    }

    /// `ChromiumHostView.reconcile`: the page's view was laid out and needs the tab to attach to.
    func viewReconcile() { ensureTab() }

    func tabClosed(reason: UInt32, shellIsClosingTabs: Bool) {
        lifetime.closed(PageClose(reason: reason, requestedByShell: pageCloseRequested || shellIsClosingTabs))
        tabID = 0
    }

    func load(_ url: URL) {
        guard closedPage == nil, ensureTab() else { return }
        currentURL = url
        runtime.navigate(tabID, to: url)
    }

    func reload(ignoringCache: Bool) {
        guard let currentURL, closedPage == nil, ensureTab() else { return }
        runtime.navigate(tabID, to: currentURL)
    }

    /// "Leave site?" answered Leave: the shell's own close of this page.
    func requestPageClose(askingThePerson: Bool, _ completion: @escaping (Bool) -> Void) -> Bool {
        guard tabID != 0 else { return false }
        pageCloseRequested = true
        runtime.close(tabID, reason: 0)
        pageCloseRequested = false
        completion(true)
        return true
    }

    func stopLoading() {}
    func goBack() {}
    func goForward() {}
    func setMuted(_ muted: Bool) {}
    func togglePlayPause() {}
    func skipToNextTrack() {}
    func skipToPreviousTrack() {}
    func pauseAllMedia() {}
    func setPictureInPicture(_ active: Bool) {}
    func setZoomFactor(_ factor: Double) {}
    func makeView() -> AnyView { AnyView(EmptyView()) }
    func installBoosts(_ entries: [BoostRuntimeEntry]) {}
    func refreshBoostsOnPage() {}
    func captureSnapshot(scope: CaptureScope) async throws -> Data { Data() }
}

/// PK-01. A page that closes while the shell still holds its engine stays
/// closed, and the model settles its row.
///
/// Until 1741 a closed tab counted as "not made yet": the next view pass
/// made a new tab in the same profile. A private tab an extension closed
/// (`tabs.remove`: reason 0, as the shell's own closes) kept its row with a
/// blank page of the same session behind it, and only a private page's own
/// `window.close()` (reason 1) took the row.
@MainActor
final class PageClosedTests: XCTestCase {
    private let page = URL(string: "https://closed.test/page")!
    /// C-ABI.md: 0 the shell's close pipeline (an extension's tabs.remove uses it too), 1 the page, 2 the engine.
    private let reasons: [UInt32] = [0, 1, 2]

    private func makeModel() -> (BrowserViewModel, FakeRuntime) {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darni-page-closed-\(UUID().uuidString)")
        let model = BrowserViewModel(store: store, persistence: SidebarFilePersistence(fileURL: directory.appendingPathComponent("sidebar.json")),
                                     syncEngine: LocalSyncEngine(), faviconStore: FaviconStore(directory: nil))
        model.tabUnloadDefaults = UserDefaults(suiteName: "darni-page-closed-\(UUID().uuidString)")!
        let runtime = FakeRuntime()
        // Every engine the model makes is the fake runtime's: its tabs are all the engine tabs there are.
        model.engineHost.makeEngineForTesting = { _, _, _, _ in RuntimeEngine(runtime: runtime) }
        runtime.onClosed = { [weak model] engine, close in model?.pageClosed(engine, close) }
        return (model, runtime)
    }

    private func engine(_ model: BrowserViewModel, _ tab: Tab) -> RuntimeEngine? {
        model.shownEngine(for: tab) as? RuntimeEngine
    }

    private func events(_ model: BrowserViewModel, _ tab: Tab) -> [String] {
        (model.taskManager.history[TaskManagerStack.historyKey(sidebarID: tab.id.uuidString)]?.events ?? [])
            .map { "\($0.kind.rawValue) \($0.cause.rawValue)" }
    }

    /// What the views of a window do on every update: the page's view is laid out, and the
    /// window asks the model for the tab it shows.
    private func viewPass(_ model: BrowserViewModel, _ engines: [RuntimeEngine] = []) {
        engines.forEach { $0.viewReconcile() }
        for tab in model.store.displayTabs() { model.loadShownTab(tab.id) }
        model.loadSelectedIfNeeded()
    }

    // MARK: The engine's tab

    func testAClosedTabIsNeverAskedForAgain() {
        var lifetime = EngineTabLifetime()
        XCTAssertTrue(lifetime.shouldCreate(), "a new engine asks for its tab")
        XCTAssertFalse(lifetime.shouldCreate(), "once, while the profile opens")
        XCTAssertTrue(lifetime.isCreating)
        lifetime.created(true)
        XCTAssertFalse(lifetime.shouldCreate())
        XCTAssertNil(lifetime.closedPage)
        let close = PageClose(reason: 0, requestedByShell: false)
        lifetime.closed(close)
        XCTAssertEqual(lifetime.closedPage, close)
        for _ in 0 ..< 3 { XCTAssertFalse(lifetime.shouldCreate(), "a closed tab stays closed, whoever asks") }
        lifetime.created(true)
        XCTAssertEqual(lifetime.closedPage, close, "a late answer does not open it again")
    }

    func testATabTheEngineCouldNotMakeMayBeAskedForAgain() {
        var lifetime = EngineTabLifetime()
        XCTAssertTrue(lifetime.shouldCreate())
        lifetime.created(false)
        XCTAssertFalse(lifetime.isCreating)
        XCTAssertTrue(lifetime.shouldCreate(), "it never existed: nothing closed")
    }

    func testATabTheEngineMadeItselfClosesForGoodToo() {
        var lifetime = EngineTabLifetime()
        lifetime.adopted()
        XCTAssertFalse(lifetime.shouldCreate(), "an adopted tab is live")
        lifetime.closed(PageClose(reason: 1, requestedByShell: false))
        XCTAssertFalse(lifetime.shouldCreate())
    }

    func testOnlyTheShellsOwnCloseIsNotTheModelsToSettle() {
        XCTAssertFalse(PageClose(reason: 0, requestedByShell: true).isTheModelsToSettle)
        for reason in reasons {
            XCTAssertTrue(PageClose(reason: reason, requestedByShell: false).isTheModelsToSettle, "reason \(reason)")
        }
    }

    // MARK: A private row

    func testAPrivateTabsPageClosedBehindTheShellTakesItsRowAndNoTabIsMade() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            let sidebarTabs = model.store.displayTabs().map(\.id)
            let window = model.openPrivateWindow()
            let first = window.tabs[0]
            let second = model.openPrivateTab(in: window)
            let closing = try XCTUnwrap(second.engine as? RuntimeEngine)
            XCTAssertEqual(window.selectedTabID, second.id, "the row on screen")
            XCTAssertEqual(runtime.created.count, 2)
            let firstTab = try XCTUnwrap(first.engine as? RuntimeEngine).tabID

            // An extension's tabs.remove (0), the page's window.close() (1), the engine (2).
            runtime.close(closing.tabID, reason: reason)
            // Before the model hears of it, the row is still on screen: its view is laid out, and a load is asked.
            closing.viewReconcile()
            closing.load(page)
            closing.reload()
            XCTAssertEqual(closing.tabID, 0, "reason \(reason): the engine's tab stays closed")
            XCTAssertEqual(runtime.created.count, 2, "reason \(reason): no tab was made for the closed page")
            XCTAssertEqual(runtime.navigations, [], "and nothing was loaded")

            runtime.turn()
            XCTAssertNil(window.tab(withID: second.id), "reason \(reason): the row goes")
            XCTAssertEqual(window.tabs.map(\.id), [first.id])
            XCTAssertEqual(window.selectedTabID, first.id)
            XCTAssertNotNil(model.privateWindows[window.id], "the window stays while it has a tab")

            viewPass(model, window.tabs.compactMap { $0.engine as? RuntimeEngine } + [closing])
            XCTAssertEqual(runtime.created.count, 2, "reason \(reason): no tab is made afterwards either")
            XCTAssertEqual(runtime.liveTabs, [firstTab], "the session has the other tab's page and no more")
            XCTAssertEqual(runtime.navigations, [])
            XCTAssertEqual(model.store.displayTabs().map(\.id), sidebarTabs, "nothing reached the sidebar")
        }
    }

    func testTheLastPrivateTabsPageClosedBehindTheShellClosesTheWindowAndItsSession() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            var ended: [UUID] = []
            model.onPrivateSessionEnded = { ended.append($0.session) }
            let window = model.openPrivateWindow()
            let closing = try XCTUnwrap(window.engine as? RuntimeEngine)
            runtime.close(closing.tabID, reason: reason)
            closing.viewReconcile()
            runtime.turn()
            XCTAssertNil(model.privateWindows[window.id], "reason \(reason): the last row takes the window")
            XCTAssertEqual(ended, [window.session], "and the session ends once")
            XCTAssertEqual(runtime.created.count, 1, "no page was made to stand in for it")
        }
    }

    /// Reason 0 from the shell itself: ⌘W took the row first, and the page closed with its engine.
    func testTheShellsOwnCloseOfAPrivateTabIsNotSettledTwice() throws {
        let (model, runtime) = makeModel()
        let window = model.openPrivateWindow()
        var second: PrivateTab? = model.openPrivateTab(in: window)
        let id = try XCTUnwrap(second?.id)
        weak var closing = second?.engine as? RuntimeEngine
        let tab = try XCTUnwrap(closing?.tabID)
        second = nil

        model.closePrivateTab(id, in: window)
        XCTAssertNil(window.tab(withID: id))
        XCTAssertNil(closing, "the row's engine is released")
        XCTAssertEqual(runtime.released, [tab], "and its tab closes with it")
        runtime.turn()
        XCTAssertEqual(window.tabs.count, 1, "nothing else goes")
        XCTAssertEqual(runtime.created.count, 2)
    }

    /// A quit closes tabs with reason 0 too. The quit that asked settles them; when a page's
    /// "Leave site?" stops it, the rows whose pages are already gone are settled then.
    func testTabsClosedForAQuitAreSettledOnlyIfTheQuitIsStopped() throws {
        let (model, runtime) = makeModel()
        let tab = model.store.addTab(kind: .today, title: "tab", url: page)
        model.selectTab(tab.id)
        let window = model.openPrivateWindow()
        let second = model.openPrivateTab(in: window)
        let privateEngine = try XCTUnwrap(second.engine as? RuntimeEngine)
        let tabEngine = try XCTUnwrap(engine(model, tab))
        let made = runtime.created.count

        runtime.shellIsClosingTabs = true
        runtime.close(privateEngine.tabID, reason: 0)
        runtime.close(tabEngine.tabID, reason: 0)
        runtime.turn()
        XCTAssertEqual(privateEngine.closedPage, PageClose(reason: 0, requestedByShell: true))
        XCTAssertEqual(model.pageClosed(privateEngine, try XCTUnwrap(privateEngine.closedPage)), .shellsOwn)
        XCTAssertNotNil(window.tab(withID: second.id), "the quit takes the rows, not each close")
        XCTAssertEqual(model.store.selectedItemID, tab.id)
        viewPass(model, [privateEngine, tabEngine])
        XCTAssertEqual(runtime.created.count, made, "and the closed tabs are not made again while it goes on")

        // "Leave site?" answered Stay: Darni keeps running.
        runtime.shellIsClosingTabs = false
        model.settleClosedPages()
        XCTAssertNil(window.tab(withID: second.id), "the private row whose page is gone goes")
        XCTAssertNotNil(model.store.tab(withID: tab.id), "the Today tab keeps its row: its page did not close itself")
        XCTAssertTrue(model.isTabUnloaded(tab.id), "unloaded")
        XCTAssertNil(model.store.selectedItemID)
        viewPass(model, [privateEngine, tabEngine])
        XCTAssertEqual(runtime.created.count, made)
    }

    // MARK: A sidebar tab

    private func makeTabs(_ model: BrowserViewModel) -> (shown: Tab, below: Tab) {
        let below = model.store.addTab(kind: .today, title: "below", url: URL(string: "https://below.test/")!)
        let shown = model.store.addTab(kind: .today, title: "shown", url: URL(string: "https://shown.test/")!)
        model.selectTab(below.id)
        model.selectTab(shown.id)
        return (shown, below)
    }

    /// Owner's decision, 2026-12-02: an unpinned tab whose page closed behind the shell loses its
    /// row, as in Chrome and Arc (a sign-in tab that calls `window.close()` when it is done, a tab
    /// an extension removed). The window shows what an ordinary close of the tab would show.
    func testATodayTabsPageClosedBehindTheShellClosesTheTabAndLoadsNothing() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            let store = model.store
            model.taskManager.startPolling()
            defer { model.taskManager.stopPolling() }
            let (shown, below) = makeTabs(model)
            let closing = try XCTUnwrap(engine(model, shown))
            let other = try XCTUnwrap(engine(model, below))
            XCTAssertEqual(runtime.created.count, 2)
            XCTAssertEqual(runtime.navigations, [below.url, shown.url])
            let visits = model.visitHistory.count
            var settled: [BrowserViewModel.ClosedPageOutcome] = []
            runtime.onClosed = { [weak model] engine, close in if let model { settled.append(model.pageClosed(engine, close)) } }

            runtime.close(closing.tabID, reason: reason)
            // Its view is still in the window for a turn, and the window asks for its tab.
            viewPass(model, [closing])
            closing.reload()
            XCTAssertEqual(runtime.created.count, 2, "reason \(reason): no tab was made for the closed page")
            XCTAssertEqual(runtime.navigations.count, 2, "reason \(reason): and nothing was loaded")

            runtime.turn()
            XCTAssertEqual(settled, [.tabClosed], "reason \(reason)")
            XCTAssertNil(store.tab(withID: shown.id), "reason \(reason): the row goes")
            XCTAssertEqual(store.displayTabs().map(\.title), ["below"])
            XCTAssertTrue(store.archivedTabs.contains { $0.id == shown.id }, "to the archive, as with an ordinary close")
            XCTAssertEqual(store.selectedItemID, below.id, "the window shows the next tab, as after ⌘W")
            XCTAssertFalse(model.isTabUnloaded(shown.id))
            XCTAssertEqual(events(model, shown), [], "nothing was unloaded")

            for _ in 0 ..< 3 { viewPass(model, [closing, other]) }
            XCTAssertEqual(runtime.created.count, 2, "reason \(reason): no engine tab is made for it")
            XCTAssertEqual(runtime.navigations.count, 2, "no load: the next tab's page was loaded already")
            XCTAssertEqual(runtime.liveTabs, [other.tabID])
            XCTAssertEqual(model.visitHistory.count, visits, "no history entry")
        }
    }

    /// The opener, when it is still there: a sign-in tab that closes itself goes back to the
    /// page that opened it, not to whichever tab is next in the list.
    func testAClosedTodayTabGoesBackToTheTabThatOpenedItElseToTheNextTab() throws {
        for reason in reasons {
            for openerStays in [true, false] {
                let (model, runtime) = makeModel()
                let store = model.store
                let opener = store.addTab(kind: .today, title: "opener", url: URL(string: "https://opener.test/")!)
                let (shown, below) = makeTabs(model)
                model.selectTab(opener.id)
                model.selectTab(shown.id)
                XCTAssertEqual(store.displayTabs().map(\.title), ["shown", "below", "opener"])
                model.tabOpeners.record(shown.id, openedBy: opener.id)
                if !openerStays { model.closeTab(opener.id) }
                let made = runtime.created.count
                let loads = runtime.navigations.count
                let closing = try XCTUnwrap(engine(model, shown))

                runtime.close(closing.tabID, reason: reason)
                viewPass(model, [closing])
                runtime.turn()
                XCTAssertNil(store.tab(withID: shown.id))
                XCTAssertEqual(store.selectedItemID, openerStays ? opener.id : below.id,
                               "reason \(reason), opener \(openerStays ? "there" : "gone")")
                viewPass(model, [closing])
                XCTAssertEqual(runtime.created.count, made, "both were loaded already: no tab is made")
                XCTAssertEqual(runtime.navigations.count, loads, "and nothing is loaded")
            }
        }
    }

    /// The next tab may not be loaded yet: an ordinary close does not load it (owner,
    /// 2026-12-14), and nor does this. The window is blank, and the closed page is not
    /// loaded again either. Until 12-14 both loaded the next tab.
    func testATabNotLoadedAfterAClosedTodayTabStaysUnloadedAsAfterAnOrdinaryClose() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            let store = model.store
            let cold = store.addTab(kind: .today, title: "cold", url: URL(string: "https://cold.test/")!)
            let shown = store.addTab(kind: .today, title: "shown", url: URL(string: "https://shown.test/")!)
            model.selectTab(shown.id)
            let closing = try XCTUnwrap(engine(model, shown))
            XCTAssertEqual(runtime.navigations, [shown.url])
            runtime.close(closing.tabID, reason: reason)
            runtime.turn()
            XCTAssertNil(store.tab(withID: shown.id))
            XCTAssertNil(store.selectedItemID, "reason \(reason): the window is blank")
            XCTAssertNotNil(store.tab(withID: cold.id))
            for _ in 0 ..< 3 { viewPass(model, [closing]) }
            XCTAssertEqual(runtime.navigations, [shown.url], "no page loads: not the next tab's, not the closed one's")
            XCTAssertEqual(runtime.created.count, 1)
        }
    }

    func testAHiddenTodayTabsPageClosedBehindTheShellClosesItAndChangesNoSelection() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            let (shown, below) = makeTabs(model)
            let closing = try XCTUnwrap(engine(model, below))
            let visits = model.visitHistory.count
            runtime.close(closing.tabID, reason: reason)
            runtime.turn()
            XCTAssertNil(model.store.tab(withID: below.id), "reason \(reason): the row goes")
            XCTAssertEqual(model.store.selectedItemID, shown.id, "the tab on screen stays")
            viewPass(model, [closing])
            XCTAssertEqual(runtime.created.count, 2)
            XCTAssertEqual(runtime.navigations.count, 2)
            XCTAssertEqual(model.visitHistory.count, visits)
        }
    }

    /// A pane of a Today split is an unpinned tab: it closes as an ordinary close of the pane does.
    func testAPaneOfATodaySplitWhosePageClosedLeavesTheSplit() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            let store = model.store
            let (shown, below) = makeTabs(model)
            let split = try XCTUnwrap(store.createSplit(tabIDs: [shown.id, below.id], orientation: .horizontal))
            model.selectSplit(split.id)
            let closing = try XCTUnwrap(engine(model, shown))
            let made = runtime.created.count
            let loads = runtime.navigations.count
            XCTAssertTrue(model.rowGoesWithItsPage(shown.id))
            runtime.close(closing.tabID, reason: reason)
            runtime.turn()
            XCTAssertNil(store.tab(withID: shown.id), "reason \(reason): the pane goes")
            XCTAssertNotNil(store.tab(withID: below.id), "the other pane's tab stays")
            XCTAssertEqual(store.selectedItemID, below.id)
            viewPass(model, [closing])
            XCTAssertEqual(runtime.created.count, made)
            XCTAssertEqual(runtime.navigations.count, loads)
        }
    }

    // MARK: A tab the person keeps

    private enum Kept: String, CaseIterable {
        case pinned, favourite, grouped
    }

    /// A pinned tab, a Favourite and a tab group's tab keep their row when their page closes
    /// behind the shell: unloaded, their window blank, and nothing loaded by itself.
    func testAKeptTabsPageClosedBehindTheShellLeavesItUnloadedAndLoadsNothing() throws {
        for kind in Kept.allCases {
            for reason in reasons {
                let (model, runtime) = makeModel()
                let store = model.store
                model.taskManager.startPolling()
                defer { model.taskManager.stopPolling() }
                let (shown, below) = makeTabs(model)
                switch kind {
                case .pinned: XCTAssertTrue(store.pinTab(shown.id))
                case .favourite: XCTAssertTrue(store.addToFavorites(shown.id))
                case .grouped: XCTAssertNotNil(store.createTabGroup(name: "Kept", in: store.activeSpaceID, containing: [shown.id]))
                }
                model.selectTab(shown.id)
                let what = "\(kind.rawValue), reason \(reason)"
                XCTAssertFalse(model.rowGoesWithItsPage(shown.id), what)
                let closing = try XCTUnwrap(engine(model, shown), what)
                let other = try XCTUnwrap(engine(model, below))
                let made = runtime.created.count
                let loads = runtime.navigations.count
                let visits = model.visitHistory.count
                var settled: [BrowserViewModel.ClosedPageOutcome] = []
                runtime.onClosed = { [weak model] engine, close in if let model { settled.append(model.pageClosed(engine, close)) } }

                runtime.close(closing.tabID, reason: reason)
                viewPass(model, [closing])
                closing.reload()
                XCTAssertEqual(runtime.created.count, made, "\(what): no tab was made for the closed page")
                XCTAssertEqual(runtime.navigations.count, loads, "\(what): and nothing was loaded")

                runtime.turn()
                XCTAssertEqual(settled, [.tabUnloaded], what)
                XCTAssertNotNil(store.tab(withID: shown.id), "\(what): the row stays")
                XCTAssertNil(store.selectedItemID, "\(what): the window is blank")
                XCTAssertEqual(model.tabIDsShownOrRemembered, [], "no tab took its place")
                XCTAssertTrue(model.isTabUnloaded(shown.id), "\(what): its row dims")
                XCTAssertNil(model.shownEngine(for: shown), "its engine is dropped, not kept closed")
                XCTAssertEqual(events(model, shown), ["unloaded engine"], what)
                XCTAssertFalse(store.archivedTabs.contains { $0.id == shown.id })

                for _ in 0 ..< 3 { viewPass(model, [closing, other]) }
                XCTAssertEqual(runtime.created.count, made, "\(what): no engine tab is made by itself")
                XCTAssertEqual(runtime.navigations.count, loads, "\(what): no load")
                XCTAssertEqual(runtime.liveTabs, [other.tabID])
                XCTAssertEqual(model.visitHistory.count, visits, "no history entry")
                XCTAssertNil(model.shownEngine(for: shown))

                // The person chooses the tab: a fresh page, in a fresh engine.
                model.selectTab(shown.id)
                let fresh = try XCTUnwrap(engine(model, shown), what)
                XCTAssertFalse(fresh === closing)
                XCTAssertEqual(runtime.created.count, made + 1)
                XCTAssertEqual(runtime.navigations.last, store.tab(withID: shown.id)?.url)
                XCTAssertFalse(model.isTabUnloaded(shown.id))
            }
        }
    }

    func testAHiddenPinnedTabsPageClosedBehindTheShellChangesNoSelection() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            let (shown, below) = makeTabs(model)
            XCTAssertTrue(model.store.pinTab(below.id))
            let closing = try XCTUnwrap(engine(model, below))
            runtime.close(closing.tabID, reason: reason)
            runtime.turn()
            XCTAssertEqual(model.store.selectedItemID, shown.id, "reason \(reason)")
            XCTAssertNotNil(model.store.tab(withID: below.id))
            XCTAssertTrue(model.isTabUnloaded(below.id))
            XCTAssertNil(model.shownEngine(for: below))
            viewPass(model, [closing])
            XCTAssertEqual(runtime.created.count, 2)
            XCTAssertEqual(runtime.navigations.count, 2)
        }
    }

    /// ⌘W on a tab closes its page through "Leave site?" first: reason 0, the shell's own. The
    /// close that asked takes the tab; nothing is unloaded and no tab is made between the two.
    func testTheShellsOwnCloseOfASidebarTabClosesItAsBefore() throws {
        let (model, runtime) = makeModel()
        let (shown, below) = makeTabs(model)
        let closing = try XCTUnwrap(engine(model, shown))
        let tab = closing.tabID
        var settled: [BrowserViewModel.ClosedPageOutcome] = []
        runtime.onClosed = { [weak model] engine, close in if let model { settled.append(model.pageClosed(engine, close)) } }

        model.closeTab(shown.id)
        runtime.turn()
        XCTAssertNil(model.store.tab(withID: shown.id), "the tab is closed")
        XCTAssertEqual(settled, [], "its close was the shell's own: nothing for the model to settle")
        XCTAssertEqual(closing.closedPage, PageClose(reason: 0, requestedByShell: true))
        XCTAssertFalse(model.isTabUnloaded(shown.id))
        XCTAssertEqual(model.store.selectedItemID, below.id, "the selection moves as it always did")
        XCTAssertEqual(runtime.created.count, 2, "tab \(tab) was not made again")
        XCTAssertEqual(runtime.navigations.count, 2)
    }

    /// A page that calls `window.close()` as it loads. Loaded again each time its tab is shown,
    /// it would close, be made again and load, for as long as its window showed it.
    func testAPageThatClosesItselfAsItLoadsIsNotLoadedAgain() throws {
        let (model, runtime) = makeModel()
        runtime.closesItselfOnLoad = true
        // A Today tab: its row goes with its page.
        let tab = model.store.addTab(kind: .today, title: "closes itself", url: page)
        model.selectTab(tab.id)
        XCTAssertEqual(runtime.created.count, 1)
        XCTAssertEqual(runtime.navigations, [page])
        for _ in 0 ..< 5 {
            viewPass(model)
            runtime.turn()
        }
        XCTAssertEqual(runtime.created.count, 1, "the closed page is not made again")
        XCTAssertEqual(runtime.navigations, [page], "and not loaded again")
        XCTAssertNil(model.store.tab(withID: tab.id), "its row went with it")
        XCTAssertNil(model.store.selectedItemID, "no other tab: its window is blank")
        XCTAssertEqual(runtime.liveTabs, [])

        // A pinned tab: its row stays, unloaded, and showing it does not load it again.
        let pinned = model.store.addTab(kind: .today, title: "pinned, closes itself", url: page)
        XCTAssertTrue(model.store.pinTab(pinned.id))
        model.selectTab(pinned.id)
        XCTAssertEqual(runtime.created.count, 2)
        for _ in 0 ..< 5 {
            viewPass(model)
            runtime.turn()
        }
        XCTAssertEqual(runtime.created.count, 2, "the pinned tab's closed page is not made again")
        XCTAssertEqual(runtime.navigations, [page, page], "and not loaded again")
        XCTAssertTrue(model.isTabUnloaded(pinned.id))
        XCTAssertNil(model.store.selectedItemID, "its window is blank")
        XCTAssertNil(model.shownEngine(for: pinned))
        XCTAssertEqual(runtime.liveTabs, [])

        // The same in a private window: its row goes, and with the only row the window.
        let window = model.openPrivateWindow()
        let second = model.openPrivateTab(in: window, url: page)
        XCTAssertEqual(runtime.created.count, 4)
        for _ in 0 ..< 5 {
            viewPass(model, window.tabs.compactMap { $0.engine as? RuntimeEngine })
            runtime.turn()
        }
        XCTAssertNil(window.tab(withID: second.id))
        XCTAssertEqual(window.tabs.count, 1)
        XCTAssertEqual(runtime.created.count, 4)
        XCTAssertEqual(runtime.navigations, [page, page, page])
    }

    // MARK: The other pages

    func testALittleDarniWhosePageClosedBehindTheShellCloses() throws {
        for reason in reasons {
            let (model, runtime) = makeModel()
            let record = model.openLittleArc(url: page)
            let closing = try XCTUnwrap(model.engineHost.existingLittleArcEngine(record.id, profileID: record.profileID) as? RuntimeEngine)
            let made = runtime.created.count
            runtime.close(closing.tabID, reason: reason)
            closing.viewReconcile()
            runtime.turn()
            XCTAssertNil(model.store.littleArcWindow(withID: record.id), "reason \(reason): the window goes with its only page")
            XCTAssertEqual(runtime.created.count, made, "and no page is made for it")
        }
    }

    func testAPeekWhosePageClosedBehindTheShellCloses() throws {
        _ = NSApplication.shared
        let (model, runtime) = makeModel()
        model.showPeek(url: page)
        let closing = try XCTUnwrap(model.peekEngine as? RuntimeEngine)
        let made = runtime.created.count
        runtime.close(closing.tabID, reason: 1)
        closing.viewReconcile()
        runtime.turn()
        XCTAssertNil(model.peekSession)
        XCTAssertEqual(runtime.created.count, made)
    }

    func testABlankPageKeptReadyThatClosedIsNotKept() throws {
        let (model, runtime) = makeModel()
        model.engineHost.prepareTransientEngines(profileID: model.store.activeProfileID)
        XCTAssertEqual(Set(model.engineHost.spareEngines.map(\.name)), ["Peek", "Little Darni"])
        let peek = try XCTUnwrap(model.engineHost.spareEngines.first { $0.name == "Peek" }?.engine as? RuntimeEngine)
        XCTAssertEqual(model.pageClosed(peek, PageClose(reason: 2, requestedByShell: false)), .spareDropped)
        XCTAssertEqual(model.engineHost.spareEngines.map(\.name), ["Little Darni"], "the next Peek makes its own page")
        XCTAssertEqual(model.pageClosed(peek, PageClose(reason: 2, requestedByShell: false)), .nothingShown, "once")
        _ = runtime
    }

    // MARK: The log

    func testClosesLeaveInfoLinesWithNoAddressInThem() throws {
        var lines: [String] = []
        let sink = CloseLog.sink
        CloseLog.sink = { lines.append($0) }
        defer { CloseLog.sink = sink }

        let (model, runtime) = makeModel()
        let window = model.openPrivateWindow(url: page)
        let host = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 600),
                            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        window.hostWindow = host
        model.keyWindowProvider = { host }
        defer { host.close() }
        let second = model.openPrivateTab(in: window, url: page)
        let third = model.openPrivateTab(in: window, url: page)

        // ⌘W in the private window.
        model.closeSelectedTabOrPrivateWindow()
        XCTAssertNil(window.tab(withID: third.id))
        XCTAssertTrue(lines.contains { $0.hasPrefix("⌘W: the key window is private window \(CloseLog.short(window.id)) with 3 tab(s)") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("private tab \(CloseLog.short(third.id)) closed in window") && $0.contains("the person closed it") },
                      "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("private page \(CloseLog.short(third.id)) forgotten") }, "\(lines)")

        // A page closed behind the shell.
        lines = []
        runtime.close(try XCTUnwrap(second.engine as? RuntimeEngine).tabID, reason: 0)
        runtime.turn()
        XCTAssertTrue(lines.contains { $0.contains("private tab \(CloseLog.short(second.id)) closed") && $0.contains("its page closed") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("a page closed by not the shell") && $0.hasSuffix("privateRowRemoved") }, "\(lines)")

        // The shortcut router's decision for ⌘W while a page has the keyboard.
        lines = []
        let router = ShortcutRouter()
        router.pageHasFocus = { _ in true }
        router.performMenuKey = { _ in true }
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                                                 context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        XCTAssertTrue(router.handleKeyDown(key))
        XCTAssertEqual(lines, ["⌘W (shortcut router): taken from the focused page for the menu: a menu item ran"])
        let other = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                                                   context: nil, characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37))
        _ = router.handleKeyDown(other)
        XCTAssertEqual(lines.count, 1, "only ⌘W is traced")

        XCTAssertFalse((lines + ["\(runtime.created)"]).joined().contains("closed.test"))
    }

    func testNoCloseLineCarriesAnAddressOrATitle() {
        var lines: [String] = []
        let sink = CloseLog.sink
        CloseLog.sink = { lines.append($0) }
        defer { CloseLog.sink = sink }
        let (model, runtime) = makeModel()
        let tab = model.store.addTab(kind: .today, title: "A secret title", url: page)
        model.selectTab(tab.id)
        let window = model.openPrivateWindow(url: page)
        let second = model.openPrivateTab(in: window, url: page)
        (second.engine as? RuntimeEngine).map { runtime.close($0.tabID, reason: 1) }
        engine(model, tab).map { runtime.close($0.tabID, reason: 2) }
        runtime.turn()
        model.closePrivateTab(window.selectedTabID, in: window)
        XCTAssertFalse(lines.isEmpty)
        for line in lines {
            XCTAssertFalse(line.contains("closed.test") || line.contains("secret"), line)
        }
    }
}
